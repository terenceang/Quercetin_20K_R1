import os, sys, time, serial
import q2e_transfer

PORT = sys.argv[1] if len(sys.argv) > 1 else "COM49"
OUT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "build", "graphics_tests"))
os.makedirs(OUT_DIR, exist_ok=True)

def drain(s, timeout=0.3):
    t0 = time.time()
    out = []
    while time.time() - t0 < timeout:
        n = s.in_waiting
        if n > 0:
            out.append(s.read(n))
            t0 = time.time()
        else:
            time.sleep(0.05)
    return b"".join(out)

def send_cmd(s, text, wait_after=1.5):
    drain(s, 0.2)
    print(f">>> Typing: {text}")
    s.write(f"type {text}\n".encode("ascii"))
    s.flush()
    # Pacing: ~65ms per char on ESP32 + 1.0s for 6502 to finish executing
    delay = len(text) * 0.08 + wait_after
    time.sleep(delay)
    drain(s, 0.2)

def download_capture(s, basename):
    print(f"Triggering capture for {basename}...")
    drain(s, 0.2)
    s.write(b"capture\n")
    s.flush()
    time.sleep(3.0)
    drain(s, 0.5)

    dest_png = os.path.join(OUT_DIR, f"{basename}.png")
    dest_bmp = os.path.join(OUT_DIR, f"{basename}.bmp")
    dest_txt = os.path.join(OUT_DIR, f"{basename}.txt")

    # PNG unless the engine fell back to BMP
    if not download_file(s, "/sdcard/captures/latest.png", dest_png):
        download_file(s, "/sdcard/captures/latest.bmp", dest_bmp)
    download_file(s, "/sdcard/captures/latest.txt", dest_txt)

def download_file(s, remote_path, local_path, baud=1000000):
    try:
        data, _ = q2e_transfer.get(s, remote_path, baud)
    except IOError as e:
        print(f"  [ERROR] {remote_path}: {e}")
        return False
    with open(local_path, "wb") as f:
        f.write(data)
    print(f"  [OK] Saved {os.path.basename(local_path)} ({len(data) / 1024.0:.1f} KB)")
    return True

def print_telemetry(s):
    drain(s, 0.1)
    s.write(b"mode\n")
    s.flush()
    time.sleep(0.3)
    resp = drain(s, 0.2).decode("ascii", errors="ignore")
    for l in resp.splitlines():
        if "Active Mode:" in l or "Raw Softswitch" in l or "Dimensions" in l:
            print(f"  [TELEMETRY] {l.strip()}")

