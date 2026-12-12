@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
cd /d C:\hb\flipshim
cl /nologo /O2 /EHsc /MT /W3 /LD flipshim.cpp /Fe:dxgi.dll /link dxguid.lib > build.log 2>&1
echo exit=%ERRORLEVEL% >> build.log
