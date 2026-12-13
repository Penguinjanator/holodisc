import { STARTER_CATALOG } from "./starterCatalog";
import { createShapeLayer } from "./studioEngine";
import { getSculptedStarterMesh, type SculptedStarterMeshId } from "./starterMeshes";
import type { SpectralTint, StudioDocument, StudioLayer } from "./studioTypes";
import {
  baseStudioDocument, buildCalibrationArcSegmentMesh, buildExtendedShapeMesh,
  buildStereoDepthReticleMesh, createCdCalibrationDocument,
  type MacosStarterTemplate, type MacosTemplateId,
} from "./opticalParity";

function createCoverMeshLayer(
  meshId: SculptedStarterMeshId,
  opts: {
    coverZoom: number;
    coverOffsetXMm?: number;
    coverOffsetYMm?: number;
    depthScale: number;
    zOffsetMm: number;
    carrierPeriodUm: number;
    spectralTint: SpectralTint;
  },
): StudioLayer {
  const mesh = getSculptedStarterMesh(meshId);
  return createShapeLayer("crystal", {
    name: mesh.name,
    customMesh: mesh,
    fillMode: "cover",
    coverZoom: opts.coverZoom,
    coverOffsetXMm: opts.coverOffsetXMm ?? 0,
    coverOffsetYMm: opts.coverOffsetYMm ?? 0,
    radiusMm: 41.0,
    angleDeg: 90,
    scale: 12.0,
    rotationDeg: 0,
    yaw3DDeg: 0,
    pitch3DDeg: 0,
    roll3DDeg: 0,
    depthScale: opts.depthScale,
    zOffsetMm: opts.zOffsetMm,
    carrierPeriodUm: opts.carrierPeriodUm,
    spectralTint: opts.spectralTint,
  });
}

