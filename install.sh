#!/bin/bash
# install.sh — инсталлятор/обновлятор openvpn-status-page.
#
# Режимы:
#   install (по умолчанию) — разложить код, сгенерировать конфиги, подключить сайт
#   --update               — обновить КОД (html + cmd-скрипты + sudoers),
#                            НЕ трогая config.php, cmd/config, .htpasswd, шаблоны
#
# Автоматизация: флаги --yes --web nginx|apache|caddy --server-name ... (см. --help).
# Тестирование/образы: --root DIR (все цели ставятся под DIR, сервисы не трогаются).
#
# Скрипт запускается из клона репозитория: он берёт html/ и addons/ рядом с собой.
# Обновление: git pull && sudo ./install.sh --update.

set -o errexit
set -o nounset
set -o pipefail

# ---------- вывод ----------
C_INFO='\033[0;36m'; C_OK='\033[0;32m'; C_WARN='\033[1;33m'; C_ERR='\033[0;31m'; C_OFF='\033[0m'
log()  { printf '%b\n' "${C_INFO}==>${C_OFF} $*"; }
ok()   { printf '%b\n' "${C_OK}  ✔${C_OFF} $*"; }
warn() { printf '%b\n' "${C_WARN}  !!${C_OFF} $*"; }
err()  { printf '%b\n' "${C_ERR}  ✘${C_OFF} $*" >&2; }
die()  { err "$*"; exit 1; }
dry()  { printf '%b\n' "${C_INFO} [dry]${C_OFF} $*"; }

# ---------- параметры (дефолты) ----------
ROOT=""                 # --root: префикс всех целей назначения
DRY_RUN=0; ASSUME_YES=0; UPDATE=0; FORCE=0; NO_SERVICES=0; RESTART_OPENVPN=0
WEB_SERVER=""           # nginx | apache | caddy; пусто = автодетект
OVCONF_SET=0; PKI_SET=0
SERVER_NAME="server1"
WEBROOT="/var/www/vpn"
DOMAIN="vpn.example.com"
PHP_SOCK="/run/php/php-fpm.sock"             # пусто = автодетект /run/php/php*-fpm*.sock
PHP_USER="www-data"     # пользователь, от которого php-fpm зовёт sudo
OWNER_USER="nobody"; OWNER_GROUP="nogroup"  # владелец passwd-файла (cmd/config)
MGMT_PORT="3001"; MGMT_HOST="127.0.0.1"; MGMT_PASSWORD=""
ADMIN_USER="admin"; ADMIN_PASS=""
PKI_INDEX=""            # пусто = $OPENVPN_DIR/$SERVER_NAME/rsa/pki/index.txt
OPENVPN_DIR="/etc/openvpn/server"
OPENVPN_CONF=""         # пусто = $OPENVPN_DIR/$SERVER_NAME.conf
CMD_DIR="/etc/openvpn/server/cmd"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TS="$(date +%Y%m%d-%H%M%S)"
NOW="$(date '+%F %T')"
BACKUP_ROOT=""

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    cat <<'FLAGS'

Флаги:
  --web SERVER          nginx | apache | caddy (иначе — автодетект по бинарям)
  --server-name NAME    имя сервера OpenVPN (дефолт server1); определяет
                        systemd-юнит openvpn-server@NAME, пути ccd/ipp/passwd
  --webroot DIR         корень сайта (дефолт /var/www/vpn)
  --domain HOST         ServerName/адрес сайта в конфиге веб-сервера
  --php-sock PATH       сокет php-fpm (дефолт: автодетект в /run/php)
  --php-user USER       кто зовёт sudo (дефолт www-data; с Caddy часто caddy)
  --owner-user/-group   владелец passwd-файла в cmd/config (дефолт nobody/nogroup)
  --mgmt-port/-host     management-интерфейс OpenVPN (дефолт 3001/127.0.0.1)
  --mgmt-password PW    пароль management (иначе: openssl rand -hex 12)
  --admin-user/-pass    учётка админа для HTTP Basic (/admin); пароль иначе
                        генерируется и печатается в конце
  --openvpn-conf PATH   серверный конфиг OpenVPN (иначе server/NAME.conf)
  --cmd-dir PATH        куда класть cmd-скрипты (дефолт /etc/openvpn/server/cmd —
                        путь захардкожен в consts.php и sudoers, менять не стоит)
  --pki-index PATH      index.txt EasyRSA (иначе server/NAME/rsa/pki/index.txt)
  --update              режим обновления: только код, конфиги не перезаписываются
  --force               перегенерировать конфигурационные файлы заново
  --dry-run             показать действия, ничего не менять
  --yes                 без вопросов (пароли генерируются и печатаются)
  --root DIR            ставить под DIR (chroot-образ), сервисы не перезапускаются
  --no-services         не дергать reload веб-сервера
  --restart-openvpn     перезапустить openvpn-server@NAME в конце (рвет сессии!)
