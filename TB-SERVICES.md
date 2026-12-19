# TBClient Modern R3 · пробная сборка для Windows

> Ветка 2.5.0 использует [отдельную инструкцию](README.md). Ниже описана исходная ветка main. Команды для прежней сборки и её канала публикации здесь не применяй.

Предыдущий этап — рабочее меню Modern R2 после fix-cancel.cmd. Нужна тестовая копия TBClient-Test-010. Запуск игры по-прежнему требует штатной авторизации. Закрой игру перед сборкой.

## Проверка без сервера

В Windows PowerShell 5.1 из корня проекта выполни

    git pull --ff-only
    .\services.cmd
    .\TBClient.cmd -Profile
    .\TBClient.cmd -LocalTrace

Профиль хранится отдельно для текущего пользователя Windows. Поле ника необязательное, допускает до 31 символа ASCII, включая пробел, квадратные скобки, | и ~. Для использования настроек игры введи дефис. Кириллицу можно оставить в настройках самой игры. TB ID строится из случайного ключа под защитой Windows DPAPI. Это псевдоним профиля, его нельзя использовать для выдачи прав, оплаты или банов. Сброс локального профиля и очереди выполняет .\TBClient.cmd -Forget. На сервере ранее доставленные события останутся до удаления по сроку хранения.

Для теста отмени быструю игру, затем войди с карточки, выйди с сервера, подключись через «Интернет» и закрой игру. Посмотри журнал

    Get-Content "$env:LOCALAPPDATA\TBClientProfile\local.tsv" -Encoding UTF8

Столбцы — время Unix, событие, адрес сервера, источник, карта и ник. Сравни IP и порт с карточкой. Для отмены ожидаются attempt и cancel или disconnected без joined. Для успешной игры ожидаются attempt, engine, joined и leave. Вход определяется по вызову движка и открытой многопользовательской карте после закрытия загрузки. Это клиентская оценка, сервер её не удостоверяет. При прямом подключении возможен unknown. При аварийном выходе leave может отсутствовать. Переход между серверами и реальный порядок обратных вызовов нужно проверить на Windows.

LocalTrace перезаписывает local.tsv и не передаёт его в сборщик. Остальные сетевые функции игры остаются активны. Для отмены патча после закрытия игры запусти .\services.cmd --undo. Для обычного запуска используй .\TBClient.cmd без параметров. Прямой запуск cstrike.exe пропускает новый лаунчер.

## Отдельный сборщик на Ubuntu 24.04

Для пилота используется Python 3.12 с SQLite из стандартной библиотеки. Он слушает только 127.0.0.1:8765. Не меняй контейнеры nDirect. Пример рассчитан на Nginx на хосте, который уже обслуживает HTTPS gc.top-boost.net. Если TLS завершается в контейнере, его loopback другой. Не открывай порт 8765 наружу.

Скопируй tbservice.py и test_service.py на небольшой VDS в отдельную папку. Из неё выполни

    python3 test_service.py
    sudo install -d -m 755 /opt/tbclient
    sudo install -m 644 tbservice.py /opt/tbclient/
    sudo useradd --system --home-dir /var/lib/tbclient --shell /usr/sbin/nologin tbclient

Создай /etc/systemd/system/tbclient.service со следующим содержимым

    [Unit]
    Description=TBClient event collector
    After=network.target

    [Service]
    User=tbclient
    StateDirectory=tbclient
    StateDirectoryMode=0700
    WorkingDirectory=/var/lib/tbclient
    ExecStart=/usr/bin/python3 /opt/tbclient/tbservice.py serve
    Restart=on-failure
    NoNewPrivileges=true
    ProtectSystem=strict
    ProtectHome=true
    PrivateTmp=true
    MemoryMax=96M
    CPUQuota=20%
    UMask=0077

    [Install]
    WantedBy=multi-user.target

Запусти и проверь

    sudo systemctl daemon-reload
    sudo systemctl enable --now tbclient
    sudo systemctl status tbclient

В секции http Nginx добавь ограничения

    limit_req_zone $binary_remote_addr zone=tb_ip:1m rate=2r/s;
    limit_req_zone $server_name zone=tb_all:1m rate=15r/s;

В действующем блоке server для gc.top-boost.net на 443 добавь только точный маршрут

    location = /tb/events {
        limit_except POST { deny all; }
        limit_req zone=tb_ip burst=10 nodelay;
        limit_req zone=tb_all burst=25 nodelay;
        limit_req_status 429;
        client_max_body_size 64k;
        access_log off;
        proxy_pass http://127.0.0.1:8765;
        proxy_set_header X-TB-Token $http_x_tb_token;
        proxy_set_header X-Forwarded-For "";
        proxy_set_header X-Real-IP "";
    }

