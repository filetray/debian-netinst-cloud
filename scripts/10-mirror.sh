#!/bin/bash
# Stage 10: collect everything that goes on the ISO into a small local Debian mirror.
#
# Why a mirror at all? debian-cd (the official CD build scripts) can only read packages from a local
# "file:" mirror, so we build a tiny one that holds just our packages. Everything is downloaded from the
# public Debian archive with apt, so signatures and hashes are checked on the way in.
#
# Steps:
#   1. work out which regular packages (.deb) the installed system needs, and download them
#   2. pick the installer packages (.udeb), drop the ones we don't want, download the rest
#   3. sign the mirror with a throw-away key and teach the stock installer to trust that key
#
# Result: $WORK/mirror/debian
# Run as root on a clean Debian trixie system (container or chroot).

# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

OUT="$WORK/mirror"
rm -rf "$OUT"
mkdir -p "$OUT"/{debs,udebs,gnupg,aptu/lists/partial,aptu/cache/archives/partial}
chmod 700 "$OUT/gnupg"

apt_without_pty
apt-get update -qq
apt-get install -y -qq --no-install-recommends reprepro gnupg debootstrap ca-certificates >/dev/null

# ---- 1. regular packages --------------------------------------------------------------------
# apt can tell us what an install would pull in without installing anything (-s). We simulate it against an
# EMPTY package database, so packages this build system already has are counted too.
touch "$OUT/empty.status"

# the packages debootstrap installs for a minbase system (it also prints GPG key ids: keep real names only)
mapfile -t base < <(debootstrap --print-debs --variant=minbase --arch="$ARCH" "$SUITE" "$OUT/x" "$MIRROR_URL" 2>/dev/null |
    tr ' ' '\n' | grep -E '^[a-z0-9][a-z0-9.+-]*$' | sort -u)

# the lists in build.conf are plain strings; split them into arrays once
read -ra extra <<<"$KERNEL_PKG $EXTRA_DEBS"
read -ra grub_bios_pkgs <<<"$GRUB_BIOS"
read -ra grub_efi_pkgs <<<"$GRUB_EFI"
read -ra build_only <<<"$BUILD_ONLY_DEBS"

# print the names of all packages that installing "$@" would add
simulate_install() {
    apt-get -s -o Dir::State::status="$OUT/empty.status" -o APT::Architecture="$ARCH" \
        install --no-install-recommends "$@" 2>&1 | awk '/^Inst /{print $2}'
}

# grub-pc (BIOS) and grub-efi (UEFI) conflict, so each is simulated on its own and the results are merged
{
    simulate_install "${base[@]}" "${extra[@]}" "${grub_bios_pkgs[@]}"
    simulate_install "${base[@]}" "${extra[@]}" "${grub_efi_pkgs[@]}"
} | sort -u >"$OUT/deb-closure.txt"

count=$(wc -l <"$OUT/deb-closure.txt")
[ "$count" -gt 50 ] || die "package closure has only $count entries, something went wrong"
say "$count packages for the installed system"

# download exactly those versions (apt verifies signatures and hashes)
(cd "$OUT/debs" && xargs -a "$OUT/deb-closure.txt" apt-get download -qq)

# packages that only the ISO build tools read (no dependencies needed, they do not go on the disc)
(cd "$OUT/debs" && apt-get download -qq "${build_only[@]}")

# ---- 2. installer packages (udebs) ---------------------------------------------------------
# udebs live in their own archive component. A separate apt setup that only knows that component keeps
# them away from the regular package lists above.
ua=(-o Dir::Etc::sourcelist="$OUT/aptu/sources.list" -o Dir::Etc::sourceparts=/dev/null
    -o Dir::State::lists="$OUT/aptu/lists" -o Dir::Cache="$OUT/aptu/cache"
    -o Dir::State::status="$OUT/empty.status" -o APT::Architecture="$ARCH")
echo "deb [arch=$ARCH] $MIRROR_URL $SUITE main/debian-installer" >"$OUT/aptu/sources.list"
apt-get "${ua[@]}" update -qq

# every udeb name, minus the ones listed in config/udeb-exclude.txt
grep -v -e '^#' -e '^$' "$here/../config/udeb-exclude.txt" >"$OUT/udeb-exclude.re"
apt-cache "${ua[@]}" pkgnames | sort -u | grep -Ev -f "$OUT/udeb-exclude.re" >"$OUT/udeb-all.txt"

# Kernel udebs exist for several kernel versions. Keep only the newest, the one the installer kernel uses.
abi=$(grep -oE '^kernel-image-[0-9][^ ]*-di$' "$OUT/udeb-all.txt" | sed -E 's/^kernel-image-(.*)-di$/\1/' | sort -V | tail -1)
say "newest kernel version for installer packages: $abi"
grep -E -- '-[0-9]+\.[0-9]+\.[0-9]+\+' "$OUT/udeb-all.txt" | grep -vF -- "$abi" >"$OUT/udeb-oldabi.txt" || true
grep -vxFf "$OUT/udeb-oldabi.txt" "$OUT/udeb-all.txt" >"$OUT/udeb-list.txt"

