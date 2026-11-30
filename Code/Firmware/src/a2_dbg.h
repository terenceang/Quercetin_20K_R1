// a2_dbg: the firmware side of the RTL debugger (src/debug_ctrl.v).
//
// The DBG_* SPI commands halt the CPU, step it, read its PC/register image and
// peek/poke memory through the bus-master DMA.  That path is the only way to
// read U11 (the CPU-only main ranges and the language card) while the machine
// is stopped; the live capture can only reach the display windows.
//
// Every command is acked by the telemetry window's DBG_SEQ byte, which the RTL
// increments on the command strobe.  Waiting for the sequence (not just the
// payload) keeps a stale frame from answering a new request.
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"
#include "q2e_cards_cfg.h"

#ifdef Q2E_DEBUGGER
// Q2E_DBG_BANK_* from q2e_protocol.h
esp_err_t a2_dbg_halt(void);
esp_err_t a2_dbg_cont(void);
esp_err_t a2_dbg_step(bool cycle);

// Read the status byte and the PC at the halt (address bus).
esp_err_t a2_dbg_status(uint8_t *status, uint16_t *pc);
bool      a2_dbg_halted(void);

// Peek/poke up to 16/8 bytes.  `bank` is Q2E_DBG_BANK_MAIN/AUX/WIN_MAIN/WIN_AUX.
esp_err_t a2_dbg_peek(uint16_t addr, uint8_t bank, uint8_t len, uint8_t *out, uint8_t *got);
esp_err_t a2_dbg_poke(uint16_t addr, uint8_t bank, uint8_t len, const uint8_t *data);

// The 8-byte page-1 state image captured when a breakpoint caught the machine.
// Returns ESP_ERR_NOT_SUPPORTED for a plain halt, where no image exists.
esp_err_t a2_dbg_regs(uint16_t *pc, uint8_t regs[8], uint8_t *regs_base);

// Hardware breakpoints (4 slots: 0..3).  sync_only=true matches instruction
// fetches (triggers NMI trampoline so a2_dbg_regs returns full registers);
// sync_only=false is a data watchpoint (rwb=true read, false write).
esp_err_t a2_dbg_bp_set(uint8_t slot, uint16_t addr, bool sync_only, bool rwb);
esp_err_t a2_dbg_bp_clr(uint8_t slot);  // 0..3, or 0xFF for all

#endif /* Q2E_DEBUGGER: no debugger client in the release image */
