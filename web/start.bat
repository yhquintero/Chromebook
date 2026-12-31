@echo off
cd /d "%~dp0"
set PORT=8443
if exist "D:\Proyectos\Github\Chromebook\web\.vent\Scripts\python.exe" (
    "D:\Proyectos\Github\Chromebook\web\.vent\Scripts\python.exe" server.py
) else (
    py -3.12 server.py
)
pause
