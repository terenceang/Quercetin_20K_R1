# Headless Schematic Authoring & Validation Reference

This reference covers authoring, wiring, inspecting, and validating KiCad schematics programmatically with the KiCad MCP server. Tool names include the `kicad_` prefix exposed in this environment.

---

## 1. Fast Batch Authoring Recipe

Prefer batch tools for speed, grid compliance, and atomicity.

### Step 1: Initialize Sheet
```json
// kicad_create_schematic(name="PowerStage", path="C:/work/MyBoard/PowerStage.kicad_sch")
{
  "name": "PowerStage",
  "path": "C:/work/MyBoard/PowerStage.kicad_sch"
}
```
If the project already exists, `kicad_create_project(path, name)` creates the root sheet and PCB.

### Step 2: Batch Add & Connect
`kicad_batch_add_and_connect(schematicPath, components, labelType)` places symbols and attaches named nets to pins in one call:
```json
{
  "schematicPath": "C:/work/MyBoard/PowerStage.kicad_sch",
  "labelType": "global_label",
  "components": [
    {
      "symbol": "Device:R",
      "reference": "R1",
      "value": "10k",
      "position": { "x": 101.6, "y": 76.2 },
      "nets": { "1": "3V3", "2": "MCU_RESET_N" }
    },
    {
      "symbol": "Device:C",
      "reference": "C1",
      "value": "100nF",
      "position": { "x": 114.3, "y": 76.2 },
      "nets": { "1": "MCU_RESET_N", "2": "GND" }
    }
  ]
}
```
Notes:
- The symbol field is `symbol` (`"Library:Name"`), not `libId`.
- Nets use `nets`, not `connections`.
- `labelType` is top-level. It applies to every net wired in this call.
- Optional per component: `footprint`, `rotation`, `unit`.
- For placement only, use `kicad_batch_add_components(schematicPath, components, origin_x, origin_y, auto_position_fields)`.

### Step 3: Flag Genuine No-Connects
`kicad_batch_add_no_connects(schematicPath, pins)` marks intentionally unused pins so ERC does not report pin-not-connected:
```json
{
  "schematicPath": "C:/work/MyBoard/PowerStage.kicad_sch",
  "pins": [
    { "componentRef": "U1", "pinName": "NC1" },
    { "componentRef": "U1", "pinName": "NC2" }
  ]
}
```
For a single pin: `kicad_add_no_connect(schematicPath, componentRef="U1", pinNumber="7")`.
The parameter names are `componentRef` / `pinName`, not `ref` / `pin`.

### Step 4: Annotate
`kicad_annotate_schematic(schematicPath)` assigns `R1`, `C1`, `U1`, … across the whole project.

---

## 2. Wiring, Labels, and Grid

### Net Labels
- `kicad_connect_to_net(schematicPath, componentRef="R1", pinName="2", netName="MCU_RESET_N")`
  is the safest single-pin path; it snaps the label to the exact pin endpoint.
- `kicad_batch_connect(schematicPath, connections={"R1":{"1":"3V3","2":"MCU_RESET_N"}}, labelType="label")`
  is the batched equivalent.
- `kicad_add_schematic_net_label(schematicPath, netName="SPI_SCK", componentRef="U2", pinNumber="14", labelType="global_label")`
  when a label must be placed on a pin. Supply `position=[x, y]` only when no pin reference is available.
- `labelType` values: `label` (sheet-local), `global_label` (cross-sheet by name), `hierarchical_label` (sheet interface).

### Wires
`kicad_add_schematic_wire(schematicPath, waypoints, snapToPins=true, snapTolerance=1.0)`:
```json
{
  "schematicPath": "C:/work/MyBoard/PowerStage.kicad_sch",
  "waypoints": [[101.6, 76.2], [101.6, 81.28], [114.3, 81.28], [114.3, 76.2]],
  "snapToPins": true
}
```
- `waypoints` is an array of `[x, y]` pairs — there are no `start` / `end` arguments.
- The first and last points snap to the nearest pin; intermediate points are not snapped.
- Add intermediate waypoints to route around component bodies. Never draw a wire across a symbol.
- Inspect mistakes with `kicad_find_wires_crossing_symbols`, `kicad_find_orphaned_wires`, and `kicad_list_floating_labels`.

### Geometric Rules
1. **Connection grid**: 1.27 mm (50 mil). Place symbol origins on a 2.54 mm (100 mil) grid.
   Valid: `(101.6, 76.2)`. Invalid: `(101.55, 76.1)`.
