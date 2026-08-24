@echo off
rem ---------------------------------------------------------------------------
rem  Double-click launcher for APOGEE.
rem
rem  Exists because the default PowerShell execution policy on Windows blocks
rem  running a downloaded .ps1 at all, and the error it gives -- "cannot be
rem  loaded because running scripts is disabled on this system" -- reads like
rem  the program is broken rather than like a policy setting.
rem
rem  -ExecutionPolicy Bypass applies to this single invocation only. It changes
rem  no machine setting and needs no administrator rights.
rem ---------------------------------------------------------------------------

setlocal
cd /d "%~dp0"

if not exist ".venv\Scripts\python.exe" (
  echo First run: creating the virtualenv and installing dependencies.
  echo This takes a minute or two and needs an internet connection.
  echo.
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0apogee.ps1" setup
  if errorlevel 1 (
    echo.
    echo Setup failed. Read the message above; the usual cause is that Python
    echo is not installed or is not on PATH.
    pause
    exit /b 1
  )
)

rem Open the UI a few seconds after the server starts. `start` returns
rem immediately, so the browser and the server come up together rather than
rem the browser racing an unbound port.
start "" /b cmd /c "timeout /t 4 >nul & start http://127.0.0.1:8090/"

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0apogee.ps1" start

echo.
echo APOGEE has stopped.
pause
