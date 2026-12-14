import { useEffect, useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import { tintPhaseNorm } from "../lib/spectralTint";
import type { ComposedStudioField } from "../lib/studioEngine";

export interface BurnChamberWebGLProps {
  field: ComposedStudioField;
  format: DiscFormat;
  writtenRadiusMm: number;
  innerRadiusMm: number;
  outerRadiusMm: number;
  /** 0 = calibrating, 1 = writing, 2 = finalizing, 3 = completed, 4 = stopped/failed, 5 = preparing image */
  stageCode: number;
  /** Camera pitch in degrees from overhead [0, 68]. */
  cameraPitchDeg: number;
  /** Camera yaw orbit in degrees. */
  cameraYawDeg: number;
  /**
   * Mixtape data band in physical disc millimeters. It can sit outside the artwork texture.
   */
  mediaBandMm?: [number, number] | null;
  onFallback?: () => void;
}

const VERTEX_SHADER = `
attribute vec2 aPos;
varying vec2 vUv;
void main() {
  vUv = aPos * 0.5 + 0.5;
  gl_Position = vec4(aPos, 0.0, 1.0);
}
`;

const FRAGMENT_SHADER = `
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif

varying vec2 vUv;

uniform sampler2D uFieldTex;
// Maps the wrapped angular fraction [0, 1) into the padded field texture: u = fract * x + y.
uniform vec2 uFieldUMap;
uniform vec2 uResolution;
uniform float uTime;
uniform float uSpinAngle;
uniform float uWrittenRadiusMm;
uniform float uInnerRadiusMm;
uniform float uOuterRadiusMm;
uniform float uFieldMinMm;
uniform float uFieldMaxMm;
uniform vec2 uMediaBandMm;
uniform float uLaserIntensity;
uniform float uCompletionPulse;
uniform float uHeadAngleRad;
uniform float uStageCode;
uniform float uIsDvd;
uniform float uCameraYaw;
uniform float uCameraPitch;

const float PI = 3.14159265359;
const float TAU = 6.28318530718;

// Portfolio-matched prismatic spectral ramp
vec3 spectralColor(float t) {
  return vec3(0.54, 0.52, 0.56) + vec3(0.46, 0.46, 0.44) * cos(TAU * (t + vec3(0.00, 0.30, 0.64)));
}

float sdRoundBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float sdSegment(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  return length(pa - ba * h);
}

vec4 sampleDiscField(vec2 pXY) {
  float rq = length(pXY);
  if (rq >= uMediaBandMm.x && rq <= uMediaBandMm.y) return vec4(0.0, 0.0, 1.0, 0.5);
  if (rq < uFieldMinMm || rq > uFieldMaxMm) return vec4(0.0, 0.0, 0.0, 0.5);
  float thetaQ = atan(pXY.y, pXY.x) - uSpinAngle;
  // The NPOT field texture uses CLAMP_TO_EDGE (WebGL1 has no REPEAT for NPOT), so the shader wraps
  // the angle itself; the texture's wrap columns keep LINEAR filtering seamless across theta = 0.
  float uTex = fract(thetaQ / TAU + 1.0) * uFieldUMap.x + uFieldUMap.y;
  float vTex = clamp((rq - uFieldMinMm) / max(uFieldMaxMm - uFieldMinMm, 0.000001), 0.0, 1.0);
  return texture2D(uFieldTex, vec2(uTex, vTex));
}

float interiorFrontZ(float brightness, float depthNorm) {
  float relief = pow(clamp(brightness, 0.0, 1.0), 0.72);
  float depthLift = (depthNorm - 0.5) * 3.4;
  return clamp(-mix(6.4, 1.85, relief) + depthLift, -9.2, -1.05);
}

void main() {
  vec2 res = max(uResolution, vec2(1.0));
  float minDim = min(res.x, res.y);
  vec2 fragPx = vUv * res;
  vec2 centerPx = vec2(res.x * 0.485, res.y * 0.50);
  vec2 ndc = (fragPx - centerPx) / (minDim * 0.5);

  float pitch = clamp(uCameraPitch, 0.0, 1.1868);
  float yaw = uCameraYaw;
  float camDist = 265.0;
  float focal = camDist / 69.0;
  float sp = sin(pitch);
  float cp = cos(pitch);
  float sy = sin(yaw);
  float cy = cos(yaw);

  vec3 camPos = vec3(sp * sy, -sp * cy, cp) * camDist;
  vec3 camForward = normalize(-camPos);
  vec3 camRight = vec3(cy, sy, 0.0);
  vec3 camUp = normalize(cross(camRight, camForward));
  vec3 rd = normalize(camForward * focal + camRight * ndc.x + camUp * ndc.y);

  // Deep Obsidian Optical Bench Chamber backdrop
  vec2 bgNdc = vUv * 2.0 - 1.0;
  vec3 col = mix(vec3(0.020, 0.023, 0.039), vec3(0.044, 0.050, 0.084), exp(-dot(bgNdc, bgNdc) * 1.1));

  // Ray-plane intersection with top disc surface (z = 0)
  float tHit = -camPos.z / min(rd.z, -1e-5);
  if (rd.z >= -1e-4 || tHit <= 0.0 || tHit > 1200.0) {
    float vig = 1.0 - dot(bgNdc * vec2(0.42, 0.48), bgNdc * vec2(0.42, 0.48));
    col *= clamp(vig, 0.76, 1.0);
    col = (col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14);
    gl_FragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
    return;
  }

  vec2 p = camPos.xy + rd.xy * tHit;
  float r = length(p);
  float theta = atan(p.y, p.x);

  float bgGrad = exp(-dot(p, p) / (86.0 * 86.0));
  col = mix(col, vec3(0.052, 0.058, 0.095), bgGrad * 0.85);

  // Subtle 1.2 mm translucent polycarbonate side-edge rim visible when tilted obliquely
  if (pitch > 0.03) {
    float tBottom = (-1.35 - camPos.z) / min(rd.z, -1e-5);
    vec2 pBot = camPos.xy + rd.xy * tBottom;
    float rBot = length(pBot);
    float sideMask = smoothstep(60.35, 59.85, rBot) * smoothstep(59.85, 60.35, r);
    if (sideMask > 0.001) {
      float edgeLight = 0.45 + 0.55 * max(0.0, cos(atan(pBot.y, pBot.x) - yaw - 0.8));
      vec3 sideCol = vec3(0.14, 0.17, 0.28) + vec3(0.28, 0.34, 0.52) * edgeLight;
      col = mix(col, sideCol, sideMask * 0.92);
    }
  }

  // Machined calibration ring ticks around the optical chamber
  float chamberRing = exp(-abs(r - 64.5) * 3.8) * 0.14;
  float tickPhase = fract((theta / TAU + 1.0) * 72.0);
  float tickMask = smoothstep(0.08, 0.0, abs(tickPhase - 0.5)) * smoothstep(66.5, 65.8, r) * smoothstep(63.2, 63.8, r);
  col += vec3(0.26, 0.34, 0.58) * (chamberRing + tickMask * 0.12);

  // Laser beam color: 405 nm blue-violet (BD-R) or 650 nm ruby-red (DVD-R)
  vec3 laserGlow = mix(vec3(0.38, 0.44, 1.0), vec3(1.0, 0.22, 0.30), uIsDvd);
  vec3 laserCore = mix(vec3(0.76, 0.84, 1.0), vec3(1.0, 0.72, 0.78), uIsDvd);

  vec2 headDir = vec2(cos(uHeadAngleRad), sin(uHeadAngleRad));
  vec2 laserSpot = headDir * uWrittenRadiusMm;
  float distToLaser = length(p - laserSpot);
  col += laserGlow * exp(-distToLaser * 0.042) * 0.24 * uLaserIntensity;

  // Soft drop shadow beneath the 120 mm polycarbonate disc
  float shadow = smoothstep(66.5, 58.0, r) * 0.55;
  col *= (1.0 - shadow * smoothstep(58.0, 62.5, r));

  // 2. 120 mm Optical Disc (r = 0..60 mm)
  float discEdgeAA = smoothstep(60.35, 59.85, r);
  if (discEdgeAA > 0.001) {
    vec3 discCol = vec3(0.0);
    float spunTheta = theta - uSpinAngle;
    vec4 topSample = sampleDiscField(p);
    float isMedia = topSample.b;

    float aniso1 = pow(abs(sin(theta * 2.0 - 0.85)), 7.0);
    float aniso2 = pow(abs(cos(theta * 2.0 + 0.45)), 12.0);
    float sheen = aniso1 * 0.18 + aniso2 * 0.11;
    float grooves = 0.5 + 0.5 * sin(r * 24.0 + spunTheta * 2.0);

    if (r < 7.5) {
      // Machined dark titanium spindle motor chuck
      float chuck = smoothstep(7.5, 6.2, r);
      vec3 metal = vec3(0.09, 0.10, 0.14) + vec3(0.14, 0.17, 0.24) * pow(max(0.0, cos(theta - 0.9)), 3.0);
      float centerPin = smoothstep(2.4, 2.0, r);
      discCol = mix(vec3(0.02, 0.025, 0.04), metal, chuck);
      discCol = mix(discCol, vec3(0.28, 0.31, 0.39), centerPin * 0.7);
    } else if (r < 15.0) {
      float innerRingRim = exp(-abs(r - 7.7) * 5.0) * 0.35 + exp(-abs(r - 14.8) * 5.0) * 0.25;
      discCol = vec3(0.075, 0.085, 0.125) + vec3(0.20, 0.24, 0.36) * sheen + innerRingRim;
    } else if (r < 22.8) {
      float bca = smoothstep(21.0, 21.3, r) * smoothstep(22.6, 22.3, r) * (0.5 + 0.5 * sin(spunTheta * 64.0));
      discCol = vec3(0.13, 0.15, 0.21) + vec3(0.32, 0.36, 0.48) * sheen + bca * 0.08;
      discCol += vec3(0.22, 0.26, 0.38) * exp(-abs(r - 22.7) * 4.0) * 0.35;
    } else if (r < 58.2) {
      // Active Recording Zone: interior raymarched hologram beneath a separate z = 0 clearcoat glass surface
      vec3 vLocal = normalize(-rd);
      vec3 lLocal = normalize(vec3(-0.56, 0.32, 0.76));
      float ndvSurf = clamp(vLocal.z, 0.0, 1.0);
      float fresSurf = pow(1.0 - ndvSurf, 4.0);
      vec3 halfSurf = normalize(lLocal + vLocal);
      float specSurf = pow(max(halfSurf.z, 0.0), 170.0);

      vec2 rHat = p / max(r, 1e-4);
      vec2 tHat = vec2(-rHat.y, rHat.x);
      vec2 du = vLocal.xy + lLocal.xy;
      float drBow = dot(du, rHat);
      float dtBow = dot(du, tHat);
      float bowRadial = exp(-32.0 * drBow * drBow);
      float dtP1 = abs(dtBow) - 0.54;
      float bowTang = exp(-12.0 * dtP1 * dtP1) + 0.34 * exp(-10.0 * dtBow * dtBow);
      float bowtieMask = bowRadial * bowTang * smoothstep(23.2, 26.5, r) * (1.0 - smoothstep(55.5, 58.1, r));
      vec3 bowSpec = spectralColor(abs(dtBow) * 0.95 + (r - 24.0) * 0.015 + uCameraYaw * 0.14);
      vec3 glassCoat = vec3(0.14, 0.20, 0.34) * (fresSurf * 0.32)
                     + vec3(0.96, 0.97, 1.00) * (specSurf * 0.42)
                     + vec3(0.06, 0.10, 0.18) * (grooves * 0.18);

      vec3 blankBase = mix(vec3(0.022, 0.024, 0.056), vec3(0.044, 0.018, 0.062), uIsDvd);
      vec3 blankDye = blankBase
                    + mix(vec3(0.036, 0.034, 0.088), vec3(0.062, 0.024, 0.095), uIsDvd) * sheen
                    + vec3(0.010, 0.012, 0.028) * grooves
                    + glassCoat * 0.72;

      float targetEdge = exp(-abs(r - uOuterRadiusMm) * 5.5) * 0.20;
      blankDye += vec3(0.24, 0.36, 0.68) * targetEdge;

      float inWrittenSpan = smoothstep(uInnerRadiusMm - 0.22, uInnerRadiusMm + 0.16, r)
                          * smoothstep(uWrittenRadiusMm + 0.18, uWrittenRadiusMm - 0.22, r);

      // 1. Snell-refracted interior view ray entering the n ~ 1.58 polycarbonate cavity (z < 0)
      vec3 roInt = vec3(p, 0.0);
      vec3 rdInt = normalize(vec3(-vLocal.xy * 0.76, -max(vLocal.z, 0.28)));

      // 2. Recessed optical cavity back-plane reticle (z = -12.8 mm)
      float tBack = 12.8 / max(-rdInt.z, 0.25);
      vec2 pBack = roInt.xy + rdInt.xy * tBack;
      float rBack = length(pBack);
      float backZone = smoothstep(uInnerRadiusMm - 0.5, uInnerRadiusMm + 1.5, rBack)
                     * (1.0 - smoothstep(uWrittenRadiusMm - 1.2, uWrittenRadiusMm + 0.5, rBack));
      float backRings = smoothstep(0.968, 0.996, abs(sin(rBack * 0.95)));
      float angBack = atan(pBack.y, pBack.x) - uSpinAngle;
      float backRays = smoothstep(0.990, 0.999, abs(cos(angBack * 6.0)));
      float backPattern = max(backRings * 0.65, backRays * 0.38) * backZone;
      vec3 backCol = vec3(0.005, 0.008, 0.022) + vec3(0.022, 0.082, 0.235) * backPattern;

      // 3. 28-step interior relief/volumetric raymarch through the user's etched 3D hologram
      vec3 writtenCol = backCol;
      if (inWrittenSpan > 0.002) {
        float tStart = 0.85 / max(-rdInt.z, 0.25);
        float tEnd = 10.6 / max(-rdInt.z, 0.25);
        const int STEPS = 28;
        float dtStep = (tEnd - tStart) / float(STEPS);

        float hit = 0.0;
        float tHitInt = tStart;
        vec4 hitSample = vec4(0.0);
        float glowAcc = 0.0;
        float prevT = tStart;

        for (int i = 0; i < STEPS; i++) {
          float t = tStart + (float(i) + 0.5) * dtStep;
          vec3 q = roInt + rdInt * t;
          float rq = length(q.xy);
          if (rq >= uInnerRadiusMm - 0.2 && rq <= uWrittenRadiusMm + 0.2) {
            vec4 sv = sampleDiscField(q.xy);
            float bVal = sv.r * (1.0 - smoothstep(0.3, 0.7, sv.b));
            float zFront = interiorFrontZ(bVal, sv.a);
            float zBackSlab = zFront - (1.8 + bVal * 2.2);

            glowAcc += bVal * exp(-abs(q.z - zFront) * 0.54) * 0.052;

            if (bVal > 0.045 && q.z <= zFront && q.z >= zBackSlab) {
              float lo = prevT;
              float hi = t;
              for (int rStep = 0; rStep < 5; rStep++) {
                float mid = 0.5 * (lo + hi);
                vec3 qm = roInt + rdInt * mid;
                vec4 svm = sampleDiscField(qm.xy);
                float bm = svm.r * (1.0 - smoothstep(0.3, 0.7, svm.b));
                float zfm = interiorFrontZ(bm, svm.a);
                if (bm > 0.045 && qm.z <= zfm) {
                  hi = mid;
                  hitSample = svm;
                } else {
                  lo = mid;
                }
              }
              tHitInt = hi;
              if (hitSample.r < 0.01) hitSample = sv;
              hit = 1.0;
              break;
            }
          }
          prevT = t;
        }

        if (hit > 0.5) {
          vec3 hitPos = roInt + rdInt * tHitInt;
          const float eps = 0.55;
          vec4 sxP = sampleDiscField(hitPos.xy + vec2(eps, 0.0));
          vec4 sxN = sampleDiscField(hitPos.xy - vec2(eps, 0.0));
          vec4 syP = sampleDiscField(hitPos.xy + vec2(0.0, eps));
          vec4 syN = sampleDiscField(hitPos.xy - vec2(0.0, eps));
          float dzdx = (interiorFrontZ(sxP.r, sxP.a) - interiorFrontZ(sxN.r, sxN.a)) / (2.0 * eps);
          float dzdy = (interiorFrontZ(syP.r, syP.a) - interiorFrontZ(syN.r, syN.a)) / (2.0 * eps);
          vec3 nInt = normalize(vec3(-dzdx * 0.85, -dzdy * 0.85, 1.0));

          float wrapDiff = clamp(dot(nInt, lLocal) * 0.58 + 0.42, 0.0, 1.0);
          float ndvObj = clamp(dot(nInt, -rdInt), 0.0, 1.0);
          float fresObj = pow(1.0 - ndvObj, 2.15);
          float depthFade = exp(hitPos.z * 0.048);
          float grooveScan = 0.85 + 0.15 * sin(hitPos.y * 2.1 + hitPos.z * 1.9 + length(hitPos.xy) * 1.1);

          float holoLuma = pow(clamp(hitSample.r, 0.0, 1.0), 0.76);
          float specPhase = hitSample.g * 0.95 + dot(nInt, lLocal) * 0.34 + ndvObj * 0.26
                          + (-hitPos.z) * 0.065 + length(hitPos.xy) * 0.015 + uSpinAngle * 0.14 + uCameraYaw * 0.16;
          vec3 prism = spectralColor(specPhase);
          vec3 hObj = normalize(lLocal - rdInt);
          float specObj = pow(max(dot(nInt, hObj), 0.0), 38.0);

          vec3 surfLit = prism * (0.24 + wrapDiff * 0.56 + fresObj * 1.05) * holoLuma * depthFade * grooveScan
                       + mix(prism, vec3(0.95, 0.98, 1.0), 0.60) * (specObj * 0.42 * depthFade);
          writtenCol = surfLit + backCol * 0.18;
        }

        vec3 auraTint = spectralColor(length(p) * 0.022 + uTime * 0.08 + uCameraYaw * 0.12);
        writtenCol += auraTint * clamp(glowAcc, 0.0, 1.0) * (hit > 0.5 ? 0.07 : 0.22);

        vec3 mediaBandCol = vec3(0.10, 0.19, 0.36)
                          + vec3(0.18, 0.32, 0.58) * sheen
                          + vec3(0.08, 0.16, 0.30) * grooves;
        writtenCol = mix(writtenCol, mediaBandCol, smoothstep(0.3, 0.7, isMedia));

        // Composite z = 0 polycarbonate clearcoat & spectral bowtie ABOVE the recessed hologram
        writtenCol += bowSpec * (bowtieMask * 0.44) + glassCoat;
      }

      // Celebratory full-disc prismatic shimmer wave upon completion
      if (uStageCode > 2.5 && uStageCode < 3.5 && uCompletionPulse > 0.001) {
        float waveR = mix(uInnerRadiusMm, uOuterRadiusMm + 6.0, uCompletionPulse);
        float wave = exp(-abs(r - waveR) * 0.42) * (1.0 - uCompletionPulse * 0.7);
        writtenCol += spectralColor(r * 0.02 + uTime * 0.4) * wave * 0.78;
      }

      // Recessed calibration cavity glow while preparing / calibrating
      if (uStageCode < 0.5) {
        float prepZone = smoothstep(uInnerRadiusMm - 0.5, uInnerRadiusMm + 1.5, rBack)
                       * (1.0 - smoothstep(uOuterRadiusMm - 1.5, uOuterRadiusMm + 0.5, rBack));
        float prepRings = smoothstep(0.972, 0.996, abs(sin(rBack * 0.95 - uTime * 1.4))) * prepZone;
        blankDye += vec3(0.04, 0.11, 0.30) * prepRings + bowSpec * (bowtieMask * 0.24);
      }

      discCol = mix(blankDye, writtenCol, inWrittenSpan);

      // Active laser write frontier & angular thermal fade trail behind the laser spot
      if (uLaserIntensity > 0.01 && uStageCode < 2.5) {
        float dr = abs(r - uWrittenRadiusMm);
        float ringBand = exp(-dr * dr * 1.45);
        float dTheta = fract((theta - uHeadAngleRad) / TAU + 1.0);
        float trail = exp(-dTheta * 4.2) * ringBand;
        float fineTrack = exp(-dr * 9.0) * 0.55;
        discCol += (laserGlow * (trail * 1.15 + fineTrack * 0.55)
                  + laserCore * exp(-dTheta * 18.0) * exp(-dr * 5.0) * 1.3) * uLaserIntensity;
      }
    } else {
      float rimHighlight = exp(-abs(r - 59.3) * 4.2) * 0.55;
      float bevelSheen = 0.25 + 0.75 * pow(max(0.0, cos(theta - 2.35)), 2.0);
      discCol = vec3(0.12, 0.14, 0.22) + vec3(0.45, 0.52, 0.75) * rimHighlight * bevelSheen;
    }

    discCol += vec3(0.38, 0.46, 0.68) * exp(-abs(r - 58.15) * 6.0) * 0.22;
    col = mix(col, discCol, discEdgeAA);
  }

  // 3. Machined Optical Pickup Sled Rail & Translating Objective Lens
  vec2 perpDir = vec2(-headDir.y, headDir.x);
  vec2 sledP = vec2(dot(p, headDir), dot(p, perpDir));

  if (sledP.x > 21.5 && sledP.x < 68.0) {
    float railDist = min(abs(sledP.y - 4.2), abs(sledP.y + 4.2));
    float railMask = smoothstep(0.85, 0.45, railDist);
    if (railMask > 0.001) {
      float railSpec = 0.35 + 0.65 * exp(-pow((abs(sledP.y) - 4.2) * 2.6, 2.0));
      vec3 railCol = vec3(0.16, 0.18, 0.24) + vec3(0.28, 0.32, 0.42) * railSpec;
      railCol += laserGlow * exp(-abs(sledP.x - uWrittenRadiusMm) * 0.14) * 0.25 * uLaserIntensity;
      col = mix(col, railCol, railMask * 0.82);
    }
  }

  vec2 carriageP = sledP - vec2(uWrittenRadiusMm, 0.0);
  float carriageSDF = sdRoundBox(carriageP, vec2(5.4, 5.8), 1.6);
  float carriageMask = smoothstep(0.35, -0.35, carriageSDF);
  if (carriageMask > 0.001) {
    float bevel = smoothstep(-0.3, -1.6, carriageSDF);
    vec3 chassis = mix(vec3(0.22, 0.25, 0.34), vec3(0.085, 0.095, 0.135), bevel);
    chassis += vec3(0.12, 0.15, 0.22) * smoothstep(4.0, -4.0, carriageP.y) * 0.45;
    float ledSDF = sdRoundBox(carriageP - vec2(3.4, 0.0), vec2(0.55, 2.4), 0.25);
    float ledMask = smoothstep(0.2, -0.1, ledSDF);
    vec3 ledCol = (uStageCode > 2.5 && uStageCode < 3.5) ? vec3(0.20, 0.88, 0.56) : laserGlow;
    chassis = mix(chassis, ledCol * (0.7 + 0.5 * uLaserIntensity), ledMask);
    col = mix(col, chassis, carriageMask * 0.94);
  }

  float lensR = length(carriageP);
  float lensRim = smoothstep(2.9, 2.5, lensR) * smoothstep(1.5, 1.9, lensR);
  float lensGlass = smoothstep(1.85, 1.45, lensR);
  if (lensRim > 0.001) {
    col = mix(col, vec3(0.32, 0.36, 0.46), lensRim * 0.92);
  }
  if (lensGlass > 0.001) {
    vec3 glassCol = vec3(0.08, 0.14, 0.34) + laserGlow * (0.45 + 0.95 * uLaserIntensity);
    col = mix(col, glassCol, lensGlass * 0.95);
  }

  // 4. Additive Laser Beam, Plasma Focal Point & Optical Caustic Flare
  if (uLaserIntensity > 0.01) {
    vec2 diodeOrigin = headDir * 66.0;
    float dBeam = sdSegment(p, diodeOrigin, laserSpot);
    float beamCore = exp(-dBeam * 3.8) * 0.32;
    float beamHalo = exp(-dBeam * 0.95) * 0.12;
    col += (laserCore * beamCore + laserGlow * beamHalo) * uLaserIntensity;

    float coreDot = exp(-distToLaser * distToLaser * 1.15);
    float innerHalo = exp(-distToLaser * 0.52);
    float wideBloom = exp(-distToLaser * 0.13);
    float flareA = exp(-abs(carriageP.x) * 1.6) * exp(-abs(carriageP.y) * 0.18);
    float flareB = exp(-abs(carriageP.y) * 1.6) * exp(-abs(carriageP.x) * 0.18);
    float microFlare = (flareA + flareB) * 0.42;

    col += (vec3(1.0, 0.99, 1.0) * coreDot * 1.45
          + laserCore * (innerHalo * 0.72 + microFlare)
          + laserGlow * wideBloom * 0.42) * uLaserIntensity;
  }

  float vig = 1.0 - dot(bgNdc * vec2(0.42, 0.48), bgNdc * vec2(0.42, 0.48));
  col *= clamp(vig, 0.76, 1.0);
  col = (col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14);
  gl_FragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
`;

const CONTEXT_ATTRIBUTES: WebGLContextAttributes = {
  alpha: false,
  // The fragment shader covers the whole canvas with one triangle.
  antialias: false,
  powerPreference: "high-performance",
  failIfMajorPerformanceCaveat: true,
};

/** Wait this long for "webglcontextrestored" before handing over to the 2D fallback. */
const CONTEXT_RESTORE_TIMEOUT_MS = 3000;

const REDUCED_MOTION_QUERY = "(prefers-reduced-motion: reduce)";

const UNIFORM_NAMES = [
  "uFieldTex",
  "uFieldUMap",
  "uResolution",
  "uTime",
  "uSpinAngle",
  "uWrittenRadiusMm",
  "uInnerRadiusMm",
  "uOuterRadiusMm",
  "uFieldMinMm",
  "uFieldMaxMm",
  "uMediaBandMm",
  "uLaserIntensity",
  "uCompletionPulse",
  "uHeadAngleRad",
  "uStageCode",
  "uIsDvd",
  "uCameraYaw",
  "uCameraPitch",
] as const;

type ChamberUniforms = Record<(typeof UNIFORM_NAMES)[number], WebGLUniformLocation | null>;

interface ChamberResources {
  program: WebGLProgram;
  vs: WebGLShader;
  fs: WebGLShader;
  buf: WebGLBuffer;
  tex: WebGLTexture;
  aPos: number;
  uniforms: ChamberUniforms;
}

/** G byte per studioEngine tint code (all 9 `TINT_HUE_BIAS` tints; unknown codes read neutral). */
const TINT_G_BYTES = Uint8Array.from({ length: 256 }, (_, code) => Math.round(tintPhaseNorm(code) * 255));

/** webgl2 -> webgl -> experimental-webgl; every shader here is GLSL ES 1.00 so it compiles on all three. */
export function acquireChamberContext(canvas: HTMLCanvasElement): WebGLRenderingContext | null {
  const gl = (
    canvas.getContext("webgl2", CONTEXT_ATTRIBUTES) ||
    canvas.getContext("webgl", CONTEXT_ATTRIBUTES) ||
    (canvas.getContext("experimental-webgl", CONTEXT_ATTRIBUTES) as WebGLRenderingContext | null)
  );
  if (!gl) return null;
  // A virtual display can offer WebGL via a CPU rasterizer even when the
  // performance hint is set. Leave the CPU available to the optical encoder.
  // This value stays local and is never logged or saved.
  const info = gl.getExtension("WEBGL_debug_renderer_info");
  if (info) {
    const renderer = String(gl.getParameter(info.UNMASKED_RENDERER_WEBGL));
    if (/SwiftShader|llvmpipe|softpipe|swrast|software rasterizer|Microsoft Basic Render Driver|\bWARP\b/i.test(renderer)) {
      return null;
    }
  }
  return gl;
}

function compileShader(gl: WebGLRenderingContext, type: number, src: string): WebGLShader | null {
  const sh = gl.createShader(type);
  if (!sh) return null;
  gl.shaderSource(sh, src);
  gl.compileShader(sh);
  if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
    if (!gl.isContextLost()) {
      console.warn("BurnChamberWebGL: shader compile failed", gl.getShaderInfoLog(sh));
    }
    gl.deleteShader(sh);
    return null;
  }
  return sh;
}