FLAGS
}

# ---------- файловые примитивы ----------
rp() { # префикс --root к абсолютному пути
    printf '%s%s' "$ROOT" "$1"
}

run() { # dry-run-aware exec
    if [[ $DRY_RUN -eq 1 ]]; then dry "$*"; else "$@"; fi
}

write_file() { # $1=цель (с rp), содержимое на stdin. 2=mode (опц.)
    local t="$1" mode="${2:-}"
    if [[ $DRY_RUN -eq 1 ]]; then dry "write $t"; return 0; fi
    mkdir -p "$(dirname "$t")"
    [[ -e "$t" ]] && chmod u+w "$t"   # файл мог стоять 0440 (sudoers)
    cat > "$t"
    [[ -n "$mode" ]] && chmod "$mode" "$t"
    return 0
}

backup_file() { # $1=абсолютный путь БЕЗ префикса root
    local t; t="$(rp "$1")"
    [[ -e "$t" ]] || return 0
    if [[ -z "$BACKUP_ROOT" ]]; then
        BACKUP_ROOT="$(rp "/var/backups/openvpn-status-$TS")"
        if [[ $DRY_RUN -eq 1 ]]; then dry "backup dir $BACKUP_ROOT"; else mkdir -p "$BACKUP_ROOT"; fi
        log "Существующие файлы бэкапятся в $BACKUP_ROOT"
    fi
    local rel="${1#/}"
    if [[ $DRY_RUN -eq 1 ]]; then dry "backup $1"; return 0; fi
    mkdir -p "$(dirname "$BACKUP_ROOT/$rel")"
    cp -a "$t" "$BACKUP_ROOT/$rel"
}

# собственно файл на вебруте: имя внутри webroot (например admin/config.php)
webpath() { printf '%s/%s' "$WEBROOT" "$1"; }

