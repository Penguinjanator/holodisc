import { useEffect, useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import {
  DEFAULT_CAMERA_YAW_DEG,
  LAMP_ELEVATION_MAX_DEG,
  LAMP_ELEVATION_MIN_DEG,
  clampCameraPitchDeg,
  computeCameraOrbitDrag,
  computeDiscCssAngles,
  computeLampDrag,
  formatDiscCssTransform,
  unprojectDiscClientOffset,
} from "../lib/discCameraOrbit";
import { tintWaveShiftNm, wavelengthToRgb } from "../lib/spectralTint";
import type { LayerMove } from "../lib/documentHistory";
import type { ComposedStudioField } from "../lib/studioEngine";
import type { CameraAxisLock, StereoEyePreview, StudioLayer } from "../lib/studioTypes";

interface OpticalDiscCanvasProps {
  cameraReset?: number;
  burnSheetOpen?: boolean;
  field: ComposedStudioField;
  format: DiscFormat;
  tiltDeg: number;
  azimuthDeg: number;
  spinDeg: number;
  cameraPitchDeg: number;
  /** Camera orbit azimuth (deg, macOS `DiscRenderSettings.cameraYawDeg`, default −90°). */
  cameraYawDeg?: number;
  showBowtieGuide: boolean;
  showGridGuide: boolean;
  showGuideOverlay?: boolean;
  cameraLocked: boolean;
  cameraAxisLock?: CameraAxisLock;
  stereoEye?: StereoEyePreview;
  snapEnabled?: boolean;
  layers?: StudioLayer[];
  selectedLayerIds?: string[];
  referencePhotoUrl?: string | null;
  referencePhotoOpacity?: number;
  darkWedgeHalfAngleDeg: number;
  spiralShearTrimDeg: number;
  onCameraChange: (tiltDeg: number, azimuthDeg: number, pitchDeg: number) => void;
  /** Committed at end of a camera orbit drag (matches macOS `cameraYawDeg` & `cameraPitchDeg`). */
  onCameraOrbitChange?: (cameraYawDeg: number, cameraPitchDeg: number) => void;
  onSelectLayer?: (id: string | null, multi?: boolean) => void;
  onLayerMove?: (action: LayerMove) => void;
  /** Studio lamp azimuth (deg), `doc.lightAzimuthDeg`. Default 225 reproduces the classic bench look. */
  lightAzimuthDeg?: number;
  /** Studio lamp elevation (deg, 5…85), `doc.lightElevationDeg`. Default 35 reproduces the classic bench look. */
  lightElevationDeg?: number;
  /** Live lamp updates while Alt+dragging (macOS Option+drag) or middle-button dragging on the disc. */
  onLampChange?: (azimuthDeg: number, elevationDeg: number) => void;
  /** Fired once on pointer-up after an Alt+drag or middle-button lamp gesture. */
  onLampChangeEnd?: () => void;
  /** Mixtape data band in field design radius (mm); hologram content never renders inside it. */
  mediaBandMm?: [number, number] | null;
  /** macOS "Twin ±1 Orders": cyan +1 / magenta −1 diffraction order separation. */
  twinOrders?: boolean;
}

/** macOS `DiscRenderSettings` studio lamp defaults; the canvas look is tuned for this bench. */
const DEFAULT_LAMP_AZIMUTH_DEG = 225;
const DEFAULT_LAMP_ELEVATION_DEG = 35;
/** Logical (CSS px) canvas edge; the backing store is `round(620 · min(2, devicePixelRatio))`. */
const CANVAS_LOGICAL_PX = 620;

/**
 * Per-size raster geometry, built once per backing-store size and reused every frame:
 * - `image` keeps the constant clamping hub and the transparent outside pixels written once,
 * - the live annulus (22.8 mm ≤ r ≤ 60 mm) carries exact per-pixel radius / angle / groove lookups, so the
 *   per-frame loop never calls `Math.hypot` / `Math.atan2` and never touches hub or outside pixels,
 * - per-pixel caches keep everything that does not depend on spin, tilt or the hologram field, so auto-spin,
 *   stereo-eye and layer-drag frames only re-shade the pixels that diffraction light actually reaches.
 * Lookups and caches hold exactly the values the former per-pixel loop computed (pixel-identical output).
 */
interface DiscRasterGeometry {
  size: number;
  image: ImageData;
  /** 32-bit view of `image.data`, used to copy cached RGBA quads in one store. */
  image32: Uint32Array;
  /** RGBA byte offsets (`pixelIndex · 4`) of the live annulus pixels, row-major. */
  offsets: Uint32Array;
  /** Disc radius (mm) per live pixel: `Math.hypot(dx, dy) · mmPerPx`. */
  rMm: Float64Array;
  /** Math angle per live pixel: `atan2(−dy, dx)` (+X = 0, 12 o'clock = +π/2). */
  theta: Float64Array;
  /** Fine concentric optical groove shimmer per live pixel: `sin(rPx · 1.55) · 0.018`. */
  groove: Float64Array;
  /** Lamp sheen per live pixel for `sheenLampRad` (NaN = not filled yet). */
  sheen: Float64Array;
  sheenLampRad: number;
  /**
   * Final RGBA quad per live pixel when no hologram light lands on it (valid for `darkKey`), or — for Mixtape band
   * pixels — the band color (valid for `bandKey`).
   */
  colorCache: Uint32Array;
  darkKey: DiscShadeKey | null;
  bandKey: DiscShadeKey | null;
}

/** Inputs of the spin/field-independent shading terms (compared with `Object.is`). */
interface DiscShadeKey {
  lampRad: number;
  isDvd: boolean;
  lampElevationDeg: number;
  tiltFactor: number;
  rMin: number;
  rMax: number;
  bandLo: number;
  bandHi: number;
}

/** No-hologram color: lamp sheen, DVD-R track shimmer (lamp elevation), groove (field radii), band layout. */
function sameDarkKey(a: DiscShadeKey | null, b: DiscShadeKey): boolean {
  return (
    a !== null &&
    Object.is(a.lampRad, b.lampRad) &&
    a.isDvd === b.isDvd &&
    Object.is(a.lampElevationDeg, b.lampElevationDeg) &&
    Object.is(a.rMin, b.rMin) &&
    Object.is(a.rMax, b.rMax) &&
    Object.is(a.bandLo, b.bandLo) &&
    Object.is(a.bandHi, b.bandHi)
  );
}

/** Mixtape band color: lamp sheen + angle, tilt (iridescent sweep), format and band layout. */
function sameBandKey(a: DiscShadeKey | null, b: DiscShadeKey): boolean {
  return (
    a !== null &&
    Object.is(a.lampRad, b.lampRad) &&
    a.isDvd === b.isDvd &&
    Object.is(a.tiltFactor, b.tiltFactor) &&
    Object.is(a.rMin, b.rMin) &&
    Object.is(a.rMax, b.rMax) &&
    Object.is(a.bandLo, b.bandLo) &&
    Object.is(a.bandHi, b.bandHi)
  );
}

/** Everything the per-pixel disc raster depends on (overlays are drawn separately on top). */
interface DiscRasterParams {
  field: ComposedStudioField;
  isDvd: boolean;
  isCd: boolean;
  tiltFactor: number;
  /** Effective lamp angle (rad): camera orbit azimuth + (studio lamp azimuth − 225°). */
  lampRad: number;
  lampElevationDeg: number;
  spinRad: number;
  shearRad: number;
  /** Mixtape band in field design radius (mm); NaN when there is no band. */
  bandLoMm: number;
  bandHiMm: number;
  twinOrders: boolean;
}

/** Constant clamping hub (7.5 – 22.8 mm) matching the macOS Metal disc polycarbonate look. */
function writeHubPixel(data: Uint8ClampedArray, idx: number, rMm: number): void {
  if (rMm < 14.8) {
    const innerRim = Math.abs(rMm - 7.9) < 0.4 || Math.abs(rMm - 14.5) < 0.45;
    const shade = innerRim ? 92 : 52;
    data[idx] = shade;
    data[idx + 1] = shade + 2;
    data[idx + 2] = shade + 6;
    data[idx + 3] = 245;
  } else {
    const midRim = Math.abs(rMm - 16.4) < 0.4 || Math.abs(rMm - 22.3) < 0.4;
    const shade = midRim ? 64 : 26;
    data[idx] = shade;
    data[idx + 1] = shade + 2;
    data[idx + 2] = shade + 7;
    data[idx + 3] = 250;
  }
}

function buildDiscRasterGeometry(ctx: CanvasRenderingContext2D, size: number): DiscRasterGeometry {
  const image = ctx.createImageData(size, size);
  const data = image.data;
  const cx = size / 2;
  const cy = size / 2;
  const outerPx = size * 0.478;
  const mmPerPx = 60.0 / outerPx;

  // Pass 1: write the constant hub once and count the live annulus pixels.
  // Outside pixels (r > 60 mm or r < 7.5 mm) keep createImageData's transparent zeros forever.
  let live = 0;
  for (let y = 0; y < size; y++) {
    const dy = y - cy;
    for (let x = 0; x < size; x++) {
      const dx = x - cx;
      const rMm = Math.hypot(dx, dy) * mmPerPx;
      if (rMm > 60.0 || rMm < 7.5) continue;
      if (rMm < 22.8) {
        writeHubPixel(data, (y * size + x) * 4, rMm);
        continue;
      }
      live++;
    }
  }

  // Pass 2: exact per-pixel lookups for the live annulus.
  const offsets = new Uint32Array(live);
  const rMmLut = new Float64Array(live);
  const thetaLut = new Float64Array(live);
  const grooveLut = new Float64Array(live);
  let k = 0;
  for (let y = 0; y < size; y++) {
    const dy = y - cy;
    for (let x = 0; x < size; x++) {
      const dx = x - cx;
      const rPx = Math.hypot(dx, dy);
      const rMm = rPx * mmPerPx;
      // Same live predicate as pass 1: !(r > 60 || r < 7.5) && !(r < 22.8).
      if (rMm > 60.0 || rMm < 22.8) continue;
      offsets[k] = (y * size + x) * 4;
      rMmLut[k] = rMm;
      thetaLut[k] = Math.atan2(-dy, dx);
      grooveLut[k] = Math.sin(rPx * 1.55) * 0.018;
      k++;
    }
  }

  return {
    size,
    image,
    image32: new Uint32Array(data.buffer, data.byteOffset, data.length >>> 2),
    offsets,
    rMm: rMmLut,
    theta: thetaLut,
    groove: grooveLut,
    sheen: new Float64Array(live),
    sheenLampRad: Number.NaN,
    colorCache: new Uint32Array(live),
    darkKey: null,
    bandKey: null,
  };
}

function sameRasterParams(a: DiscRasterParams | null, b: DiscRasterParams): boolean {
  return (
    a !== null &&
    a.field === b.field &&
    a.isDvd === b.isDvd &&
    a.isCd === b.isCd &&
    a.twinOrders === b.twinOrders &&
    Object.is(a.tiltFactor, b.tiltFactor) &&
    Object.is(a.lampRad, b.lampRad) &&
    Object.is(a.lampElevationDeg, b.lampElevationDeg) &&
    Object.is(a.spinRad, b.spinRad) &&
    Object.is(a.shearRad, b.shearRad) &&
    Object.is(a.bandLoMm, b.bandLoMm) &&
    Object.is(a.bandHiMm, b.bandHiMm)
  );
}

/**
 * Shade every live annulus pixel of `geometry.image` (hub and outside pixels stay as written at build time).
 * With the default lamp (225° / 35°), no media band and twin orders off this reproduces the classic look exactly.
 */
function renderDiscPixels(geometry: DiscRasterGeometry, p: DiscRasterParams): void {
  const data = geometry.image.data;
  const data32 = geometry.image32;
  const offsets = geometry.offsets;
  const rMmLut = geometry.rMm;
  const thetaLut = geometry.theta;
  const grooveLut = geometry.groove;
  const sheenLut = geometry.sheen;
  const colorCache = geometry.colorCache;
  const count = offsets.length;
  const pxPerMm = (geometry.size * 0.478) / 60.0;

  const field = p.field;
  const fieldArr = field.field;
  const tintArr = field.tintMap;
  const depthArr = field.depthMap;
  const R = field.radialBins;
  const A = field.angularBins;
  const rMin = field.rMinMm;
  const rMax = field.rMaxMm;
  const rSpan = Math.max(1e-6, rMax - rMin);
  const twoPi = Math.PI * 2;

  const isDvd = p.isDvd;
  const tiltFactor = p.tiltFactor;
  const lampRad = p.lampRad;
  const spinRad = p.spinRad;
  const shearRad = p.shearRad;
  const twinOrders = p.twinOrders;
  const bandLo = p.bandLoMm;
  const bandHi = p.bandHiMm;
  const hasBand = bandHi > bandLo;

  // Crisp neutral-slate polycarbonate dark field (matches macOS Metal disc substrate)
  const baseR = isDvd ? 26 : 22;
  const baseG = isDvd ? 27 : 24;
  const baseB = isDvd ? 38 : 34;

  // Studio lamp elevation response, mirroring the DiscRenderer grating equation du = V∥ + L∥ with |L∥| = cos(el).
  // Every factor is exactly neutral at the 35° studio bench, so the default lamp reproduces the classic look.
  const elRad = (p.lampElevationDeg * Math.PI) / 180;
  const el0Rad = (DEFAULT_LAMP_ELEVATION_DEG * Math.PI) / 180;
  // In-plane lamp momentum relative to 35°: a higher lamp blue-shifts the diffracted color, narrows the angular
  // rainbow sweep and widens the bright sweet spot (macOS: "close to the disc axis widens the sweet spot").
  const lampInPlane = Math.cos(elRad) / Math.cos(el0Rad);
  const waveBase = 462 + (lampInPlane - 1) * 48;
  const waveSwing = 95 * lampInPlane;
  const alignExp = 0.52 * lampInPlane;
  // Irradiance on the disc plane (N·L = sin el) relative to 35°: a grazing lamp dims the diffraction orders.
  const elGain = Math.min(1.2, Math.max(0.45, Math.sqrt(Math.sin(elRad) / Math.sin(el0Rad))));

  // Cache validity. A lamp move refreshes the sheen, the no-hologram colors and the band colors together, so
  // every pixel recomputes (and re-caches) its sheen on such a frame.
  const shadeKey: DiscShadeKey = {
    lampRad,
    isDvd,
    lampElevationDeg: p.lampElevationDeg,
    tiltFactor,
    rMin,
    rMax,
    bandLo,
    bandHi,
  };
  const sheenFresh = !Object.is(geometry.sheenLampRad, lampRad);
  const darkFresh = sheenFresh || !sameDarkKey(geometry.darkKey, shadeKey);
  const bandFresh = sheenFresh || !sameBandKey(geometry.bandKey, shadeKey);

  for (let k = 0; k < count; k++) {
    const idx = offsets[k];
    const rMm = rMmLut[k];
    const inField = rMm >= rMin && rMm <= rMax;

    if (hasBand && inField && rMm >= bandLo && rMm <= bandHi) {
      if (!bandFresh) {
        data32[idx >>> 2] = colorCache[k];
        continue;
      }
      const relAngle = thetaLut[k] - lampRad;
      let sheen: number;
      if (sheenFresh) {
        const sheenCos = Math.max(0, Math.cos(relAngle + 0.55));
        sheen = sheenCos > 0 ? Math.pow(sheenCos, 9.0) * 0.22 : 0;
        sheenLut[k] = sheen;
      } else {
        sheen = sheenLut[k];
      }
      // Mixtape data band (macOS DiscRenderer media branch): deep-blue satin dye with fine concentric track
      // texture, a faint iridescent sweep, a lamp-aligned track glow and cyan band edges. Hologram content
      // never renders inside the data band.
      const tracks = Math.sin(rMm * pxPerMm * 2.25);
      const clusters = Math.sin(rMm * 4.2 + Math.sin(rMm * 0.9) * 2.0);
      const sweep = 0.5 + 0.5 * Math.sin(relAngle * 3.0 + tiltFactor * 1.45);
      const iriRgb = wavelengthToRgb(420 + 260 * sweep);
      const ir = iriRgb[0];
      const ig = iriRgb[1];
      const ib = iriRgb[2];
      const iri = 7 + 12 * Math.max(0, Math.cos(relAngle + 0.55));
      const trackGlow = Math.pow(Math.abs(Math.cos(relAngle)), 6.0) * (isDvd ? 1.0 : 0.4);
      const edge = Math.min(rMm - bandLo, bandHi - rMm);
      const edgeT = Math.max(0, Math.min(1, edge / 0.35));
      const edgeW = 1 - edgeT * edgeT * (3 - 2 * edgeT);
      data[idx] = Math.round(12 + sheen * 60 + tracks * 2.5 + clusters * 2.0 + ir * iri + trackGlow * 24 + edgeW * 30);
      data[idx + 1] = Math.round(20 + sheen * 80 + tracks * 3.5 + clusters * 3.0 + ig * iri + trackGlow * 30 + edgeW * 104);
      data[idx + 2] = Math.round(48 + sheen * 150 + tracks * 6.0 + clusters * 5.0 + ib * iri + trackGlow * 40 + edgeW * 138);
      data[idx + 3] = 255;
      colorCache[k] = data32[idx >>> 2];
      continue;
    }

    const theta = thetaLut[k];

    // Hologram field sample (bilinear, spin + spiral shear), deciding whether diffraction light lands here.
    let lit = false;
    let brightness = 0;
    let rNorm = 0;
    let r0 = 0;
    let r1 = 0;
    let tr = 0;
    let a0 = 0;
    let a1 = 0;
    let ta = 0;
    let c00 = 0;
    let c01 = 0;
    let c10 = 0;
    let c11 = 0;
    if (inField) {
      rNorm = (rMm - rMin) / rSpan;
      const rf = Math.max(0, Math.min(R - 1.001, rNorm * (R - 1)));
      r0 = Math.floor(rf);
      r1 = Math.min(R - 1, r0 + 1);
      tr = rf - r0;

      // `raw % 2π` without the float modulo call: inside (−2π, 2π) it is `raw` itself, and one period out it is
      // `raw ∓ 2π`, which is exact by Sterbenz's lemma (2π ≤ |raw| < 4π), so the result is bit-identical.
      const rawTheta = theta - spinRad + shearRad * rNorm * 0.12;
      let sampleTheta: number;
      if (rawTheta > -twoPi && rawTheta < twoPi) sampleTheta = rawTheta;
      else if (rawTheta <= -twoPi && rawTheta > -2 * twoPi) sampleTheta = rawTheta + twoPi;
      else if (rawTheta >= twoPi && rawTheta < 2 * twoPi) sampleTheta = rawTheta - twoPi;
      else sampleTheta = rawTheta % twoPi;
      if (sampleTheta < 0) sampleTheta += twoPi;
      const af = (sampleTheta / twoPi) * A;
      const afFloor = Math.floor(af);
      // af ∈ [0, A]: wrapping the floor by one period equals `% A`.
      a0 = afFloor >= A ? afFloor - A : afFloor;
      a1 = a0 + 1 >= A ? a0 + 1 - A : a0 + 1;
      ta = af - afFloor;

      c00 = r0 * A + a0;
      c01 = r0 * A + a1;
      c10 = r1 * A + a0;
      c11 = r1 * A + a1;

      const f00 = fieldArr[c00];
      const f01 = fieldArr[c01];
      const f10 = fieldArr[c10];
      const f11 = fieldArr[c11];
      // Dark-field fast path: a bilinear blend of four cells ≤ 0.015 can never exceed the 0.015 threshold.
      if (!(f00 <= 0.015 && f01 <= 0.015 && f10 <= 0.015 && f11 <= 0.015)) {
        const b0 = f00 * (1 - ta) + f01 * ta;
        const b1 = f10 * (1 - ta) + f11 * ta;
        brightness = b0 * (1 - tr) + b1 * tr;
        lit = brightness > 0.015;
      }
    }

    // No diffraction light here and the no-hologram color is cached for this lamp: copy it.
    if (!lit && !darkFresh) {
      data32[idx >>> 2] = colorCache[k];
      continue;
    }

    const relAngle = theta - lampRad;

    // Subtle anisotropic light sheen ray across the disc like real BD-R polycarbonate
    let sheen: number;
    if (sheenFresh) {
      const sheenCos = Math.max(0, Math.cos(relAngle + 0.55));
      sheen = sheenCos > 0 ? Math.pow(sheenCos, 9.0) * 0.22 : 0;
      sheenLut[k] = sheen;
    } else {
      sheen = sheenLut[k];
    }

    let rCol: number = baseR;
    let gCol: number = baseG;
    let bCol: number = baseB;
    rCol += sheen * 92;
    gCol += sheen * 76;
    bCol += sheen * 168;

    // DVD-R 0.74 um radial rainbow shimmer
    if (isDvd && rMm >= 24.0 && rMm <= 58.0) {
      const bgWave = 420 + (((Math.cos(relAngle * 2) * 0.5 + 0.5) * 240 + rMm * 3) % 260);
      const bgRgb = wavelengthToRgb(bgWave);
      const br = bgRgb[0];
      const bg = bgRgb[1];
      const bb = bgRgb[2];
      const bgGlow = 0.24 * Math.pow(Math.abs(Math.cos(relAngle)), 1.5) * elGain;
      rCol += br * bgGlow * 165;
      gCol += bg * bgGlow * 165;
      bCol += bb * bgGlow * 170;
    }

    // Sleek outer polycarbonate silver bevel (58.6 - 60.0 mm) matching macOS disc rim
    const rimLift = rMm >= 58.6 ? Math.max(0.25, 1 - Math.abs(rMm - 59.35) / 0.85) * 98 : 0;

    if (darkFresh) {
      // Cache this pixel's no-hologram color (substrate + sheen + shimmer + groove + rim) for later frames.
      let dR = rCol;
      let dG = gCol;
      let dB = bCol;
      if (inField) {
        const groove = grooveLut[k];
        dR += groove * 60;
        dG += groove * 68;
        dB += groove * 88;
      }
      if (rMm >= 58.6) {
        dR = Math.min(255, dR + rimLift);
        dG = Math.min(255, dG + rimLift + 4);
        dB = Math.min(255, dB + rimLift + 12);
      }
      // ImageData is a Uint8ClampedArray: storing an integer clamps it to 0…255 (NaN → 0) exactly like the
      // former explicit Math.max/Math.min clamp.
      data[idx] = Math.round(dR);
      data[idx + 1] = Math.round(dG);
      data[idx + 2] = Math.round(dB);
      data[idx + 3] = 255;
      colorCache[k] = data32[idx >>> 2];
      if (!lit) continue;
    }

    // Diffraction light from the hologram field (only reached when `lit`, which implies `inField`).
    if (p.isCd) {
      const reflectance = brightness * 190;
      rCol += reflectance;
      gCol += reflectance;
      bCol += reflectance;
    } else {
      const nearestIdx = (tr < 0.5 ? r0 : r1) * A + (ta < 0.5 ? a0 : a1);
      const tintCode = tintArr[nearestIdx] ?? 0;
      const z0 = (depthArr[c00] ?? 0) * (1 - ta) + (depthArr[c01] ?? 0) * ta;
      const z1 = (depthArr[c10] ?? 0) * (1 - ta) + (depthArr[c11] ?? 0) * ta;
      const zMm = z0 * (1 - tr) + z1 * tr;
      const sinRel = Math.sin(relAngle);
      const tangentialAlignment = Math.pow(Math.abs(sinRel), alignExp);
      const waveRaw =
        waveBase +
        Math.sin(relAngle * 1.15 + tiltFactor * 1.45 + zMm * 0.045) * waveSwing +
        rNorm * 42 +
        tintWaveShiftNm(tintCode);
      // Indexed reads (not array destructuring) keep the hot loop off the iterator protocol.
      const spectral = wavelengthToRgb(Math.max(400, Math.min(690, waveRaw)));
      let sr = spectral[0];
      let sg = spectral[1];
      let sb = spectral[2];
      if (twinOrders) {
        // macOS "Twin ±1 Orders": the +1 order (positive tangential momentum) glows cyan and the conjugate −1
        // order magenta, each mixed 65% toward its tinted luminance (DiscRenderer twin branch).
        const lum = 0.3 * sr + 0.6 * sg + 0.1 * sb;
        const wPlus = Math.max(0, Math.min(1, 0.5 + sinRel * 3));
        const wMinus = 1 - wPlus;
        const tintR = 0.22 * wPlus + 0.96 * wMinus;
        const tintG = 0.74 * wPlus + 0.31 * wMinus;
        const tintB = 0.97 * wPlus + 0.71 * wMinus;
        sr = sr * 0.35 + tintR * lum * 1.6 * 0.65;
        sg = sg * 0.35 + tintG * lum * 1.6 * 0.65;
        sb = sb * 0.35 + tintB * lum * 1.6 * 0.65;
      }
      const gain = brightness * (0.56 + 0.82 * tangentialAlignment) * elGain;
      // Neutral silver mixes iridescent pastel diffraction with luminous highlight (twin orders keep less white so
      // the cyan / magenta order separation stays readable, like the macOS shader which has no white mix).
      const baseWhiteMix = tintCode === 0 ? 0.36 : 0.14;
      const whiteMix = twinOrders ? baseWhiteMix * 0.4 : baseWhiteMix;
      rCol += (sr * (1 - whiteMix) + whiteMix) * gain * 238;
      gCol += (sg * (1 - whiteMix) + whiteMix) * gain * 238;
      bCol += (sb * (1 - whiteMix) + whiteMix) * gain * 246;
    }

    // Fine concentric optical groove shimmer
    const groove = grooveLut[k];
    rCol += groove * 60;
    gCol += groove * 68;
    bCol += groove * 88;

    if (rMm >= 58.6) {
      rCol = Math.min(255, rCol + rimLift);
      gCol = Math.min(255, gCol + rimLift + 4);
      bCol = Math.min(255, bCol + rimLift + 12);
    }

    data[idx] = Math.round(rCol);
    data[idx + 1] = Math.round(gCol);
    data[idx + 2] = Math.round(bCol);
    data[idx + 3] = 255;
  }

  geometry.sheenLampRad = lampRad;
  if (darkFresh) geometry.darkKey = shadeKey;
  // Without a band every pixel just cached its no-hologram color, so former band colors are gone.
  if (!hasBand) geometry.bandKey = null;
  else if (bandFresh) geometry.bandKey = shadeKey;
}

export function OpticalDiscCanvas({
  cameraReset = 0,
  burnSheetOpen = false,
  field,
  format,
  tiltDeg,
  azimuthDeg,
  spinDeg,
  cameraPitchDeg,
  cameraYawDeg = DEFAULT_CAMERA_YAW_DEG,
  showBowtieGuide,
  showGridGuide,
  showGuideOverlay = false,
  cameraLocked,
  cameraAxisLock,
  stereoEye = "center",
  snapEnabled = true,
  layers = [],
  selectedLayerIds = [],
  referencePhotoUrl = null,
  referencePhotoOpacity = 0.32,
  darkWedgeHalfAngleDeg,
  spiralShearTrimDeg,
  onCameraChange,
  onCameraOrbitChange,
  onSelectLayer,
  onLayerMove,
  lightAzimuthDeg = DEFAULT_LAMP_AZIMUTH_DEG,
  lightElevationDeg = DEFAULT_LAMP_ELEVATION_DEG,
  onLampChange,
  onLampChangeEnd,
  mediaBandMm = null,
  twinOrders = false,
}: OpticalDiscCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const refImgRef = useRef<HTMLImageElement | null>(null);
  const geometryRef = useRef<DiscRasterGeometry | null>(null);
  const lastRasterRef = useRef<DiscRasterParams | null>(null);
  const dragRafRef = useRef<number>(0);
  const [zoom, setZoom] = useState(1);
  useEffect(() => setZoom(1), [cameraReset]);
  const [lampDragActive, setLampDragActive] = useState(false);
  const effectiveAxisLock: CameraAxisLock =
    cameraAxisLock ?? (cameraLocked ? "locked" : "free");
  const dragRef = useRef<
    | {
        mode: "camera";
        pointerId: number;
        x: number;
        y: number;
        yaw: number;
        pitch: number;
        curYaw: number;
        curPitch: number;
        moved: boolean;
      }
    | {
        mode: "layer";
        layerId: string;
        pointerId: number;
        x: number;
        y: number;
        pendingClientX?: number;
        pendingClientY?: number;
        targetEl?: HTMLCanvasElement;
      }
    | {
        mode: "lamp";
        pointerId: number;
        x: number;
        y: number;
        az: number;
        el: number;
        pendingAz?: number;
        pendingEl?: number;
      }
    | null
  >(null);

  useEffect(() => {
    return () => {
      if (dragRafRef.current) {
        cancelAnimationFrame(dragRafRef.current);
        dragRafRef.current = 0;
      }
      if (dragRef.current?.mode === "layer") onLayerMove?.({ type: "cancelMove" });
    };
  }, [onLayerMove]);

  // WebView2 can discard the 2D backing store while Studio is hidden or suspended.
  // Replay the cached raster and guides even when the artwork has not changed.
  const [restoreCount, setRestoreCount] = useState(0);
  useEffect(() => {
    const canvas = canvasRef.current;
    const restore = () => {
      if (!document.hidden) setRestoreCount((count) => count + 1);
    };
    canvas?.addEventListener("contextrestored", restore);
    document.addEventListener("visibilitychange", restore);
    window.addEventListener("pageshow", restore);
    return () => {
      canvas?.removeEventListener("contextrestored", restore);
      document.removeEventListener("visibilitychange", restore);
      window.removeEventListener("pageshow", restore);
    };
  }, []);

  // Sanitized studio lamp + media band primitives (stable effect dependencies).
  const lampAzimuthDeg = Number.isFinite(lightAzimuthDeg) ? lightAzimuthDeg : DEFAULT_LAMP_AZIMUTH_DEG;
  const lampElevationDeg = Number.isFinite(lightElevationDeg)
    ? Math.max(LAMP_ELEVATION_MIN_DEG, Math.min(LAMP_ELEVATION_MAX_DEG, lightElevationDeg))
    : DEFAULT_LAMP_ELEVATION_DEG;
  const bandValid =
    mediaBandMm != null && Number.isFinite(mediaBandMm[0]) && Number.isFinite(mediaBandMm[1]);
  const bandLoMm = bandValid ? Math.min(mediaBandMm[0], mediaBandMm[1]) : Number.NaN;
  const bandHiMm = bandValid ? Math.max(mediaBandMm[0], mediaBandMm[1]) : Number.NaN;

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const size = Math.round(CANVAS_LOGICAL_PX * dpr);
    if (canvas.width !== size || canvas.height !== size) {
      canvas.width = size;
      canvas.height = size;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const cx = size / 2;
    const cy = size / 2;
    const outerPx = size * 0.478;
    const spinRad = (spinDeg * Math.PI) / 180;
    const twoPi = Math.PI * 2;
    // Effective lamp angle: camera orbit azimuth combined with the studio lamp azimuth (225° = classic bench).
    const lampAngleDeg = azimuthDeg + (lampAzimuthDeg - DEFAULT_LAMP_AZIMUTH_DEG);
    const lampRad = (lampAngleDeg * Math.PI) / 180;

    let geometry = geometryRef.current;
    if (!geometry || geometry.size !== size) {
      geometry = buildDiscRasterGeometry(ctx, size);
      geometryRef.current = geometry;
      lastRasterRef.current = null;
    }

    // Stereo eyes no longer fake a color shift here: the app passes the eye's parallax preview field
    // (`composeStudioPreviewField`), and the CSS eye yaw below keeps the camera cue.
    const rasterParams: DiscRasterParams = {
      field,
      isDvd: format === "dvdr",
      isCd: format === "cdr700",
      tiltFactor: tiltDeg / 30.0,
      lampRad,
      lampElevationDeg,
      spinRad,
      shearRad: (spiralShearTrimDeg * Math.PI) / 180,
      bandLoMm,
      bandHiMm,
      twinOrders,
    };
    // Overlay-only updates (selection, guides, lamp indicator) reuse the last shaded raster.
    if (!sameRasterParams(lastRasterRef.current, rasterParams)) {
      renderDiscPixels(geometry, rasterParams);
      lastRasterRef.current = rasterParams;
    }
    ctx.putImageData(geometry.image, 0, 0);

    // Optional radial alignment rings & cardinal ticks
    if (showGridGuide) {
      ctx.save();
      ctx.translate(cx, cy);
      ctx.strokeStyle = "rgba(148, 163, 184, 0.24)";
      ctx.lineWidth = 1 * dpr;
      ctx.setLineDash([4 * dpr, 4 * dpr]);
      for (const ringMm of [24, 34, 41, 50, 58]) {
        ctx.beginPath();
        ctx.arc(0, 0, (ringMm / 60) * outerPx, 0, twoPi);
        ctx.stroke();
      }
      ctx.setLineDash([]);
      ctx.strokeStyle = "rgba(148, 163, 184, 0.2)";
      const rIn = (24 / 60) * outerPx;
      const rOut = (58 / 60) * outerPx;
      for (const aDeg of [0, 90, 180, 270]) {
        const a = (aDeg * Math.PI) / 180;
        ctx.beginPath();
        ctx.moveTo(Math.cos(a) * rIn, Math.sin(a) * rIn);
        ctx.lineTo(Math.cos(a) * rOut, Math.sin(a) * rOut);
        ctx.stroke();
      }
      ctx.restore();
    }

    // Optional Bowtie Sweet-Spot Overlay Guide (12:00 / 6:00 bright arcs vs 3:00 / 9:00 dim wedges)
    if (showBowtieGuide) {
      const wedge = Math.max(18, darkWedgeHalfAngleDeg || 28);
      const rInPx = (24 / 60) * outerPx;
      const rOutPx = (58 / 60) * outerPx;
      ctx.save();
      ctx.translate(cx, cy);
      ctx.fillStyle = "rgba(248, 113, 113, 0.14)";
      ctx.strokeStyle = "rgba(56, 189, 248, 0.55)";
      ctx.lineWidth = 1.5 * dpr;
      ctx.setLineDash([5 * dpr, 4 * dpr]);

      for (const centerDeg of [0, 180]) {
        const a0 = ((centerDeg - wedge) * Math.PI) / 180;
        const a1 = ((centerDeg + wedge) * Math.PI) / 180;
        ctx.beginPath();
        ctx.arc(0, 0, rOutPx, a0, a1);
        ctx.arc(0, 0, rInPx, a1, a0, true);
        ctx.closePath();
        ctx.fill();
        ctx.stroke();
      }
      ctx.restore();
    }

    // Selected-layer / 3D Guide Overlay outlines (matching macOS GuidesOverlay)
    if ((showGuideOverlay || selectedLayerIds.length > 0) && layers.length > 0) {
      ctx.save();
      ctx.translate(cx, cy);
      for (const layer of layers) {
        if (!layer.isVisible) continue;
        const isSel = selectedLayerIds.includes(layer.id);
        if (!isSel && !showGuideOverlay) continue;
        ctx.strokeStyle = isSel ? "rgba(56, 189, 248, 0.85)" : "rgba(148, 163, 184, 0.35)";
        ctx.lineWidth = (isSel ? 1.8 : 1.0) * dpr;
        if (layer.fillMode === "cover" && layer.kind !== "curvedText3D") {
          ctx.setLineDash([5 * dpr, 4 * dpr]);
          ctx.beginPath();
          ctx.arc(0, 0, (57.5 / 60) * outerPx, 0, twoPi);
          ctx.stroke();
        } else {
          const rad = (layer.angleDeg * Math.PI) / 180 + spinRad;
          const rPx = (layer.radiusMm / 60) * outerPx;
          const lx = Math.cos(rad) * rPx;
          const ly = -Math.sin(rad) * rPx;
          const boxR = Math.max(8 * dpr, ((layer.scale || 10) / 60) * outerPx);
          ctx.setLineDash(isSel ? [4 * dpr, 3 * dpr] : [2 * dpr, 4 * dpr]);
          ctx.beginPath();
          ctx.arc(lx, ly, boxR, 0, twoPi);
          ctx.stroke();
          if (isSel) {
            ctx.setLineDash([]);
            ctx.fillStyle = "rgba(56, 189, 248, 0.95)";
            ctx.beginPath();
            ctx.arc(lx, ly, 3.2 * dpr, 0, twoPi);
            ctx.fill();
          }
        }
      }
      ctx.restore();
    }

    // Studio lamp indicator during a lamp drag (Alt or middle button): a warm dot just outside the rim at the
    // effective lamp angle and a short ray toward the hub whose length follows the lamp's in-plane component
    // (shorter = higher lamp).
    if (lampDragActive) {
      const ux = Math.cos(lampRad);
      const uy = -Math.sin(lampRad);
      const elRad = (lampElevationDeg * Math.PI) / 180;
      const rayOut = outerPx * 0.985;
      const rayIn = rayOut - outerPx * (0.04 + 0.14 * Math.cos(elRad));
      const dotR = outerPx + 6 * dpr;
      ctx.save();
      ctx.translate(cx, cy);
      ctx.setLineDash([]);
      ctx.lineCap = "round";
      ctx.lineWidth = 1.5 * dpr;
      ctx.strokeStyle = "rgba(255, 228, 168, 0.6)";
      ctx.beginPath();
      ctx.moveTo(ux * rayIn, uy * rayIn);
      ctx.lineTo(ux * rayOut, uy * rayOut);
      ctx.stroke();
      ctx.fillStyle = "rgba(255, 236, 186, 0.95)";
      ctx.beginPath();
      ctx.arc(ux * dotR, uy * dotR, 3.5 * dpr, 0, twoPi);
      ctx.fill();
      ctx.restore();
    }
  }, [
    field,
    format,
    tiltDeg,
    azimuthDeg,
    spinDeg,
    showBowtieGuide,
    showGridGuide,
    showGuideOverlay,
    layers,
    selectedLayerIds,
    darkWedgeHalfAngleDeg,
    spiralShearTrimDeg,
    lampAzimuthDeg,
    lampElevationDeg,
    bandLoMm,
    bandHiMm,
    twinOrders,
    lampDragActive,
    restoreCount,
    burnSheetOpen,
  ]);

  const clampedPitch = clampCameraPitchDeg(cameraPitchDeg);
  const safeYaw = Number.isFinite(cameraYawDeg) ? cameraYawDeg : DEFAULT_CAMERA_YAW_DEG;
  const cssAngles = computeDiscCssAngles({
    zoom,
    cameraPitchDeg: clampedPitch,
    cameraYawDeg: safeYaw,
    tiltDeg,
    stereoEye,
  });
  const cssTransform = formatDiscCssTransform(cssAngles);

  // Keep imperative drag transform in sync with React props (e.g. Reset Camera or drag returning to origin).
  useEffect(() => {
    if (dragRef.current?.mode === "camera") return;
    if (canvasRef.current) canvasRef.current.style.transform = cssTransform;
    if (refImgRef.current) refImgRef.current.style.transform = cssTransform;
  }, [cssTransform]);

  const clientToDiscMm = (clientX: number, clientY: number, el: HTMLCanvasElement) => {
    // Use the untransformed perspective frame so layer hit-testing stays exact at any orbit/pitch/zoom.
    const frameRect = (el.parentElement ?? el).getBoundingClientRect();
    const cx = frameRect.left + frameRect.width / 2;
    const cy = frameRect.top + frameRect.height / 2;
    const halfPx = (el.offsetWidth || frameRect.width) / 2;
    const outerPx = halfPx * 0.956;
    const sx = clientX - cx;
    const sy = clientY - cy;
    const activeDrag = dragRef.current;
    const activeAngles =
      activeDrag && activeDrag.mode === "camera"
        ? computeDiscCssAngles({
            zoom,
            cameraPitchDeg: activeDrag.curPitch,
            cameraYawDeg: activeDrag.curYaw,
            tiltDeg,
            stereoEye,
          })
        : cssAngles;
    const local = unprojectDiscClientOffset(sx, sy, activeAngles) ?? { u: sx, v: sy };
    const dx = local.u;
    const dy = -local.v; // +Y up
    const rMm = (Math.hypot(dx, dy) / outerPx) * 60.0;
    const rawDeg = ((Math.atan2(dy, dx) * 180) / Math.PI - spinDeg + 720) % 360;
    return { rMm, angleDeg: rawDeg, xMm: (dx / outerPx) * 60.0, yMm: (dy / outerPx) * 60.0 };
  };

  const hitTestRingLayer = (xMm: number, yMm: number): StudioLayer | null => {
    const spinRad = (spinDeg * Math.PI) / 180;
    for (let i = layers.length - 1; i >= 0; i--) {
      const l = layers[i];
      if (!l.isVisible) continue;
      if (l.fillMode === "cover" && l.kind !== "curvedText3D") continue;
      const a = (l.angleDeg * Math.PI) / 180 + spinRad;
      const lx = l.radiusMm * Math.cos(a);
      const ly = l.radiusMm * Math.sin(a);
      const hitR = Math.max(7.5, l.scale * 0.95);
      if (Math.hypot(xMm - lx, yMm - ly) <= hitR) {
        return l;
      }
    }
    return null;
  };

  const applyLiveCameraTransform = (yawDeg: number, pitchDeg: number) => {
    const transform = formatDiscCssTransform(
      computeDiscCssAngles({
        zoom,
        cameraPitchDeg: pitchDeg,
        cameraYawDeg: yawDeg,
        tiltDeg,
        stereoEye,
      }),
    );
    if (canvasRef.current) canvasRef.current.style.transform = transform;
    if (refImgRef.current) refImgRef.current.style.transform = transform;
  };

  const setDraggingVisual = (active: boolean) => {
    canvasRef.current?.classList.toggle("disc-canvas-dragging", active);
    refImgRef.current?.classList.toggle("disc-canvas-dragging", active);
  };

  const cancelPendingDragRaf = () => {
    if (dragRafRef.current) {
      cancelAnimationFrame(dragRafRef.current);
      dragRafRef.current = 0;
    }
  };

  const movePosition = (x: number, y: number, target: HTMLCanvasElement) => {
    const pt = clientToDiscMm(x, y, target);
    let r = Math.max(25, Math.min(55, pt.rMm));
    let a = pt.angleDeg;
    if (snapEnabled) {
      for (const ring of [28, 34, 41, 48, 52]) {
        if (Math.abs(r - ring) < 1.3) r = ring;
      }
      for (const card of [0, 45, 90, 135, 180, 225, 270, 315, 360]) {
        if (Math.abs(a - card) < 3.5) a = card % 360;
      }
    }
    return { radiusMm: Number(r.toFixed(1)), angleDeg: Math.round(a) };
  };

  const endLampDrag = () => {
    setLampDragActive(false);
    onLampChangeEnd?.();
  };

  const finishCameraDrag = (commit: boolean) => {
    const drag = dragRef.current;
    cancelPendingDragRaf();
    setDraggingVisual(false);
    if (drag && drag.mode === "camera" && commit && drag.moved) {
      applyLiveCameraTransform(drag.curYaw, drag.curPitch);
      if (onCameraOrbitChange) {
        onCameraOrbitChange(drag.curYaw, drag.curPitch);
      } else {
        onCameraChange(tiltDeg, azimuthDeg, drag.curPitch);
      }
    }
  };

  const cancelDrag = (pointerId: number) => {
    const drag = dragRef.current;
    if (!drag || drag.pointerId !== pointerId) return;
    if (drag.mode === "camera") finishCameraDrag(true);
    else cancelPendingDragRaf();
    dragRef.current = null;
    if (drag.mode === "layer") onLayerMove?.({ type: "cancelMove" });
    if (drag.mode === "lamp") endLampDrag();
  };

  return (
    <div
      className="disc-perspective-frame"
      onWheel={(e) => {
        if (Math.abs(e.deltaY) < 1) return;
        setZoom((z) => Math.max(0.72, Math.min(2.2, Number((z - e.deltaY * 0.0012).toFixed(3)))));
      }}
      onDoubleClick={() => setZoom(1)}
    >
      {referencePhotoUrl && (
        <img
          ref={refImgRef}
          src={referencePhotoUrl}
          alt="Reference photo tracing guide"
          className="reference-guide-img"
          style={{
            opacity: referencePhotoOpacity,
            transform: cssTransform,
          }}
        />
      )}
      <canvas
        ref={canvasRef}
        className="disc-canvas"
        style={{
          transform: cssTransform,
          ...(lampDragActive ? { cursor: "crosshair" } : {}),
        }}
        onPointerDown={(e) => {
          if (dragRef.current) return;
          const el = e.currentTarget;
          // Alt+drag anywhere on the canvas moves the studio lamp (macOS Option+drag). Middle-button drag does the
          // same, because Xfce, Cinnamon, MATE and KDE Plasma 5 bind Alt+drag to window moves and the press never
          // reaches the web view there. Neither starts a layer drag or a camera drag, and both work even while the
          // camera axes are locked.
          const middleDrag = e.pointerType === "mouse" && e.button === 1;
          if ((e.altKey || middleDrag) && onLampChange) {
            // Stop middle-click autoscroll (WebView2) and primary-selection paste (WebKitGTK).
            if (middleDrag) e.preventDefault();
            el.setPointerCapture(e.pointerId);
            dragRef.current = {
              mode: "lamp",
              pointerId: e.pointerId,
              x: e.clientX,
              y: e.clientY,
              az: lampAzimuthDeg,
              el: lampElevationDeg,
            };
            setLampDragActive(true);
            return;
          }
          const pt = clientToDiscMm(e.clientX, e.clientY, el);
          const hit = !e.altKey ? hitTestRingLayer(pt.xMm, pt.yMm) : null;
          if (hit && onSelectLayer) {
            onSelectLayer(hit.id, e.ctrlKey || e.metaKey || e.shiftKey);
            if (onLayerMove) {
              el.setPointerCapture(e.pointerId);
              dragRef.current = { mode: "layer", layerId: hit.id, pointerId: e.pointerId, x: e.clientX, y: e.clientY };
              onLayerMove({ type: "beginMove", id: hit.id });
              return;
            }
          }
          if (effectiveAxisLock === "locked") {
            if (!hit && pt.rMm > 60.5 && onSelectLayer) onSelectLayer(null, false);
            return;
          }
          el.setPointerCapture(e.pointerId);
          setDraggingVisual(true);
          dragRef.current = {
            mode: "camera",
            pointerId: e.pointerId,
            x: e.clientX,
            y: e.clientY,
            yaw: safeYaw,
            pitch: clampedPitch,
            curYaw: safeYaw,
            curPitch: clampedPitch,
            moved: false,
          };
        }}
        onPointerMove={(e) => {
          const drag = dragRef.current;
          if (!drag || drag.pointerId !== e.pointerId) return;
          if (drag.mode === "lamp") {
            if (!onLampChange) return;
            const dx = e.clientX - drag.x;
            const dy = e.clientY - drag.y;
            const next = computeLampDrag({ az: drag.az, el: drag.el }, dx, dy);
            drag.pendingAz = next.az;
            drag.pendingEl = next.el;
            if (!dragRafRef.current) {
              dragRafRef.current = requestAnimationFrame(() => {
                dragRafRef.current = 0;
                const d = dragRef.current;
                if (d && d.mode === "lamp" && d.pendingAz !== undefined && d.pendingEl !== undefined) {
                  onLampChange(d.pendingAz, d.pendingEl);
                }
              });
            }
            return;
          }
          if (drag.mode === "layer" && onLayerMove) {
            if (drag.pendingClientX === undefined && Math.hypot(e.clientX - drag.x, e.clientY - drag.y) <= 3) return;
            drag.pendingClientX = e.clientX;
            drag.pendingClientY = e.clientY;
            drag.targetEl = e.currentTarget;
            if (!dragRafRef.current) {
              dragRafRef.current = requestAnimationFrame(() => {
                dragRafRef.current = 0;
                const d = dragRef.current;
                if (
                  !d ||
                  d.mode !== "layer" ||
                  d.pendingClientX === undefined ||
                  d.pendingClientY === undefined ||
                  !d.targetEl
                ) {
                  return;
                }
                onLayerMove({
                  type: "previewMove", id: d.layerId,
                  ...movePosition(d.pendingClientX, d.pendingClientY, d.targetEl),
                });
              });
            }
            return;
          }
          if (drag.mode === "camera") {
            const dx = e.clientX - drag.x;
            const dy = e.clientY - drag.y;
            if (Math.hypot(dx, dy) > 3) drag.moved = true;
            const next = computeCameraOrbitDrag(
              { cameraYawDeg: drag.yaw, cameraPitchDeg: drag.pitch },
              dx,
              dy,
              effectiveAxisLock,
            );
            drag.curYaw = next.cameraYawDeg;
            drag.curPitch = next.cameraPitchDeg;
            // Apply GPU transform directly in rAF (zero React re-render or CPU re-raster while dragging).
            if (!dragRafRef.current) {
              dragRafRef.current = requestAnimationFrame(() => {
                dragRafRef.current = 0;
                const d = dragRef.current;
                if (d && d.mode === "camera") {
                  applyLiveCameraTransform(d.curYaw, d.curPitch);
                }
              });
            }
          }
        }}
        onPointerUp={(e) => {
          const drag = dragRef.current;
          if (!drag || drag.pointerId !== e.pointerId) return;
          if (drag && drag.mode === "lamp") {
            cancelPendingDragRaf();
            if (drag.pendingAz !== undefined && drag.pendingEl !== undefined && onLampChange) {
              onLampChange(drag.pendingAz, drag.pendingEl);
            }
            if (e.currentTarget.hasPointerCapture(e.pointerId)) {
              e.currentTarget.releasePointerCapture(e.pointerId);
            }
            dragRef.current = null;
            endLampDrag();
            return;
          }
          if (drag?.mode === "layer") {
            cancelPendingDragRaf();
            // The final move can still be queued when the button is released.
            if (Math.hypot(e.clientX - drag.x, e.clientY - drag.y) > 3) {
              onLayerMove?.({
                type: "finishMove", id: drag.layerId,
                ...movePosition(e.clientX, e.clientY, e.currentTarget),
              });
            } else {
              onLayerMove?.({ type: "cancelMove" });
            }
          } else if (drag && drag.mode === "camera") {
            const wasMoved = drag.moved;
            finishCameraDrag(true);
            if (!wasMoved && onSelectLayer) {
              const pt = clientToDiscMm(e.clientX, e.clientY, e.currentTarget);
              if (pt.rMm > 59.5 || pt.rMm < 24.0) onSelectLayer(null, false);
            }
          } else {
            cancelPendingDragRaf();
            setDraggingVisual(false);
          }
          if (e.currentTarget.hasPointerCapture(e.pointerId)) {
            e.currentTarget.releasePointerCapture(e.pointerId);
          }
          dragRef.current = null;
        }}
        onLostPointerCapture={(e) => cancelDrag(e.pointerId)}
        onPointerCancel={(e) => {
          cancelDrag(e.pointerId);
          if (e.currentTarget.hasPointerCapture(e.pointerId)) {
            e.currentTarget.releasePointerCapture(e.pointerId);
          }
        }}
      />
      {zoom !== 1 && (
        <button
          type="button"
          className="zoom-reset-badge"
          onClick={() => setZoom(1)}
          title="Reset canvas zoom"
        >
          {Math.round(zoom * 100)}%
        </button>
      )}
    </div>
  );
}
