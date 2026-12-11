#!/usr/bin/env bash
# Bien ISO da remaster thanh anh dia CAI SAN (GPT + UEFI + ext4) de ghi thang ra USB / the nho.
# Chay sau remaster.sh. PASSWORD de trong = mat khau tam trung ten dang nhap.
set -euo pipefail

ISO="${ISO:-$PWD/out/linuxmint-xfce-remaster.iso}"
USERNAME="${USERNAME:-mint}"
PASSWORD="${PASSWORD:-}"
W="${DWORK:-$PWD/disk-work}"
OUT="${DOUT:-$PWD/out-disk}"
IMG="$OUT/mint-chromebook.bin"
R="$W/mnt"; S="$W/rootfs"
LOOP=""
[[ "$USERNAME" =~ ^[a-z][a-z0-9_-]{0,30}$ ]] && [ "$USERNAME" != root ] || { echo "Ten dang nhap khong hop le"; exit 1; }
[ -f "$ISO" ] || { echo "Khong thay $ISO"; exit 1; }
mkdir -p "$W" "$OUT" "$R"

cleanup() {
  for m in dev/pts dev proc sys boot/efi; do umount -lf "$R/$m" 2>/dev/null || true; done
  umount -lf "$R" 2>/dev/null || true
  [ -z "$LOOP" ] || losetup -d "$LOOP" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "== 1. Giai nen he thong tu ISO =="
xorriso -osirrox on -indev "$ISO" \
  -extract /casper/filesystem.squashfs "$W/fs.squashfs" \
  -extract /casper/vmlinuz "$W/vmlinuz"
unsquashfs -f -d "$S" "$W/fs.squashfs"
rm -f "$W/fs.squashfs" "$ISO"

echo "== 2. Tao anh dia =="
used=$(du -sxm "$S" | cut -f1)
size=$(( used + used / 10 + 2048 ))   # MiB; tu gian day o lan boot dau
truncate -s "${size}M" "$IMG"
sgdisk -n1:0:+512M -t1:ef00 -c1:EFI -n2:0:0 -t2:8300 -c2:mintroot "$IMG"
LOOP=$(losetup -fP --show "$IMG")
udevadm settle
mkfs.vfat -F32 -n EFI "${LOOP}p1"
mkfs.ext4 -q -L mintroot "${LOOP}p2"
mount "${LOOP}p2" "$R"
cp -a "$S/." "$R/"
rm -rf "$S"
mkdir -p "$R/boot/efi"
mount "${LOOP}p1" "$R/boot/efi"

ruuid=$(blkid -s UUID -o value "${LOOP}p2")
euuid=$(blkid -s UUID -o value "${LOOP}p1")
cat > "$R/etc/fstab" <<EOF
UUID=$ruuid / ext4 noatime,errors=remount-ro 0 1
UUID=$euuid /boot/efi vfat umask=0077 0 1
EOF

kver=$(ls "$R/lib/modules" | sort -V | tail -1)
[ -f "$R/boot/vmlinuz-$kver" ] || cp "$W/vmlinuz" "$R/boot/vmlinuz-$kver"

echo "== 3. Cau hinh trong chroot =="
mount --bind /dev "$R/dev"
mount -t devpts devpts "$R/dev/pts"
mount -t proc proc "$R/proc"
mount -t sysfs sys "$R/sys"
mv -T "$R/etc/resolv.conf" "$R/etc/resolv.conf.orig" 2>/dev/null || true
cp -L /run/systemd/resolve/resolv.conf "$R/etc/resolv.conf"

cat > "$R/tmp/disk.sh" <<'CHROOT'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C HOME=/root
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d; chmod 755 /usr/sbin/policy-rc.d

apt-get update
apt-get install -y --no-install-recommends grub-efi-amd64 grub-efi-amd64-bin cloud-guest-utils

# Go thanh phan chi dung cho ban Live
pk=$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'casper' 'ubiquity*' 2>/dev/null | awk '$1=="ii"{print $2}')
if [ -n "$pk" ]; then
  plan=$(apt-get -s purge $pk)
  if grep -Eq '^(Remv|Purg) (mint-meta|xfce4|lightdm|xorg |network-manager|firefox|linux-image|libreoffice)' <<<"$plan"; then
    echo "::warning::Go casper/ubiquity se keo theo goi quan trong, BO QUA"
  else
    apt-get purge -y $pk
  fi
fi

systemctl disable usb-persist.service 2>/dev/null || true
rm -f /etc/systemd/system/usb-persist.service /usr/local/bin/usb-persist /etc/xdg/autostart/live-tweak.desktop

# May cai that: bat lai trinh cap nhat cua Mint
for a in mintupdate mintreport; do
  f="/etc/xdg/autostart/$a.desktop"
  [ ! -f "$f" ] || sed -i '/^Hidden=true$/d' "$f"
done

