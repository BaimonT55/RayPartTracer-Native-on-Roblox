@echo off
where py >nul 2>nul
if errorlevel 1 goto usepython
py -3 "%~dp0prep\quixel_drop.py" %*
goto done
:usepython
python "%~dp0prep\quixel_drop.py" %*
:done
echo.
pause
