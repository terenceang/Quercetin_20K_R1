# Project Quercetin //e 20K (Q2e) — Mechanical Bill of Materials (BOM)

**Project:** Project Quercetin //e 20K (Q2e) — Compact Rear-Audio Enclosure (`rear_audio/compact`)  
**Envelope:** 172.2 × 129.2 × 60.0 mm (one-piece top shell + 3 mm bottom plate)  
**CAD & Assembly Guide:** [Hardware/enclosure/rear_audio/compact/README.md](enclosure/rear_audio/compact/README.md)  
**Electrical BOM:** [Hardware/BOM.md](BOM.md)

---

## 1. Fasteners & Heat-Set Inserts

| Qty | Part | Spec / Dimensions | Use |
|---:|---|---|---|
| 2 | M3 × 16 mm socket-head cap screw | M3 × 0.5, SHCS | Left shell fasteners, through the PCB corner holes (into Ø6.6 × 3.5 mm bottom recesses) |
| 2 | M3 × 10 mm socket-head cap screw | M3 × 0.5, SHCS | Right shell fasteners, into the separate right shell bosses |
| 5 | M3 × 6 mm thread-forming screw for plastic | M3, plastite / thread-forming | Remaining 5 PCB mounting standoffs (7 standoffs total; 2 left corners use the M3 × 16 mm shell screws) |
| 4 | M2 × 5 mm thread-forming screw for plastic | M2, plastite / thread-forming | Speakers, two per speaker on the 33 mm diagonal |
| 2 | M2 × 5 mm thread-forming screw for plastic | M2, plastite / thread-forming | Amplifier support bracket to rear wall |
| 4 | Brass heat-set insert | M3 × 0.5, **5.7 mm long × 4.6 mm OD** (≤5.7 mm max) | Four shell bosses (Ø4.05 mm blind bores with Ø4.45 mm lead-ins) |

**Totals:** **15 screws + 4 brass M3 × 0.5 heat-set inserts.**

> **Notes:**
> - Use the nuts and washers supplied with the front power switch and the amplifier potentiometer.
> - Check the M2 × 5 mm screws for proper engagement through your actual speaker flanges before final assembly.

---

## 2. 3D-Printed Enclosure Parts

All editable CAD lives in [Q2e_Compact_One_Piece_Lid_Enclosure.f3d](enclosure/rear_audio/compact/Q2e_Compact_One_Piece_Lid_Enclosure.f3d).

| Qty | Part | Print Files | Notes |
|---:|---|---|---|
| 1 | Bottom plate | `Q2e_Base.step` / `Q2e_Base.stl` | 3 mm plate, 7 × 6 mm PCB standoffs (PCB underside 9 mm above exterior bottom), 2 mm locating lip; print flat on bed |
| 1 | One-piece top shell | `Q2e_Lid.step` / `Q2e_Lid.stl` | Integrated top, dual mirrored speaker grilles, all 4 walls, underside wire-tie points; print grille face down with local supports |
| 1 | Amplifier support bracket | `Q2e_Amplifier_Bracket.step` / `Q2e_Amplifier_Bracket.stl` | Retains PAM8403 PCB against rear wall using 2 × M2 × 5 mm screws |
| 1 set *(opt)* | Fit-check coupons | `Q2e_Coupon_Controls.*`, `Q2e_Coupon_Lid_Joint_Base.*`, `Q2e_Coupon_Lid_Joint_Lid.*`, `Q2e_Coupon_Speaker.*` | Pre-print verification for M3 inserts, lid joint, speakers, front switch, and pot collar |

---

## 3. Off-Board Electromechanical & Acoustic Parts

