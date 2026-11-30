# 19. Legal & Non-Goals

> Part of the Q2e PRD, see [index](00-index.md).

## 18.1 Legal, Regulatory & Licensing Requirements
- **ROM and firmware:** the project ships no Apple ROM, Disk II ROM or clock-card firmware; the user supplies them. Check the licence of every third-party core before redistributing (for example the DDR3 controller and the HDMI core). The candidate DDR3 controller is Apache-2.0, which allows use in an MIT project provided its licence and notices are kept; the HDMI core's licence still has to be checked.
- **Names:** "Apple" and "Apple II" are trademarks; use them only as "compatible with". Using the HDMI name or logo on a product to be sold may need an HDMI licence (check before any sale).
- **Radio and EMC:** the ESP32-S3-WROOM-1 module is pre-certified, but a finished product that includes it still needs its own EMC and regulatory testing before sale. The prototype does not.
- **Licence:** the project's own files are MIT (see `LICENSE`). Check the Gowin EDA licence terms for the GW2A-18 and for commercial use.
- **Third-party cores:** the T80s Z-80 core (OpenCores, BSD-style licence: keep the notice), the DDR3 controller (Apache-2.0, above) and the HDMI core (licence still to check). There is no OSD font to license: the OSD is a non-goal (19.2 item 10) and no overlay glyph set is built. Cheat files and disk images the user adds are the user's responsibility; the project ships none.


---

## 18.2 Non-Goals (Explicit Scope Boundaries)

To ensure rapid prototype bring-up, preserve high-speed bus signal integrity, and minimize bill-of-materials cost, the following vintage and modern features are explicitly declared **non-goals** for the Rev 1 / Rev 2 architecture:

1. **Apple Mouse Card (A22-0015 / 670-0030 / 6520 PIA) Emulation:**
   - Originally designated as a Rev 1 non-goal, the official Apple II Mouse Interface Card (670-0030) with 6520 PIA and authentic 342-0270-C ROM is now fully implemented in gateware (Chapter 11) for Slot 4 and Slot 2, supported by Copper SPI mouse packet streaming (`0xFF 0x05`). Physical DB-9 mouse ports remain a non-goal for the mainboard (supported via modern web/USB input stream or via vintage slot cards on Rev 2 Gold Wings).
2. **Virtual Uthernet II / W5100 SPI Hardware Ethernet Card:**
   - Emulating a raw SPI Ethernet controller (such as the Wiznet W5100 on the Uthernet II card) in FPGA gateware is a non-goal. Internet and network communications are cleanly handled via the virtual Super Serial Card (ACIA 6551) bridged to the ESP32 Wi-Fi virtual modem (for telnet BBS sessions), and the embedded HTTP/WebSocket web UI. Users requiring physical Ethernet can plug a vintage or reproduction Uthernet II card into a daisy-chained Rev 2 Gold Wing.
3. **Vintage Analog Cassette Tape I/O ($C020 / $C060):**
   - No physical 3.5 mm cassette IN/OUT audio jacks or analog zero-crossing comparators are fitted on the mainboard. Software is loaded instantly from virtual disk images (.dsk/.woz) or ProDOS volumes on the MicroSD card.
4. **Discrete Analog Composite / S-Video RCA Output:**
   - The mainboard exclusively outputs direct digital 720x480p HDMI. Generating analog baseband composite or S-Video would require dedicated high-speed video DACs, analog LC reconstruction filters, and an extra color subcarrier clock, increasing board area and noise. Users requiring analog CRT displays can use standard off-the-shelf HDMI-to-Composite / HDMI-to-VGA active converter dongles.
5. **On-Board Headphone Amplifier:**
   - The mainboard **does** provide a 3-pin SH1.0 L/G/R line-out (`J12`) and a 2-pin PH2.0 +5 V output (`J13`) for an external PAM8403 6 W stereo module, driven by a PCM5102APWR I²S DAC (`U19`) in parallel with HDMI audio. The PCM5102A is a 2.1 Vrms line driver, not a headphone amplifier; the PAM8403 module drives the speakers, and low-impedance headphones still require an amplifier. D4 blocks backfeed from an externally powered module. The DAC, connectors and dual-output architecture are specified in §3.5, 4.1.5 and 7.6.
6. **Vintage Apple //e 26-Pin Flexible Flat Keyboard Ribbon Header:**
   - The mainboard does not provide a 26-pin socket for vintage Apple //e matrix keyboards. The optional Rev 2 Carbon Wing provides it (5.2.5); on the mainboard, user input is standardized on modern USB wired keyboards and BLE wireless keyboards connected through Copper. PS/2 ports are not provided either.
7. **Rechargeable Battery Charging Circuitry:**
   - The mainboard does not include LiPo / Li-ion charging ICs. The mainboard has no battery holder. The RTC backup battery is an off-board CR2032 primary (non-rechargeable) cell on the PicoBlade 1.25 mm connector `J_RTC_BAT`.
8. **PAL / 50 Hz Operation:**
   - The machine is NTSC only (decision 10): no PAL master clock, 312-line 50 Hz video timing, 576p HDMI mode or PAL ROM and character set. Video stays at 60 Hz Apple timing scanned out as HDMI 720x480p59.94.
9. **Other Sound Cards (Phasor, Mockingboard A, Sound I, Echo+):**
   - Only the Mockingboard C is emulated (7.2.0). Further cards are added only if users ask for them, and Phasor needs its programming documents first (18.3).
10. **On-Screen Display (OSD) Compositor and Menu (FR2.4):**
    - No video overlay, menu tree, attribute plane or built-in glyph font is built in any revision (decision 36, 2026-11-08). Settings, drive mounting, Wi-Fi setup, error banners, the self-test report and capture are served by the Web UI and the serial console instead. Nothing is drawn over the Apple picture, so the HDMI output carries only the machine's own video and the boot splash. The 720 x 480 splash (decision 45) is not an OSD: it is a whole picture shown only while the CPU is held at boot, composed by Copper (text from the //e character ROM) and gone when the CPU runs; the gateware holds no font, menu or overlay. Rev 1's status LEDs stay dark for an unrelated reason (decision 28); with the OSD gone the machine has no local status surface, which is an accepted consequence.

