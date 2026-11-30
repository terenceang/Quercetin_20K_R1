# PCB Layout & Routing Reference

This guide covers PCB initialization, placement, routing, copper zones, and DRC with the KiCad MCP server. Tool names include the `kicad_` prefix exposed in this environment.

---

## 1. Board Initialization & Synchronization

1. **Board Outline** — `kicad_add_board_outline(shape, params)`:
   ```json
   {
     "shape": "rectangle",
     "params": { "x": 0, "y": 0, "width": 80, "height": 50, "unit": "mm" }
   }
   ```
   - `shape`: `rectangle`, `rounded_rectangle` (add `cornerRadius`), `circle` (add `radius`), or `polygon` (provide `points`).
   - Replace an existing perimeter with `kicad_replace_board_outline(shape, params)`; remove it with `kicad_clear_board_outline`.
   - Draw non-outline artwork with `kicad_add_board_text`, `kicad_list_graphics`, `kicad_update_graphic`, `kicad_delete_graphic`.

2. **Board Size / Origin**
   - `kicad_set_board_size(width=80, height=50, unit="mm")`.
   - `kicad_set_board_origin(boardPath, x=0, y=0, unit="mm", type="aux")`.
   - `kicad_get_board_origin(boardPath)` reads back aux/grid origins.

3. **Mounting Holes** — `kicad_add_mounting_hole(position, diameter, padDiameter)`:
   ```json
   {
     "position": { "x": 3.5, "y": 3.5, "unit": "mm" },
     "diameter": 3.2,
     "padDiameter": 6.0
   }
   ```
   Omit `padDiameter` for a plain NPTH.

4. **Sync from Schematic** — `kicad_sync_schematic_to_board(schematicPath, boardPath)`.
   This pulls footprints, nets, and pin bindings onto the PCB. Does **not** preserve manual placement on first sync.
   If everything lands at the origin, `kicad_hierarchical_place(boardPath)` clusters footprints by schematic sheet.

---

## 2. Component Placement

1. **Move & Rotate**
   - `kicad_move_component(reference="U1", position={x:40, y:25, unit:"mm"}, rotation=0, layer="F.Cu")`.
   - `rotation` (not `angle`) is absolute. `layer` flips the part when it differs from the current side.
   - `kicad_batch_move_components(moves={R1:{position:{x:50,y:30,unit:"mm"}, rotation:90}}, dryRun=false)`
     is transactional: one bad reference aborts the whole batch.
2. **Align & Distribute**
   - `kicad_align_components(references=["R1","R2","R3"], alignmentType="horizontal", spacing=2.5)`.
   - `alignmentType`: `horizontal`, `vertical`, or `grid`. Optional `referenceComponent` anchors the group.
3. **Placement Validation**
   - `kicad_check_courtyard_overlaps()` audits the current board.
   - `kicad_check_courtyard_overlaps(positions={R1:[x,y,rotation]})` validates a **proposed** move before applying it.
   - `kicad_check_placement_clearance(refs=["U1"], margin=0, padClearance=0)` classifies body/courtyard/pad conflicts.
   - `kicad_get_ratsnest()` returns remaining airwires and estimated lengths.
   - `kicad_suggest_placement(refs=[...], locked=[...], apply=false)` proposes a force-directed, rotation-aware layout.
     Always dry-run first and validate the proposals with `check_courtyard_overlaps(positions=...)`.
4. **Housekeeping**
   - `kicad_group_components(references, groupName)`, `kicad_duplicate_component`, `kicad_replace_component`, `kicad_delete_component`.
   - `kicad_get_component_list`, `kicad_find_component`, `kicad_get_component_geometry`, `kicad_get_pads`.

---

## 3. Routing Best Practices

### Pad-to-Pad Routing (`kicad_route_pad_to_pad`) — Primary Method
```json
{
  "fromRef": "U1",
  "fromPad": "14",
  "toRef": "C1",
  "toPad": "1",
  "layer": "F.Cu",
  "width": 0.25
}
```
- Looks up exact pad coordinates.
- Associates the trace with the pads' net (or accepts an explicit `net` override).
- Inserts a via automatically when the pads are on different copper layers.
- Prefer this over manual coordinate math.

### Manual Segment Routing (`kicad_route_trace`)
```json
{
  "start": { "x": 15.0, "y": 20.0, "unit": "mm" },
  "end":   { "x": 35.0, "y": 20.0, "unit": "mm" },
  "layer": "F.Cu",
  "width": 0.3,
  "net": "SPI_CLK"
}
```
- `net` is **required**.
- No layer changes: add a via with `kicad_add_via(position={x,y,unit:"mm"}, net="SPI_CLK", viaType="through")`
  and route the next segment on the new layer.
- Curved traces: `kicad_route_arc_trace(start, mid, end, layer, width, net)`.

