"""Cross-check the machine-readable mirrors against each other and the PRD.

  python Tools/check_ssot.py

Checks:
  * Code/RTL/tools/pins.csv   vs  Documents/PRD/04-hw-fpga-som.md   (SO-DIMM pin + FPGA ball)
  * Code/Firmware/tools/pins.csv    vs  Documents/PRD/13-mcu-firmware.md  (GPIO + module pin)
  * Code/Firmware/partitions.csv    vs  Documents/PRD/13-mcu-firmware.md  (partition offset/size)
  * Documents/PRD/12 SPI link table vs both pins.csv files;
    Code/Firmware/src/boards_pins.h vs Code/Firmware/tools/pins.csv
  * turbo-LED (NeoPixel) DIN pull-up value consistency across PRD/03 and BOM.md
  * Documents/PRD/05 J_EXP_BUS vs both pins.csv files
  * the SPI protocol mirror: every Q2E_* name in Code/Firmware/src/q2e_protocol.h
    must exist in Code/RTL/src/q2e_protocol.vh with the same value
  * the generated pin constraints: every pins.csv signal is constrained in
    Code/RTL/src/q2e.cst, and every port in Code/RTL/src/som_sd.cst survives in
    Code/RTL/src/selftest.cst (a regen used to delete the SOM SD block)
  * the ROM SSOT: Code/RTL/tools/roms.csv vs the RTL $readmemh("roms/...")
    consumers, and the Machine/ROMs/README.md dump rows each hex names as
    its source (the hex files are generated artifacts; tools/gen_roms.py
    validates their content against the manifest at build time)

Exit status is non-zero on any mismatch, so it can gate a commit.
"""
import csv
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

BALL_RE = re.compile(r'^[A-Z]{1,2}\d{1,2}$')


def norm(s):
    """Normalise a signal name for comparison: drop markup, parentheticals,
    trailing prose after ':' or '/', and separators, then upper-case. '+'/'-'
    become PLUS/MINUS so USB_D+ and USB_D- stay distinct."""
    s = (s or '').strip().strip('`').strip()
    s = re.sub(r'\(.*?\)', '', s)
    s = s.split(':')[0]
    s = s.replace('+', 'PLUS').replace('-', 'MINUS')
    s = re.sub(r'[^A-Za-z0-9]', '', s)
    return s.upper()


def table_rows(path):
    """Yield the cells of every markdown table data row in a file."""
    rows = []
    for line in open(path, encoding='utf-8'):
        line = line.rstrip('\n')
        if not line.lstrip().startswith('|'):
            continue
        cells = [c.strip() for c in line.strip().strip('|').split('|')]
        if cells and all(set(c) <= set('-: ') for c in cells):
            continue  # separator row
        rows.append(cells)
    return rows


def is_int(c):
    return bool(re.fullmatch(r'\d+', c.strip().strip('`')))


def clean(c):
    return c.strip().strip('`').strip()


# ---------------------------------------------------------------------------
# FPGA / SO-DIMM pins: pins.csv  <->  PRD chapter 4
# ---------------------------------------------------------------------------

# PRD-side names that do not normalise to the pins.csv signal name.
FPGA_ALIAS = {
    '1431818MHZMASTER': 'CLK14M',
    'WRWRITEDATA': 'WRDATA',
    'BUFFEROUTPUTENABLE': 'DIIBUFOE',
    'RDREADDATA': 'RDDATA',
    'ENABLEDRIVE1': 'ENABLE1',
    'ENABLEDRIVE2': 'ENABLE2',
    'TMDSDATA0': 'TMDSD0P',
    'TMDSDATA1': 'TMDSD1P',
    'TMDSDATA2': 'TMDSD2P',
    'TMDSCLOCK': 'TMDSCLKP',
}


def parse_prd_fpga():
    """Return {normalised signal: (pin, ball)} from the PRD chapter 4 tables.

    A data row is recognised by carrying exactly one ball-looking cell; the pin
    is the nearest integer cell to its left. The HDMI table (one cell holding
    both P and N pins/balls) is handled by taking the first token.
    """
    out = {}
    for cells in table_rows(os.path.join(ROOT, 'Documents', 'PRD', '04-hw-fpga-som.md')):
        if len(cells) < 3:
            continue
        sig = cells[0]
        # In the J_EXP1V5 table the signal name sits in column 1 ("Header Pin" first).
        if norm(sig).startswith('JEXP') and 'PIN' in norm(sig) and len(cells) > 1:
            sig = cells[1]
        n = norm(sig)
        # HDMI rows: "TMDS data N" / "TMDS clock" with combined P / N cells.
        if n.startswith('TMDSDATA') or n == 'TMDSCLOCK':
            key = FPGA_ALIAS.get(n)
            # find a cell containing a '/', take first token of pin + ball
            pin = ball = None
            for c in cells[1:]:
                parts = [p.strip() for p in clean(c).split('/')]
                if len(parts) == 2 and BALL_RE.match(parts[0].upper()):
                    ball = parts[0].upper()
                for p in parts:
                    if is_int(p) and pin is None:
                        pin = p
            if key and pin and ball:
                out[key] = (pin, ball)
            continue
        # A ball cell, but not the signal itself (D0..D7, A0..A16 also match BALL_RE).
        ball_idx = next((i for i, c in enumerate(cells)
                         if BALL_RE.match(clean(c).upper()) and clean(c).upper() != clean(sig).upper()), None)
        if ball_idx is None:
            continue
        ball = clean(cells[ball_idx]).upper()
        pin = None
        for c in reversed(cells[:ball_idx]):
            if is_int(c):
                pin = clean(c)
                break
        if pin is None:
            continue
        out.setdefault(FPGA_ALIAS.get(n, n), (pin, ball))
    return out


def check_fpga():
    errors, missing = [], []
    prd = parse_prd_fpga()
    rows = list(csv.DictReader(open(os.path.join(ROOT, 'Code', 'RTL', 'tools', 'pins.csv'), encoding='utf-8')))
    for r in rows:
        key = norm(r['signal'])
        if key not in prd:
            missing.append(r['signal'])
            continue
        pin, ball = prd[key]
        if ball != r['ball'].upper() or pin != str(r['sodimm']):
            errors.append(
                f"FPGA pin drift: {r['signal']} is {r['sodimm']}/{r['ball']} in pins.csv "
                f"but {pin}/{ball} in PRD 4.1")
    return errors, missing


