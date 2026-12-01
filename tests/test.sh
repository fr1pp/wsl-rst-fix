#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Two network namespaces stand in for WSL and Windows, joined by loopback0.
set -eu
cd "$(dirname "$0")/.."
export LC_ALL=C

command -v socat >/dev/null || { echo "socat is needed"; exit 1; }

wsl="wsl-rst-fix-wsl"
windows="wsl-rst-fix-windows"

cleanup() {
	for ns in $wsl $windows; do
		{ ip netns pids "$ns" | xargs -r kill; } 2>/dev/null || true
		ip netns del "$ns" 2>/dev/null || true
	done
}

# WSL's routing: TCP for 127.0.0.1 leaves through loopback0, and what arrives
# there is local.
setup() {
	ip -n "$1" link set lo up
	ip -n "$1" link set loopback0 up
	ip netns exec "$1" sysctl -qw net.ipv4.conf.all.rp_filter=0 \
		net.ipv4.conf.loopback0.rp_filter=0 \
		net.ipv4.conf.loopback0.accept_local=1 \
		net.ipv4.conf.loopback0.route_localnet=1
	ip -n "$1" neigh add 169.254.73.249 lladdr 00:11:22:33:44:55 dev loopback0
	ip -n "$1" route add 127.0.0.1 via 169.254.73.249 dev loopback0 \
		src 127.0.0.1 onlink table 127
	ip -n "$1" rule add pref 0 iif loopback0 ipproto 6 lookup local
	ip -n "$1" rule add pref 1 ipproto 6 lookup 127
	ip -n "$1" rule add pref 2 lookup local
	ip -n "$1" rule del pref 0 lookup local
}

# expect NAMESPACE PORT open|refused|timeout DESCRIPTION
expect() {
	local result=open err
	err=$(ip netns exec "$1" timeout 1 bash -c ": </dev/tcp/127.0.0.1/$2" 2>&1) ||
		case $?:$err in
		124:*) result=timeout ;;
		*refused*) result=refused ;;
		*) result="error: $err" ;;
		esac
	if [ "$result" != "$3" ]; then
		echo "not ok - $4: expected $3, got $result"
		exit 1
	fi
	echo "ok - $4"
}

ip netns add $wsl
ip netns add $windows || { ip netns del $wsl; exit 1; }
trap cleanup EXIT
ip link add loopback0 netns $wsl address 00:11:22:33:44:55 type veth \
	peer name loopback0 netns $windows address 00:11:22:33:44:55
setup $wsl
setup $windows
ip netns exec $windows socat TCP4-LISTEN:80,bind=127.0.0.1,fork,reuseaddr /dev/null 2>/dev/null &
ip netns exec $wsl socat TCP4-LISTEN:8080,bind=127.0.0.1,fork,reuseaddr /dev/null 2>/dev/null &
sleep 0.5

tc="ip netns exec $wsl tc"
wintc="ip netns exec $windows tc"
$tc qdisc add dev loopback0 clsact
$wintc qdisc add dev loopback0 clsact

expect $wsl 81 refused "an intact RST refuses"
$wintc filter add dev loopback0 egress bpf \
	direct-action object-file tests/damage.bpf.o section tc
expect $wsl 81 timeout "without the filter, a damaged RST doesn't"

$tc filter replace dev loopback0 ingress protocol ip pref 10855 handle 1 bpf \
	direct-action object-file wsl-rst-fix.bpf.o section tc
expect $wsl 81 refused "with it, a damaged RST refuses"
expect $wsl 80 open "WSL can reach Windows"
expect $windows 8080 open "Windows can reach WSL"
$wintc filter del dev loopback0 egress
expect $wsl 81 refused "an intact RST still refuses"
