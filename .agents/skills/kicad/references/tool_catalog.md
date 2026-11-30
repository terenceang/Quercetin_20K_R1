# KiCad MCP Server Tool Catalog

Tools are exposed with their server prefix: `kicad_*` for the KiCad server and `jlcpcb_*` for the JLCPCB server.
Signatures below use the real argument names; the live schema is authoritative if a tool evolves.

_Synced against the live MCP tool surface on 2026-10-18 (240+ KiCad tools exposed). This catalog lists the
everyday subset; run tool discovery for the long tail of board-inspection and export helpers._

---

## 1. Project & Board Setup

| Tool | Description |
| :--- | :--- |
| `kicad_create_project(path, name)` | Create `.kicad_pro`, root `.kicad_sch`, and `.kicad_pcb`. |
| `kicad_open_project(filename)` / `kicad_close_project(save=true)` | Open or close a project session. |
| `kicad_create_schematic(name, path)` | Create a standalone schematic sheet. |
| `kicad_set_board_size(width, height, unit)` | Define rectangular board dimensions. |
| `kicad_set_board_origin(boardPath, x, y, unit, type)` | Set aux or grid origin. |
| `kicad_get_board_origin(boardPath)` | Read back aux/grid origins. |
| `kicad_add_board_outline(shape, params)` | Draw Edge.Cuts perimeter (rectangle, rounded_rectangle, circle, polygon). |
| `kicad_replace_board_outline(shape, params)` / `kicad_clear_board_outline()` | Replace or remove the perimeter. |
| `kicad_add_mounting_hole(position, diameter, padDiameter)` | Place NPTH/PTH mounting holes. |
| `kicad_add_board_text(text, position, layer, size)` | Silkscreen/fab text. |
| `kicad_import_svg_logo(pcbPath, svgPath, x, y, width, layer)` | Import vector artwork onto a copper/silk layer. |
| `kicad_import_pcb(inputFile, format)` | Convert PADS/Altium/Eagle/CADSTAR/Allegro/etc. to `.kicad_pcb`. |
| `kicad_import_eagle_project(board_file, schematic_file)` | Convert an Eagle `.brd` + `.sch` pair. |

---

## 2. Schematic Authoring

| Tool | Description |
| :--- | :--- |
| `kicad_batch_add_and_connect(schematicPath, components, labelType)` | **Preferred**: place symbols and attach named nets in one call (`symbol`, `nets`). |
| `kicad_batch_add_components(schematicPath, components, origin_x, origin_y)` | Place many symbols without wiring. |
| `kicad_add_schematic_component(schematicPath, symbol, reference, value, footprint, position, angle)` | Place one symbol (`symbol="Library:Name"`). |
| `kicad_add_schematic_wire(schematicPath, waypoints, snapToPins)` | Draw a wire polyline; endpoints snap to pins. |
| `kicad_connect_to_net(schematicPath, componentRef, pinName, netName)` | Attach a label to one exact pin endpoint. |
| `kicad_batch_connect(schematicPath, connections, labelType)` | Attach labels to many pins (`{ref:{pin:net}}`). |
| `kicad_add_schematic_net_label(schematicPath, netName, position, labelType)` | Explicit label; prefer `componentRef`+`pinNumber` snapping. |
| `kicad_add_no_connect(schematicPath, componentRef, pinNumber)` | Mark one intentionally unused pin. |
| `kicad_batch_add_no_connects(schematicPath, pins)` | Mark many pins (`{componentRef,pinName}`). |
| `kicad_connect_passthrough(schematicPath, sourceRef, targetRef, netPrefix)` | Wire matching pin numbers between two connectors. |
| `kicad_annotate_schematic(schematicPath)` | Assign reference designators design-wide. |
| `kicad_delete_schematic_component(schematicPath, reference)` | Remove a placed symbol. |
| `kicad_edit_schematic_component(schematicPath, reference, ...)` | Update value, footprint, reference, fields, custom properties. |
| `kicad_replace_schematic_component(schematicPath, reference, newSymbol)` | Swap symbol while preserving fields/position. |
| `kicad_move_schematic_component(schematicPath, reference, position)` | Move and stretch attached wires. |
| `kicad_rotate_schematic_component(schematicPath, reference, angle)` | Absolute rotation with optional mirror. |
| `kicad_set_schematic_component_property` / `kicad_remove_schematic_component_property` | Add/remove BOM and sourcing fields. |
| `kicad_autoplace_schematic_fields(schematicPath)` | Move Reference/Value labels clear of bodies. |
| `kicad_suggest_schematic_declutter(schematicPath, apply=false)` | Re-orient overlapping labels without moving anchors. |
| `kicad_lint_schematic_cosmetic(schematicPath, passes)` | Hide pin names, orient labels netlist-safely. |

