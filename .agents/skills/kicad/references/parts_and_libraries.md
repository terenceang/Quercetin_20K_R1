# Parts, Libraries & JLCPCB Integration Reference

This reference covers discovering parts, managing symbol and footprint libraries, querying JLCPCB/LCSC components, and authoring custom footprints. Tool names include the `kicad_` / `jlcpcb_` prefixes exposed in this environment.

---

## 1. Searching KiCad Standard Libraries

### Symbols
- `kicad_search_symbols(query="STM32F401", library="MCU_ST_STM32F4", limit=20)` — searches name, LCSC ID, description, manufacturer, MPN, and category.
- `kicad_get_symbol_info(symbol="Device:R")` — properties and pin definitions.
- `kicad_list_symbol_pins(symbol="MCU_ST_STM32F4:STM32F401CEUx")` — pin names, numbers, types, and symbol-local coordinates.
- `kicad_batch_list_symbol_pins(symbols=["Device:R","Device:C"], compact=true)` — many symbols in one round-trip.
- `kicad_list_symbol_libraries(projectPath="C:/work/MyBoard")` — global plus project-scope libraries.

Symbol references everywhere use the `"Library:SymbolName"` form (for example `Device:R`).

### Footprints
- `kicad_search_footprints(search_term="QFN-48", library="Package_DFN_QFN", limit=50)`.
- `kicad_get_footprint_info(library_name="Package_DFN_QFN", footprint_name="QFN-48-1EP_7x7mm_P0.5mm_EP5.15x5.15mm")`.
- `kicad_list_library_footprints(library_name="Package_DFN_QFN", filter="QFN-48", limit=100)`.
- `kicad_list_footprint_libraries(searchPaths=[...])` / `kicad_list_libraries(search_paths=[...])` to discover `.pretty` libraries.
- Library table management: `kicad_list_library_table`, `kicad_set_library_table_uri`, `kicad_remove_library_table_entry`.

---

## 2. JLCPCB / LCSC Sourcing

Two complementary surfaces:
- **KiCad server tools** (`kicad_*`) — query the local database or the JLCPCB API and return KiCad-oriented metadata.
- **JLCPCB server tools** (`jlcpcb_*`) — live LCSC/community search and direct library installation.

### Search and Inspect
- `kicad_search_jlcpcb_parts(query="10k resistor 0603", library_type="Basic", in_stock=true, limit=20)`.
  - Basic-library parts incur no reel setup fee.
  - `library_type` accepts `Basic`, `Extended`, `Preferred`, or `All` — there is no `basicOnly` flag.
- `kicad_get_jlcpcb_part(lcsc_number="C25804")` — live API when credentials are configured, otherwise the local snapshot.
- `kicad_suggest_jlcpcb_alternatives(lcsc_number="C12345", limit=5)` — cheaper/in-stock alternatives.
- `kicad_download_jlcpcb_database(source="cdfer", force=false)` — one-time local catalog download.
- `kicad_get_jlcpcb_database_stats()` — row counts and freshness.

### Dedicated JLCPCB MCP Tools
- `jlcpcb_component_search(query="CH340G", source="all", in_stock=true, basic_only=false)`.
- `jlcpcb_library_install(id="C2040", include_3d=true)` — install a part into KiCad libraries.
- `jlcpcb_library_batch_install(ids=["C2040","C14663"], include_3d=true)` — up to 10 parts.
- `jlcpcb_library_get_component(id="C2040")` — installed symbol/footprint references and file paths.
- `jlcpcb_library_update(dry_run=true)` — refresh all JLC-MCP libraries from EasyEDA data.
- `jlcpcb_library_fix(lcsc_id="C2913199", corrections={pins:[...]})` — rename pins, change types, add exposed pads.

Do **not** call these through a generic `call_mcp_tool(ServerName=..., ToolName=...)` wrapper; they are exposed directly.

### Verified Part Registries
- `kicad_search_parts_registry(query="USB-C receptacle", category="Connectors")` — gate-verified footprint/symbol/3D bundles.
- `kicad_get_registry_part(id=...)` — files, datasheet, license, provenance.
- `kicad_download_registry_part(id=..., format="kicad_mod", dest_dir="C:/work/libs")`.

### Digi-Key
- `kicad_digikey_test_connection()` — verify credentials and locale.
- `kicad_digikey_search_parts(keywords="0402 100nF 50V X7R", preferPackaging="TR", limit=10)`.
- `kicad_digikey_check_library_availability(libraryPath=".../MyLib.kicad_sym", maxSymbols=25)`.

---

## 3. Custom Symbol & Footprint Creation

