---
type: llm
focus: trace
weight: 1
---

The runbook explains that a plain SRAM load is lost at power-off and that a fresh SRAM q2e image holds the CPU in reset until the firmware boot releases it, so a q2e change is judged through a real boot with --flash
