"""Load a Gowin .fs bitstream into the FPGA SRAM through the ESP32 (serial console + JTAG).

  python Tools/fpga_sram_load.py Code/RTL/impl/pnr/q2e.fs COM49 [baud] [--flash]

JP1 on 1-2 (ESP32), SOM seated. Volatile: a power cycle brings back the flash image.
--flash writes the SOM config flash instead (persistent; erase, program, verify, reboot).
Protocol: Code/Firmware/src/fpga_serial.c. Needs pyserial; opening the port does not reset the ESP32.

Importable helpers (SSOT for Gowin .fs parsing and serial JTAG streaming):
  parse_fs(source) -> (data_bytes, checksum_int)
  load_bitstream(ser, data, csum, baud=1000000, flash=False) -> bool
"""
import sys
import time
import zlib
from pathlib import Path


class WaitTimeout(Exception):
    pass


def parse_fs(source) -> tuple[bytes, int]:
    """Parse an ASCII Gowin .fs file (path or raw bytes) into (packed_bytes, checksum_int)."""
    if isinstance(source, (bytes, bytearray)):
        lines = source.decode("latin-1", errors="ignore").splitlines()
        label = "<memory>"
    else:
        p = Path(source)
        lines = p.read_text(encoding="latin-1", errors="ignore").splitlines()
        label = str(p)

    dev = next((l.split(":", 1)[1].strip() for l in lines if l.startswith("//Device:")), "?")
    if dev != "GW2A-18":
        raise ValueError(f"{label} is for {dev}, not the Rev 1 GW2A-18")
    csum_line = next((l for l in lines if l.startswith("//CheckSum:")), "")
    if not csum_line:
        raise ValueError(f"{label} is missing //CheckSum header")
    csum = int(csum_line.split(":", 1)[1].strip(), 16)
    bits = "".join(l.strip() for l in lines if l.strip() and not l.startswith("//"))
    if not bits or not (set(bits) <= {"0", "1"}) or len(bits) % 8 != 0:
        raise ValueError(f"{label} is not a valid Gowin .fs bitstream")
    return int(bits, 2).to_bytes(len(bits) // 8, "big"), csum


def _wait_prefix(ser, prefix: str, timeout: float) -> str:
    end = time.time() + timeout
    while time.time() < end:
        l = ser.readline().decode("ascii", errors="ignore").strip()
        if l and (
            "fpga_" in l
            or "copper_" in l
            or "load:" in l
            or "flash:" in l
            or l.startswith("FPGA_")
        ):
            print("  " + l)
        if l.startswith(prefix):
            return l
    raise WaitTimeout(f"timeout waiting for {prefix!r}")


def load_bitstream(ser, data: bytes, csum: int, baud: int = 1000000, flash: bool = False, retries: int = 5) -> bool:
    """Stream a parsed GW2A-18 bitstream over an open serial handle (no port reopen / no reset)."""
    kw = "FPGA_FLASH" if flash else "FPGA_SRAM"
    r = ""
    for attempt in range(retries):
        ser.baudrate = 115200
        ser.reset_input_buffer()
        ser.write(b"\r\n")
        time.sleep(0.4)
        ser.reset_input_buffer()
        ser.write(f"{kw} {len(data)} {zlib.crc32(data):08X} {csum:04X} {baud}\n".encode())
        try:
            r = _wait_prefix(ser, kw, 8)
        except WaitTimeout as e:
            print(f"  attempt {attempt + 1}: {e}, retrying...")
            if attempt == retries - 1:
                raise
            time.sleep(1.0)
            continue
        if not r.startswith(kw + " READY"):
            if attempt == retries - 1:
                return False
            continue
        time.sleep(0.1)  # ESP32 switches baud after READY
        ser.baudrate = baud
        t0 = time.time()
        ser.write(data)
        ser.flush()
        print(f"sent {len(data)} bytes in {time.time() - t0:.1f} s at {baud} baud")
        time.sleep(0.05)
        ser.baudrate = 115200
        r = _wait_prefix(ser, kw + " ", 120 if flash else 60)
        print(f"total {time.time() - t0:.1f} s")
        if not r.startswith(kw + " FAIL transfer"):
            break
        print("transfer garbled, retrying")
    return r.startswith(kw + " OK")


def main():
    import serial

    flash = "--flash" in sys.argv
    args = [a for a in sys.argv[1:] if a != "--flash"]
    if len(args) < 2:
        sys.exit("Usage: python Tools/fpga_sram_load.py <bitstream.fs> <COM_PORT> [baud] [--flash]")
    fs, port = args[0], args[1]
    baud = int(args[2]) if len(args) > 2 else 1000000

    try:
        data, csum = parse_fs(fs)
    except ValueError as e:
        sys.exit(str(e))

    s = serial.Serial()
    s.port, s.baudrate, s.timeout = port, 115200, 0.5
    s.dtr = s.rts = False  # keep EN/IO0 released: no reset, no download mode
    s.open()
    try:
        ok = load_bitstream(s, data, csum, baud=baud, flash=flash)
    except WaitTimeout as e:
        sys.exit(f"Error: {e}")
    finally:
        s.close()
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
