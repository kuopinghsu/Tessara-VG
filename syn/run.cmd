@echo off
rem Synthesis and layout on Windows with nothing but Docker Desktop (Linux containers, the default).
rem Works in the command prompt and in PowerShell.  In WSL use run.sh.
rem
rem   run.cmd docker              build the image vg-pnr, once
rem   run.cmd selftest            a small unit through all tools
rem   run.cmd all                 everything.  The other targets and the variables are those of the Makefile:
rem   run.cmd pnr-top PERIOD=2.2
rem   run.cmd openram             make the SRAM macros of lib\ again (they are in the repository)
rem
rem DOCKER_OPTS   more options for "docker run", such as  --memory 12g --cpus 6 --name vg
setlocal
cd /d "%~dp0" || exit /b 1
for %%i in ("%CD%\..\rtl") do set "RTL=%%~fi"
if not defined DOCKER set "DOCKER=docker"
set RUN=%DOCKER% run --rm --init --network none %DOCKER_OPTS% -e HOME=/tmp -e USER=vg -v "%CD%:/syn" -v "%RTL%:/rtl:ro" -v "%CD%\ram:/ram:ro" -v "%CD%\scripts:/scripts:ro" -v "%CD%\build:/build" -v "%CD%\lib:/sram"

if "%~1"=="" goto help
if /i "%~1"=="docker" goto docker
if not exist build mkdir build
if not exist lib mkdir lib
if /i "%~1"=="openram" goto openram
%RUN% vg-pnr make %*
exit /b %ERRORLEVEL%

:docker
%DOCKER% build --target pnr -t vg-pnr docker
exit /b %ERRORLEVEL%

:openram
%DOCKER% build --target openram -t vg-openram docker || exit /b 1
%RUN% vg-openram sh -c "mkdir -p /build/openram; JOBS=3 OUT=/build/openram sh /ram/gen.sh" || exit /b 1
%RUN% vg-pnr make ram-views
exit /b %ERRORLEVEL%

:help
echo usage: run.cmd TARGET [VARIABLE=value ..]
echo   docker      build the image vg-pnr, once
echo   selftest    a small unit through all tools
echo   all         everything; the other targets are described in Makefile and README.md
echo   openram     make the SRAM macros of lib\ again
exit /b 0