# ---------- аргументы ----------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --web) WEB_SERVER="${2:?}"; shift 2 ;;
            --server-name) SERVER_NAME="${2:?}"; shift 2 ;;
            --webroot) WEBROOT="${2%/}"; shift 2 ;;
            --domain) DOMAIN="${2:?}"; shift 2 ;;
            --php-sock) PHP_SOCK="${2:?}"; shift 2 ;;
            --php-user) PHP_USER="${2:?}"; shift 2 ;;
            --owner-user) OWNER_USER="${2:?}"; shift 2 ;;
            --owner-group) OWNER_GROUP="${2:?}"; shift 2 ;;
            --mgmt-port) MGMT_PORT="${2:?}"; shift 2 ;;
            --mgmt-host) MGMT_HOST="${2:?}"; shift 2 ;;
            --mgmt-password) MGMT_PASSWORD="${2:?}"; shift 2 ;;
            --admin-user) ADMIN_USER="${2:?}"; shift 2 ;;
            --admin-pass) ADMIN_PASS="${2:?}"; shift 2 ;;
            --openvpn-conf) OPENVPN_CONF="${2:?}"; OVCONF_SET=1; shift 2 ;;
            --cmd-dir) CMD_DIR="${2%/}"; shift 2 ;;
            --pki-index) PKI_INDEX="${2:?}"; PKI_SET=1; shift 2 ;;
            --update) UPDATE=1; shift ;;
            --force) FORCE=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            --yes) ASSUME_YES=1; shift ;;
            --root) ROOT="${2%/}"; shift 2 ;;
            --no-services) NO_SERVICES=1; shift ;;
            --restart-openvpn) RESTART_OPENVPN=1; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "неизвестный аргумент: $1 (см. --help)" ;;
        esac
    done

    [[ "$SERVER_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "плохое имя сервера: '$SERVER_NAME'"
    [[ -z "$WEB_SERVER" || "$WEB_SERVER" =~ ^(nginx|apache|caddy)$ ]] || die "--web: nginx|apache|caddy"
    [[ "$MGMT_PORT" =~ ^[0-9]{1,5}$ ]] || die "плохой --mgmt-port"
}

# ---------- ввод с дефолтом (только на tty, только install) ----------
ask() { # $1=подсказка, $2=дефолт → stdout
    local a=""
    read -r -p "$1 [$2]: " a </dev/tty || a="$2"
    printf '%s' "${a:-$2}"
}

ask_secret() { # $1=подсказка → stdout (пусто = генерировать)
    local a=""
    read -r -s -p "$1 (Enter = сгенерировать): " a </dev/tty; printf '\n'
    printf '%s' "$a"
}

interactive_prompts() {
    [[ $ASSUME_YES -eq 1 || ! -t 0 || $UPDATE -eq 1 ]] && return 0
    log "Enter принимает значение по умолчанию"
    SERVER_NAME="$(ask "Имя сервера OpenVPN (юнит openvpn-server@NAME)" "$SERVER_NAME")"
    DOMAIN="$(ask "Домен/адрес панели" "$DOMAIN")"
    local a; a="$(ask_secret "Пароль админа /admin")"; [[ -n "$a" ]] && ADMIN_PASS="$a"
    [[ "$SERVER_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "плохое имя сервера: '$SERVER_NAME'"
}

compute_defaults() { # после промптов: пути от имени сервера
    [[ $OVCONF_SET -eq 0 ]] && OPENVPN_CONF="$OPENVPN_DIR/$SERVER_NAME.conf"
    [[ $PKI_SET -eq 0 ]] && PKI_INDEX="$OPENVPN_DIR/$SERVER_NAME/rsa/pki/index.txt"
    return 0
}

# ---------- префлайт ----------
preflight() {
    [[ -f "$REPO_DIR/html/index.php" && -f "$REPO_DIR/addons/cmd/verify_client.sh" ]] \
        || die "запустите из клона репозитория (рядом должны быть html/ и addons/)"
    if [[ $EUID -ne 0 && -z "$ROOT" ]]; then
        die "нужен root (sudo ./install.sh) либо --root DIR для теста"
    fi
    command -v openssl >/dev/null || die "не найден openssl (нужен для хешей и пароля mgmt)"
    command -v php >/dev/null || warn "php не найден в PATH — на сервере нужен php-cli/php-fpm"
    # веб-сервер
    if [[ -z "$WEB_SERVER" ]]; then
        if command -v nginx >/dev/null; then WEB_SERVER=nginx
        elif command -v apache2 >/dev/null; then WEB_SERVER=apache
        elif command -v caddy >/dev/null; then WEB_SERVER=caddy
        else die "веб-сервер не найден — укажите --web nginx|apache|caddy"
        fi
        log "веб-сервер определён: $WEB_SERVER"
    fi
    # php-fpm сокет
    if [[ -z "$PHP_SOCK" ]]; then
        local s=""
        s="$(ls "$(rp /run/php)"/php*-fpm*.sock 2>/dev/null | head -1 || true)"
        if [[ -n "$s" ]]; then PHP_SOCK="${s#"$ROOT"}"
        else PHP_SOCK="/run/php/php8.4-fpm.sock"
             warn "php-fpm сокет не найден — берём $PHP_SOCK по умолчанию (проверьте --php-sock)"
        fi
    fi
    if [[ "$DOMAIN" == "vpn.example.com" && -z "$ROOT" ]]; then
        warn "домен не задан — в конфиге веб-сервера останется vpn.example.com (--domain)"
    fi
    log "цели: webroot=$(rp "$WEBROOT") cmd=$(rp "$CMD_DIR") mode=$([[ $UPDATE -eq 1 ]] && echo update || echo install) web=$WEB_SERVER"
}

# ---------- генерация паролей/хешей ----------
gen_hash() { # apr1-хеш (совместим с nginx/apache/caddy basic auth)
    if command -v htpasswd >/dev/null; then
        htpasswd -nb "" "$1" | cut -d: -f2
    else
        openssl passwd -apr1 "$1"
    fi
}

# ---------- webroot ----------
install_webroot() {
    local dst; dst="$(rp "$WEBROOT")"
    log "код панели → $dst"
    local f rel
    while IFS= read -r -d '' f; do
        rel="${f#./}"
        if [[ -e "$dst/$rel" ]]; then backup_file "$(webpath "$rel")"; fi
        if [[ $DRY_RUN -eq 1 ]]; then dry "cp $f → $dst/$rel"; else
            mkdir -p "$dst/$(dirname "$rel")"
            cp -p "$REPO_DIR/html/$rel" "$dst/$rel"
        fi
    done < <(cd "$REPO_DIR/html" && find . -type f \
        ! -name '*.sample' ! -name 'config.sample.php' ! -name 'config.php' \
        ! -name '*.ovpn.template*' -print0 | sort -z)
    run chmod -R a+rX "$dst"
    # tmp для пароля (passwdClient пишет tempnam сюда; nginx/apache/caddy отдают 403)
    run mkdir -p "$(rp "$(webpath tmp)")"
    if [[ $EUID -eq 0 && -z "$ROOT" ]]; then
        run chown "$PHP_USER" "$(rp "$(webpath tmp)")"
    fi
    run chmod 700 "$(rp "$(webpath tmp)")"
}

gen_config_php() {
    local t; t="$(rp "$(webpath admin/config.php)")"
    if [[ -e "$t" && $FORCE -eq 0 ]]; then
        warn "config.php уже существует — пропускаю (перегенерация: --force)"
        return 0
    fi
    [[ -n "$MGMT_PASSWORD" ]] || MGMT_PASSWORD="$(openssl rand -hex 12)"
    backup_file "$(webpath admin/config.php)"
    log "генерирую $(webpath admin/config.php)"
    if [[ $DRY_RUN -eq 1 ]]; then dry "write $t"; return 0; fi
    {
        cat <<'PHPEOF'
<?php

// Сгенерировано install.sh (openvpn-status-page) @@NOW@@.
// При --update файл НЕ перезаписывается. Сверяйте новые ключи с config.sample.php.

return [
    '@@SERVER@@' => [
        'name' => '@@SERVER@@',
        'title' => '@@TITLE@@',
        'config' => '@@OVCONF@@',
        'ccd' => '@@CCD@@',
        // Passwd file for auth-user-pass (see verify_client.sh).
        // Must match passwords["@@SERVER@@.conf"] in @@CMD@@/config
        'user_passwd' => '@@PASSWD@@',
        'port' => '@@MGMT_PORT@@',
        'host' => '@@MGMT_HOST@@',
        'password' => '@@MGMT_PASSWORD@@',
        'cfg_template' => '@@SERVER@@.ovpn.template',
        'cert_index' => '@@PKI_INDEX@@',
        'ipp_file' => '@@IPP@@'
    ],
];
PHPEOF
    } | sed -e "s|@@NOW@@|$NOW|" \
            -e "s|@@SERVER@@|$SERVER_NAME|g" \
            -e "s|@@TITLE@@|$SERVER_NAME|g" \
            -e "s|@@OVCONF@@|$OPENVPN_CONF|g" \
            -e "s|@@CCD@@|$OPENVPN_DIR/$SERVER_NAME/ccd|g" \
            -e "s|@@PASSWD@@|$OPENVPN_DIR/$SERVER_NAME/user.passwd|g" \
            -e "s|@@MGMT_PORT@@|$MGMT_PORT|g" \
            -e "s|@@MGMT_HOST@@|$MGMT_HOST|g" \
            -e "s|@@MGMT_PASSWORD@@|$MGMT_PASSWORD|g" \
            -e "s|@@PKI_INDEX@@|$PKI_INDEX|g" \
            -e "s|@@IPP@@|$OPENVPN_DIR/$SERVER_NAME/ipp.txt|g" \
            -e "s|@@CMD@@|$CMD_DIR|g" \
        | write_file "$t" 640
    if command -v php >/dev/null; then
        php -l "$t" >/dev/null || die "config.php не проходит php -l"
        ok "config.php: php -l чисто"
    fi
}

install_template() {
    local src="$REPO_DIR/html/admin/server1.ovpn.template.sample"
    local t; t="$(rp "$(webpath "admin/$SERVER_NAME.ovpn.template")")"
    if [[ -e "$t" && $FORCE -eq 0 ]]; then warn "шаблон $SERVER_NAME.ovpn.template уже есть — пропускаю"; return 0; fi
    backup_file "$(webpath "admin/$SERVER_NAME.ovpn.template")"
    log "шаблон клиентского конфига → $t"
    run cp -p "$src" "$t"
    warn "в шаблоне auth-user-pass закомментирован — раскомментируйте, чтобы клиенты запрашивали логин/пароль"
}

# ---------- /etc/openvpn/server/cmd ----------
install_cmd_scripts() {
    local dst; dst="$(rp "$CMD_DIR")"
    log "cmd-скрипты → $dst"
    run mkdir -p "$dst"
    local f b
    for f in "$REPO_DIR"/addons/cmd/*.sh; do
        b="$(basename "$f")"
        [[ -e "$dst/$b" ]] && backup_file "$CMD_DIR/$b"
        run install -m 755 "$f" "$dst/$b"
    done
    if grep -q 'config_key##\*/' "$REPO_DIR/addons/cmd/verify_client.sh"; then
        ok "verify_client.sh содержит basename-нормализацию (патч 0004)"
    else
        warn "verify_client.sh без нормализации basename (патч 0004): ключ passwords[\$config] не совпадёт с абсолютным путём!"
    fi
}

gen_cmd_config() {
    local t; t="$(rp "$CMD_DIR/config")"
    if [[ -e "$t" && $FORCE -eq 0 ]]; then warn "cmd/config уже есть — пропускаю"; return 0; fi
    backup_file "$CMD_DIR/config"
    log "генерирую $CMD_DIR/config"
    if [[ $DRY_RUN -eq 1 ]]; then dry "write $t"; return 0; fi
    {
        cat <<'CMDEOF'
# Generated by install.sh (openvpn-status-page) @@NOW@@

owner_user=@@OWNER_USER@@
owner_group=@@OWNER_GROUP@@

# Passwd files for auth-user-pass verification (verify_client.sh).
# Key = basename of the server's config file (OpenVPN exports $config,
# the script strips the directory before lookup).
# Value = path to the passwd file; must match the panel's 'user_passwd'.
declare -A passwords

passwords["@@SERVER@@.conf"]="@@PASSWD@@"

# Per-server flag: accept users NOT present in the passwd file
# (see verify_client.sh header / config.sample). Users that ARE listed
# must still present the right password. Uncomment to enable;
# keep commented to reject unknown users (default, fail closed).
# declare -A allow_unknown
# allow_unknown["@@SERVER@@.conf"]=1
CMDEOF
    } | sed -e "s|@@NOW@@|$NOW|" \
            -e "s|@@OWNER_USER@@|$OWNER_USER|g" \
            -e "s|@@OWNER_GROUP@@|$OWNER_GROUP|g" \
            -e "s|@@SERVER@@|$SERVER_NAME|g" \
            -e "s|@@PASSWD@@|$OPENVPN_DIR/$SERVER_NAME/user.passwd|g" \
        | write_file "$t" 600
}

install_passwd_file() {
    local t; t="$(rp "$OPENVPN_DIR/$SERVER_NAME/user.passwd")"
    if [[ -e "$t" ]]; then ok "passwd-файл уже есть: $OPENVPN_DIR/$SERVER_NAME/user.passwd"; return 0; fi
    log "создаю пустой passwd-файл $OPENVPN_DIR/$SERVER_NAME/user.passwd"
    if [[ $DRY_RUN -eq 1 ]]; then dry "create $t (600)"; return 0; fi
    mkdir -p "$(dirname "$t")"
    touch "$t"; chmod 600 "$t"
    if [[ $EUID -eq 0 && -z "$ROOT" ]]; then
        chown "$OWNER_USER:$OWNER_GROUP" "$t"
    else
        warn "chown $OWNER_USER:$OWNER_GROUP выполнится при первом passwd_client.sh от root"
    fi
}

install_openvpn_dirs() {
    run mkdir -p "$(rp "$OPENVPN_DIR/$SERVER_NAME/ccd")"
    if [[ ! -e "$(rp "$OPENVPN_DIR/$SERVER_NAME/ipp.txt")" ]]; then
        log "создаю пустой $SERVER_NAME/ipp.txt (openvpn допишет сам)"
        run touch "$(rp "$OPENVPN_DIR/$SERVER_NAME/ipp.txt")"
    fi
    if [[ ! -f "$(rp "$PKI_INDEX")" ]]; then
        warn "EasyRSA index.txt не найден: $PKI_INDEX — панель не увидит сертификаты; поправьте --pki-index"
    fi
}

install_sudoers() {
    local src="$REPO_DIR/addons/sudoers.d/openvpn-status"
    local t; t="$(rp /etc/sudoers.d/openvpn-status)"
    backup_file /etc/sudoers.d/openvpn-status
    log "sudoers → /etc/sudoers.d/openvpn-status (пользователь $PHP_USER)"
    if [[ $DRY_RUN -eq 1 ]]; then dry "write $t"; return 0; fi
    { printf '# openvpn-status-page: sudo-доступ для php-fpm (%s)\n# Установлено install.sh %s\n' "$PHP_USER" "$NOW"
      sed "s|^www-data |$PHP_USER |" "$src"
    } | write_file "$t" 0440
    if command -v visudo >/dev/null; then
        visudo -cf "$t" >/dev/null || die "sudoers невалиден: visudo -cf $t"
        ok "sudoers валиден (visudo)"
    fi
}

# ---------- конфиг веб-сервера ----------
htpasswd_files() { # nginx: /etc/nginx/.htpasswd-*, apache: /etc/apache2/...
    local base="/etc/nginx"; [[ $WEB_SERVER == apache ]] && base="/etc/apache2"
    local admin_t; admin_t="$(rp "$base/.htpasswd-admin")"
    backup_file "$base/.htpasswd-admin"
    if [[ -z "$ADMIN_PASS" ]]; then
        if [[ -e "$admin_t" ]]; then warn ".htpasswd-admin уже есть — пароль админа не меняю"; else ADMIN_PASS="$(openssl rand -hex 8)"; GEN_ADMIN_PASS=1; fi
    fi
    if [[ -n "$ADMIN_PASS" && ( ! -e "$admin_t" || $FORCE -eq 1 ) ]]; then
        local h; h="$(gen_hash "$ADMIN_PASS")"
        log "генерирую $base/.htpasswd-admin ($ADMIN_USER)"
        printf '%s:%s\n' "$ADMIN_USER" "$h" | write_file "$admin_t" 0640
    fi
    local ccd_t; ccd_t="$(rp "$base/.htpasswd-ccd")"
    if [[ -e "$ccd_t" && $FORCE -eq 0 ]]; then ok ".htpasswd-ccd уже есть"; return 0; fi
    log "создаю пустой $base/.htpasswd-ccd"
    if [[ $DRY_RUN -eq 1 ]]; then
        dry "touch $ccd_t";
        else
        touch "$ccd_t"
        chmod 0640 "$ccd_t"
        if [[ $EUID -eq 0 && -z "$ROOT" ]]; then
            chown ${PHP_USER}:${PHP_USER} "$ccd_t"
        else
            warn "chown ${PHP_USER}:${PHP_USER} выполнится при первом обновлении от root"
        fi
        warn "в .htpasswd-ccd нет пользователей — добавьте VPN-пользователей:"
    fi
}

install_webconf_nginx() {
    local src="$REPO_DIR/addons/nginx/site.conf"
    local sb="$(rp /etc/nginx/sites-available)"; local sock_b; sock_b="$(basename "$PHP_SOCK")"
    if [[ -d "$sb" ]]; then
        local site="$sb/vpn-status.conf"
        backup_file /etc/nginx/sites-available/vpn-status.conf
        log "сайт nginx → /etc/nginx/sites-available/vpn-status.conf"
        sed -e "s|/var/www/vpn|$WEBROOT|g" \
            -e "s|vpn\.example\.com|$DOMAIN|g" \
            -e "s|php8\.4-fpm\.sock|$sock_b|g" -e "s|php8\.3-fpm\.sock|$sock_b|g" \
            "$src" | write_file "$site" 0644
        run ln -sfn ../sites-available/vpn-status.conf "$(rp /etc/nginx/sites-enabled/vpn-status.conf)"
    else
        backup_file /etc/nginx/conf.d/vpn-status.conf
        log "сайт nginx → /etc/nginx/conf.d/vpn-status.conf (sites-available нет)"
        sed -e "s|/var/www/vpn|$WEBROOT|g" \
            -e "s|vpn\.example\.com|$DOMAIN|g" \
            -e "s|php8\.4-fpm\.sock|$sock_b|g" -e "s|php8\.3-fpm\.sock|$sock_b|g" \
            "$src" | write_file "$(rp /etc/nginx/conf.d/vpn-status.conf)" 0644
    fi
    htpasswd_files
    if command -v nginx >/dev/null && [[ $DRY_RUN -eq 0 ]]; then
        nginx -t || die "nginx -t провалился"
        ok "nginx -t чисто"
    fi
}

install_webconf_apache() {
    local src="$REPO_DIR/addons/apache/site.conf"
    backup_file /etc/apache2/sites-available/vpn-status.conf
    log "сайт apache → /etc/apache2/sites-available/vpn-status.conf"
    sed -e "s|/var/www/vpn|$WEBROOT|g" \
        -e "s|vpn\.example\.com|$DOMAIN|g" \
        "$src" | write_file "$(rp /etc/apache2/sites-available/vpn-status.conf)" 0644
    htpasswd_files
    if command -v a2ensite >/dev/null; then
        run a2ensite vpn-status
    else
        warn "a2ensite не найден — включите сайт вручную (a2ensite vpn-status)"
    fi
    if command -v apache2ctl >/dev/null && [[ $DRY_RUN -eq 0 ]]; then
        apache2ctl configtest || die "apache2ctl configtest провалился"
        ok "apache configtest чисто"
    fi
}

install_webconf_caddy() {
    local src="$REPO_DIR/addons/caddy/Caddyfile"
    local sock_b; sock_b="$(basename "$PHP_SOCK")"
    local frag; frag="$(rp /etc/caddy/Caddyfile.d/vpn-status.conf)"
    backup_file /etc/caddy/Caddyfile.d/vpn-status.conf
    log "фрагмент caddy → /etc/caddy/Caddyfile.d/vpn-status.conf"
    if [[ $DRY_RUN -eq 1 ]]; then dry "write $frag"; else mkdir -p "$(dirname "$frag")"; fi
    # Caddy требует bcrypt: берём caddy hash-password, fallback — apr1 не годится для Caddy!
    local admin_hash="" ccd_hash=""
    if command -v caddy >/dev/null; then
        if [[ -n "$ADMIN_PASS" ]]; then admin_hash="$(caddy hash-password --plaintext "$ADMIN_PASS")" || die "caddy hash-password"
        else warn "для Caddy нужен пароль админа: --admin-pass"; fi
    else
        warn "caddy не найден — basic_auth блоки остались с плейсхолдерами; заполните хешами (caddy hash-password)"
    fi
    sed -e "s|/var/www/vpn|$WEBROOT|g" \
        -e "s|vpn\.example\.com|$DOMAIN|g" \
        -e "s|php8\.3-fpm\.sock|$sock_b|g" -e "s|php8\.4-fpm\.sock|$sock_b|g" \
        -e "s|<bcrypt-хеш>|${admin_hash:-<bcrypt-хеш>}|" \
        "$src" | write_file "$frag" 0644
    # импорт фрагментов в основной Caddyfile
    local cf; cf="$(rp /etc/caddy/Caddyfile)"
    if [[ -f "$cf" ]] && ! grep -q 'Caddyfile.d' "$cf"; then
        backup_file /etc/caddy/Caddyfile
        log "добавляю import Caddyfile.d в /etc/caddy/Caddyfile"
        if [[ $DRY_RUN -eq 0 ]]; then
            printf '\n# openvpn-status-page\nimport /etc/caddy/Caddyfile.d/*\n' >> "$cf"
        else dry "append import /etc/caddy/Caddyfile.d/* to $cf"
        fi
    elif [[ ! -f "$cf" ]]; then
        warn "/etc/caddy/Caddyfile не найден — фрагмент в Caddyfile.d/ сам не подключится"
        warn "добавьте в основной Caddyfile: import /etc/caddy/Caddyfile.d/*"
    fi
    if command -v caddy >/dev/null && [[ $DRY_RUN -eq 0 ]]; then
        caddy validate --config "$( [[ -f "$cf" ]] && printf '%s' "$cf" || printf '%s' "$frag" )" || die "caddy validate провалился"
        ok "caddy validate чисто"
    fi
}

install_webconf() {
    case "$WEB_SERVER" in
        nginx)  install_webconf_nginx  ;;
        apache) install_webconf_apache ;;
        caddy)  install_webconf_caddy  ;;
    esac
}

