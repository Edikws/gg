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

## Первая установка на ПК издателя

Используй полную распакованную папку gamefiles той версии 2.5.0, для которой подготовлена эта ветка. В ней должны быть cstrike.exe, игровые данные, cstrike\cl_dlls и ресурсы VGUI. Отдельного ZIP с модулями недостаточно. Лаунчер сохраняет штатный запуск cstrike.exe с параметрами -game cstrike и выбранным ником. Авторизация и сетевые настройки базового клиента остаются прежними.

Перед проверкой закрой игру и лаунчер. Выполни в папке TBClient-250 под своей учётной записью издателя с существующими ключами TBClientPublisher. Для автоматической установки сохрани исходный RAR в «Загрузки» Windows.

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Setup-TB250.ps1
~~~

Скрипт проверяет обычные пути к gamefiles, затем ищет исходный RAR по размеру и SHA-256 в «Загрузках», на рабочем столе, в C:\games и D:\mafiacs. Можно указать полный путь к файлу через -Archive. Распаковка идёт в новую папку %LOCALAPPDATA%\TB250-source. Для распаковки и второй копии оставь 1,8 ГиБ свободного места. Если RAR уже распакован, вместо автоматического поиска можно указать путь к gamefiles напрямую.

~~~powershell
git pull --ff-only
if ($LASTEXITCODE -eq 0) {
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Install-TB250.ps1 -Source 'C:\games\TB250-source\gamefiles'
}
~~~

1. Установщик сверяет SHA-256 исходных GameUI.dll, client_mini.dll и vgui2.dll. При несовпадении выбери чистую папку из архива. Не заменяй отдельные DLL в другой версии.
2. Скрипт собирает out-250\TBClient.exe, подписывает новую GameUI.dll и проверяет пакет через код собранного лаунчера. Ревизия 1 создаётся в %LOCALAPPDATA%\TBClientPublisher\250\pack-1. При повторном запуске скрипт проверяет существующую подпись и сверяет пакет со сборкой. После пересборки DLL укажи свободную ревизию через -Revision.
3. Новая папка %LOCALAPPDATA%\TBClient-Test-250 получает копию игры, меню Modern R3.2, фон порта, текстуры карточек, тему Top Boost, открытый ключ, номер ревизии и метку канала. Если конечная папка уже занята, установка останавливается. После прерванной операции путь к временной копии tb250-… виден в выводе. Исходная папка остаётся на месте.
4. Открой **TBClient 2.5 - Play** на рабочем столе. Ярлык ссылается на out-250\TBClient.exe, поэтому сохрани папку проекта. Восстановить только ярлык можно командой `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Build-TBLauncher.ps1 -ShortcutOnly`.

На этой ветке проверяй подключения только на собственном доверенном сервере. В [заметках разработчиков к 2.5.2](https://github.com/CS-NextClient/NextClient/releases/tag/2.5.2) указана исправленная проблема с защитой от запрещённых серверных команд в 2.5.0. Порт меню её не исправляет. Для тестов используй отдельный каталог вне Steam.

## Статистика

При первом запуске ник можно оставить пустым. Нажми **Сохранить и играть**, чтобы начать игру. Кнопка **Пропустить** запускает игру без сохранения настроек и без передачи событий TBClient. При следующем запуске выбор появится снова. Передача событий и статус онлайн изначально выключены. После включения статистики появится отдельная галочка для статуса онлайн. Чтобы изменить выбор, закрой игру и вызови `.\TBClient.cmd -Profile`. Опция касается событий TBClient. У самой сборки NextClient могут быть собственные настройки.

Лаунчер сохраняет общий TB ID. У этой ветки своя очередь событий и настройки в %LOCALAPPDATA%\TBClientProfile\250. В [nDirect → TBClient](https://gc.top-boost.net/admin/tbclient) открой «Общая статистика», выбери «Сегодня» и нажми на ник. Для проверки достаточно одного подключения, выхода и закрытия игры. Найди свой сервер, источник и первые 16 символов SHA-256 новой GameUI. В «Сборках» можно назначить этому хешу локальное название. Подробности о привязке по UID и обработке неоднозначных совпадений есть в [TB-NDIRECT.md](TB-NDIRECT.md).

## Подписанные обновления 2.5.0

Адрес канала — https://gc.top-boost.net/tb/releases-250/release.json. Отдельный идентификатор TBClient-Windows-250-v1 входит в подписанный манифест. Обновляется только cstrike/cl_dlls/GameUI.dll. Для самого лаунчера и рисунков нужна отдельная поставка. При отсутствии манифеста обычный запуск использует установленное меню. Строгая проверка с --check при HTTP 404 возвращает код 3.

Штатная вкладка публикации «Сборки» продолжает управлять предыдущим каналом. Пакеты этой ветки публикуются отдельной командой на VDS. Ключи издателя остаются на Windows. Не копируй всю папку TBClientPublisher. Создание локального пакета ничего не публикует.

Для следующего выпуска после сборки меню выбери свободный номер, например 2.

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Prepare-TBPack.ps1 -Revision 2 -Notes 'TBClient 2.5.0 Modern'
if ($LASTEXITCODE -eq 0) { powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Test-TBLauncher.ps1 -LocalOnly -Revision 2 }
~~~

Для **первой ревизии** после локального теста скопируй на свой сервер только скрипт и подписанный пакет в отдельный закрытый каталог. Замени server.example на адрес VDS.

~~~powershell
$server='root@server.example'
ssh $server 'mkdir -m 700 -p /root/tb250'
if ($LASTEXITCODE -eq 0) { scp -r .\tb250-publish.py "$env:LOCALAPPDATA\TBClientPublisher\250\pack-1" "${server}:/root/tb250/" }
~~~

На VDS проверь пакет. Проверка читает путь к приложению, отпечаток открытого ключа из журнала установленного модуля TBClient и файлы пакета. Она не меняет сайт.

~~~bash
cd /root/tb250
python3 -I tb250-publish.py --check /root/tb250/pack-1
~~~

Только если принято решение о публичной раздаче, команда `python3 -I tb250-publish.py --publish /root/tb250/pack-1` выложит DLL и подписанный манифест по HTTPS. Для возврата старой DLL подпиши её под новым большим номером. После публикации проверь загрузку и повторное применение в отдельной временной папке.

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Test-TBLauncher.ps1 -Revision 1
~~~

## Проверки исходников

В Linux с Python 3.12, OpenSSL, g++ 14 и Node.js 18+ запусти

~~~bash
python3 -I -B test_menu250.py -v
python3 -I -B test_tb250_publish.py -v
python3 -B -m unittest test_tb_unified
~~~

Для отдельной проверки включаемого модуля Inno Setup 6 в Windows есть Test-TBInstaller.ps1 с параметром -IsccPath. Тестовый установщик содержит только лаунчер, открытый ключ и две метки. Для полного дистрибутива потребуется собственный установщик, проверяющий базу 2.5.0 перед включением TBPack.iss.
