import { useEffect, useMemo, useRef, useState } from "react";
import { driveTestTrims, spokeSpacing } from "@holodisc/optical/drivePattern";
import { IconImage, IconDisc } from "./Icons";
import { matchMediaId } from "@holodisc/optical/bdStock";
import { expectedDrive, type DriveProfile, edgeCorrection, manualStock, readProfile, saveProfile, validSettings } from "../lib/driveProfiles";
import { calibrationStep, type Observation } from "@holodisc/optical/calibrationAgent";
import { BurnDetails } from "./BurnHistory";
import { readHistory } from "../lib/burnHistory";
import { inspectDrivePhoto } from "@holodisc/optical/photo";
import type { OpticalImageTag } from "../tauriBridge";
import type { MediaPreset } from "../lib/studioTypes";

type TestGuide = {
  testing: boolean;
  setTesting: (open: boolean) => void;
  chooseTest?: () => void;
  prepare?: () => void;
  hint: string;
};

export function FiveRingDiagram({ extraBars = false, ringsOnly = false }: { extraBars?: boolean; ringsOnly?: boolean }) {
  return <svg viewBox="-61 -61 122 122" role="img" aria-label={ringsOnly ? "Only circles" : "Five-ring BD-R test"}
      style={{width: "100%", height: "min(28vh, 220px)", flexShrink: 0}}>
    <circle r="34" fill="none" stroke="#1b2540" strokeWidth="51" />
    <circle r="59" stroke="#9ccfea" fill="none" strokeWidth=".6" />
    <circle r="8" stroke="#93a8cb" fill="none" strokeWidth=".7" />
    {driveTestTrims.map((trim, i) => <circle key={trim} r={24.4 + i * .8} fill="none" stroke="#c3eaff" strokeWidth=".45"/>)}
    {!ringsOnly && Array.from({ length: extraBars ? 6 : 5 }, (_, group) =>
      Array.from({ length: group + 1 }, (_, bar) => {
        const angle = (group === 5 ? .5 : group) * 72 + (bar - group / 2) * spokeSpacing * 180 / Math.PI;
        return <line key={group * 10 + bar} x1="0" x2="0" y1="-30.4" y2="-39.5" stroke="white" strokeWidth="1.15"
          transform={`rotate(${angle})`} />;
      }))}
  </svg>;
}

export function CalibrationSteps({ current }: { current: number }) {
  return <ol className="cal-steps" aria-label="Drive calibration">
    {["Prepare", "Burn", "Inspect", "Save"].map((step, index) =>
      <li key={step} aria-current={index === current ? "step" : undefined}>{step}</li>)}
  </ol>;
}

function Bars({ count, curved = false }: { count: number; curved?: boolean }) {
  return <svg viewBox="0 0 84 60" aria-hidden="true">
    {Array.from({ length: count }, (_, i) => {
      const x = 42 + (i - (count - 1) / 2) * 11;
      return <path key={i} d={`M${x} 54 Q${x + (curved ? 30 : 0)} 30 ${x} 6`}
        stroke="currentColor" strokeWidth="4" fill="none" />;
    })}
  </svg>;
}

function Examples({ compare = false, extraBars = false }: { compare?: boolean; extraBars?: boolean }) {
  return <div className="cal-examples">
    {[false, true].map(second => <div key={String(second)}>
      {compare ? <Bars count={3} curved={second} /> : <FiveRingDiagram extraBars={extraBars} ringsOnly={second} />}
      {compare ? (second ? "Curved" : "Straight") : (second ? "Only circles" : "Bars visible")}
    </div>)}
  </div>;
}

