@echo off
rem Локальная сборка: «x64 Native Tools Command Prompt for VS»
cd Native
cl /nologo /utf-8 /O2 /MT /W3 pack.c /Fe:pack.exe /link cabinet.lib || exit /b 1
pack.exe ..\payload\ue4ss\UE4SS.dll ue4ss.lzms || exit /b 1
rc /nologo /fo ahk.res ahk.rc || exit /b 1
cl /nologo /utf-8 /LD /O2 /MT /W3 ahk.c ahk.res /Fe:AHK.dll /link /MACHINE:X64 ws2_32.lib cabinet.lib
