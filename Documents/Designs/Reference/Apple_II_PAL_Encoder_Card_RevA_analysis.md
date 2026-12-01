# Apple II PAL Encoder Card Rev A — Circuit Analysis

Schematic: `Apple_II_PAL_Encoder_Card_RevA_Schaefer_2000.webp` (Patrick Schaefer, 08.07.2000).

Read from the image only; pin-level details are hedged. The TCA650 was not checked against its datasheet.

## Summary

A transcoder. It turns the Apple II's NTSC-style digital colour output (dot patterns) into a PAL composite signal.

## Inputs and power

| Slot pin | Signal | Role |
|---|---|---|
| 28 | Video | Serial 14 MHz dot stream, colour encoded as dot patterns |
| 24 | 14M | 14.318 MHz dot clock |
| 35 | Color Ref | 3.579545 MHz NTSC colour reference |
| 19 | Sync | Line timing, burst timing, PAL switching |
| 23 | /Text | Colour killer for text mode |
| 50 / 26 | +12V / GND | Power |

Supply: stacked zeners. R40 (47 ohm) feeds D2 + D3 (2 x 5V1) for about 10.2 V. D3 alone gives the 5.1 V rail, with R41 supplying the 5 V node. Total budget through R40 is about (12 - 10.2) V / 47 ohm = 38 mA, tight for the TCA650 plus three TTL chips (depends on LS vs standard TTL).

## Signal chain

1. **Dot sampling (IC3 74164, IC2 74175).** IC3 shifts video bits at 14M. IC2 latches four consecutive dots every 3.58 MHz cycle. The four-bit pattern is the colour.
2. **Pattern to colour-difference levels (R11-R16).** IC2 Q and /Q outputs feed two resistor summing networks (1k and 2k2 weights), a small DAC giving R-Y / B-Y (V / U) levels per pattern.
3. **Bias and balance (P1, P2, R17-R22, C4).** Two 10k trimmers set DC bias and balance of the U and V inputs, around 4.4 V (mid-rail for the 10 V chip). R17 and R18 (10k) feed the modulator inputs.
4. **PAL modulator (IC5 TCA650).** A PAL/SECAM decoder used backwards: its (R-Y) and (B-Y) demodulator blocks act as balanced modulators with the crystal reference as carrier. L4 / C23 tank at pin 9 tunes the internal phase shifter.
5. **Subcarrier (Q6, QU1).** Q6 with a 4.433619 MHz crystal forms the oscillator. C17 (7-35 pF) trims it. C19 couples the carrier into IC5.
6. **PAL line alternation (IC4B).** 7474 wired as a toggle (Q-bar to D), clocked from sync, dividing the line rate by two (7.8 kHz V-switch). C14 / R39 couple it into IC5 pin 16.
7. **Burst generation (Q1, Q2, Q3).** C1, R9, D1 differentiate and clamp the sync edge into a short pulse. Q1-Q3 step the U / V DC levels via R2 / R3 (56k), so the modulator emits a subcarrier burst on the back porch. Inferred from topology.
8. **Colour killer (Q7).** /Text drives Q7, which forces Q6's base and stops the oscillator, so text is monochrome. Polarity not confirmed.
9. **Luma path.** IC3 QH goes through R35, L2, C6, C7, R33 (low-pass of the 14 MHz bit stream). L1 (100 uH) with trimmer C10 is a parallel trap; about 13 pF resonates at 4.43 MHz, keeping chroma out of luma.
10. **Mixing.** Chroma passes through C12 (12 pF, high-pass) and meets filtered luma at the Q5 node. IC4A (7474, clocked from Color Ref) re-times a sync-derived signal via R31, L3, C8 into the same node. IC4A pin connections not fully resolvable from the image.
11. **Output.** Q5 (PNP follower) drives Q4 (NPN follower) via R24; base-emitter drops cancel, leaving about 1.75 V DC. R36 (75 ohm) goes to VIDEO OUT. A second path via C11, P3 (500 ohm), R37 feeds the UHF modulator (R38 / C13 supply filtering).

## Things to check

- **Current budget:** the 38 mA ceiling on the 12 V feed is the weak spot. Measure the rail under load.
- **No DC blocking on VIDEO OUT:** only R36 between the follower and the pin, so about 1.7 V DC appears there. Fine only if the monitor input is AC-coupled.
- **L4 tank:** 15 uH with 47 pF alone resonates near 6 MHz. About 86 pF total is needed for 4.43 MHz, so tuning relies on stray capacitance and the slug.
- **Burst timing:** depends on the RC constants around C1, R9, D1. Verify on a scope.
- **Colour accuracy:** Apple II hues are mapped to PAL U/V vectors by fixed resistor weights, so hues are approximate and rely on P1 / P2 trimming.
- **Unused footprints:** R23 and C5 ("nc") on the Color Ref line, an optional termination or filter.
