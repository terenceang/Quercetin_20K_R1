"""Assemble the self-test's 65C02 test program into src/cpu_test_rom.hex (256 bytes at $FF00).

  python Code/RTL/tools/gen_cpu_test_rom.py

src/cpu_test.v serves it at $FF00-$FFFF and 1 KB of RAM at $0000-$03FF. The program:
  1. writes k to $0001 << k for k = 0..15 (the FPGA checks each address line)
  2. writes 256 bytes i and then ~i to $0300+i and reads each back (data bus, both ways)
  3. ADC/SBC with V, N and C flags, ASL/LSR, decimal ADC, PHA/PLA, JSR/RTS
  4. STZ and BRA, which only a 65C02 has
and writes $AA (pass) or $EE (fail) to $C000, then loops.
"""
import pathlib

ORG = 0xFF00
OP = {  # mnemonic: (opcode, operand bytes)
    'SEI': (0x78, 0), 'CLD': (0xD8, 0), 'SED': (0xF8, 0), 'CLC': (0x18, 0), 'SEC': (0x38, 0),
    'TXS': (0x9A, 0), 'TXA': (0x8A, 0), 'INX': (0xE8, 0), 'ASLA': (0x0A, 0), 'LSRA': (0x4A, 0),
    'PHA': (0x48, 0), 'PLA': (0x68, 0), 'RTS': (0x60, 0),
    'LDXI': (0xA2, 1), 'LDYI': (0xA0, 1), 'LDAI': (0xA9, 1), 'CMPI': (0xC9, 1), 'CPYI': (0xC0, 1),
    'EORI': (0x49, 1), 'ADCI': (0x69, 1), 'SBCI': (0xE9, 1),
    'BNE': (0xD0, 'r'), 'BVC': (0x50, 'r'), 'BPL': (0x10, 'r'), 'BCS': (0xB0, 'r'), 'BRA': (0x80, 'r'),
    'STA': (0x8D, 2), 'LDA': (0xAD, 2), 'STZ': (0x9C, 2), 'STAX': (0x9D, 2), 'CMPX': (0xDD, 2),
    'JSR': (0x20, 2), 'JMP': (0x4C, 2),
}

prog = [('SEI',), ('CLD',), ('LDXI', 0xFF), ('TXS',)]
for k in range(16):                                        # 1. address lines
    prog += [('LDAI', k), ('STA', 1 << k)]
for inv in (0, 0xFF):                                      # 2. data bus and RAM
    prog += [('LDXI', 0), f'W{inv}', ('TXA',), ('EORI', inv), ('STAX', 0x0300), ('INX',), ('BNE', f'W{inv}'),
             ('LDXI', 0), f'R{inv}', ('TXA',), ('EORI', inv), ('CMPX', 0x0300), ('BNE', 'FAIL'),
             ('INX',), ('BNE', f'R{inv}')]
prog += [                                                  # 3. ALU, stack, subroutine
    ('CLC',), ('LDAI', 0x7F), ('ADCI', 0x01), ('BVC', 'FAIL'), ('BPL', 'FAIL'), ('CMPI', 0x80), ('BNE', 'FAIL'),
    ('SEC',), ('LDAI', 0x00), ('SBCI', 0x01), ('BCS', 'FAIL'), ('CMPI', 0xFF), ('BNE', 'FAIL'),
    ('LDAI', 0x55), ('ASLA',), ('CMPI', 0xAA), ('BNE', 'FAIL'), ('LSRA',), ('CMPI', 0x55), ('BNE', 'FAIL'),
    ('SED',), ('CLC',), ('LDAI', 0x19), ('ADCI', 0x01), ('CLD',), ('CMPI', 0x20), ('BNE', 'FAIL'),
    ('LDAI', 0xC3), ('PHA',), ('LDAI', 0x00), ('PLA',), ('CMPI', 0xC3), ('BNE', 'FAIL'),
    ('JSR', 'SUB'), ('CPYI', 0x5A), ('BNE', 'FAIL'),
    ('LDAI', 0x77), ('STA', 0x0310), ('STZ', 0x0310), ('LDA', 0x0310), ('BNE', 'FAIL'),   # 4. 65C02 only
    ('BRA', 'OK'), ('JMP', 'FAIL'),
    'OK', ('LDAI', 0xAA), ('STA', 0xC000), 'HANG', ('JMP', 'HANG'),
    'FAIL', ('LDAI', 0xEE), ('STA', 0xC000), ('JMP', 'HANG'),
    'SUB', ('LDYI', 0x5A), ('RTS',),
]


def size(it):
    n = OP[it[0]][1]
    return 1 + (1 if n == 'r' else n)


lab, pc = {}, ORG
for it in prog:
    if isinstance(it, str): lab[it] = pc
    else: pc += size(it)
out, pc = [], ORG
for it in prog:
    if isinstance(it, str): continue
    op, n = OP[it[0]]
    out.append(op)
    v = lab[it[1]] if len(it) > 1 and isinstance(it[1], str) else (it[1] if len(it) > 1 else 0)
    if n == 'r':
        off = v - (pc + 2)
        assert -128 <= off < 128, it
        out.append(off & 0xFF)
    elif n == 1: out.append(v)
    elif n == 2: out += [v & 0xFF, v >> 8]
    pc += size(it)
assert len(out) <= 0xFA, len(out)
rom = out + [0xEA] * (0xFA - len(out))                     # NOP fill up to the vectors
for vec in (lab['FAIL'], ORG, lab['FAIL']):                 # NMI, RESET, IRQ/BRK
    rom += [vec & 0xFF, vec >> 8]
root = pathlib.Path(__file__).resolve().parents[1]
(root / 'src' / 'cpu_test_rom.hex').write_text('\n'.join(f'{b:02X}' for b in rom) + '\n', encoding='utf-8')
print(f'{len(out)} program bytes -> src/cpu_test_rom.hex')
print('  '.join(f'{k} ${v:04X}' for k, v in lab.items()))   # to read the self-test's progress byte