export function createDocumentFromMacosTemplate(
  id: MacosTemplateId,
  title = "HOLODISC",
): StudioDocument {
  const cleanTitle = title.trim() || "HOLODISC";
  switch (id) {
    case "cdRWCalibrationSpoke": {
      return createCdCalibrationDocument();
    }
    case "moonlitCat":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("moonlit_cat", {
            coverZoom: 0.5477,
            coverOffsetXMm: -16.033,
            coverOffsetYMm: 2.112,
            depthScale: 0.96,
            zOffsetMm: -2.0,
            carrierPeriodUm: 0.98,
            spectralTint: "prismNebula",
          }),
          createCoverMeshLayer("backdrop_lunar_orbital", {
            coverZoom: 0.848,
            coverOffsetXMm: 0.696,
            coverOffsetYMm: 0.0,
            depthScale: 2.586,
            zOffsetMm: -5.2,
            carrierPeriodUm: 0.78,
            spectralTint: "electricBlue",
          }),
        ],
      });

    case "cyberValkyrie":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("cyber_valkyrie", {
            coverZoom: 0.8361,
            coverOffsetXMm: 0.001,
            coverOffsetYMm: 2.626,
            depthScale: 0.92,
            zOffsetMm: -2.0,
            carrierPeriodUm: 0.78,
            spectralTint: "electricBlue",
          }),
          createCoverMeshLayer("backdrop_cyber_halo", {
            coverZoom: 0.944,
            depthScale: 2.874,
            zOffsetMm: -5.2,
            carrierPeriodUm: 1.04,
            spectralTint: "neutral",
          }),
        ],
      });

    case "celestialDragon":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("celestial_dragon", {
            coverZoom: 0.8289,
            coverOffsetXMm: 0.374,
            coverOffsetYMm: -0.53,
            depthScale: 0.92,
            zOffsetMm: -2.0,
            carrierPeriodUm: 0.92,
            spectralTint: "emerald",
          }),
          createCoverMeshLayer("backdrop_eclipse_compass", {
            coverZoom: 0.975,
            depthScale: 2.351,
            zOffsetMm: -5.2,
            carrierPeriodUm: 1.12,
            spectralTint: "prismSolar",
          }),
        ],
      });

    case "twinKoi":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("twin_koi", {
            coverZoom: 0.8438,
            coverOffsetXMm: 0.079,
            coverOffsetYMm: -0.297,
            depthScale: 1.078,
            zOffsetMm: -4.0,
            carrierPeriodUm: 1.02,
            spectralTint: "prismSolar",
          }),
        ],
      });

    case "animatedTiltEmblem":
      return baseStudioDocument({
        title: cleanTitle,
        renderStyle: "sculpted3D",
        layers: [
          createCoverMeshLayer("phoenix_crest", {
            coverZoom: 0.8769,
            coverOffsetXMm: 0.227,
            coverOffsetYMm: 0.78,
            depthScale: 1.079,
            zOffsetMm: -4.0,
            carrierPeriodUm: 1.12,
            spectralTint: "prismSolar",
          }),
        ],
      });

    case "merkabaMandala":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("sacred_merkaba_crown", {
            coverZoom: 0.814,
            depthScale: 2.707,
            zOffsetMm: 0.6,
            carrierPeriodUm: 1.12,
            spectralTint: "prismSolar",
          }),
          createCoverMeshLayer("sacred_horizon_rings", {
            coverZoom: 0.974,
            depthScale: 2.155,
            zOffsetMm: -0.45,
            carrierPeriodUm: 1.0,
            spectralTint: "neutral",
          }),
          createCoverMeshLayer("sacred_flower_lattice", {
            coverZoom: 0.96,
            depthScale: 6.911,
            zOffsetMm: -5.6,
            carrierPeriodUm: 0.92,
            spectralTint: "emerald",
          }),
        ],
      });

    case "metatronCube":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("sacred_metatron_fg", {
            coverZoom: 0.8528,
            depthScale: 2.793,
            zOffsetMm: 0.8,
            carrierPeriodUm: 0.78,
            spectralTint: "electricBlue",
          }),
          createCoverMeshLayer("sacred_metatron_bg", {
            coverZoom: 0.953,
            depthScale: 7.24,
            zOffsetMm: -5.2,
            carrierPeriodUm: 0.98,
            spectralTint: "prismNebula",
          }),
        ],
      });

    case "celestialMandala":
      return baseStudioDocument({
        title: cleanTitle,
        layers: [
          createCoverMeshLayer("sacred_lotus_fg", {
            coverZoom: 0.955,
            depthScale: 4.289,
            zOffsetMm: 0.8,
            carrierPeriodUm: 1.08,
            spectralTint: "warmGold",
          }),
          createCoverMeshLayer("sacred_torus_vortex", {
            coverZoom: 0.963,
            depthScale: 2.933,
            zOffsetMm: -5.2,
            carrierPeriodUm: 0.86,
            spectralTint: "prismSpectrum",
          }),
        ],
      });

    case "rotating3DDepth": {
      const showcaseTitle = cleanTitle === "HOLODISC" ? "HOLODISC_3D_DEPTH_V1" : cleanTitle;
      const cubeCrystal = buildExtendedShapeMesh("cubeCrystal");
      const layers: StudioLayer[] = [];

      for (const [label, radius] of [
        ["Inner Frame Ring", 25.5],
        ["Outer Frame Ring", 56.5],
      ] as const) {
        const segmentScale = (radius * Math.PI) / 12.0 * 1.01;
        const halfHeight = 0.28 / segmentScale;
        layers.push(
          createShapeLayer("sealRing", {
            name: label,
            customMesh: buildCalibrationArcSegmentMesh(1.0, halfHeight, 0.04, 12),
            radiusMm: radius,
            angleDeg: 15,
            scale: segmentScale,
            depthScale: 0.4,
            curveAroundDisc: true,
            curveStrength: 1.0,
            carrierPeriodUm: 0.9,
            symmetryMode: "radial",
            repeatCount: 12,
          }),
        );
      }

      for (let k = 0; k < 6; k++) {
        const angle = k * 60;
        layers.push(
          createShapeLayer("cubeCrystal", {
            name: `3D Cube Crystal ${k + 1} (${angle}°)`,
            customMesh: cubeCrystal,
            radiusMm: 41.0,
            angleDeg: angle,
            scale: 9.5,
            rotationDeg: 0,
            yaw3DDeg: angle,
            pitch3DDeg: 22.0,
            roll3DDeg: 0,
            depthScale: 1.6,
            curveAroundDisc: false,
            carrierPeriodUm: 1.19,
          }),
        );
      }

      return baseStudioDocument({
        title: showcaseTitle,
        views: 1,
        lightElevationDeg: 46,
        lightAzimuthDeg: 225,
        renderStyle: "sculpted3D",
        layers,
      });
    }

    case "trueStereoV2": {
      const showcaseTitle = cleanTitle === "HOLODISC" ? "HOLODISC_STEREO_V2" : cleanTitle;
      return baseStudioDocument({
        title: showcaseTitle,
        views: 1,
        lightElevationDeg: 46,
        lightAzimuthDeg: 225,
        renderStyle: "stereoParallax3D",
        stereoViewPreset: "ultraBrightPair",
        layers: [
          createShapeLayer("sealRing", {
            name: "Depth Anchor Reticle (z = 0)",
            customMesh: buildStereoDepthReticleMesh(),
            radiusMm: 41.0,
            angleDeg: 90.0,
            scale: 11.2,
            rotationDeg: 0,
            depthScale: 0.25,
            zOffsetMm: -0.0112,
            curveAroundDisc: false,
            carrierPeriodUm: 0.9,
          }),
          createShapeLayer("cubeCrystal", {
            name: "True Stereo Cube Crystal",
            customMesh: buildExtendedShapeMesh("cubeCrystal"),
            radiusMm: 41.0,
            angleDeg: 90.0,
            scale: 6.2,
            rotationDeg: 0,
            yaw3DDeg: 28.0,
            pitch3DDeg: 20.0,
            roll3DDeg: 0,
            depthScale: 1.6,
            zOffsetMm: -14.0,
            curveAroundDisc: false,
            carrierPeriodUm: 1.19,
          }),
        ],
      });
    }
  }
}

export const MACOS_STARTER_TEMPLATES: readonly MacosStarterTemplate[] = /* @__PURE__ */ STARTER_CATALOG.map((item) => ({
  ...item,
  createDocument: (title?: string) => createDocumentFromMacosTemplate(item.id, title),
}));
