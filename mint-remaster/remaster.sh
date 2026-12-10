#!/usr/bin/env bash
# Remaster Linux Mint Xfce ISO cho Acer Chromebook 311 C733 / N18Q5 (N4020, Gemini Lake "octopus").
# Chi thay: filesystem.squashfs, vmlinuz, initrd, grub.cfg, loopback.cfg, md5sum.txt.
# EFI giu nguyen tu ISO goc; kernel/initrd tren ISO duoc thay bang ban HWE moi (chay thang tu USB). (xorriso "boot_image any replay").
set -euo pipefail

ISO_URL="${ISO_URL:?can ISO_URL}"
DISABLE_RDD_SANDBOX="${DISABLE_RDD_SANDBOX:-false}"
WORK="${WORK:-$PWD/work}"
OUT="${OUT:-$PWD/out}"

# ---------------- CHINH O DAY ----------------
# Go bo (chi go neu ke hoach go khong keo theo mint-meta/xfce/firefox...)
REMOVE_PKGS="${REMOVE_PKGS:-thunderbird hexchat transmission-gtk pidgin}"
# Cai them
ADD_PKGS="${ADD_PKGS:-systemd-zram-generator tlp thermald fcitx5 fcitx5-unikey fcitx5-config-qt fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-frontend-qt5 im-config intel-media-va-driver-non-free vainfo git}"
# Tat dich vu nen
DISABLE_UNITS="${DISABLE_UNITS:-cups.service cups-browsed.service ModemManager.service apt-daily.timer apt-daily-upgrade.timer}"
# Kernel moi, cai xong se khoa update
KERNEL_PKG="${KERNEL_PKG:-linux-generic-hwe-24.04}"
# ---------------------------------------------

R="$WORK/root"
ISO="$WORK/orig.iso"
OUTISO="$OUT/linuxmint-xfce-remaster.iso"
STAGE="$WORK/iso"
OVERLAY="${OVERLAY:-$(dirname "$(realpath "$0")")/overlay}"
mkdir -p "$STAGE/casper" "$STAGE/boot/grub" "$OUT"

cleanup() {
  for m in dev/pts dev proc sys; do umount -lf "$R/$m" 2>/dev/null || true; done
}
trap cleanup EXIT
trap 'exit 130' INT TERM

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

apt-get update

# --- Nang kernel HWE moi nhat roi KHOA ---
# Kernel nay duoc chep len ISO o ngoai chroot de USB live dung
apt-get -y install --install-recommends "$KERNEL_PKG"
newk=$(ls /boot/vmlinuz-* | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
if ! dpkg --compare-versions "$newk" ge 6.19; then echo "Kernel moi nhat chi la $newk (< 6.19)"; exit 1; fi
[ -s "/boot/initrd.img-$newk" ] || update-initramfs -c -k "$newk"
echo "Kernel mac dinh sau khi cai: $newk"
dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'linux-image*' 'linux-headers*' 'linux-modules*' 'linux-generic*' 2>/dev/null \
  | awk '$1=="ii"{print $2}' | xargs -r apt-mark hold

# --- Go bo, co kiem tra truoc (dry-run) ---
pkgs=()
for pat in $REMOVE_PKGS; do
  while read -r p; do
    [ -n "$p" ] && pkgs+=("$p")
  done < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "$pat" 2>/dev/null | awk '$1=="ii"{print $2}')
done
if [ "${#pkgs[@]}" -gt 0 ]; then
  plan=$(apt-get -s purge --autoremove "${pkgs[@]}")
  if grep -Eq '^(Purg|Remv) (mint-meta|xfce4-session|firefox|casper|ubiquity|network-manager|xorg|lightdm|linux-image)' <<<"$plan"; then
    echo "::warning::Ke hoach go bo dung vao goi loi, BO QUA buoc go bo"
    echo "$plan" | grep '^Purg' || true
  else
    apt-get -y purge --autoremove "${pkgs[@]}"
  fi
fi

# --- Cai them ---
plan=$(apt-get -s install --no-install-recommends $ADD_PKGS)
if grep -q '^Remv ' <<<"$plan"; then
  echo "::warning::Cai them se go cac goi: $(awk '$1=="Remv"{printf "%s ",$2}' <<<"$plan")"
fi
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

# zram nen zstd, dung luong ao = RAM (toi da 4G)
printf '[zram0]\nzram-size = min(ram, 4096)\ncompression-algorithm = zstd\n' > /etc/systemd/zram-generator.conf
printf 'vm.swappiness=100\nvm.page-cluster=0\n' > /etc/sysctl.d/99-zram.conf

# Tat PSR ca tren he thong DA CAI, khong chi USB live
mkdir -p /etc/default/grub.d
echo 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT i915.enable_psr=0 mem_sleep_default=s2idle"' > /etc/default/grub.d/99-chromebook.cfg

# Chon fcitx5 lam bo go mac dinh
echo 'run_im fcitx5' > /etc/skel/.xinputrc

# Cau hinh hang phim tren; USB can phan vung persistence (can mang)
cat > /usr/local/bin/chromebook-setup <<'HELPER'
#!/usr/bin/env bash
set -euo pipefail
if grep -q 'boot=casper' /proc/cmdline && ! lsblk -rno LABEL | grep -qxE 'casper-rw|writable'; then
  echo "USB chua co phan vung persistence, thiet lap se mat khi tat may."; exit 1
fi
d="$HOME/.cache/chromebook-setup"; mkdir -p "$d"; cd "$d"
for r in cros-keyboard-map; do
  if [ -d "$r" ]; then git -C "$r" pull --ff-only
  else git clone --depth 1 "https://github.com/WeirdTreeThing/$r"; fi
