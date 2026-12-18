@echo off
setlocal EnableExtensions DisableDelayedExpansion
if "%~1"=="" goto usage
set "REMOTE=%~1"
set "ADMIN=/root/tb_admin_1.py"
set "URL=https://raw.githubusercontent.com/Edikws/gg/5281a1735d174fa695e6ddbae3e12b3b973530ed/tb_admin.py"
set "HASH=e1886483580b78ec5ffd8f7d308d4379b98bd1fffe37c62d0a9972eb69928efb"
set "BOOT=cd /root && "
if /i "%~2"=="--install" goto install
if /i "%~2"=="--enable-live" goto live
if /i "%~2"=="--undo-live" goto undo
if not "%~2"=="" goto usage
goto launch
:install
set "BOOT=cd /root && umask 077 && curl -q -fsS --max-time 45 %URL% -o %ADMIN%.tmp && echo '%HASH%  %ADMIN%.tmp' | sha256sum -c - && mv %ADMIN%.tmp %ADMIN% && "
:launch
ssh.exe -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -t -L 127.0.0.1:8877:127.0.0.1:8877 -- "%REMOTE%" "%BOOT%echo '%HASH%  %ADMIN%' | sha256sum -c - && python3 -I %ADMIN% --ndirect"
exit /b %errorlevel%
:live
ssh.exe -t -- "%REMOTE%" "echo '%HASH%  %ADMIN%' | sha256sum -c - && python3 -I %ADMIN% --enable-live"
exit /b %errorlevel%
:undo
ssh.exe -t -- "%REMOTE%" "echo '%HASH%  %ADMIN%' | sha256sum -c - && python3 -I %ADMIN% --undo-live"
exit /b %errorlevel%
:usage
echo TBAdmin.cmd root@HOST [--install^|--enable-live^|--undo-live]
exit /b 2
