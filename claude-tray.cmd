@echo off
rem Lance l'icone sans fenetre de console (conhost --headless).
start "" conhost.exe --headless pwsh -NoProfile -STA -File "%~dp0claude-tray.ps1"
