# Portable solid recipes

An agent can write a short JSON recipe and compile it to the same editable
`.holodisc` directory that Studio opens on macOS and Windows. The CLI runs
locally. It creates a new directory and never starts a burn.

```sh
npm run holodisc -- create --input core/schema/fixtures/solid.json --out Logo.holodisc
```

```json
{"version":1,"subject":"Windows logo","parallax":"maximum","bevel":0}
```

Use `Windows logo`, `star`, `torus` or `crystal` for built-in geometry. For any
other subject include a closed triangle mesh. The name alone cannot generate
arbitrary geometry. Supply XYZ triples in `mesh.positions` and zero-based
triangle triples in `mesh.indices`, with consistent outward winding. Use Z for
height. Input limits and supported keys are in `holodisc-solid.v1.schema.json`.

```json
{"subject":"Tetrahedron","mesh":{"positions":[0,0,0, 1,0,0, 0,1,0, 0,0,1],"indices":[0,2,1, 0,1,3, 1,2,3, 2,0,3]}}
```

The default targets 10 mm of depth on a full BD-R. Use `balanced` for 5 mm.
The logo spans the disc around the hub. Other meshes fit in a 24 mm circle at
a radius of 41 mm. The recipe uses flat facets and eight neutral views. Keep
the assets folder with project.json when moving the project.

Check the preview before burning. The movement estimate uses the visible
depth range and the extreme camera angles. A warning can indicate dim views,
little change in the silhouette, too little depth or possible blur. These
checks cannot predict the brightness of a physical disc under a specific light.