# Khong con sudo khong mat khau -> de polkit hoi mat khau
[ ! -f /usr/local/bin/chon-mui-gio ] || sed -i 's/sudo timedatectl/timedatectl/' /usr/local/bin/chon-mui-gio

# Bo cac muc chi co tren Live khoi script kiem tra
if [ -f /usr/local/bin/kiem-tra ]; then
  sed -i -e 's/ persistent; do/; do/' -e 's/sudo -n /sudo /' \
    -e '/Luu du lieu USB/d' -e '/usb-persist/d' -e '/casper-rw/d' \
    -e '/khong khoa man hinh khi gap nap/d' -e '/khong tu khoi dong/s/^  \[ -f.*/  :/' \
    /usr/local/bin/kiem-tra
fi

echo mint > /etc/hostname
printf '127.0.0.1 localhost\n127.0.1.1 mint\n::1 localhost ip6-localhost ip6-loopback\n' > /etc/hosts
locale-gen en_US.UTF-8
update-locale LANG=en_US.UTF-8

# Tai khoan
useradd -m -s /bin/bash "$USERNAME"
for g in sudo adm cdrom dip plugdev lpadmin audio video netdev; do
  getent group "$g" >/dev/null && usermod -aG "$g" "$USERNAME"
done
printf '%s:%s\n' "$USERNAME" "${PASSWORD:-$USERNAME}" | chpasswd
# Da tu dat mat khau thi khong nhac doi
[ -z "$PASSWORD" ] || runuser -u "$USERNAME" -- touch "/home/$USERNAME/.passwd-ok"

# Lan dang nhap dau: gap nap = ngu; nhac doi mat khau cho den khi doi xong
cat > /usr/local/bin/lan-dau <<'FIRST'
#!/bin/sh
if [ ! -e "$HOME/.lid-ok" ]; then
  sleep 5
  for a in ac battery; do
    xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-$a -n -t uint -s 1
  done && touch "$HOME/.lid-ok"
fi
[ -e "$HOME/.passwd-ok" ] || xfce4-terminal -x sh -c 'echo "Hay doi mat khau tam:"; passwd && touch "$HOME/.passwd-ok"; echo "Nhan Enter de dong"; read x'
FIRST
chmod 755 /usr/local/bin/lan-dau
printf '[Desktop Entry]\nType=Application\nName=Thiet lap lan dau\nExec=/usr/local/bin/lan-dau\n' > /etc/xdg/autostart/lan-dau.desktop

# Gian phan vung cho day USB / the nho o lan boot dau
cat > /usr/local/sbin/grow-root <<'GROW'
#!/bin/sh
set -e
part=$(findmnt -no SOURCE /)
disk=/dev/$(lsblk -dno PKNAME "$part")
num=$(cat "/sys/class/block/${part##*/}/partition")
growpart "$disk" "$num" || [ $? -eq 1 ]
resize2fs "$part"
systemctl disable grow-root.service
GROW
chmod 755 /usr/local/sbin/grow-root
cat > /etc/systemd/system/grow-root.service <<'UNIT'
[Unit]
Description=Gian phan vung goc (lan boot dau)
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/grow-root
[Install]
WantedBy=multi-user.target
UNIT
systemctl enable grow-root.service

# Bootloader: duong dan mac dinh EFI/BOOT de boot duoc tu USB
mkdir -p /etc/default/grub.d
printf 'GRUB_DISABLE_OS_PROBER=true\nGRUB_TIMEOUT=3\nGRUB_TIMEOUT_STYLE=menu\n' > /etc/default/grub.d/98-usb.cfg
update-initramfs -c -k "$KVER" || update-initramfs -u -k "$KVER"
grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable --no-nvram --no-uefi-secure-boot
update-grub
# Neu grub ghi ten loop thay vi UUID thi sua lai
sed -i -E "s#root=/dev/loop[0-9]+p2#root=UUID=$RUUID#g" /boot/grub/grub.cfg

: > /etc/machine-id
apt-get clean
rm -rf /var/lib/apt/lists/* /usr/sbin/policy-rc.d
CHROOT

chroot "$R" /usr/bin/env USERNAME="$USERNAME" PASSWORD="$PASSWORD" KVER="$kver" RUUID="$ruuid" bash /tmp/disk.sh

echo "== 4. Kiem tra va dong lai =="
rm -f "$R/tmp/disk.sh" "$R/etc/resolv.conf"
mv -T "$R/etc/resolv.conf.orig" "$R/etc/resolv.conf" 2>/dev/null || ln -s ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
test -s "$R/boot/efi/EFI/BOOT/BOOTX64.EFI"
test -s "$R/boot/initrd.img-$kver"
grep -q "root=UUID=$ruuid" "$R/boot/grub/grub.cfg"
cleanup; LOOP=""
chmod a+r "$IMG"
ls -lh "$IMG"
echo "XONG"
