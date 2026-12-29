# AHK-dll

Сборщик `AHK.dll` для HASSLE 2 (ПК). **Один файл**: сам грузится игрой, `version.dll` не нужен.

## Как работает
- **Загрузка.** Это прокси DirectSound. exe игры импортирует `DSOUND.dll` (ординалы 1, 3, 6, 8, 11, 12),
  поэтому файл в `Binaries\Win64` под именем `dsound.dll` загружается вместо системного; все 12 экспортов
  пересылаются настоящей `dsound.dll`. В репозитории он называется `AHK.dll`, на диск установщик кладёт его как `dsound.dll`.
- **UE4SS внутри** (ресурсы, `Native/ahk.rc`): `UE4SS.dll`, настройки, мод TestCar, UEHelpers.
  `UE4SS.dll` сжимается при сборке (`Native/pack.c`, LZMS из Windows) и распаковывается при первой раскладке на диск.
  Режим A (UE4SS нет): раскладывается в `Win64\AHK\` и грузится встроенный.
  Режим B (UE4SS уже стоит): второй не грузим, TestCar кладётся в его `Mods`.
- **Команды из меню АХК «Банда».** DLL слушает `127.0.0.1:17781..17790`. Меню шлёт `GET /tcar?c=<команда>`,
  команда проверяется по белому списку (`Native/cmd.h`) и дописывается в `%TEMP%\tcar_chat.txt`, откуда её читает TestCar.
  `GET /ping` отвечает `ahk`. Чат игры не используется.
- Лог: `%TEMP%\ahk_dll.log`.

## Сборка
Push в GitHub → Actions → `build-AHK-dll` → Artifacts → `AHK.dll`.
Готовый файл кладёте в `Hud.js/AHK konst/GANG AHK/AHK.dll` — оттуда его качает установщик.
Локально: `build.bat` в «x64 Native Tools Command Prompt for VS».

## Обновить TestCar
Правите `payload/Mods/TestCar/Scripts/main.lua`, push, берёте новую `AHK.dll` из Artifacts, перезакидываете в Hud.js.