# ---------------------------------------------------------------------------
# ESP32 pins: Code/Firmware/tools/pins.csv  <->  PRD chapter 13
# ---------------------------------------------------------------------------

MCU_ALIAS = {
    'BOOTBUTTON': 'BOOT',
}


def parse_prd_mcu():
    """Return {normalised signal: (gpio, module_pin)} from the PRD 13 pin table."""
    out = {}
    for cells in table_rows(os.path.join(ROOT, 'Documents', 'PRD', '13-mcu-firmware.md')):
        if len(cells) < 4:
            continue
        sig = clean(cells[1])
        if not sig:
            continue
        # GPIO and module pin are the two small integers in the row.
        ints = [clean(c) for c in cells[2:4]]
        if not (is_int(ints[0]) and is_int(ints[1])):
            continue
        out.setdefault(MCU_ALIAS.get(norm(sig), norm(sig)), (ints[0], ints[1]))
    return out


def check_mcu():
    errors, missing = [], []
    prd = parse_prd_mcu()
    rows = list(csv.DictReader(open(os.path.join(ROOT, 'Code', 'Firmware', 'tools', 'pins.csv'), encoding='utf-8')))
    for r in rows:
        if not r['net']:
            continue
        key = norm(r['signal'])
        if key not in prd:
            missing.append(r['signal'])
            continue
        gpio, pin = prd[key]
        if gpio != str(r['gpio']) or pin != str(r['module_pin']):
            errors.append(
                f"ESP32 pin drift: {r['signal']} is GPIO {r['gpio']}/mod {r['module_pin']} in "
                f"Code/Firmware/tools/pins.csv but GPIO {gpio}/mod {pin} in PRD 13")
    return errors, missing


# ---------------------------------------------------------------------------
# SPI link table (PRD 12.1) and the firmware pin header
# ---------------------------------------------------------------------------


def check_spi_link():
    """PRD 12.1 rows (signal | SO-DIMM pin (ball) | GPIO n) against both pins.csv files."""
    fpga = {norm(r['signal']): (str(r['sodimm']), r['ball'].upper())
            for r in csv.DictReader(open(os.path.join(ROOT, 'Code', 'RTL', 'tools', 'pins.csv'), encoding='utf-8'))}
    mcu = {norm(r['signal']): str(r['gpio'])
           for r in csv.DictReader(open(os.path.join(ROOT, 'Code', 'Firmware', 'tools', 'pins.csv'), encoding='utf-8'))}
    errors = []
    for cells in table_rows(os.path.join(ROOT, 'Documents', 'PRD', '12-spi-link.md')):
        if len(cells) < 3:
            continue
        m = re.fullmatch(r'(\d+) \(([A-Z]{1,2}\d{1,2})\)', clean(cells[1]))
        g = re.fullmatch(r'GPIO (\d+)', clean(cells[2]))
        if not (m and g):
            continue
        sig = norm(cells[0])
        if fpga.get(sig) != (m[1], m[2]):
            errors.append(f"SPI link drift: {clean(cells[0])} is {m[1]}/{m[2]} in PRD 12.1 "
                          f"but {fpga.get(sig)} in Code/RTL/tools/pins.csv")
        if mcu.get(sig) != g[1]:
            errors.append(f"SPI link drift: {clean(cells[0])} is GPIO {g[1]} in PRD 12.1 "
                          f"but GPIO {mcu.get(sig)} in Code/Firmware/tools/pins.csv")
    return errors


def check_pin_header():
    """Every PIN_x in Code/Firmware/src/boards_pins.h must match signal x in Code/Firmware/tools/pins.csv."""
    mcu = {norm(r['signal']): str(r['gpio'])
           for r in csv.DictReader(open(os.path.join(ROOT, 'Code', 'Firmware', 'tools', 'pins.csv'), encoding='utf-8'))}
    errors = []
    for line in open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'boards_pins.h'), encoding='utf-8'):
        m = re.match(r'#define PIN_(\w+)\s+GPIO_NUM_(\d+)', line)
        if m and mcu.get(norm(m[1])) != m[2]:
            errors.append(f"boards_pins.h drift: PIN_{m[1]} = GPIO {m[2]} but "
                          f"GPIO {mcu.get(norm(m[1]))} in Code/Firmware/tools/pins.csv")
    return errors


# ---------------------------------------------------------------------------
# Flash partitions: Code/Firmware/partitions.csv  <->  PRD chapter 13
# ---------------------------------------------------------------------------


def parse_prd_partitions():
    out = {}
    for cells in table_rows(os.path.join(ROOT, 'Documents', 'PRD', '13-mcu-firmware.md')):
        if len(cells) < 4:
            continue
        name = clean(cells[0])
        if not re.fullmatch(r'[A-Za-z0-9_]+', name or ''):
            continue
        if not cells[2].lower().startswith('0x'):
            continue
        out[name] = (cells[2].lower(), cells[3])
    return out


def check_partitions():
    errors = []
    prd = parse_prd_partitions()
    for r in csv.DictReader(open(os.path.join(ROOT, 'Code', 'Firmware', 'partitions.csv'), encoding='utf-8')):
        name = (r.get('Name') or '').strip()
        off = (r.get('Offset') or '').strip().lower()
        size = (r.get('Size') or '').strip().lower()
        if not name or not off:  # PlatformIO fills blank offsets itself
            continue
        if name not in prd:
            errors.append(f"partition {name}: in Code/Firmware/partitions.csv but not in PRD 13")
            continue
        p_off, p_size = prd[name]
        if p_off != off:
            errors.append(f"partition {name}: offset {off} in partitions.csv but {p_off} in PRD 13")
        if size and p_size and size not in p_size.lower():
            errors.append(f"partition {name}: size {size} in partitions.csv but '{p_size}' in PRD 13")
    return errors


# ---------------------------------------------------------------------------
# Turbo-LED (NeoPixel) DIN pull-up value: PRD/03 and BOM.md must agree (1 kohm)
# ---------------------------------------------------------------------------


