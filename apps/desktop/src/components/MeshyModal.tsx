import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { normalizeMesh, parseObjMesh, type Mesh } from "@holodisc/optical/multiview";
import { meshToObjText } from "../lib/studioEngine";
import { downloadMeshyAsset } from "../tauriBridge";
import type { StudioQueueJob } from "./ActivityQueueDrawer";
import {
  IconClose,
  IconCube,
  IconImage,
  IconKey,
  IconImport,
  IconMagicWand,
  IconPlusCircle,
  IconRefresh,
} from "./Icons";
import { loadStoredApiKeys, redactSecret, saveStoredApiKeys } from "./SettingsModal";

const modelTabs = [
  { id: "text", label: "Text → 3D" },
  { id: "image", label: "Image → 3D" },
  { id: "saved", label: "Saved" },
] as const;
type ModelPanel = "generate" | "saved";

export type MeshyArtStyle = "realistic" | "sculpture" | "pbr";
export type MeshyTopology = "triangle" | "quad";

export interface MeshyModalProps {
  panel: ModelPanel | null;
  onPanelChange: (panel: ModelPanel) => void;
  savedList: ReactNode;
  onImportNew: () => void;
  onClose: () => void;
  onOpenSettings?: () => void;
  onEnqueueJob?: (job: Omit<StudioQueueJob, "createdAt"> & { createdAt?: number }) => string | void;
  onUpdateJob?: (id: string, patch: Partial<StudioQueueJob>) => void;
  onAddModel: (name: string, mesh: Mesh, objText: string, thumbnailUrl?: string) => void;
}

interface MeshyTaskResponse {
  id: string;
  status: string;
  progress?: number;
  thumbnail_url?: string | null;
  model_urls?: Record<string, string | null> | null;
  task_error?: { message?: string | null } | null;
}

interface GeneratedResult {
  name: string;
  mesh: Mesh;
  objText: string;
  thumbnailUrl?: string;
}

/**
 * Lightweight binary glTF 2.0 (.glb) mesh extractor (positions + triangle indices)
 * used as fallback when Meshy returns a GLB URL instead of OBJ.
 */
