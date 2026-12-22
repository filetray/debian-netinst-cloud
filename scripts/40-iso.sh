#!/bin/bash
# Stage 40: put everything together into the ISO, using Debian's official debian-cd scripts.
#
# Inputs:  $WORK/mirror/debian    the package mirror from stage 10
#          $WORK/installer/cdrom  the installer from stages 20 and 30
# Result:  $WORK/iso/debian-<version>-<arch>-netinst-cloud.iso, plus SHA256SUMS and SHA512SUMS
# Run as root on a clean Debian trixie system (container or chroot).

# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

# ---- 0. check the version label first, it is cheap and a wrong label would waste the whole build ----
# VERSION (e.g. 13.8) is what we call the image. The packages come from the live archive, so it must match
# the archive's current point release, otherwise the label would lie.
DEBVER=$(tr -d '[:space:]' <"$here/../VERSION")
apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates curl >/dev/null
ARCHVER=$(curl -fsS "$MIRROR_URL/dists/$SUITE/Release" | sed -n 's/^Version: //p')
say "point release: VERSION file says $DEBVER, the archive says $ARCHVER"
[ "$DEBVER" = "$ARCHVER" ] || die "VERSION ($DEBVER) does not match the archive's $SUITE ($ARCHVER): update the VERSION file"

# ---- 1. tools -------------------------------------------------------------------------------
apt_without_pty
enable_source_packages
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
    xorriso mtools dosfstools isolinux syslinux-common grub-efi-amd64-bin grub-pc-bin \
    debootstrap apt-utils dpkg-dev perl libarchive-tools gnupg cpio xz-utils file >/dev/null

# debian-cd is run from its source tree, so install what the package would depend on (perl modules etc.)
# without installing debian-cd itself
mapfile -t dc_deps < <(apt-cache depends debian-cd | awk '/^ *Depends:/{print $2}' | grep -v '^<')
apt-get install -y -qq --no-install-recommends "${dc_deps[@]}" >/dev/null

# Our mirror is signed with a throw-away key (made in stage 10). debian-cd builds its own private apt setup;
# ARCHIVE_EXTRA_KEYS tells it which key from our gpg keyring to trust.
unset GNUPGHOME
gpg --batch --import "$WORK/mirror/partial-mirror.gpg" 2>/dev/null
MIRROR_KEY=$(cat "$WORK/mirror/key-fingerprint")

# ---- 2. debian-cd source tree ---------------------------------------------------------------
DC="$WORK/debian-cd"
rm -rf "$DC" "$WORK/iso" "$WORK/tmp"
mkdir -p "$DC" "$WORK/iso" "$WORK/tmp"
(cd "$DC" && apt-get source -qq debian-cd)
cd "$DC"/debian-cd-*

# the list of packages for the disc: the installer packages plus our own list, dependencies come from the mirror
# (no "#" comment lines in the file below: debian-cd runs task files through the C preprocessor)
{
    echo '#include <debian-installer>'
    xargs -n1 <<<"$KERNEL_PKG $EXTRA_DEBS $GRUB_BIOS $GRUB_EFI"
} >"tasks/$SUITE/minimal"

# extra packages for the minbase system, the installer reads this from /.disk/base_include on the disc
xargs -n1 <<<"$BASE_INCLUDE_PKGS" >"$WORK/base_include"

# debian-cd looks for the installer in DI_DIR/<arch>/cdrom/
mkdir -p "$WORK/di_images"
rm -rf "$WORK/di_images/$ARCH"
ln -s "$WORK/installer" "$WORK/di_images/$ARCH"

# ---- debian-cd settings: its own CONF.sh first, then our overrides ----
cat >"$WORK/CONF.local" <<EOF
cd "$PWD"
. ./CONF.sh
export DEBIAN_CD_CONF_SOURCED=true
export BASEDIR="$PWD"
export CODENAME=$SUITE DI_CODENAME=$SUITE ARCHES=$ARCH
export DEBVERSION="$DEBVER"
export ARCHIVE_EXTRA_KEYS="$MIRROR_KEY"
export MIRROR="$WORK/mirror/debian"
export TDIR="$WORK/tmp" OUT="$WORK/iso" APTTMP="$WORK/tmp/apt"
export DI_DIR="$WORK/di_images/%ARCH%"
export DISKTYPE=CD
export TASK=minimal
export COMPLETE=1
export MAXCDS=1 MAXISOS=1 MAXJIGDOS=0
export OFFICIAL=Unofficial
export DISABLE_UEFI_32=1
export BASE_INCLUDE="$WORK/base_include"
export ISOLINUX=1
export DEBOOTSTRAP_OPTS="--variant=minbase"
export OMIT_MANUAL=1 OMIT_RELEASE_NOTES=1 OMIT_DOC_TOOLS=1
export MAX_PKG_SIZE=600000000
unset NONFREE_COMPONENTS FORCE_FIRMWARE NONFREE CONTRIB EXTRANONFREE
export IMAGESUMS=1
export JIGDOINCLUDEURLS= PUBLISH_URL= PUBLISH_PATH=
EOF

# ---- 3. build -------------------------------------------------------------------------------
rm -f "$WORK"/iso/*
export CF="$WORK/CONF.local"
./build.sh "$ARCH" 2>&1 | tee "$WORK/iso-build.log" | tail -n 40

iso=$(find "$WORK/iso" -maxdepth 1 -name '*.iso' | head -1)
[ -n "$iso" ] || die "no ISO was produced, see $WORK/iso-build.log"

# debian-cd calls a single image "...-CD-1" (disc 1 of a set). Ours is one standalone image, so give it
# a proper name and write fresh checksums for it.
final="$WORK/iso/debian-$DEBVER-$ARCH-netinst-cloud.iso"
mv "$iso" "$final"
iso="$final"
rm -f "$WORK"/iso/*SUMS "$WORK"/iso/*.list.gz
(cd "$WORK/iso" && sha256sum "$(basename "$iso")" >SHA256SUMS && sha512sum "$(basename "$iso")" >SHA512SUMS)

size=$(($(stat -c %s "$iso") / 1048576))
say "ISO: $iso, ${size} MB (limit ${MAX_ISO_MB} MB)"
[ "$size" -le "$MAX_ISO_MB" ] || die "ISO is larger than ${MAX_ISO_MB} MB"
