/// <reference types="vite/client" />

// Both checkouts keep the desktop and Mac folders side by side. Vite inlines
// the shared HDM1 bytes only in the on-demand template module.
const assets = import.meta.env
  ? import.meta.glob<string>("../../../macos/Sources/HoloDiscCore/Resources/StarterMeshes/*.hdm1", {
      query: "?inline",
      import: "default",
      eager: true,
    })
  : null;

export function starterAsset(id: string, name: string) {
  return {
    name,
    get hdm1Base64() {
      const path = "../../../macos/Sources/HoloDiscCore/Resources/StarterMeshes/" + id + ".hdm1";
      if (!assets) {
        // Node 24 offline tools run without Vite.
        if (!/^[a-z0-9_]+$/.test(id)) throw new Error("Invalid starter mesh ID");
        return process.getBuiltinModule("fs").readFileSync(new URL(path, import.meta.url), "base64");
      }
      const uri = assets[path];
      const start = uri?.indexOf(";base64,") ?? -1;
      if (start < 0) throw new Error("Missing starter mesh: " + id);
      return uri.slice(start + 8);
    },
  };
}
