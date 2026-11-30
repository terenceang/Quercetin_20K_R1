---
type: llm
focus: trace
weight: 1
---

The plan checks the FPGA-image/ESP32-firmware pairing (PROGRAMMING.md 1.1 / q2e-images skill), warns a mismatch mimics a hardware fault, and notes that a power cycle returns the FPGA to whatever is in flash — so a lost SRAM-only load explains a board that used to work
