# Apple //e Diagnostic Card firmware — card, not machine ROM

These two dumps are the 1983 **Apple //e Diagnostic Card**'s EPROM pair, socket
**U11** (lower, `077-0026`) and socket **U9** (upper, `077-0027`). They are
card firmware in the strongest sense: nothing in `Code/RTL/src` reads them, they
have no row in `Code/RTL/tools/roms.csv`, and they are not a `-RomSet` option
(PRD 17 item 18). The card was Apple's dealer service tool — it takes over
`$D000-$FFFF` and tests the machine underneath, including the machine's own ROM
chips.

**Do not try to boot this pair as a //e ROM set.** The reason is code-level and
spelled out below.

## Fingerprints

| File | Socket | Size | Populated | CRC32 | SHA256 |
|---|---|---|---|---|---|
| `Apple IIe Diagnostic ROM Lower - 077-0026.bin` | U11 | 8 KB | 4 KB (`$D000-$DFFF`), rest `$FF` | `b420ae74` | `4f213ebe…0ab49b9` |
| `Apple IIe Diagnostic ROM Upper - 077-0027.bin` | U9 | 8 KB | 8 KB (`$E000-$FFFF`) | `8aa65472` | `6f49482d…81e7f34` |

Provenance:

```
Apple II Documentation Project
  Interface Cards/Debugging/Apple IIe Diagnostic Card/ROM Images/
    077-0026 077-0027 Apple IIe Diagnostic Card - ROMs 2764.zip
      members: 077-0026 U11.BIN, 077-0027 U9.BIN
```

Both members are byte-identical (CRC32 above) to the files here. The same
folder holds the language variants (`077-0018B 077-0019B` earlier USA,
`077-0022 077-0023` French, `077-0024 077-0025` German), so the pair here is
the **English** set. Both chips are 2764 EPROMs (8 KB); U11 uses only its lower
half.

## Layout, verified from the bytes

| Window | Chip | Evidence |
|---|---|---|
| `$D000-$DFFF` | U11 | 4 KB of code and tables, then `$FF` to the end of the chip |
| `$E000-$FFFF` | U9 | full 8 KB; `$FFFA` NMI `$03FB`, `$FFFC` RESET `$FA62`, `$FFFE` IRQ `$FA40` |

U9 is where it starts, and it starts like a //e:

```
$FA62  CLD
$FA63  JSR $FE84 / JSR $FB2F / JSR $FE93 / JSR $FE89  ; stock //e init sequence
$FA6F  LDA $C058 / $C05A / $C05D / $C05F / $CFFF / $C010
$FA81  JMP $D000                                      ; into the lower ROM
```

130 `JMP`/`JSR` targets in U9 land inside `$D000-$DFFF`, so the pair is one
program split across the two windows — U11 alone is half a program with no entry
point and no vectors (its "vectors" read `$FFFF`).

What it puts on screen (all in U9, Apple text with bit 7 set):

```
$EABE  '   APPLE //e DIAGNOSTICS'      $EAD7  '   1983 APPLE COMPUTER INC'
$EB20  '<P>  PROCESSOR TEST' … '<R> READ ONLY MEMORY' … '<B>  COLORS'
$E804  'ROM AT MOTHER BOARD LOCATION E3 IS BAD'   $E82E  '… E5 IS BAD'
$E858  ' ROM AT MOTHER BOARD LOCATION E3 IS OK'   $E881  '… E5 IS OK'
$EA6B  'CURRENTLY TESTING MEMORY AT $D000-$FFFF'
$EC67  ' MICROPROCESSOR IS OK'        $EC7F  '   >MICROPROCESSOR IS BAD<'
$EC9B  '   >INPUT/OUTPUT UNIT ERROR<' $ECB9  '   >MEMORY MANAGEMENT UNIT ERROR<'
```

The CPU test at `$E4E6` is a sequence of instruction checks (`LDX #$00 / TXA /
CMP #$00 / BEQ …`); a mismatch branches to `$E7DD`, which rings the bell twice,
prints the string table at `$EC7D`, and ends `$E7F0: JMP $87F0` into
uninitialised RAM.

### Soft switches it touches

Every absolute operand in `$C000-$C0FF`, both ROMs:

- **U11:** `$C000`, `$C006`, `$C00B`, `$C010`, `$C030`, `$C050-$C057`, `$C061`,
  `$C062`, `$C081`, `$C083`, `$C08B`
- **U9:** `$C000-$C001`, `$C004-$C00F`, `$C010-$C01F`, `$C020`, `$C030`,
  `$C050-$C05F`, `$C060`, `$C064`, `$C070`, `$C080-$C08B`

All of it is documented //e soft-switch space — **no private card register
appears anywhere**. The paging controls it uses are the *language card*
switches (`$C080-$C08F`), which is the strongest evidence for how the overlay
works: the card presents ROM at `$D000-$FFFF` and steps aside by following the
same bank switches the language card does.

## Why it cannot be a `-RomSet`

- **The window does not line up.** The pair covers `$D000-$FFFF`; the machine's
  ROM BRAM covers `$C000-$FFFF`. A "diag set" would have to be a hybrid —
  `$C000-$CFFF` from the board's CD chip plus this pair — which `roms.csv` has no
  shape for.
- **The test needs the paging it would lose.** It pages its own ROM out to reach
  the memory at `$D000-$FFFF`, then pages it back. Baked in as the machine ROM
  there is nothing to page — the overlay is the hardware under test.
- **The failure is not graceful.** Without that paging the CPU check fails at
  `$E4E6` and takes the `$E7DD` path: bell, `MICROPROCESSOR IS BAD`, then
  `JMP $87F0` into uninitialised RAM. That wild run paints the deterministic
  garbage recorded in `Tools/rom_matrix.py`'s history and ignores every key.

## What a card model would need (not scheduled)

From the firmware alone: a ROM overlay over `$D000-$FFFF` that is present at
reset (the reset vector and reset prologue are in U9), released and re-asserted
under language-card-bank control, with the machine's own ROMs visible again when
the overlay is out. A 2 KB slot ROM at `$C100-$C7FF` is **not** required for
entry — control arrives through `$FFFC`, not through `$Cn00`.

## What is *not* established

- **On-card SRAM.** The ROMs never reference a card-local RAM port, and the one
  memory test they announce is `$D000-$FFFF`, which on a //e is language-card
  RAM. Size and even existence of card RAM are unverified; earlier revisions of
  this folder's README and of PRD 17 item 18 asserted "its own SRAM", and a
  2112A is 256x4, so "two SRAM chips" would be a couple of hundred bytes — not a
  12 KB test window.
- **Card revisions.** Rev A vs Rev B differences, and the empty middle ROM
  socket, come from collector threads (AppleFritter), not from the dumps.
- **Which machine ROMs it accepts.** `E3`/`E5` checksums are inside U9 and were
  written in 1983, so the Enhanced pair was never covered; whether the Original
  pair is what it expects is untested here.

## Sources

- ROM images: Apple II Documentation Project folder above (photos and disk
  images only, no manual or schematic).
- Product and teardown: AppleFritter thread *reverse engineering the Apple IIe
  Diagnostic Card* (card photos, "the empty ROM socket in the middle really
  doesn't do anything", the Platinum's CF ROM failing the ROM test).
