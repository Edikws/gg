# TBClient · NextClient 2.5.0 · Modern R3.2

Тестовая ветка `tbclient-2.5.0`. Используй отдельную папку проекта. Здесь не нужны скрипты от 2.6.0 из main.

## Сборка GameUI

В Windows PowerShell 5.1 на ПК с Visual Studio 2022, C++ Win32, Windows SDK, CMake 3.21+, Git и Git LFS выполни

```powershell
cd "$env:USERPROFILE\Desktop"
git clone --single-branch -b tbclient-2.5.0 https://github.com/Edikws/gg.git TBClient-250
if ($LASTEXITCODE -eq 0) { cd .\TBClient-250; .\build.cmd }
```

`build.cmd` получает [исходники 2.5.0](https://github.com/CS-NextClient/NextClient/tree/e040cc6fcfe46a78b105103d8193bcfbb092d4de), сверяет коммит, применяет `modern-250.patch` и собирает цель `gameui` с её зависимостями. Сборка ничего не устанавливает в игру. Результат находится в `upstream-250\out\bin\Release\cstrike\cl_dlls\GameUI.dll`. При повторном запуске скрипт проверяет, что патч применён. При изменении самого патча сохрани все правки в upstream-250, переименуй эту папку и повтори сборку.
