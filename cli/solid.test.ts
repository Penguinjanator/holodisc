import { expect, test } from "vitest";
import { mkdtempSync, readFileSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { compileSolid, writeSolid } from "./solid";

const fixtures = resolve("core/schema/fixtures");
const noPrimitive = (): never => { throw new Error("Unexpected fallback"); };

test("the recipe reproduces the native reader fixture without overwriting projects", () => {
  const temp = mkdtempSync(join(tmpdir(), "holodisc-recipe-"));
  try {
    const input = join(fixtures, "solid.json");
    const out = join(temp,"test.holodisc");
    writeSolid(input, out, noPrimitive);
    const fixture = join(fixtures,"Windows.holodisc");
    const project = JSON.parse(readFileSync(join(fixture,"project.json"),"utf8"));
    for (const file of ["project.json",project.layers[0].mesh])
      expect(readFileSync(join(out,file)).equals(readFileSync(join(fixture,file)))).toBe(true);
    expect(() => writeSolid(input,out,noPrimitive)).toThrow();
    expect(existsSync(join(out,"project.json"))).toBe(true);
    expect(compileSolid({subject:"Windows logo",parallax:"balanced"},noPrimitive).project.layers[0].depthScale).toBe(.5);
  } finally { rmSync(temp,{recursive:true,force:true}); }
});

test("supports custom geometry and rejects ambiguous or invalid inputs", () => {
  const mesh = {positions:[0,0,0,1,0,0,0,1,0,0,0,1],indices:[0,2,1,0,1,3,1,2,3,2,0,3]};
  expect(compileSolid({subject:"tetrahedron",mesh}, noPrimitive).bytes.readUInt32LE(4)).toBe(12);
  for (const spec of [{subject:"missing"},{subject:"Windows logo",bevel:1},{subject:"star",version:2},
    {subject:"bad",mesh:{...mesh,indices:[...mesh.indices,0,1,4]}},
    {subject:"bad",mesh:{...mesh,indices:[...mesh.indices,1,1,1]}}])
    expect(() => compileSolid(spec,noPrimitive)).toThrow();
});