### Hierarchy

| Tool | Description |
| :--- | :--- |
| `kicad_create_hierarchical_subsheet(parentSchematicPath, subsheetPath, sheetName, position, size)` | Create and link a child sheet. |
| `kicad_add_hierarchical_sheet(schematicPath, subsheetPath, sheetName, position, size)` | Link an existing child sheet. |
| `kicad_remove_hierarchical_sheet(schematicPath, sheetName)` | Unlink a sheet (file kept). |
| `kicad_add_sheet_pin(schematicPath, sheetName, pinName, pinType, position, orientation)` | Add a parent-side sheet pin. |
| `kicad_add_schematic_hierarchical_label(schematicPath, text, position, shape)` | Add the matching child-side label. |
| `kicad_get_sheet_properties(schematicPath)` | List sheets, files, UUIDs, properties. |
| `kicad_set_sheet_property(schematicPath, key, value)` | Attach metadata to a sheet block. |

---

## 3. Schematic Validation & Inspection

| Tool | Description |
| :--- | :--- |
| `kicad_validate_schematic(schematicPath, runKicadCli=true)` | Structural check with line/column faults. |
| `kicad_run_erc(schematicPath)` | Electrical Rules Check via `kicad-cli` (ground truth). |
| `kicad_lint_offgrid(schematicPath, fix=false, gridSize=1.27)` | Report / byte-exactly snap off-grid anchors. |
| `kicad_snap_to_grid(schematicPath, gridSize, elements)` | Whole-file coordinate rewrite. |
| `kicad_repair_flat_symbols(path, dryRun=true)` | Wrap vendor symbols missing the `_1_1` unit. |
| `kicad_generate_netlist(schematicPath)` | JSON netlist inline (no file written). |
| `kicad_export_netlist(schematicPath, outputPath, format)` | Write KiCad/Spice/Cadstar/Orcad netlist. |
| `kicad_list_schematic_nets(schematicPath)` | Nets with all connected pins. |
| `kicad_list_schematic_components(schematicPath, filter)` | References, values, positions, pins. |
| `kicad_list_schematic_labels(schematicPath, netName, labelType)` | Local/global/power labels. |
| `kicad_list_schematic_wires(schematicPath)` / `kicad_list_schematic_texts` | Geometry inventory. |
| `kicad_get_schematic_pin_locations(schematicPath, reference)` | Exact post-rotation pin coordinates. |
| `kicad_get_net_connections(schematicPath, netName)` | All connections on a net. |
| `kicad_get_wire_connections(schematicPath, reference, pin)` | Net and wiring at a pin/point. |
| `kicad_get_net_at_point(schematicPath, x, y)` | Net name at a coordinate. |
| `kicad_find_orphaned_wires` / `kicad_list_floating_labels` | Dangling wires and labels. |
| `kicad_find_wires_crossing_symbols` / `kicad_find_overlapping_elements` | Visual/layout mistakes. |
| `kicad_get_elements_in_region(schematicPath, x1, y1, x2, y2)` | Inventory a region. |
| `kicad_get_schematic_view(schematicPath, format="png")` | Render preview into the conversation. |
| `kicad_export_schematic_svg` / `kicad_export_schematic_pdf` | Quick single-file render. |
| `kicad_export_sch_svg` / `kicad_export_sch_pdf` / `kicad_export_sch_dxf` / `kicad_export_sch_ps` / `kicad_export_sch_hpgl` | Full-option per-page exporters. |
| `kicad_export_sch_bom` / `kicad_export_sch_python_bom` | Schematic BOM formats. |

---

## 4. PCB Synchronization & Placement

| Tool | Description |
| :--- | :--- |
| `kicad_sync_schematic_to_board(schematicPath, boardPath)` | Import footprints and nets (F8). |
| `kicad_hierarchical_place(boardPath)` | Cluster footprints by schematic sheet. |
| `kicad_move_component(reference, position, rotation, layer)` | Absolute placement/rotation/side. |
| `kicad_batch_move_components(moves, save=true, dryRun=false)` | Transactional multi-part move. |
| `kicad_rotate_component(reference, angle)` | Absolute rotation. |
| `kicad_align_components(references, alignmentType, spacing)` | Align horizontal/vertical/grid. |
| `kicad_suggest_placement(refs, locked, apply=false)` | Force-directed, rotation-aware placement proposal. |
| `kicad_duplicate_component` / `kicad_replace_component` / `kicad_delete_component` | Component lifecycle. |
| `kicad_group_components(references, groupName)` | Logical grouping. |
| `kicad_check_courtyard_overlaps(refs, positions, margin)` | Current or proposed collision audit. |
| `kicad_check_placement_clearance(refs, margin, padClearance)` | Body/courtyard/pad conflict classification. |
| `kicad_get_ratsnest(nets)` / `kicad_estimate_airwire_lengths` | Unrouted connections and lengths. |
| `kicad_set_footprint_type(reference, type, ...)` | SMD/THT plus BOM/POS exclusions. |

