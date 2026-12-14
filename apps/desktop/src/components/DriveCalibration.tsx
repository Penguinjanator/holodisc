import { useEffect, useMemo, useRef, useState } from "react";
import { IconImage, IconDisc } from "./Icons";
import { matchMediaId } from "@holodisc/optical/bdStock";
import { expectedDrive, type DriveProfile, edgeCorrection, readProfile, saveProfile, validSettings } from "../lib/driveProfiles";
import { inspectDrivePhoto } from "@holodisc/optical/photo";
import type { OpticalImageTag } from "../tauriBridge";
import type { MediaPreset } from "../lib/studioTypes";

export function useDriveCalibration(key: string | null, mediaPreset: MediaPreset, spiralShearTrimDeg: number, fullStereo: boolean,
  chooseTest?: () => void, setupHint = "Select the same drive, disc type and fixed speed as the test.") {
  const [manual, setManual] = useState<string | null>(null);
  useEffect(() => { setManual(null); }, [key]);
  const [version, setVersion] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const saved = useMemo(() => {
    if (!key) return null;
    try { return readProfile(localStorage, key); } catch { return null; }
  }, [key, version]);
  const estimate = !saved && edgeCorrection(key, {mediaPreset, spiralShearTrimDeg}, fullStereo);
  const [trial, setTrial] = useState<DriveProfile | null>(null);
  useEffect(() => { setTrial(null); }, [key, mediaPreset]);
  const temporary = trial && trial.key === key && trial.mediaPreset === mediaPreset ? trial : null;
  const active = temporary ?? (manual === key ? null : saved ?? (estimate || null));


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
  const writer = expectedDrive(key);
  const matches = writer && matchMediaId(writer[3]) === mediaPreset;
  const panel = (
    <section className="burn-cal-block burn-cal-card" aria-label="Drive calibration">
      <div className="field-header">
        <strong>Five-ring BD-R test</strong>
        {active && <span>{temporary ? "This burn only" : saved ? "Saved" : "Suggested"} · {active.spiralShearTrimDeg}°</span>}
      </div>
      {temporary ? <div className="burn-cal-btns">
        <span>Check the print before saving. Your project stays unchanged.</span>
        <button type="button" className="btn btn-compact" onClick={() => setTrial(null)}>Remove correction</button>
      </div> : <>
        <PhotoTrial manualSettings={key && !active && validSettings(settings) && (
          <details>
            <summary>Save manual settings · {spiralShearTrimDeg}°</summary>
            <ConfirmProfile key={JSON.stringify([key, mediaPreset, spiralShearTrimDeg])} save={(visible) => update(false, visible)} />
          </details>
        )}
          chooseTest={chooseTest} preset={mediaPreset} hint={key && !matches
          ? "Match the project’s media preset to the test disc first." : setupHint}
          writer={writer}
          apply={key && matches ? degrees => setTrial({
            key, mediaPreset, spiralShearTrimDeg: degrees, photoTrial: true,
          }) : undefined} />
        {key && (saved || estimate) && <div className="burn-cal-btns">
          <span>{preset === "sonyBD" ? "Standard" : preset} · {saved ? "Saved profile" : "BP71N at 2×"}</span>
          <button type="button" className="btn btn-compact" onClick={() => setManual(active ? key : null)}>
            {active ? "Use project settings" : saved ? "Use saved settings" : "Use suggestion"}
          </button>
          {saved && <button type="button" className="btn btn-compact" onClick={() => update(true, false)}>Forget profile</button>}
        </div>}
      </>}
      {key && error === key && <span role="alert">Could not save calibration on this device.</span>}
    </section>
  );
  return { active, panel, temporary: !!temporary };
}

function ConfirmProfile({ save, sixBars }: { save: (visible: boolean) => void; sixBars?: boolean }) {
  const [visible, setVisible] = useState(false);
  return (
    <div className="burn-cal-btns">
      <label>
        <input type="checkbox" checked={visible} onChange={(e) => setVisible(e.target.checked)} />
        {sixBars ? "All six check bars are straight from end to end" : "I saw a clear image with these settings"}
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
    return inspectDrivePhoto(pixels, size, size);
  } finally {
    bitmap.close();
  }
}

function PhotoPicker({ reading, onPhoto }: { reading: boolean; onPhoto: (photo: File) => void }) {
  const input = useRef<HTMLInputElement>(null);
  return <>
    <button type="button" className="btn btn-compact" disabled={reading} onClick={() => input.current?.click()}>
      <IconImage aria-hidden="true" />{reading ? "Reading photo…" : "Import photo…"}
    </button>
    <input ref={input} hidden type="file" accept="image/jpeg,image/png,image/webp" disabled={reading}
      onChange={event => {
        const file = event.currentTarget.files?.[0];
        event.currentTarget.value = "";
        if (file) onPhoto(file);
      }} />
  </>;
}

