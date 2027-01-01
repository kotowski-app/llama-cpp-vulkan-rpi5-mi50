# Vulkan llama.cpp engine for Raspberry Pi 5

This repo is part of the [MI50 on Raspberry Pi 5](https://github.com/kotowski-app/rpi5-mi50) project — it requires that prepared box and won't run on a regular system.

Purpose: build an optimized package whenever a new stable llama.cpp release lands.
`build.sh` fetches the latest stable upstream tag and cross-builds
`llama-cpp-vulkan_<ver>_arm64.deb` with tuned `models.ini` and a systemd unit.

The deb ships `llama-cpp.service`, not auto-enabled on install; settings are optimized
for the MI50 32 GB. The service runs as a dedicated `llama-cpp` system user
(created via `sysusers.d`); `models.ini` points at `/var/lib/llama-cpp/models/`
— edit it (or symlink that path) to wherever your models live.

> [!IMPORTANT]
> The server serves plain HTTP on port 8089 on all interfaces — unsafe outside a
> trusted LAN. For production, bind it to localhost and put a reverse proxy with
> proper SSL in front.

to install, take the .deb from the [latest release](https://github.com/kotowski-app/llama-cpp-vulkan-rpi5-mi50/releases/latest) and run on the Pi:

    sudo apt install ./llama-cpp-vulkan_<version>_arm64.deb

(apt, not `dpkg -i`, so deps get resolved.)

The build targets **Raspberry Pi OS (Trixie)** — Debian 13.

`sudo apt remove` keeps your edits to `/etc/llama-cpp/models.ini` (it's a conffile —
your changes always survive); `sudo apt purge` removes the config too.

## Optimizations

What differs from a default llama.cpp build:

- **Vulkan backend on** (`-DGGML_VULKAN=ON`, off upstream by default).
- **CPU-tuned flags** — `-mcpu=cortex-a76` when cross-building (the Pi 5's ARMv8.2-A +
  dotprod + fp16), `-mcpu=native` on native builds.
- **Release** build type (`-DCMAKE_BUILD_TYPE=Release`).

## Build manually

Tested on Ubuntu 24.04 amd64 — cross-builds the arm64 .deb:

    sudo apt install build-essential git cmake ninja-build glslang-tools glslc \
        gcc-aarch64-linux-gnu g++-aarch64-linux-gnu mmdebstrap
    ./build.sh --print-latest    # is there a new stable tag?
    make deb                     # artifact: build/out/llama-cpp-vulkan_<version>_arm64.deb

First run creates the arm64 sysroot (~1 GB download, uses sudo), reused afterwards.

## CI/CD

Releases build automatically when a new stable llama.cpp version appears (checked daily).
Seeing no recent releases? GitHub disables scheduled workflows after 60 days of repo
inactivity — the check resumes after the next push.