def check_turbo_led():
    errors = []
    bom = open(os.path.join(ROOT, 'Hardware', 'BOM.md'), encoding='utf-8').read().splitlines()
    prd = open(os.path.join(ROOT, 'Documents', 'PRD', '03-hw-mainboard-io.md'), encoding='utf-8').read().splitlines()
    bom_rows = [l for l in bom if 'R_LED_TRB' in l and l.lstrip().startswith('|') and 'pull-up' in l]
    if not bom_rows:
        errors.append('BOM.md: no R_LED_TRB (NeoPixel DIN pull-up) BOM row found')
    for l in bom_rows:
        if '1 k' not in l:
            errors.append(f"BOM.md turbo-LED DIN pull-up row is not 1 kohm: {l.strip()}")
    for l in prd:
        if 'R_LED_TRB' in l and 'pull-up' in l and l.lstrip().startswith('|') and '1' + chr(92) + 'text{ k}' not in l:
            errors.append(f"PRD 03 turbo-LED DIN pull-up is not 1 kohm: {l.strip()}")
    return errors


def check_exp_bus():
    """Cross-check PRD/05-hw-wings.md (§5.1.1, §5.2.3 item 6, §5.2.9) against
    Code/RTL/tools/pins.csv and Code/Firmware/tools/pins.csv."""
    errors = []
    fpga_rows = {norm(r['signal']): (str(r['sodimm']), r['ball'].upper())
                 for r in csv.DictReader(open(os.path.join(ROOT, 'Code', 'RTL', 'tools', 'pins.csv'), encoding='utf-8'))}
    # aliases from PRD 05 net names to Code/RTL/tools/pins.csv signal names
    w_alias = {
        'WRREQ': 'WREQ', 'WREQN': 'WREQ',
        'ENABLE1N': 'ENABLE1', 'ENABLE2N': 'ENABLE2',
        'WRPROT': 'WPROT', 'WPROTN': 'WPROT',
        'DIIBUFOE': 'DIIBUFOE', 'DIIBUFOEN': 'DIIBUFOE',
        'PHI2F': 'PHI2', 'RESBF': 'RESB',
    }
    mcu_rows = {norm(r['signal']): (str(r['gpio']), str(r['module_pin']))
                for r in csv.DictReader(open(os.path.join(ROOT, 'Code', 'Firmware', 'tools', 'pins.csv'), encoding='utf-8'))
                if r['net']}

    sec523 = {}  # pin (e.g. 'A47', 'B32') -> signal
    sec529 = {}  # pin -> signal
    for cells in table_rows(os.path.join(ROOT, 'Documents', 'PRD', '05-hw-wings.md')):
        # §5.1.1 Disk II table: | Signal | Dir | FPGA Ball | SO-DIMM Pin | ...
        if len(cells) >= 8 and BALL_RE.match(clean(cells[2]).upper()) and is_int(cells[3]):
            sig_n = norm(cells[0])
            key = w_alias.get(sig_n, sig_n)
            ball = clean(cells[2]).upper()
            sodimm = clean(cells[3])
            if key not in fpga_rows:
                errors.append(f"PRD 05 §5.1.1 signal {clean(cells[0])} not found in Code/RTL/tools/pins.csv")
            elif fpga_rows[key] != (sodimm, ball):
                errors.append(f"PRD 05 §5.1.1 {clean(cells[0])}: {sodimm}/{ball} vs pins.csv {fpga_rows[key]}")
        # §5.2.3 item 6 side-A / side-B table: | **A1** | `GND` | desc | **B1** | `GND` | desc |
        if len(cells) == 6:
            pa = clean(cells[0]).strip('*')
            pb = clean(cells[3]).strip('*')
            if re.fullmatch(r'A\d+', pa) and re.fullmatch(r'B\d+', pb):
                sec523[pa] = clean(cells[1])
                sec523[pb] = clean(cells[4])
        # §5.2.9 J_EXP_BUS Signal Reference: | **B2** | `NMIB` | out | FPGA `P15` (SO-DIMM 30)... |
        if len(cells) == 6:
            p0 = clean(cells[0]).strip('*')
            if re.fullmatch(r'[AB]\d+', p0):
                sig = clean(cells[1])
                sec529[p0] = sig
                src = cells[3]
                sig_n = norm(sig)
                key = w_alias.get(sig_n, sig_n)
                m_fpga = re.search(r'FPGA\s+`?([A-Z]{1,2}\d{1,2})`?\s*\(SO-DIMM\s+(\d+)\)', src)
                if not m_fpga:
                    m_fpga2 = re.search(r'\(`?([A-Za-z0-9_]+)`?,\s*SO-DIMM\s+(\d+)\)', src)
                    if m_fpga2:
                        k2 = w_alias.get(norm(m_fpga2.group(1)), norm(m_fpga2.group(1)))
                        sodimm = m_fpga2.group(2)
                        if k2 not in fpga_rows or fpga_rows[k2][0] != sodimm:
                            errors.append(f"PRD 05 §5.2.9 {p0} ({sig}): SO-DIMM {sodimm} mismatch with pins.csv")
                    elif 'PHI2_F' in src:
                        m_s = re.search(r'SO-DIMM\s+(\d+)', src)
                        if m_s and fpga_rows.get('PHI2', (None,))[0] != m_s.group(1):
                            errors.append(f"PRD 05 §5.2.9 {p0} (PHI2): SO-DIMM {m_s.group(1)} mismatch")
                else:
                    ball, sodimm = m_fpga.group(1).upper(), m_fpga.group(2)
                    if key not in fpga_rows:
                        errors.append(f"PRD 05 §5.2.9 {p0} ({sig}): not found in Code/RTL/tools/pins.csv")
                    elif fpga_rows[key] != (sodimm, ball):
                        errors.append(f"PRD 05 §5.2.9 {p0} ({sig}): {sodimm}/{ball} vs pins.csv {fpga_rows[key]}")
                m_esp = re.search(r'ESP32\s+GPIO\s+(\d+)\s*\(module\s+pin\s+(\d+)\)', src)
                if m_esp:
                    gpio, mpin = m_esp.group(1), m_esp.group(2)
                    if sig_n not in mcu_rows or mcu_rows[sig_n] != (gpio, mpin):
                        errors.append(f"PRD 05 §5.2.9 {p0} ({sig}): GPIO {gpio}/pin {mpin} vs Code/Firmware/tools/pins.csv {mcu_rows.get(sig_n)}")

    if len(sec523) != 98:
        errors.append(f"PRD 05 §5.2.3 table has {len(sec523)} pins, expected 98")
    for p, sig in sec529.items():
        if sec523.get(p) != sig:
            errors.append(f"PRD 05 §5.2.3 vs §5.2.9 mismatch on {p}: '{sec523.get(p)}' vs '{sig}'")
    return errors


