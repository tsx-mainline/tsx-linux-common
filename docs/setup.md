# Setup page

`tsx-setupd` serves the setup page of the panel at `http://<panel-ip>:8080/setup`. The page sets the values of `panel.conf`, and it has live controls for the screen, the sound and the lights. This file tells who can open the page and how. The fields of each family are in the docs of the board repository.

## Who can open the page

| Client | Login |
|---|---|
| The panel itself (loopback, the kiosk browser) | None |
| A browser on the LAN | "Log in with Home Assistant" with an administrator account, or the pairing code of the screen |

The page is always on the LAN when the panel knows the URL of its Home Assistant. Without that URL, the LAN can open the page only while the pairing code works. The pairing code works while the panel is not configured, and for about 15 minutes after `tsx-config setup` or the *Setup* button of the overlay. At other times, the server listens on `127.0.0.1` only.

`TSX_SETUP_LAN=off` in `/etc/tsx/setup.conf` keeps the page off the LAN, also for the login. `TSX_SETUP_HA_LOGIN=off` turns off the login with Home Assistant and keeps the pairing code.

A loopback request must name the server in its `Host` header: `127.0.0.1`, `localhost` or `[::1]` with the port of the page (no port only when the port is 80). The kiosk opens `http://127.0.0.1:PORT/setup`. Any other name gets 403 before any route, with no CSRF token and no cookie. Loopback needs no login, so a page in the kiosk browser whose name resolves to `127.0.0.1` later (DNS rebinding) must not be able to read the token of loopback and save settings. An SSH tunnel to the page must keep the port: `ssh -L PORT:127.0.0.1:PORT root@panel`, then `http://localhost:PORT/setup`. The host name of the panel is not accepted over loopback.

## Configured: the setup is done

A panel is configured when the file `/data/tsx/setup-done` exists. That is the one rule (`base/usr/local/lib/tsx/setup-state.sh`). It decides if the pairing code works, if the LAN window is open while no `tsx-config setup` window is open, and if the panel app shows the setup bar (`screen.json`).

No key of `panel.conf` makes a panel configured. An SSH key (`SSH_AUTHORIZED_KEY`), a page URL (`KIOSK_URL`, also one in `/etc/kiosk.conf`) and `HA_URL` do not. A panel can run with no kiosk, so a page URL is no sign of a finished setup.

Only these write the file:

| Writer | When |
|---|---|
| The setup page | A successful save (also a save with no change). `tsx-setupd` sends the helper command `setup-done`, and the helper runs `tsx-config setup-done`. |
| `tsx-config setup-done` | Run by root, for example over ssh or by a tool of a family |
| The migration of `tsx-setup-helper` | Once for each `/data`, see below |

`tsx-config setup-state` prints `configured` or `unconfigured`. `tsx-config setup` opens the window of about 15 minutes also on a configured panel, as before. Nothing removes the file. A new `/data` (a factory reset) has no file.

The file has one line (`done`, or `migrated` from the migration), mode 644, owner root. The write is atomic and durable: a temporary file in the same folder, fsync, rename, fsync of the folder. A power cut leaves at most a temporary file, and a temporary file counts for nothing.

`tsx-setupd` runs with no privilege and cannot read `/data/tsx` (mode 700). It asks the helper (`setup-state`, answer `done` or `open`) at most every 4 s. Any other answer counts as configured: an error (no helper, an older helper, a failed migration) never opens the pairing code on a working panel. The helper answers `open` only when the folder lists and has no marker: a stat error other than "no such file", or a folder that cannot be listed, counts as configured.

After a successful save, `tsx-setupd` sends `setup-done` unless the helper answers exactly `done` at that moment, also when the answer is an error. A failed `setup-done` fails the save (500, "Save again") only when the answer was `open`. After an error answer (for example an older helper during an upgrade) the save stays successful, with the field `setup_done_warning`.

### The migration from an earlier release

