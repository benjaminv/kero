#!/bin/sh
# Installs the server build of Lys for the current user, without root, on
# Linux or macOS: kerod and the lys command in ~/.local/lib/lys, the
# command in ~/.local/bin, and kerod as a service of the user's (systemd's
# or launchd's), so that Lys on another machine shows this one's sessions
# (Settings › Hosts). Windows has install-server.ps1.
#
#   curl -fsSL https://raw.githubusercontent.com/benjaminv/lys/lys-v2/scripts/install-server.sh | sh
#   sh install-server.sh [--version 2.1.0] [--no-service] [--dry-run]
#   sh install-server.sh --uninstall
#
# The release workflow writes the version of its release in place of
# @VERSION@. $LYS_RELEASES names a mirror of the releases, as lys daemon
# update takes it.
set -eu

repo=benjaminv/lys
version='@VERSION@'
lib="$HOME/.local/lib/lys"
bin="$HOME/.local/bin"
# The file that tells an install of this script's, which updates itself.
marker=.lys-server

usage() {
	cat <<EOF
Usage: sh install-server.sh [--version VERSION] [--no-service] [--dry-run]
       sh install-server.sh --uninstall

Installs the server build of Lys in $lib, the lys command in $bin, and
runs the Lys server as a service: systemd's on Linux, launchd's on macOS
(--no-service: the Lys server starts as Lys connects). --uninstall removes them, and leaves your settings and data in
~/.config/lys.
EOF
}

fail() {
	echo "install-server.sh: $*" >&2
	exit 1
}

fetch() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL "$1"
	elif command -v wget >/dev/null 2>&1; then
		wget -qO- "$1"
	else
		fail "downloading Lys needs curl or wget"
	fi
}

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

# glibcVersion is this host's glibc, or nothing on a host that tells no
# GNU libc's version, as musl's does not.
glibcVersion() {
	v="$(getconf GNU_LIBC_VERSION 2>/dev/null | cut -d' ' -f2)"
	if [ -n "$v" ]; then
		echo "$v"
		return 0
	fi
	ldd --version 2>/dev/null | sed -n 's/.*(GNU libc) \([0-9][0-9.]*\)$/\1/p'
}

# glibcAtLeast reports whether version is at least major.minor, or true
# when version is no version to compare.
glibcAtLeast() { # version major minor
	major="${1%%.*}"
	minor=0
	case "$1" in
	*.*)
		minor="${1#*.}"
		minor="${minor%%.*}"
		;;
	esac
	[ -n "$major" ] || return 0
	[ -n "$minor" ] || minor=0
	case "$major$minor" in
	*[!0-9]*) return 0 ;;
	esac
	if [ "$major" -gt "$2" ]; then
		return 0
	fi
	if [ "$major" -lt "$2" ]; then
		return 1
	fi
	[ "$minor" -ge "$3" ]
}

# ours reports whether a path is a link to this install's lys.
ours() {
	[ -L "$1" ] && [ "$(readlink "$1")" = "$lib/lys" ]
}

uninstall() {
	if [ -x "$lib/lys" ]; then
		"$lib/lys" daemon uninstall-service >/dev/null 2>&1 || true
		"$lib/lys" daemon stop >/dev/null 2>&1 || true
	fi
	for link in "$bin/lys" "$HOME/.config/lys/bin/lys"; do
		if ours "$link"; then
			rm -f "$link"
		fi
	done
	rm -rf "$lib"
	echo "Removed Lys from $lib. Your settings and data stay in ~/.config/lys."
}