# ---------------------------------------------------------------------------
# SPI protocol mirror: q2e_protocol.h (C)  <->  q2e_protocol.vh (Verilog)
# ---------------------------------------------------------------------------

# The FPGA is Verilog-only, so one file cannot be included by both sides.  The
# two mirrors are policed instead: every Q2E_* name the firmware sees must exist
# in the gateware with the same value.  This is how 0x40/0x34-style drift and the
# missing Q2E_TEL_* bit masks used to go unnoticed.
H_DEFINE_RE = re.compile(r'^\s*#define\s+(Q2E_[A-Z0-9_]+)\s+(\S+)', re.M)
VH_PARAM_RE = re.compile(r'^\s*localparam\s*(?:\[[^\]]*\])?\s*(Q2E_[A-Z0-9_]+)\s*=\s*([^;]+);', re.M)


def _num(token):
    """Parse a C or Verilog integer literal to an int, or None if it is not one."""
    t = token.strip().rstrip(',')
    m = re.fullmatch(r"0([xXbBoO])([0-9A-Fa-f_]+)", t)          # C: 0x40, 0b1010
    if m:
        base = {'x': 16, 'b': 2, 'o': 8}[m.group(1).lower()]
        return int(m.group(2).replace('_', ''), base)
    m = re.fullmatch(r"(?:\d+'s?([hdbo]))?([0-9A-Fa-f_]+)", t)   # Verilog: 8'h40, 64
    if not m:
        return None
    base = {'h': 16, 'd': 10, 'b': 2, 'o': 8, None: 10}[m.group(1)]
    try:
        return int(m.group(2).replace('_', ''), base)
    except ValueError:
        return None


def check_protocol():
    c_text = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'q2e_protocol.h'), encoding='utf-8').read()
    v_text = open(os.path.join(ROOT, 'Code', 'RTL', 'src', 'q2e_protocol.vh'), encoding='utf-8').read()
    c_defs = {n: v for n, v in H_DEFINE_RE.findall(c_text)}
    v_params = {n: v for n, v in VH_PARAM_RE.findall(v_text)}
    errors = []
    for name, value in sorted(c_defs.items()):
        if name not in v_params:
            errors.append(f"protocol mirror: {name} is in q2e_protocol.h but not in q2e_protocol.vh")
            continue
        a, b = _num(value), _num(v_params[name])
        if a is None or b is None:
            continue  # non-numeric (e.g. an expression): presence is all we can check
        if a != b:
            errors.append(f"protocol mirror: {name} is {value} in q2e_protocol.h "
                          f"but {v_params[name].strip()} in q2e_protocol.vh")

    # Web UI input packet mirror: Q2E_PKT_* in q2e_protocol.h <-> export const PKT_*
    # in Code/Web/src/protocol.js must match symmetrically with the same numeric value.
    js_path = os.path.join(ROOT, 'Code', 'Web', 'src', 'protocol.js')
    js_text = open(js_path, encoding='utf-8').read()
    js_consts = {n: v for n, v in re.findall(r'^export\s+const\s+(PKT_[A-Z0-9_]+)\s*=\s*(\S+)', js_text, re.M)}
    c_pkt_js_names = set()
    for name, value in sorted(c_defs.items()):
        if not name.startswith('Q2E_PKT_'):
            continue
        js_name = name[4:]  # strip Q2E_
        c_pkt_js_names.add(js_name)
        if js_name not in js_consts:
            errors.append(f"web protocol mirror: {name} is in q2e_protocol.h but {js_name} is missing in Code/Web/src/protocol.js")
            continue
        a, b = _num(value), _num(js_consts[js_name])
        if a is not None and b is not None and a != b:
            errors.append(f"web protocol mirror: {name} is {value} in q2e_protocol.h "
                          f"but {js_name} is {js_consts[js_name]} in Code/Web/src/protocol.js")
    for js_name in sorted(set(js_consts) - c_pkt_js_names):
        errors.append(f"web protocol mirror: {js_name} is in Code/Web/src/protocol.js "
                      f"but Q2E_{js_name} is missing in q2e_protocol.h")

    # Keyboard auto-repeat parity: usb_host.c (us) <-> keymap.js (ms).
    usb_text = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'usb_host.c'), encoding='utf-8').read()
    km_text = open(os.path.join(ROOT, 'Code', 'Web', 'src', 'keymap.js'), encoding='utf-8').read()
    m_usb_init = re.search(r'#define\s+REPEAT_INITIAL_US\s+\((\d+)\s*\*\s*1000\)', usb_text)
    m_usb_per = re.search(r'#define\s+REPEAT_PERIOD_US\s+\((\d+)\s*\*\s*1000\)', usb_text)
    m_km_init = re.search(r'^export\s+const\s+REPEAT_DELAY_MS\s*=\s*(\d+)', km_text, re.M)
    m_km_per = re.search(r'^export\s+const\s+REPEAT_INTERVAL_MS\s*=\s*(\d+)', km_text, re.M)
    if m_usb_init and m_km_init and int(m_usb_init.group(1)) != int(m_km_init.group(1)):
        errors.append(f"repeat timing drift: usb_host.c REPEAT_INITIAL_US={m_usb_init.group(1)}ms "
                      f"vs keymap.js REPEAT_DELAY_MS={m_km_init.group(1)}ms")
    if m_usb_per and m_km_per and int(m_usb_per.group(1)) != int(m_km_per.group(1)):
        errors.append(f"repeat timing drift: usb_host.c REPEAT_PERIOD_US={m_usb_per.group(1)}ms "
                      f"vs keymap.js REPEAT_INTERVAL_MS={m_km_per.group(1)}ms")
    return errors


# ---------------------------------------------------------------------------
# Generated pin constraints: pins.csv -> q2e.cst, som_sd.cst -> selftest.cst
# ---------------------------------------------------------------------------


def _cst_ports(path):
    """The port names a .cst constrains, as IO_LOC lists them (e.g. 'd[0]')."""
    text = open(path, encoding='utf-8').read()
    return set(re.findall(r'^IO_LOC\s+"([^"]+)"', text, re.M))


def _cst_port_name(signal):
    """pins.csv signal -> CST port name, mirroring gen_cst.py's port()/bus logic."""
    m = re.fullmatch(r'([DA])(\d+)', signal)
    if m and int(m.group(2)) <= 15:
        return f'{m.group(1).lower()}[{m.group(2)}]'
    return signal.lower()


