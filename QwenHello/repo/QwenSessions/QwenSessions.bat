@echo off
chcp 65001 >nul
title Qwen Multi Sessions
setlocal

if not exist "%~dp0QwenSessions.ps1" (
    echo [ERROR] QwenSessions.ps1 not found next to this .bat
    echo Keep both files in the same folder.
    echo.
    pause
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0QwenSessions.ps1" %*
set "RC=%errorlevel%"

if "%~1"=="" goto :pause
if not "%RC%"=="0" goto :pause
goto :end

:pause
echo.
pause

:end
endlocal
