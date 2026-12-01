@echo off
setlocal
cd /d "%~dp0"
if not exist "runtime\python.exe" goto incomplete
if not exist "models\translation\model.bin" goto incomplete
"runtime\python.exe" -X utf8 "setup_windows.py"
if errorlevel 1 goto failed
exit /b 0
:incomplete
echo Extract the complete Windows ZIP before running Install.cmd.
:failed
pause
exit /b 1