2. **Component spacing**: keep adjacent symbols at least 12.7 mm (0.5 in) apart; global labels extend roughly 7.6 mm from the pin.
3. **Off-grid healing**: `kicad_lint_offgrid(schematicPath, fix=true)` reports and byte-exactly snaps offenders.
   `kicad_snap_to_grid(schematicPath, gridSize=1.27)` is a broader rewrite — useful only when many elements are off-grid.

---

## 3. Hierarchical vs Global Net Strategies

### Strategy A: Global Labels (recommended for automated synthesis)
- Use `"labelType": "global_label"` in `kicad_batch_add_and_connect` or `kicad_batch_connect`.
- Global labels connect nets across sheets by name; no sheet pins required.
- Good for power rails (`VCC`, `GND`, `+3V3`, `+5V`) and shared buses (`SPI_SCK`, `I2C_SDA`).

### Strategy B: Hierarchical Sheets
1. Create and link a child sheet:
   `kicad_create_hierarchical_subsheet(parentSchematicPath, subsheetPath, sheetName, position={x,y}, size={width,height})`.
2. Add pins on the parent sheet block:
   `kicad_add_sheet_pin(schematicPath, sheetName, pinName, pinType, position=[x,y], orientation)`.
3. In the child sheet, add matching labels:
   `kicad_add_schematic_hierarchical_label(schematicPath, text=pinName, position=[x,y], shape="input")`.

Inspect with `kicad_get_sheet_properties(schematicPath)`, `kicad_list_schematic_labels`, and `kicad_get_wire_connections`.

---

## 4. ERC Triage & Resolution

Run `kicad_run_erc(schematicPath)`. Review with these rules:

1. **Decode coordinates**: some server versions report ERC positions scaled by 100.
   `@ (0.78, 1.25)` means `(78.0 mm, 125.0 mm)`. Confirm against the rendered SVG before moving anything.
2. **Power flags (`PWR_FLAG`)**:
   - Every power net needs exactly one source.
   - A regulator output typed `power_output` already drives the net — do **not** add a flag.
   - Power arriving through a `passive` pin (barrel jack, header) needs one `power:PWR_FLAG`.
   - Multiple flags produce `Power output and Power output are connected`.
3. **Unconnected pins**: every pin must connect to a wire, label, power symbol, or `kicad_add_no_connect`.
4. **Benign warnings**:
   - `Symbol 'X' doesn't match copy in library`: harmless embedded-library drift.
   - `The current configuration does not include the symbol library`: project-local library not in the global table.
   - Cross-sheet undriven pins in single-sheet ERC: resolve by running ERC from the root sheet.

Additional checks:
- `kicad_validate_schematic(schematicPath)` before ERC for structural faults.
- `kicad_run_erc` is ground truth; `kicad_list_schematic_nets` and `kicad_generate_netlist` confirm topology.
- `kicad_suggest_schematic_declutter(schematicPath, apply=false)` re-orients overlapping labels without moving anchors.

---

## 5. Vendor Symbol Repair (`kicad_repair_flat_symbols`)

Vendor symbols from SnapEDA, SamacSys, EasyEDA, or UltraLibrarian often omit the `_1_1` sub-unit wrapper:
- KiCad GUI/CLI accepts them; `kicad-skip` throws `schematic_load_failed`.
- **Solution**: `kicad_repair_flat_symbols(path, dryRun=true)` to preview, then `dryRun=false` to write.
- Apply to both the source `.kicad_sym` and any `.kicad_sch` that embedded the symbol.
- Validate afterwards with `kicad_validate_symbol_library(libraryPath)` or `kicad_validate_schematic(schematicPath)`.

---

## 6. Useful Inspection Tools

| Tool | Use |
| :--- | :--- |
| `kicad_get_schematic_pin_locations` | Exact post-rotation pin coordinates before placing labels/wires. |
| `kicad_list_schematic_components` | References, values, positions, pins. |
| `kicad_get_schematic_component` | Every field and field-label position for one reference. |
| `kicad_get_net_connections` / `kicad_get_wire_connections` | Net membership and wire topology. |
| `kicad_get_elements_in_region` | What occupies a coordinate rectangle. |
| `kicad_find_overlapping_elements` | Duplicate power symbols, stacked labels, collinear wires. |
| `kicad_autoplace_schematic_fields` | Move Reference/Value labels clear of bodies and labels. |