function parseGlbMesh(buffer: ArrayBuffer, name: string): Mesh {
  const dv = new DataView(buffer);
  if (buffer.byteLength < 20 || dv.getUint32(0, true) !== 0x46546c67) {
    throw new Error("Invalid GLB header.");
  }

  let jsonChunk: string | null = null;
  let binChunk: Uint8Array | null = null;
  let offset = 12;

  while (offset + 8 <= buffer.byteLength) {
    const chunkLen = dv.getUint32(offset, true);
    const chunkType = dv.getUint32(offset + 4, true);
    offset += 8;
    if (offset + chunkLen > buffer.byteLength) break;
    if (chunkType === 0x4e4f534a) {
      jsonChunk = new TextDecoder().decode(new Uint8Array(buffer, offset, chunkLen));
    } else if (chunkType === 0x004e4942) {
      binChunk = new Uint8Array(buffer, offset, chunkLen);
    }
    offset += chunkLen;
  }

  if (!jsonChunk || !binChunk) {
    throw new Error("GLB missing JSON or BIN chunk.");
  }

  interface GltfAccessor {
    bufferView?: number;
    byteOffset?: number;
    componentType: number;
    count: number;
    type: string;
  }
  interface GltfBufferView {
    byteOffset?: number;
    byteLength: number;
    byteStride?: number;
  }
  interface GltfPrimitive {
    attributes?: { POSITION?: number };
    indices?: number;
    mode?: number;
  }
  interface GltfDoc {
    accessors?: GltfAccessor[];
    bufferViews?: GltfBufferView[];
    meshes?: Array<{ primitives?: GltfPrimitive[] }>;
  }

  const gltf = JSON.parse(jsonChunk) as GltfDoc;
  const accessors = gltf.accessors ?? [];
  const views = gltf.bufferViews ?? [];
  const binDv = new DataView(binChunk.buffer, binChunk.byteOffset, binChunk.byteLength);

  const outPos: number[] = [];
  const outIdx: number[] = [];

  for (const meshObj of gltf.meshes ?? []) {
    for (const prim of meshObj.primitives ?? []) {
      if (prim.mode !== undefined && prim.mode !== 4) continue; // TRIANGLES only
      const posAccIdx = prim.attributes?.POSITION;
      if (posAccIdx === undefined) continue;
      const posAcc = accessors[posAccIdx];
      if (!posAcc || posAcc.bufferView === undefined) continue;
      const posView = views[posAcc.bufferView];
      if (!posView) continue;

      const baseVertex = outPos.length / 3;
      const posStart = (posView.byteOffset ?? 0) + (posAcc.byteOffset ?? 0);
      const posStride = posView.byteStride ?? 12;

      for (let i = 0; i < posAcc.count; i++) {
        const o = posStart + i * posStride;
        if (o + 12 > binChunk.byteLength) break;
        outPos.push(
          binDv.getFloat32(o, true),
          binDv.getFloat32(o + 4, true),
          binDv.getFloat32(o + 8, true),
        );
      }

      if (prim.indices !== undefined) {
        const idxAcc = accessors[prim.indices];
        if (idxAcc && idxAcc.bufferView !== undefined) {
          const idxView = views[idxAcc.bufferView];
          if (idxView) {
            const idxStart = (idxView.byteOffset ?? 0) + (idxAcc.byteOffset ?? 0);
            const compSize =
              idxAcc.componentType === 5125 ? 4 : idxAcc.componentType === 5123 ? 2 : 1;
            const stride = idxView.byteStride ?? compSize;
            for (let i = 0; i < idxAcc.count; i++) {
              const o = idxStart + i * stride;
              if (o + compSize > binChunk.byteLength) break;
              const v =
                compSize === 4
                  ? binDv.getUint32(o, true)
                  : compSize === 2
                    ? binDv.getUint16(o, true)
                    : binDv.getUint8(o);
              outIdx.push(baseVertex + v);
            }
          }
        }
      } else {
        for (let i = 0; i < posAcc.count; i++) {
          outIdx.push(baseVertex + i);
        }
      }
    }
  }

  if (outIdx.length < 3) {
    throw new Error("No triangles found in GLB model.");
  }

  return normalizeMesh({
    name,
    positions: Float32Array.from(outPos),
    indices: Uint32Array.from(outIdx),
  });
}

function readBlobAsDataUrl(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result ?? ""));
    reader.onerror = () => reject(new Error("Could not read image data."));
    reader.readAsDataURL(blob);
  });
}

function modelTabIndex(index: number, key: string): number | undefined {
  switch (key) {
    case "Home": return 0;
    case "End": return modelTabs.length - 1;
    case "ArrowLeft": return (index + modelTabs.length - 1) % modelTabs.length;
    case "ArrowRight": return (index + 1) % modelTabs.length;
  }
}

