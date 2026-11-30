# Compact Quercetin //e 20K enclosure with one-piece top shell

The shell is **172.2 × 129.2 × 60 mm**. The right wall is solid. The back and left walls sit 3.2 mm from the nominal PCB edges. The ESP32 antenna projects about 2.5 mm past the back wall through an open-bottom notch. Internal relief behind the HDMI and microSD openings clears their metal housings when the shell lifts. USB-C and HDMI plug directly into the board through contoured rear openings. The front and rear USB-C throats are **13 × 6.5 mm capsules**. The HDMI Type A throat is **19 × 9 mm** with rounded corners and a narrower lower edge. Use slim plug housings. The left microSD opening has a **13.2 × 3.7 mm** card slit with a fingernail scallop in a **17.8 × 8.4 mm** rounded recess. The USB-C, HDMI, and microSD rims have a 0.35 mm chamfer. The volume shaft is on the rear wall. The illuminated power switch is centered on the front panel.

The top, both speaker grilles, and all four walls print as **one piece**. The PCB mounts to a separate 3 mm bottom plate. Its underside sits 9 mm above the exterior bottom on seven 6 mm standoffs. The grilles share the same front-to-back coordinate and sit 62.5 mm to either side of the case centerline, 23.6 mm in from each outer side wall. The speakers mount underneath and face up.

## CAD and print files

Open `Q2e_Compact_One_Piece_Lid_Enclosure.f3d` in Fusion. The editable assembly contains the bottom plate, top shell, and amplifier bracket. Each part has a STEP and STL. The four fit coupons are provided as separate STEP and STL files. See [Hardware/MECHANICAL_BOM.md](../../../MECHANICAL_BOM.md) for the complete mechanical, fastener, acoustic, and harness BOM.

## Assembly

1. Print the four coupons to verify the M3 insert fit, lid joint, speakers, front switch, and pot collar. Use M3 heat-set inserts no longer than 5.7 mm that fit the Ø4.05 mm blind bores and Ø4.45 mm lead-ins.
2. Fit the amp via the Ø7.3 mm rear opening and the 2.5 mm wall seat using its original nut. The support bracket attaches to the rear wall with two short M2 screws. Use a thin compliant pad against the 30 × 20 mm amp PCB. Check your knob against the modeled Ø19 mm clearance envelope.
3. Mount the illuminated switch through the **Ø16.4 mm** front hole using its washer and retaining nut. The drawing specifies an **M16 × 1.0** thread, a **35.5 mm** rear projection, and a **6 mm** maximum panel thickness. The enclosure panel is **2.6 mm** thick. Confirm the contact action and lamp rating when wiring the switch harness to J1. Set the mainboard on its seven standoffs. Use M3 × 6 mm thread-forming screws in the five PCB-only positions and leave the two left corner holes open for the shell screws. Connect amp line input to J12 and amp power to J13.
4. With the lid upside down, fit the two 28 × 28 × 18 mm speakers into the centering lips. Use two M2 thread-forming screws per speaker on the 33 mm diagonal. Rotate the right speaker by a quarter turn relative to the left to match the mirrored pattern. Start with M2 × 5 mm screws and verify engagement through your actual speaker flange.
5. Secure the speaker leads at the two underside tie points. Leave service loops in the switch, amplifier power, and amplifier audio harnesses so the shell can lift without tugging on the PCB connectors. Keep the loops clear of the locating lip and the ESP32 antenna when closing the shell.
6. Lower the shell onto the bottom plate's 2 mm locating lip. Install two **M3 × 16 mm** socket-head screws from below through the left PCB corner holes and two **M3 × 10 mm** socket-head screws in the separate right shell bosses. For service, remove external cables and the microSD card before lifting the shell straight up. The head recesses measure Ø6.6 × 3.5 mm.

Print the bottom plate flat on the bed and the shell with the grille face down. Apply local support as needed at connector openings, screw recesses, and the wire-tie bridges.

## CAD verification

The Fusion checks cover the full enclosure assembly, mirrored grille openings, connector paths, front switch and nut clearance, and the one-piece shell lifting with the modeled PCB installed. The KiCad check compares the enclosure and accessory envelopes against available solids in the mainboard STEP export. The export omitted F2 because KiCad could not resolve its model path. The PCB fit image shows the installed mainboard, the exposed antenna, and the shell set beside the bottom plate. Check physical fit, cable overmold clearance, and service-loop length with the real parts.
