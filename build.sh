#!/bin/bash
# Build the whole ISO: run the four stages in order and time each one.
#
#   sudo ./build.sh                 the ISO ends up in /build/iso/
#   sudo WORK=/tmp/x ./build.sh     use another work directory
#
# Needs a clean Debian trixie system (the debian:trixie container GitHub Actions uses, or a chroot) and root.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[ "$(id -u)" = 0 ] || {
    echo "ERROR: run this as root" >&2
    exit 1
}
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
export WORK="${WORK:-/build}"

apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates curl >/dev/null

start=$(date +%s)
for stage in 10-mirror 20-installer 30-bootmenu 40-iso; do
    echo "::group::stage $stage"
    stage_start=$(date +%s)
    bash "$here/scripts/$stage.sh"
    echo "== stage $stage took $(($(date +%s) - stage_start)) s"
    echo "::endgroup::"
done
echo "== TOTAL $(($(date +%s) - start)) s"
ls -l "$WORK"/iso
