import { describe, expect, it } from "vitest";
import {
  CAMERA_PITCH_MAX_DEG,
  CAMERA_PITCH_MIN_DEG,
  DEFAULT_CAMERA_YAW_DEG,
  computeCameraOrbitDrag,
  computeDiscCssAngles,
  computeLampDrag,
  formatDiscCssTransform,
  projectDiscLocalPoint,
  unprojectDiscClientOffset,
} from "./discCameraOrbit";

describe("discCameraOrbit (macOS MetalDiscView parity)", () => {
  it("keeps CSS perspective depth independent of 2D zoom at quarter turn", () => {
    const angles = { zoom: 2, rotateXDeg: 30, rotateYDeg: 0, rotateZDeg: 90 };
    // (100, 0) rotates to (0, 100), then tilts to a depth of 50 px.
    const sy = 200 * Math.cos(Math.PI / 6) * 1100 / 1050;
    const local = unprojectDiscClientOffset(0, sy, angles, 1100);
    expect(local?.u).toBeCloseTo(100, 6);
    expect(local?.v).toBeCloseTo(0, 6);
  });
  it("matches macOS vertical drag sign: dragging down flattens toward overhead, dragging up tilts oblique", () => {
    const start = { cameraYawDeg: DEFAULT_CAMERA_YAW_DEG, cameraPitchDeg: 52 };

    // Drag DOWN (+dy): cameraPitchDeg increases toward 86° (macOS: cameraPitchDeg += dy * 0.3)
    const draggedDown = computeCameraOrbitDrag(start, 0, 50, "free");
    expect(draggedDown.cameraPitchDeg).toBeCloseTo(67, 5);
    expect(draggedDown.cameraYawDeg).toBe(DEFAULT_CAMERA_YAW_DEG);

    // Drag UP (-dy): cameraPitchDeg decreases toward 24°
    const draggedUp = computeCameraOrbitDrag(start, 0, -50, "free");
    expect(draggedUp.cameraPitchDeg).toBeCloseTo(37, 5);

    // Clamps strictly to top hemisphere [24°, 86°]
    expect(computeCameraOrbitDrag(start, 0, 500, "free").cameraPitchDeg).toBe(
      CAMERA_PITCH_MAX_DEG,
    );
    expect(computeCameraOrbitDrag(start, 0, -500, "free").cameraPitchDeg).toBe(
      CAMERA_PITCH_MIN_DEG,
    );
  });

  it("matches macOS horizontal drag sign: dragging right orbits yaw negatively so 6:00 near rim moves right", () => {
    const start = { cameraYawDeg: DEFAULT_CAMERA_YAW_DEG, cameraPitchDeg: 52 };

    // Drag RIGHT (+dx): cameraYawDeg decreases (macOS: cameraYawDeg -= dx * 0.4)
    const draggedRight = computeCameraOrbitDrag(start, 50, 0, "free");
    expect(draggedRight.cameraYawDeg).toBeCloseTo(-110, 5);
    expect(draggedRight.cameraPitchDeg).toBe(52);

    // Continuous 360° orbit without artificial ±25° clamp or 360° jump
    const fullTurn = computeCameraOrbitDrag(start, 1000, 0, "free");
    expect(fullTurn.cameraYawDeg).toBeCloseTo(-490, 5);

    // Verify 3D projection: after dragging right, the 6:00 near rim (v = +60) moves RIGHT (+sx),
    // the 12:00 far rim (v = -60) moves LEFT (-sx), and 3:00 (u = +60) moves UP (-sy), matching macOS.
    const angles = computeDiscCssAngles({
      zoom: 1,
      cameraPitchDeg: draggedRight.cameraPitchDeg,
      cameraYawDeg: draggedRight.cameraYawDeg,
      tiltDeg: 0,
      stereoEye: "center",
    });
    expect(angles.rotateZDeg).toBeCloseTo(-20, 5);
    const rim6 = projectDiscLocalPoint(0, 60, angles)!;
    const rim12 = projectDiscLocalPoint(0, -60, angles)!;
    const rim3 = projectDiscLocalPoint(60, 0, angles)!;
    const rim9 = projectDiscLocalPoint(-60, 0, angles)!;
    expect(rim6.sx).toBeGreaterThan(15);
    expect(rim12.sx).toBeLessThan(-15);
    expect(rim3.sy).toBeLessThan(-15);
    expect(rim9.sy).toBeGreaterThan(15);
  });

  it("respects camera axis locks", () => {
    const start = { cameraYawDeg: -90, cameraPitchDeg: 60 };
    expect(computeCameraOrbitDrag(start, 40, 40, "horizontalOnly")).toEqual({
      cameraYawDeg: -106,
      cameraPitchDeg: 60,
    });
    expect(computeCameraOrbitDrag(start, 40, 40, "verticalOnly")).toEqual({
      cameraYawDeg: -90,
      cameraPitchDeg: 72,
    });
    expect(computeCameraOrbitDrag(start, 40, 40, "locked")).toEqual({
      cameraYawDeg: -90,
      cameraPitchDeg: 60,
    });
  });

  it("matches macOS Option+drag studio lamp sign", () => {
    // macOS: lightAzimuthDeg -= dx * 0.5, lightElevationDeg -= dy * 0.3
    const right = computeLampDrag({ az: 225, el: 35 }, 40, 0);
    expect(right.az).toBe(205);
    expect(right.el).toBe(35);

    const up = computeLampDrag({ az: 10, el: 35 }, 40, -30);
    expect(up.az).toBe(350);
    expect(up.el).toBe(44);
  });

  it("round-trips CSS projection and unprojection across arbitrary orbit, tilt, pitch, and zoom", () => {
    const configs = [
      {
        zoom: 1,
        cameraPitchDeg: 86,
        cameraYawDeg: -90,
        tiltDeg: 0,
        stereoEye: "center" as const,
      },
      {
        zoom: 1.35,
        cameraPitchDeg: 42,
        cameraYawDeg: -145,
        tiltDeg: 18,
        stereoEye: "left" as const,
      },
      {
        zoom: 0.82,
        cameraPitchDeg: 28,
        cameraYawDeg: 35,
        tiltDeg: -20,
        stereoEye: "right" as const,
      },
      {
        zoom: 1.9,
        cameraPitchDeg: 55,
        cameraYawDeg: -270,
        tiltDeg: 6,
        stereoEye: "center" as const,
      },
    ];
    const samples: Array<[number, number]> = [
      [0, 0],
      [180, -95],
      [-210, 140],
      [0, -240],
      [250, 0],
    ];
    for (const cfg of configs) {
      const angles = computeDiscCssAngles(cfg);
      expect(formatDiscCssTransform(angles)).toContain("rotateZ(");
      for (const [u, v] of samples) {
        const projected = projectDiscLocalPoint(u, v, angles);
        expect(projected).not.toBeNull();
        const recovered = unprojectDiscClientOffset(
          projected!.sx,
          projected!.sy,
          angles,
        );
        expect(recovered).not.toBeNull();
        expect(recovered!.u).toBeCloseTo(u, 6);
        expect(recovered!.v).toBeCloseTo(v, 6);
      }
    }
  });
});