def main():
    print(f"Connecting to {PORT}...")
    # dtr/rts off before open(): opening with them asserted restarts the ESP32,
    # which reloads the FPGA from flash (PROGRAMMING.md 1.1)
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = PORT, 115200, 2.0
    s.dtr = s.rts = False
    s.open()
    drain(s, 0.5)

    # -------------------------------------------------------------
    # 1. 40-Column Text Mode
    # -------------------------------------------------------------
    print("\n=======================================================")
    print("Mode 1: 40-Column Text (Page 1)")
    print("=======================================================")
    send_cmd(s, "TEXT")
    send_cmd(s, "HOME")
    send_cmd(s, 'PRINT "APPLE //E ON QUERCETIN 20K"')
    send_cmd(s, 'PRINT "----------------------------"')
    send_cmd(s, 'PRINT "MODE: 40-COLUMN TEXT PAGE 1"')
    send_cmd(s, 'PRINT "FONT: 4KB APPLE //E CHAR ROM"')
    send_cmd(s, 'PRINT "COLOR: CRT GREEN PHOSPHOR"')
    send_cmd(s, 'PRINT "STATUS: 100% OPERATIONAL"')
    print_telemetry(s)
    download_capture(s, "screenshot_text_40col")

    # -------------------------------------------------------------
    # 2. Lo-Res Graphics Mixed Mode (40x40 + 4 text lines)
    # -------------------------------------------------------------
    print("\n=======================================================")
    print("Mode 2: Lo-Res Graphics Mixed (40x40 + 4 Text Lines)")
    print("=======================================================")
    send_cmd(s, "GR")
    send_cmd(s, "COLOR=1: HLIN 0,39 AT 5")
    send_cmd(s, "COLOR=6: HLIN 0,39 AT 15")
    send_cmd(s, "COLOR=9: HLIN 0,39 AT 25")
    send_cmd(s, "COLOR=13: HLIN 0,39 AT 35")
    send_cmd(s, 'PRINT "LO-RES MIXED: 40X40 GRAPHICS + TEXT"')
    print_telemetry(s)
    download_capture(s, "screenshot_lores_mixed")

    # -------------------------------------------------------------
    # 3. Lo-Res Graphics Full Screen (40x48, 16 Colors)
    # -------------------------------------------------------------
    print("\n=======================================================")
    print("Mode 3: Lo-Res Graphics Full (40x48 Full Screen, 16 Colors)")
    print("=======================================================")
    send_cmd(s, "GR")
    send_cmd(s, "POKE -16302,0") # Full screen graphics $C052
    send_cmd(s, "FOR I=0 TO 15: COLOR=I: VLIN 0,47 AT I*2: VLIN 0,47 AT I*2+1: NEXT")
    send_cmd(s, "COLOR=15: HLIN 0,39 AT 24")
    print_telemetry(s)
    download_capture(s, "screenshot_lores_full")

    # -------------------------------------------------------------
    # 4. Hi-Res Graphics Mixed Mode (280x160 + 4 text lines)
    # -------------------------------------------------------------
    print("\n=======================================================")
    print("Mode 4: Hi-Res Graphics Mixed (280x160 + 4 Text Lines)")
    print("=======================================================")
    send_cmd(s, "HGR")
    send_cmd(s, "HCOLOR=3: HPLOT 0,0 TO 279,159: HPLOT 0,159 TO 279,0")
    send_cmd(s, "HCOLOR=1: HPLOT 0,80 TO 279,80")
    send_cmd(s, "HCOLOR=5: HPLOT 140,0 TO 140,159")
    send_cmd(s, 'PRINT "HI-RES MIXED: 280X160 GRAPHICS + TEXT"')
    print_telemetry(s)
    download_capture(s, "screenshot_hires_mixed")

    # -------------------------------------------------------------
    # 5. Hi-Res Graphics Full Screen (280x192, 6 Colors)
    # -------------------------------------------------------------
    print("\n=======================================================")
    print("Mode 5: Hi-Res Graphics Full (280x192 Full Screen)")
    print("=======================================================")
    send_cmd(s, "HGR")
    send_cmd(s, "POKE -16302,0") # Full screen graphics $C052
    send_cmd(s, "HCOLOR=3: HPLOT 0,0 TO 279,191: HPLOT 0,191 TO 279,0")
    send_cmd(s, "HCOLOR=2: HPLOT 0,96 TO 279,96")
    send_cmd(s, "HCOLOR=6: HPLOT 140,0 TO 140,191")
    print_telemetry(s)
    download_capture(s, "screenshot_hires_full")

    # -------------------------------------------------------------
    # 6. Hi-Res Graphics Page 2 ($4000-$5FFF)
    # -------------------------------------------------------------
    print("\n=======================================================")
    print("Mode 6: Hi-Res Graphics Page 2 ($4000-$5FFF)")
    print("=======================================================")
    send_cmd(s, "HGR2")
    send_cmd(s, "HCOLOR=1: HPLOT 20,20 TO 260,20 TO 260,170 TO 20,170 TO 20,20")
    send_cmd(s, "HCOLOR=5: HPLOT 20,20 TO 260,170")
    send_cmd(s, "HCOLOR=6: HPLOT 20,170 TO 260,20")
    print_telemetry(s)
    download_capture(s, "screenshot_hires_page2")

    # Restore to clean Text mode
    send_cmd(s, "TEXT")
    send_cmd(s, "HOME")

    s.close()
    print("\n=======================================================")
    print("All 6 Graphics Mode Tests Completed!")
    print("Screenshots saved to project root directory.")
    print("=======================================================")

if __name__ == "__main__":
    main()
