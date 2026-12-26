@echo off
rem Starts the game with javaw (no console window while playing). The launcher window closes by itself.
rem Game log: logs\latest.log   Startup errors: logs\javaw-error.log
rem Extra options pass through, e.g.:  runw.bat -Login   or   runw.bat -Ram 4G
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" -jw %*
if errorlevel 1 pause
