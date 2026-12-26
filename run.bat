@echo off
title MC 1.21.11 Fabric Portable
rem Offline launcher (singleplayer, LAN, offline-mode servers). Plain vanilla:  run.bat -Vanilla
rem Extra options pass through, e.g.:  run.bat -Ram 4G -User Dummy
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" %*
pause