Up to 0.3.13_pre20261111 the rule was different. With a kiosk, a panel was configured when it had a page URL (`KIOSK_URL` of `panel.conf`, else of the layers of `kiosk.conf`). With no kiosk, it was configured when `panel.conf` had a key. v0.3.0 to v0.3.12 had the same rule with two small differences: the kiosk counted as on when `/etc/kiosk.conf` existed, and the URL came from `/etc/kiosk.conf` only. A panel that was configured by either rule stays configured after the update:

1. The stamp `/data/tsx/setup-v2` (one line `2`, mode 644) says that the new rule holds for this `/data`.
2. While the stamp is missing, `tsx-setup-helper migrate` asks the old rules (`setup/usr/local/lib/tsx/setup_old_rule.py`, the code of the `tsx-setupd` of 7aafeb2, and `setup_old_rule_0312.py`, the code of v0.3.12, both unchanged) with the output of `tsx-config show`. When either says configured, the helper writes `setup-done`. Then it writes the stamp, always after the marker.
3. The start of the service `tsx-setup-helper` runs the migration. The service starts after `tsx-config` (its `apply` puts an installer seed in place as `panel.conf`) and before `tsx-setupd`. When the stamp is still missing at a `setup-state` request (an update with no restart), the helper runs the migration first. The migration never runs from an apk post-upgrade script: during the upgrade the old `tsx-setupd` still runs with the old rule, and a save there writes no marker.
4. When the migration cannot decide, it writes nothing, also no stamp: a `panel.conf` that exists but cannot be read, a failed `tsx-config show`, a failed old rule. The panel then counts as configured (the answer is an error), and the helper tries again 60 s later at the earliest and at the next boot. So an unreadable `panel.conf` never opens the pairing code.

With the stamp there is no migration. A restore of a backup with no stamp (`tsx-data-restore` in the rescue system) removes the stamp of the panel, so that the next boot reads the old state of the backup.

### An installer that makes a new `/data`

An installer that wants the new rule from the first boot writes the stamp together with its files. The RAM installer of uc-pxx (`uc-pxx-inst`) writes, into a new mainline slot before its first boot:

- `/data/tsx/panel.conf` with exactly one line `SSH_AUTHORIZED_KEY="<key>"` (the store format of `tsx-config`), mode 600, owner root
- `/data/tsx/setup-v2` with one line `2`, mode 644, owner root

Such a panel boots unconfigured. `tsx-config apply` adds the key to the `authorized_keys` of root at boot, the pairing code works, and the panel app shows the setup bar. The first save of the setup page ends the setup. An installer that writes no stamp gets the old rule once, by the migration (a seed with `KIOSK_URL` or a `panel.conf` with keys then is configured, as before).

## Log in with Home Assistant

The panel uses the login of its own Home Assistant. An administrator of that Home Assistant opens the page of any panel with no code.

1. Open `http://<panel-ip>:8080/setup` in a browser.
2. Click *Log in with Home Assistant*.
3. Log in on the login page of Home Assistant.
4. Accept the access for the panel.

The browser comes back to the setup page with a session.

### The Home Assistant URL

The panel uses the first of these values:

1. `HA_URL` of `panel.conf`, for example `https://ha.example.org:8123`. Only the scheme, the host and the port count.
2. The origin of `KIOSK_URL` of `panel.conf`.
3. The origin of `KIOSK_URL` of `/etc/kiosk.conf`, else of the defaults file of `kiosk.conf` (the image default of a kiosk panel).

Items 2 and 3 count only on a panel with the package tsx-ha (its setup plugin). A panel without the Home Assistant
layer (a kiosk or console profile) can show any page, and the server of that page must not get a login to the setup
page. On such a panel only `HA_URL` gives the login: set it with `tsx-config set HA_URL URL` and `tsx-config apply`.

