@echo off
setlocal
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0feather.ps1" %*
exit /b %ERRORLEVEL%
