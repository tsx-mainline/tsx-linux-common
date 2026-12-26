# board.sh of the made-up test board "fake". No real hardware is behind it.
# The tests of this repo use it in place of a real board file. Every value
# differs from the values of the real families on purpose. So a test fails
# when shared code still has a family value built in.
#
# The file follows the board interface (docs/layout.md "Board interface").
# A value that is in the environment wins. A test can change a value that way.
#
# The folders config.d and esphome.d hold the fake plugins for the loader
# tests (docs/layout.md "Plugin folders"). A test copies a folder and sets
# the test hook of the loader to the copy.
#
# Test hooks of this board:
#   TSX_MAC_DEV         a plain file with the MAC on its first line
#                       (default /etc/tsx/fake-mac)
#   TSX_FAKE_NO_MAC     any value: the board gives no MAC
#   TSX_CONFIG_RELOAD   the services that tsx-config apply reloads when the
#                       sensor settings change (default "fakesvc1 fakesvc2")
#   TSX_FAKE_PRE_UPDATE a file: the board then has tsx_board_pre_update. It
#                       appends the number of "APK upgrade" lines of the file
#                       TSX_FAKE_PRE_UPDATE_PEEK to the file and exits with
#                       TSX_FAKE_PRE_UPDATE_RC (default 0)
#   TSX_FAKE_POST_UPDATE a file: the board then has tsx_board_post_update.
#                       It appends a line "N P" to the file: N is the number
#                       of apk upgrade lines (not --simulate) of the file
#                       TSX_FAKE_PRE_UPDATE_PEEK, P is the field in_progress
#                       of the status file TSX_FAKE_POST_UPDATE_FIELDS. It
#                       prints one line and exits with TSX_FAKE_POST_UPDATE_RC
#                       (default 0)
#                       With it the board also has
#                       tsx_board_post_update_meaning ("fake meaning N").
#                       TSX_FAKE_POST_UPDATE_SLEEP makes the hook wait that
#                       many seconds first.
#   TSX_FAKE_UPDATE_STATUS  a line: the board then has tsx_board_update_status,
#                       which prints it
#   TSX_PKG_PREFIX      not set here, so the default tsx-$TSX_FAMILY applies.
#                       A test sets it in the environment to try another prefix.

TSX_FAMILY=${TSX_FAMILY:-fake}
TSX_APK_CATEGORY=${TSX_APK_CATEGORY:-fake}
TSX_HA_MODEL=${TSX_HA_MODEL:-FAKE-100}
TSX_SOUND_CARD=${TSX_SOUND_CARD:-FakeCard}
TSX_DISPLAY_DRM=${TSX_DISPLAY_DRM:-fakedrm*}
TSX_RENDER_DRM=${TSX_RENDER_DRM:-fakedrm*}
TSX_DISPLAY_ENV=${TSX_DISPLAY_ENV-}
TSX_BT_CHIP=${TSX_BT_CHIP:-none}
TSX_BT_PROXY_DEFAULT=${TSX_BT_PROXY_DEFAULT:-on}
TSX_BT_MAC_SETTABLE=${TSX_BT_MAC_SETTABLE:-no}
TSX_MAC_SOURCE=${TSX_MAC_SOURCE:-fakefile}
TSX_MAC_DEV=${TSX_MAC_DEV:-/etc/tsx/fake-mac}
TSX_SERIAL_CONSOLE=${TSX_SERIAL_CONSOLE:-ttyFAKE0}
TSX_RENDER_ENV=${TSX_RENDER_ENV-}
TSX_BROWSER_GL_FLAGS=${TSX_BROWSER_GL_FLAGS-}
TSX_VOLUME_CMD=${TSX_VOLUME_CMD-}
TSX_VOLUME_FIXED_CMD=${TSX_VOLUME_FIXED_CMD-}
TSX_RESCUE_BACKLIGHT=${TSX_RESCUE_BACKLIGHT:-35}
TSX_CONFIG_RELOAD=${TSX_CONFIG_RELOAD-fakesvc1 fakesvc2}

