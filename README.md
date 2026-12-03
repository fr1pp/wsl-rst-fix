# wsl-rst-fix

> [!NOTE]
> [wsl-loopback-fix](https://github.com/fr1pp/wsl-loopback-fix) supersedes this project. It fixes the problem on the Windows side, so the packets are never damaged, and it also fixes connections between Windows and WSL that fail altogether. wsl-rst-fix still works, and is the option if you can't use administrator rights on Windows.

On WSL 2 with `networkingMode=mirrored`, connecting to a `127.0.0.1` port that nothing listens on hangs until the connection times out, which takes over two minutes by default. It should fail at once with "Connection refused". Programs that probe a local port before starting a server, such as `adb` and `sccache`, get stuck on this.

wsl-rst-fix is a small eBPF filter that makes those connections fail immediately.

The bug is [microsoft/WSL#10855](https://github.com/microsoft/WSL/issues/10855).

## Check whether you have it

Connect to a port that nothing uses:

```
curl --noproxy '*' -m 5 http://127.0.0.1:23456
```

With the bug, this times out after 5 seconds. Without it, or with the filter loaded, it fails at once.

## Install

```sh
curl --proto '=https' --tlsv1.2 -LsSf https://github.com/fr1pp/wsl-rst-fix/releases/latest/download/install.sh | sh
```

All WSL 2 distros share one network stack, so install it in a single distro that is normally running. Shutting that distro down can remove the filter for the others.

### Build from source

| Distro | Packages |
|---|---|
| Debian, Ubuntu | `clang make iproute2 libbpf-dev linux-libc-dev` |
| Fedora | `clang make iproute-tc libbpf-devel kernel-headers` |
| Arch | `clang make iproute2 libbpf linux-api-headers` |

```sh
make
sudo make install
sudo systemctl daemon-reload
sudo systemctl enable --now wsl-rst-fix
```

systemd warns that the unit is "added as a dependency to a non-existent unit". That is expected: device units such as the one for `loopback0` have no unit file.

### Uninstall

```sh
sudo systemctl disable --now wsl-rst-fix
sudo rm -r /usr/local/lib/wsl-rst-fix /usr/local/lib/systemd/system/wsl-rst-fix.service
sudo systemctl daemon-reload
```

## How it works

WSL routes TCP for `127.0.0.1` to Windows through `loopback0`. If nothing listens there, Windows replies with a RST, but it arrives with the wrong destination port. Linux can't match it to a socket and keeps resending the SYN.

The wrong port matches a TCP checksum that was summed from 14 bytes too early, the length of the Ethernet header, and stored 14 bytes too early, on top of the destination port. This was worked out in [#41137](https://github.com/microsoft/WSL/issues/41137), for connections to open ports. The component responsible hasn't been identified, and Microsoft hasn't confirmed the cause.

Computing the same checksum over the damaged packet gives back the port. The filter does that for RSTs on `loopback0` whose real checksum was never filled in, and changes the packet only if a socket on that port is waiting for exactly that reply.

It is loaded with `tc` because attaching through the newer tcx needs Linux 6.6, which older WSL releases don't have, and a newer bpftool than Debian 12 and Ubuntu 24.04 package.

## Limits

- It only handles TCP over IPv4 on `127.0.0.1`.
- It only repairs RSTs that refuse a connection. If connections to open ports fail as well ([#41137](https://github.com/microsoft/WSL/issues/41137), [#40343](https://github.com/microsoft/WSL/issues/40343)), it won't fix those.
- If the damage changes, it does nothing and the hang comes back. If the bug is fixed, it does nothing either.
- It has run under real WSL on one x86_64 machine, with WSL 3.0.5 and kernel 6.18.58.1.

## Alternatives

- `ip rule add pref 0 to 127.0.0.0/8 lookup local` makes closed ports refuse, but is [reported](https://github.com/microsoft/WSL/issues/10855#issuecomment-6029986925) to break localhost between WSL and Windows in both directions.
- `networkingMode=nat` is [reported](https://github.com/microsoft/WSL/issues/41137#issuecomment-6721117230) to work.

## Tests

`sudo make check` needs `bash`, `socat` and `sysctl` (procps). It runs the filter between two network namespaces.

## Licence

[GPL-2.0-only](LICENSE)