A kiosk panel with tsx-ha that shows Home Assistant needs no `HA_URL`. A panel with the native panel app has no `KIOSK_URL`. Set `HA_URL` on it once: on the setup page with the pairing code, or over ssh with `tsx-config set HA_URL URL` and `tsx-config apply`. An install that writes `panel.conf` can set it too. After that, the panel needs no code again.

Only a person who can already change the panel sets `HA_URL` or `KIOSK_URL`. The panel never takes the URL from the network (for example from mDNS discovery). A false Home Assistant on the LAN could otherwise give a login to the page.

### The steps of the login

| Step | What happens |
|---|---|
| Start | `GET /setup/login` sends the browser to `<HA>/auth/authorize` with `client_id` = the origin of the page (`http://<panel-ip>:8080/`), `redirect_uri` = `<origin>/setup/auth/callback` and a random `state`. The `state` also goes into the cookie `tsxlogin` (HttpOnly, SameSite=Lax, 10 minutes). |
| Return | Home Assistant sends the browser back with a code. `tsx-setupd` checks that the `state` matches the cookie, the address of the browser and a login that it started. A `state` works once. |
| Code | `tsx-setupd` sends the code to `<HA>/auth/token` and gets an access token and a refresh token. |
| Admin check | `tsx-setupd` opens the websocket API `<HA>/api/websocket` with the access token and sends `auth/current_user`. Only a user with `is_admin` gets a session. |
| Revoke | `tsx-setupd` sends the refresh token to `<HA>/auth/revoke`. Home Assistant removes the refresh token and its access tokens. The panel keeps no token of Home Assistant. |
| Session | The browser gets the cookie `tsxsetup` (HttpOnly, SameSite=Strict, Path=/setup) and the cookie `tsxcsrf` (see "CSRF"). |

Home Assistant accepts a `client_id` with a local IP address, and a `redirect_uri` on the same host. The panel must reach Home Assistant at the Home Assistant URL. With `https`, the certificate must be valid for the CA list of the panel.

A user who is not an administrator gets "Only an administrator can open the setup page" and no session. A canceled login gives no session either.

### Sessions

| Rule | Value |
|---|---|
| Duration | `TSX_SETUP_SESSION` seconds after the login (default 28800, 8 hours) |
| Idle limit | `TSX_SETUP_IDLE` seconds after the last request (default 3600) |
| Number | At most 32 sessions. A new session ends the oldest one. |
| Storage | In the memory of `tsx-setupd`. A restart of `tsx-setupd` ends all sessions. |

The page shows the user of the session and a *Log out* button. *Sessions of this panel* lists all sessions with the user, the address and the age. Each entry has a *Log out* button. *Log out all browsers* ends all sessions of the panel. A logout or a revoke takes effect at once.

A session of the pairing code works only while the pairing code works.

### CSRF

Every POST request must pass these checks:

- The body is JSON (`Content-Type: application/json`). A form post gets 415.
- An `Origin` header, when the browser sends one, is the origin of the page. `Sec-Fetch-Site`, when the browser sends it, is `same-origin`.
- The header `X-TSX-CSRF` has the CSRF token of the session. The kiosk browser on the panel has its own token. The state API (`csrf`) and the cookie `tsxcsrf` give the token to the page.

`POST /setup/api/pair` comes before a session. It has the first two checks and its own rate limit.

### Rate limits

| Request | Limit |
|---|---|
| `GET /setup/login` | 20 for each address and 60 for all addresses in 10 minutes |
| The return from Home Assistant | 30 for each address in 10 minutes |
| The pairing code | 10 wrong codes for each address in the window |

### What a remote save does

A save from a remote session writes the changed fields and runs `tsx-config apply`. It restarts the kiosk only when it changes `KIOSK_URL`, `KIOSK_DARK`, `HA_LOGIN_METHOD` or `HA_TOKEN`. A save from the screen of the panel or from a pairing session closes the setup window and restarts the kiosk, as before.

## Panel section

