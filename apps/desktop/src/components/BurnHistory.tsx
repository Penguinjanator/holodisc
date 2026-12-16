import { useEffect, useState } from "react";
import { guidance, outcomes, readHistory, saveHistory, type Receipt } from "../lib/burnHistory";
import { openExternalUrl } from "../tauriBridge";
import { IconArrowUpRight, IconCopy } from "./Icons";

function useHistory() {
  const [records, setRecords] = useState(readHistory);
  useEffect(() => {
    const refresh = () => setRecords(readHistory());
    window.addEventListener("holodisc-history", refresh);
    window.addEventListener("storage", refresh);
    return () => {
      window.removeEventListener("holodisc-history", refresh);
      window.removeEventListener("storage", refresh);
    };
  }, []);
  return records;
}

function Details({ record, fallback }: { record?: Receipt; fallback: string }) {
  const [status, setStatus] = useState<"ready" | "copied" | "manual">("ready");
  const [error, setError] = useState(false);
  const report = record ? record.report + (record.outcome ? "\nVisible result: " + record.outcome : "") : fallback;
  async function copy() {
    try {
      await navigator.clipboard.writeText(report);
      setStatus("copied");
    } catch { setStatus("manual"); }
  }
  return <div className="burn-cal-block">
    {record && <div className="burn-cal-btns">
      <label className="burn-caption">Image{" "}
        <select value={record.outcome ?? ""} onChange={event => {
          const outcome = outcomes.find(item => item === event.target.value);
          setStatus("ready");
          setError(!saveHistory(readHistory().map(item => item.id === record.id ? { ...item, outcome } : item)));
        }}>
          <option value="">—</option>
          {outcomes.map(item => <option key={item}>{item}</option>)}
        </select>
      </label>
    </div>}
    {record?.outcome && <span className="burn-caption" role="status">{guidance(record.format, record.outcome)}</span>}
    {error && <span role="alert">Couldn’t save feedback on this device.</span>}
    <div className="burn-cal-btns">
      <button type="button" className="btn btn-compact" onClick={copy} aria-live="polite">
        <IconCopy size={12} />{status === "copied" ? "Details copied" : "Copy burn details"}
      </button>
      <button type="button" className="btn btn-compact" onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc/issues/new?title=Drive%20report%20-%20")}>
        Open report form <IconArrowUpRight size={11} />
      </button>
    </div>
    {status === "manual" && <textarea readOnly aria-label="Burn details" style={{ width: "100%" }}
      value={report} rows={6} onFocus={e => e.currentTarget.select()} />}
  </div>;
}

export function BurnDetails({ historyId, report }: { historyId?: string | null; report: string }) {
  const record = useHistory().find(item => item.id === historyId);
  return <>
    {historyId === null && <span role="alert">Couldn’t save burn history on this device.</span>}
    <Details key={historyId} record={record} fallback={report} />
  </>;
}

export function BurnHistory() {
  const records = useHistory();
  const [confirm, setConfirm] = useState(false);
  const [error, setError] = useState(false);
  return <div className="settings-group">
    <h3>Burn history</h3>
    <div className="burn-caption">Last 50 burns · Stored locally</div>
    {!records.length ? <span className="burn-caption">No burns yet.</span> : <>
      {records.map(record => <details className="burn-cal-card" key={record.id}>
        <summary style={{ cursor: "pointer" }}>
          {new Date(record.when).toLocaleString()} · {{ bdr: "BD-R", dvdr: "DVD", cdr700: "CD" }[record.format]} · {record.completed ? "Completed" : "Stopped"}
        </summary>
        {record.report.split("\n").filter(line => line.startsWith("Error:")).map((line, index) =>
          <span key={index} className="burn-caption" role="status">{line}</span>)}
        <details>
          <summary className="burn-caption" style={{ cursor: "pointer" }}>Technical details</summary>
          <pre className="burn-caption" style={{ whiteSpace: "pre-wrap", overflowWrap: "anywhere", userSelect: "text" }}>{record.report}</pre>
        </details>
        <Details record={record} fallback={record.report} />
      </details>)}
      <div className="burn-cal-btns">
        {confirm && <button className="btn btn-compact" type="button" onClick={() => setConfirm(false)}>Cancel</button>}
        <button className="btn btn-compact" type="button" onClick={() => {
          if (!confirm) return setConfirm(true);
          setError(!saveHistory([]));
          setConfirm(false);
        }}>{confirm ? "Delete all burn history" : "Clear history"}</button>
        {error && <span role="alert">Couldn’t clear burn history.</span>}
      </div>
    </>}
  </div>;
}
