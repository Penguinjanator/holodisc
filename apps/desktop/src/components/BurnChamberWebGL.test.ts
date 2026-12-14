import { expect, test, vi } from "vitest";
import { acquireChamberContext, needsChamberFrame } from "./BurnChamberWebGL";

test.each([4, 5])("stops idle draws in chamber stage %i but allows camera movement", stage => {
  expect(needsChamberFrame(stage, 0, 0)).toBe(false);
  expect(needsChamberFrame(stage, -0.00001, 0.00001)).toBe(false);
  expect(needsChamberFrame(stage, -0.2, 0)).toBe(true);
  expect(needsChamberFrame(stage, 0, 0.2)).toBe(true);
});

test.each([0, 1, 2, 3])("keeps the active chamber animated in stage %i", stage => {
  expect(needsChamberFrame(stage, 0, 0)).toBe(true);
});

function fixture(renderer: string | null, kind = "webgl2") {
  const gl = {
    getExtension: vi.fn(() => renderer === null ? null : { UNMASKED_RENDERER_WEBGL: 0x9246 }),
    getParameter: vi.fn(() => renderer),
  };
  const getContext = vi.fn((type: string, _options: WebGLContextAttributes) => type === kind ? gl : null);
  const canvas = { getContext } as unknown as HTMLCanvasElement;
  return { canvas, gl, getContext };
}

test.each([
  "ANGLE (Microsoft, Microsoft Basic Render Driver Direct3D11 vs_5_0 ps_5_0, D3D11)",
  "Google SwiftShader", "WARP", "llvmpipe (LLVM 18.1.8, 256 bits)", "softpipe", "swrast",
])("leaves CPU capacity for the encoder on %s", (renderer) => {
  const { canvas, getContext } = fixture(renderer);
  expect(acquireChamberContext(canvas)).toBeNull();
  expect(getContext).toHaveBeenCalledTimes(1);
});

test.each(["webgl2", "webgl", "experimental-webgl"])("keeps accelerated %s", (kind) => {
  const { canvas, gl, getContext } = fixture("ANGLE (Intel, Intel Iris Xe Graphics Direct3D11)", kind);
  expect(acquireChamberContext(canvas)).toBe(gl);
  for (const [, attributes] of getContext.mock.calls) {
    expect(attributes.failIfMajorPerformanceCaveat).toBe(true);
  }
});

test("respects unreported hardware and falls back when all contexts are unavailable", () => {
  const { canvas, gl } = fixture(null);
  expect(acquireChamberContext(canvas)).toBe(gl);
  expect(gl.getParameter).not.toHaveBeenCalled();
  expect(acquireChamberContext(fixture(null, "unavailable").canvas)).toBeNull();
});