The *Panel* section has live controls. A control shows only when the panel has the part.

| Control | Panel | Backend |
|---|---|---|
| Screen on and off | All | `tsx-panelctl send blank` |
| Brightness, 1 to 100 % | All | `tsx-panelctl send brightness-pct` |
| Volume, 0 to 100 % | A sound card | `tsx-panelctl send volume`. While the Sendspin player runs, it is the player volume, and a "Mute" box mutes the player (`tsx-panelctl send mute`). See [Sendspin](sendspin.md) "Audio and volume" |
| Dim the screen after, dim level | Panel app | `tsx-config set DIM_TIMEOUT` or `DIM_LEVEL`, then `apply` |
| Turn the screen off after | All | `tsx-config set BLANK_TIMEOUT`, then `apply` |
| Update mode: auto or manual | A panel with `tsx-autoupdate` | `tsx-config set UPDATE_MODE`, then `apply` |
| Automatic restart: on or off | A panel with `tsx-autoupdate` | `tsx-config set UPDATE_AUTO_RESTART`, then `apply` |
| LED bar: on, color, brightness | A LED bar | `tsx-panelctl send ledbar` |
| Key LEDs: on, level | Keys with LEDs | `tsx-panelctl send keypad led` |
| Panel lights: on, color, brightness | Panel app with `panel_lights` | `tsx-panelctl send lights` |

These are the backends of the overlay and of the Home Assistant entities. So the page, the overlay and Home Assistant show the same values. On a panel with the panel app, `tsx-panelctl` hands the screen, the brightness and the lights to the app (see "Control from the panel" in [panel-app.md](panel-app.md)).

The times and the two update settings go to `panel.conf` and stay after a reboot. The brightness, the volume and the lights act at once, as the overlay does. The page reads the values every 5 s.

### Presence fields

The *Sensors* section has the fields `PRESENCE_WAKE`, `PRESENCE_HOLD_S` and `PRESENCE_DISTANCE_MM`. The key `PRESENCE` in `/run/tsx/hw.conf` (written by the `tsx-hw` of the board) decides which fields show:

| `PRESENCE` | Fields |
|---|---|
| `tof`, `yes` | Wake, hold time and near distance |
| `pir` | Wake and hold time. The distance field is hidden, because a motion sensor does not measure a distance. |
| `no`, missing key | None |

