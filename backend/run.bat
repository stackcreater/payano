@echo off
REM Payano Backend - Python FastAPI Server on port 8000
echo.
echo ========================================
echo   Payano Backend API (Python FastAPI)
echo   Starting on http://localhost:8000
echo ========================================
echo.

cd /d "%~dp0"

REM Verify Python is installed
python --version >nul 2>&1
IF ERRORLEVEL 1 (
    echo [ERROR] Python is not found in PATH!
    pause
    exit /b 1
)

python main.py
pause