main() {
	service=1
	dry_run=0
	while [ $# -gt 0 ]; do
		case "$1" in
		--version)
			[ $# -ge 2 ] || fail "--version needs a version"
			version="${2#v}"
			shift
			;;
		--version=*)
			version="${1#--version=}"
			version="${version#v}"
			;;
		--no-service) service=0 ;;
		--dry-run) dry_run=1 ;;
		--uninstall)
			uninstall
			return
			;;
		-h | --help)
			usage
			return
			;;
		*)
			usage >&2
			exit 2
			;;
		esac
		shift
	done

	case "$(uname -s)" in
	Linux) os=linux ;;
	Darwin) os=darwin ;;
	*) fail "the server build of Lys is for Linux, macOS and Windows (install-server.ps1), not $(uname -s)" ;;
	esac
	[ "$(id -u)" != 0 ] || fail "run this as the user whose sessions Lys runs, not as root"
	case "$(uname -m)" in
	x86_64 | amd64) arch=amd64 ;;
	aarch64 | arm64) arch=arm64 ;;
	*) fail "Lys is not made for $(uname -m)" ;;
	esac
	# libghostty-vt, the terminal the sessions run in, is built for glibc
	# 2.28 (docs/remote.md#limits): a host before that takes a server
	# whose sessions fail to start with GLIBC_2.27 not found. A host that
	# tells no version, as musl's does not, is left to its sessions.
	if [ "$os" = linux ]; then
		v="$(glibcVersion)"
		if [ -n "$v" ] && ! glibcAtLeast "$v" 2 28; then
			fail "this host's glibc is $v: the server build of Lys needs 2.28 or later (docs/remote.md#limits)"
		fi
	fi
	case "$version" in
	@*) # This script, run from the repository: the latest release.
		# The newest tagged lys2-v: the repository also holds Lys 1.x's
		# releases (lys-v1.5.3), which ship no server.
		# Not a pre-release, as the app's updater offers none: a release's
		# "prerelease" comes after its "tag_name".
		version="$(fetch "https://api.github.com/repos/$repo/releases?per_page=50" | tr ',' '\n' | awk '
			/"tag_name": *"/ { t = $0; sub(/.*"tag_name": *"/, "", t); sub(/".*/, "", t) }
			/"prerelease": *false/ && t ~ /^lys2-v[0-9]/ { sub(/^lys2-v/, "", t); print t; exit }')"
		[ -n "$version" ] || fail "could not find Lys's latest release"
		;;
	esac
	case "$version" in
	*[!0-9A-Za-z.-]* | '') fail "$version is not a version of Lys" ;;
	esac

	name="lys-server-$version-$os-$arch.tar.gz"
	url="${LYS_RELEASES:-https://github.com/$repo/releases/download}/lys2-v$version/$name"
	work="$(mktemp -d)"
	staging="$lib.new"
	trap 'rm -rf "$work" "$staging"' EXIT
	trap 'exit 1' HUP INT TERM

	echo "Downloading Lys $version for $os/$arch"
	fetch "$url" >"$work/$name" || fail "could not download $url"
	fetch "$url.sha256" >"$work/$name.sha256" || fail "could not download $url.sha256"
	want="$(cut -d' ' -f1 <"$work/$name.sha256")"
	[ "$(sha256 "$work/$name")" = "$want" ] || fail "$name is not the release's: its SHA-256 differs"
	tar -tzf "$work/$name" >"$work/names" || fail "$name is not a .tar.gz archive"
	if grep -Eq '^/|(^|/)\.\.(/|$)' "$work/names"; then
		fail "$name holds files outside it"
	fi

	if [ "$dry_run" = 1 ]; then
		echo "would install Lys $version in $lib, link $bin/lys, and run the Lys server as a service: $service"
		return
	fi

	upgrade=0
	if [ -x "$lib/lys" ]; then
		upgrade=1
	fi
	echo "Installing in $lib"
	rm -rf "$staging"
	mkdir -p "$staging"
	tar -xzf "$work/$name" -C "$staging"
	[ -x "$staging/lys" ] || fail "$name holds no lys"
	"$staging/lys" version >/dev/null || fail "the lys of $name does not run here"
	: >"$staging/$marker"
	# The whole directory at once, so that no file of another version stays.
	rm -rf "$lib.old"
	if [ -d "$lib" ]; then
		mv "$lib" "$lib.old"
	fi
	mkdir -p "$(dirname "$lib")"
	mv "$staging" "$lib"
	rm -rf "$lib.old"

	mkdir -p "$bin"
	if [ -e "$bin/lys" ] || [ -L "$bin/lys" ]; then
		if ! ours "$bin/lys"; then
			echo "Left $bin/lys as it is, which is not this install's. Lys reaches this machine with the address me@host?lys=$lib/lys"
		fi
	else
		ln -s "$lib/lys" "$bin/lys"
	fi
	case ":$PATH:" in
	*":$bin:"*) ;;
	*) echo "Add $bin to your PATH to run lys, in your shell's profile: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
	esac

	# The service: systemd's user unit, or launchd's agent, which runs in
	# the session of the user logged in at the Mac.
	if [ "$os" = darwin ]; then
		unit="$HOME/Library/LaunchAgents/sh.lys.lysd.plist"
		manager() { launchctl print "gui/$(id -u)" >/dev/null 2>&1; }
	else
		unit="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/lysd.service"
		manager() { command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; }
	fi
	if [ "$upgrade" = 1 ] && "$lib/lys" daemon status 2>/dev/null | grep -q '^kerod [0-9][0-9]* running'; then
		# Never a restart unasked: it would end the programs of the sessions.
		echo "The Lys server runs the version of before until it restarts: lys daemon restart (its sessions start again, the programs in them end)."
	elif [ -f "$unit" ]; then
		: # The service runs this install's lys as it starts.
	elif [ "$service" = 1 ] && manager; then
		"$lib/lys" daemon install-service || echo "The Lys server does not run as a service: Lys starts it as it connects."
	else
		echo "The Lys server starts as Lys connects. To keep it running with the machine: lys daemon install-service"
	fi

	echo
	echo "Lys $version is installed. In Lys on your computer, add this machine in Settings › Hosts:"
	echo "  $(id -un)@$(uname -n)"
	echo "or from its command line: lys hosts add $(uname -n | cut -d. -f1) $(id -un)@$(uname -n)"
}

# All of it read before any of it runs, as a download cut short could stop
# anywhere.
main "$@"
