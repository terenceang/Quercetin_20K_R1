---
name: kicad
description: >-
  Use this skill whenever working with KiCad PCB design, electronic schematics, or using KiCad MCP tools.
  Covers end-to-end hardware development workflows: project creation, headless schematic authoring,
  component and net placement, ERC/DRC validation, schematic-to-board synchronization, PCB component placement,
  pad-to-pad and differential pair routing, copper fills, JLCPCB parts selection, and manufacturing exports (Gerbers, drill, BOM).
---

# KiCad MCP Design & Authoring Skill

This skill guides the agent through professional, reliable hardware development using the **KiCad MCP Server** and the companion **JLCPCB** server.

> **Tool-name rule:** this environment exposes tools with a server prefix. Use the exact names below
> (`kicad_create_project`, `kicad_run_erc`, `jlcpcb_component_search`, …). The short names often found in
> upstream docs (`create_project`, `run_erc`) will not resolve. If a tool is missing, discover the current
> name instead of guessing.

---

## 1. End-to-End Design Workflow

```
[Project Setup] ──> [Schematic Capture] ──> [ERC Verification] ──> [Sync to PCB]
                                                                        │
[Manufacturing Files] <── [DRC Verification] <── [PCB Routing] <── [PCB Layout]
```

---

## 2. Standard Stages & MCP Tool Usage

### Stage 1: Project Setup & Board Outline
- **Create Project**: `kicad_create_project(path="C:/work/MyBoard", name="MyBoard")` creates `.kicad_pro`, `.kicad_sch`, `.kicad_pcb`.
- **Set Dimensions**: `kicad_set_board_size(width=100, height=80, unit="mm")`.
- **Set Origin**: `kicad_set_board_origin(boardPath=".../MyBoard.kicad_pcb", x=0, y=0, unit="mm", type="aux")`.
- **Add Board Perimeter**:
  `kicad_add_board_outline(shape="rectangle", params={x:0, y:0, width:100, height:80, unit:"mm"})`.
  Use `shape="rounded_rectangle"` with `cornerRadius`, or `shape="polygon"` with `points`.
- **Mounting Holes**: `kicad_add_mounting_hole(position={x:3.5, y:3.5, unit:"mm"}, diameter:3.2, padDiameter:6.0)`.

### Stage 2: Schematic Authoring (Headless Mode)
- **Preferred batch call**: `kicad_batch_add_and_connect(schematicPath, components, labelType)`.
  ```json
  {
    "schematicPath": "C:/work/MyBoard/MyBoard.kicad_sch",
    "labelType": "global_label",
    "components": [
      { "symbol": "Device:R", "reference": "R1", "value": "10k",
        "position": { "x": 101.6, "y": 76.2 },
        "nets": { "1": "3V3", "2": "MCU_RESET_N" } },
      { "symbol": "Device:C", "reference": "C1", "value": "100nF",
        "position": { "x": 114.3, "y": 76.2 },
        "nets": { "1": "MCU_RESET_N", "2": "GND" } }
    ]
  }
  ```
  Component fields: `symbol` (`"Library:Name"`), `reference`, optional `value`, `footprint`, `position`, `rotation`, `nets`.
  `labelType` is **one top-level argument**, not per component.
- **Single Component**: `kicad_add_schematic_component(schematicPath, symbol="Device:R", reference="R1", value="10k", footprint="Resistor_SMD:R_0603_1608Metric", position={x:101.6, y:76.2})`.
- **Bind Pins to Nets**:
  - One pin: `kicad_connect_to_net(schematicPath, componentRef="R1", pinName="1", netName="3V3")`.
  - Many pins: `kicad_batch_connect(schematicPath, connections={R1:{1:"3V3",2:"MCU_RESET_N"}}, labelType="label")`.
  - Explicit label: `kicad_add_schematic_net_label(schematicPath, netName="SPI_SCK", position=[x, y], labelType="label")`
    (types: `label`, `global_label`, `hierarchical_label`). Snapping to a pin is safer:
    pass `componentRef` + `pinNumber` instead of `position`.
- **Wiring**: `kicad_add_schematic_wire(schematicPath, waypoints=[[x1,y1],[x2,y2]], snapToPins=true)`.
  Add intermediate waypoints to route around bodies. Endpoints snap to the nearest pin by default.
- **Unconnected Pins**: `kicad_batch_add_no_connects(schematicPath, pins=[{componentRef:"U1", pinName:"NC1"}])`
  or `kicad_add_no_connect(schematicPath, componentRef="U1", pinNumber="7")`.
