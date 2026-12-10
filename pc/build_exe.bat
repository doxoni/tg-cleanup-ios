@echo off
chcp 65001 >nul
title Build exe

cd /d "%~dp0"

echo Installing build tools...
python -m pip install --quiet pyinstaller telethon
if errorlevel 1 goto failed

echo Building exe...
python -m PyInstaller --noconfirm --onefile --windowed --icon icon.ico --add-data "icon.ico;." --name TgCleanup gui.py
if errorlevel 1 goto failed

echo.
echo Done. The file is in the dist folder: dist\TgCleanup.exe
echo Copy TgCleanup.exe next to cleanup.py is NOT needed: it is already inside.
echo config.json and sessions folder will be created next to TgCleanup.exe.
pause
exit /b 0

:failed
echo.
echo Build failed. Read the messages above.
pause
exit /b 1
