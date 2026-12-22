#!/bin/bash
# Stage 20: build our own copy of the Debian installer (kernel + initrd), text mode only.
#
# We take Debian's own debian-installer source package and build it the normal way, with two differences:
# the list of installer packages is shortened (see config/udeb-exclude.txt and config/di-exclude.txt), and
# the initrd is compressed with xz instead of gzip to save space. No preseed file is added: the installer
# itself stays completely stock. (Default answers are given as boot parameters, see stage 30.)
#
# Result: $WORK/installer/cdrom/{vmlinuz,initrd.gz,debian-cd_info.tar.gz}, the layout debian-cd expects.
# Run as root on a clean Debian trixie system (container or chroot).

# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

SRC="$WORK/di-src"
DEST="$WORK/installer"
rm -rf "$SRC" "$DEST"
mkdir -p "$SRC" "$DEST/cdrom"

apt_without_pty
enable_source_packages

# ---- 1. get the source and what it needs to build -------------------------------------------
apt-get update -qq
apt-get install -y -qq --no-install-recommends fakeroot dpkg-dev xz-utils cpio >/dev/null
apt-get build-dep -y -qq debian-installer >/dev/null
(cd "$SRC" && apt-get source -qq debian-installer)
build_dir=$(echo "$SRC"/debian-installer-*/build)
say "building in $build_dir"

# ---- 2. shorten the package lists -----------------------------------------------------------
cat "$here/../config/udeb-exclude.txt" "$here/../config/di-exclude.txt" |
    grep -v -e '^#' -e '^$' >"$DEST/exclude.re"

# A line in pkg-lists is a package name (maybe with ${kernel:Version}, "?" or an [arch] tag).
# Drop every line that matches an exclude pattern; comments and #include lines are kept.
find "$build_dir/pkg-lists" -type f -print0 | while IFS= read -r -d '' list; do
    grep -Ev -f "$DEST/exclude.re" "$list" >"$list.new" || true
    mv "$list.new" "$list"
done
say "package lists shortened"

# ---- 3. build the installer -----------------------------------------------------------------
# MIRROR tells the build where to fetch the installer packages. Without it, it guesses from the old-style
# /etc/apt/sources.list, which the debian:trixie container image no longer has (it uses debian.sources).
(cd "$build_dir" && fakeroot make build_cdrom_isolinux USE_UDEBS_FROM="$SUITE" MIRROR="$MIRROR_URL" >"$DEST/build.log" 2>&1) || {
    tail -30 "$DEST/build.log" >&2
    die "installer build failed, full log: $DEST/build.log"
}
built="$build_dir/dest/cdrom"
[ -s "$built/vmlinuz" ] && [ -s "$built/initrd.gz" ] || die "the build produced no vmlinuz/initrd.gz"
say "built: vmlinuz $(du -h "$built/vmlinuz" | cut -f1), initrd $(du -h "$built/initrd.gz" | cut -f1)"

# ---- 4. recompress the initrd with xz -------------------------------------------------------
# Unpack and repack it. The file keeps the name initrd.gz because debian-cd and the boot menus expect
# that name; the kernel detects the compression itself, so xz data inside is fine.
unpacked=$(mktemp -d)
(cd "$unpacked" && gzip -dc "$built/initrd.gz" | cpio -idm --quiet --no-absolute-filenames)
(cd "$unpacked" && find . | LC_ALL=C sort | cpio -o -H newc --quiet --owner=0:0 |
    xz -9e --check=crc32 --x86 --lzma2=preset=9e,dict=8MiB >"$DEST/cdrom/initrd.gz")
rm -rf "$unpacked"

cp "$built/vmlinuz" "$built/debian-cd_info.tar.gz" "$DEST/cdrom/"
cp "$build_dir/dest/MANIFEST.udebs" "$DEST/"

say "installer ready: $DEST/cdrom"
du -h "$DEST"/cdrom/* | sed 's/^/== /'