done
( cd cros-keyboard-map && ./install.sh )
echo "Xong. Khoi dong lai may."
HELPER
chmod 755 /usr/local/bin/chromebook-setup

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

# Tao lai initramfs (co casper) cho kernel moi, sau khi da cau hinh xong
newk=$(ls /boot/vmlinuz-* | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
update-initramfs -u -k "$newk"
lsinitramfs "/boot/initrd.img-$newk" | grep 'scripts/casper' >/dev/null || { echo "initrd thieu casper"; exit 1; }

# --- Don dep ---
: > /etc/machine-id
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /root/.bash_history
rm -f /usr/sbin/policy-rc.d
EOF

# File tuy bien rieng: mint-remaster/overlay/etc/... se duoc chep vao he thong
[ -d "$OVERLAY" ] && cp -r --preserve=mode "$OVERLAY/." "$R/"

chroot "$R" /usr/bin/env KERNEL_PKG="$KERNEL_PKG" \
  REMOVE_PKGS="$REMOVE_PKGS" ADD_PKGS="$ADD_PKGS" \
  DISABLE_UNITS="$DISABLE_UNITS" DISABLE_RDD_SANDBOX="$DISABLE_RDD_SANDBOX" \
  bash /tmp/customize.sh

chroot "$R" dpkg-query -W --showformat='${Package}\t${Version}\n' > "$STAGE/casper/filesystem.manifest"
rm -f "$R/tmp/customize.sh"
rm -f "$R/etc/resolv.conf"
mv -T "$R/etc/resolv.conf.orig" "$R/etc/resolv.conf" 2>/dev/null || ln -s ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
cleanup

# USB live boot bang kernel nam tren ISO -> phai thay ca vmlinuz va initrd
newk=$(ls "$R"/boot/vmlinuz-* | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
initrd_path=$(awk '$1=="initrd"{print $2; exit}' "$STAGE/boot/grub/grub.cfg")
[[ "$initrd_path" == /casper/* ]] || { echo "Khong doc duoc duong dan initrd tu grub.cfg"; exit 1; }
cp "$R/boot/vmlinuz-$newk" "$STAGE/casper/vmlinuz"
cp "$R/boot/initrd.img-$newk" "$STAGE$initrd_path"

echo "== 5. Dong goi squashfs (zstd, giai nen nhanh tren CPU yeu) =="
du -sx --block-size=1 "$R" | cut -f1 > "$STAGE/casper/filesystem.size"
mksquashfs "$R" "$STAGE/casper/filesystem.squashfs" \
  -comp zstd -Xcompression-level 19 -b 1M -noappend -no-progress \
  -wildcards -e 'var/cache/apt/archives/*.deb' 'tmp/*' 'var/tmp/*'
if findmnt -rn -o TARGET | grep -q "^$R/"; then echo "Con mount trong $R, dung lai"; exit 1; fi
rm -rf --one-file-system "$R"

echo "== 6. Sua grub: bat san persistent, tat PSR i915 =="
for f in "$STAGE/boot/grub/grub.cfg" "$STAGE/boot/grub/loopback.cfg"; do
  [ -f "$f" ] || continue
  sed -i '0,/quiet splash --/s//persistent i915.enable_psr=0 mem_sleep_default=s2idle quiet splash --/' "$f"
  grep -q 'persistent i915.enable_psr=0 mem_sleep_default=s2idle' "$f" || { echo "Khong tim thay dong 'quiet splash --' trong $f"; exit 1; }
done
g="$STAGE/boot/grub/grub.cfg"
if grep -qE '^[[:space:]]*set timeout=' "$g"; then
  sed -i -E 's/^([[:space:]]*set timeout=).*/\13/' "$g"
else
  sed -i '1i set default=0\nset timeout=3' "$g"
fi

echo "== 7. Cap nhat md5sum.txt =="
grep -vE ' \./(casper/(filesystem\.(squashfs|manifest|size)|vmlinuz|initrd[^ ]*)|boot/grub/(grub|loopback)\.cfg)$' \
  "$WORK/md5sum.txt" > "$WORK/md5sum.new"
( cd "$STAGE" && md5sum ./casper/filesystem.squashfs ./casper/filesystem.manifest \
    ./casper/filesystem.size ./casper/vmlinuz ".$initrd_path" ./boot/grub/grub.cfg ./boot/grub/loopback.cfg ) >> "$WORK/md5sum.new"

echo "== 8. Tao ISO moi (giu nguyen cau truc boot cua ISO goc) =="
xorriso -indev "$ISO" -outdev "$OUTISO" -boot_image any replay \
  -map "$STAGE/casper/filesystem.squashfs" /casper/filesystem.squashfs \
  -map "$STAGE/casper/filesystem.manifest" /casper/filesystem.manifest \
  -map "$STAGE/casper/filesystem.size" /casper/filesystem.size \
  -map "$STAGE/casper/vmlinuz" /casper/vmlinuz \
  -map "$STAGE$initrd_path" "$initrd_path" \
  -map "$STAGE/boot/grub/grub.cfg" /boot/grub/grub.cfg \
  -map "$STAGE/boot/grub/loopback.cfg" /boot/grub/loopback.cfg \
  -map "$WORK/md5sum.new" /md5sum.txt \
  -commit

( cd "$OUT" && sha256sum "${OUTISO##*/}" > "${OUTISO##*/}.sha256" )
chmod a+r "$OUTISO" "$OUTISO.sha256"
ls -lh "$OUTISO"
xorriso -indev "$OUTISO" -report_el_torito plain 2>&1 | head -20
echo "XONG"