function PhotoTrial({ apply, chooseTest, preset, hint, writer, manualSettings }: {
  manualSettings: React.ReactNode;
  writer?: ReturnType<typeof expectedDrive>; apply?: (degrees: number) => void; chooseTest?: () => void; preset: MediaPreset; hint: string;
}) {
  const [testing, setTesting] = useState(false);
  const [reading, setReading] = useState(false);
  const [degrees, setDegrees] = useState<number | null>(null);
  const [message, setMessage] = useState("");
  async function inspect(file: File) {
    setTesting(false);
    setReading(true);
    setDegrees(null);
    setMessage("");
    try {
      const report = await analyzePhoto(file);
      if ("status" in report) {
        const trial = report.trial;
        setDegrees(trial?.trimDegrees ?? null);
        setMessage(trial
          ? `Estimated bend from 31.5 to 38.5 mm · ${trial.beforeDegrees}° → ${trial.afterDegrees}°. The rim is unverified.`
          : report.message);
      } else {
        setDegrees(report.fittedTrimDegrees);
        setMessage(`Check group ${report.bars} under a small white light. The rim is unverified.`);
      }
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "Could not read the photo.");
    } finally { setReading(false); }
  }
  return <>
    <div className="burn-cal-btns">
      <PhotoPicker reading={reading} onPhoto={inspect} />
      <button type="button" className="btn btn-compact" aria-expanded={testing} disabled={reading}
        onClick={() => setTesting(!testing)}><IconDisc aria-hidden="true" />{testing ? "Hide test" : "New test"}</button>
    </div>
    {testing ? <div className="burn-cal-guide">
      <p>Use one blank BD-R for the five-ring test. Choose a fixed write speed.</p>
      {chooseTest ? <button type="button" className="btn btn-compact" onClick={chooseTest}>Choose test or parallax ISO…</button>
        : <span>{hint}</span>}
      <details>
        <summary>Create a test ISO with the CLI</summary>
        <code>npm run holodisc -- drive-test --stock {preset === "sonyBD" ? "standard" : preset} --out test.iso</code>
      </details>
      <p>After the burn, photograph the disc straight on. Crop to the rim and import the photo here.</p>
      {manualSettings}
    </div> : <>
      {!message && !reading && <span>Use a square photo of the five-ring BD-R test. Crop to the rim.</span>}
      <p role="status">{message}</p>
      {degrees !== null && <div className="burn-cal-result">
        <strong>Suggested correction · {degrees}°</strong>
        {apply && writer ? <>
          <span>{writer[1]} · {writer[3]} · {writer[4].slice(1)}×</span>
          <span>Use only if these match your test.</span>
          <button type="button" className="btn btn-compact" onClick={() => apply(degrees)}>Use {degrees}° for this burn</button>
        </> : <span>{hint}</span>}
      </div>}
    </>}
  </>;
}

export function ConfirmPhotoTrial({ profile }: { profile: DriveProfile }) {
  const [message, setMessage] = useState("");
  if (message) return <span role="status">{message}</span>;
  return <>
    <p>Photo correction · {profile.spiralShearTrimDeg}°. Save only if the result looks right.</p>
    <ConfirmProfile save={visible => {
      try {
        saveProfile(localStorage, profile.key, profile, visible, profile.spiralShearTrimDeg);
        setMessage("Saved on this device.");
      } catch { setMessage("Could not save calibration on this device."); }
    }} />
  </>;
}

export function RecordDriveTest({ result, verificationTrim }: { result: DriveTestResult; verificationTrim?: number }) {
  const [trim, setTrim] = useState("");
  const [suggestion, setSuggestion] = useState<number | null>(null);
  const [reading, setReading] = useState(false);
  async function recommend(photo: File) {
    setTrim("");
    setReading(true);
    setSuggestion(null);
    setMessage("");
    try {
      const report = await analyzePhoto(photo);
      if ("status" in report) {
        setMessage(report.trial
          ? `Outside the test range · ${report.trial.trimDegrees}°. In Drive calibration, select the same stock and speed, then choose Import photo to try the correction once.`
          : report.message);
        return;
      }
      const { fittedTrimDegrees: trimDegrees, bars, confidence } = report;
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
  const sixBars = trim === "verify" && verificationTrim !== undefined;
  return (
    <div className="burn-cal-block">
      <span>Compare the five solid rings and three brightness steps under one small white light. Tilt and rotate the disc.</span>
      {result.key && <>
        {verificationTrim !== undefined ?
          <span>Check the six extra bars between groups 1 and 2. Leave the profile unsaved if they curve.</span> :
          <div className="burn-cal-btns">
            <PhotoPicker reading={reading} onPhoto={recommend} />
            <span>Photograph the disc straight on and crop to the rim.</span>
          </div>}
        <label>Or choose the straightest group by bar count.{" "}
          <select disabled={reading} value={trim} onChange={(e) => { setTrim(e.target.value); setMessage(""); }}>
            <option value="">—</option>
            {verificationTrim !== undefined && <option value="verify">6 · {verificationTrim}°</option>}
            {suggestion !== null && ![-12,-6,-3,0,6].includes(suggestion) &&
              <option value={suggestion}>Camera suggestion · {suggestion}°</option>}
            {[-12, -6, -3, 0, 6].map((deg, i) => <option value={deg} key={deg}>{i + 1} · {deg}°</option>)}
          </select>
        </label>
        {trim && <ConfirmProfile key={trim} sixBars={sixBars} save={(visible) => {
          if (!result.key) return;
          try {
            saveProfile(localStorage, result.key, {
              mediaPreset: result.mediaPreset, spiralShearTrimDeg: sixBars ? verificationTrim : Number(trim),
            }, visible, sixBars ? verificationTrim : undefined);
            setMessage("Saved on this device for this drive, firmware, media and speed.");
          } catch { setMessage("Could not save calibration on this device."); }
        }} />}
        <span role="status">{message || "If you see no contrast, do not save a profile."}</span>
      </>}
    </div>
  );
}