# ---------- конфиг OpenVPN ----------
install_openvpn_conf() {
    local t; t="$(rp "$OPENVPN_CONF")"
    if [[ ! -f "$t" ]]; then
        die "не найден серверный конфиг OpenVPN: $OPENVPN_CONF — укажите реальный через --openvpn-conf"
    fi
    local marker='# >>> openvpn-status-page install.sh'
    local appended=0
    append_dir() { # директива, проверка-regex (директива может быть без аргументов)
        if grep -qE "^$2([[:space:]]|$)" "$t"; then ok "$1 уже есть"; return 0; fi
        if [[ $DRY_RUN -eq 1 ]]; then dry "append '$1' to $OPENVPN_CONF"; appended=1; return 0; fi
        if [[ $appended -eq 0 ]]; then printf '\n%s\n' "$marker" >> "$t"; appended=1; fi
        printf '%s\n' "$1" >> "$t"
        ok "добавлено в $OPENVPN_CONF: $1"
    }
    append_dir "client-config-dir $SERVER_NAME/ccd"                       'client-config-dir'
    append_dir "username-as-common-name"                                  'username-as-common-name'
    append_dir "script-security 2"                                        'script-security'
    append_dir "auth-user-pass-verify $CMD_DIR/verify_client.sh via-file" 'auth-user-pass-verify'
}