/** Build program, full-screen triangle buffer and field texture; null (with partial cleanup) on failure. */
function buildChamberResources(gl: WebGLRenderingContext): ChamberResources | null {
  const vs = compileShader(gl, gl.VERTEX_SHADER, VERTEX_SHADER);
  const fs = compileShader(gl, gl.FRAGMENT_SHADER, FRAGMENT_SHADER);
  const program = vs && fs ? gl.createProgram() : null;
  if (!vs || !fs || !program) {
    if (vs) gl.deleteShader(vs);
    if (fs) gl.deleteShader(fs);
    return null;
  }
  gl.attachShader(program, vs);
  gl.attachShader(program, fs);
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    if (!gl.isContextLost()) {
      console.warn("BurnChamberWebGL: program link failed", gl.getProgramInfoLog(program));
    }
    gl.deleteProgram(program);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    return null;
  }
  // Older engines return null here (lib.dom types say non-null); treat that as a build failure.
  const buf: WebGLBuffer | null = gl.createBuffer();
  const tex: WebGLTexture | null = gl.createTexture();
  if (!buf || !tex) {
    if (buf) gl.deleteBuffer(buf);
    if (tex) gl.deleteTexture(tex);
    gl.deleteProgram(program);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    return null;
  }
  gl.bindBuffer(gl.ARRAY_BUFFER, buf);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);

  const uniforms = {} as ChamberUniforms;
  for (const name of UNIFORM_NAMES) {
    uniforms[name] = gl.getUniformLocation(program, name);
  }
  return { program, vs, fs, buf, tex, aPos: gl.getAttribLocation(program, "aPos"), uniforms };
}

