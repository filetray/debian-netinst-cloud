#!/bin/bash
# Shared setup for all build stages. Every stage starts with:  . "$(dirname "$0")/common.sh"
# (This file is sourced, never run on its own.)

set -euo pipefail

# the directory the stage scripts live in; config/ and VERSION are one level up
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../config/build.conf
. "$here/../config/build.conf"

export DEBIAN_FRONTEND=noninteractive LC_ALL=C

# progress line, easy to spot in a long log
say() { echo "== $*"; }

# print an error and stop the build
die() {
    echo "ERROR: $*" >&2
    exit 1
}

# apt tries to open a pseudo-terminal for its progress output; containers and chroots often have none
apt_without_pty() {
    echo 'Dpkg::Use-Pty "0";' >/etc/apt/apt.conf.d/99nopty
}

# make "apt-get source" work: the stock Debian images only list binary packages
enable_source_packages() {
    grep -q '^deb-src' /etc/apt/sources.list 2>/dev/null ||
        echo "deb-src $MIRROR_URL $SUITE main" >>/etc/apt/sources.list
}