# ---------- сервисы ----------
reload_services() {
    if [[ -n "$ROOT" || $NO_SERVICES -eq 1 ]]; then
        log "перезапуск сервисов пропущен (--root/--no-services)"
    else
        case "$WEB_SERVER" in
            nginx)  command -v systemctl >/dev/null && run systemctl reload nginx ;;
            apache) command -v systemctl >/dev/null && run systemctl reload apache2 ;;
            caddy)  command -v systemctl >/dev/null && run systemctl reload caddy ;;
        esac
    fi
    if [[ $RESTART_OPENVPN -eq 1 && -z "$ROOT" ]]; then
        warn "перезапускаю openvpn-server@$SERVER_NAME — активные сессии рвутся"
        run systemctl restart "openvpn-server@$SERVER_NAME"
    else
        warn "перезапустите OpenVPN, чтобы применился auth-user-pass-verify:"
        warn "  systemctl restart openvpn-server@$SERVER_NAME"
    fi
}

# ---------- установка ----------
install_all() {
    preflight
    if [[ -e "$(rp "$(webpath admin/config.php)")" && $FORCE -eq 0 ]]; then
        die "панель уже установлена (config.php есть) — для обновления: ./install.sh --update"
    fi
    install_webroot
    gen_config_php
    install_template
    install_cmd_scripts
    gen_cmd_config
    install_passwd_file
    install_openvpn_dirs
    install_sudoers
    install_webconf
    install_openvpn_conf
    reload_services
    summary
}

