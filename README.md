# bnuc

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: macOS arm64](https://img.shields.io/badge/platform-macOS%20arm64-lightgrey.svg)](#requirements)
[![Blood 0.0.30](https://img.shields.io/badge/Blood-0.0.30-crimson.svg)](https://github.com/anomalyco/blood)
[![Status: Experimental](https://img.shields.io/badge/status-experimental-orange.svg)](#highlights)

A minimalist, zero-daemon Linux micro-VM container engine for **Apple Silicon macOS** — built as a fast, hardware-isolated **sandbox for AI agents** and local workloads. Inspired by [Nucleus](https://github.com/sumant1122/Nucleus) and written in [Blood](https://github.com/anomalyco/blood).

Runs isolated **Alpine Linux 6.12 (`aarch64`)** micro-VMs on Apple's `Virtualization.framework`: air-gapped by default, scoped `virtio-fs` mounts (`:ro` supported), and **~300 ms** cold start to clean shutdown.

> **Early prototype.** Built with Blood `0.0.30` (pre-alpha). Designed for local experimentation and fast AI-agent sandboxing on macOS arm64.

---

## Demo

<!-- Replace with a recording: e.g. ![bnuc demo](docs/demo.gif) -->

```text
$ ./bnuc run --name hello -- sh -c "uname -a && id && free -m"
Linux (none) 6.12.115-0-virt #1-Alpine SMP PREEMPT_DYNAMIC 2026-11-01 15:08:12 aarch64 Linux
uid=0(root) gid=0(root)
              total        used        free      shared  buff/cache   available
Mem:            468          34         411          23          23         407
Swap:             0           0           0

$ ./bnuc run -it --name demo -- sh
bnuc:~# tty
/dev/hvc0
bnuc:~# exit

$ ./bnuc ps
ID          NAME     STATUS  EXIT  TIME   MEM    NET  COMMAND
sb91457800  hello    exited  0     300ms  512MB  no   sh -c uname -a && id && free -m
```

---

## Highlights

- **~300 ms cold boot** — Apple Silicon hardware virtualization with a stripped Alpine `virt` kernel (`9.2 MB` compressed) and initramfs (`8.3 MB`).
- **No daemon** — single Blood CLI (`bnuc`) plus a tiny **57 KB** signed `Virtualization.framework` helper (`vz/vz_vm`).
- **Hardware hypervisor isolation** — each run gets its own Linux 6.12 kernel, not a shared host kernel.
- **Air-gapped by default** — no network device is attached unless you explicitly pass `--net`.
- **Scoped `virtio-fs` mounts** — share only the directories you specify, with `:ro` enforced read-only by the host.
- **Docker-style interactive shell** — `-it` allocates `/dev/hvc0` as a real controlling TTY with raw terminal passthrough and full job control.
- **Pure-Blood tooling** — unpacks Linux EFI `zboot` kernels using `std.compress.gzip`, injects guest init scripts via a pure-Blood POSIX `newc` cpio builder (no initramfs repacking), and stores run history in JSON (`@derive(std.Json)`).

---

## Architecture

```text
  bnuc (Blood CLI)
   ├── Image manager      downloads Alpine aarch64 vmlinuz-virt + initramfs-virt
   ├── zboot unpacker     pure-Blood EFI zboot (MZ..zimg + gzip) -> raw ARM64 Image
   ├── cpio injector      appends gzipped newc cpio with /bnuc-run to initramfs
   └── Run store          ~/.bnuc/runs.json (@derive(std.Json))
          │
          ▼  spawns
  vz/vz_vm (57 KB ObjC shim, signed with com.apple.security.virtualization)
   └── VZVirtualMachine
        ├── VZLinuxBootLoader   (Alpine 6.12 aarch64 Image + initramfs)
        ├── virtio-console      (batch capture or raw interactive /dev/hvc0 TTY)
        ├── virtio-fs           (optional host directory shares, rw or ro)
        ├── virtio-net          (optional NAT, off by default)
        └── GCD timeout timer   (hard wall-clock cutoff)
```

---

## Requirements

- **macOS 15+** on **Apple Silicon (`arm64`)**
- **Xcode Command Line Tools** (`clang`, `codesign`, `Virtualization.framework`)
- **[Blood `0.0.30`](https://github.com/anomalyco/blood)** (`blood` on `PATH`)

Install Blood:

```sh
curl -fsSL https://blood-lang.org/install.sh | sh
export PATH="$HOME/.blood/bin:$PATH"
```

---

## Build

```sh
git clone https://github.com/sumant1122/bnuc.git
cd bnuc

# 1. Compile and sign the Virtualization.framework helper
clang -fobjc-arc -Wall -Wextra -Wno-unused-parameter -O2 \
  -framework Foundation -framework Virtualization \
  vz/vz_vm.m -o vz/vz_vm
codesign --entitlements vz/entitlements.plist --force -s - vz/vz_vm

# 2. Build the Blood CLI
blood build bnuc.main -o ./bnuc
```

---

## Quick Start

```sh
# Check host support and helper status
./bnuc info

# Download Alpine v3.21 aarch64 kernel + initramfs (~18 MB total)
./bnuc pull alpine
./bnuc images

# Run an isolated one-shot command (air-gapped by default)
./bnuc run --name hello -- sh -c "uname -a && id && free -m"

# Mount a host directory read-only via virtio-fs
./bnuc run --name ro-box --mount /tmp:/work:ro -- ls /work

# Drop into an interactive shell with full TTY & job control
./bnuc run -it --name demo -- sh

# Enable NAT networking and custom resource limits
./bnuc run -it --net --cpus 1 --memory 256 --timeout 60 -- sh

# Inspect and clean up recorded runs
./bnuc ps
./bnuc rm hello
```

---

## CLI Reference

| Command | Description |
|---|---|
| `bnuc info` | Check macOS host, `vz/vz_vm` helper, cached images, and run count |
| `bnuc pull alpine` | Download and unpack Alpine `v3.21` `aarch64` `virt` kernel and initramfs |
| `bnuc images` | List cached images and sizes |
| `bnuc run [opts] -- <cmd...>` | Boot an isolated Alpine Linux micro-VM and run `<cmd>` |
| `bnuc ps` (or `list`) | List recorded sandbox runs |
| `bnuc rm <id\|name>` | Remove matching run record(s) from `~/.bnuc/runs.json` |

**`run` options:**

| Flag | Default | Description |
|---|---|---|
| `--name NAME` | auto (`sb...`) | Name for the sandbox run |
| `--cpus N` | `2` | Number of vCPUs |
| `--memory MB` | `512` | Memory limit in MiB |
| `--mount HOST:GUEST[:ro]` | none | Share a host directory via `virtio-fs` (repeatable) |
| `--net` | off | Attach NAT networking (air-gapped when omitted) |
| `-i`, `-t`, `-it`, `--interactive` | off | Attach raw interactive TTY on `/dev/hvc0` (no default timeout) |
| `--timeout SEC` | `30` (batch) | Hard wall-clock timeout in seconds |

---

## Measured Behavior (Apple M4, macOS 27.2.1)

One-shot command:

```text
$ ./bnuc run --name hello -- sh -c "uname -a && id && free -m"
Linux (none) 6.12.115-0-virt #1-Alpine SMP PREEMPT_DYNAMIC 2026-11-01 15:08:12 aarch64 Linux
uid=0(root) gid=0(root)
              total        used        free      shared  buff/cache   available
Mem:            468          34         411          23          23         407
Swap:             0           0           0
```

Read-only `virtio-fs` mount:

```text
$ ./bnuc run --name ro-test --mount /tmp/demo:/work:ro -- sh -c "cat /work/msg.txt && (touch /work/pwned 2>&1 || echo BLOCKED_WRITE)"
hello from host
touch: /work/pwned: Read-only file system
BLOCKED_WRITE
```

Interactive shell:

```text
$ ./bnuc run -it --name demo -- sh
bnuc:~# tty
/dev/hvc0
bnuc:~# exit
```

Recorded runs (`./bnuc ps`):

```text
ID          NAME     STATUS  EXIT  TIME   MEM    NET  COMMAND
sb91457800  hello    exited  0     300ms  512MB  no   sh -c uname -a && id && free -m
sb91467167  ro-test  exited  0     318ms  512MB  no   sh -c cat /work/msg.txt && (touch /work/pwned 2>&1 || echo BLOCKED_WRITE)
```

---

## Using as an AI Agent Sandbox

- **Stronger boundary than namespaces:** hardware-virtualized guest kernel via `Virtualization.framework`.
- **Default-deny networking & filesystem:** air-gapped unless `--net` is passed; only mounted paths are visible inside the guest, and `:ro` prevents writes from the guest.
- **Bounded execution:** vCPU, memory, and `--timeout` are enforced outside the guest.

Future ideas: warm VM pool with `vsock` exec for sub-50 ms per-command latency, full persistent Alpine rootfs with `apk`, and a `sandboxd`-compatible HTTP/MCP API.

---

## Development

```sh
blood check
blood test
blood lint
```

Tests cover the POSIX `newc` cpio builder, mount spec parsing, guest output/exit-marker extraction, and `RunRecord` JSON round-tripping.

---

## Credits

- Inspired by [Nucleus](https://github.com/sumant1122/Nucleus) (minimalist Linux container engine in Rust)
- Built with [Blood](https://github.com/anomalyco/blood)

## License

[MIT](LICENSE)