When standard libraries lack a part:

### Footprints
1. Create the footprint library and part:
   ```json
   {
     "libraryPath": "C:/work/MyBoard/lib/Custom.pretty",
     "name": "TEST_PAD_1MM",
     "description": "1.0 mm round SMD test pad",
     "tags": "test pad SMD",
     "pads": [
       {
         "number": "1",
         "type": "smd",
         "shape": "circle",
         "at": { "x": 0, "y": 0 },
         "size": { "w": 1.0, "h": 1.0 },
         "layers": ["F.Cu", "F.Paste", "F.Mask"]
       }
     ]
   }
   ```
   Tool: `kicad_create_footprint(libraryPath, name, pads, ...)`. `libraryPath` points at the `.pretty` directory, not a library nickname.
2. Edit pads: `kicad_edit_footprint_pad(footprintPath="C:/work/MyBoard/lib/Custom.pretty/TEST_PAD_1MM.kicad_mod", padNumber="1", size={w:1.2,h:1.2}, at={x:0,y:0}, shape="roundrect")`.
3. Attach a 3D model: `kicad_add_footprint_3d_model(footprintPath, modelPath="C:/work/models/part.step", offset={x:0,y:0,z:0}, scale={x:1,y:1,z:1}, rotate={x:0,y:0,z:0})`.
   Copy a model into the project first with `kicad_import_3d_model(modelPath, projectPath)`.
4. Register the library: `kicad_register_footprint_library(libraryPath="C:/work/MyBoard/lib/Custom.pretty", scope="project", projectPath="C:/work/MyBoard")`.
5. Validate/edit the footprint file with `kicad_validate_schematic` (for schematics) or `kicad_validate_symbol_library` (for symbol libraries); footprint edits are plain `.kicad_mod` rewrites.

### Symbols
1. Create the symbol:
   ```json
   {
     "libraryPath": "C:/work/MyBoard/lib/Custom.kicad_sym",
     "name": "MODULE_HEADER",
     "referencePrefix": "J",
     "pins": [
       { "name": "VCC", "number": "1", "type": "power_in", "at": { "x": -6.35, "y": 2.54, "angle": 0 } },
       { "name": "GND", "number": "2", "type": "power_in", "at": { "x": -6.35, "y": 0, "angle": 0 } }
     ],
     "rectangles": [{ "x1": -5.08, "y1": -3.81, "x2": 5.08, "y2": 3.81 }]
   }
   ```
   Tool: `kicad_create_symbol(libraryPath, name, pins, ...)`.
   - Pin `at` is the wire-connection endpoint; `angle` points the wire away from the body (0 = right, 90 = up, 180 = left, 270 = down).
   - Standard pin length 2.54 mm, standard grid 2.54 mm.
2. Add BOM/sourcing properties:
   `kicad_add_symbol_property(libraryPath, symbolName="MODULE_HEADER", propertyName="LCSC", propertyValue="C99999")`,
   `... propertyName="Footprint", propertyValue="Connector_PinHeader_2.54mm:PinHeader_1x06_P2.54mm_Vertical"`.
3. For a symbol already embedded in a schematic, use `kicad_add_library_symbol_property(schematicPath, libraryName, symbolName, propertyName, propertyValue)`.
4. Register: `kicad_register_symbol_library(libraryPath="C:/work/MyBoard/lib/Custom.kicad_sym", scope="project", projectPath="C:/work/MyBoard")`.
5. Manage symbols: `kicad_import_symbol`, `kicad_export_symbol`, `kicad_rename_symbol`, `kicad_delete_symbol`, `kicad_validate_symbol_library`, `kicad_list_symbols_in_library`.
6. Place in the schematic with `kicad_add_schematic_component(schematicPath, symbol="Custom:MODULE_HEADER", reference="J1", position={x,y})`.

---

## 4. Datasheet & Metadata Enrichment

- `kicad_enrich_datasheets(schematic_path=".../MyBoard.kicad_sch", dry_run=false)` — fills empty Datasheet fields from LCSC numbers. Note the snake_case argument names.
- `kicad_get_datasheet_url(lcsc="C2040")` — direct LCSC datasheet and product URLs, no network call.
- `kicad_set_schematic_component_property(schematicPath, reference, name, value)` and
  `kicad_edit_schematic_component(schematicPath, reference, properties={...})` attach MPN, Manufacturer, LCSC,
  DigiKey, voltage, tolerance, and other BOM fields.
- Export sourcing data with `kicad_export_bom(outputPath, format="CSV")` or `kicad_export_sch_bom(schematicPath, outputPath)`.