function releaseChamberResources(gl: WebGLRenderingContext, res: ChamberResources): void {
  gl.deleteTexture(res.tex);
  gl.deleteBuffer(res.buf);
  gl.deleteProgram(res.program);
  gl.deleteShader(res.vs);
  gl.deleteShader(res.fs);
}

/** Finite, ordered [lo, hi] band or null. */
function normalizeMediaBand(band: [number, number] | null | undefined): [number, number] | null {
  if (!band) return null;
  const [a, b] = band;
  if (!Number.isFinite(a) || !Number.isFinite(b)) return null;
  return a <= b ? [a, b] : [b, a];
}

/**
 * Upload the polar field as RGBA8 (R brightness, G tint spectral phase, B reserved,
 * A depth). Rows are radial bins; columns are the angular bins plus one wrap column on each side
 * (copies of the opposite angular edge). The texture is NPOT, so it must use CLAMP_TO_EDGE with
 * non-mipmapped LINEAR filtering: WebGL1 treats NPOT + REPEAT as incomplete and samples black
 * (Linux WebKitGTK / Mesa / VirGL). The wrap columns make the clamped lookup match REPEAT exactly.
 * Returns the angular bin count for the shader's `uFieldUMap`.
 */
function uploadFieldTexture(gl: WebGLRenderingContext, tex: WebGLTexture, f: ComposedStudioField): number {
  const w = Math.max(1, f.angularBins);
  const h = Math.max(1, f.radialBins);
  const rowTexels = w + 2;
  const pixels = new Uint8Array(rowTexels * h * 4);
  for (let j = 0; j < h; j++) {
    const rowOut = j * rowTexels * 4;
    for (let i = 0; i < w; i++) {
      const k = j * w + i;
      const b = Math.min(1, Math.max(0, f.field[k] ?? 0));
      const dMm = f.depthMap[k] ?? 0;
      const dNorm = Math.min(1, Math.max(0, (dMm + 10) / 20));
      const o = rowOut + (i + 1) * 4;
      pixels[o] = Math.round(b * 255);
      pixels[o + 1] = TINT_G_BYTES[f.tintMap[k] ?? 0];
      pixels[o + 3] = Math.round(dNorm * 255);
    }
    // Left wrap column = last angular bin, right wrap column = first angular bin.
    pixels.copyWithin(rowOut, rowOut + w * 4, rowOut + (w + 1) * 4);
    pixels.copyWithin(rowOut + (w + 1) * 4, rowOut + 4, rowOut + 8);
  }
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, rowTexels, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  return w;
}

