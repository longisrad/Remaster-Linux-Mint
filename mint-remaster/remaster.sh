#!/usr/bin/env bash
# Remaster Linux Mint Xfce ISO cho Acer Chromebook 311 (N4020).
# Chi thay: filesystem.squashfs, grub.cfg, loopback.cfg, md5sum.txt.
# Kernel/initrd/EFI giu nguyen tu ISO goc (xorriso "boot_image any replay").
set -euo pipefail

ISO_URL="${ISO_URL:?can ISO_URL}"
DISABLE_RDD_SANDBOX="${DISABLE_RDD_SANDBOX:-false}"
WORK="${WORK:-$PWD/work}"
OUT="${OUT:-$PWD/out}"

# ---------------- CHINH O DAY ----------------
# Go bo (chi go neu ke hoach go khong keo theo mint-meta/xfce/firefox...)
REMOVE_PKGS="${REMOVE_PKGS:-thunderbird hexchat transmission-gtk pidgin}"
# Cai them
ADD_PKGS="${ADD_PKGS:-zram-config tlp thermald fcitx5 fcitx5-unikey fcitx5-config-qt fcitx5-frontend-gtk3 fcitx5-frontend-qt5 im-config intel-media-va-driver-non-free vainfo}"
# Tat dich vu nen
DISABLE_UNITS="${DISABLE_UNITS:-cups.service cups-browsed.service ModemManager.service apt-daily.timer apt-daily-upgrade.timer}"
# ---------------------------------------------

R="$WORK/root"
ISO="$WORK/orig.iso"
OUTISO="$OUT/linuxmint-xfce-remaster.iso"
STAGE="$WORK/iso"
mkdir -p "$STAGE/casper" "$STAGE/boot/grub" "$OUT"

cleanup() {
  for m in dev/pts dev proc sys; do umount -lf "$R/$m" 2>/dev/null || true; done
}
trap cleanup EXIT

echo "== 1. Tai ISO va kiem tra sha256 =="
curl -fL --retry 3 -o "$ISO" "$ISO_URL"
base="${ISO_URL%/*}"
name="${ISO_URL##*/}"
curl -fL --retry 3 -o "$WORK/sha256sum.txt" "$base/sha256sum.txt"
awk -v f="$name" '$2==f || $2=="*"f {print $1"  ""'"$ISO"'"}' "$WORK/sha256sum.txt" > "$WORK/sha.check"
[ -s "$WORK/sha.check" ] || { echo "Khong tim thay $name trong sha256sum.txt"; exit 1; }
sha256sum -c "$WORK/sha.check"

echo "== 2. Lay cac file can sua tu ISO =="
xorriso -osirrox on -indev "$ISO" \
  -extract /casper/filesystem.squashfs "$WORK/filesystem.squashfs" \
  -extract /boot/grub/grub.cfg "$STAGE/boot/grub/grub.cfg" \
  -extract /boot/grub/loopback.cfg "$STAGE/boot/grub/loopback.cfg" \
  -extract /md5sum.txt "$WORK/md5sum.txt"
chmod -R u+w "$STAGE" "$WORK"

echo "== 3. Giai nen squashfs =="
unsquashfs -f -d "$R" "$WORK/filesystem.squashfs"
rm -f "$WORK/filesystem.squashfs"

echo "== 4. Tuy bien trong chroot =="
mount --bind /dev "$R/dev"
mount -t devpts devpts "$R/dev/pts"
mount -t proc proc "$R/proc"
mount -t sysfs sys "$R/sys"
mv -T "$R/etc/resolv.conf" "$R/etc/resolv.conf.orig" 2>/dev/null || true
cp -L /run/systemd/resolve/resolv.conf "$R/etc/resolv.conf"

cat > "$R/tmp/customize.sh" <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C HOME=/root

# Khong cho dich vu tu chay trong chroot
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod +x /usr/sbin/policy-rc.d

# Giu nguyen kernel
held=$(dpkg-query -W -f='${Package}\n' 'linux-image*' 'linux-headers*' 'linux-modules*' 'linux-generic*' 2>/dev/null || true)
[ -n "$held" ] && apt-mark hold $held || true

apt-get update

# --- Go bo, co kiem tra truoc (dry-run) ---
pkgs=()
for pat in $REMOVE_PKGS; do
  while read -r p; do
    [ -n "$p" ] && pkgs+=("$p")
  done < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "$pat" 2>/dev/null | awk '$1=="ii"{print $2}')
