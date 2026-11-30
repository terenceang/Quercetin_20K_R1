"""Files to and from the card over USB, a checked packet at a time.

The CH340 can lose a USB packet and nothing can pause the board, so every packet
carries a CRC and a bad one is simply sent again. The board side is handle_file_write
and handle_file_read in fpga_serial.c; Web/src/transfer.js is the page's copy.

    packet:   offset u32, crc32(offset + data) u32, up to 4096 bytes of data
    upload:   we send a packet; the board answers 'A' next ~next
    download: we send 'R' offset ~offset; the board sends that packet
"""
import re
import struct
import time
import zlib

import serial

PACKET = 4096
HEAD = 8
PACKET_TRIES = 20
CONSOLE_BAUD = 115200


def open_port(port):
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = port, CONSOLE_BAUD, 1.0
    s.dtr = s.rts = False
    s.open()
    if hasattr(s, "set_buffer_size"):
        s.set_buffer_size(rx_size=1 << 20)
    return s


def _wait_s(baud):
    """As long as a whole packet could take there and back, and a moment more."""
    return 2 * (PACKET + HEAD) * 10 / baud + 0.1


def _line(s, keyword, seconds):
    end = time.time() + seconds
    while time.time() < end:
        line = s.readline().decode("ascii", errors="ignore").strip()
        if any(keyword + word in line for word in ("READY", "OK", "FAIL")) or "FAIL bad arguments" in line:
            return line
    return None


def _start(s, cmd, keyword, baud):
    """The command, then the switch to baud. The READY line, or an exception."""
    s.timeout = 1.0
    s.reset_input_buffer()
    # Ctrl+U: stray keys would otherwise prefix the command. LF alone: the board acts
    # on the first of CR or LF, so a CRLF's LF would become the first byte of data.
    s.write(("\x15" + cmd + "\n").encode("ascii"))
    s.flush()
    line = _line(s, keyword, 5)
    if line is None:
        raise IOError(f"The board did not answer {keyword}")
    if "READY" not in line:
        raise IOError(line)
    time.sleep(0.1)
    s.baudrate = baud
    s.timeout = _wait_s(baud)
    return line


def _finish(s, keyword, seconds):
    """Back to the console; the board's last word. Only called once its last answer
    has come back, or we've given up, so nothing is still in the CH340 to be lost."""
    s.baudrate = CONSOLE_BAUD
    s.timeout = 1.0
    line = _line(s, keyword, seconds)
    if line is None or "OK" not in line:
        raise IOError(line or "The board did not say how it went")
    return line


def put(s, data, dest, baud=1000000, on_progress=None):
    """Replaces dest on the card. Returns how many packets were sent again."""
    crc = zlib.crc32(data) & 0xFFFFFFFF
    _start(s, f"FILE_WRITE {dest} {len(data)} {crc:08X} {baud}", "FILE_WRITE ", baud)
    resent = 0
    next_off = 0
    tries = 0
    failure = None
    while next_off < len(data):
        head = struct.pack("<I", next_off)
        body = data[next_off:next_off + PACKET]
        s.reset_input_buffer()
        s.write(head + struct.pack("<I", zlib.crc32(head + body)) + body)
        s.flush()

        ans = s.read(9)
        ok = len(ans) == 9 and ans[0] == ord("A")
        if ok:
            off, inv = struct.unpack("<II", ans[1:])
            ok = inv == off ^ 0xFFFFFFFF and off <= len(data)
        if ok and off > next_off:
            next_off, tries = off, 0
            if on_progress:
                on_progress(next_off)
            continue
        resent += 1
        tries += 1
        if ok:
            next_off = off
        if tries >= PACKET_TRIES:
            failure = f"The board kept refusing the packet at {next_off}"
            break
    # The board gives up after 5 s of silence, and reads the file back before saying OK.
    try:
        _finish(s, "FILE_WRITE ", 15 + len(data) / 200000)
    except IOError as e:
        raise IOError(failure or str(e))
    if failure:
        raise IOError(failure)
    return resent


def get(s, path, baud=1000000, on_progress=None):
    """The file, whole and checked: (bytes, how many packets were asked for again)."""
    ready_line = _start(s, f"FILE_READ {path} {baud}", "FILE_READ ", baud)
    m = re.search(r"FILE_READ\s+READY\s+(\d+)", ready_line)
    if not m:
        raise IOError(f"Unexpected FILE_READ READY reply: {ready_line!r}")
    size = int(m.group(1))
    data = bytearray(size)
    resent = 0
    next_off = 0
    tries = 0
    failure = None
    while next_off < size:
        s.reset_input_buffer()
        s.write(b"R" + struct.pack("<II", next_off, next_off ^ 0xFFFFFFFF))
        s.flush()

        want = min(PACKET, size - next_off)
        packet = s.read(HEAD + want)
        if len(packet) == HEAD + want:
            off, pkt_crc = struct.unpack("<II", packet[:HEAD])
            if off == next_off and zlib.crc32(packet[:4] + packet[HEAD:]) == pkt_crc:
                data[next_off:next_off + want] = packet[HEAD:]
                next_off += want
                tries = 0
                if on_progress:
                    on_progress(next_off)
                continue
        resent += 1
        tries += 1
        if tries >= PACKET_TRIES:
            failure = f"The board kept failing the packet at {next_off}"
            break
    try:
        ok_line = _finish(s, "FILE_READ ", 15)
        m = re.search(r"FILE_READ\s+OK\s+([0-9A-Fa-f]+)", ok_line)
        if not m:
            raise IOError(f"Unexpected FILE_READ OK reply: {ok_line!r}")
        crc = int(m.group(1), 16)
    except IOError as e:
        raise IOError(failure or str(e))
    if failure:
        raise IOError(failure)
    if zlib.crc32(data) & 0xFFFFFFFF != crc:
        raise IOError("The file arrived damaged")
    return bytes(data), resent
