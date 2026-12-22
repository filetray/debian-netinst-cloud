#!/bin/bash
# Stage 30: give the installer a small text-only boot menu.
#
# debian-cd_info.tar.gz (from stage 20) carries the stock boot menu with graphical, 32-bit and speech entries.
# We replace it with two entries: "Install" (screen) and "Install (serial console, 115200 baud)". Both carry
# our default answers as boot parameters (see config/build.conf). debian-cd turns this BIOS menu into the
# UEFI (GRUB) menu as well.
#
# Works on $WORK/installer/cdrom/debian-cd_info.tar.gz. Safe to run again: it always starts from the .orig copy.

# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

archive="$WORK/installer/cdrom/debian-cd_info.tar.gz"
[ -f "$archive.orig" ] || cp "$archive" "$archive.orig"
tmp=$(mktemp -d)
tar xzf "$archive.orig" -C "$tmp"
cd "$tmp"

# remove the files of the menu entries we drop
rm -f ./*gtk*.cfg ./*.withgtk ./x86*.cfg ./spk*.cfg ./adspk*.cfg ./rqspk*.cfg ./adspkgtk.cfg
rm -f ./drk*.cfg ./addrk*.cfg ./rqdrk*.cfg # the high-contrast variants of the same entries

# NOTE: initrd= must NOT be the first word of "append": debian-cd's isolinux->grub converter only splits it off
# when a space precedes it, and otherwise writes an empty "initrd" line into grub.cfg (UEFI boot then fails).
params="$BOOT_PARAMS_INSTALL $BOOT_PARAMS_DEFAULTS"
cat >txt.cfg <<EOF
label install
	menu label ^Install
	menu default
	kernel /%install%/vmlinuz
	append $params initrd=/%install%/initrd.gz --- quiet

label installser
	menu label Install (^serial console, 115200 baud)
	kernel /%install%/vmlinuz
	append $params console=ttyS0,115200n8 initrd=/%install%/initrd.gz --- console=ttyS0,115200n8 quiet
EOF

cat >menu.cfg <<'EOF'
menu hshift 4
menu width 70

menu title _Debian GNU/Linux installer menu (BIOS mode)
include stdmenu.cfg
include txt.cfg
# No "Help" entry: debian-cd's isolinux->grub converter only knows install/rescue/auto/expert labels
# and would rename the previous entry to "Help". The F1..F10 help pages still work in isolinux.
EOF

# help screens: the .withgtk variants are gone, keep the plain ones. Verify nothing still refers to removed files.
if grep -ln -e 'gtk\.cfg' -e 'x86' -e 'spk' ./*.cfg 2>/dev/null; then
    die "the boot menu still refers to files we removed"
fi

tar czf "$archive" --owner=0 --group=0 .
cd /
rm -rf "$tmp"
say "boot menu rewritten: $(tar tzf "$archive" | grep -c '\.cfg$') cfg files, $(du -h "$archive" | cut -f1) archive"
