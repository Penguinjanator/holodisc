import { useEffect, useMemo, useState } from "react";
import { edgeCorrection, readProfile, saveProfile, validSettings } from "../lib/driveProfiles";
import { analyzeDrivePhoto } from "@holodisc/optical/photo";
import type { OpticalImageTag } from "../tauriBridge";
import type { MediaPreset } from "../lib/studioTypes";

export function useDriveCalibration(key: string | null, mediaPreset: MediaPreset, spiralShearTrimDeg: number, fullStereo: boolean) {
  const [manual, setManual] = useState<string | null>(null);
  useEffect(() => { setManual(null); }, [key]);
  const [version, setVersion] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const saved = useMemo(() => {
    if (!key) return null;
    try { return readProfile(localStorage, key); } catch { return null; }
  }, [key, version]);
  const estimate = !saved && edgeCorrection(key, {mediaPreset, spiralShearTrimDeg}, fullStereo);
  const active = manual === key ? null : saved ?? (estimate || null);

  if (!key) return { active: null, panel: null };
  const settings = { mediaPreset, spiralShearTrimDeg };
  function update(forget: boolean, confirmed: boolean) {
    if (!key) return;
    try {
      if (forget) localStorage.removeItem(key);
      else saveProfile(localStorage, key, settings, confirmed);
      setManual(null);
      setError(null);
      setVersion((previous) => previous + 1);
    } catch { setError(key); }
  }
  const preset = active?.mediaPreset ?? mediaPreset;
  const panel = (
    <div className="burn-cal-block">
      <div className="field-header">
        <strong>Drive calibration</strong>
        <span>{preset === "sonyBD" ? "Standard" : preset} · {active?.spiralShearTrimDeg ?? spiralShearTrimDeg}°</span>
      </div>
      {estimate && <div className="burn-cal-btns">
        <span>Camera suggestion · −10° · BP71N · 2×</span>
        <button type="button" className="btn btn-compact" onClick={() => setManual(active ? key : null)}>
          {active ? "Use project settings" : "Camera suggestion"}
        </button>
      </div>}
      {saved && <>
        <span>Saved on this device for this drive, firmware, media and speed.</span>
        <div className="burn-cal-btns">
          <button type="button" className="btn btn-compact" onClick={() => setManual(active ? key : null)}>
            {active ? "Use project settings" : "Use saved settings"}
          </button>
          <button type="button" className="btn btn-compact" onClick={() => update(true, false)}>Forget profile</button>
        </div>
      </>}
      {!active && validSettings(settings) && (
        <details>
          <summary>Save profile</summary>
          <p>Test one disc with the HoloDisc CLI</p>
          <code style={{ overflowWrap: "anywhere" }}>drive-test --stock {mediaPreset === "sonyBD" ? "standard" : mediaPreset} --out test.iso</code>
          <p>1–5 bars means −12°, −6°, −3°, 0° and 6°.</p>
          <ConfirmProfile key={JSON.stringify([key, mediaPreset, spiralShearTrimDeg])} save={(visible) => update(false, visible)} />
        </details>
      )}
      {error === key && <span role="alert">Could not save calibration on this device.</span>}
    </div>
  );
  return { active, panel };
}

function ConfirmProfile({ save }: { save: (visible: boolean) => void }) {
  const [visible, setVisible] = useState(false);
  return (
    <div className="burn-cal-btns">
      <label>
        <input type="checkbox" checked={visible} onChange={(e) => setVisible(e.target.checked)} />
        I saw a clear image with these settings
      </label>
      <button type="button" className="btn btn-compact" disabled={!visible} onClick={() => save(visible)}>Save profile</button>
    </div>
  );
}

export type DriveTestResult = { key: string | null; mediaPreset: MediaPreset; tag?: OpticalImageTag };

// Keep the photograph local. Bound the scratch space even for a high-resolution phone camera.
async function analyzePhoto(file: File) {
  const bitmap = await createImageBitmap(file);
  try {
    if (bitmap.width !== bitmap.height || bitmap.width < 640)
      throw new Error("Use a square crop of the full disc at least 640 pixels wide.");
    const size = Math.min(bitmap.width, 1536);
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = size;
    const context = canvas.getContext("2d");
    if (!context) throw new Error("Could not read the photo.");
    context.drawImage(bitmap, 0, 0, size, size);
    const { data } = context.getImageData(0, 0, size, size);
    const pixels = new Uint8Array(size * size);
    for (let i = 0; i < pixels.length; i++) {
      const o = 4 * i;
      pixels[i] = (54 * data[o] + 183 * data[o + 1] + 19 * data[o + 2]) >> 8;
    }
    return analyzeDrivePhoto(pixels, size, size);
  } finally {
    bitmap.close();
  }
}

export function RecordDriveTest({ result }: { result: DriveTestResult }) {
  const [trim, setTrim] = useState("");
  const [suggestion, setSuggestion] = useState<number | null>(null);
  const [reading, setReading] = useState(false);
  async function recommend(photo: File) {
    setTrim("");
    setReading(true);
    setSuggestion(null);
    setMessage("");
    try {
      const { fittedTrimDegrees: trimDegrees, bars, confidence } = await analyzePhoto(photo);
      setSuggestion(trimDegrees);
      setTrim(String(trimDegrees));
      setMessage(`Group ${bars} · ${trimDegrees}° · ${Math.round(confidence * 100)}% confidence. Check the suggested group under a small white light before saving.`);
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "Could not read the photo.");
    } finally {
      setReading(false);
    }
  }
  const [message, setMessage] = useState("");
  return (
    <div className="burn-cal-block">
      <span>Compare the five solid rings and three brightness steps under one small white light. Tilt and rotate the disc.</span>
      {result.key && <>
        <label>Choose a square, straight-on photo with the disc touching all four edges.
          <input type="file" accept="image/jpeg,image/png,image/webp" disabled={reading}
            onChange={(event) => {
              const photo = event.currentTarget.files?.[0];
              event.currentTarget.value = "";
              if (photo) void recommend(photo);
            }} />
        </label>
        <label>Count the bars of the straightest group.{" "}
          <select disabled={reading} value={trim} onChange={(e) => { setTrim(e.target.value); setMessage(""); }}>
            <option value="">—</option>
            {suggestion !== null && ![-12,-6,-3,0,6].includes(suggestion) &&
              <option value={suggestion}>Camera suggestion · {suggestion}°</option>}
            {[-12, -6, -3, 0, 6].map((deg, i) => <option value={deg} key={deg}>{i + 1} · {deg}°</option>)}
          </select>
        </label>
        {trim && <ConfirmProfile key={trim} save={(visible) => {
          if (!result.key) return;
          try {
            saveProfile(localStorage, result.key, {
              mediaPreset: result.mediaPreset, spiralShearTrimDeg: Number(trim),
            }, visible);
            setMessage("Saved on this device for this drive, firmware, media and speed.");
          } catch { setMessage("Could not save calibration on this device."); }
        }} />}
        <span role="status">{message || "If you see no contrast, do not save a profile."}</span>
      </>}
    </div>
  );
}
