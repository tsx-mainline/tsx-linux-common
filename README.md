# tsx-linux-common

The software that every TSX panel family shares: the base services, the rescue screen, the boot splash, the kiosk, the setup page, the Home Assistant layer, the front buttons, the USB LED bar tools and the automatic update. Each panel family keeps its board files in its own repo.

## Documentation

| Page | Contents |
|---|---|
| [docs/index.md](docs/index.md) | The list of pages. |
| [docs/layout.md](docs/layout.md) | The directories, the packages, the services, the board interface and the tests. Read it to build a package or to port the software to a new board. |
| [docs/bench.md](docs/bench.md) | `tsx-bench`: the speed test of a panel (CPU, memory, sustained load, storage, browser, network) and `tsx-bench-compare`, which compares the result files of several panels. The run prints a score. |
| [docs/autoupdate.md](docs/autoupdate.md) | The automatic update: the modes auto and manual, automatic restart, the window, the idle screen, the restart rule and the health check after an update restart. |
| [docs/adaptive-brightness.md](docs/adaptive-brightness.md) | The learning brightness curve, its settings and its limits. |
| [docs/buttons.md](docs/buttons.md) | The board layer and the user file of the front keys, what a key press does and the key LEDs. |
| [docs/esphome.md](docs/esphome.md) | The two services of the Home Assistant device, the fixed entity keys and the plugins of a board. |
| [docs/kiosk-hooks.md](docs/kiosk-hooks.md) | The `kiosk.d` folder, with which a board changes the renderer choice and the browser flags. |
| [docs/ledbar.md](docs/ledbar.md) | The USB RGB LED bar: the tools, the settings, the bootloader recovery, the effects, the 16 LEDs and the LED map. |
| [docs/panel-app.md](docs/panel-app.md) | The native Home Assistant card screen (ESPHome and LVGL) and its JSON layout format. Experimental. |
| [docs/security.md](docs/security.md) | The users and groups of the services, the root helpers and their commands, and the services that stay root. |
| [docs/sensors.md](docs/sensors.md) | `tsx-sensors`: the light sensor to brightness and presence daemon in Rust. A first version. |
| [docs/sendspin.md](docs/sendspin.md) | The Sendspin player for Music Assistant: the key `SENDSPIN`, the audio path and the volume. |
| [docs/wake-words.md](docs/wake-words.md) | The built-in wake words of the voice satellite, and how to add a custom wake word model. |

## Repository layout

| Directory | Package |
|---|---|
| `base/` | tsx-base |
| `kiosk/` | tsx-kiosk |
| `setup/` | tsx-setup |
| `sendspin/` | tsx-sendspin |
| `sensors/` | tsx-sensors (Rust, no package yet) |
| `ha/` | tsx-ha |
| `buttons/` | tsx-buttons |
| `autoupdate/` | tsx-autoupdate |
| `bench/` | tsx-bench (and the host tool `tsx-bench-compare`) |
| `ledbar/` | tsx-ledbar |
| `rescue/` | tsx-rescue-ui |
| `splash/` | tsx-splash |
| `panel-app/` | tsx-panel-app |
| `tests/` | The host tests. Run `tests/run-all.sh`. |
| `ci/` | `lint.sh`, `check-generic.sh` (no family name outside `docs/`) and the other CI checks. Run `ci/lint.sh` and `ci/check-generic.sh`. |

## License

GPL-2.0-or-later. See [LICENSE](LICENSE).
