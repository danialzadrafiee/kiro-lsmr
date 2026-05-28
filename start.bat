@echo off
title LMSR Market — Local Dev

echo.
echo =============================================
echo   LMSR Prediction Market — Local Dev Setup
echo =============================================
echo.

:: Step 1 — install deps if needed
if not exist "node_modules" (
    echo [1/3] Installing dependencies...
    call npm install
    echo.
) else (
    echo [1/3] Dependencies already installed. OK
)

:: Step 2 — start Hardhat node in a new window
echo [2/3] Starting Hardhat local blockchain...
start "Hardhat Node" cmd /k "npx hardhat node"
timeout /t 3 /nobreak >nul

:: Step 3 — deploy contracts
echo [3/3] Deploying contracts...
call npm run deploy
echo.

:: Step 4 — start frontend server in a new window
echo Starting frontend server...
start "Frontend Server" cmd /k "npm run dev"
timeout /t 2 /nobreak >nul

:: Step 5 — open browser
echo Opening browser...
start http://localhost:3000

echo.
echo =============================================
echo   All done! 
echo   - Hardhat node:  http://localhost:8545
echo   - Frontend UI:   http://localhost:3000
echo =============================================
echo.
pause
