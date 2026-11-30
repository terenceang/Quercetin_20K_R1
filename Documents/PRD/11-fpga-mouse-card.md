# 11. Gateware: Apple II Mouse Interface Card

> Part of the Q2e PRD, see [index](00-index.md).

> **Status: implemented in Rev 1 gateware** — Official Apple II Mouse Interface Card
> (Model A22-0015 / 670-0030), slot 4 (or slot 2), supporting ProDOS mouse protocol,
> Pascal 1.1 firmware vectors, and authentic 342-0270-C ROM.
> See `Code/RTL/src/mouse_card.v` for the RTL implementation.

---

## 11.1 Architectural Background & Principles

The Apple II Mouse Interface Card (Apple P/N 670-0030 / 820-0104-B, Model A22-0015) was introduced in 1984 to standardize pointing device input across the Apple II ecosystem. Designed around a Motorola MC68705P3 microcontroller (Apple P/N 341-0269) and a 6520 Peripheral Interface Adapter (PIA), the card offloads quadrature signal decoding from the CPU and exposes a standard 8-routine firmware API at `$Cs12`–`$Cs19`.

In Quercetin //e:
1. The hardware register interface of the 6520 PIA is fully emulated in Verilog at `$C0s0`–`$C0s3`.
2. The authentic 2 KB Apple Mouse Card ROM (342-0270-C, SHA-1 `3a9d881a8a8d30f55b9719aceebbcf717f829d6f`) is loaded into FPGA BRAM and mapped to `$Cs00`–`$CsFF` using 8-bank paging controlled by PIA Port B bits 1..3.
3. The MCU parallel command handshaking protocol is executed in a dedicated synchronous state machine.
4. Mouse input is received over SPI from the Copper MCU via the unified input protocol (`0xFF 0x05 <buttons> <dx> <dy>`).

---

## 11.2 Memory Map & Slot Interconnect

### Slot Space Allocations (Slot $s$, default $s=4$):
* **Slot I/O (`$C0s0`–`$C0sF`):** Mapped to the 6520 PIA:
  * `$C0s0`: DDRA / Port A Data (Command and reply byte data bus)
  * `$C0s1`: Control Register A (CRA)
  * `$C0s2`: DDRB / Port B Data (ROM bank select `[3:1]`, handshakes `[7:4]`)
  * `$C0s3`: Control Register B (CRB)
  * Mirrors: Every 4 bytes (`$C0s4`–`$C0s7`, `$C0s8`–`$C0sB`, `$C0sC`–`$C0sF`)
* **Slot ROM (`$Cs00`–`$CsFF`):** 256-byte window into the 2 KB ROM:
  * Selected bank: `Port B[3:1]` (values 0..7).
  * Effective ROM address: `(Port B[3:1] << 8) | A[7:0]`.

---

## 11.3 Firmware Entry Points & Calling Convention

All Apple II software invokes mouse card routines by setting $X = \$s0$, $Y = \$Cs$, and jumping to the entry point:

| Vector | Name | Function |
|:---|:---|:---|
| `$Cs12` | `SETMOUSE` | Accumulator $A$ contains mode byte (Bit 0: on/off; Bit 1: move IRQ; Bit 2: button IRQ; Bit 3: VBL IRQ). |
| `$Cs13` | `SERVEMOUSE` | Clears card IRQ. Sets Carry ($C=1$) if card caused interrupt; clears Carry ($C=0$) if not. |
| `$Cs14` | `READMOUSE` | Reads coordinates and status into screen holes; clears movement latch. |
| `$Cs15` | `CLEARMOUSE` | Zeros $(X, Y)$ coordinates for delta tracking. |
| `$Cs16` | `POSMOUSE` | Sets $(X, Y)$ position to values in screen holes. |
| `$Cs17` | `CLAMPMOUSE` | Clamps coordinates to window ($A=0$ for X, $A=1$ for Y). |
| `$Cs18` | `HOMEMOUSE` | Moves position to $(X_{\min}, Y_{\min})$. |
| `$Cs19` | `INITMOUSE` | Resets clamps to $0..1023$, zeros position, clears IRQ. |

### Screen Hole Locations for Slot $s$:
* `$0478 + s`: Low byte of X
* `$0578 + s`: High byte of X
* `$04F8 + s`: Low byte of Y
* `$05F8 + s`: High byte of Y
* `$0678 + s`: Status byte (Bit 7: Btn0 current; Bit 6: Btn0 prev; Bit 5: Moved; Bit 4: Btn1 current; Bits 3..1: IRQ cause; Bit 0: Btn1 prev)
* `$0778 + s`: Mode byte
* `$06F8 + s`: Interrupt reason byte

---

## 11.4 Copper SPI Protocol Extension

Mouse input packets are streamed into the FPGA through the `input_controller` byte stream:
```
Byte 0: 0xFF (Q2E_PKT_LEADER_SPECIAL)
Byte 1: 0x05 (Q2E_PKT_SPECIAL_MOUSE)
Byte 2: Buttons (bit 0 = button 0, bit 1 = button 1)
Byte 3: Delta X (signed 8-bit integer)
Byte 4: Delta Y (signed 8-bit integer)
```

The FPGA accumulates coordinates within the active clamp boundaries and triggers the slot `/IRQ` line when configured in interrupt mode.
