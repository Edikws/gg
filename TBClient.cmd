@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0TBClient.ps1" %*
exit /b %errorlevel%