done
if [ "${#pkgs[@]}" -gt 0 ]; then
  plan=$(apt-get -s purge --autoremove "${pkgs[@]}")
  if echo "$plan" | grep -Eq '^Purg (mint-meta|xfce4-session|firefox|casper|ubiquity|network-manager|xorg|lightdm|linux-image)'; then
    echo "::warning::Ke hoach go bo dung vao goi loi, BO QUA buoc go bo"
    echo "$plan" | grep '^Purg' || true
  else
    apt-get -y purge --autoremove "${pkgs[@]}"
  fi
fi

# --- Cai them ---
apt-get -y install --no-install-recommends $ADD_PKGS

# --- Cau hinh he thong ---
{
  echo 'GTK_IM_MODULE=fcitx'
  echo 'QT_IM_MODULE=fcitx'
  echo 'XMODIFIERS=@im=fcitx'
  echo 'LIBVA_DRIVER_NAME=iHD'
  echo 'MOZ_X11_EGL=1'
} >> /etc/environment
if [ "$DISABLE_RDD_SANDBOX" = "true" ]; then
  echo 'MOZ_DISABLE_RDD_SANDBOX=1' >> /etc/environment
fi

echo 'vm.swappiness=100' > /etc/sysctl.d/99-zram.conf

mkdir -p /etc/skel/.config/fcitx5
cat > /etc/skel/.config/fcitx5/profile <<'PROFILE'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=unikey

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=unikey
Layout=

[GroupOrder]
0=Default
PROFILE

for u in $DISABLE_UNITS; do
  systemctl disable "$u" 2>/dev/null || true
done

# --- Don dep ---
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /root/.bash_history
rm -f /usr/sbin/policy-rc.d
EOF

chroot "$R" /usr/bin/env \
  REMOVE_PKGS="$REMOVE_PKGS" ADD_PKGS="$ADD_PKGS" \
  DISABLE_UNITS="$DISABLE_UNITS" DISABLE_RDD_SANDBOX="$DISABLE_RDD_SANDBOX" \
  bash /tmp/customize.sh

chroot "$R" dpkg-query -W --showformat='${Package}\t${Version}\n' > "$STAGE/casper/filesystem.manifest"
rm -f "$R/tmp/customize.sh"
rm -f "$R/etc/resolv.conf"
mv -T "$R/etc/resolv.conf.orig" "$R/etc/resolv.conf" 2>/dev/null || ln -s ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
cleanup

echo "== 5. Dong goi squashfs (zstd, giai nen nhanh tren CPU yeu) =="
du -sx --block-size=1 "$R" | cut -f1 > "$STAGE/casper/filesystem.size"
mksquashfs "$R" "$STAGE/casper/filesystem.squashfs" \
  -comp zstd -Xcompression-level 15 -b 1M -noappend -no-progress
rm -rf "$R"

echo "== 6. Sua grub: bat san persistent, tat PSR i915 =="
for f in "$STAGE/boot/grub/grub.cfg" "$STAGE/boot/grub/loopback.cfg"; do
  [ -f "$f" ] || continue
  sed -i '0,/quiet splash --/s//persistent i915.enable_psr=0 quiet splash --/' "$f"
  grep -q 'persistent i915.enable_psr=0' "$f" || { echo "Khong tim thay dong 'quiet splash --' trong $f"; exit 1; }
done
sed -i '1i set default=0\nset timeout=3' "$STAGE/boot/grub/grub.cfg"

echo "== 7. Cap nhat md5sum.txt =="
grep -vE ' \./(casper/filesystem\.(squashfs|manifest|size)|boot/grub/(grub|loopback)\.cfg)$' \
  "$WORK/md5sum.txt" > "$WORK/md5sum.new"
( cd "$STAGE" && md5sum ./casper/filesystem.squashfs ./casper/filesystem.manifest \
    ./casper/filesystem.size ./boot/grub/grub.cfg ./boot/grub/loopback.cfg ) >> "$WORK/md5sum.new"

echo "== 8. Tao ISO moi (giu nguyen cau truc boot cua ISO goc) =="
xorriso -indev "$ISO" -outdev "$OUTISO" -boot_image any replay \
  -map "$STAGE/casper/filesystem.squashfs" /casper/filesystem.squashfs \
  -map "$STAGE/casper/filesystem.manifest" /casper/filesystem.manifest \
  -map "$STAGE/casper/filesystem.size" /casper/filesystem.size \
  -map "$STAGE/boot/grub/grub.cfg" /boot/grub/grub.cfg \
  -map "$STAGE/boot/grub/loopback.cfg" /boot/grub/loopback.cfg \
  -map "$WORK/md5sum.new" /md5sum.txt \
  -commit

chmod a+r "$OUTISO"
ls -lh "$OUTISO"
xorriso -indev "$OUTISO" -report_el_torito plain 2>&1 | head -20
echo "XONG"
