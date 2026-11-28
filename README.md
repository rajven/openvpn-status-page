# OpenVPN Status Page

A lightweight web panel for monitoring and managing an OpenVPN server: live client list,
EasyRSA certificate bookkeeping, per-user CCD files and `auth-user-pass` passwords. Plain PHP
on top — no framework, no Composer — talking to the OpenVPN **management interface** over TCP
for status and to a set of hardened **root shell scripts** through `sudo` for everything that
needs privilege.

[**English**](README.md) · [Русская версия](README.ru.md)

## Contents

- [Features](#features)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Quick install](#quick-install)
- [Manual install](#manual-install)
- [Panel configuration: `admin/config.php`](#panel-configuration-adminconfigphp)
- [`/etc/openvpn/server/cmd/config`](#etcopenvpnservercmdconfig)
- [Security checklist](#security-checklist)
- [Using the panel](#using-the-panel)
- [Repository layout](#repository-layout)
- [Updating](#updating)
- [Troubleshooting](#troubleshooting)
- [Things to know](#things-to-know)
- [License](#license)

## Features

- **Live connections** — read from the OpenVPN management interface: real IP, virtual IP,
  traffic (↓ received / ↑ sent), connection time, cipher, and an Active / BANNED badge.
- **Certificate tracking** — parses the EasyRSA `index.txt`: expiry date and days left
  (colour-coded), status ENABLED / BANNED / EXPIRED / REVOKED per account. Revoked rows are
  collapsed by default (tick *Hide revoked* to show them).
- **Per-user actions in the browser** — create a client certificate, ban / unban, renew,
  revoke, delete the CCD file, edit the CCD file in a popup editor.
- **`auth-user-pass` passwords** — set / change / delete a user's password in the server's
  passwd file (`passwd_client.sh` writes crypt hashes, `verify_client.sh` checks them).
- **Client config (.ovpn)** — click a username in the panel to download
  `template + <cert> + <key>`, or let users pull their own config from `/ccd/` behind HTTP
  Basic Auth.
- **Multiple OpenVPN servers** in one panel — one entry per server in `config.php`.
- **Public page at the site root** — shows the IP address the server sees for the visitor
  plus the visitor's public IP (a quick "is my traffic really going through the VPN" check).
  No authentication, Russian-language UI.
- **Automatic refresh** — each server block reloads every 60 s (every 10 s after an error);
  the management-interface status itself is cached for 30 s per server
  (`REQUEST_INTERVAL` in `html/admin/consts.php`).
- Installs behind **nginx, Apache or Caddy** via `install.sh`.

## How it works

```text
browser ──HTTP──▶ web server (nginx | apache | caddy, HTTP Basic Auth)
                   ├─ /        public "your IP" page        (no auth)
                   ├─ /admin/  panel UI + AJAX endpoints     (admin password required)
                   └─ /ccd/    user self-service .ovpn pull  (per-user password required)
                        │
              PHP-FPM ──┤
                        ├─ TCP──▶ OpenVPN management interface 127.0.0.1:3001  (status, kill)
                        └─ sudo─▶ /etc/openvpn/server/cmd/*.sh (root) ──▶ EasyRSA, CCD files,
                                                                          user.passwd, systemctl
```

The panel has **no user database of its own** — authentication and account mapping are
deliberately delegated to the web server (see [Security checklist](#security-checklist)).

## Requirements

- Debian/Ubuntu layout, OpenVPN run as a systemd service `openvpn-server@<name>`
- OpenVPN with a **password-protected management interface** on localhost
- A web server: nginx + PHP-FPM, Apache + mod_php, or Caddy + PHP-FPM — with Basic Auth support
- PHP 7.4 or newer, with `session` support and `exec()` **not** disabled for the pool that runs
  the panel (no framework, no Composer, no other PHP extensions required)
- `sudo`, with the commands whitelisted in `addons/sudoers.d/openvpn-status`
- An EasyRSA PKI: the RSA directory must contain the `easyrsa` script and `pki/index.txt`
  (needed for certificate creation / renewal / revocation and the expiry column)
- `openssl` (`install.sh` also uses `htpasswd` from `apache2-utils` when it is available to
  generate Basic Auth hashes; Caddy needs `caddy hash-password` for bcrypt)

## Quick install

```bash
git clone https://github.com/rajven/openvpn-status-page.git
cd openvpn-status-page
sudo ./install.sh --web nginx --server-name server1 --domain vpn.example.com
sudo systemctl restart openvpn-server@server1   # applies the auth-user-pass-verify directive
```

Run it from inside the clone — it copies `html/` and `addons/` from next to itself.

`install.sh` will:

1. copy the code to the webroot (default `/var/www/vpn`) and create the protected `tmp/` dir;
2. generate `admin/config.php` (mode `640`) and `admin/<name>.ovpn.template` from the samples;
3. install `addons/cmd/*.sh` into `/etc/openvpn/server/cmd/` and generate `cmd/config` there;
4. create the (empty) `user.passwd` file, the `ccd/` directory and `ipp.txt` if missing;
5. install `/etc/sudoers.d/openvpn-status`, rewritten for your PHP-FPM user, and validate it
   with `visudo -cf`;
6. write the site config for the detected web server (`--web nginx|apache|caddy`) and create
   `.htpasswd-admin` / `.htpasswd-ccd`;
7. append the directives the panel needs to the server config — `client-config-dir`,
   `username-as-common-name`, `script-security 2`, `auth-user-pass-verify` (marked block,
   idempotent);
8. reload the web server — the OpenVPN service is **not** restarted unless `--restart-openvpn`.

Re-running a plain install on a host that already has `config.php` stops with a hint to use
`--update` instead.

Existing files are backed up to `/var/backups/openvpn-status-<timestamp>/`. If `--admin-pass`
is omitted and no `.htpasswd-admin` exists, a password is generated and printed at the end —
save it.

> **Permissions note.** `install.sh` creates `admin/config.php` and `.htpasswd-admin` as
> `root:root` mode `640`. PHP-FPM and the web-server worker do not run as root, so unless you
> fix the group (`chgrp www-data …` / `chown root:www-data …`) the panel cannot read its config
> and Basic Auth will reject everyone.

**Useful flags** (`./install.sh --help` for all of them):

| Flag | Purpose |
| --- | --- |
| `--web nginx\|apache\|caddy` | web server; otherwise auto-detected from the installed binaries |
| `--server-name NAME` | OpenVPN server name — the `openvpn-server@NAME` unit, and the basis for ccd / ipp / passwd paths |
| `--webroot DIR`, `--domain HOST` | site root (default `/var/www/vpn`) and `ServerName` |
| `--php-sock PATH`, `--php-user USER` | PHP-FPM socket; the user that calls `sudo` (default `www-data`, often `caddy` with Caddy) |
| `--mgmt-port`, `--mgmt-host`, `--mgmt-password` | management interface values written into `config.php` (default `3001` / `127.0.0.1`) |
| `--admin-user`, `--admin-pass` | Basic Auth account for `/admin` |
| `--openvpn-conf PATH`, `--pki-index PATH` | real server config and EasyRSA `index.txt` if they are not at the default locations |
| `--owner-user`, `--owner-group` | owner of generated key / CCD / passwd files (default `nobody:nogroup`) |
| `--yes`, `--dry-run`, `--force` | non-interactive, preview only, regenerate existing configs |
| `--update` | update **code only** — leaves `config.php`, `cmd/config`, `.htpasswd*` and templates alone |
| `--root DIR`, `--no-services` | install into a prefix for testing; skip service reloads |

### What install.sh does *not* do

It does not create the management interface. Add it to the OpenVPN server config yourself:

```text
# /etc/openvpn/server/server1.conf
management 127.0.0.1 3001 /etc/openvpn/server/mgmt-pass
```

```bash
printf '%s\n' 'a-strong-password' > /etc/openvpn/server/mgmt-pass
chmod 600 /etc/openvpn/server/mgmt-pass
```

The password must be the same as `password` in `admin/config.php` (`install.sh` generates one
with `openssl rand -hex 12` and puts it into `config.php`, but it does not write this file —
create it yourself, or pass `--mgmt-password` and write the file to match). Bind the interface
to localhost, never to a public address.

## Manual install

If you prefer not to run the installer:

1. **Code.** Copy `html/` into the webroot (`/var/www/vpn`). Do not copy
   `*.sample` / `config.sample.php`; create the real ones:
   `cp html/admin/config.sample.php html/admin/config.php` and
   `cp html/admin/server1.ovpn.template.sample html/admin/<name>.ovpn.template`.
2. **Helper scripts.** `install -m 755 addons/cmd/*.sh /etc/openvpn/server/cmd/`, then create
   `/etc/openvpn/server/cmd/config` from `addons/cmd/config.sample` — every script
   `source`s it, nothing works without it ([details](#etcopenvpnservercmdconfig)).
3. **Sudoers.** `install -m 0440 addons/sudoers.d/openvpn-status /etc/sudoers.d/` and check it
   with `visudo -cf /etc/sudoers.d/openvpn-status`. Note the file is called
   **`openvpn-status`**, not `www-data`.
4. **OpenVPN.** Add `management`, plus the directives from `addons/openvpn/server1.conf`
   (`client-config-dir`, `username-as-common-name`, `script-security 2`,
   `auth-user-pass-verify /etc/openvpn/server/cmd/verify_client.sh via-file`), then restart
   the service.
5. **Web server.** Use `addons/nginx/site.conf`, `addons/apache/site.conf` or
   `addons/caddy/Caddyfile` as the starting point: `/admin` and `/ccd` must both be behind
   Basic Auth and `tmp/` must be denied. With nginx the sample relies on Debian's
   `snippets/fastcgi-php.conf`; with Apache install `libapache2-mod-php` (the vhost maps
   `.php` through it) and enable the site with `a2ensite vpn-status`; with Caddy the
   `basic_auth` hashes must be bcrypt. Then restart OpenVPN and reload the web server.

## Panel configuration: `admin/config.php`

`config.php` returns an array of servers; add one entry per OpenVPN server.

```php
'server1' => [
    'name'        => 'server1',      // systemd instance: openvpn-server@server1
    'title'       => 'Server1',      // label in the UI
    'config'      => '/etc/openvpn/server/server1.conf',
    'ccd'         => '/etc/openvpn/server/server1/ccd',
    'user_passwd' => '/etc/openvpn/server/server1/user.passwd',
    'port'        => '3001',         // management interface port
    'host'        => '127.0.0.1',    // management interface host
    'password'    => 'password',     // management interface password
    'cfg_template'=> 'server1.ovpn.template',
    'cert_index'  => '/etc/openvpn/server/server1/rsa/pki/index.txt',
    'ipp_file'    => '/etc/openvpn/server/server1/ipp.txt',
],
```

Leave a value empty (or comment the line out) to disable everything that needs it:

| Key | Empty ⇒ |
| --- | --- |
| `cert_index` | no certificate dates, no *Create User* / *Renew* / *Revoke*; *Remove CCD* is offered instead of *Revoke* |
| `user_passwd` | *Passwd* / *Del Passwd* buttons disappear (auth then relies on certificates only) |
| `host` / `port` / `password` | no live connection list — `openvpnManagementCommand()` is skipped |

Notes:

- `name` is the **systemd service name**, not the file name: for
  `openvpn-server@server1` use `server1`. It is also what *Revoke* restarts.
- `cfg_template` is resolved relative to the `admin/` directory. The template holds the
  client defaults and the `<ca>` / `<tls-crypt>` blocks; the panel appends `<cert>` and `<key>`.
  `auth-user-pass` is commented out in the sample — uncomment it if the server expects
  username/password in addition to the certificate.
- Paths are derived from `cert_index`: the RSA directory is two levels up, so keep the
  standard `…/<rsa>/pki/index.txt` layout.
- The script paths in `html/admin/consts.php` are hardcoded to `/etc/openvpn/server/cmd/`.
  Moving that directory means editing `consts.php` *and* the sudoers file.
- The site root is served from `<webroot>/admin/…`, i.e. the panel lives at
  `https://your-host/admin/` and user downloads at `https://your-host/ccd/`.

## `/etc/openvpn/server/cmd/config`

Sourced by every privileged script:

```bash
owner_user=nobody
owner_group=nogroup

declare -A passwords
passwords["server1.conf"]="/etc/openvpn/server/server1/user.passwd"

# declare -A allow_unknown
# allow_unknown["server1.conf"]=1
```

- `owner_user` / `owner_group` — owner of the files the scripts create (CCD entries,
  `user.passwd`, issued certs / CRL). Keep it as it is for the stock Debian
  `openvpn-server@` unit, which drops privileges to `nobody:nogroup`.
- `passwords[...]` — key is the **basename** of the server config (`server1.conf`), because
  OpenVPN exports `$config` as a full path and `verify_client.sh` strips the directory before
  the lookup. The value must be the same file as `user_passwd` in `config.php`.
- `allow_unknown[...]` — set to `1` to accept logins that are **not** in the passwd file
  (users that *are* listed still have to present the right password). Unset / `0` is the
  recommended fail-closed default. A missing or unreadable passwd file is always an error.

## Security checklist

- **`/admin`** — every authenticated visitor is a full administrator. Protect the location
  with a strong password, ideally restrict it to your management network as well.
- **`/ccd`** — this endpoint returns the user's **certificate and private key**. Either do not
  deploy `html/ccd` at all, or password-protect it. The Basic Auth **username must be equal to
  the VPN login**: that is how the panel knows whose config to build. `install.sh` creates an
  empty `.htpasswd-ccd` (safe default: nobody can get in), then add one entry per user:
  `sudo htpasswd /etc/nginx/.htpasswd-ccd <vpn-login>` (Apache: `/etc/apache2/.htpasswd-ccd`;
  Caddy: a `basic_auth` line per user, hashes via `caddy hash-password`).
- Serve the panel over **HTTPS** only — otherwise client keys, the management password and the
  admin credential cross the network in cleartext.
- Keep `config.php` unreadable from the web: the shipped vhosts route `*.php` under `/admin`
  through the protected location, but if you write your own, deny direct access to
  `config.php` (it contains the management-interface password).
- The management interface grants status listing and `kill` to anyone who can connect. Keep it
  on `127.0.0.1`.
- **Revoke restarts the OpenVPN service** (`systemctl restart openvpn-server@<name>`) so the
  new CRL takes effect — every active client is disconnected.
- **Ban** prepends `disable` to the user's CCD file and immediately `kill`s the live session
  over the management interface, so the user cannot reconnect until unbanned. This needs
  `client-config-dir`; the CCD file is deleted automatically on *Unban* if it became empty.
- `install.sh` writes a `tmp/` directory inside the webroot (used for password temp files);
  the shipped vhosts answer 403 for it and disable directory indexes — keep both.

## Using the panel

The admin page shows, per server: an **Active Connections** table, the **Configured Account
List** (from `index.txt` + the passwd file, with assigned IPs from `ipp.txt`) and a
**Create User** form.

| Control | What it does |
| --- | --- |
| Click username | download `server-<user>.ovpn` (template + cert + key) |
| *Create User* | `easyrsa build-client-full <name> nopass`, then the CCD/passwd entry can be created |
| *Ban* / *Unban* | `disable` in the CCD file + kick the live session |
| *Revoke* | `easyrsa revoke-issued` + `gen-crl` + service restart — irreversible |
| *Renew* | re-issue the certificate for an existing CN |
| *Remove CCD* | delete the user's CCD file (shown when certificates are not configured) |
| *Edit CCD* | popup editor for the per-user server-side config |
| *Passwd* / *Del Passwd* | write / remove the `auth-user-pass` entry (password travels over stdin, never in `argv`) |

Validation: usernames accepted by the action endpoints match `^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$`;
*Create User* additionally requires 3–32 characters of `[A-Za-z0-9_-]`. Passwords must be
8–128 characters without `:` or control characters.

## Repository layout

```
install.sh                               installer / updater (nginx | apache | caddy)
html/index.php                           public "what is my IP" page
html/admin/                              panel UI, AJAX endpoints, config.sample.php, consts.php
html/admin/server1.ovpn.template.sample  client .ovpn template (edit and rename)
html/ccd/index.php                       per-user .ovpn download (Basic Auth)
html/js/sweetalert2.min.js               local fallback for the confirmation dialogs
addons/cmd/*.sh                          root helpers called through sudo
addons/cmd/config.sample                 template for /etc/openvpn/server/cmd/config
addons/sudoers.d/openvpn-status          sudo whitelist (user `www-data` by default)
addons/{nginx,apache,caddy}/             sample site configurations
addons/openvpn/server1.conf              OpenVPN directives the panel expects
```

## Updating

```bash
cd openvpn-status-page && git pull && sudo ./install.sh --update
```

Only the code is refreshed (`html/`, `addons/cmd/*.sh`, sudoers); `config.php`, `cmd/config`,
`.htpasswd*` and your client template are left untouched — diff `config.php` against
`html/admin/config.sample.php` after an update, new keys are announced there.

## Troubleshooting

| Symptom | Cause / check |
| --- | --- |
| `Configuration file not found` | `admin/config.php` missing or unreadable by the PHP-FPM user |
| Every VPN login rejected | `passwords["…conf"]` key mismatch in `cmd/config`, or the passwd file missing/unreadable — see `journalctl -t verify_client.sh` |
| Empty Active Connections | management interface down, or `host` / `port` / `password` wrong — `nc 127.0.0.1 3001` should answer `ENTER PASSWORD:` |
| No certificate dates, *Create User* greyed out | `cert_index` empty or wrong (`--pki-index`), or no `easyrsa` in the RSA directory |
| Actions fail silently | `sudo -n -u www-data /etc/openvpn/server/cmd/show_users.sh <passwd-file>` — a failure here means the sudoers user does not match the PHP-FPM user, or `exec()` is disabled |
| `/admin` PHP runs without a password prompt (nginx) | the protected regex locations must be declared **before** the generic `location ~ \.php$` — keep the order from `addons/nginx/site.conf` |
| `/ccd` keeps demanding credentials (Caddy) | `php_fastcgi` needs `env REMOTE_USER {http.auth.user.id}`, otherwise PHP never sees the login |
| Confirmation dialogs look plain | the page loads SweetAlert2 from a CDN and falls back to native `confirm()`; offline hosts get the native dialogs (the bundled `js/` fallback is addressed relative to `/admin/`) |

## Things to know

- Server-side assumptions (`/etc/openvpn/server/…`, `openvpn-server@…`) are Debian/Ubuntu
  specific and partly hardcoded in `html/admin/consts.php`.
- Only EasyRSA-style PKIs (`pki/index.txt`, `pki/issued/<CN>.crt`) are supported.
- The panel is Russian-commented and the public page is Russian; the admin UI itself is English.
- `html/admin/index.php` embeds the CSRF token into the page and its AJAX calls (`X-Requested-With`
  + token) are refused without it.

## License

MIT — see [LICENSE.txt](LICENSE.txt).