- **Annotation**: `kicad_annotate_schematic(schematicPath)`.
- **Hierarchy**:
  - Create and link in one step: `kicad_create_hierarchical_subsheet(parentSchematicPath, subsheetPath, sheetName, position, size)`.
  - Or link an existing sheet: `kicad_add_hierarchical_sheet(schematicPath, subsheetPath, sheetName, position={x,y}, size={width,height})`.
  - Parent pins: `kicad_add_sheet_pin(schematicPath, sheetName, pinName, pinType, position=[x,y], orientation)`.
  - Child labels: `kicad_add_schematic_hierarchical_label(schematicPath, text, position=[x,y], shape="input")`.

### Stage 3: Schematic Validation (ERC)
- **Structural check first**: `kicad_validate_schematic(schematicPath, runKicadCli=true)` — reports the line/column of syntax or parenting faults.
- **Run ERC**: `kicad_run_erc(schematicPath)` — aim for **0 errors**.
- **Inspect visually**: `kicad_export_schematic_svg(schematicPath, outputPath)` or `kicad_get_schematic_view(schematicPath)`.
  For the full export option set use `kicad_export_sch_svg(schematicPath, outputDir, ...)` / `kicad_export_sch_pdf(...)`.
- **Verify Connectivity**: `kicad_generate_netlist(schematicPath)` (JSON in-conversation) or `kicad_list_schematic_nets(schematicPath)`.

### Stage 4: Syncing Schematic to PCB
- **Synchronize**: `kicad_sync_schematic_to_board(schematicPath, boardPath)` (equivalent to F8 / Update PCB from Schematic).
- Footprints and net connections are populated onto the PCB layout.
- If many footprints land stacked at the origin, run `kicad_hierarchical_place(boardPath)` for a sheet-aware first pass.

### Stage 5: PCB Placement
- **Position Footprints**: `kicad_move_component(reference="U1", position={x:40, y:25, unit:"mm"}, rotation=0, layer="F.Cu")`.
- **Batch Move**: `kicad_batch_move_components(moves={R1:{position:{x:50,y:30,unit:"mm"}, rotation:90}}, dryRun=false)`.
- **Align & Distribute**: `kicad_align_components(references=["R1","R2","R3"], alignmentType="horizontal", spacing=2.5)`.
- **Auto-place suggestion**: `kicad_suggest_placement(refs=[...], locked=[...], apply=false)` — dry-run by default.
- **Inspect Clearances**:
  - `kicad_get_ratsnest()` for unrouted connections.
  - `kicad_check_courtyard_overlaps(refs=[...], positions={R1:[x,y,rot]})` to validate a proposed move before applying it.
  - `kicad_check_placement_clearance(refs=["U1"])`.

### Stage 6: PCB Routing & Copper Pours
- **Pad-to-Pad Routing (Recommended)**: `kicad_route_pad_to_pad(fromRef, fromPad, toRef, toPad, layer="F.Cu", width=0.25)`.
  - Looks up pad coordinates, assigns the pad's net, and inserts a via automatically when the pads are on different copper layers.
- **Segment Routing**: `kicad_route_trace(start={x,y,unit:"mm"}, end={x,y,unit:"mm"}, layer="F.Cu", width=0.3, net="SPI_CLK")`.
  `net` is required. It does **not** change layers.
- **Arcs**: `kicad_route_arc_trace(start, mid, end, layer, width, net)`.
- **Differential Pairs**:
  `kicad_route_differential_pair(positivePad={reference,pad}, negativePad={reference,pad}, layer="F.Cu", width=0.2, gap=0.15, positiveNet="USB_D_P", negativeNet="USB_D_N")`.
- **Ground / Power Planes**:
  - `kicad_add_copper_pour(layer="B.Cu", net="GND", outline=[{x:0.5,y:0.5},...], clearance=0.3)`
  - or `kicad_add_zone(layer="B.Cu", net="GND", points=[...], unit="mm", clearance=0.3, minWidth=0.2, padConnection="thermal")`.
  - Stitch: `kicad_add_gnd_stitching_vias(gndNet="GND", strategies=["grid","in_zones"], spacing=5.0, clearance=0.2, viaSize=0.6, viaDrill=0.3, dryRun=true)`.
  - Refresh: `kicad_refill_zones()`.
- **Replicate Routing**: `kicad_copy_routing_pattern(sourceRefs=[...], targetRefs=[...], includeVias=true)`.
- **Autorouting**: `kicad_check_freerouting()` then `kicad_autoroute(boardPath, attempts=3, targetNets=[...])`;
  `kicad_autoroute` handles DSN export and SES import itself. Use `kicad_export_dsn` / `kicad_import_ses` only for an external Freerouting run.