An unknown value counts as `no`. A save leaves the hidden keys as they are. The rule is in [layout.md](layout.md#presence-sensor-kind).

### Screen orientation

The setting `ORIENTATION` is `landscape`, `portrait`, `landscape-flipped` or `portrait-flipped`. `tsx-config apply` writes `/etc/tsx/orientation`, and the kiosk turns at once.

Some boards report the hardware orientation of the unit. The `tsx-hw` of such a board writes `ORIENTATION_HW=landscape`, `portrait` or `unknown` to `/run/tsx/hw.conf`. The value is the default of `ORIENTATION`. If `panel.conf` has no `ORIENTATION`, `tsx-config apply` uses `ORIENTATION_HW`, and the setup page shows it. A value in `panel.conf`, also `landscape`, always wins. A board that does not write the key, and the value `unknown`, give `landscape`.

### Dark mode of the browser

The setting `KIOSK_DARK` (`on` or `off`, default `off`) makes the kiosk browser ask pages for the dark color scheme. It adds two Chromium flags: `--force-dark-mode` and `--blink-settings=preferredColorScheme=0`. A page that has a dark theme then uses it. Chromium darkens a page that has none.

Home Assistant uses its dark theme when the theme of the user profile is "Auto". The page also starts with the dark loading screen (`#111111`) and not a white one. `tsx-kiosk-reveal` reads the background color of the page after it painted, so the area behind the page is dark too.

The on-screen keyboard also follows the setting. `squeekboard` starts with `GTK_THEME=Adwaita:dark`, so it loads its dark style (`style-Adwaita:dark.css`). `wvkbd` starts with a dark color set (`--bg`, `--fg`, `--fg-sp`, `--press`, `--press-sp`, `--text` and `--text-sp`). With `KIOSK_DARK=off` both keyboards start with the same command as before. The quick-settings overlay and the setup page always use dark colors, so they do not change.

| Where | How |
|---|---|
| Setup page | The select *Dark mode of the browser* in the *Display* card. It shows only on a panel with a kiosk browser. |
| Home Assistant | The switch *Dark mode*. See [esphome.md](esphome.md) "Dark mode". |
| Command line | `tsx-config set KIOSK_DARK on`, then `tsx-config apply` and `rc-service kiosk restart` |
| Image default | `KIOSK_DARK=` in `/etc/kiosk.conf`, else in the defaults file of `kiosk.conf`. A value in `panel.conf` wins. |

A save of the setup page that changes the setting restarts the kiosk, also from a remote session. `tsx-panelctl send dark-mode on|off` does the same. `tsx-config apply` alone does not restart the browser. The flags come before `KIOSK_EXTRA_FLAGS`, so a later switch there wins. A panel with the panel app has no browser. The page hides the setting there, and the key has no effect.

### Time zone

`TZ_NAME` of `panel.conf` sets the time zone. The page sets it with the *Time zone* select. Some tools write a first zone before the first save. The installer of a kiosk panel and the card tool of the panel app write `TZ_NAME` or a default file. The update window of `tsx-autoupdate` uses the local time, so a panel with the wrong zone updates at the wrong hour.

A card tool can also write the first line of the file `/data/tsx/timezone`, with one zone name. `tsx-setup` uses that zone at boot while `panel.conf` has no `TZ_NAME`. The file is not a key of `panel.conf` on purpose. Up to 0.3.13_pre20261111 a panel with no kiosk counted as configured when `panel.conf` had any key, and the migration of an earlier release still reads `panel.conf` that way (see [Configured](#configured-the-setup-is-done)). The setup page, the pairing code and the bar on the screen must stay until the first save. A zone with a character outside `A-Z a-z 0-9 _ + / -`, or one that starts with a slash, is ignored. The first save of the setup page writes `TZ_NAME`, and this value wins from then on.

### Update settings

The *Update mode* select and the *Automatic restart* box set how the panel installs updates. The page shows them only when `tsx-panelctl state` has the lines `update-mode` and `auto-restart`. The Home Assistant entities with the same names, "Update mode" (a select) and "Automatic restart" (a switch), show and change the same two settings.

- Update mode `auto`: the panel installs updates in the update window while the screen is idle. If an update needs a restart, the panel restarts after the install when Automatic restart is on.
- Update mode `manual`: the panel checks for updates and shows them in Home Assistant, but it never installs them by itself.
- Automatic restart: when it is off, the panel does not restart by itself. Home Assistant shows "Restart required" until you restart the panel.

In the mode `auto`, Home Assistant shows an update only when a person must act. In the mode `manual`, it shows each update, and its *Install* button installs. The page saves the settings as `UPDATE_MODE` (`auto` or `manual`) and `UPDATE_AUTO_RESTART` (`on` or `off`) in `panel.conf`. `tsx-config apply` writes them as `MODE` and `AUTO_RESTART` to `/run/tsx/autoupdate.conf`. `tsx-autoupdate` reads that file after `/etc/tsx/autoupdate.conf`, so the page value wins. See [autoupdate.md](autoupdate.md).

### How the page reads and sends

`tsx-setupd` gets the values with the helper command `panel-state` (`tsx-panelctl state` as root). It sends a change with the helper command `panel`. The helper passes only the exact forms of the table above, and `tsx-panelctl` checks the ranges again.

## API

| Path | Method | Function |
|---|---|---|
| `/setup` | GET | The page |
| `/setup/login` | GET | Start of the login with Home Assistant |
| `/setup/auth/callback` | GET | The return from Home Assistant |
| `/setup/api/state` | GET | The values of `panel.conf`, the revision, the CSRF token and the session. Without a session: what the client can do (`login`, `pairing`, `ha_host`). |
| `/setup/api/status` | GET | The pairing code (loopback only) and the revision |
| `/setup/api/pair` | POST | `{"code": "123456"}` |
| `/setup/api/submit` | POST | `{"revision": ..., "fields": {...}}` |
| `/setup/api/panel` | GET, POST | The live controls. POST `{"control": NAME, "value": ...}` |
| `/setup/api/sessions` | GET | The sessions |
| `/setup/api/sessions/revoke` | POST | `{"id": ID}` or `{"all": true}` |
| `/setup/api/logout` | POST | End the session of this browser |

## Settings

| Key of `/etc/tsx/setup.conf` (the user file) | Default | Meaning |
|---|---|---|
| `TSX_SETUP_PORT` | 8080 | The port |
| `TSX_SETUP_LAN` | `on` | `off`: no LAN access |
| `TSX_SETUP_HA_LOGIN` | `on` | `off`: no login with Home Assistant |
| `TSX_SETUP_SESSION` | 28800 | Seconds that a session lasts |
| `TSX_SETUP_IDLE` | 3600 | Seconds without a request before a session ends |
| `TSX_SETUP_WINDOW` | 900 | Seconds that the pairing code works after `tsx-config setup` |
| `TSX_SETUP_KIOSK` | `auto` | Does the panel run the browser kiosk |

## Files

| File | Function |
|---|---|
| `setup/usr/local/sbin/tsx-setupd` | The server. It runs as the user `tsx-setup`, with no privilege. |
| `setup/usr/local/lib/tsx/setup_ha_login.py` | The Home Assistant side of the login: the code exchange, the websocket API and the revoke. Standard library only. |
| `setup/usr/local/sbin/tsx-setup-helper` | The root helper with a fixed command set. It answers `setup-state`, sends `setup-done` to `tsx-config`, and runs the migration of the setup state. |
| `base/usr/local/lib/tsx/setup-state.sh` | The rule of "configured" and the atomic write of `setup-done` and `setup-v2`. `tsx-config` and the helper source it. |
| `setup/usr/local/lib/tsx/setup_old_rule.py` | The rule of 7aafeb2 (0.3.13_pre20261108 to _pre20261111), for the migration only. It also asks the rule of v0.3.12. |
| `setup/usr/local/lib/tsx/setup_old_rule_0312.py` | The rule of v0.3.0 to v0.3.12, unchanged, for the migration only. |
| `base/usr/local/lib/tsx/tsx_presence.py` | The kind of the presence sensor (`PRESENCE` in `hw.conf`). `tsx-setupd` finds it in `/usr/local/lib/tsx`, or in `base/` of a checkout. |

## Tests

| Test | What it checks |
|---|---|
| `tests/test-setup-login.sh` | The login against a fake Home Assistant (`tests/fake-ha.py`): the redirect, the return, the admin check, the refusal of a user who is not an administrator, a replayed or foreign return, the revoke of the refresh token, CSRF, the session list, a revoke, a logout, the expiry, the rate limit, the Panel section and the allowlist of the helper |
| `tests/test-setup.sh` | The pairing code, the save, the revision and the helper. The presence fields for `tof`, `pir`, `yes` and `no` |
| `tests/test-setup-done.sh` | The setup state: the rule, the write, `tsx-config setup-done` and `setup-state`, each case of the migration (compared with the `tsx-setupd` of 7aafeb2 and of v0.3.12 when git has them; CI fetches the history for it), a power cut, an unreadable `panel.conf`, the contract of the uc-pxx installer, a fresh panel and an old configured panel |
| `tests/test-setup-page.sh` | The script of the page in node: the fields, the gate, the session bar, the Panel section and the CSRF header |
