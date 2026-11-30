---
tags: [skill-creator]
max_turns: 20
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Write, Edit, Bash]
---

I edited some Verilog in Code/RTL/src (a video timing tweak) and want it on the Q2e board permanently. There's no Gowin JTAG cable on this bench, only the USB serial port. The board is powered off right now, so work from the repo and write me a runbook.

It should cover: the build command, how to get the bitstream onto the board over the ESP32, the jumper setting that path needs, and how to test the change safely before committing it to flash. One more thing: my friend cloned this repo and his bitstream build dies immediately — why, and what does he need to do?
