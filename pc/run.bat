@echo off
chcp 65001 >nul
title Telegram cleanup

cd /d "%~dp0"

echo Checking Python...
python --version >nul 2>&1
if errorlevel 1 goto nopython

echo Installing telethon if needed...
python -m pip install --quiet telethon

echo Starting GUI...
python gui.py
if errorlevel 1 goto failed
goto end

:nopython
echo Python was not found.
echo Install it from python.org and tick "Add Python to PATH" during setup.
pause
exit /b 1

:failed
echo.
echo The program exited with an error. Read the messages above.
pause

:end
