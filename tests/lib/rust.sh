# rust.sh: does this host have a Rust toolchain for sensors/? Source it.
#   rust_ok    status 0 when cargo and rustc exist and rustc is new enough
#              for sensors/Cargo.toml. Else it prints the reason.
rust_ok() {
	command -v cargo >/dev/null 2>&1 || { echo "no cargo on this host"; return 1; }
	command -v rustc >/dev/null 2>&1 || { echo "no rustc on this host"; return 1; }
	rust_have=$(rustc --version | sed -n 's/^rustc \([0-9]*\)\.\([0-9]*\).*/\1 \2/p')
	rust_min=$(sed -n 's/^rust-version = "\([0-9]*\)\.\([0-9]*\)".*/\1 \2/p' sensors/Cargo.toml)
	read -r rust_hM rust_hm <<< "$rust_have"
	read -r rust_mM rust_mm <<< "$rust_min"
	[ "${rust_hM:-0}" -gt "$rust_mM" ] ||
		{ [ "${rust_hM:-0}" -eq "$rust_mM" ] && [ "${rust_hm:-0}" -ge "$rust_mm" ]; } ||
		{ echo "rustc is older than $rust_mM.$rust_mm"; return 1; }
}
