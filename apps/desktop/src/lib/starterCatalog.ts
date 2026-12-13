import { CD_CALIBRATION_SPOKE } from "@holodisc/optical/cd";
import type { MacosStarterTemplate, MacosTemplateId } from "./opticalParity";

export const STARTER_CATALOG: readonly Omit<MacosStarterTemplate, "createDocument">[] = [
  {
    id: "cdRWCalibrationSpoke",
    title: CD_CALIBRATION_SPOKE,
    subtitle: "12 clock spokes",
    symbol: "rays",
  },
  {
    id: "moonlitCat",
    title: "Moonlit Cat",
    subtitle: "High-res sleeping cat over a recessed lunar orbit",
    symbol: "cat",
  },
  {
    id: "cyberValkyrie",
    title: "Cyber Valkyrie",
    subtitle: "Chrome android visage & wings over orbital telemetry",
    symbol: "shield",
  },
  {
    id: "celestialDragon",
    title: "Celestial Dragon",
    subtitle: "Imperial dragon coiling over a celestial compass",
    symbol: "flame",
  },
  {
    id: "twinKoi",
    title: "Twin Koi",
    subtitle: "High-res yin-yang sculpted koi in water ribbons",
    symbol: "koi",
  },
  {
    id: "animatedTiltEmblem",
    title: "Phoenix Crest",
    subtitle: "Art Nouveau phoenix turning across 4 tilt views",
    symbol: "sparkles",
    defaultAnimation: {
      mode: "tiltFlipbook",
      preset: "spin",
      frameCount: 4,
      illuminant: "whiteFlashlight",
    },
  },
  {
    id: "merkabaMandala",
    title: "Merkaba Mandala",
    subtitle: "3D Star Tetrahedra floating over Flower of Life",
    symbol: "merkaba",
  },
  {
    id: "metatronCube",
    title: "Metatron's Cube",
    subtitle: "Beveled Metatron's Cube over a 12-fold Seed of Life",
    symbol: "metatron",
  },
  {
    id: "celestialMandala",
    title: "Sacred Torus Lotus",
    subtitle: "12-petal Sacred Lotus over a golden torus vortex",
    symbol: "sun",
  },
  {
    id: "rotating3DDepth",
    title: "3D Rotating Depth",
    subtitle: "6 rotating 3D cube-crystals across 4 tilt views",
    symbol: "rotate3d",
    defaultAnimation: {
      mode: "tiltFlipbook",
      preset: "turn3D",
      frameCount: 4,
      illuminant: "phoneLED",
    },
  },
];

export function lookupMacosTemplateByName(raw: string): MacosTemplateId | null {
  const key = raw.toLowerCase().replace(/[^a-z0-9]/g, "");
  for (const t of STARTER_CATALOG) {
    if (
      t.id.toLowerCase() === key ||
      t.title.toLowerCase().replace(/[^a-z0-9]/g, "") === key
    ) {
      return t.id;
    }
  }
  if (key.includes("cat") || key.includes("kitsune") || key.includes("moonlit")) return "moonlitCat";
  if (key.includes("valkyrie") || key.includes("android") || key.includes("cyber") || key.includes("mech") || key.includes("robot")) {
    return "cyberValkyrie";
  }
  if (key.includes("dragon") || key.includes("wyrm")) return "celestialDragon";
  if (key.includes("koi") || key.includes("fish") || key.includes("yinyang")) return "twinKoi";
  if (key.includes("phoenix") || key.includes("tilt") || key.includes("emblem") || key.includes("wing")) {
    return "animatedTiltEmblem";
  }
  if (key.includes("merkaba") || key.includes("flower") || key.includes("portal")) return "merkabaMandala";
  if (key.includes("metatron") || key.includes("cube") || key.includes("sacred") || key.includes("geometry")) {
    return "metatronCube";
  }
  if (key.includes("lotus") || key.includes("torus") || key.includes("mandala") || key.includes("celestial")) {
    return "celestialMandala";
  }
  if (key.includes("rotating") || key.includes("depth")) return "rotating3DDepth";
  if (key.includes("stereo") || key.includes("showcase")) return "trueStereoV2";
  if (key.includes("vinyl") || key.includes("saturn")) return "merkabaMandala";
  return null;
}