def check_generated_cst():
    errors = []
    q2e = os.path.join(ROOT, 'Code', 'RTL', 'src', 'q2e.cst')
    ports = _cst_ports(q2e)
    rows = list(csv.DictReader(open(os.path.join(ROOT, 'Code', 'RTL', 'tools', 'pins.csv'), encoding='utf-8')))
    for r in rows:
        if r['dir'] == 'spare':
            continue
        want = _cst_port_name(r['signal'])
        if want not in ports:
            errors.append(f"q2e.cst: {r['signal']} ({want}) is in pins.csv but not constrained "
                          f"- rerun Code/RTL/tools/gen_cst.py")

    # The SOM microSD pins are not on the SO-DIMM edge, so they arrive from their
    # own file; a regen used to drop them from the selftest build silently.
    som = _cst_ports(os.path.join(ROOT, 'Code', 'RTL', 'src', 'som_sd.cst'))
    for cst_name in ('selftest.cst', 'selftest_sig_gen.cst'):
        st_ports = _cst_ports(os.path.join(ROOT, 'Code', 'RTL', 'src', cst_name))
        for port in sorted(som - st_ports):
            errors.append(f"{cst_name}: {port} is constrained in som_sd.cst but missing "
                          f"- rerun Code/RTL/tools/gen_cst.py")
    return errors


# ---------------------------------------------------------------------------
# ROM manifest: Code/RTL/tools/roms.csv  <->  RTL $readmemh consumers,
#               Machine/ROMs/README.md dump inventory
# ---------------------------------------------------------------------------


def check_roms():
    """roms.csv is the SSOT for the gitignored, user-supplied ROM images:
    every file it composes (across all named sets, common rows + set rows)
    must be consumed by a $readmemh("roms/<file>") in Code/RTL/src (and
    nothing may be read that is not a row), and every `source` part must
    name a real dump row of the Machine/ROMs/README.md inventory (an
    @START-END byte range suffix is allowed).  The hex files themselves are
    generated artifacts (tools/gen_roms.py, run by build.ps1 with -RomSet),
    which validates line count and CRC32 against this manifest at build
    time."""
    errors = []
    rows = list(csv.DictReader(open(os.path.join(ROOT, 'Code', 'RTL', 'tools', 'roms.csv'), encoding='utf-8')))
    files = {r['file'] for r in rows}

    # RTL consumers: every $readmemh("roms/...") in src must be a manifest
    # file and every manifest file must be read by one (a dead row or an
    # undeclared read both break the fresh-clone build gate).
    consumed = set()
    src_dir = os.path.join(ROOT, 'Code', 'RTL', 'src')
    for dirpath, _dirs, fnames in os.walk(src_dir):
        for fn in fnames:
            if fn.endswith('.v'):
                text = open(os.path.join(dirpath, fn), encoding='utf-8').read()
                consumed |= set(re.findall(r'\$readmemh\(\s*"roms/([^"]+)"', text))
    for name in sorted(consumed - files):
        errors.append(f"roms.csv: {name} is read via $readmemh in Code/RTL/src but not in the manifest")
    for name in sorted(files - consumed):
        errors.append(f"roms.csv: {name} is in the manifest but no Code/RTL/src $readmemh reads it")

    # Machine/ROMs/README.md: every source part names dump rows there (the
    # gitignored local dumps each hex was composed from).
    dumps = set()
    for cells in table_rows(os.path.join(ROOT, 'Machine', 'ROMs', 'README.md')):
        if not cells:
            continue
        for d in clean(cells[0]).split('+'):
            d = d.strip()
            if d.lower().endswith(('.bin', '.rom', '.hex')):
                dumps.add(d)
    for row in rows:
        for src in row['source'].split('+'):
            src = src.strip()
            name = re.sub(r'@[0-9A-Fa-f]+-[0-9A-Fa-f]+$', '', src).strip()
            if name and name not in dumps:
                errors.append(f"roms.csv: {row['file']} source dump '{name}' is not a row "
                              f"in Machine/ROMs/README.md")
    return errors


def check_cards_mask():
    """Code/Web/src/cards.js CARD_BIT and a2_rom.c CARD_* enum must match slot_profile.CARD_MASK_BITS."""
    errors = []
    sys.path.insert(0, os.path.join(ROOT, 'Tools'))
    from slot_profile import CARD_MASK_BITS
    cards_js = open(os.path.join(ROOT, 'Code', 'Web', 'src', 'cards.js'), encoding='utf-8').read()
    m = re.search(r'export const CARD_BIT\s*=\s*\{([^}]+)\}', cards_js, re.S)
    if not m:
        return ["cards.js: CARD_BIT object not found"]
    js_bits = {k: int(v) for k, v in re.findall(r'(\w+)\s*:\s*(\d+)', m.group(1))}
    expected = {name: i for i, name in enumerate(CARD_MASK_BITS)}
    if js_bits != expected:
        errors.append(f"cards.js CARD_BIT {js_bits} != slot_profile.CARD_MASK_BITS {expected}")

    # Cross-check roms.csv `card` column against CARD_MASK_BITS
    for row in csv.DictReader(open(os.path.join(ROOT, 'Code', 'RTL', 'tools', 'roms.csv'), encoding='utf-8')):
        card = (row.get('card') or '').strip()
        if card and card not in expected:
            errors.append(f"roms.csv: {row['file']} has unknown card '{card}' (valid: {list(CARD_MASK_BITS)})")

    # Cross-check a2_rom.c CARD_* enum bits against CARD_MASK_BITS
    rom_c = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'a2_rom.c'), encoding='utf-8').read()
    alias = {'TCLK': 'thunderclock'}
    for cname, cbit in re.findall(r'CARD_([A-Z0-9_]+)\s*=\s*(\d+)', rom_c):
        key = alias.get(cname, cname.lower())
        if key not in expected or expected[key] != int(cbit):
            errors.append(f"a2_rom.c: CARD_{cname} = {cbit} != slot_profile.CARD_MASK_BITS[{key!r}] ({expected.get(key)})")
    return errors


