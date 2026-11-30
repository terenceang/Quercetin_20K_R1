"""Generate a CST and a pin-only stub top from pins.csv (PRD chapter 4.1).

  python Code/RTL/tools/gen_cst.py            -> src/q2e.cst (build: + DDR3), src/q2e_pins.cst + src/q2e_top.v + tools/run_q2e.tcl (pin check)
  python Code/RTL/tools/gen_cst.py --spares   -> same for pin_check_all (also constrains spare and guard pins)
Check with:  cd Code/RTL && gw_sh tools/run_q2e.tcl
"""
import csv, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parents[1]
ALL = '--spares' in sys.argv  # also constrain the spare/guard pins (verification run only)
base = 'pin_check_all' if ALL else 'q2e'
rows = [r for r in csv.DictReader(open(root / 'tools' / 'pins.csv', encoding='utf-8')) if ALL or r['dir'] != 'spare']
# On the SOM, not on the SO-DIMM, so not in the PRD 4.1 table: the module's 27 MHz oscillator (PRD 2.2.4.2)
rows.append({'signal': 'CLK27', 'dir': 'in', 'ball': 'H11', 'io_type': 'LVCMOS33'})

NL = chr(10)


def port(sig):
    m = re.fullmatch(r'([DA])(\d+)', sig)
    if m and int(m.group(2)) <= 15:
        return m.group(1).lower(), int(m.group(2))
    return sig.lower(), None


cst = ['// Generated from Code/RTL/tools/pins.csv (PRD chapter 4.1). Do not edit by hand.']
ins, outs, ios, bus = [], [], [], {}
for r in rows:
    name, idx = port(r['signal'])
    pname = f'{name}[{idx}]' if idx is not None else name
    if idx is not None:
        bus[name] = max(bus.get(name, 0), idx)
    # a true-LVDS pair takes both balls: P from the ball column, N from the note ("N pin 62 H16")
    loc = f'{r["ball"]},{r["note"].split()[-1]}' if r['dir'] == 'diff' else r['ball']
    cst.append(f'IO_LOC "{pname}" {loc};')
    attr = {'spare': 'PULL_MODE=NONE', 'in': 'PULL_MODE=NONE', 'in_pu': 'PULL_MODE=UP', 'in_pd': 'PULL_MODE=DOWN', 'bi': 'PULL_MODE=NONE DRIVE=8',
            'out': 'PULL_MODE=NONE DRIVE=8', 'diff': 'PULL_MODE=NONE DRIVE=3.5',
            'od': 'PULL_MODE=UP DRIVE=8 OPEN_DRAIN=ON'}[r['dir']]
    cst.append(f'IO_PORT "{pname}" IO_TYPE={r["io_type"]} {attr};')
    lst = {'in': ins, 'in_pu': ins, 'in_pd': ins, 'spare': ins, 'out': outs, 'od': outs, 'diff': outs, 'bi': ios}[r['dir']]
    if name not in lst:
        lst.append(name)

# DDR3 builds (q2e, selftest): DDR3 takes the LED pins' I/O blocks (PRD 4.1.4), so the LED pins
# become pulled-down inputs and the default weak pull-up cannot turn the NPN drivers on
ddr3 = (root / 'src' / 'ddr3.cst').read_text(encoding='utf-8').splitlines()


def led_in(lines):
    return [l.split(' IO_TYPE')[0] + ' IO_TYPE=LVCMOS15 PULL_MODE=DOWN;' if l.startswith('IO_PORT "led_') else l
            for l in lines]


(root / 'src').mkdir(exist_ok=True)
pins_cst = base + '.cst' if ALL else 'q2e_pins.cst'   # the pin-only stub has no DDR3 ports
(root / 'src' / pins_cst).write_text(NL.join(cst) + NL, encoding='utf-8')
if not ALL:
    (root / 'src' / 'q2e.cst').write_text(NL.join(led_in(cst) + ddr3) + NL, encoding='utf-8')
if not ALL:  # the selftest top uses these ports (+ HPD and the CPU bus)
    keep = ('clk14m', 'clk27', 'led_', 'tmds_', 'spi_', 'copper_irq', 'i2s_', 'sw_reset',
            'hpd_', 'a[', 'd[', 'rwb', 'phi2', 'resb', 'be', 'a16', 'sram_')
    sub = [l for l in cst if not l.startswith('IO_') or l.split('"')[1].startswith(keep)]
    # The module's own microSD socket is on the SOM, not the SO-DIMM edge, so it
    # cannot come from pins.csv: it is appended from its own file.  (It used to
    # be hand-added here, and a regen silently deleted it.)
    som_sd = (root / 'src' / 'som_sd.cst').read_text(encoding='utf-8').splitlines()
    sub = led_in(sub) + som_sd + ddr3
    # rwb stays an input.  a[] is an input to cpu_test but src/sram_check.v drives
    # it during its run, so it keeps DRIVE=8.
    sub = [l.replace(' DRIVE=8', '') if l.startswith('IO_PORT "rwb"') else l for l in sub]
    (root / 'src' / 'selftest.cst').write_text(NL.join(sub) + NL, encoding='utf-8')

decl = [f'input {p}' for p in ins]
for p in outs:
    decl.append(f'output {p}')
    if p.startswith('tmds_') and p.endswith('_p'):
        decl.append(f'output {p[:-2]}_n')
for p in ios:
    decl.append(f'inout [{bus[p]}:0] {p}' if p in bus else f'inout {p}')
v = ['// Generated pin-only stub: keeps every constrained port alive so place and route checks the CST.',
     'module pin_check_top(', '  ' + (',' + NL + '  ').join(decl), ');',
     'reg [255:0] r;',
     'wire x = ^{' + ', '.join(ins + ios) + '};',
     'always @(posedge clk14m) r <= {r[254:0], x};']
k = 0
for p in outs:
    if p.startswith('tmds_') and p.endswith('_p'):
        b = p[:-2]
        v.append(f'TLVDS_OBUF u_{b}(.I(r[{k}]), .O({p}), .OB({b}_n));')
    else:
        v.append(f'assign {p} = r[{k}];')
    k += 1
for p in ios:
    w = bus[p] + 1 if p in bus else 1
    hi = f'r[{k + w}:{k + 1}]' if w > 1 else f'r[{k + 1}]'
    v.append(f"assign {p} = r[{k}] ? {hi} : {w}'bz;")
    k += w + 1
v.append('endmodule')
(root / 'src' / (base + '_top.v')).write_text(NL.join(v) + NL, encoding='utf-8')

(root / 'tools' / f'run_{base}.tcl').write_text(NL.join([
    f'add_file -type verilog src/{base}_top.v',
    f'add_file -type cst src/{pins_cst}',
    'set_device -name GW2A-18C GW2A-LV18PG256C8/I7',
    'set_option -top_module pin_check_top',
    f'set_option -output_base_name {base}',
    'run all', '']), encoding='utf-8')
print(f'{len(rows)} signals -> src/{base}.cst, src/{base}_top.v')