---

## 5. Routing & Copper

| Tool | Description |
| :--- | :--- |
| `kicad_route_pad_to_pad(fromRef, fromPad, toRef, toPad, layer, width)` | **Preferred**: pad lookup, net match, auto-via. |
| `kicad_route_trace(start, end, layer, width, net)` | Single-layer segment; `net` required. |
| `kicad_route_arc_trace(start, mid, end, layer, width, net)` | Curved trace segment. |
| `kicad_route_differential_pair(positivePad, negativePad, layer, width, gap, positiveNet, negativeNet)` | Matched-impedance pair. |
| `kicad_add_via(position, net, viaType)` | Through/blind/buried via. |
| `kicad_add_copper_pour(layer, net, outline, clearance)` | Copper pour polygon. |
| `kicad_add_zone(layer, net, points, unit, clearance, minWidth, padConnection)` | Zone with explicit fill controls. |
| `kicad_refill_zones()` | Recompute all fills. |
| `kicad_add_gnd_stitching_vias(gndNet, strategies, spacing, clearance, viaSize, viaDrill, dryRun)` | Collision-checked ground stitching. |
| `kicad_copy_routing_pattern(sourceRefs, targetRefs, includeVias)` | Replicate traces/vias between blocks. |
| `kicad_query_traces` / `kicad_query_zones` | Query existing routing/pours. |
| `kicad_modify_trace(traceUuid, width, layer, net)` / `kicad_delete_trace(...)` | Edit or remove traces. |
| `kicad_autoroute(boardPath, attempts, maxPasses, targetNets)` | Freerouting with internal DSN/SES handling. |
| `kicad_check_freerouting(freeroutingJar)` | Verify Java + JAR. |
| `kicad_export_dsn(boardPath, outputPath)` / `kicad_import_ses(sesPath, boardPath)` | External autorouter workflow. |

---

## 6. Design Rules & DRC

| Tool | Description |
| :--- | :--- |
| `kicad_get_design_rules()` / `kicad_set_design_rules(...)` | Global clearance, track, via, courtyard rules. |
| `kicad_create_netclass(name, clearance, traceWidth, viaDiameter, viaDrill, nets)` | Define a net class. |
| `kicad_assign_net_to_class(net, netClass)` | Bind a net to a class. |
| `kicad_set_layer_constraints(layer, minClearance, minTrackWidth, ...)` | Per-layer constraints. |
| `kicad_set_net_color(net, color)` | Display-only net color. |
| `kicad_run_drc(reportPath)` | DRC on the loaded board. |
| `kicad_get_drc_violations(severity)` | Errors/warnings. |
| `kicad_check_clearance(item1, item2)` | Clearance between two specific items. |

---

## 7. Manufacturing & Documentation Exports

| Tool | Description |
| :--- | :--- |
| `kicad_export_gerbers(outputDir, boardPath, layers, generateDrillFiles)` | RS-274X Gerbers. |
| `kicad_export_gerber(outputDir, layers, ...)` / `kicad_export_gerber_single(outputPath, layers)` | Alternate/single-file plot. |
| `kicad_export_drill(outputDir, boardPath, ...)` | Excellon drill files. |
| `kicad_export_bom(outputPath, format="CSV")` | PCB BOM (path, not directory). |
| `kicad_export_pos(outputPath, format="csv", units="mm", side="both")` | Pick-and-place. |
| `kicad_export_position_file(outputPath, format, units, side)` | Simpler POS variant. |
| `kicad_export_3d(outputPath, format="STEP", includeComponents)` | STEP/STL/VRML/OBJ. |
| `kicad_export_3d_cli(outputPath, format, ...)` | Full CLI option set. |
| `kicad_export_pcb_pdf` / `kicad_export_pcb_svg` / `kicad_export_pcb_dxf` | Layout documentation. |
| `kicad_export_pdf` / `kicad_export_svg` | Simpler PDF/SVG variants. |
| `kicad_export_ipc2581` / `kicad_export_odb` / `kicad_export_gencad` | MES/CAM interchange. |
| `kicad_export_ipcd356(outputPath)` | Bare-board electrical test netlist. |
| `kicad_get_board_2d_view(pcbPath, layers, format)` | Rendered board image. |