# The board keeps no data in a store that needs a reader. The functions
# print fixed values, and the MAC comes from a plain file.
tsx_board_load() { :; }
tsx_board_probe() { return 0; }
tsx_board_model() { echo FAKE-100; }
tsx_board_stock_fw() { echo v7.3.1; }
tsx_board_unit_id() { echo fake-0001; }
tsx_board_hostname_hint() { :; }
tsx_board_mac_early() {
	[ -z "${TSX_FAKE_NO_MAC:-}" ] && [ -r "$TSX_MAC_DEV" ] || return 0
	_tb_m=$(head -n 1 "$TSX_MAC_DEV")
	echo "$_tb_m" | grep -qiE '^[0-9a-f]{2}(:[0-9a-f]{2}){5}$' && echo "$_tb_m"
	return 0
}
tsx_board_mac() { tsx_board_mac_early; }
tsx_board_mac_source() { echo "$TSX_MAC_SOURCE"; }
tsx_board_rescue_extra() { echo "board line   : fake"; }
# tsx_board_ledbar_map MODEL: the name of the LED map for the LED bar of the
# panel model, or nothing for the firmware default map. MODEL can be empty.
# FAKE-100 and its variants (for example FAKE-100-NC) use the map FAKE-LB.
tsx_board_ledbar_map() {
	case ${1:-} in
	FAKE-100|FAKE-100-*) echo FAKE-LB;;
	esac
}

# tsx_fake_restart_log HOOK: with TSX_FAKE_RESTART_LOG (a file), each hook
# writes one line "HOOK VALUE KIND": the restart decision TSX_UPDATE_RESTART
# that tsx-autoupdate set ("unset" when none) and whether it is exported
# ("exported") or a shell variable ("shell"). The fake board itself ignores
# the decision (as a board without A/B boot may).
tsx_fake_restart_log() {
	[ -n "${TSX_FAKE_RESTART_LOG:-}" ] || return 0
	case $(export -p 2>/dev/null) in *TSX_UPDATE_RESTART=*) _fb_k=exported;; *) _fb_k=shell;; esac
	echo "$1 ${TSX_UPDATE_RESTART-unset} $_fb_k" >> "$TSX_FAKE_RESTART_LOG"
}

# tsx_board_install_check: the optional read-only check before an install
# (TSX_FAKE_INSTALL_CHECK = its exit status). Only when a test asks for it.
if [ -n "${TSX_FAKE_INSTALL_CHECK:-}" ]; then
	tsx_board_install_check() { echo "fake install check rc=$TSX_FAKE_INSTALL_CHECK"; return "$TSX_FAKE_INSTALL_CHECK"; }
fi

# tsx_board_pre_update: the optional hook that tsx-autoupdate runs before an
# install. The fake board has it only when a test asks for it.
if [ -n "${TSX_FAKE_PRE_UPDATE:-}" ]; then
	tsx_board_pre_update() {
		grep -c '^APK upgrade$' "${TSX_FAKE_PRE_UPDATE_PEEK:-/dev/null}" >> "$TSX_FAKE_PRE_UPDATE" || :
		tsx_fake_restart_log pre
		return "${TSX_FAKE_PRE_UPDATE_RC:-0}"
	}
fi

# tsx_board_post_update: the optional hook that tsx-autoupdate runs after
# apk upgrade. The fake board has it only when a test asks for it.
if [ -n "${TSX_FAKE_POST_UPDATE:-}" ]; then
	tsx_board_post_update() {
		_fb_n=$(grep -cE '^APK upgrade( --force-missing-repositories)?$' "${TSX_FAKE_PRE_UPDATE_PEEK:-/dev/null}")
		_fb_p=$(sed -n 's/^in_progress //p' "${TSX_FAKE_POST_UPDATE_FIELDS:-/dev/null}" 2>/dev/null)
		[ -z "${TSX_FAKE_POST_UPDATE_SLEEP:-}" ] || sleep "$TSX_FAKE_POST_UPDATE_SLEEP"
		echo "$_fb_n ${_fb_p:-?}" >> "$TSX_FAKE_POST_UPDATE"
		tsx_fake_restart_log post
		echo "fake post-update hook rc=${TSX_FAKE_POST_UPDATE_RC:-0}"
		return "${TSX_FAKE_POST_UPDATE_RC:-0}"
	}
fi
if [ -n "${TSX_FAKE_POST_UPDATE:-}" ]; then
	tsx_board_post_update_meaning() { echo "fake meaning $1"; }
fi
if [ -n "${TSX_FAKE_UPDATE_STATUS:-}" ]; then
	tsx_board_update_status() { echo "$TSX_FAKE_UPDATE_STATUS"; }
fi
