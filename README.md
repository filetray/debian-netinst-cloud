# Debian netinst-cloud ISO

An offline Debian (trixie) installer for virtual machines: amd64, BIOS + UEFI, text/serial console, English.
It installs a minimal system (`minbase`) with the official cloud kernel and `openssh-server`.
The installer itself is Debian's stock installer; the only changes are the kernel choice and the minbase variant,
both given as boot parameters (no preseed file).

## Build

On a clean Debian trixie system (or the `debian:trixie` container), as root:

    ./build.sh

The ISO ends up in `/build/iso/` (set `WORK=/some/dir` to change that). A full build takes about 5 minutes.

## What the stages do

| script | job |
|---|---|
| `scripts/10-mirror.sh` | download the needed packages into a small signed local mirror |
| `scripts/20-installer.sh` | build the Debian installer (kernel + initrd) with a shorter package list |
| `scripts/30-bootmenu.sh` | write the text-only boot menu with the default answers |
| `scripts/40-iso.sh` | assemble the ISO with Debian's official `debian-cd` scripts |

`scripts/common.sh` holds the shared setup. Settings are in `config/build.conf`; the two `config/*-exclude.txt`
files list installer packages that are left out.

## Releases

The point release is in `VERSION` (for example `13.8`). It must match the current Debian trixie release, or the
build stops. Pushing a change to `VERSION` to `main` builds the ISO in GitHub Actions and publishes the release
`v<VERSION>`. Other runs (pull requests, the weekly run) only build and keep the ISO as an artifact.