---

## 8. Libraries, Symbols & Footprints

| Tool | Description |
| :--- | :--- |
| `kicad_search_symbols(query, library, limit)` / `kicad_get_symbol_info(symbol)` | Symbol discovery and pin inspection. |
| `kicad_list_symbol_libraries(projectPath)` | Library inventory. |
| `kicad_list_symbol_pins(symbol)` / `kicad_batch_list_symbol_pins(symbols)` | Pin geometry. |
| `kicad_search_footprints(search_term, library)` / `kicad_get_footprint_info(library_name, footprint_name)` | Footprint discovery. |
| `kicad_list_library_footprints(library_name, filter)` | Enumerate a library. |
| `kicad_create_symbol(libraryPath, name, pins, ...)` / `kicad_create_footprint(libraryPath, name, pads, ...)` | Author new parts. |
| `kicad_add_symbol_property` / `kicad_edit_footprint_pad` / `kicad_add_footprint_3d_model` | Extend parts. |
| `kicad_register_symbol_library` / `kicad_register_footprint_library` | Register in the library tables. |
| `kicad_list_library_table` / `kicad_set_library_table_uri` / `kicad_remove_library_table_entry` | Library-table maintenance. |
| `kicad_import_symbol` / `kicad_export_symbol` / `kicad_rename_symbol` / `kicad_delete_symbol` / `kicad_validate_symbol_library` | Symbol lifecycle. |
| `kicad_import_3d_model(modelPath, projectPath)` / `kicad_download_registry_part` | Bring in 3D assets. |
| `kicad_enrich_datasheets(schematic_path, dry_run)` / `kicad_get_datasheet_url(lcsc)` | Datasheet metadata. |

---

## 9. Part Sourcing

### JLCPCB / LCSC — KiCad server
| Tool | Description |
| :--- | :--- |
| `kicad_search_jlcpcb_parts(query, library_type, package, in_stock)` | Search the local catalog or live API. |
| `kicad_get_jlcpcb_part(lcsc_number)` | Live stock/pricing/parameters or cached snapshot. |
| `kicad_suggest_jlcpcb_alternatives(lcsc_number, limit)` | Cheaper/in-stock alternatives. |
| `kicad_download_jlcpcb_database(source, force)` | One-time local catalog download. |
| `kicad_get_jlcpcb_database_stats()` | Catalog row counts/freshness. |

### JLCPCB — dedicated server
| Tool | Description |
| :--- | :--- |
| `jlcpcb_component_search(query, source, basic_only, in_stock)` | Live LCSC + EasyEDA community search. |
| `jlcpcb_library_install(id, include_3d)` | Install one LCSC part into KiCad libraries. |
| `jlcpcb_library_batch_install(ids, include_3d)` | Up to 10 parts. |
| `jlcpcb_library_get_component(id)` | Installed references and file paths. |
| `jlcpcb_library_update(dry_run)` | Refresh JLC-MCP libraries. |
| `jlcpcb_library_fix(lcsc_id, corrections)` | Rename pins, change types, add pads. |

### Verified registries & Digi-Key
| Tool | Description |
| :--- | :--- |
| `kicad_search_parts_registry(query, category)` | Gate-verified footprint/symbol/3D bundles. |
| `kicad_get_registry_part(id)` / `kicad_download_registry_part(id, format, dest_dir)` | Fetch registry assets. |
| `kicad_digikey_search_parts(keywords, preferPackaging)` | Stock, price, lifecycle, parametric data. |
| `kicad_digikey_check_library_availability(libraryPath, maxSymbols)` | Flag obsolete/unfindable library parts. |
| `kicad_digikey_test_connection()` | Credential/locale check. |

---

## 10. Board Inspection

| Tool | Description |
| :--- | :--- |
| `kicad_get_board_info()` / `kicad_get_board_extents(unit)` | Dimensions, layers, bounds. |
| `kicad_get_layer_list()` / `kicad_add_layer(name, type, position)` | Stackup inventory/edit. |
| `kicad_get_component_list(layer, boundingBox)` / `kicad_find_component` | Component inventory. |
| `kicad_get_component_properties` / `kicad_get_component_pads` / `kicad_get_pad_position` | Geometry before routing. |
| `kicad_get_net_pads` / `kicad_get_nets_list(includeStats)` | Net membership/statistics. |
| `kicad_list_graphics(layer)` / `kicad_update_graphic` / `kicad_delete_graphic` | Non-copper artwork. |