export function useDriveCalibration(key: string | null, mediaPreset: MediaPreset, spiralShearTrimDeg: number, fullStereo: boolean,
  guide: TestGuide, setupHint = "Select the same drive, disc type and fixed speed as the test.") {
  const [manual, setManual] = useState<string | null>(null);
  useEffect(() => { setManual(null); }, [key]);
  const [version, setVersion] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const saved = useMemo(() => {
    if (!key) return null;
    try { return readProfile(localStorage, key, mediaPreset); } catch { return null; }
  }, [key, version, mediaPreset]);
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
  const matches = writer && (matchMediaId(writer[3]) === mediaPreset || manualStock(mediaPreset));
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
          guide={guide} hint={key && !matches
          ? "Match the project’s media preset to the test disc first." : setupHint}
          writer={writer}
          apply={key && matches ? degrees => setTrial({
            key, mediaPreset, spiralShearTrimDeg: degrees, photoTrial: true,
          }) : undefined} />
        {key && (saved || estimate) && <div className="burn-cal-btns burn-cal-profile">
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

function PhotoTrial({ apply, guide, hint, writer, manualSettings }: {
  manualSettings: React.ReactNode;
  writer?: ReturnType<typeof expectedDrive>; apply?: (degrees: number) => void; guide: TestGuide; hint: string;
}) {
  const { testing, setTesting, chooseTest, prepare } = guide;
  const [reading, setReading] = useState(false);
  const [degrees, setDegrees] = useState<number | null>(null);
  const [message, setMessage] = useState("");
  const [observation, setObservation] = useState<Observation | null>(null);
  const [selectedId, setSelectedId] = useState("");
  const candidates = useMemo(() => observation === "failed" || observation === "still"
    ? readHistory().filter(r => observation === "failed" ? /^Error: /m.test(r.report) : r.completed && r.format === "bdr")
    : [], [observation]);
  const receipt = candidates.find(item => item.id === selectedId);
  const step = observation && calibrationStep(observation, receipt?.report);
  function guideTo(next: Observation | null) {
    setTesting(false);
    setDegrees(null);
    setMessage("");
    setSelectedId("");
    setObservation(next);
  }
  async function inspect(file: File) {
    setObservation(null);
    setTesting(false);
    setReading(true);
    setDegrees(null);
    setMessage("");
    try {
      const report = await analyzePhoto(file);
      if ("status" in report) {
        const trial = report.trial;
        setDegrees(trial?.trimDegrees ?? null);
        if (!trial) setObservation("retake");
        setMessage(trial
          ? `Estimated bend from 31.5 to 38.5 mm · ${trial.beforeDegrees}° → ${trial.afterDegrees}°. The rim is unverified.`
          : report.message);
      } else {
        setDegrees(report.fittedTrimDegrees);
        setMessage(`Check group ${report.bars} under a small white light. The rim is unverified.`);
      }
    } catch (error) {
      setObservation("retake");
      setMessage(error instanceof Error ? error.message : "Could not read the photo.");
    } finally { setReading(false); }
  }
  return <>
    <CalibrationSteps current={degrees !== null ? 3 : step || reading ? 2 : 0} />
    {step ? <div className="burn-cal-guide burn-cal-assistant">
      {observation === "start" && <span>Tilt the shiny side under one small white LED. Rotate the disc slowly.</span>}
      {(observation === "start" || observation === "rings") && <Examples />}
      {(observation === "spokes" || observation === "retake") && <div className="cal-crop"><FiveRingDiagram /></div>}
      <strong role="status">{step.prompt}</strong>
      {step.showReport && <>
        {candidates.length > 0 && <label className="burn-cal-btns">Choose the matching burn
          <select value={selectedId} onChange={event => setSelectedId(event.target.value)}>
            <option value="">No matching burn</option>
            {candidates.map(item => <option key={item.id} value={item.id}>
              {new Date(item.when).toLocaleString()} · {{ bdr: "BD-R", dvdr: "DVD", cdr700: "CD" }[item.format]}
            </option>)}
          </select>
        </label>}
        <BurnDetails key={selectedId} report={receipt?.report ?? ""} fixedResult={observation === "failed" ? "failed" : "rings"} />
      </>}
      <div className="burn-cal-btns">
        {step.actions.filter(action => observation !== "start" || action.id !== "check").map(({ id, label }) => id === "photo"
          ? <PhotoPicker key={id} reading={reading} onPhoto={inspect} />
          : <button key={id} className="btn btn-compact" type="button" onClick={() => {
              if (id === "check") { setObservation(null); setTesting(true); }
              else guideTo(id);
            }}>{label}</button>)}
        <button type="button" className="btn btn-compact" onClick={() => guideTo(observation === "start" ? null : "start")}>
          Back
        </button>
      </div>
    </div> : null}
    {testing ? <div className="burn-cal-guide">
      <strong>Prepare the five-ring test</strong>
      <span>Select your burner, insert a blank 25 GB HTL BD-R and choose a fixed speed.</span>
      <span role="status">{guide.hint}</span>
      <button type="button" className="btn btn-primary burn-cal-prepare" disabled={!prepare} onClick={prepare}>
        <IconDisc aria-hidden="true" />Prepare five-ring test…
      </button>
      <span>Preparation won’t write to the disc. You’ll confirm before burning.</span>

      <details>
        <summary>Advanced</summary>
        <div className="burn-cal-guide">
          {chooseTest ? <button type="button" className="btn btn-compact" onClick={chooseTest}>Choose ISO…</button>
            : <span>{hint}</span>}
          {import.meta.env.MODE === "nightly" && <details>
            <summary>Reference lines</summary>
            <code>node holodisc-nightly.mjs reference-lines --out reference.iso</code>
            <p>Burn this ISO to a blank HTL BD-R. Open the photo in Reference Lines.html.</p>
          </details>}
          {manualSettings}
        </div>
      </details>
      <button type="button" className="btn btn-compact" onClick={() => guideTo(null)}>Back</button>
    </div> : <>
      {!step && !message && !reading && <div className="burn-cal-guide">
        <FiveRingDiagram />
        <strong>Find the straightest bars</strong>
        <span>The test writes five groups of bars on one BD-R. The straightest group tells you which setting to use.</span>
        <div className="burn-cal-btns">
          <button type="button" className="btn btn-primary" onClick={() => setTesting(true)}>
            <IconDisc aria-hidden="true" />Start with a blank disc
          </button>
          <button type="button" className="btn" onClick={() => guideTo("start")}>I already burned a disc</button>
        </div>
      </div>}
      {reading && <span role="status">Reading photo…</span>}
      <p role="status">{message}</p>
      {degrees !== null && <div className="burn-cal-result">
        <span>Use the same drive, disc stock and speed as the test.</span>
        <strong>Suggested correction · {degrees}°</strong>
        {apply && writer ? <>
          <span>{writer[1]} · {writer[3]} · {writer[4].slice(1)}×</span>
          <span>Use only if these match your test.</span>
          <button type="button" className="btn btn-compact" onClick={() => apply(degrees)}>Use {degrees}° for this burn</button>
        </> : <span>{hint}</span>}
        <div className="burn-cal-btns">
          <PhotoPicker reading={reading} onPhoto={inspect} />
          <button type="button" className="btn btn-compact" onClick={() => guideTo(null)}>Back</button>
        </div>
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

export function RecordDriveTest({ result, verificationTrim, reportActions }: { reportActions: React.ReactNode; result: DriveTestResult; verificationTrim?: number }) {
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
  const [inspection, setInspection] = useState<"look" | "rings" | "compare">("look");
  const sixBars = trim === "verify" && verificationTrim !== undefined;
  return (
    <div className="burn-cal-block cal-inspection">
      <CalibrationSteps current={trim ? 3 : 2} />
      {inspection !== "compare" && <>
        <strong>Check the shiny side</strong>
        <span>Take the disc out. Tilt it under one small white LED and rotate it slowly.</span>
        <Examples extraBars={verificationTrim !== undefined} />
        {inspection === "rings" ?
          <span role="status">Move the light to one side and tilt the same disc again. Still only circles? Keep this disc. Don’t save or burn again.</span> :
          <span>Look for five groups of short bars, like spokes on a wheel.</span>}
        {inspection === "rings" && reportActions}
        <div className="burn-cal-btns">
          <button type="button" className="btn btn-primary" onClick={() => setInspection("compare")}>I see the bars</button>
          {inspection === "look" && <button type="button" className="btn" onClick={() => setInspection("rings")}>I only see circles</button>}
        </div>
      </>}
      {result.key ? <div className="cal-comparison" hidden={inspection !== "compare"} inert={inspection !== "compare"}>
        <strong>Choose the straightest group</strong>
        <Examples compare />
        <span>Count the bars in that group, not the rings. If every group bends, leave the profile unsaved.</span>
        {verificationTrim !== undefined && <span>Check the six extra bars between groups 1 and 2. Leave the profile unsaved if they curve.</span>}
          <div className="cal-counts" role="group" aria-label="Straightest group">
            {[...driveTestTrims.map(String), ...(verificationTrim !== undefined ? ["verify"] : [])].map((value, i) =>
              <button type="button" key={value} className="btn" disabled={reading} aria-pressed={trim === value}
                onClick={() => { setTrim(value); setSuggestion(null); setMessage(""); }}>
                <Bars count={i+1} />{value === "verify" ? `6 · ${verificationTrim}°` : `${i+1} ${i ? "bars" : "bar"}`}
              </button>)}
          </div>
          {verificationTrim === undefined && <details>
            <summary>Or import a photo</summary>
            <p>Photograph the disc from directly above. Center the hole and crop to the full rim. Use a square photo at least 640 pixels wide.</p>
            <PhotoPicker reading={reading} onPhoto={recommend} />
          </details>}
          {trim && suggestion === null && <strong>{sixBars ? verificationTrim : trim}°</strong>}
          {message && <span role="status">{message}</span>}
        {trim && <ConfirmProfile key={trim} sixBars={sixBars} save={(visible) => {
          if (!result.key) return;
          try {
            saveProfile(localStorage, result.key, {
              mediaPreset: result.mediaPreset, spiralShearTrimDeg: sixBars ? verificationTrim : Number(trim),
            }, visible, sixBars ? verificationTrim : undefined);
            setMessage("Saved for this drive, firmware, disc stock and speed. Use a fresh matching disc for your artwork.");
          } catch { setMessage("Could not save calibration on this device."); }
        }} />}
      </div> : inspection === "compare" && <span>Drive details unavailable. Keep this disc and use Drive calibration to import a photo.</span>}
      {inspection !== "look" && <button type="button" className="btn btn-compact" disabled={reading}
        onClick={() => { setInspection("look"); setTrim(""); setSuggestion(null); setMessage(""); }}>Back</button>}
    </div>
  );
}
