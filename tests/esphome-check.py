#!/usr/bin/env python3
"""Client-side checks for tests/test-esphome.sh: connects to the
tsx-esphome standalone server under test with aioesphomeapi (the same client
library Home Assistant's ESPHome integration uses) and exercises the panel
entity list of the panel: list entities, toggle the LED bar
light, set the kiosk URL text, receive a key-press event.

  esphome-check.py PORT [--key BASE64] [--name N] [--friendly F] [--voice] [--bare] [--keys FILE]

--key connects with ESPHome's noise encryption (HA_API_KEY), --voice also
requires the voice satellite's own entities (esphome-lva-harness.py).
--bare: a panel without front keys, an LED bar or an eMMC that reports its
wear: those entities must be absent, and their checks are skipped.
--keys FILE: write one line "<object id> <key>" for each entity and
"action:<name> <key>" for each action (tsx_panel/keys.py).
"""
import argparse
import asyncio
import sys

from aioesphomeapi import APIClient
from aioesphomeapi.model import UpdateCommand


async def main(args) -> int:
    client = APIClient("127.0.0.1", args.port, None, noise_psk=args.key)
    await client.connect(login=False)
    try:
        info = await client.device_info()
        assert info.name == args.name, info.name
        assert info.friendly_name == args.friendly, info.friendly_name
        print(f"OK: device name {info.name!r}, friendly name {info.friendly_name!r}"
              f" ({'noise-encrypted' if args.key else 'plaintext'})")

        entities, services = await client.list_entities_services()
        by_id = {e.object_id: e for e in entities}
        if args.keys:
            with open(args.keys, "w", encoding="utf-8") as fobj:
                fobj.writelines(f"{e.object_id} {e.key}\n" for e in entities)
                fobj.writelines(f"action:{s.name} {s.key}\n" for s in services)
        want = {
            "screen", "backlight", "kiosk_url",
            "reload_page", "reboot", "cpu_temp", "last_boot", "ip_address",
            "touched_recently", "update", "blank_timeout",
            "restart_required", "update_mode", "auto_restart",
            "verbose_boot", "dark_mode",
        }
        optional = {"ledbar", "key_leds", "key_leds_screen_off", "key_power", "key_home",
                    "emmc_life_a", "emmc_life_b", "emmc_eol", "rescue_problem"}
        if not args.bare:
            want |= optional
        if args.voice:
            want |= {"mute", "thinking_sound", "linux_voice_assistant_media_player"}
        missing = want - by_id.keys()
        assert not missing, f"missing entities: {missing}"
        if args.bare:
            extra = optional & by_id.keys()
            assert not extra, f"entities for hardware this panel does not have: {extra}"
        print(f"OK: {len(entities)} entities, all expected object_ids present"
              + (" (no LED bar, key LEDs, key events or eMMC health)" if args.bare else ""))

        states = {}
        got_state = asyncio.Event()

        def on_state(state):
            states[state.key] = state
            got_state.set()

        client.subscribe_states(on_state)
        await asyncio.sleep(0.5)

        if not args.bare:
            client.light_command(
                key=by_id["ledbar"].key, state=True, rgb=(1.0, 0.0, 0.0), brightness=1.0, color_mode=35,
            )
            await asyncio.sleep(0.5)
            light_state = states.get(by_id["ledbar"].key)
            assert light_state is not None and light_state.state and light_state.red == 1.0, light_state
            print("OK: LED bar light toggled on (red)")

            def state(oid):
                return states.get(by_id[oid].key)

            assert state("emmc_life_a").state == 10.0 and state("emmc_life_b").state == 20.0, (state("emmc_life_a"), state("emmc_life_b"))
            assert state("emmc_eol").state == "normal", state("emmc_eol")
            assert all(by_id[o].entity_category == 2 for o in ("emmc_life_a", "emmc_life_b", "emmc_eol"))
            assert state("rescue_problem").state is True and by_id["rescue_problem"].device_class == "problem", state("rescue_problem")
            assert by_id["rescue_problem"].entity_category == 2
            print("OK: a failed repair of the rescue system is a problem (diagnostic entity)")
            print("OK: eMMC life used 10 / 20 %, end of life normal (diagnostic entities)")

        text_state = states.get(by_id["kiosk_url"].key)
        assert text_state is not None and text_state.state == "https://ha.example.org/configured", text_state
        print("OK: kiosk URL reports the configured URL, not the live page")

        client.text_command(key=by_id["kiosk_url"].key, state="https://ha.example.org/lovelace/0")
        await asyncio.sleep(0.5)
        text_state = states.get(by_id["kiosk_url"].key)
        assert text_state is not None and text_state.state == "https://ha.example.org/lovelace/0", text_state
        print("OK: kiosk URL text set")

        bl = by_id["backlight"]
        assert (bl.min_value, bl.max_value, bl.unit_of_measurement) == (1, 100, "%"), bl
        print("OK: the backlight number is in percent, 1 to 100")
        client.number_command(bl.key, 50.0)
        await asyncio.sleep(0.5)
        print("OK: backlight number sent (50 %, test-esphome.sh checks the brightness file)")

        orient = by_id.get("orientation")
        assert orient is not None, "no orientation select"
        assert list(orient.options) == ["landscape", "portrait", "landscape-flipped", "portrait-flipped"], orient.options
        o_state = states.get(orient.key)
        assert o_state is not None and o_state.state == "landscape", o_state
        client.select_command(orient.key, "portrait")
        await asyncio.sleep(0.5)
        o_state = states.get(orient.key)
        assert o_state is not None and o_state.state == "portrait", o_state
        client.select_command(orient.key, "sideways")
        await asyncio.sleep(0.5)
        o_state = states.get(orient.key)
        assert o_state is not None and o_state.state == "portrait", o_state
        print("OK: orientation select: four options, reported landscape, set portrait, 'sideways' refused")

        bt_state = states.get(by_id["blank_timeout"].key)
        assert bt_state is not None and bt_state.state == 120.0, bt_state
        client.number_command(by_id["blank_timeout"].key, 600.0)
        await asyncio.sleep(0.5)
        bt_state = states.get(by_id["blank_timeout"].key)
        assert bt_state is not None and bt_state.state == 600.0, bt_state
        print("OK: blank timeout reported (120 s) and set (600 s, test-esphome.sh checks tsx-config)")

        vb_state = states.get(by_id["verbose_boot"].key)
        assert vb_state is not None and not vb_state.state, vb_state
        client.switch_command(key=by_id["verbose_boot"].key, state=True)
        await asyncio.sleep(0.5)
        vb_state = states.get(by_id["verbose_boot"].key)
        assert vb_state is not None and vb_state.state, vb_state
        print("OK: verbose boot switch reported off, then set on (test-esphome.sh checks tsx-config)")

        # Last boot replaces Uptime: a timestamp that does not change while the panel runs
        assert "uptime" not in by_id, "the sensor Uptime is gone (Last boot replaces it)"
        lb = by_id["last_boot"]
        assert lb.name == "Last boot" and lb.device_class == "timestamp", lb
        lb_state = states.get(lb.key)
        import re as _re
        assert lb_state is not None and _re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\+00:00", lb_state.state), lb_state
        print("OK: Last boot is a timestamp (%s), the sensor Uptime is gone" % lb_state.state)

        touched = states.get(by_id["touched_recently"].key)
        assert touched is not None and touched.state, touched
        print("OK: touched recently is on (last-input a moment ago)")

        update_state = states.get(by_id["update"].key)
        assert update_state is not None, "no initial state for the update entity"
        assert update_state.current_version == "abc123", update_state
        assert update_state.latest_version == "abc123+1pending", update_state
        assert update_state.release_summary == "pkg1 (1.0 -> 1.1)", update_state
        assert not update_state.in_progress and not update_state.missing_state, update_state
        print("OK: update entity reports tsx-autoupdate's status (installed/latest/release_summary)")

        client.update_command(key=by_id["update"].key, command=UpdateCommand.INSTALL)
        await asyncio.sleep(0.5)
        print("OK: update entity Install sent (test-esphome.sh checks tsx-autoupdate ran)")

        # the update settings: names, options, the values of the update state file, and the commands
        assert "restart" not in by_id, "the button must keep the object id reboot"
        assert by_id["reboot"].name == "Restart" and by_id["reboot"].icon == "mdi:restart", by_id["reboot"]
        assert by_id["restart_required"].name == "Restart required", by_id["restart_required"]
        assert by_id["auto_restart"].name == "Automatic restart", by_id["auto_restart"]
        assert by_id["update_mode"].name == "Update mode" and list(by_id["update_mode"].options) == ["auto", "manual"], by_id["update_mode"]
        print("OK: Restart button (object id reboot), Restart required, Update mode (auto, manual), Automatic restart listed")
        rr_state = states.get(by_id["restart_required"].key)
        assert rr_state is not None and rr_state.state, rr_state
        um_state = states.get(by_id["update_mode"].key)
        assert um_state is not None and um_state.state == "manual", um_state
        ar_state = states.get(by_id["auto_restart"].key)
        assert ar_state is not None and not ar_state.state, ar_state
        print("OK: restart required on, update mode manual, automatic restart off (from the update state file)")
        client.select_command(by_id["update_mode"].key, "auto")
        await asyncio.sleep(0.3)
        client.select_command(by_id["update_mode"].key, "sometimes")
        client.switch_command(key=by_id["auto_restart"].key, state=True)
        await asyncio.sleep(2.5)   # the poll runs twice: the new values stay
        um_state = states.get(by_id["update_mode"].key)
        assert um_state is not None and um_state.state == "auto", um_state
        ar_state = states.get(by_id["auto_restart"].key)
        assert ar_state is not None and ar_state.state, ar_state
        print("OK: update mode set to auto ('sometimes' refused) and automatic restart set on, and both stay")
        client.button_command(by_id["reboot"].key)
        await asyncio.sleep(0.5)
        print("OK: Restart button pressed (test-esphome.sh checks reboot ran)")

        # the dark mode of the browser: a switch, and a command that persists KIOSK_DARK
        assert by_id["dark_mode"].name == "Dark mode" and by_id["dark_mode"].icon == "mdi:theme-light-dark", by_id["dark_mode"]
        dm_state = states.get(by_id["dark_mode"].key)
        assert dm_state is not None, dm_state
        print("OK: Dark mode listed (state %s)" % ("on" if dm_state.state else "off"))
        if not args.bare:
            # A server that an earlier run of this script used can hold a value for 10 s.
            # So set it off first, and wait for the state.
            client.switch_command(key=by_id["dark_mode"].key, state=False)
            await asyncio.sleep(0.5)
            dm_state = states.get(by_id["dark_mode"].key)
            assert dm_state is not None and not dm_state.state, dm_state
            client.switch_command(key=by_id["dark_mode"].key, state=True)
            await asyncio.sleep(2.5)   # the poll runs twice: the new value stays
            dm_state = states.get(by_id["dark_mode"].key)
            assert dm_state is not None and dm_state.state, dm_state
            print("OK: Dark mode set off, then on, and it stays (test-esphome.sh checks KIOSK_DARK and the kiosk restart)")

        # test-esphome.sh rewrites the fixture's buttons.state "last" line
        # after this point, to simulate a front-key press. Give the daemon's
        # 1 s poll loop a couple of ticks to notice it.
        if not args.bare:
            key_state = None
            for _ in range(40):
                await asyncio.sleep(0.25)
                key_state = states.get(by_id["key_home"].key)
                if key_state is not None:
                    break
            assert key_state is not None and key_state.event_type == "long", key_state
            print("OK: key_home press received as an event (long)")
    finally:
        await client.disconnect()
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("port", type=int)
    parser.add_argument("--key")
    parser.add_argument("--name", default="test-panel")
    parser.add_argument("--friendly", default="Test-Panel")
    parser.add_argument("--voice", action="store_true")
    parser.add_argument("--bare", action="store_true")
    parser.add_argument("--keys", help="write the keys of the entities and actions to this file")
    sys.exit(asyncio.run(main(parser.parse_args())))