### Differential Pairs (`kicad_route_differential_pair`)
```json
{
  "positivePad": { "reference": "J1", "pad": "1" },
  "negativePad": { "reference": "J1", "pad": "2" },
  "layer": "F.Cu",
  "width": 0.2,
  "gap": 0.15,
  "positiveNet": "USB_D_P",
  "negativeNet": "USB_D_N"
}
```
The arguments are pad objects plus separate positive/negative net names — not `netP` / `netN`.

### Autorouting via Freerouting
1. `kicad_check_freerouting()` verifies Java and the Freerouting JAR.
2. `kicad_autoroute(boardPath, attempts=3, targetNets=["USB_D_P","USB_D_N"], timeout=300)`.
   `kicad_autoroute` exports the DSN, runs Freerouting, scores attempts, and imports the winning SES itself.
3. Use `kicad_export_dsn(boardPath, outputPath)` + `kicad_import_ses(sesPath, boardPath)` only for an external Freerouting run.

### Reusing Routing
`kicad_copy_routing_pattern(sourceRefs=["U1","R1","C1"], targetRefs=["U2","R2","C2"], includeVias=true)`
copies traces/vias using the offset between the first source and first target.

---

## 4. Copper Zones & Ground Stitching

1. **Ground / Power Pours**
   - `kicad_add_copper_pour(layer="B.Cu", net="GND", outline, clearance=0.3)`:
     ```json
     {
       "layer": "B.Cu",
       "net": "GND",
       "outline": [
         { "x": 0.5, "y": 0.5 }, { "x": 79.5, "y": 0.5 },
         { "x": 79.5, "y": 49.5 }, { "x": 0.5, "y": 49.5 }
       ],
       "clearance": 0.3
     }
     ```
   - Or `kicad_add_zone(layer, net, points, unit="mm", clearance=0.3, minWidth=0.2, padConnection="thermal")`
     for explicit `minWidth` and pad-connection control.
   - `add_copper_pour` has no `minThickness` argument.
2. **Refill Zones**
   - After routing or moving parts: `kicad_refill_zones()`.
   - Audit with `kicad_query_zones(net=..., layer=...)`.
3. **Ground Stitching Vias**
   ```json
   {
     "gndNet": "GND",
     "strategies": ["grid", "around_refs", "in_zones"],
     "densifyRefs": ["U1", "U2"],
     "spacing": 5.0,
     "clearance": 0.2,
     "viaSize": 0.6,
     "viaDrill": 0.3,
     "edgeMargin": 0.5,
     "dryRun": true
   }
   ```
   - Parameter names are `gndNet`, `viaSize`, `viaDrill` — not `net`, `size`, `drill`.
   - Run `dryRun=true` first; the tool collision-checks every copper layer.
   - `strategies` may be combined: `grid`, `around_refs`, `in_zones`.

---

## 5. Design Rules & DRC Verification

1. **Net Classes**
   - `kicad_create_netclass(name="Power", clearance=0.3, traceWidth=0.5, viaDiameter=0.8, viaDrill=0.4, nets=["VCC","GND"])`.
   - `kicad_assign_net_to_class(net="VCC", netClass="Power")`.
   - Parameter is `viaDiameter`, not `viaDia`.
2. **Global / Per-Layer Rules**
   - `kicad_get_design_rules()` / `kicad_set_design_rules(clearance, trackWidth, viaDiameter, viaDrill, ...)`.
   - `kicad_set_layer_constraints(layer="F.Cu", minClearance=0.15, minTrackWidth=0.15, ...)`.
3. **Run DRC**
   - `kicad_run_drc()` — no board argument; operates on the loaded board. Optional `reportPath`.
   - `kicad_get_drc_violations(severity="all")` — `error`, `warning`, or `all`.
   - `kicad_check_clearance(item1={...}, item2={...})` checks one specific pair.
   - Gate fabrication on 0 clearance violations, 0 unrouted nets, and 0 shorts.

---

## 6. Board Inspection & Query

| Tool | Use |
| :--- | :--- |
| `kicad_get_board_info`, `kicad_get_board_extents` | Layer count, dimensions, bounds. |
| `kicad_get_layer_list`, `kicad_add_layer` | Stackup inspection and layer creation. |
| `kicad_get_component_properties`, `kicad_get_component_pads`, `kicad_get_pad_position` | Exact ref/pad geometry before routing. |
| `kicad_get_nets_list`, `kicad_get_net_pads` | Net membership and statistics. |
| `kicad_query_traces`, `kicad_query_zones` | Existing routing and pours by net/layer/bbox. |
| `kicad_get_board_2d_view` | Render copper/outline layers for visual review. |
| `kicad_set_footprint_type` | Mark SMD/THT and exclude from BOM or POS output. |
