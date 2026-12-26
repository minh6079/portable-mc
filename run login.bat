@echo off
title MC 1.21.11 Fabric Portable (Microsoft login)
rem Signs in with a Microsoft account (needs a Mojang-approved client ID in auth\client_id.txt) to join online servers.
rem Extra options pass through, e.g.:  run.bat -Ram 4G -User Dummy
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" -Login %*
pause