| Qty | Component | Key Dimensions / Specs | Mounting / Interface | Notes |
|---:|---|---|---|---|
| 1 | Illuminated front power switch | **M16 × 1.0** thread, Ø16.4 mm panel cutout, ≤35.5 mm rear projection, ≥2.6 mm panel grip (up to 6 mm max) | Front center panel, retained with supplied washer & nut; wired to `J1` pins 1–2 (switch) & 3–4 (LED) | Confirm latching action and 5 V lamp rating (on-board `R_LED_PWR` = 470 Ω) |
| 1 | PAM8403 stereo amplifier module w/ potentiometer | **30 × 20 mm** PCB, rear rotary volume shaft through **Ø7.3 mm** opening (2.5 mm wall seat) | Retained by pot nut/washer + `Q2e_Amplifier_Bracket`; audio from `J12`, +5 V from `J13` | ~2.5 W/ch into 4 Ω from ~4.5 V rail (after `D4`/`F2`) |
| 1 | Volume knob | Fits PAM8403 pot shaft; **Ø19 mm max** OD | Rear wall potentiometer shaft | Verify clearance inside the Ø19 mm modeled envelope |
| 2 | Stereo speakers | **28 × 28 × 18 mm**, 33 mm diagonal mounting pitch, 4 Ω (≥3 W) | Underside of top shell grilles, facing up; 2 × M2 × 5 mm screws each | Rotate right speaker 90° relative to left to match mirrored pattern |
| 1 | Compliant pad | Thin foam or silicone strip (~1–2 mm) | Between `Q2e_Amplifier_Bracket` and the 30 × 20 mm PAM8403 PCB | Prevents PCB rattle and cushions bracket clamping |
| 1 *(opt)* | CR2032 coin cell + wired holder | 3.0 V primary lithium (non-rechargeable) with 2-pin PicoBlade lead | Plugs into `J3` (`J_RTC_BAT`); mount inside case with double-sided tape | Offline DS3231MZ RTC backup; if omitted, fit 2-pin shunt on `J3` |
| 2 | Small cable ties / wire lacing | ~2.5 mm wide nylon zip ties | Underside lid wire-tie points | Secures speaker leads clear of locating lip and ESP32 antenna |
| 4 *(opt)* | Self-adhesive rubber feet | Low-profile silicone/rubber bumpers | Corners of bottom plate exterior | Keep clear of the 4 × Ø6.6 mm screw recesses |

---

## 4. Internal Wiring Harnesses & Mating Connectors

Leave service loops in the switch, amplifier power, and amplifier audio harnesses so the top shell can lift straight up without tugging on the mainboard connectors.

| Mainboard Header | Function | Mating Connector (Cable Side) | Wire Gauge / Pinout |
|---|---|---|---|
| `J1` (`J_PWR_PANEL`) | Front power switch, LED, optional MENU/CAPTURE buttons | JST `PHR-6` 6-pin 2.0 mm housing (LCSC `C157952`) + 6 × `SPH-002T-P0.5S` crimps (LCSC `C111515`) | **24 AWG** on pins 1–2 (`VBUS_IN` / `+5V_MAIN` switch); 26–28 AWG on pins 3 (`LED+`), 4 (`GND`), 5 (`MENU`), 6 (`CAPTURE`) |
| `J12` | Line-level stereo audio to PAM8403 | 3-pin JST SH 1.0 mm housing (`SHR-03V-S-B`) + crimps / pre-crimped lead | 28–30 AWG: Pin 1 = L, Pin 2 = GND, Pin 3 = R |
| `J13` | +5 V power to PAM8403 (`+5V_AMP`, output only) | 2-pin JST PH 2.0 mm housing (`PHR-2`) + crimps / pre-crimped lead | **24 AWG**: Pin 1 = `+5V_AMP`, Pin 2 = `GND` |
| `J3` (`J_RTC_BAT`) | Optional CR2032 RTC backup battery | 2-pin Molex PicoBlade 1.25 mm (`51021-0200`) | 26–28 AWG: Pin 1 = `RTC_VBAT` (+), Pin 2 = `GND` (−) |
| PAM8403 → Speakers | Left & right speaker outputs | Soldered or 2-pin speaker leads | 24–26 AWG twisted pairs (`L+/L-`, `R+/R-`), tied at lid underside |

---

## 5. External Cable & Service Clearance Notes

- **USB-C (front & rear):** 13 × 6.5 mm capsule openings — use slim-overmold USB-C plugs.
- **HDMI (rear):** 19 × 9 mm contoured Type-A opening — use slim-overmold HDMI plugs.
- **MicroSD (left):** 13.2 × 3.7 mm slot inside 17.8 × 8.4 mm recess — **remove the microSD card and all external cables before lifting the shell straight up.**
