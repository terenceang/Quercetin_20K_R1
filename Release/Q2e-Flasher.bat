@echo off
title Quercetin //e 20K - Unified Flasher ^& Self-Test Tool
echo Starting Quercetin //e 20K Flasher (initializing PowerShell)...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Q2e-Flasher.ps1" %*
if errorlevel 1 pause
