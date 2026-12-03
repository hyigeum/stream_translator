@echo off
cd /d "%~dp0"
if not exist env.json (
  echo env.json not found. Double-click setup.bat first.
  pause
  exit /b 1
)
echo ===== Connected devices =====
call flutter devices
echo.
echo Starting the app. If several devices are listed, type the number of your phone.
call flutter run --dart-define-from-file=env.json
echo.
pause