export function MeshyModal({
  panel,
  onPanelChange,
  savedList,
  onImportNew,
  onClose,
  onOpenSettings,
  onEnqueueJob,
  onUpdateJob,
  onAddModel,
}: MeshyModalProps) {
  const open = panel !== null;
  const [inputTab, setInputTab] = useState<"text" | "image">("text");
  const tab = panel === "saved" ? "saved" : inputTab;
  const [prompt, setPrompt] = useState("");
  const [artStyle, setArtStyle] = useState<MeshyArtStyle>("realistic");
  const [topology, setTopology] = useState<MeshyTopology>("triangle");
  const [polycount, setPolycount] = useState<number>(20000);

  const [imageDataUrl, setImageDataUrl] = useState<string | null>(null);
  const [imageName, setImageName] = useState<string>("Subject Image");
  const [dragTargeted, setDragTargeted] = useState(false);

  const [meshyKey, setMeshyKey] = useState("");
  const [quickKeyDraft, setQuickKeyDraft] = useState("");

  const [isWorking, setIsWorking] = useState(false);
  const [stageLabel, setStageLabel] = useState<string>("");
  const [progress, setProgress] = useState<number>(0);
  const [liveThumb, setLiveThumb] = useState<string | null>(null);
  const [errorText, setErrorText] = useState<string | null>(null);
  const [result, setResult] = useState<GeneratedResult | null>(null);

  const abortRef = useRef<AbortController | null>(null);
  const activeJobIdRef = useRef<string | null>(null);
  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const openRef = useRef(open);
  openRef.current = open;

  useEffect(() => {
    if (open) {
      setMeshyKey(loadStoredApiKeys().meshy);
      setErrorText(null);
    }
  }, [open]);

  const handleLoadImageBlob = useCallback(async (file: File | Blob, fallbackName = "Clipboard Image") => {
    setErrorText(null);
    try {
      const dataUrl = await readBlobAsDataUrl(file);
      setImageDataUrl(dataUrl);
      const raw = file instanceof File && file.name ? file.name : fallbackName;
      setImageName(raw.replace(/\.[^.]+$/, "") || fallbackName);
    } catch (err) {
      setErrorText(err instanceof Error ? err.message : "Could not load image.");
    }
  }, []);

  useEffect(() => {
    if (!open) return;
    const onPaste = (e: ClipboardEvent) => {
      if (tab !== "image" || isWorking) return;
      const items = e.clipboardData?.items;
      if (!items) return;
      for (const item of Array.from(items)) {
        if (item.type.startsWith("image/")) {
          const blob = item.getAsFile();
          if (blob) {
            e.preventDefault();
            void handleLoadImageBlob(blob, "Clipboard Image");
            return;
          }
        }
      }
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape" && !isWorking) onClose();
    };
    window.addEventListener("paste", onPaste);
    window.addEventListener("keydown", onKeyDown);
    return () => {
      window.removeEventListener("paste", onPaste);
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [open, tab, isWorking, onClose, handleLoadImageBlob]);

  useEffect(() => {
    return () => {
      abortRef.current?.abort();
    };
  }, []);

  if (!open) return null;

  const canGenerate =
    tab !== "saved" && Boolean(meshyKey) &&
    !isWorking &&
    (tab === "text" ? prompt.trim().length > 0 : Boolean(imageDataUrl));

  const handleSaveQuickKey = () => {
    const trimmed = quickKeyDraft.trim();
    if (!trimmed) return;
    const current = loadStoredApiKeys();
    saveStoredApiKeys({ ...current, meshy: trimmed });
    setMeshyKey(trimmed);
    setQuickKeyDraft("");
    setErrorText(null);
  };

  const handleCancelGeneration = () => {
    abortRef.current?.abort();
    abortRef.current = null;
    if (activeJobIdRef.current) {
      onUpdateJob?.(activeJobIdRef.current, {
        status: "cancelled",
        detail: "Cancelled by user",
      });
      activeJobIdRef.current = null;
    }
    setIsWorking(false);
    setStageLabel("Cancelled");
  };

  const handlePasteButton = async () => {
    setErrorText(null);
    if (!navigator.clipboard?.read) {
      setErrorText("Press Ctrl+V / ⌘V to paste an image from your clipboard.");
      return;
    }
    try {
      const items = await navigator.clipboard.read();
      for (const item of items) {
        const imageType = item.types.find((t) => t.startsWith("image/"));
        if (imageType) {
          const blob = await item.getType(imageType);
          await handleLoadImageBlob(blob, "Clipboard Image");
          return;
        }
      }
      setErrorText("No image found on clipboard.");
    } catch {
      setErrorText("Clipboard read blocked — press Ctrl+V / ⌘V directly.");
    }
  };

  const handleGenerate = async () => {
    if (tab === "saved" || isWorking) return;
    const apiKey = meshyKey.trim();
    if (!apiKey) {
      setErrorText("Add a Meshy API key below or in Settings → AI & APIs.");
      return;
    }
    const modelName =
      tab === "text"
        ? prompt.trim().slice(0, 42) || "Meshy 3D Model"
        : imageName || "Meshy Image 3D";

    abortRef.current?.abort();
    const ctrl = new AbortController();
    abortRef.current = ctrl;

    const jobId = `meshy-${Date.now().toString(36)}`;
    activeJobIdRef.current = jobId;
    setIsWorking(true);
    setErrorText(null);
    setResult(null);
    setLiveThumb(null);
    setProgress(4);
    setStageLabel("Submitting task to Meshy…");

    onEnqueueJob?.({
      id: jobId,
      kind: "ai3D",
      title: `Meshy 3D · ${modelName}`,
      detail: "Submitting generation task…",
      status: "running",
      progress: 4,
    });

    try {
      const endpoint =
        tab === "text"
          ? "https://api.meshy.ai/openapi/v2/text-to-3d"
          : "https://api.meshy.ai/openapi/v1/image-to-3d";

      const payload =
        tab === "text"
          ? {
              mode: "preview",
              prompt: prompt.trim(),
              art_style: artStyle === "sculpture" ? "sculpture" : "realistic",
              topology,
              target_polycount: polycount,
              should_remesh: true,
              ...(artStyle === "pbr" ? { enable_pbr: true } : {}),
            }
          : {
              image_url: imageDataUrl,
              topology,
              target_polycount: polycount,
              should_remesh: true,
              ...(artStyle === "pbr" ? { enable_pbr: true } : {}),
            };

      const createRes = await fetch(endpoint, {
        method: "POST",
        signal: ctrl.signal,
        headers: {
          Authorization: `Bearer ${apiKey}`,
          "Content-Type": "application/json",
          Accept: "application/json",
        },
        body: JSON.stringify(payload),
      });

      if (!createRes.ok) {
        const bodyText = await createRes.text().catch(() => "");
        throw new Error(
          redactSecret(
            `Meshy returned ${createRes.status}: ${bodyText.slice(0, 180) || createRes.statusText}`,
            apiKey,
          ),
        );
      }

      const created = (await createRes.json()) as { result?: string };
      const taskId = created.result;
      if (!taskId || !/^[A-Za-z0-9_-]{4,128}$/.test(taskId)) {
        throw new Error("Unexpected task ID response from Meshy.");
      }

      setStageLabel("Sculpting 3D geometry…");
      setProgress(10);
      onUpdateJob?.(jobId, { progress: 10, detail: "Sculpting 3D geometry…" });

      // Poll until terminal status
      let finishedTask: MeshyTaskResponse | null = null;
      for (let attempt = 0; attempt < 240; attempt++) {
        await new Promise<void>((resolve, reject) => {
          const t = window.setTimeout(resolve, 2500);
          ctrl.signal.addEventListener(
            "abort",
            () => {
              window.clearTimeout(t);
              reject(new DOMException("Aborted", "AbortError"));
            },
            { once: true },
          );
        });

        const pollRes = await fetch(`${endpoint}/${encodeURIComponent(taskId)}`, {
          method: "GET",
          signal: ctrl.signal,
          headers: {
            Authorization: `Bearer ${apiKey}`,
            Accept: "application/json",
          },
        });
        if (!pollRes.ok) {
          const bodyText = await pollRes.text().catch(() => "");
          throw new Error(
            redactSecret(`Meshy status check failed (${pollRes.status}): ${bodyText.slice(0, 140)}`, apiKey),
          );
        }

        const task = (await pollRes.json()) as MeshyTaskResponse;
        const pct = Math.max(10, Math.min(96, task.progress ?? 10));
        setProgress(pct);
        if (task.thumbnail_url) setLiveThumb(task.thumbnail_url);

        const detail =
          task.status === "PENDING"
            ? "Queued on Meshy…"
            : `Sculpting 3D mesh (${pct}%)…`;
        setStageLabel(detail);
        onUpdateJob?.(jobId, { progress: pct, detail });

        if (task.status === "SUCCEEDED") {
          finishedTask = task;
          break;
        }
        if (task.status === "FAILED" || task.status === "EXPIRED" || task.status === "CANCELED") {
          throw new Error(
            task.task_error?.message || `Meshy task ended with status ${task.status}.`,
          );
        }
      }

      if (!finishedTask) {
        throw new Error("Meshy generation timed out before finishing.");
      }

      const objUrl = finishedTask.model_urls?.obj ?? null;
      const glbUrl = finishedTask.model_urls?.glb ?? null;
      const downloadUrl = objUrl || glbUrl;
      if (!downloadUrl) {
        throw new Error("Meshy completed without a downloadable .obj or .glb mesh.");
      }

      setStageLabel("Downloading generated 3D mesh…");
      setProgress(97);
      onUpdateJob?.(jobId, { progress: 97, detail: "Downloading 3D mesh…" });

      const meshBuf = await downloadMeshyAsset(downloadUrl, ctrl.signal);
      if (ctrl.signal.aborted) {
        throw new DOMException("Aborted", "AbortError");
      }

      let parsedMesh: Mesh;
      let objText: string;
      if (objUrl) {
        objText = new TextDecoder().decode(meshBuf);
        parsedMesh = parseObjMesh(objText, modelName);
      } else {
        parsedMesh = parseGlbMesh(meshBuf, modelName);
        objText = meshToObjText(parsedMesh);
      }

      const generated: GeneratedResult = {
        name: modelName,
        mesh: parsedMesh,
        objText,
        thumbnailUrl: finishedTask.thumbnail_url ?? undefined,
      };
      setResult(generated);
      setProgress(100);
      setStageLabel("3D model ready");
      onUpdateJob?.(jobId, {
        status: "done",
        progress: 100,
        detail: `${Math.floor(parsedMesh.indices.length / 3).toLocaleString()} triangles ready`,
      });
      activeJobIdRef.current = null;
      // If user closed the modal while Meshy sculpted in the background, insert directly onto the disc
      if (!openRef.current) {
        onAddModel(generated.name, generated.mesh, generated.objText, generated.thumbnailUrl);
      }
    } catch (err) {
      if ((err as Error).name === "AbortError") {
        // Already handled by handleCancelGeneration
      } else {
        const msg = redactSecret(
          err instanceof Error ? err.message : "Meshy generation failed.",
          apiKey,
        );
        setErrorText(msg);
        setStageLabel("");
        onUpdateJob?.(jobId, { status: "failed", error: msg, detail: msg });
        activeJobIdRef.current = null;
      }
    } finally {
      setIsWorking(false);
    }
  };

  const handleInsertToDisc = () => {
    if (!result) return;
    onAddModel(result.name, result.mesh, result.objText, result.thumbnailUrl);
    onClose();
  };

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-labelledby="model-title"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div className="modal-card model-dialog">
        <div className="modal-header">
          <h2 id="model-title">
            {tab === "saved" ? "Saved 3D Assets" : "3D Model"}
          </h2>
          <div className="mac-seg-track mac-seg-3" role="tablist" aria-label="3D Model">
            {modelTabs.map(({ id, label }, index) => (
              <button
                key={id}
                id={`model-tab-${id}`}
                type="button"
                role="tab"
                aria-selected={tab === id}
                aria-controls="model-panel"
                tabIndex={tab === id ? 0 : -1}
                className={`mac-seg-btn${tab === id ? " mac-seg-active" : ""}`}
                disabled={isWorking && id !== inputTab}
                onClick={() => {
                  if (id !== "saved" && !isWorking) setInputTab(id);
                  onPanelChange(id === "saved" ? "saved" : "generate");
                }}
                onKeyDown={(event) => {
                  const next = modelTabIndex(index, event.key);
                  if (next === undefined) return;
                  event.preventDefault();
                  const button = event.currentTarget.parentElement?.querySelectorAll("button")[next];
                  button?.focus();
                  button?.click();
                }}
              >
                {label}
              </button>
            ))}
          </div>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <IconClose />
          </button>
        </div>

        <div role="tabpanel" id="model-panel" aria-labelledby={`model-tab-${tab}`} className="model-panel">
          {tab === "saved" ? savedList : (
            <div key={tab} className="settings-body">
              {/* Meshy API Key quick setup banner when missing */}
              {!meshyKey && (
                <div
                  style={{
                    padding: 12,
                    borderRadius: 10,
                    background: "rgba(251, 191, 36, 0.08)",
                    border: "1px solid rgba(251, 191, 36, 0.3)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 8,
                  }}
                >
                  <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 8 }}>
                    <span style={{ display: "inline-flex", alignItems: "center", gap: 6, fontSize: 12.5, fontWeight: 600 }}>
                      <IconKey size={13} />
                      Meshy API key required
                    </span>
                    {onOpenSettings && (
                      <button type="button" className="btn btn-compact" onClick={onOpenSettings}>
                        Settings → AI &amp; APIs
                      </button>
                    )}
                  </div>
                  <div style={{ display: "flex", gap: 6 }}>
                    <input
                      type="password"
                      className="text-input"
                      autoComplete="off"
                      spellCheck={false}
                      placeholder="Paste Meshy API key (msy_...)"
                      value={quickKeyDraft}
                      onChange={(e) => setQuickKeyDraft(e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") handleSaveQuickKey();
                      }}
                      style={{ flex: 1 }}
                    />
                    <button
                      type="button"
                      className="btn btn-primary btn-compact"
                      disabled={!quickKeyDraft.trim()}
                      onClick={handleSaveQuickKey}
                    >
                      Save Key
                    </button>
                  </div>
                </div>
              )}

              {/* Input Area: Text Prompt or Image Drop */}
              {tab === "text" ? (
                <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
                  <label htmlFor="meshy-prompt" style={{ fontSize: 12, color: "var(--muted)" }}>
                    Sculptural Object Prompt
                  </label>
                  <textarea
                    id="meshy-prompt"
                    rows={4}
                    disabled={isWorking}
                    value={prompt}
                    onChange={(e) => setPrompt(e.target.value)}
                    placeholder="Describe one clear sculptural object — e.g. coiled chrome koi fish, faceted crystal owl, antique brass astrolabe…"
                    style={{
                      width: "100%",
                      resize: "vertical",
                      borderRadius: 10,
                      padding: "10px 12px",
                      background: "var(--panel-2)",
                      border: "1px solid var(--border-strong)",
                      color: "var(--text)",
                      fontSize: 13,
                      lineHeight: 1.45,
                      fontFamily: "inherit",
                    }}
                  />
                </div>
              ) : (
                <>
                  <input
                    ref={fileInputRef}
                    type="file"
                    accept="image/png,image/jpeg,image/webp"
                    style={{ display: "none" }}
                    onChange={(e) => {
                      const file = e.target.files?.[0];
                      if (file) void handleLoadImageBlob(file, file.name);
                      e.target.value = "";
                    }}
                  />
                  <div
                    onDragOver={(e) => {
                      e.preventDefault();
                      setDragTargeted(true);
                    }}
                    onDragLeave={() => setDragTargeted(false)}
                    onDrop={(e) => {
                      e.preventDefault();
                      setDragTargeted(false);
                      const file = e.dataTransfer.files?.[0];
                      if (file && file.type.startsWith("image/")) {
                        void handleLoadImageBlob(file, file.name);
                      } else {
                        setErrorText("Drop a PNG, JPEG, or WebP image.");
                      }
                    }}
                    style={{
                      borderRadius: 10,
                      padding: 16,
                      minHeight: 148,
                      background: dragTargeted ? "rgba(56, 189, 248, 0.14)" : "var(--panel-2)",
                      border: `1px dashed ${dragTargeted ? "var(--accent)" : "var(--border-strong)"}`,
                      display: "flex",
                      flexDirection: "column",
                      alignItems: "center",
                      justifyContent: "center",
                      gap: 10,
                      textAlign: "center",
                    }}
                  >
                    {imageDataUrl ? (
                      <>
                        <img
                          src={imageDataUrl}
                          alt={imageName}
                          style={{
                            maxHeight: 120,
                            maxWidth: "100%",
                            borderRadius: 8,
                            objectFit: "contain",
                          }}
                        />
                        <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                          <span style={{ fontSize: 12, color: "var(--muted)" }}>{imageName}</span>
                          <button
                            type="button"
                            className="btn btn-compact"
                            disabled={isWorking}
                            onClick={() => fileInputRef.current?.click()}
                          >
                            Replace
                          </button>
                          <button
                            type="button"
                            className="btn btn-compact"
                            disabled={isWorking}
                            onClick={() => void handlePasteButton()}
                          >
                            Paste
                          </button>
                        </div>
                      </>
                    ) : (
                      <>
                        <IconImage size={24} className="muted-icon" />
                        <div style={{ display: "flex", flexDirection: "column", gap: 3 }}>
                          <strong style={{ fontSize: 13 }}>
                            Drop an image, paste (Ctrl+V), or upload
                          </strong>
                          <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                            A single subject on a clean background produces the sharpest holographic mesh.
                          </span>
                        </div>
                        <div style={{ display: "flex", gap: 8 }}>
                          <button
                            type="button"
                            className="btn btn-compact"
                            disabled={isWorking}
                            onClick={() => fileInputRef.current?.click()}
                          >
                            Choose Image
                          </button>
                          <button
                            type="button"
                            className="btn btn-compact"
                            disabled={isWorking}
                            onClick={() => void handlePasteButton()}
                          >
                            Paste Clipboard
                          </button>
                        </div>
                      </>
                    )}
                  </div>
                </>
              )}

              {/* Generation Options */}
              <div
                style={{
                  padding: 12,
                  borderRadius: 10,
                  background: "var(--panel-2)",
                  border: "1px solid var(--border)",
                  display: "flex",
                  flexDirection: "column",
                  gap: 10,
                }}
              >
                {tab === "text" && (
                  <div className="settings-row">
                    <span>Art Style</span>
                    <div className="mac-seg-track mac-seg-3" role="group" aria-label="Art Style">
                      {(
                        [
                          { id: "realistic", label: "Realistic" },
                          { id: "sculpture", label: "Sculpture" },
                          { id: "pbr", label: "PBR" },
                        ] as const
                      ).map((s) => (
                        <button
                          key={s.id}
                          type="button"
                          disabled={isWorking}
                          aria-pressed={artStyle === s.id}
                          className={`mac-seg-btn${artStyle === s.id ? " mac-seg-active" : ""}`}
                          onClick={() => setArtStyle(s.id)}
                        >
                          {s.label}
                        </button>
                      ))}
                    </div>
                  </div>
                )}

                <div className="settings-row">
                  <span>Topology</span>
                  <div className="mac-seg-track" role="group" aria-label="Topology">
                    <button
                      type="button"
                      disabled={isWorking}
                      aria-pressed={topology === "triangle"}
                      className={`mac-seg-btn${topology === "triangle" ? " mac-seg-active" : ""}`}
                      onClick={() => setTopology("triangle")}
                    >
                      Triangle
                    </button>
                    <button
                      type="button"
                      disabled={isWorking}
                      aria-pressed={topology === "quad"}
                      className={`mac-seg-btn${topology === "quad" ? " mac-seg-active" : ""}`}
                      onClick={() => setTopology("quad")}
                    >
                      Quad
                    </button>
                  </div>
                </div>

                <div className="settings-row">
                  <span>Target Polycount</span>
                  <div className="mac-seg-track mac-seg-4" role="group" aria-label="Target Polycount">
                    {([10, 20, 30, 50] as const).map((count, i) => (
                      <button
                        key={count}
                        type="button"
                        disabled={isWorking}
                        className={`mac-seg-btn${polycount === count * 1000 ? " mac-seg-active" : ""}`}
                        aria-pressed={polycount === count * 1000}
                        title={["Fast / Crisp", "Balanced", "Detailed", "High Relief"][i]}
                        onClick={() => setPolycount(count * 1000)}
                      >
                        {count}k
                      </button>
                    ))}
                  </div>
                </div>
              </div>

              {errorText && <div className="notice notice-error">{errorText}</div>}

              {/* Live Progress / Completed Result Card */}
              {(isWorking || result || liveThumb) && (
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    gap: 14,
                    padding: 12,
                    borderRadius: 10,
                    background: "var(--panel-2)",
                    border: "1px solid var(--border)",
                  }}
                >
                  <div
                    style={{
                      width: 78,
                      height: 78,
                      borderRadius: 8,
                      background: "var(--bg)",
                      border: "1px solid var(--border)",
                      display: "grid",
                      placeItems: "center",
                      overflow: "hidden",
                      flexShrink: 0,
                    }}
                  >
                    {result?.thumbnailUrl || liveThumb ? (
                      <img
                        src={result?.thumbnailUrl ?? liveThumb ?? ""}
                        alt="Meshy preview"
                        style={{ width: "100%", height: "100%", objectFit: "cover" }}
                      />
                    ) : (
                      <IconCube size={24} className="muted-icon" />
                    )}
                  </div>

                  <div style={{ flex: 1, minWidth: 0, display: "flex", flexDirection: "column", gap: 6 }}>
                    <div style={{ display: "flex", justifyContent: "space-between", fontSize: 12.5 }}>
                      <strong>{result ? result.name : stageLabel || "Generating…"}</strong>
                      <span style={{ color: "var(--muted)", fontVariantNumeric: "tabular-nums" }}>
                        {result
                          ? `${Math.floor(result.mesh.indices.length / 3).toLocaleString()} tris`
                          : `${progress}%`}
                      </span>
                    </div>
                    <div className="progress-track">
                      <div className="progress-fill" style={{ width: `${progress}%` }} />
                    </div>
                    <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                      {result
                        ? "Downloaded & normalized — ready to insert straight onto your disc."
                        : "Tracked live in the Activity Queue. You can cancel anytime."}
                    </span>
                  </div>
                </div>
              )}
            </div>
          )}
        </div>

        {tab === "saved" ? (
          <div className="modal-footer burn-mac-footer">
            <button type="button" className="btn" onClick={onImportNew}>
              <IconImport size={13} />
              <span>Import 3D / Splat…</span>
            </button>
            <button type="button" className="btn" onClick={onClose}>Done</button>
          </div>
        ) : (
          <div className="modal-footer burn-mac-footer">
            <div>
              {isWorking && (
                <button type="button" className="btn btn-danger" onClick={handleCancelGeneration}>
                  Cancel Generation
                </button>
              )}
            </div>

            <div className="burn-mac-footer-right">
              <button type="button" className="btn" onClick={onClose}>
                {isWorking ? "Continue in Background" : "Cancel"}
              </button>
              {result && !isWorking ? (
                <>
                  <button
                    type="button"
                    className="btn"
                    disabled={!canGenerate}
                    onClick={() => void handleGenerate()}
                  >
                    <IconRefresh size={13} />
                    <span>Regenerate</span>
                  </button>
                  <button type="button" className="btn btn-primary" onClick={handleInsertToDisc}>
                    <IconPlusCircle size={13} />
                    <span>Add to Disc</span>
                  </button>
                </>
              ) : (
                <button
                  type="button"
                  className="btn btn-primary"
                  disabled={!canGenerate}
                  onClick={() => void handleGenerate()}
                >
                  <IconMagicWand size={13} />
                  <span>{isWorking ? "Generating…" : "Generate 3D Model"}</span>
                </button>
              )}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
