# Automatic update

The package tsx-autoupdate installs the package updates of a panel. It runs on the kiosk panels and on the panels with the panel app. The board package of a family names it as a dependency.

## Modes

The mode decides who installs an update.

| Mode | Behavior |
|---|---|
| `auto` | The panel checks inside `WINDOW` and installs there while the screen is idle. Home Assistant shows no update, unless a person must act (see [The mode auto shows no update](#the-mode-auto-shows-no-update)). |
| `manual` | The panel checks every 15 minutes and never installs by itself. Home Assistant shows the update. A person starts the install. |

An install from Home Assistant (the Install button of the entity Update, or `tsx-autoupdate now`) installs at once in both modes. It ignores the window and the idle screen.

The setting Automatic restart decides what happens when the install needs a restart (see "Restart rule"):

| Automatic restart | Behavior |
|---|---|
| on | The panel restarts right after the install. An automatic install restarts inside the window. An install from Home Assistant restarts at once, also outside the window. |
| off | The panel stays up. Home Assistant shows "Restart required" until the panel restarts. |

With Automatic restart off, the entity Update keeps its entry in Settings → Updates after the install. Install on that entry restarts the panel. The Restart button does the same. The state ends at the next boot.

## Settings

Four places write the two settings:

- The Home Assistant entities "Update mode" (a select) and "Automatic restart" (a switch). See [ESPHome device](esphome.md) and [Panel app](panel-app.md).
- The Panel section of the [setup page](setup.md).
- The keys `UPDATE_MODE` (`auto` or `manual`) and `UPDATE_AUTO_RESTART` (`on` or `off`) of `panel.conf` (`tsx-config set`).
- `/etc/tsx/autoupdate.conf`. This user file holds only your changes. The defaults are in `/usr/local/share/tsx/defaults/autoupdate.conf`.

`tsx-config apply` writes the keys of `panel.conf` to `/run/tsx/autoupdate.conf`. `tsx-autoupdate` reads the defaults, then `/etc/tsx/autoupdate.conf` and then that file, so the values of `panel.conf` win. A key that is not set in `panel.conf` leaves the value of `/etc/tsx/autoupdate.conf`. `tsx-autoupdate` reads the files at each run, so no service restart is needed.

| Key | Default | Meaning |
|---|---|---|
| `MODE` | `auto` | `auto` or `manual`. |
| `WINDOW` | `03:00-05:00` | The local time window for an automatic install and its restart. It can cross midnight. |
| `AUTO_RESTART` | `on` | `on` or `off`. |
| `HEALTH_TIMEOUT` | `180` | The longest time in seconds that the health check waits for the panel app. |

The older keys `ENABLED=0` (same as `MODE=manual`) and `REBOOT=never` (same as `AUTO_RESTART=off`) still work. They count only when `MODE` or `AUTO_RESTART` is not set.

## Schedule

The service `tsx-autoupdate` adds a line to `/etc/crontabs/root`. `crond` runs `tsx-autoupdate` every 15 minutes. In the mode `auto` outside `WINDOW`, a run only writes the status again. But if the last check is older than 26 hours, it also checks. This helps a panel that has no power at night. Each other run does these steps:

1. It runs `apk update` and `apk upgrade --simulate`. The pending list holds the upgrades and the new packages (a new dependency of an upgraded package).
2. In the mode `auto`, it installs only inside `WINDOW` and only while the screen is idle. In the mode `manual`, it stops here.
3. After the install, it runs the board step `tsx_board_post_update`, if the board has one (see [Board hooks](#board-hooks)).
4. Then it restarts the panel if a package in the list needs a restart, `AUTO_RESTART` is on, the time is inside `WINDOW`, and the board step did not fail. On a board with a board hook, a package that `apk upgrade` changed, added or removed, and that needs a restart although the check did not list it, also counts (see [The restart decision](#the-restart-decision)).

If an earlier install left "restart required" and `AUTO_RESTART` is on later, the next run in the window with an idle screen restarts the panel.

`apk update` runs with `--no-logfile --timeout 20` (seconds for each connection, and with no progress; apk's own default is 60), before the run takes its lock (see [One run at a time](#one-run-at-a-time)). `apk info -v` (the installed packages) runs with `--no-network`. With no way out to the network (a WAN that drops every packet), apk-tools 3 would otherwise wait 60 s for each address of each repository, also in `apk info -v` (it fetches a missing index). A check then takes about 20 s for each address of the repositories (about 4 minutes for the four repositories of a panel, 12 addresses), and the boot makes no network call. The check then shows the repositories as unreachable, so nothing installs.

## Versions

Home Assistant shows release numbers, for example `0.3.5`. The release number is the version of the board package `PREFIX-board` (`PREFIX` is `TSX_PKG_PREFIX`, default `tsx-<family>`, for example `tsx-xx50-board`). A panel without that package uses the version of `tsx-base`.

| Field | Value |
|---|---|
| Installed version | The release that runs. `tsx-autoupdate` records it at each boot. |
| Latest version | The version of the board package in the repository index, when a newer one is pending. |

Other states of the latest version:

- Only other packages are pending: `<release> + N packages`. The summary lists the packages.
- The install needs a restart and the panel did not restart: `<release> (restart required)`. The release is the new one, or the running one when the release number did not change.
- Nothing is pending: the installed version.

## The mode auto shows no update

In the mode `auto`, Home Assistant and the panel app see the installed version as the latest one while the panel can do the work by itself. "Restart required" is off too. The update shows only in these cases, and the release notes start with the reason:

| Case | When it shows |
|---|---|
| A STOP hold, or a board step that waits for a person | At once |
| A board step did not end (`owed` or `retry 1`). The panel tries again in the window, but keep the power on until then | At once |
| The panel needs a restart, and Automatic restart is off | At once |
| The install failed | At the end of the window. In the window, the panel tries again every 15 minutes |
| Packages or a restart wait for two days, for example because the screen is never off in the window | After two days |
| The panel cannot reach a package repository for two days | After two days |
| The health check after an update restart failed | At once. The panel checks again every 15 minutes, and the entry goes away when the check is good |
| A person started the install with `tsx-autoupdate now` | While it runs |

When no package and no restart waits, the latest version is `<release> (check the panel)` and the title is `TSX <host>: automatic update needs help`.

`tsx-autoupdate status` and `/run/tsx/update.json` always have the real state. The line `Home Assistant` of the status says whether the update shows, and why. A change from `manual` to `auto` starts the two days again.

## What Home Assistant shows

This table is for the mode `manual`, and for the mode `auto` in the cases above.

Home Assistant shows the title, the two versions and the release notes. The release notes are Markdown, with one package on each line.

| State | Title | Latest version | Release notes |
|---|---|---|---|
| Update pending | `TSX <host> packages` | `0.3.6` | "Packages to install:", a list, and the line "Restart needed after install." when the install needs a restart |
| Install runs | the same | the same | "Installing the packages. Do not switch the panel off." above the list. `in_progress` is on. Home Assistant shows a progress bar. |
| Installed, restart required | `Restart required to finish 0.3.6` | `0.3.6 (restart required)` | "Installed. Restart the panel to finish the update." and a line about Install and the Restart button |
| After the restart | `TSX <host> packages` | `0.3.6` | "up to date" |

The title and the latest version change after an install because of two limits of Home Assistant. The dialog of an update reads the release notes only when it opens. And the entity state does not change when the versions stay the same. So the title and the latest version show the new state at once. The release notes follow when the dialog opens again.

A repository warning is the last paragraph of the release notes. The installed version stays the running release in all states.

Home Assistant truncates the attribute `release_summary` to 255 characters. This affects only MQTT. A long list of packages ends early there. The ESPHome entities (kiosk and panel app) give the full text as release notes.

In `update-ha-state.json` the summary is one JSON string with `\n` for each newline. In `update.state` the summary is one line. A newline is the two characters `\n` and a backslash is doubled.

## Idle screen

The screen service writes the screen state to `/run/tsx-idled.state`. `tsx-idled` writes it on a kiosk panel. The panel app writes it on a panel with no kiosk. The file has one line:

| Line | Screen |
|---|---|
| `on LEVEL` | On or dim. `LEVEL` is the backlight value. |
| `on none` | The panel has no backlight. The screen is never idle. |
| `blank` | Off. This is the idle state. |

If the file does not exist (a panel app that does not write it), the screen is idle when every backlight in `/sys/class/backlight` is at 0. With no file and no backlight, the screen is never idle.

## Board hooks

A board can define two functions in `board.sh`. Both are optional. Without them, the install works as before.

| Function | When it runs | Use |
|---|---|---|
| `tsx_board_install_check` | First, before anything is fetched or changed | A read-only check. A non-zero status stops the install (`last_result` `install check rc=N`); nothing is fetched or written. A board with A/B boot refuses a boot of the other slot here. |
| `tsx_board_pre_update` | After the check found packages, before `apk upgrade` | A board with A/B boot arms its boot slot when a restart follows, so that a bad upgrade falls back to the old system. |
| `tsx_board_post_update` | After `apk upgrade`, before the restart | A board writes the new kernel into its boot partition when a restart follows. |

Before each call, `tsx-autoupdate` sets the shell variable `TSX_UPDATE_RESTART`: `1` when the install needs a restart (it follows a good step), `0` when it needs none. See [The restart decision](#the-restart-decision).

`tsx-autoupdate` writes the output of both functions to the log. A plain `apk upgrade` runs neither function. On a board that has them, install the packages with `tsx-autoupdate` (or the Install button of Home Assistant).

### Before the install

1. `tsx-autoupdate` runs `apk update` and `apk upgrade --simulate`.
2. If no package is pending, it stops. It does not call the function.
3. Before it runs `apk upgrade`, it calls `tsx_board_pre_update`.
4. If the function exits with a non-zero status, `tsx-autoupdate` does not start `apk upgrade`. It logs `ABORTED` and the status, and sets `last_result` to `pre-update hook rc=N`.

An aborted install changes nothing. The packages stay pending, and the next install tries again.

### After the install

`tsx-autoupdate` calls `tsx_board_post_update` after `apk upgrade` and before the restart. It calls the function also after a failed `apk upgrade`, because a part of the packages can be installed. The terminal signals are ignored while the function runs, so a transfer is never cut short. The status of the function decides what follows:

| Status | Meaning | What `tsx-autoupdate` does |
|---|---|---|
| 0 | Done | The restart rule applies (see "Restart rule"). |
| 1 | Not done, and nothing needs a person | No restart. The next install runs the function again: in the window in the mode `auto`, or with Install. |
| Any other | Not done, and a person must check the panel | No restart, no install, and no new try. The state stays across boots, until a person runs `tsx-autoupdate post-update`. |

The status file keeps the state in the field `post_update`:

| Value | State |
|---|---|
| empty | Nothing is open. A board without the function always has this value. |
| `owed` | `apk upgrade` started, and the function did not end (for example after a power loss). |
| `retry 1` | The function exited with 1. |
| `hold N` | The function exited with N. A later status 1 does not end a hold: only status 0 does. |

On a board with the function, each new boot ends a stale `in_progress` (no run survives a boot). A board without the function keeps the old behaviour.

A new try with no pending package runs only `tsx_board_post_update`, not `tsx_board_pre_update`, with `TSX_UPDATE_RESTART=1`. So the function must be safe to run again alone, and it must prepare the restart itself (a board with A/B boot arms its slot in it). After a good new try, the state "restart required" applies, because the function can change what the next boot starts. If packages are pending, the new try is a full install, with both functions. Then a good function also sets "restart required", also when the packages of that install need no restart.

While the state is not empty, nothing asks for a restart. `restart_required` is false in `update-ha-state.json`, and Home Assistant shows this:

| State | Title | Latest version | Release notes |
|---|---|---|---|
| `owed`, `retry 1` | `Update not finished` | `<release> (not finished)` | The step did not end or failed. "Press Install to try the step again." |
| `hold N` | `Update stopped: check the panel` | `<release> (not finished)` | The step failed with N. "Do not restart and do not switch off the panel." A person checks the panel, then runs `tsx-autoupdate post-update`. |

The notes name the step and the meaning of the status when the board gives them: the variable `TSX_POST_UPDATE_STEP` (for example "writing the new kernel into boot_a") and the function `tsx_board_post_update_meaning N`. After a failed `apk upgrade` the notes say that the install failed, not that the packages are installed.

`last_result` is `post-update hook rc=1` or `post-update hook rc=N (held)`. After a failed `apk upgrade` it also names that failure: `apk upgrade rc=3; post-update hook rc=1`. `tsx-autoupdate status` shows the line `board step` while the state is not empty.

`tsx-autoupdate post-update` runs the function once, by hand, with `TSX_UPDATE_RESTART=1`. It shows the output on the terminal and in the log, and it never restarts the panel. After status 0 the state is empty and "restart required" is set: Install (`tsx-autoupdate now`) or `reboot` restarts the panel. After status 1 during a hold, the hold and the restart block stay. Use it after a hold, when the cause is clear, and after a plain `apk upgrade`.

A board can also define `tsx_board_update_status`. It prints a line when the boot state of the board does not match the installed packages (for example a kernel from a plain `apk upgrade`). `tsx-autoupdate status` shows it as the line `boot`.

### The restart decision

`tsx-autoupdate` tells the board functions if the install needs a restart. Before each call it sets the shell variable `TSX_UPDATE_RESTART` to `1` or `0`. With `1` the restart follows a good step, when `AUTO_RESTART` and the window allow it (else "restart required" stays). The variable is never exported. A value from the environment is dropped when `tsx-autoupdate` starts. So a board can tell the decision from an exported value: the board of the UC-P10 counts an exported value, or no value (an older `tsx-autoupdate`), as `1`.

| Call | `TSX_UPDATE_RESTART` |
|---|---|
| `tsx_board_pre_update` | `1` when a pending package needs a restart (the restart rule; on a board that opts in, also [by files](#the-restart-class-by-files)), or when the board step of an earlier install is not done (`owed`, `retry 1`). Else `0`. |
| `tsx_board_post_update` after `apk upgrade` | The value of the pre hook. Or `1` when `apk upgrade` changed, added or removed a package that needs a restart although the check did not list it (for example, the index changed between the check and the install). `tsx-autoupdate` compares `apk info -v` before and after `apk upgrade`: a line in only one of the two lists is a change (a package that apk replaces with the same version is not seen). An empty list after it counts as such a change. |
| `tsx_board_post_update` in a new try with nothing pending, and in `tsx-autoupdate post-update` | Always `1`. |

So the post hook never gets `0` when the pre hook got `1`. A board that does its work only at `1` finishes in the post hook what it started in the pre hook.

With `1` after an unlisted package (the safety net), the restart follows a good step, as for a listed package: `restart_required` is set, and the panel restarts when `AUTO_RESTART` and the window allow it. A failed step stops the restart as always (`retry 1` or `hold N`). After a failed `apk upgrade` the panel does not restart, as before.

With `0`, a board with A/B boot (the UC-P10, `docs/boot-control.md` of uc-pxx-linux) arms nothing and writes no boot partition: the install is a plain `apk upgrade`, as on a plain Alpine system, and the unit does not restart.

The compare of the installed packages runs only on a board with a board hook. A board without hooks keeps the decision of the check alone, as before.

### The restart class by files

The name rule (the kernel, musl, openrc, busybox, `tsx-*` and the packages of the board prefix) is a floor. A board with a board hook can also set `TSX_RESTART_BY_FILES=on` in `board.sh` (owner 2026-11-20 for the UC-P10: "Dynamic, by files"). Alpine has no way for a package to ask for a restart, so `tsx-autoupdate` looks at the files. When the name rule gives no restart and no board step is open, the install, before the pre hook:

1. runs `/usr/local/libexec/tsx/tsx-restart-class --service "$TSX_BOOT_PATH_SERVICES" owned NAME...` (python3, read only): when an installed version already owns a file of the boot path, the decision is 1 and nothing is fetched;
2. else fetches the pending packages by name: `apk fetch --timeout 20 -o /var/lib/tsx/autoupdate/fetch NAME...` (the folder of the state, on `/data` on a panel with tsx-data; it is removed after the decision, and at the next boot after a power loss). So these packages are downloaded twice: once here, once by `apk upgrade`. apk-tools 3 (3.0.9) refuses a version in `apk fetch` (`NAME=VERSION`, `NAME~VERSION`, `NAME>=VERSION`: "unable to select package"), and `apk fetch NAME` takes the best version of the repositories, which is not always the version that `apk upgrade` installs (for example when the world holds `NAME<3`). So the folder must then hold exactly the file `NAME-VERSION.apk` of each pending version (the version of the check) and nothing else; a missing file, another version or one more file gives the decision 1 (the log names the file), and the classifier does not run;
3. runs `tsx-restart-class --service "$TSX_BOOT_PATH_SERVICES" decide FOLDER NAME=VERSION...`.

The exit status of the classifier is the decision: 10 means `0` (no restart); any other status (1, an error, a crash) means `1`. Its output (one line for each package and a last line `decision N`) goes to the log only.

The classifier computes the boot path of the running system: `/sbin/init`, `/etc/inittab` and its programs, OpenRC, every service of the `sysinit` and `boot` runlevels and of `TSX_BOOT_PATH_SERVICES` (default-runlevel services that the board names, for example the one that marks the boot) with their `/etc/init.d` and `/etc/conf.d` files and the programs that they name (on purpose more than they need: every absolute path and every word that is a program in `PATH`; a script that the boot path runs is read the same way), `/etc/fstab`, `/etc/rc.conf`, `/etc/modules`, `/etc/sysctl.conf`, the mount, fsck, modprobe and depmod tools, the musl loader, the folders `/lib/modules`, `/lib/firmware`, `/boot`, `/etc/runlevels/sysinit`, `/etc/runlevels/boot`, `/etc/init.d`, `/etc/conf.d` (every service file), the udev folders (`/etc/udev`, `/lib/udev`), `modprobe.d`, `modules-load.d` and `sysctl.d` (under `/etc`, `/lib` and `/usr/lib`), and the shared libraries of all these programs, transitively (`DT_NEEDED` and `PT_INTERP`, read from the ELF files; no program runs). Symlinks of folders are resolved (a `/usr` merge). A pending package is of the restart class when its installed version owns a file of the boot path (this covers a new version that removes the file), when a file of the new version (the file list of the fetched `.apk`) is on the boot path or under one of its folders, when it declares itself (a file under `usr/share/tsx/restart-class/`), when the new version has an install script (`.pre-install`, `.post-install`, `.pre-upgrade`, `.post-upgrade`, `.trigger`, …) and is not on the reviewed script allowlist (empty: owner 2026-11-20, "packages that run install scripts or triggers count as restart class unless on a reviewed allowlist"), when a file of the new version fires an installed apk trigger (`/lib/apk/db/triggers`) whose owner is not on the reviewed trigger allowlist (busybox's applet links, ca-certificates, dbus, glib, fontconfig, shared-mime-info, desktop-file-utils, gtk-update-icon-cache, gdk-pixbuf, hicolor-icon-theme: caches that the boot does not read; kmod's depmod or eudev's rules trigger counts), or when an install script of the new version names the boot setup (`rc-update`, `/etc/runlevels`, `/etc/inittab`, `/etc/init.d`, `/etc/conf.d`, `/lib/modules`, `/boot`, `mkinitfs`, `/etc/fstab`, `/etc/rc.conf`, `/etc/modules`, `modprobe.d`, `modules-load.d`, `/etc/udev`, `depmod`, `sysctl`). A file name with a line break counts too. `/proc`, `/sys`, `/dev`, `/run` and `/tmp` are never read.

Any doubt gives the restart class for the whole install: a failed fetch, a fetch folder that does not hold exactly `NAME-VERSION.apk` of each pending version, a missing or unreadable `.apk`, a `.apk` of another name or version, a classifier that is missing or exits with another status than 10, an ELF file of the boot path that cannot be read, or no installed database. A tagged world entry (`NAME@tag`) always gives `1`: the pending name then holds the tag, so the classifier knows no such package and `apk fetch` finds none. The decision goes to both hooks (`TSX_UPDATE_RESTART`) and to the restart, as for the name rule. `tsx-restart-class boot-owners` prints, read only, the installed packages that own a file of the boot path.

The safety net counts more on such a board: a package that `apk upgrade` changed, added or removed although it was not pending (so the classifier did not see it) gives `1`, and so does an inspected package that `apk upgrade` installed in another version than the one the classifier read, or removed (an index that changed between the fetch and the upgrade, for example a repository that failed at the check and came back).

`reboot_pending` of the check (the line "Restart needed after install" in Home Assistant) is still the name rule: the files are known only at the install.

Cost, measured on the RC-10d base of the UC-P10 on an x86 build host: the boot path has 536 files from 27 services, and 82 of the 144 installed packages own a part of it (the C library and the loader, busybox, OpenRC, eudev, e2fsprogs, util-linux libraries, kmod, lvm2, zlib, zstd, OpenSSL, curl, python3, chrony, openssh, every `-openrc` and `-udev` subpackage, the tsx and uc-pxx packages, …). Computing it took 0.3 s. Listing chromium (150 MB) took 1.1 s more. On the panel's CPU, expect about ten times that.

### One run at a time

`tsx-autoupdate now`, the scheduled run, `tsx-autoupdate check` and `tsx-autoupdate post-update` take the lock `/run/tsx/autoupdate.lock` (`flock`, without a wait). When another run holds it, the new run logs "another tsx-autoupdate run is active" and ends. `post-update` then exits with 1, the others with 0. So no run restarts the panel in the middle of the `apk upgrade` of another run. `apk` and the board functions do not get the descriptor of the lock, so a program that they leave behind cannot keep it. The lock covers the part that reads and writes the state, installs, runs a board step or restarts. The `apk update` of `now`, of the scheduled run and of `check` runs before it, under a second lock, `/run/tsx/autoupdate-apk.lock` (also without a wait): one `apk update` at a time, and none while another run holds `/run/tsx/autoupdate.lock`. While `apk update` waits for the network, `/run/tsx/autoupdate.lock` is free (a program such as the step 2 of uc-pxx takes it then), and a run that finds it held after its `apk update` ends with a line on stderr (it writes nothing to the log or the state, which that program may copy). `apk update` holds the database lock of `apk` while it runs, so this order also keeps it away from the `apk upgrade` of another run. The commands `refresh`, `boot`, `status`, `get` and `healthcheck` take no lock. A panel without `flock` runs without the locks.

### Restart block

On a board with `tsx_board_post_update`, `tsx-autoupdate` writes `/run/tsx/restart-block` at each status write: `busy` while an install with the function runs, `hold N` during a hold, and `hold retry 1` or `hold owed` while the step is not done (owner 2026-11-20: no restart before the step is done; a restart then could boot a state that the step did not prepare). `hold owed` holds also during an install with the function (the field is `owed` from the start of `apk upgrade`), and after a run that died without a boot (a stale `in_progress`); `busy` remains only for `tsx-autoupdate post-update` by hand from an empty state. Every `tsx-panelctl` blocks a first line that starts with `hold`. Without a reason it removes the file. The command `reboot` of `tsx-panelctl` (the Restart button of Home Assistant and of the panel) then restarts nothing and logs the reason. `busy` counts only while a run holds the lock, so a file that a killed run left behind blocks nothing. On the console, `tsx-panelctl reboot --force` restarts anyway. A board without the function has no such file, and its restart works as before (except during a STOP hold, below).

### STOP holds

A program outside `tsx-autoupdate` (the owner) can stop every install and restart until a person checks the panel. Example: step 2 of the mainline install on the UC-P10 (owner `step2`), when its check after the restart finds a change.

- `tsx-autoupdate stop-hold set OWNER REASON...` sets the hold. `OWNER` is 1 to 32 characters of `a-z`, `0-9` and `-` (not first). `REASON` becomes one line of at most 200 characters. The hold is the file `/var/lib/tsx/autoupdate/holds/OWNER` (lines `owner`, `set` and `reason`). It is written to a temporary file, synced and renamed, so it stays across a power loss and a boot. Exit 0 only when the file reads back and `/run/tsx/restart-block` says the STOP. Exit 1: not done (the message says what is in place). Exit 2: a usage error. A second `set` of the same owner replaces the reason. The reason keeps only printable ASCII (other bytes become `?`).
- `tsx-autoupdate stop-hold clear OWNER` ends the hold of `OWNER`. Only a person runs it, after a check of the panel. Exit 1 when `OWNER` has no hold. For an entry whose name is not a valid owner, the texts say `NAME as tsx-autoupdate stop-hold list shows it`.
- `tsx-autoupdate stop-hold list` prints one line `stop-hold OWNER set TIME reason TEXT` for each hold. Exit 1 when there is none.

`set` and `clear` take no lock (the owner may hold `/run/tsx/autoupdate.lock`). While any file is in `/var/lib/tsx/autoupdate/holds`:

- No install starts: `tsx-autoupdate now` (Install) and the scheduled run log the STOP and stop. No board step starts: `tsx-autoupdate post-update` exits with 1. An install that already runs when the hold is set ends as it would, with its board step, but its restart is refused.
- Nothing restarts the panel: not the restart after an install (also a STOP that was set while the install ran), not Install with "restart required", not the scheduled restart. `tsx-panelctl reboot` (the Restart button) refuses on every board. It reads the folder itself, and `/run/tsx/restart-block`, which is `hold stop OWNER` with a line `reason TEXT`. The status write of every command (`check`, `refresh`, `boot` and the others) writes it again and never removes it. On the console, `tsx-panelctl reboot --force` restarts anyway.
- Home Assistant shows the title `STOP: check the panel`, the latest version `<release> (stopped)` (or the pending packages), and notes with the owner, the reason and what to do. `tsx-autoupdate status` shows the line `STOP hold` first.

No command of `tsx-autoupdate` ends a STOP hold by itself: not a status write, a boot, an install or `post-update`. A STOP hold does not change the board step state (`post_update`): a board-step hold stays and ends as before, after the STOP hold is cleared.

## Restart rule

These packages need a restart of the panel after the install. The rule applies to an upgrade and to a new package.

- The kernel package of the board family: `PREFIX-kernel*`. `PREFIX` is `TSX_PKG_PREFIX` of the board file. Without that value, it is `tsx-<family>` (`TSX_FAMILY` of the board file). The kernel package of another family needs no restart.
- `linux*`, `musl*`, `openrc*` and `busybox*`.
- Every other `tsx-*` package and every `PREFIX-*` package, except `tsx-keys` (a public key) and `tsx-ledbar-fw` (a tool). An upgrade of `tsx-ledbar-fw` never loads the LED bar: see [LED bar image](#led-bar-image). A running service keeps the code that it started with until it starts again.

## LED bar image

The package `tsx-ledbar-fw` can hold a newer firmware image for the LED bar. An upgrade never loads it, also not in the update window. A load that stops half way, for example by a power loss, can leave a bar that USB cannot recover. When the panel is set up for the TSX-LEDBAR firmware and the bar does not run the packaged version, the upgrade writes `/data/tsx/ledbar-fw.pending`. `tsx-autoupdate status` then shows the line `LED bar image`. To load the image, run `tsx-ledbar-fw-install` by hand. Run `tsx-ledbar-fw-install --status` to see the bar and the packaged image.

## Health check

Before an update restart, `tsx-autoupdate` writes `/var/lib/tsx/autoupdate/reboot-marker`. The marker also records whether the panel app had a Home Assistant connection. About 90 seconds after the next start of the service, `tsx-autoupdate healthcheck` checks the panel and removes the marker.

| Panel | The check |
|---|---|
| Kiosk (`/etc/init.d/kiosk` exists) | The `kiosk` service runs and the page of `KIOSK_URL` answers with an HTTP status below 500. |
| Panel app (`/etc/init.d/tsx-panel-app` exists and the service is in a runlevel) | The `tsx-panel-app` service runs. The process in `/run/tsx/panel-app.state` runs and drew its first frame. If the app had Home Assistant before the restart, it connected again. The check waits for this at most `HEALTH_TIMEOUT` seconds. |
| Neither | No check. The result is OK. |

The result is `OK` or `FAILED: REASON`. After a failure, each scheduled run checks again. The status shows `checking` while the check runs. A panel with no update restart shows no result.

The panel app writes `/run/tsx/panel-app.state` at its start, at its first frame and at each change of the Home Assistant connection:

| Key | Value |
|---|---|
| `pid` | The process ID of the app |
| `started` | The start time (epoch seconds) |
| `first_frame` | The time of the first frame on the screen (epoch seconds), 0 before it |
| `ha_connected` | The time of the first Home Assistant connection (epoch seconds), 0 before it |
| `ha` | `on` while Home Assistant is connected, else `off` |

## Commands and files

| Command | Function |
|---|---|
| `tsx-autoupdate` | One scheduled run: check, then install if the mode, the window and the screen allow it |
| `tsx-autoupdate now` | Check and install at once, in both modes. With nothing to install and "restart required", it restarts the panel. |
| `tsx-autoupdate check` | Check only |
| `tsx-autoupdate refresh` | Write the status files again from the saved state and the settings. It calls no `apk`. |
| `tsx-autoupdate boot` | Record the running release. The service calls it at each boot. |
| `tsx-autoupdate get mode\|auto-restart` | Print a setting |
| `tsx-autoupdate post-update` | Run the board step after an install (`tsx_board_post_update`) again, by hand. It never restarts the panel, and it sets "restart required" after a good step. See [Board hooks](#board-hooks). |
| `tsx-autoupdate stop-hold set OWNER REASON...`, `stop-hold clear OWNER`, `stop-hold list` | Set, end (a person only) or list a STOP hold. See [STOP holds](#stop-holds). |
| `tsx-autoupdate status` | The STOP hold (if one is set), the mode, the versions, the pending packages, "restart required", the last install, the health result, the repository state and, when one waits, a newer LED bar image |

| File | Contents |
|---|---|
| `/run/tsx/update.json` | The status (a copy is in `/var/lib/tsx/autoupdate`) |
| `/run/tsx/update-ha-state.json` | The status for the Home Assistant entity Update, and the fields `restart_required`, `mode` and `auto_restart` |
| `/run/tsx/update.state` | The same values as `key value` lines for the panel app and `tsx-panelctl`: `installed`, `latest`, `title`, `summary` (one line, `\n` for a newline), `in-progress`, `restart-required`, `mode`, `auto-restart` |
| `/run/tsx/autoupdate.conf` | The override that `tsx-config apply` writes from `panel.conf` |
| `/run/tsx/autoupdate.lock`, `/run/tsx/autoupdate-apk.lock` | The two locks (see [One run at a time](#one-run-at-a-time)) |
| `/var/lib/tsx/autoupdate/holds/OWNER` | A STOP hold of `OWNER` (see [STOP holds](#stop-holds)) |
| `/var/log/tsx-autoupdate.log` | The log |

If only the repositories of this project (`APK_URL`) are unreachable, the status shows a warning and the Alpine updates still install. An unreachable Alpine repository stops the install.

## Test packages (the testing channel)

The apk repository has a testing tree next to the normal one. It has everything that the normal tree has, and the packages that are still being tested. To make a panel use it, set `APK_URL` to the testing address and apply it:

```
tsx-config set APK_URL https://tsx-aports.unexceptional.net/testing
tsx-config apply
```

`tsx-config apply` then lists `https://tsx-aports.unexceptional.net/testing/<alpine-branch>/common` and `https://tsx-aports.unexceptional.net/testing/<alpine-branch>/<category>` first in `/etc/apk/repositories`. The next `tsx-autoupdate` check or `apk upgrade` installs the test packages. To go back, run `tsx-config unset APK_URL` and `tsx-config apply`. Packages that were installed from testing stay until a newer version of the normal tree replaces them. See the README of tsx-aports ("Testing channel").