# ---------- обновление: только код, конфиги не трогаем ----------
update_all() {
    preflight
    if [[ ! -e "$(rp "$(webpath admin/config.php)")" ]]; then
        die "config.php не найден — сначала установите: ./install.sh"
    fi
    install_webroot          # find уже исключает config.php и *.ovpn.template*
    install_cmd_scripts      # *.sh обновляются; cmd/config не .sh — не тронут
    install_sudoers
    warn "обновлено: код html/, cmd/*.sh, sudoers. Не тронуты: config.php, cmd/config, .htpasswd, шаблоны"
    warn "сверьте config.php с html/admin/config.sample.php на предмет новых ключей"
    reload_services
    summary
}

summary() {
    printf '\n'
    log "Готово. Панель: http://$DOMAIN/admin/  Пользователи: http://$DOMAIN/ccd/"
    if [[ -n "${GEN_ADMIN_PASS:-}" ]]; then warn "пароль админа (сгенерирован, сохраните): $ADMIN_PASS"; fi
    if [[ -n "${MGMT_PASSWORD_GENERATED:-}" && -n "$MGMT_PASSWORD" && $FORCE -eq 1 ]]; then
        warn "пароль mgmt: $MGMT_PASSWORD (смотрите также webroot/admin/config.php)"
    fi
    warn "чек-лист: домен ($DOMAIN), auth-user-pass в шаблоне, пользователи .htpasswd-ccd, перезапуск OpenVPN"
}

parse_args "$@"
interactive_prompts
compute_defaults
if [[ $UPDATE -eq 1 ]]; then update_all; else install_all; fi