### Stage 7: PCB Validation (DRC)
- **Run DRC**: `kicad_run_drc()` (operates on the loaded board, optional `reportPath`).
- Inspect issues with `kicad_get_drc_violations(severity="all")`.
- Check clearances with `kicad_check_clearance(item1={type:"track",id:"..."}, item2={type:"pad",...})` or `kicad_get_design_rules()`.
- Fix any short circuits, disconnected nets, or clearance violations before exporting.

### Stage 8: Manufacturing & Fabrication Exports
- **Gerbers & Drill**:
  - `kicad_export_gerbers(outputDir, boardPath, layers=[...], generateDrillFiles=false)`
  - `kicad_export_drill(outputDir, boardPath)`
  - Single-file plot: `kicad_export_gerber_single(outputPath, layers=[...])`.
- **Assembly Data**:
  - `kicad_export_bom(outputPath, format="CSV")` — first argument is a file path.
  - `kicad_export_pos(outputPath, format="csv", units="mm", side="both")` (pick-and-place).
  - Schematic BOM: `kicad_export_sch_bom(schematicPath, outputPath, ...)`.
- **Documentation & 3D**:
  - `kicad_export_pcb_pdf(outputPath, layers=[...])` or `kicad_export_pcb_svg(outputPath)`.
  - `kicad_export_3d(outputPath, format="STEP", includeComponents=true)`.
  - Interchange: `kicad_export_ipc2581`, `kicad_export_odb`, `kicad_export_ipcd356`, `kicad_export_gencad`.

---

## 3. Critical Golden Rules & Headless Gotchas

### 1. The 1.27 mm Connection Grid Rule
- KiCad schematic pins connect on a strict **1.27 mm (50 mil)** grid.
- **Always place symbol origins on a 2.54 mm grid** (pin offsets are multiples of 1.27 mm).
- An off-grid wire or component can poison junction resolution across the entire sheet.
- **Diagnostic / Fix**: `kicad_lint_offgrid(schematicPath, fix=true)` reports and byte-exactly snaps offenders.
  `kicad_snap_to_grid(schematicPath)` is a broader rewrite; prefer `lint_offgrid` when connectivity is the issue.

### 2. Two Parsers: `kicad-cli` vs `kicad-skip`
- `kicad-cli` (`kicad_run_erc`, export tools) is KiCad's ground truth.
- `kicad-skip` (used for fast headless inspections/edits) is stricter.
- If a skip tool fails with `schematic_load_failed`, check for flat symbols or syntax violations with `kicad_validate_schematic`.
- A design is only verified when:
  1. `kicad_run_erc` reports **0 errors**;
  2. the schematic SVG is rendered and visually verified;
  3. the netlist matches pin topology.

### 3. Flat Vendor Symbol Repair
- Vendor symbols (SnapEDA, SamacSys, EasyEDA) often omit the required sub-unit wrapper `(symbol "NAME_1_1" ...)`.
- This causes `kicad-skip` to crash.
- **Fix**: `kicad_repair_flat_symbols(path, dryRun=true)` on the `.kicad_sym` file and on any `.kicad_sch` that embedded it; re-run with `dryRun=false` to write.

### 4. Power Nets & Single PWR_FLAG Rule
- Every power rail (e.g. `VCC`, `+3V3`, `+5V`, `GND`) requires exactly **one** power driver design-wide.
- If powered by a voltage regulator with a `power_output` pin, **do NOT** add a `PWR_FLAG`.
- If powered through a passive connector or pin, add **one** `power:PWR_FLAG` at the power source.
- Multiple flags on the same net cause `Power output and Power output are connected` errors in ERC.

### 5. Always Prefer `kicad_route_pad_to_pad`
- `kicad_route_pad_to_pad` looks up both pads, matches their net, and inserts a layer-transition via.
- Use `kicad_route_trace` only for explicit waypoints on a single layer — it requires `net` and never adds vias.

### 6. Validate Before ERC
- Run `kicad_validate_schematic` after any tool that rewrites the schematic, then `kicad_run_erc`.
- Rendered SVG is a required check for symbol overlap, off-sheet labels, and text collisions.

---

## 4. Sub-Guides & Detailed References

For specialized workflows and full parameter references:
- **[Schematic Headless Workflow](references/schematic_workflow.md)**: Multi-sheet hierarchy, batch authoring, ERC triage, label placement.
- **[PCB Layout & Routing Reference](references/pcb_routing_workflow.md)**: Routing strategies, clearances, netclasses, zone pours, stitching.
- **[Parts & Libraries Guide](references/parts_and_libraries.md)**: JLCPCB catalog search, LCSC part numbers, custom footprints & symbols.
- **[Complete Tool Catalog](references/tool_catalog.md)**: Index and description of KiCad MCP tools by category.