После резервной копии конфигурации проверь sudo nginx -t и только при успехе выполни sudo systemctl reload nginx. POST без токена и с телом {} должен вернуть 400. Проверь ограничения журналов прокси и свободное место. Приём открыт для регистрации случайных ID, события могут быть подделаны отправителем. Это пилот, для массового запуска нужно замерить нагрузку и настроить квоту диска. История очищается примерно раз в час по сроку 30 дней. База и резервные копии должны оставаться закрытыми.

## Включение на тестовом ПК

После запуска HTTPS-маршрута и публикации уведомления о сборе данных выполни

    New-Item "$env:LOCALAPPDATA\TBClient-Test-010\tb-collector.enabled" -ItemType File
    .\TBClient.cmd -Profile
    .\TBClient.cmd

Разрешение добровольное. Для отзыва снова запусти -Profile и выбери No. Данные очереди находятся в локальном профиле в открытом виде, недоставленные пакеты повторяются при следующих запусках с согласием. Без файла включения передача отключена. UID считывается перед запуском из HKCU\Software\Valve\Half-Life\nextclient\global, параметр uid. При первом запуске он может ещё отсутствовать. В этом случае сверку проверь со второй сессии. Не отправляй ключи, полный журнал или базу в GitHub.

## История и сравнение с nDirect

На VDS открой оболочку пользователя сервиса и выбери TB ID из списка. Профили показаны как ID, последнее время Unix и число сессий.

    sudo -u tbclient -H bash
    cd /var/lib/tbclient
    python3 /opt/tbclient/tbservice.py profiles
    read -r -p 'TB ID ' PROFILE
    read -r -s -p 'Optional nDirect key ' NDIRECT_KEY
    echo
    NDIRECT_KEY="$NDIRECT_KEY" python3 /opt/tbclient/tbservice.py report "$PROFILE" "$(date -u +%F)"
    unset NDIRECT_KEY
    exit

Ключ вводится на сервере, для локальной истории нажми Enter. Дату можно заменить на YYYY-MM-DD в UTC. Второй раздел показывает только уже зарегистрированные nDirect подключения nextclient с указанным UID, без IP игрока. При одном общем UID выполняется один GET /api/v1/connects за день. Учитывай кеш 2 минуты за сегодня и час за прошлые дни, лимит 30 запросов в минуту. Сравни время, адрес, карту и is_connected. Строки двух систем выводятся отдельно, так как клиентский UID можно подменить. Пустой массив означает отсутствие совпадений в полученном ответе. Запись в штатную панель требует контракта приёма или SDK nDirect. Ключ чтения его не заменяет.

## Подписанные обновления GameUI

Только на доверенном ПК издателя после успешного теста запусти один раз

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Publish-TB.ps1 -Initialize -Revision 1

Приватный ключ остаётся в %LOCALAPPDATA%\TBClientPublisher\private.dpapi. Он привязан к пользователю Windows. Обеспечь защищённую резервную копию профиля издателя. Загружай только два файла из public-1 в https://top-boost.net/public/tbclient/ — сначала GameUI-1.bin, последним release.json. Сервер должен отдавать файлы по HTTPS без перенаправлений. Для манифеста отключи кеширование.

Для проверки в тестовой копии выполни

    Copy-Item "$env:LOCALAPPDATA\TBClientPublisher\tb-public.xml" "$env:LOCALAPPDATA\TBClient-Test-010\"
    .\TBClient.cmd -CheckOnly

CheckOnly устанавливает доступное обновление без запуска игры. Повторный вызов должен пропустить ту же ревизию. При обычном запуске недоступность обновлений или ошибка подписи оставляет установленный клиент. Перед заменой проверяются подпись RSA SHA-256, возрастание ревизии и SHA-256 файла. Резервная копия — cstrike\cl_dlls\GameUI.dll.previous. При проблеме закрой игру и скопируй её поверх GameUI.dll. Для общего отката подпиши предыдущий исправный модуль новой большей ревизией. Следующий выпуск создавай без -Initialize с -Revision 2 и далее по возрастанию.

В доверенный установщик включи TBClient.cmd и TBClient.ps1 из репозитория, tb-public.xml из папки издателя и tb-revision.txt с номером встроенной ревизии рядом с cstrike.exe. После настройки сбора добавь пустой tb-collector.enabled. Ярлык должен запускать TBClient.cmd -Game "путь к папке игры". Папка должна быть доступна игроку на запись без повышения прав. Не включай профиль, историю, закрытый ключ или ключ nDirect. Обновление не затрагивает cstrike.exe, настройки и другие DLL.
