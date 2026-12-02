#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Installs wsl-rst-fix from its GitHub release:
#
#   curl --proto '=https' --tlsv1.2 -LsSf https://github.com/fr1pp/wsl-rst-fix/releases/latest/download/install.sh | sh
#
# Everything is in main, so a partial download runs nothing.

main() {
	set -eu

	# The release workflow writes in its tag.
	version=@VERSION@
	base=https://github.com/fr1pp/wsl-rst-fix/releases/download/$version
	libdir=/usr/local/lib/wsl-rst-fix
	unitdir=/usr/local/lib/systemd/system

	case $version in
	@*) die "use the install.sh from a release" ;;
	esac
	# Debian and openSUSE leave sbin, where tc is, out of a user's PATH.
	PATH=$PATH:/usr/sbin:/sbin
	for tool in curl sha256sum systemctl; do
		command -v "$tool" >/dev/null || die "$tool is needed"
	done
	command -v tc >/dev/null || die "tc is needed (in iproute2, or iproute-tc on Fedora and AlmaLinux)"
	[ -d /run/systemd/system ] || die "systemd isn't running; enable it in /etc/wsl.conf"
	[ -e /sys/class/net/loopback0 ] || die "there is no loopback0, so networkingMode isn't mirrored"

	sudo=
	if [ "$(id -u)" -ne 0 ]; then
		command -v sudo >/dev/null || die "run this as root, or install sudo"
		sudo=sudo
	fi

	tmp=$(mktemp -d)
	trap 'rm -rf "$tmp"' EXIT
	trap 'exit 1' HUP INT TERM
	for file in sha256.sum wsl-rst-fix.bpf.o wsl-rst-fix.service; do
		curl --proto '=https' --tlsv1.2 -fsSL -o "$tmp/$file" "$base/$file"
	done
	for file in wsl-rst-fix.bpf.o wsl-rst-fix.service; do
		want=$(awk -v f="$file" '$2 == f { print $1 }' "$tmp/sha256.sum")
		have=$(sha256sum "$tmp/$file")
		if [ -z "$want" ] || [ "${have%% *}" != "$want" ]; then
			die "$file doesn't match sha256.sum"
		fi
	done

	say "installing $version"
	$sudo install -Dm644 "$tmp/wsl-rst-fix.bpf.o" "$libdir/wsl-rst-fix.bpf.o"
	$sudo install -Dm644 "$tmp/wsl-rst-fix.service" "$unitdir/wsl-rst-fix.service"
	$sudo systemctl daemon-reload
	$sudo systemctl enable --quiet wsl-rst-fix
	$sudo systemctl restart wsl-rst-fix
	say "done. This should now fail at once:"
	say "  curl --noproxy '*' -m 5 http://127.0.0.1:23456"
}

say() {
	echo "wsl-rst-fix: $*"
}

die() {
	say "$*" >&2
	exit 1
}

main "$@"