def check_cards_cfg():
    """q2e_cards_cfg.h (Firmware) and q2e_cards_cfg.vh (RTL) must agree on active cards,
    slot numbers, clock, debugger flag, and Q2E_ACTIVE_CARDS_MASK."""
    errors = []
    h_text = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'q2e_cards_cfg.h'), encoding='utf-8').read()
    vh_text = open(os.path.join(ROOT, 'Code', 'RTL', 'src', 'q2e_cards_cfg.vh'), encoding='utf-8').read()

    h_defs = set(re.findall(r'^#define\s+((?:Q2E_HAS_\w+|Q2E_CLOCK_(?!TYPE|LABEL)\w+))\s+1\b', h_text, re.M))
    vh_defs = set(re.findall(r'^`define\s+((?:Q2E_HAS_\w+|Q2E_CLOCK_\w+))\s+1\b', vh_text, re.M))
    for d in sorted(h_defs - vh_defs):
        errors.append(f"cards_cfg: {d} is in q2e_cards_cfg.h but missing in q2e_cards_cfg.vh")
    for d in sorted(vh_defs - h_defs):
        errors.append(f"cards_cfg: {d} is in q2e_cards_cfg.vh but missing in q2e_cards_cfg.h")

    h_slots = dict(re.findall(r'^#define\s+(Q2E_SLOT_\w+)\s+(\d+)\b', h_text, re.M))
    vh_slots = dict(re.findall(r'^`define\s+(Q2E_SLOT_\w+)\s+(\d+)\b', vh_text, re.M))
    if h_slots != vh_slots:
        errors.append(f"cards_cfg: Q2E_SLOT_* mismatch between .h ({h_slots}) and .vh ({vh_slots})")

    h_dbg = bool(re.search(r'^#define\s+Q2E_DEBUGGER\s+1\b', h_text, re.M))
    vh_dbg = bool(re.search(r'^`define\s+Q2E_DEBUG\s+1\b', vh_text, re.M))
    if h_dbg != vh_dbg:
        errors.append(f"cards_cfg: debugger mismatch (Q2E_DEBUGGER={h_dbg} in .h vs Q2E_DEBUG={vh_dbg} in .vh)")

    hm = re.search(r'^#define\s+Q2E_ACTIVE_CARDS_MASK\s+0x([0-9A-Fa-f]+)', h_text, re.M)
    vm = re.search(r'^localparam\s+\[15:0\]\s+Q2E_ACTIVE_CARDS_MASK\s*=\s*16\'h([0-9A-Fa-f]+)', vh_text, re.M)
    if not hm or not vm:
        errors.append("cards_cfg: Q2E_ACTIVE_CARDS_MASK missing from q2e_cards_cfg.h or .vh")
    elif int(hm.group(1), 16) != int(vm.group(1), 16):
        errors.append(f"cards_cfg: Q2E_ACTIVE_CARDS_MASK is 0x{hm.group(1)} in .h vs 16'h{vm.group(1)} in .vh")
    return errors


def check_profiles():
    """Validate all Machine/Profiles/*.json and verify all factory presets exist."""
    errors = []
    sys.path.insert(0, os.path.join(ROOT, 'Tools'))
    from slot_profile import FACTORY_PRESETS, discover_profiles, load_profile, validate_profile
    found = set(discover_profiles())
    for preset in FACTORY_PRESETS:
        if preset not in found:
            errors.append(f"profiles: missing factory preset Machine/Profiles/{preset}.json")
    for name in sorted(found):
        try:
            data = load_profile(name)
        except Exception as e:
            errors.append(f"profiles: {name}.json unreadable: {e}")
            continue
        for err in validate_profile(data, expected_name=name):
            errors.append(f"profiles: {name}.json: {err}")
        if name in FACTORY_PRESETS and data.get("debugger", False):
            errors.append(f"profiles: factory preset {name}.json must not enable hardware debugger")
    return errors


def check_disk_ssot():
    """Cross-check disk wire markers and geometry limits between Copper firmware and Web UI."""
    errors = []
    disk_c = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'a2_disk.c'), encoding='utf-8').read()
    disk_h = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'a2_disk.h'), encoding='utf-8').read()
    proto_js = open(os.path.join(ROOT, 'Code', 'Web', 'src', 'protocol.js'), encoding='utf-8').read()
    disk_js = open(os.path.join(ROOT, 'Code', 'Web', 'src', 'disk.js'), encoding='utf-8').read()
    woz_js = open(os.path.join(ROOT, 'Code', 'Web', 'src', 'woz.js'), encoding='utf-8').read()

    for sym in ('LOG_DRIVES_MOUNTED', 'LOG_DRIVES_CHANGED'):
        mc = re.search(rf'#define\s+{sym}\s+"([^"]+)"', disk_c)
        mj = re.search(rf"export\s+const\s+{sym}\s*=\s*'([^']+)'", proto_js)
        if not mc or not mj:
            errors.append(f"disk SSOT: {sym} missing in a2_disk.c or protocol.js")
        elif mc.group(1) != mj.group(1):
            errors.append(f"disk SSOT: {sym} is {mc.group(1)!r} in a2_disk.c vs {mj.group(1)!r} in protocol.js")

    m_c_blk = re.search(r'#define\s+A2_BLOCK_BYTES\s+(\d+)', disk_h)
    m_j_blk = re.search(r'^export\s+const\s+HD_BLOCK_BYTES\s*=\s*(\d+)', disk_js, re.M)
    if m_c_blk and m_j_blk and int(m_c_blk.group(1)) != int(m_j_blk.group(1)):
        errors.append(f"disk SSOT: A2_BLOCK_BYTES={m_c_blk.group(1)} vs disk.js HD_BLOCK_BYTES={m_j_blk.group(1)}")

    m_c_hd = re.search(r'#define\s+HD_MAX_BLOCKS\s+(\d+)', disk_c)
    m_j_hd = re.search(r'^export\s+const\s+HD_MAX_BLOCKS\s*=\s*(\d+)', disk_js, re.M)
    if m_c_hd and m_j_hd and int(m_c_hd.group(1)) != int(m_j_hd.group(1)):
        errors.append(f"disk SSOT: HD_MAX_BLOCKS={m_c_hd.group(1)} vs disk.js HD_MAX_BLOCKS={m_j_hd.group(1)}")

    m_c_woz = re.search(r'#define\s+WOZ_MAX_BYTES\s+\(1\s*<<\s*20\)', disk_c)
    m_j_woz = re.search(r'^export\s+const\s+WOZ_MAX\s*=\s*1024\s*\*\s*1024', woz_js, re.M)
    if not m_c_woz or not m_j_woz:
        errors.append("disk SSOT: WOZ_MAX_BYTES (1 << 20) vs woz.js WOZ_MAX (1024 * 1024) mismatch or missing")
    return errors