// Staging and stopped jobs have no moving parts. A drag can still ease into place.
export function needsChamberFrame(stageCode: number, pitchError: number, yawError: number): boolean {
  return (stageCode !== 4 && stageCode !== 5) || Math.abs(pitchError) > 0.0001 || Math.abs(yawError) > 0.0001;
}

export function BurnChamberWebGL({
  field,
  format,
  writtenRadiusMm,
  innerRadiusMm,
  outerRadiusMm,
  stageCode,
  cameraPitchDeg,
  cameraYawDeg,
  mediaBandMm,
  onFallback,
}: BurnChamberWebGLProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const redrawRef = useRef<(() => void) | null>(null);
  const [failed, setFailed] = useState(false);

  const band = normalizeMediaBand(mediaBandMm);
  const bandLoMm = band?.[0] ?? -1;
  const bandHiMm = band?.[1] ?? -1;
  const stateRef = useRef({
    format,
    writtenRadiusMm,
    innerRadiusMm,
    outerRadiusMm,
    stageCode,
    cameraPitchDeg,
    cameraYawDeg,
    fieldMinMm: field.rMinMm,
    fieldMaxMm: field.rMaxMm,
    bandLoMm,
    bandHiMm,
  });

  stateRef.current = {
    format,
    writtenRadiusMm,
    innerRadiusMm,
    outerRadiusMm,
    stageCode,
    cameraPitchDeg,
    cameraYawDeg,
    fieldMinMm: field.rMinMm,
    fieldMaxMm: field.rMaxMm,
    bandLoMm,
    bandHiMm,
  };

  // Restore from the latest field if the WebGL context is lost.
  const textureInputRef = useRef(field);
  textureInputRef.current = field;

  const onFallbackRef = useRef(onFallback);
  onFallbackRef.current = onFallback;

  const glRef = useRef<WebGLRenderingContext | null>(null);
  const texRef = useRef<WebGLTexture | null>(null);
  /** Angular bins of the uploaded field texture (drives `uFieldUMap`). */
  const texAngularBinsRef = useRef(1);
  const reduceMotionRef = useRef(false);

  // Live prefers-reduced-motion, read by the render loop (mirrors LaserBurnMetalView reduceMotion).
  useEffect(() => {
    if (typeof window.matchMedia !== "function") return;
    const query = window.matchMedia(REDUCED_MOTION_QUERY);
    reduceMotionRef.current = query.matches;
    const onChange = (event: MediaQueryListEvent) => {
      reduceMotionRef.current = event.matches;
    };
    query.addEventListener("change", onChange);
    return () => query.removeEventListener("change", onChange);
  }, []);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const gl = acquireChamberContext(canvas);
    if (!gl) {
      setFailed(true);
      onFallbackRef.current?.();
      return;
    }

    let res = buildChamberResources(gl);
    if (!res) {
      setFailed(true);
      onFallbackRef.current?.();
      return;
    }

    const attachFieldTexture = (resources: ChamberResources) => {
      glRef.current = gl;
      texRef.current = resources.tex;
      texAngularBinsRef.current = uploadFieldTexture(gl, resources.tex, textureInputRef.current);
    };
    attachFieldTexture(res);

    let raf = 0;
    let disposed = false;
    let gaveUp = false;
    let restoreTimer = 0;

    // No restore in time (or a failed rebuild): hand over to the 2D fallback visualizer.
    const giveUp = () => {
      restoreTimer = 0;
      if (disposed || gaveUp) return;
      gaveUp = true;
      cancelAnimationFrame(raf);
      raf = 0;
      setFailed(true);
      onFallbackRef.current?.();
    };

    const handleContextLoss = () => {
      cancelAnimationFrame(raf);
      raf = 0;
      // Every GL handle died with the context; drop them until "webglcontextrestored" rebuilds.
      res = null;
      glRef.current = null;
      texRef.current = null;
      if (!restoreTimer && !gaveUp && !disposed) {
        restoreTimer = window.setTimeout(giveUp, CONTEXT_RESTORE_TIMEOUT_MS);
      }
    };

    let lastNow = performance.now();
    let elapsed = 0;
    let spinAngle = 0;
    let completionTime = 0;
    let smoothRadius = stateRef.current.writtenRadiusMm;
    let smoothPitch = (stateRef.current.cameraPitchDeg * Math.PI) / 180;
    let smoothYaw = (stateRef.current.cameraYawDeg * Math.PI) / 180;

    const renderFrame = (now: number) => {
      raf = 0;
      const r = res;
      if (!r || gl.isContextLost()) {
        // Lost before (or without) the "webglcontextlost" event: stop and wait for a restore.
        if (r) handleContextLoss();
        return;
      }
      const dt = Math.min(0.05, Math.max(0.001, (now - lastNow) / 1000));
      lastNow = now;
      elapsed += dt;

      const s = stateRef.current;
      const reduceMotion = reduceMotionRef.current;
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const targetW = Math.max(1, Math.round(canvas.clientWidth * dpr));
      const targetH = Math.max(1, Math.round(canvas.clientHeight * dpr));
      if (canvas.width !== targetW || canvas.height !== targetH) {
        canvas.width = targetW;
        canvas.height = targetH;
      }

      const targetRadius = s.stageCode === 3 ? s.outerRadiusMm : s.writtenRadiusMm;
      // Stopping the animation must leave the last reported radius on screen.
      if (s.stageCode === 4 || s.stageCode === 5) smoothRadius = targetRadius;
      else smoothRadius += (targetRadius - smoothRadius) * (1 - Math.exp(-dt * 12));

      const targetPitch = (Math.min(68, Math.max(0, s.cameraPitchDeg)) * Math.PI) / 180;
      const targetYaw = (s.cameraYawDeg * Math.PI) / 180;
      const camBlend = Math.min(1, dt * 14);
      smoothPitch += (targetPitch - smoothPitch) * camBlend;
      smoothYaw += (targetYaw - smoothYaw) * camBlend;

      const radialRatio = Math.max(24, smoothRadius) / 36;
      let spinVel =
        s.stageCode === 0
          ? 1.15
          : s.stageCode === 1
            ? Math.min(4.8, Math.max(1.9, 3.2 / radialRatio))
            : s.stageCode === 2
              ? 1.6
              : s.stageCode === 3
                ? 0.42
                : 0;
      if (reduceMotion && spinVel > 0) {
        // LaserBurnMetalView reduceMotion: slow steady spin while writing, near-still otherwise.
        // A stopped/failed disc (spinVel 0) stays still.
        spinVel = s.stageCode === 1 ? 0.35 : 0.08;
      }
      spinAngle = (spinAngle + dt * spinVel) % (Math.PI * 2);

      let laserIntensity = 0;
      if (s.stageCode === 3) {
        completionTime += dt;
        laserIntensity = Math.max(0, 1 - completionTime * 1.8);
      } else {
        completionTime = 0;
        if (s.stageCode === 1) {
          // Reduced motion drops the 47 rad/s write micro-modulation for a steady beam (as on macOS).
          laserIntensity = reduceMotion ? 1 : 0.93 + 0.07 * Math.sin(elapsed * 47);
        } else if (s.stageCode === 0) {
          laserIntensity = 0.45 + 0.25 * Math.sin(elapsed * 5.2);
        } else if (s.stageCode === 2) {
          laserIntensity = 0.55 + 0.2 * Math.sin(elapsed * 7.5);
        }
      }
      const completionPulse = s.stageCode === 3 ? Math.min(1, completionTime / 1.4) : 0;

      const u = r.uniforms;
      const angularBins = texAngularBinsRef.current;

      gl.viewport(0, 0, canvas.width, canvas.height);
      gl.useProgram(r.program);
      gl.bindBuffer(gl.ARRAY_BUFFER, r.buf);
      gl.enableVertexAttribArray(r.aPos);
      gl.vertexAttribPointer(r.aPos, 2, gl.FLOAT, false, 0, 0);

      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, r.tex);
      gl.uniform1i(u.uFieldTex, 0);
      gl.uniform2f(u.uFieldUMap, angularBins / (angularBins + 2), 1 / (angularBins + 2));
      gl.uniform2f(u.uResolution, canvas.width, canvas.height);
      gl.uniform1f(u.uTime, elapsed);
      gl.uniform1f(u.uSpinAngle, spinAngle);
      gl.uniform1f(u.uWrittenRadiusMm, smoothRadius);
      gl.uniform1f(u.uInnerRadiusMm, s.innerRadiusMm);
      gl.uniform1f(u.uOuterRadiusMm, Math.max(s.outerRadiusMm, s.innerRadiusMm));
      gl.uniform1f(u.uFieldMinMm, s.fieldMinMm);
      gl.uniform1f(u.uFieldMaxMm, s.fieldMaxMm);
      gl.uniform2f(u.uMediaBandMm, s.bandLoMm, s.bandHiMm);
      gl.uniform1f(u.uLaserIntensity, laserIntensity);
      gl.uniform1f(u.uCompletionPulse, completionPulse);
      gl.uniform1f(u.uHeadAngleRad, -0.52);
      gl.uniform1f(u.uStageCode, s.stageCode);
      gl.uniform1f(u.uIsDvd, s.format === "dvdr" ? 1.0 : 0.0);
      gl.uniform1f(u.uCameraYaw, smoothYaw);
      gl.uniform1f(u.uCameraPitch, smoothPitch);

      gl.drawArrays(gl.TRIANGLES, 0, 3);
      if (needsChamberFrame(s.stageCode, targetPitch - smoothPitch, targetYaw - smoothYaw)) {
        raf = requestAnimationFrame(renderFrame);
      }
    };

    const redraw = () => {
      if (!raf && res && !disposed && !gaveUp) raf = requestAnimationFrame(renderFrame);
    };
    redrawRef.current = redraw;
    const resize = new ResizeObserver(redraw);
    resize.observe(canvas);

    const onContextLost = (event: Event) => {
      // preventDefault() tells the browser this page can rebuild, so it may fire "webglcontextrestored".
      event.preventDefault();
      handleContextLoss();
    };

    const onContextRestored = () => {
      if (disposed || gaveUp) return;
      window.clearTimeout(restoreTimer);
      restoreTimer = 0;
      const rebuilt = buildChamberResources(gl);
      if (!rebuilt) {
        giveUp();
        return;
      }
      res = rebuilt;
      // Re-upload the latest field into the new texture, then resume the loop.
      attachFieldTexture(rebuilt);
      lastNow = performance.now();
      if (!raf) raf = requestAnimationFrame(renderFrame);
    };

    canvas.addEventListener("webglcontextlost", onContextLost);
    canvas.addEventListener("webglcontextrestored", onContextRestored);
    raf = requestAnimationFrame(renderFrame);

    return () => {
      disposed = true;
      redrawRef.current = null;
      resize.disconnect();
      cancelAnimationFrame(raf);
      window.clearTimeout(restoreTimer);
      canvas.removeEventListener("webglcontextlost", onContextLost);
      canvas.removeEventListener("webglcontextrestored", onContextRestored);
      glRef.current = null;
      texRef.current = null;
      if (res) releaseChamberResources(gl, res);
      res = null;
    };
  }, []);

  useEffect(() => {
    redrawRef.current?.();
  }, [stageCode, cameraPitchDeg, cameraYawDeg, format, writtenRadiusMm, innerRadiusMm, outerRadiusMm, bandLoMm, bandHiMm]);

  // Re-upload when the field changes (skipped while the context is lost;
  // the restore handler uploads the latest inputs itself).
  useEffect(() => {
    const gl = glRef.current;
    const tex = texRef.current;
    if (!gl || !tex || gl.isContextLost()) return;
    texAngularBinsRef.current = uploadFieldTexture(gl, tex, field);
    redrawRef.current?.();
  }, [field]);

  if (failed) return null;

  return (
    <canvas
      ref={canvasRef}
      style={{
        position: "absolute",
        inset: 0,
        width: "100%",
        height: "100%",
        display: "block",
      }}
      aria-label="Real-time interior holographic optical burn visualizer"
    />
  );
}
