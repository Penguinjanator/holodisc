import { parseStock } from "@holodisc/optical/bdStock";
import { closeIsoStream } from "../tauriBridge";

export async function discardTestImage(path: string) {
  const { invoke } = await import("@tauri-apps/api/core");
  return invoke<void>("discard_calibration_image", { path });
}

// One outstanding binary write at a time. Never replay a failed write as
// JSON since a partial write would shift the rest of the optical pattern.
export async function prepareTestImage(stock: string, signal: AbortSignal, progress: (fraction: number) => void) {
  const { makeDriveTest, driveTestClusters } = await import("@holodisc/optical/driveTest");
  const { invoke } = await import("@tauri-apps/api/core");
  const batch = makeDriveTest(parseStock(stock));
  signal.throwIfAborted();
  const path = await invoke<string>("begin_calibration_image");
  try {
    const headers = { "x-iso-path": encodeURIComponent(path) };
    for (let start = 0; start < driveTestClusters; start += 16) {
      signal.throwIfAborted();
      await invoke("write_iso_chunk_raw", batch(start), { headers });
      if (start % 256 === 0) progress(start / driveTestClusters);
    }
    await closeIsoStream(path);
    signal.throwIfAborted();
    progress(1);
    return path;
  } catch (error) {
    await discardTestImage(path);
    throw error;
  }
}