# Some excluded packages are still needed by packages we keep (for example netcfg needs the wireless
# libraries). So ask apt for the full dependency closure and add whatever is missing.
# debian-installer itself treats these libraries as already provided by its base, so we pretend they are installed.
for pkg in libgcc1 libgcc-s1 libatomic1; do
    printf 'Package: %s\nStatus: install ok installed\nPriority: required\nSection: libs\nInstalled-Size: 1\nMaintainer: x <x@x>\nArchitecture: %s\nVersion: 99\n\n' "$pkg" "$ARCH"
done >"$OUT/udeb.status"

mapfile -t udeb_list <"$OUT/udeb-list.txt"
apt-get "${ua[@]}" -o Dir::State::status="$OUT/udeb.status" -s install --no-install-recommends "${udeb_list[@]}" 2>"$OUT/udeb-closure.err" |
    awk '/^Inst /{print $2}' | sort -u >"$OUT/udeb-closure.txt" || true
if [ "$(wc -l <"$OUT/udeb-closure.txt")" -lt "$(wc -l <"$OUT/udeb-list.txt")" ]; then
    cat "$OUT/udeb-closure.err" >&2
    die "could not resolve the installer package dependencies"
fi

# the closure may name an older kernel version again; drop those
grep -vxFf "$OUT/udeb-oldabi.txt" "$OUT/udeb-closure.txt" >"$OUT/udeb-final.txt"
comm -13 "$OUT/udeb-list.txt" "$OUT/udeb-final.txt" >"$OUT/udeb-added-by-deps.txt"
say "$(wc -l <"$OUT/udeb-list.txt") installer packages kept by the filter, +$(wc -l <"$OUT/udeb-added-by-deps.txt") added as dependencies:"
sed 's/^/==    /' "$OUT/udeb-added-by-deps.txt"
(cd "$OUT/udebs" && xargs -a "$OUT/udeb-final.txt" apt-get "${ua[@]}" download -qq)

# ---- 3. sign the mirror and make the installer trust it ------------------------------------
export GNUPGHOME="$OUT/gnupg"
gpg --batch --pinentry-mode loopback --passphrase '' --quick-generate-key \
    "Partial mirror <mirror@localhost>" rsa3072 sign never 2>/dev/null
keyid=$(gpg --list-keys --with-colons | awk -F: '/^pub/{print $5; exit}')
gpg --export "$keyid" >"$OUT/partial-mirror.gpg"
gpg --list-keys --with-colons | awk -F: '/^fpr/{print $10; exit}' >"$OUT/key-fingerprint"
cp "$OUT/partial-mirror.gpg" /etc/apt/trusted.gpg.d/partial-mirror.gpg

# The stock installer checks the ISO's Release signature against archive.gpg, which comes from the udeb
# debian-archive-keyring-udeb (loaded from the ISO). We repack that ONE udeb with our key appended and a
# "+mirror1" version, so the unmodified installer trusts this ISO without any preseed answer.
keyring_udeb=$(find "$OUT/udebs" -name 'debian-archive-keyring-udeb_*.udeb')
repack=$(mktemp -d)
dpkg-deb -R "$keyring_udeb" "$repack"
cat "$OUT/partial-mirror.gpg" >>"$repack/usr/share/keyrings/debian-archive-keyring.pgp"
sed -i 's/^Version: \(.*\)$/Version: \1+mirror1/' "$repack/DEBIAN/control"
rm -f "$keyring_udeb"
dpkg-deb -Zxz -b "$repack" "$OUT/udebs/" >/dev/null
# dpkg-deb names its output *.deb, but reprepro and debian-cd only look at *.udeb
for f in "$OUT"/udebs/debian-archive-keyring-udeb_*.deb; do mv "$f" "${f%.deb}.udeb"; done
rm -rf "$repack"

# the repository itself
repo="$OUT/debian"
mkdir -p "$repo/conf"
cat >"$repo/conf/distributions" <<EOF
Origin: Debian
Label: Debian
Suite: stable
Codename: $SUITE
Version: 13
Architectures: $ARCH
Components: main
UDebComponents: main
Description: Partial Debian $SUITE mirror for the minimal installer ISO
SignWith: $keyid
EOF
reprepro -b "$repo" includedeb "$SUITE" "$OUT"/debs/*.deb >/dev/null
reprepro -b "$repo" includeudeb "$SUITE" "$OUT"/udebs/*.udeb >/dev/null

du -sh "$repo/pool" "$OUT/debs" "$OUT/udebs" | sed 's/^/== /'
say "mirror ready: $repo"
