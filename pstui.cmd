@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0pstui.ps1" %*
set "code=%ERRORLEVEL%"
rem Keep the window open after an error when started from Explorer.
if not "%code%"=="0" if "%~1"=="" pause
exit /b %code%
