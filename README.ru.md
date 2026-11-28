# OpenVPN Status Page

Веб-панель для мониторинга и управления OpenVPN-сервером: активные подключения, учёт
сертификатов EasyRSA, пользовательские CCD-файлы и пароли `auth-user-pass`. Чистый PHP без
фреймворков и Composer: статус читается из **management-интерфейса** OpenVPN по TCP, а всё, что
требует прав root, выполняется привилегированными скриптами через `sudo`.

[English version](README.md) · [**Русский**](README.ru.md)

## Содержание

- [Возможности](#возможности)
- [Как это работает](#как-это-работает)
- [Требования](#требования)
- [Быстрая установка](#быстрая-установка)
- [Ручная установка](#ручная-установка)
- [Конфигурация панели: `admin/config.php`](#конфигурация-панели-adminconfigphp)
- [`/etc/openvpn/server/cmd/config`](#etcopenvpnservercmdconfig)
- [Безопасность](#безопасность)
- [Работа с панелью](#работа-с-панелью)
- [Структура репозитория](#структура-репозитория)
- [Обновление](#обновление)
- [Диагностика](#диагностика)
- [Ограничения](#ограничения)
- [Лицензия](#лицензия)

## Возможности

- **Активные подключения** — берутся из management-интерфейса OpenVPN: реальный IP, virtual IP,
  трафик (стрелка вниз — принят, вверх — отправлен), время подключения, шифр и статус Active / BANNED.
- **Учёт сертификатов** — панель читает `index.txt` EasyRSA: срок действия и сколько дней осталось,
  статус ENABLED / BANNED / EXPIRED / REVOKED по каждому аккаунту. Отозванные строки скрыты по
  умолчанию (снимите галочку *Hide revoked*, чтобы их увидеть).
- **Действия по пользователям прямо в браузере** — выпуск сертификата, бан / разбан, перевыпуск
  (renew), отзыв (revoke), удаление CCD-файла, редактирование CCD во всплывающем окне.
- **Пароли `auth-user-pass`** — установка, смена и удаление пароля пользователя в passwd-файле
  сервера: `passwd_client.sh` пишет crypt-хеши, проверяет их `verify_client.sh`.
- **Клиентский конфиг .ovpn** — клик по имени пользователя в панели отдаёт файл из шаблона,
  блока `<cert>` и блока `<key>`; либо пользователи сами забирают свой конфиг на `/ccd/` под HTTP
  Basic Auth.
- **Несколько OpenVPN-серверов** в одной панели — по одной записи на сервер в `config.php`.
- **Публичная страница в корне сайта** — показывает IP, который сервер видит у посетителя, и его
  внешний IP: быстрая проверка «действительно ли мой трафик идёт через VPN». Без авторизации,
  интерфейс на русском.
- **Автообновление** — блок сервера перезагружается каждые 60 с, после ошибки каждые 10 с; сам
  статус из management-интерфейса кешируется 30 с на сервер, см. `REQUEST_INTERVAL` в
  `html/admin/consts.php`.
- Установка за **nginx, Apache или Caddy** скриптом `install.sh`.

## Как это работает

```text
browser ──HTTP──▶ веб-сервер (nginx | apache | caddy, HTTP Basic Auth)
                   ├─ /        публичная страница «ваш IP»   без авторизации
                   ├─ /admin/  UI панели + AJAX-эндпоинты    пароль администратора
                   └─ /ccd/    выдача .ovpn пользователем    пароль пользователя
                        │
              PHP-FPM ──┤
                        ├─ TCP──▶ management-интерфейс OpenVPN 127.0.0.1:3001   status, kill
                        └─ sudo─▶ /etc/openvpn/server/cmd/*.sh (root) ──▶ EasyRSA, CCD-файлы,
                                                                          user.passwd, systemctl
```

Своей базы пользователей у панели **нет**: аутентификация и сопоставление аккаунтов намеренно
переданы веб-серверу, см. раздел [Безопасность](#безопасность).

## Требования

- Раскладка Debian/Ubuntu, OpenVPN запущен как systemd-сервис `openvpn-server@<name>`
- OpenVPN с **защищённым паролем management-интерфейсом** на localhost
- Веб-сервер: nginx + PHP-FPM, Apache + mod_php или Caddy + PHP-FPM, с поддержкой Basic Auth
- PHP 7.4 или новее: нужна поддержка `session` и **не отключённый** `exec()` в том пуле PHP-FPM,
  который исполняет панель. Фреймворк, Composer и прочие расширения PHP не требуются
- `sudo` с командами, перечисленными в `addons/sudoers.d/openvpn-status`
- PKI EasyRSA: в каталоге RSA должны лежать скрипт `easyrsa` и `pki/index.txt` — это нужно для
  выпуска, перевыпуска и отзыва сертификатов и для колонки сроков действия
- `openssl`; `install.sh`, если найдёт, использует для хешей Basic Auth `htpasswd` из
  `apache2-utils`, а для Caddy нужен bcrypt из `caddy hash-password`

## Быстрая установка

```bash
git clone https://github.com/rajven/openvpn-status-page.git
cd openvpn-status-page
sudo ./install.sh --web nginx --server-name server1 --domain vpn.example.com
sudo systemctl restart openvpn-server@server1   # применит auth-user-pass-verify
```

Запускать нужно из клона: скрипт берёт каталоги `html/` и `addons/` рядом с собой.

`install.sh` делает следующее:

1. копирует код в вебрут, по умолчанию `/var/www/vpn`, и создаёт закрытый каталог `tmp/`;
2. генерирует `admin/config.php` с правами `640` и `admin/<name>.ovpn.template` из образцов;
3. кладёт `addons/cmd/*.sh` в `/etc/openvpn/server/cmd/` и генерирует там `cmd/config`;
4. создаёт пустой `user.passwd`, каталог `ccd/` и `ipp.txt`, если их нет;
5. устанавливает `/etc/sudoers.d/openvpn-status`, подставив вашего пользователя PHP-FPM, и
   проверяет результат через `visudo -cf`;
6. записывает конфиг сайта для выбранного веб-сервера, флаг `--web nginx|apache|caddy`, и создаёт
   `.htpasswd-admin` / `.htpasswd-ccd`;
7. дописывает в конфиг OpenVPN нужные директивы: `client-config-dir`, `username-as-common-name`,
   `script-security 2`, `auth-user-pass-verify`. Директивы добавляются в помеченный блок и не
   дублируются при повторном запуске;
8. перезагружает веб-сервер. OpenVPN перезапускается **только** с флагом `--restart-openvpn`.

Существующие файлы сохраняются в `/var/backups/openvpn-status-<timestamp>/`. Если `--admin-pass`
не задан и `.htpasswd-admin` ещё нет, пароль генерируется и печатается в конце вывода —
сохраните его.

> **Права доступа.** `install.sh` создаёт `admin/config.php` и `.htpasswd-admin` как `root:root`
> с правами `640`. PHP-FPM и worker веб-сервера работают не от root, поэтому без исправленной
> группы, например `chown root:www-data`, панель не сможет прочитать свой конфиг, а Basic Auth
> будет отклонять всех.

**Полезные флаги** — полный список даёт `./install.sh --help`:

| Флаг | Назначение |
| --- | --- |
| `--web nginx\|apache\|caddy` | веб-сервер; иначе автодетект по установленным бинарникам |
| `--server-name NAME` | имя OpenVPN-сервера: юнит `openvpn-server@NAME` и основа путей ccd, ipp, passwd |
| `--webroot DIR`, `--domain HOST` | корень сайта, по умолчанию `/var/www/vpn`, и `ServerName` |
| `--php-sock PATH`, `--php-user USER` | сокет PHP-FPM и пользователь, который вызывает `sudo`; по умолчанию `www-data`, с Caddy часто `caddy` |
| `--mgmt-port`, `--mgmt-host`, `--mgmt-password` | параметры management-интерфейса для `config.php`, по умолчанию `3001` и `127.0.0.1` |
| `--admin-user`, `--admin-pass` | учётная запись Basic Auth для `/admin` |
| `--openvpn-conf PATH`, `--pki-index PATH` | реальный конфиг сервера и `index.txt` EasyRSA, если они лежат не по умолчанию |
| `--owner-user`, `--owner-group` | владелец создаваемых ключей, CCD и passwd-файлов, по умолчанию `nobody:nogroup` |
| `--yes`, `--dry-run`, `--force` | без вопросов, только показать действия, перегенерировать конфиги |
| `--update` | обновление **только кода**: `config.php`, `cmd/config`, `.htpasswd*` и шаблоны не трогаются |
| `--root DIR`, `--no-services` | установка в префикс для теста; не трогать сервисы |

Повторный запуск установки без `--update` на уже настроенном хосте прервётся с подсказкой
использовать `--update`.

### Что install.sh НЕ делает

Management-интерфейс он не настраивает. Добавьте его в конфиг OpenVPN сами:

```text
# /etc/openvpn/server/server1.conf
management 127.0.0.1 3001 /etc/openvpn/server/mgmt-pass
```

```bash
printf '%s\n' 'a-strong-password' > /etc/openvpn/server/mgmt-pass
chmod 600 /etc/openvpn/server/mgmt-pass
```

Пароль должен совпадать со значением `password` в `admin/config.php`. `install.sh` генерирует
его через `openssl rand -hex 12` и кладёт в `config.php`, но сам файл с паролем не создаёт:
сделайте его вручную либо передайте `--mgmt-password` и запишите файл, чтобы они совпадали.
Слушать должен только localhost, никогда публичный адрес.

## Ручная установка

Если установщик использовать не хочется:

1. **Код.** Скопируйте `html/` в вебрут, например в `/var/www/vpn`. Файлы `*.sample` и
   `config.sample.php` не копируйте; сделайте рабочие версии:
   `cp html/admin/config.sample.php html/admin/config.php` и
   `cp html/admin/server1.ovpn.template.sample html/admin/<name>.ovpn.template`.
2. **Привилегированные скрипты.** `install -m 755 addons/cmd/*.sh /etc/openvpn/server/cmd/`,
   затем создайте `/etc/openvpn/server/cmd/config` из `addons/cmd/config.sample`: каждый скрипт
   подключает его через `source`, без этого файла не работает ничего, подробности в разделе
   [`/etc/openvpn/server/cmd/config`](#etcopenvpnservercmdconfig).
3. **Sudoers.** `install -m 0440 addons/sudoers.d/openvpn-status /etc/sudoers.d/` и проверка
   `visudo -cf /etc/sudoers.d/openvpn-status`. Файл называется **`openvpn-status`**, а не
   `www-data`.
4. **OpenVPN.** Добавьте `management` и директивы из `addons/openvpn/server1.conf`:
   `client-config-dir`, `username-as-common-name`, `script-security 2`,
   `auth-user-pass-verify /etc/openvpn/server/cmd/verify_client.sh via-file`. После этого
   перезапустите сервис.
5. **Веб-сервер.** За основу берите `addons/nginx/site.conf`, `addons/apache/site.conf` или
   `addons/caddy/Caddyfile`: разделы `/admin` и `/ccd` обязаны быть под Basic Auth, доступ к
   `tmp/` закрыт. Образец для nginx рассчитывает на `snippets/fastcgi-php.conf` из Debian, для
   Apache нужны `libapache2-mod-php` и `a2ensite vpn-status`, для Caddy хеши `basic_auth` обязаны
   быть bcrypt. Затем перезапустите OpenVPN и перечитайте конфиг веб-сервера.

## Конфигурация панели: `admin/config.php`

`config.php` возвращает массив серверов: по одной записи на каждый OpenVPN-сервер.

```php
'server1' => [
    'name'        => 'server1',      // экземпляр systemd: openvpn-server@server1
    'title'       => 'Server1',      // подпись в интерфейсе
    'config'      => '/etc/openvpn/server/server1.conf',
    'ccd'         => '/etc/openvpn/server/server1/ccd',
    'user_passwd' => '/etc/openvpn/server/server1/user.passwd',
    'port'        => '3001',         // порт management-интерфейса
    'host'        => '127.0.0.1',    // хост management-интерфейса
    'password'    => 'password',     // пароль management-интерфейса
    'cfg_template'=> 'server1.ovpn.template',
    'cert_index'  => '/etc/openvpn/server/server1/rsa/pki/index.txt',
    'ipp_file'    => '/etc/openvpn/server/server1/ipp.txt',
],
```

Оставьте значение пустым или закомментируйте строку, и всё, что от него зависит, отключается:

| Ключ | Если пусто |
| --- | --- |
| `cert_index` | нет сроков сертификатов, недоступны *Create User*, *Renew* и *Revoke*; вместо *Revoke* показывается *Remove CCD* |
| `user_passwd` | исчезают кнопки *Passwd* и *Del Passwd*, авторизация остаётся только по сертификатам |
| `host`, `port`, `password` | нет списка активных подключений, `openvpnManagementCommand()` не вызывается |

Замечания:

- `name` — это **имя сервиса в systemd**, а не имя файла: для `openvpn-server@server1` значение
  `server1`. Его же перезапускает *Revoke*.
- `cfg_template` считается относительно каталога `admin/`. В шаблоне лежат клиентские настройки и
  блоки `<ca>` и `<tls-crypt>`, панель дописывает `<cert>` и `<key>`. `auth-user-pass` в образце
  закомментирован: раскомментируйте, если сервер ждёт логин и пароль помимо сертификата.
- Путями управляет `cert_index`: каталог RSA находится на два уровня выше, поэтому держите
  стандартную раскладку `…/<rsa>/pki/index.txt`.
- Пути к скриптам в `html/admin/consts.php` захардкожены как `/etc/openvpn/server/cmd/`. Перенос
  каталога означает правку `consts.php` **и** sudoers-файла.
- Панель доступна по адресу `https://your-host/admin/`, загрузка конфигов пользователями —
  `https://your-host/ccd/`.

## `/etc/openvpn/server/cmd/config`

Его подключает через `source` каждый привилегированный скрипт:

```bash
owner_user=nobody
owner_group=nogroup

declare -A passwords
passwords["server1.conf"]="/etc/openvpn/server/server1/user.passwd"

# declare -A allow_unknown
# allow_unknown["server1.conf"]=1
```

- `owner_user` и `owner_group` — владелец создаваемых файлов: CCD-записей, `user.passwd`,
  выпущенных сертификатов и CRL. Для штатного Debian-юнита `openvpn-server@`, который сбрасывает
  права на `nobody:nogroup`, оставляйте значения по умолчанию.
- `passwords[...]` — ключом служит **имя конфиг-файла сервера без каталога**, то есть `server1.conf`:
  OpenVPN передаёт `$config` полным путём, а `verify_client.sh` перед поиском отрезает каталог.
  Значение обязано совпадать с `user_passwd` из `config.php`.
- `allow_unknown[...]` — значение `1` разрешает подключения пользователей, **которых нет** в
  passwd-файле; тем, кто в файле есть, правильный пароль по-прежнему обязателен. Пусто или `0` —
  рекомендованный режим fail-closed. Отсутствие либо нечитаемость passwd-файла остаются ошибкой
  в любом случае.

## Безопасность

- **`/admin`** — каждый аутентифицированный посетитель является полноценным администратором.
  Закрывайте раздел надёжным паролем и, в идеале, дополнительно ограничивайте доступ по сети
  управления.
- **`/ccd`** — этот раздел отдаёт **сертификат и закрытый ключ** пользователя. Либо вообще не
  кладите `html/ccd` в вебрут, либо закрывайте паролем. Имя пользователя Basic Auth обязано
  **совпадать с логином в VPN**: так панель понимает, чей конфиг собирать. `install.sh` создаёт
  пустой `.htpasswd-ccd`, то есть попасть туда нельзя никому; добавляйте по записи на
  пользователя: `sudo htpasswd /etc/nginx/.htpasswd-ccd <vpn-login>`. Для Apache файл лежит в
  `/etc/apache2/.htpasswd-ccd`, для Caddy нужна строка `basic_auth` на пользователя, хеши —
  через `caddy hash-password`.
- Отдавайте панель **только по HTTPS**: иначе закрытые ключи, пароль management-интерфейса и
  учётные данные администратора идут по сети открытым текстом.
- `config.php` не должен читаться через веб. В идущих в комплекте vhost-конфигах `*.php` из
  `/admin` проходят через защищённую локацию, но если пишете свой конфиг, явно запретите доступ
  к `config.php`: внутри пароль management-интерфейса.
- Management-интерфейс позволяет любому подключившемуся смотреть статус и выполнять `kill`.
  Держите его на `127.0.0.1`.
- **Revoke перезапускает сервис OpenVPN**, `systemctl restart openvpn-server@<name>`, чтобы
  вступил в силу новый CRL. Отключаются все активные клиенты.
- **Ban** дописывает `disable` в начало CCD-файла и сразу выполняет `kill` активного подключения
  через management-интерфейс, поэтому пользователь не сможет переподключиться до разбана. Нужен
  `client-config-dir`. Если после *Unban* файл опустел, он удаляется.
- `install.sh` создаёт в вебруте каталог `tmp/`, он нужен для временных файлов passwd. Идущие в
  комплекте конфиги отвечают на него 403 и отключают индексацию каталогов, сохраняйте это.

## Работа с панелью

На странице администратора для каждого сервера показаны таблица **Active Connections**,
**Configured Account List**, которую панель собирает из `index.txt` и passwd-файла, а назначенные
IP берутся из `ipp.txt`, и форма **Create User**.

| Элемент | Что делает |
| --- | --- |
| Клик по имени | скачать `server-<user>.ovpn`, то есть шаблон плюс cert и key |
| *Create User* | `easyrsa build-client-full <name> nopass`, дальше можно завести CCD и passwd-запись |
| *Ban* и *Unban* | `disable` в CCD-файле плюс кик живого сеанса |
| *Revoke* | `easyrsa revoke-issued`, `gen-crl` и рестарт сервиса. Необратимо |
| *Renew* | перевыпуск сертификата для существующего CN |
| *Remove CCD* | удалить CCD-файл пользователя; показывается, когда сертификаты не настроены |
| *Edit CCD* | всплывающий редактор пользовательского серверного конфига |
| *Passwd* и *Del Passwd* | записать или убрать запись `auth-user-pass`. Пароль передаётся по stdin и никогда через `argv` |

Валидация: имена, которые принимают эндпоинты действий, соответствуют
`^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$`, а для *Create User* дополнительно требуется 3–32 символа из
`[A-Za-z0-9_-]`. Пароль — от 8 до 128 символов без `:` и управляющих символов.

## Структура репозитория

```text
install.sh                               установщик и обновлятор, nginx | apache | caddy
html/index.php                           публичная страница «какой у меня IP»
html/admin/                              UI панели, AJAX-эндпоинты, config.sample.php, consts.php
html/admin/server1.ovpn.template.sample  образец клиентского .ovpn-шаблона, править и переименовать
html/ccd/index.php                       выдача .ovpn пользователем, под Basic Auth
html/js/sweetalert2.min.js               локальная резервная копия библиотеки для диалогов
addons/cmd/*.sh                          root-скрипты, вызываются через sudo
addons/cmd/config.sample                 образец /etc/openvpn/server/cmd/config
addons/sudoers.d/openvpn-status          белый список sudo, по умолчанию для пользователя www-data
addons/nginx/, addons/apache/, addons/caddy/ типовые конфиги сайта
addons/openvpn/server1.conf              директивы OpenVPN, которые ожидает панель
```

## Обновление

```bash
cd openvpn-status-page && git pull && sudo ./install.sh --update
```

Обновляется только код: `html/`, `addons/cmd/*.sh` и sudoers. `config.php`, `cmd/config`,
`.htpasswd*` и ваш шаблон остаются нетронутыми, поэтому после обновления сверьте `config.php` с
`html/admin/config.sample.php` — новые ключи появляются именно там.

## Диагностика

| Симптом | Причина и проверка |
| --- | --- |
| `Configuration file not found` | нет `admin/config.php`, либо его не может прочитать пользователь PHP-FPM |
| Отклоняется любой логин | не совпал ключ `passwords["…conf"]` в `cmd/config`, либо passwd-файл отсутствует или не читается; смотрите `journalctl -t verify_client.sh` |
| Пустой Active Connections | management-интерфейс не отвечает либо ошибочны `host`, `port`, `password`. `nc 127.0.0.1 3001` должен ответить `ENTER PASSWORD:` |
| Нет сроков сертификатов, *Create User* недоступен | пусто или неверно указан `cert_index`, см. `--pki-index`, либо в каталоге RSA нет `easyrsa` |
| Действия молча падают | выполните `sudo -n -u www-data /etc/openvpn/server/cmd/show_users.sh <passwd-file>`. Ошибка здесь означает, что пользователь в sudoers не совпадает с пользователем PHP-FPM, либо отключён `exec()` |
| PHP в `/admin` исполняется без запроса пароля на nginx | защищённые regex-локации обязаны быть объявлены **до** общей `location ~ \.php$`; держите порядок из `addons/nginx/site.conf` |
| `/ccd` постоянно требует авторизацию на Caddy | в `php_fastcgi` нужен `env REMOTE_USER {http.auth.user.id}`, иначе PHP не получает логин |
| Диалоги выглядят примитивно | страница грузит SweetAlert2 с CDN и при неудаче падает на нативный `confirm()`. На хосте без интернета будут нативные окна: локальная резервная копия `js/` указана относительно `/admin/` |

## Ограничения

- Предположения о серверной раскладке, такие как `/etc/openvpn/server/…` и `openvpn-server@…`,
  специфичны для Debian и Ubuntu и частично захардкожены в `html/admin/consts.php`.
- Поддерживаются только PKI в стиле EasyRSA, то есть `pki/index.txt` и `pki/issued/<CN>.crt`.
- Комментарии в коде и публичная страница на русском; интерфейс админки на английском.
- AJAX-запросы панели требуют заголовок `X-Requested-With` и CSRF-токен, встроенный в страницу.

## Лицензия

MIT, см. [LICENSE.txt](LICENSE.txt).