def check_profile_mirrors():
    """Cross-check profile & runtime setting SSOT (slot_profile.py) against Firmware (a2_api.c,
    q2e_video.h, board_cfg.c) and Web UI (ProfileManager.tsx)."""
    errors = []
    sys.path.insert(0, os.path.join(ROOT, 'Tools'))
    from slot_profile import (
        CARD_MASK_BITS,
        DRIVE_KEYS,
        FACTORY_PRESETS,
        RAMWORKS_SIZES,
        SCANLINE_MODES,
        VIDEO_MODES,
    )

    api_c = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'a2_api.c'), encoding='utf-8').read()
    vid_h = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'q2e_video.h'), encoding='utf-8').read()
    pm_tsx = open(os.path.join(ROOT, 'Code', 'Web', 'src', 'components', 'ProfileManager.tsx'), encoding='utf-8').read()

    # 1. FACTORY_PRESETS: slot_profile.py <-> a2_api.c <-> ProfileManager.tsx
    m_api_fp = re.search(r'\\"factory_presets\\":\[([^\]]+)\]', api_c)
    if not m_api_fp:
        errors.append("profile mirrors: factory_presets JSON list not found in a2_api.c")
    else:
        api_fp = tuple(re.findall(r'\\"([^\\"]+)\\"', m_api_fp.group(1)))
        if api_fp != FACTORY_PRESETS:
            errors.append(f"profile mirrors: a2_api.c factory_presets {api_fp} != slot_profile {FACTORY_PRESETS}")

    m_pm_fp = re.search(r"const FACTORY_PRESETS\s*=\s*\[([^\]]+)\]", pm_tsx)
    if not m_pm_fp:
        errors.append("profile mirrors: FACTORY_PRESETS not found in ProfileManager.tsx")
    else:
        pm_fp = tuple(re.findall(r"'([^']+)'", m_pm_fp.group(1)))
        if pm_fp != FACTORY_PRESETS:
            errors.append(f"profile mirrors: ProfileManager.tsx FACTORY_PRESETS {pm_fp} != slot_profile {FACTORY_PRESETS}")

    # 2. VIDEO_MODES: slot_profile.py <-> q2e_video.h <-> ProfileManager.tsx
    m_vh = re.search(r'q2e_vmode_names\[\]\s*=\s*\{([^}]+)\}', vid_h)
    if m_vh:
        c_vmodes = tuple(re.findall(r'"([^"]+)"', m_vh.group(1)))
        if c_vmodes != VIDEO_MODES:
            errors.append(f"profile mirrors: q2e_video.h {c_vmodes} != slot_profile VIDEO_MODES {VIDEO_MODES}")
    m_pm_vm = re.search(r"const VIDEO_MODES\s*=\s*\[([^\]]+)\]", pm_tsx)
    if m_pm_vm:
        pm_vm = tuple(re.findall(r"'([^']+)'", m_pm_vm.group(1)))
        if pm_vm != VIDEO_MODES:
            errors.append(f"profile mirrors: ProfileManager.tsx VIDEO_MODES {pm_vm} != slot_profile {VIDEO_MODES}")

    # 3. SCANLINE_MODES, RAMWORKS_SIZES, DRIVE_KEYS: slot_profile.py <-> ProfileManager.tsx
    m_pm_sc = re.search(r"const SCANLINE_MODES\s*=\s*\[([^\]]+)\]", pm_tsx)
    if m_pm_sc:
        pm_sc = tuple(int(x) for x in re.findall(r'\d+', m_pm_sc.group(1)))
        if pm_sc != SCANLINE_MODES:
            errors.append(f"profile mirrors: ProfileManager.tsx SCANLINE_MODES {pm_sc} != slot_profile {SCANLINE_MODES}")

    m_pm_rw = re.search(r"const RAMWORKS_SIZES\s*=\s*\[([^\]]+)\]", pm_tsx)
    if m_pm_rw:
        pm_rw = tuple(re.findall(r"'([^']+)'", m_pm_rw.group(1)))
        if pm_rw != RAMWORKS_SIZES:
            errors.append(f"profile mirrors: ProfileManager.tsx RAMWORKS_SIZES {pm_rw} != slot_profile {RAMWORKS_SIZES}")

    m_pm_dk = re.search(r"const DRIVE_KEYS\s*=\s*\[([^\]]+)\]", pm_tsx)
    if m_pm_dk:
        pm_dk = tuple(re.findall(r"'([^']+)'", m_pm_dk.group(1)))
        if pm_dk != DRIVE_KEYS:
            errors.append(f"profile mirrors: ProfileManager.tsx DRIVE_KEYS {pm_dk} != slot_profile {DRIVE_KEYS}")

    # 4. EXPANSION_CARDS in ProfileManager.tsx must cover every non-prodos_hd card in CARD_MASK_BITS
    m_pm_ec = re.search(r"const EXPANSION_CARDS\s*=\s*\[(.*?)\]\s*as const", pm_tsx, re.S)
    if m_pm_ec:
        pm_cards = set(re.findall(r"id:\s*'([^']+)'", m_pm_ec.group(1))) - {'none'}
        want_cards = set(CARD_MASK_BITS) - {'prodos_hd'}
        if pm_cards != want_cards:
            errors.append(f"profile mirrors: ProfileManager.tsx EXPANSION_CARDS {sorted(pm_cards)} != {sorted(want_cards)}")
    return errors


