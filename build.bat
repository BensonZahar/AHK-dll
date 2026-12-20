@echo off
rem Локальная сборка: «x64 Native Tools Command Prompt for VS»
cd Native
rc /nologo /fo ahk.res ahk.rc || exit /b 1
cl /nologo /utf-8 /LD /O2 /MT /W3 ahk.c ahk.res /Fe:AHK.dll /link /MACHINE:X64 ws2_32.lib
