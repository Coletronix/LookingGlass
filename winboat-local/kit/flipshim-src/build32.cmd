@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars32.bat" >nul
cd /d C:\hb\flipshim && mkdir x86 2>nul
cl /nologo /O2 /EHsc /MT /W3 /LD flipshim.cpp /Fe:x86\dxgi.dll /link dxguid.lib > build32.log 2>&1
echo exit=%ERRORLEVEL% >> build32.log