def check_selftest_ssot():
    """Verify self-test protocol & signal-generator parity across RTL, Firmware, and Tools:
    1. selftest_link.v LEN == selftest.c #define LEN
    2. selftest.v status_a bit order == selftest.c ST_* bitmasks
    3. selftest_video.v STAGE_* == selftest.c STAGE_*
    4. cpu_siggen.v mode count (0..4, Mode 0 = OFF) == selftest_menu.py SCOPE_TABLE_CPU
    """
    errors = []
    link_v = open(os.path.join(ROOT, 'Code', 'RTL', 'src', 'selftest_link.v'), encoding='utf-8').read()
    st_v = open(os.path.join(ROOT, 'Code', 'RTL', 'src', 'selftest.v'), encoding='utf-8').read()
    vid_v = open(os.path.join(ROOT, 'Code', 'RTL', 'src', 'selftest_video.v'), encoding='utf-8').read()
    sg_v = open(os.path.join(ROOT, 'Code', 'RTL', 'src', 'cpu_siggen.v'), encoding='utf-8').read()
    st_c = open(os.path.join(ROOT, 'Code', 'Firmware', 'src', 'selftest.c'), encoding='utf-8').read()
    menu_py = open(os.path.join(ROOT, 'Tools', 'selftest_menu.py'), encoding='utf-8').read()

    # 1. Frame length LEN
    m_vl = re.search(r'parameter\s+LEN\s*=\s*(\d+)', link_v)
    m_cl = re.search(r'#define\s+LEN\s+(\d+)', st_c)
    if not m_vl or not m_cl or int(m_vl.group(1)) != int(m_cl.group(1)):
        errors.append(f"selftest: LEN mismatch (selftest_link.v={m_vl.group(1) if m_vl else None} vs selftest.c={m_cl.group(1) if m_cl else None})")

    # 2. Status byte bits (selftest.v status_a = {1'b1, ddr_pass, ddr_cal, btn, ~hpd_n, pix_locked, bus_locked, osc_ok})
    expected_st = {
        'ST_OSC': 0x01, 'ST_BUS': 0x02, 'ST_PIX': 0x04, 'ST_HPD': 0x08,
        'ST_RST': 0x10, 'ST_DDR_CAL': 0x20, 'ST_DDR_PASS': 0x40,
    }
    for name, val in expected_st.items():
        m = re.search(rf'#define\s+{name}\s+0x([0-9A-Fa-f]+)', st_c)
        if not m or int(m.group(1), 16) != val:
            errors.append(f"selftest: selftest.c {name} != 0x{val:02X}")
    if '{1\'b1, ddr_pass, ddr_cal, btn, ~hpd_n, pix_locked, bus_locked, osc_ok}' not in st_v:
        errors.append("selftest: selftest.v status_a bit order diverged from selftest.c ST_* definitions")

    # 3. Video stages
    for stg, val in (('STAGE_COLORBAR', 0), ('STAGE_SPLASH', 1), ('STAGE_DIAG', 2)):
        mv = re.search(rf'{stg}\s*=\s*4\'d(\d+)', vid_v)
        mc = re.search(rf'{stg}\s*=\s*(\d+)', st_c)
        if not mv or not mc or int(mv.group(1)) != val or int(mc.group(1)) != val:
            errors.append(f"selftest: {stg} mismatch between selftest_video.v and selftest.c")

    # 4. Signal-generator 5 modes (0..4, Mode 0 = OFF)
    m_max = re.search(r'mode\s*==\s*3\'d(\d+)', sg_v)
    if not m_max or int(m_max.group(1)) != 4:
        errors.append(f"selftest: cpu_siggen.v max mode expected 4 (5 modes 0..4), found {m_max.group(1) if m_max else None}")
    if 'Mode 0 (default) : OFF' not in menu_py or 'Mode 4' not in menu_py:
        errors.append("selftest: Tools/selftest_menu.py SCOPE_TABLE_CPU does not match 5-mode cpu_siggen.v (Mode 0 = OFF .. Mode 4)")
    ps1_path = os.path.join(ROOT, 'Release', 'SelfTest', 'Run-SelfTest.ps1')
    if os.path.exists(ps1_path):
        ps1_txt = open(ps1_path, encoding='utf-8').read()
        if 'Mode 0 (default) : OFF' not in ps1_txt or 'Mode 4' not in ps1_txt:
            errors.append("selftest: Release/SelfTest/Run-SelfTest.ps1 ScopeTableCpu does not match 5-mode cpu_siggen.v")
    return errors


def main():
    fpga_err, fpga_missing = check_fpga()
    mcu_err, mcu_missing = check_mcu()
    part_err = check_partitions()
    led_err = check_turbo_led()
    exp_err = check_exp_bus()
    spi_err = check_spi_link()
    hdr_err = check_pin_header()
    proto_err = check_protocol()
    cst_err = check_generated_cst()
    rom_err = check_roms()
    cards_mask_err = check_cards_mask()
    cards_cfg_err = check_cards_cfg()
    profiles_err = check_profiles()
    profile_mirrors_err = check_profile_mirrors()
    disk_err = check_disk_ssot()
    selftest_err = check_selftest_ssot()

    print(f"FPGA pins : {len(fpga_err)} mismatch, {len(fpga_missing)} not in PRD names")
    if fpga_missing:
        print("            (no PRD row matched: " + ', '.join(fpga_missing) + ')')
    print(f"ESP32 pins: {len(mcu_err)} mismatch, {len(mcu_missing)} not in PRD names")
    if mcu_missing:
        print("            (no PRD row matched: " + ', '.join(mcu_missing) + ')')
    print(f"Partitions: {len(part_err)} mismatch")
    print(f"Turbo LED : {len(led_err)} mismatch")
    print(f"J_EXP_BUS : {len(exp_err)} mismatch")
    print(f"SPI link  : {len(spi_err)} mismatch")
    print(f"Pin header: {len(hdr_err)} mismatch")
    print(f"Protocol  : {len(proto_err)} mismatch")
    print(f"CST files : {len(cst_err)} mismatch")
    print(f"ROMs      : {len(rom_err)} mismatch")
    print(f"Cards mask: {len(cards_mask_err)} mismatch")
    print(f"Cards cfg : {len(cards_cfg_err)} mismatch")
    print(f"Profiles  : {len(profiles_err)} mismatch")
    print(f"Prof Mirr : {len(profile_mirrors_err)} mismatch")
    print(f"Disk SSOT : {len(disk_err)} mismatch")
    print(f"SelfTest  : {len(selftest_err)} mismatch")

    errors = (fpga_err + mcu_err + part_err + led_err + exp_err + spi_err + hdr_err
              + proto_err + cst_err + rom_err + cards_mask_err + cards_cfg_err
              + profiles_err + profile_mirrors_err + disk_err + selftest_err)
    if errors:
        print('\nFAIL:')
        for e in errors:
            print('  ' + e)
        return 1
    print('\nOK: pins.csv, Code/Firmware/tools/pins.csv, partitions.csv, PRD/05 J_EXP_BUS, PRD/12 SPI link, '
          'boards_pins.h, BOM.md, the protocol mirror, the generated CSTs and tools/roms.csv all agree.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
