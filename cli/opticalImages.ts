import { readFileSync, statSync } from "node:fs";
import { driveTest, driveTestClusters } from "./driveTest";
import { bdGeometry, parseStock } from "../core/optical/bdStock";
import { FULL_DISC_CLUSTERS } from "../core/optical/isoWriter";
import { modelMesh } from "../core/optical/multiview";
import { str, type Flags } from "./args";
import { compileSolid } from "./solid";
import { solidTriangles } from "./triangles";
import { ba5, calibrationClusters, experimentalCluster } from "./parallaxDisc";
import { makePupilAtlas } from "./pupilAtlas";
import { stageExperimentalImage } from "./experimental";

// Explicit offline branch only. Never hand off to a burner.
export function experimentalBA5(flags: Flags) {
  const calibration = flags.calibration === true;
  const allowed = calibration ? ["calibration", "out"] : ["input", "slip-um-per-turn", "shear", "out"];
  const output = str(flags, "out", "");
  if (!output.endsWith(".iso") || Object.keys(flags).some((key) => !allowed.includes(key)))
    throw new Error("Specify --calibration or a recipe with explicit registration trim and a new --out file");
  let atlas: ReturnType<typeof makePupilAtlas> | undefined;
  const rawShear = str(flags, "shear", "0").trim();
  if (flags.shear === true || !rawShear) throw new Error("Missing --shear value");
  const shear = Number(rawShear);
  const geometry = shear === 0 ? ba5 : bdGeometry("cmcmagBA5", shear);
  let slip = 0;
  if (!calibration) {
    const raw = str(flags, "slip-um-per-turn", "").trim();
    slip = Number(raw);
    if (!raw || !Number.isFinite(slip) || Math.abs(slip) > 0.2)
      throw new Error("Set --slip-um-per-turn between -0.20 and 0.20");
    const path = str(flags, "input", "");
    if (!path || statSync(path).size > 16 * 1024 * 1024)
      throw new Error("Expected a solid recipe up to 16 MiB");
    const solid = compileSolid(JSON.parse(readFileSync(path, "utf8")), modelMesh);
    atlas = makePupilAtlas(solidTriangles(solid));
  }
  const clusters = calibration ? calibrationClusters : FULL_DISC_CLUSTERS;
  const file = stageExperimentalImage(output, clusters, (i) => experimentalCluster(i, atlas, slip, geometry));
  console.log(
    JSON.stringify(
      {
        ...file,
        experimental: true,
        media: "cmcmagBA5",
        calibration,
        shearDegrees: shear,
        pitchUm: geometry.pitchMm * 1000,
        outerRadiusMm: geometry.radiusAfterClusters(clusters),
        slipUmPerTurn: slip,
      },
      null,
      2,
    ),
  );
}

export function driveTestImage(flags: Flags) {
  const plan = flags.plan === true;
  const output = str(flags, "out", "");
  if (
    Object.keys(flags).some((key) => !["stock", plan ? "plan" : "out"].includes(key)) ||
    (!plan && !output.endsWith(".iso"))
  )
    throw new Error("Specify --stock NAME and either --plan or a new --out file.iso");
  const { guide, generate } = driveTest(parseStock(str(flags, "stock", "")));
  const scratch = new Uint8Array(65536);
  const image = plan ? {} : stageExperimentalImage(output, driveTestClusters, (i) => generate(i, scratch));
  console.log(JSON.stringify({ ...guide, ...image }, null, 2));
}
