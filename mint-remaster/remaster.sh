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
REMOVE_PKGS="${REMOVE_PKGS:-thunderbird hexchat transmission-gtk pidgin hypnotix rhythmbox warpinator webapp-manager thingy drawing simple-scan onboard sticky mintbackup timeshift mintwelcome orca speech-dispatcher brltty system-config-printer hplip ibus*}"
# Cai them
ADD_PKGS="${ADD_PKGS:-systemd-zram-generator tlp thermald fcitx5 fcitx5-unikey fcitx5-config-qt fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-frontend-qt5 im-config intel-media-va-driver-non-free vainfo swh-plugins zenity}"
# Tat dich vu nen
DISABLE_UNITS="${DISABLE_UNITS:-cups.service cups-browsed.service ModemManager.service apt-daily.timer apt-daily-upgrade.timer avahi-daemon.service avahi-daemon.socket man-db.timer motd-news.timer fwupd-refresh.timer e2scrub_all.timer update-notifier-download.timer update-notifier-motd.timer ua-timer.timer unattended-upgrades.service NetworkManager-wait-online.service}"
# Kernel moi, cai xong se khoa update
KERNEL_PKG="${KERNEL_PKG:-linux-generic-hwe-24.04}"
# Phien ban kernel toi thieu chap nhan (ha xuong neu HWE chua len ban nay)
MIN_KERNEL="${MIN_KERNEL:-6.19}"
# Nang kernel HWE len ISO (true/false). false = giu nguyen kernel + initrd cua ISO goc (an toan nhat)
UPGRADE_KERNEL="${UPGRADE_KERNEL:-false}"
# Tu dong cap nhat goi: off | security | all (khong bao gio dong vao kernel/grub/casper)
AUTO_UPDATE="${AUTO_UPDATE:-off}"
# Mui gio mac dinh (xem danh sach: timedatectl list-timezones)
TIMEZONE="${TIMEZONE:-Asia/Ho_Chi_Minh}"
case "$UPGRADE_KERNEL" in true|false) ;; *) echo "UPGRADE_KERNEL phai la true hoac false"; exit 1;; esac
case "$AUTO_UPDATE" in off|security|all) ;; *) echo "AUTO_UPDATE phai la off, security hoac all"; exit 1;; esac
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
rm -f "$ISO"
if command -v aria2c >/dev/null 2>&1; then
  aria2c -x 4 -s 4 -k 1M -c \
    --max-tries=5 --retry-wait=5 --timeout=30 --summary-interval=15 \
    -d "${ISO%/*}" -o "${ISO##*/}" "$ISO_URL"
else
  n=0
  until [ "$n" -ge 5 ]; do
    curl --http1.1 -fL -C - \
      --no-progress-meter \
      --connect-timeout 15 \
      --speed-time 30 --speed-limit 10000 \
      -o "$ISO" "$ISO_URL" && break
    n=$((n + 1))
    echo "::warning::Tai ISO bi gian doan (lan $n/5), thu resume sau 5s..."
    sleep 5
  done
  [ "$n" -lt 5 ] || { echo "Tai ISO that bai sau 5 lan thu"; exit 1; }
fi

base="${ISO_URL%/*}"
name="${ISO_URL##*/}"
curl --http1.1 -fL --retry 5 --retry-all-errors --no-progress-meter \
  -o "$WORK/sha256sum.txt" "$base/sha256sum.txt"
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
if [ "$UPGRADE_KERNEL" = "true" ]; then
  apt-get -y install --install-recommends "$KERNEL_PKG"
  newk=$(ls /boot/vmlinuz-* | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
  if ! dpkg --compare-versions "$newk" ge "$MIN_KERNEL"; then echo "Kernel moi nhat chi la $newk (< $MIN_KERNEL). Ha MIN_KERNEL neu chap nhan."; exit 1; fi
  [ -s "/boot/initrd.img-$newk" ] || update-initramfs -c -k "$newk"
  echo "Kernel mac dinh sau khi cai: $newk"
else
  echo "Giu nguyen kernel cua ISO goc (UPGRADE_KERNEL=false)"
fi
dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'linux-image*' 'linux-headers*' 'linux-modules*' 'linux-generic*' 2>/dev/null \
  | awk '$1=="ii"{print $2}' | xargs -r apt-mark hold

# --- Go bo tung app, kiem tra truoc (dry-run) ---
# Danh dau moi thu mint-meta keo theo la "manual" de go 1 app khong keo sap he thong
for m in $(dpkg-query -W -f='${Package}\n' 'mint-meta*' 2>/dev/null); do
  for d in $(apt-cache depends --installed "$m" | awk '/Depends:|Recommends:/{print $2}' | grep -v '^<'); do
    apt-mark manual "$d" >/dev/null 2>&1 || true
  done
done
core='^(Purg|Remv) (xfce4-session|xfce4-panel|xfdesktop4|thunar|firefox|casper|ubiquity|network-manager|xorg|xserver-xorg|lightdm|linux-image|pipewire|wireplumber|mintstick)'
set -f
for pat in $REMOVE_PKGS; do
  for p in $(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "$pat" 2>/dev/null | awk '$1=="ii"{print $2}'); do
    plan=$(apt-get -s purge "$p")
    if grep -Eq "$core" <<<"$plan"; then
      echo "::warning::Bo qua $p vi go no se keo theo goi loi"
    else
      apt-get -y purge "$p"
    fi
  done
done

set +f

# --- Cai them ---
plan=$(apt-get -s install --no-install-recommends $ADD_PKGS)
if grep -q '^Remv ' <<<"$plan"; then
  echo "::warning::Cai them se go cac goi: $(awk '$1=="Remv"{printf "%s ",$2}' <<<"$plan")"
fi
apt-get -y install --no-install-recommends $ADD_PKGS

# Don goi mo coi sau khi go app, co kiem tra truoc (dry-run)
plan=$(apt-get -s autoremove --purge)
if grep -Eq "$core" <<<"$plan"; then
  echo "::warning::autoremove se cham goi loi, BO QUA"
else
  apt-get -y autoremove --purge
fi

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

# Xoa bieu tuong "Install Linux Mint" tren Desktop/Menu cho ban chay USB
rm -f /usr/share/applications/ubiquity*.desktop /etc/skel/Desktop/ubiquity*.desktop

# Tat man hinh cam ung (Xorg bo qua thiet bi); touchpad va chuot khong bi anh huong
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/99-no-touchscreen.conf <<'NOTOUCH'
Section "InputClass"
    Identifier "disable touchscreen"
    MatchIsTouchscreen "on"
    Option "Ignore" "on"
EndSection
NOTOUCH

# Chon fcitx5 lam bo go mac dinh + tu khoi dong cung Xfce
echo 'run_im fcitx5' > /etc/skel/.xinputrc
mkdir -p /etc/xdg/autostart
cat > /etc/xdg/autostart/fcitx5.desktop <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Fcitx 5
Exec=fcitx5 -d
DESKTOP

# Tuy chinh rieng cho phien Live USB: xoa icon cai neu con sot + tat khoa man hinh khi gap nap
cat > /etc/xdg/autostart/live-tweak.desktop <<'LIVETWEAK'
[Desktop Entry]
Type=Application
Name=Live USB Tweaks
Exec=sh -c 'grep -qw boot=casper /proc/cmdline && { rm -f "$HOME"/Desktop/ubiquity*.desktop; xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lock-screen-suspend-hibernate -n -t bool -s false; for a in ac battery; do xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-$a -n -t uint -s 1; done; } || true'
LIVETWEAK

# Bao ve loa ngoai Chromebook (HPF 180Hz + Gain 45% + Limiter -3dB), giu nguyen tai nghe/BT
mkdir -p /etc/pipewire/pipewire.conf.d /etc/wireplumber/main.lua.d
cat > /etc/pipewire/pipewire.conf.d/50-speaker-protect.conf <<'PIPEWIRE'
context.modules = [
  { name = libpipewire-module-filter-chain
    args = {
      node.description = "Speakers (Safe)"
      media.name       = "Speakers (Safe)"
      filter.graph = {
        nodes = [
          { type = builtin name = hp_l label = bq_highpass control = { "Freq" = 180.0 "Q" = 0.707 } }
          { type = builtin name = hp_r label = bq_highpass control = { "Freq" = 180.0 "Q" = 0.707 } }
          { type = builtin name = gain_l label = mixer control = { "Gain 1" = 0.45 } }
          { type = builtin name = gain_r label = mixer control = { "Gain 1" = 0.45 } }
          { type = ladspa name = limiter
            plugin = /usr/lib/ladspa/fast_lookahead_limiter_1913.so
            label = fastLookaheadLimiter
            control = {
              "Input gain (dB)" = 0.0
              "Limit (dB)" = -3.0
              "Release time (s)" = 0.25
            }
          }
        ]
        links = [
          { output = "hp_l:Out" input = "gain_l:In 1" }
          { output = "hp_r:Out" input = "gain_r:In 1" }
          { output = "gain_l:Out" input = "limiter:Input 1" }
          { output = "gain_r:Out" input = "limiter:Input 2" }
        ]
        inputs  = [ "hp_l:In" "hp_r:In" ]
        outputs = [ "limiter:Output 1" "limiter:Output 2" ]
      }
      audio.channels = 2
      audio.position = [ FL FR ]
      capture.props = {
        node.name        = "speaker_protected"
        media.class      = "Audio/Sink"
        priority.session = 950
      }
      playback.props = {
        node.name           = "speaker_protected.out"
        target.object       = "alsa_output.pci-0000_00_0e.0-platform-glk_da7219_def.HiFi__hw_sofglkda7219max__sink"
        node.passive        = true
        node.dont-fallback  = true
      }
    }
  }
]
PIPEWIRE

cat > /etc/wireplumber/main.lua.d/51-speaker-protect.lua <<'WIREPLUMBER'
alsa_monitor.rules = alsa_monitor.rules or {}
table.insert(alsa_monitor.rules, {
  matches = {
    {
      { "node.name", "equals", "alsa_output.pci-0000_00_0e.0-platform-glk_da7219_def.HiFi__hw_sofglkda7219max__sink" },
    },
  },
  apply_properties = {
    ["priority.session"] = 500,
  },
})
WIREPLUMBER

cat > /usr/local/bin/speaker-protect-init <<'SPKINIT'
#!/usr/bin/env bash
sink="alsa_output.pci-0000_00_0e.0-platform-glk_da7219_def.HiFi__hw_sofglkda7219max__sink"
# Chi mo loa that 100% khi bo loc DA noi vao no; nguoc lai giu 40% de bao ve loa
for _ in $(seq 1 15); do
  if pw-link -l 2>/dev/null | grep -A4 "^$sink:playback_" | grep -qF '|<- speaker_protected.out:'; then
    pactl set-sink-volume "$sink" 100% 2>/dev/null || true
    pactl set-default-sink speaker_protected 2>/dev/null || true
    exit 0
  fi
  sleep 1
done
pactl set-sink-volume "$sink" 40% 2>/dev/null || true
SPKINIT
chmod 755 /usr/local/bin/speaker-protect-init

cat > /etc/xdg/autostart/speaker-protect-init.desktop <<'SPKDESKTOP'
[Desktop Entry]
Type=Application
Name=Init Safe Speaker Volume
Exec=/usr/local/bin/speaker-protect-init
SPKDESKTOP

# Tao phan vung persistence tren chinh USB dang chay (chi can chay 1 lan)
cat > /usr/local/bin/usb-persist <<'HELPER'
#!/usr/bin/env bash
set -euo pipefail
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
if lsblk -rno LABEL | grep -xE 'casper-rw|writable' >/dev/null; then
  echo "Da co phan vung persistence."; exit 0
fi
src=$(findmnt -no SOURCE /cdrom) || { echo "Khong chay tu USB live."; exit 1; }
pk=$(lsblk -dno PKNAME "$src"); disk=${pk:+/dev/$pk}; disk=${disk:-$src}
[ "$(lsblk -dno TRAN "$disk")" = usb ] || { echo "$disk khong phai USB, dung lai."; exit 1; }
lsblk -o NAME,SIZE,FSTYPE,LABEL "$disk"
if [ "${1:-}" != --auto ]; then
  read -rp "Tao phan vung luu du lieu o cho trong cua $disk? (go yes) " a
  [ "$a" = yes ] || exit 1
fi
big() { [ "$(lsblk -bdno SIZE "$1")" -gt 1073741824 ]; }  # > 1 GiB
last() { lsblk -rnpo NAME,TYPE "$disk" | awk '$2=="part"{print $1}' | sort -V | tail -1; }
# Phan vung trong tu lan chay truoc (neu co) thi dung lai
p=$(last)
# (ISO co the co phan vung dem rat nho khong co filesystem: khong duoc dung toi)
if [ -z "$p" ] || ! big "$p" || [ -n "$(blkid -p -o value -s TYPE "$p" || true)" ]; then
  old=$p
  if [ "$(blkid -p -o value -s PTTYPE "$disk")" = gpt ]; then
    sfdisk --no-reread --force --relocate gpt-bak-std "$disk"
  fi
  echo ',,L' | sfdisk --no-reread --force --append "$disk"
  partx -a "$disk" 2>/dev/null || true
  udevadm settle
  p=$(last)
  [ "$p" != "$old" ] || { echo "Khoi dong lai roi chay usb-persist lan nua."; exit 0; }
fi
big "$p" || { echo "Khong du cho trong tren USB."; exit 1; }
mkfs.ext4 -F -L casper-rw "$p"
udevadm settle
touch /run/usb-persist-created
echo "Xong. Khoi dong lai de bat dau luu du lieu."
HELPER
chmod 755 /usr/local/bin/usb-persist

# Lan boot USB dau tien: tu tao persistence roi khoi dong lai
cat > /etc/systemd/system/usb-persist.service <<'UNIT'
[Unit]
Description=Tao phan vung persistence tren USB (lan dau)
ConditionKernelCommandLine=boot=casper
ConditionKernelCommandLine=persistent

[Service]
Type=oneshot
ExecStart=/usr/local/bin/usb-persist --auto
# Chi khoi dong lai khi VUA tao xong (tranh lap vo han)
ExecStartPost=/bin/sh -c '[ ! -e /run/usb-persist-created ] || systemctl --no-block reboot'

[Install]
WantedBy=multi-user.target
UNIT
systemctl enable usb-persist.service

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
  if [ "$AUTO_UPDATE" != "off" ]; then
    case "$u" in apt-daily.timer|apt-daily-upgrade.timer|unattended-upgrades.service) continue;; esac
  fi
  systemctl disable "$u" 2>/dev/null || true
done

# --- Mui gio mac dinh ---
if [ -e "/usr/share/zoneinfo/$TIMEZONE" ]; then
  ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
  echo "$TIMEZONE" > /etc/timezone
else
  echo "::warning::Mui gio '$TIMEZONE' khong hop le, giu nguyen mui gio cu"
fi

# Cong cu chon lai mui gio ngay tren may dang chay (Menu -> Chon mui gio)
cat > /usr/local/bin/chon-mui-gio <<'TZPICK'
#!/usr/bin/env bash
cur=$(timedatectl show -p Timezone --value 2>/dev/null)
tz=$(timedatectl list-timezones | zenity --list --title="Chon mui gio" \
  --text="Hien tai: ${cur}" --column="Mui gio" --width=380 --height=520) || exit 0
[ -n "$tz" ] || exit 0
if sudo timedatectl set-timezone "$tz"; then
  zenity --info --text="Da dat mui gio: $tz" 2>/dev/null || true
else
  zenity --error --text="Khong dat duoc mui gio" 2>/dev/null || true
fi
TZPICK
chmod 755 /usr/local/bin/chon-mui-gio
cat > /usr/share/applications/chon-mui-gio.desktop <<'TZDESK'
[Desktop Entry]
Type=Application
Name=Chon mui gio
Name[vi]=Chọn múi giờ
Comment=Doi mui gio he thong
Exec=/usr/local/bin/chon-mui-gio
Icon=preferences-system-time
Categories=Settings;System;
TZDESK

# --- Tu dong cap nhat (off | security | all), khong bao gio dong vao kernel/grub/casper ---
if [ "$AUTO_UPDATE" != "off" ]; then
  . /etc/os-release
  base="${UBUNTU_CODENAME:-noble}"
  mintc="${VERSION_CODENAME:-zena}"
  apt-get -y install --no-install-recommends unattended-upgrades
  cat > /etc/apt/apt.conf.d/20auto-upgrades <<'AUTOPER'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
AUTOPER
  {
    echo '#clear Unattended-Upgrade::Allowed-Origins;'
    echo '#clear Unattended-Upgrade::Origins-Pattern;'
    echo 'Unattended-Upgrade::Origins-Pattern {'
    echo "  \"origin=Ubuntu,codename=${base}-security\";"
    if [ "$AUTO_UPDATE" = "all" ]; then
      echo "  \"origin=Ubuntu,codename=${base}-updates\";"
      echo "  \"origin=linuxmint,codename=${mintc}\";"
    fi
    echo '};'
    echo 'Unattended-Upgrade::Package-Blacklist { "linux-"; "grub"; "casper"; "ubiquity"; "initramfs-tools"; };'
    echo 'Unattended-Upgrade::Automatic-Reboot "false";'
    echo 'Unattended-Upgrade::Remove-Unused-Dependencies "false";'
    echo 'Unattended-Upgrade::MinimalSteps "true";'
    echo 'Unattended-Upgrade::Skip-Updates-On-Metered-Connections "true";'
  } > /etc/apt/apt.conf.d/52auto-update-custom
  if [ "$AUTO_UPDATE" = "all" ] && ! apt-cache policy | grep -q 'o=linuxmint'; then
    echo "::warning::Khong thay origin linuxmint trong apt-cache policy, mau cap nhat Mint co the khong khop"
  fi
fi

# --- Firefox: tat AV1 (N4020 khong giai ma phan cung duoc), giam ghi USB, bo man hinh lan dau ---
# Kiem tra sau khi boot: mo about:policies, phai thay "Active"
mkdir -p /etc/firefox/policies
cat > /etc/firefox/policies/policies.json <<'FFPOLICY'
{
  "policies": {
    "DisableTelemetry": true,
    "DisableFirefoxStudies": true,
    "DontCheckDefaultBrowser": true,
    "OverrideFirstRunPage": "",
    "OverridePostUpdatePage": "",
    "Preferences": {
      "media.av1.enabled": { "Value": false, "Status": "default" },
      "browser.cache.disk.enable": { "Value": false, "Status": "default" },
      "browser.sessionstore.interval": { "Value": 300000, "Status": "default" }
    }
  }
}
FFPOLICY

# Nap san Firefox vao RAM sau khi dang nhap (USB doc lan dau rat cham)
cat > /etc/xdg/autostart/firefox-warmup.desktop <<'FFWARM'
[Desktop Entry]
Type=Application
Name=Firefox warm-up
Exec=sh -c 'grep -qw boot=casper /proc/cmdline && { sleep 15; nice -n 19 cat /usr/lib/firefox/libxul.so /usr/lib/firefox/firefox >/dev/null 2>&1; } || true'
FFWARM

# An cac app chay nen khong can tren USB live (khong go, chi tat tu khoi dong)
for a in mintupdate mintreport mintwelcome; do
  f="/etc/xdg/autostart/$a.desktop"
  if [ -f "$f" ]; then
    sed -i '0,/^\[Desktop Entry\]/s//[Desktop Entry]\nHidden=true/' "$f"
  fi
done

# Dong bo gio sau khi mang len (RTC Chromebook co the lech -> loi chung chi TLS)
systemctl enable systemd-timesyncd.service 2>/dev/null || true

# Tao lai initramfs (co casper) cho kernel moi, sau khi da cau hinh xong (chi khi nang kernel)
if [ "$UPGRADE_KERNEL" = "true" ]; then
  newk=$(ls /boot/vmlinuz-* | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
  update-initramfs -u -k "$newk"
  lsinitramfs "/boot/initrd.img-$newk" | grep 'scripts/casper' >/dev/null || { echo "initrd thieu casper"; exit 1; }
fi

# --- Don dep ---
: > /etc/machine-id
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /root/.bash_history
rm -f /usr/sbin/policy-rc.d
# Script kiem tra cac mod + bieu tuong san tren man hinh chinh
cat > /usr/local/bin/kiem-tra <<'KIEMTRA'
#!/usr/bin/env bash
# Chay tren Live USB da boot, bang user thuong (KHONG sudo): bash kiem-tra.sh
P=0; F=0
ok()  { echo "  [OK]  $1"; P=$((P+1)); }
bad() { echo "  [LOI] $1"; F=$((F+1)); }
t()   { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
has() { grep -qF -- "$2" "$1"; }
inst(){ dpkg-query -W -f='${db:Status-Abbrev}\n' "$1" 2>/dev/null | grep -q '^ii'; }
h()   { echo; echo "== $1 =="; }

h "Goi da go (khong duoc con)"
set -f
for p in thunderbird hexchat transmission-gtk pidgin hypnotix rhythmbox warpinator webapp-manager thingy drawing simple-scan onboard sticky mintbackup timeshift mintwelcome orca speech-dispatcher brltty system-config-printer hplip 'ibus*'; do
  left=$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "$p" 2>/dev/null | awk '$1=="ii"{printf "%s ",$2}')
  if [ -z "$left" ]; then ok "$p"; else bad "con: $left"; fi
done
set +f

h "Goi can co"
for p in libreoffice-writer libreoffice-calc libreoffice-impress systemd-zram-generator tlp thermald fcitx5 fcitx5-unikey fcitx5-config-qt fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-frontend-qt5 im-config intel-media-va-driver-non-free vainfo swh-plugins zenity; do
  t "$p" inst "$p"
done

h "Kernel va goi bi khoa"
echo "  Kernel: $(uname -r)"
t "alsa-ucm-conf da hold" sh -c 'apt-mark showhold | grep -qx alsa-ucm-conf'
t "kernel da hold" sh -c 'apt-mark showhold | grep -q "^linux-image"'
for a in i915.enable_psr=0 mem_sleep_default=s2idle persistent; do t "cmdline: $a" grep -qw -- "$a" /proc/cmdline; done
t "PSR dang tat (can sudo)" sh -c 'sudo -n cat /sys/module/i915/parameters/enable_psr | grep -qx 0'
t "suspend s2idle" grep -qF '[s2idle]' /sys/power/mem_sleep
t "grub cho ban cai dat" test -f /etc/default/grub.d/99-chromebook.cfg

h "zram va dich vu"
t "swap zram dang bat" sh -c 'swapon --show=NAME --noheadings | grep -q zram'
t "swappiness=100" grep -qx 100 /proc/sys/vm/swappiness
t "page-cluster=0" grep -qx 0 /proc/sys/vm/page-cluster
units="cups.service cups-browsed.service ModemManager.service avahi-daemon.service avahi-daemon.socket man-db.timer motd-news.timer fwupd-refresh.timer e2scrub_all.timer update-notifier-download.timer update-notifier-motd.timer ua-timer.timer NetworkManager-wait-online.service"
if [ -f /etc/apt/apt.conf.d/52auto-update-custom ]; then
  echo "  Auto update: BAT"
else
  echo "  Auto update: TAT"
  units="$units apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service"
fi
for u in $units; do
  s=$(systemctl is-enabled "$u" 2>/dev/null)
  if [ "$s" = enabled ]; then bad "$u van enabled"; else ok "$u (${s:-khong co})"; fi
done
t "timesyncd enabled" systemctl is-enabled systemd-timesyncd

h "Bo go tieng Viet"
for v in GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx LIBVA_DRIVER_NAME=iHD MOZ_X11_EGL=1; do t "$v" has /etc/environment "$v"; done
t "fcitx5 dang chay" pgrep -x fcitx5
t "profile co unikey" has "$HOME/.config/fcitx5/profile" unikey

h "Am thanh"
t "plugin limiter" test -f /usr/lib/ladspa/fast_lookahead_limiter_1913.so
t "sink Chromebook that" sh -c 'pactl list short sinks | grep -q sofglkda7219'
t "sink speaker_protected" sh -c 'pactl list short sinks | grep -q speaker_protected'
echo "  Sink mac dinh: $(pactl get-default-sink 2>/dev/null)"

h "Ban phim va video"
t "keyd dang chay" systemctl is-active keyd
t "cros.conf" test -s /etc/keyd/cros.conf
t "libinput quirks" test -s /etc/libinput/local-overrides.quirks
t "VA-API giai ma H264" sh -c 'LIBVA_DRIVER_NAME=iHD vainfo 2>/dev/null | grep -q "H264.*VLD"'

t "da tat cam ung" test -f /etc/X11/xorg.conf.d/99-no-touchscreen.conf

h "Firefox, mui gio, tuy chinh Live"
t "policies.json" has /etc/firefox/policies/policies.json media.av1.enabled
echo "  Mui gio: $(timedatectl show -p Timezone --value)"
t "chon-mui-gio" test -x /usr/local/bin/chon-mui-gio
t "khong con icon cai dat" sh -c '! ls "$HOME"/Desktop/ubiquity*.desktop'
t "gap nap = ngu (suspend)" sh -c 'xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-battery | grep -qx 1'
t "khong khoa man hinh khi gap nap" sh -c 'xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lock-screen-suspend-hibernate | grep -qx false'
for a in mintupdate mintreport mintwelcome; do
  f=/etc/xdg/autostart/$a.desktop
  [ -f "$f" ] && t "$a khong tu khoi dong" has "$f" Hidden=true
done

h "Luu du lieu USB"
t "usb-persist enabled" systemctl is-enabled usb-persist
t "co phan vung casper-rw" sh -c 'lsblk -rno LABEL | grep -qxE "casper-rw|writable"'

echo; echo "Tong: $P OK, $F LOI"
KIEMTRA
chmod 755 /usr/local/bin/kiem-tra

mkdir -p /etc/skel/Desktop
cat > /etc/skel/Desktop/kiem-tra.desktop <<'KTDESK'
[Desktop Entry]
Type=Application
Name=Kiem tra remaster
Exec=xfce4-terminal --hold -x /usr/local/bin/kiem-tra
Icon=utilities-terminal
Terminal=false
KTDESK
chmod 755 /etc/skel/Desktop/kiem-tra.desktop

# Danh dau tin cay de Xfce khong hoi khi mo bieu tuong
cat > /etc/xdg/autostart/kiem-tra-trust.desktop <<'KTTRUST'
[Desktop Entry]
Type=Application
Name=Trust Check Icon
Exec=sh -c 'f="$(xdg-user-dir DESKTOP)/kiem-tra.desktop"; [ -f "$f" ] && gio set "$f" metadata::xfce-exe-checksum "$(sha256sum "$f" | cut -d" " -f1)"'
KTTRUST

EOF

# File tuy bien rieng: mint-remaster/overlay/etc/... se duoc chep vao he thong
[ -d "$OVERLAY" ] && cp -r --preserve=mode "$OVERLAY/." "$R/"

chroot "$R" /usr/bin/env KERNEL_PKG="$KERNEL_PKG" MIN_KERNEL="$MIN_KERNEL" \
  UPGRADE_KERNEL="$UPGRADE_KERNEL" AUTO_UPDATE="$AUTO_UPDATE" TIMEZONE="$TIMEZONE" \
  REMOVE_PKGS="$REMOVE_PKGS" ADD_PKGS="$ADD_PKGS" \
  DISABLE_UNITS="$DISABLE_UNITS" DISABLE_RDD_SANDBOX="$DISABLE_RDD_SANDBOX" \
  bash /tmp/customize.sh

echo "== 4b. Patch am thanh va phim Chromebook =="
# Ghim commit/tag de ban build khong tu doi theo code ben thu ba
fetch() { # url ref thu_muc
  git init -q "$3"
  git -C "$3" fetch -q --depth 1 "$1" "$2"
  git -C "$3" checkout -q FETCH_HEAD
}
S="$WORK/src"; mkdir -p "$S"

# Am thanh Gemini Lake: cau hinh ALSA UCM cua chrultrabook
fetch https://github.com/WeirdTreeThing/alsa-ucm-conf-cros 109a49349d5a9cd1a3a3e42c88da67453bc35ce9 "$S/ucm"
cp -r "$S/ucm/ucm2/." "$R/usr/share/alsa/ucm2/"
cp -r "$S/ucm/overrides/." "$R/usr/share/alsa/ucm2/conf.d/"
chroot "$R" apt-mark hold alsa-ucm-conf   # tranh apt ghi de patch

# Hang phim tren: keyd + cau hinh vivaldi mac dinh (back, forward, refresh, ...)
fetch https://github.com/rvaiya/keyd refs/tags/v2.6.0 "$S/keyd"
make -C "$S/keyd"
make -C "$S/keyd" install DESTDIR="$R" PREFIX=/usr/local FORCE_SYSTEMD=1
fetch https://github.com/WeirdTreeThing/cros-keyboard-map 965a6839dcf17627e717dc07bfde0650f882679b "$S/keymap"
mkdir -p "$R/etc/keyd" "$R/etc/libinput"
python3 "$S/keymap/cros-keyboard-map.py" -f "$R/etc/keyd/cros.conf"
cat "$S/keymap/local-overrides.quirks" >> "$R/etc/libinput/local-overrides.quirks"
chroot "$R" systemctl enable keyd

chroot "$R" dpkg-query -W --showformat='${Package}\t${Version}\n' > "$STAGE/casper/filesystem.manifest"
rm -f "$R/tmp/customize.sh"
rm -f "$R/etc/resolv.conf"
mv -T "$R/etc/resolv.conf.orig" "$R/etc/resolv.conf" 2>/dev/null || ln -s ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
cleanup

# USB live boot bang kernel nam tren ISO -> khi nang kernel phai thay ca vmlinuz va initrd.
# Khi UPGRADE_KERNEL=false thi giu nguyen hai file nay tu ISO goc.
KERNEL_MAPS=()
KERNEL_MD5=()
KERNEL_DROP=''
if [ "$UPGRADE_KERNEL" = "true" ]; then
  newk=$(ls "$R"/boot/vmlinuz-* | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
  initrd_path=$(awk '$1=="initrd"{print $2; exit}' "$STAGE/boot/grub/grub.cfg")
  [[ "$initrd_path" == /casper/* ]] || { echo "Khong doc duoc duong dan initrd tu grub.cfg"; exit 1; }
  cp "$R/boot/vmlinuz-$newk" "$STAGE/casper/vmlinuz"
  cp "$R/boot/initrd.img-$newk" "$STAGE$initrd_path"
  KERNEL_MAPS=(-map "$STAGE/casper/vmlinuz" /casper/vmlinuz -map "$STAGE$initrd_path" "$initrd_path")
  KERNEL_MD5=(./casper/vmlinuz ".$initrd_path")
  KERNEL_DROP='|vmlinuz|initrd[^ ]*'
fi

echo "== 5. Dong goi squashfs (zstd, giai nen nhanh tren CPU yeu) =="
du -sx --block-size=1 "$R" | cut -f1 > "$STAGE/casper/filesystem.size"
mksquashfs "$R" "$STAGE/casper/filesystem.squashfs" \
  -comp zstd -Xcompression-level 19 -b 256K -noappend -no-progress \
  -wildcards -e 'var/cache/apt/archives/*.deb' 'tmp/*' 'var/tmp/*'
if findmnt -rn -o TARGET | grep -q "^$R/"; then echo "Con mount trong $R, dung lai"; exit 1; fi
rm -rf --one-file-system "$R"

echo "== 6. Sua grub: bat san persistent, tat PSR i915 =="
g="$STAGE/boot/grub/grub.cfg"
sed -i -E '0,/quiet splash (---?)/s//persistent i915.enable_psr=0 mem_sleep_default=s2idle noprompt quiet splash \1/' "$g"
grep -q 'persistent i915.enable_psr=0 mem_sleep_default=s2idle noprompt' "$g" || { echo "Khong tim thay dong 'quiet splash --' trong $g"; exit 1; }
if grep -qE '^[[:space:]]*set timeout=' "$g"; then
  sed -i -E 's/^([[:space:]]*set timeout=).*/\13/' "$g"
else
  sed -i '1i set default=0\nset timeout=3' "$g"
fi

lb="$STAGE/boot/grub/loopback.cfg"
if [ -f "$lb" ]; then
  if grep -Eq '^[[:space:]]*(source|configfile)[[:space:]]+(/boot/grub/)?grub\.cfg' "$lb"; then
    echo "loopback.cfg dung chung grub.cfg, giu nguyen."
  else
    sed -i -E '0,/quiet splash (---?)/s//persistent i915.enable_psr=0 mem_sleep_default=s2idle noprompt quiet splash \1/' "$lb"
    grep -q 'persistent i915.enable_psr=0 mem_sleep_default=s2idle noprompt' "$lb" || { echo "Khong tim thay dong 'quiet splash --' trong $lb"; exit 1; }
  fi
fi

echo "== 7. Cap nhat md5sum.txt =="
grep -vE ' \./(casper/(filesystem\.(squashfs|manifest|size)'"$KERNEL_DROP"')|boot/grub/(grub|loopback)\.cfg)$' \
  "$WORK/md5sum.txt" > "$WORK/md5sum.new"
( cd "$STAGE" && md5sum ./casper/filesystem.squashfs ./casper/filesystem.manifest \
    ./casper/filesystem.size "${KERNEL_MD5[@]}" ./boot/grub/grub.cfg ./boot/grub/loopback.cfg ) >> "$WORK/md5sum.new"

echo "== 8. Tao ISO moi (giu nguyen cau truc boot cua ISO goc) =="
xorriso -indev "$ISO" -outdev "$OUTISO" \
  -map "$STAGE/casper/filesystem.squashfs" /casper/filesystem.squashfs \
  -map "$STAGE/casper/filesystem.manifest" /casper/filesystem.manifest \
  -map "$STAGE/casper/filesystem.size" /casper/filesystem.size \
  "${KERNEL_MAPS[@]}" \
  -map "$STAGE/boot/grub/grub.cfg" /boot/grub/grub.cfg \
  -map "$STAGE/boot/grub/loopback.cfg" /boot/grub/loopback.cfg \
  -map "$WORK/md5sum.new" /md5sum.txt \
  -boot_image any replay \
  -commit

( cd "$OUT" && sha256sum "${OUTISO##*/}" > "${OUTISO##*/}.sha256" )
chmod a+r "$OUTISO" "$OUTISO.sha256"
ls -lh "$OUTISO"
xorriso -indev "$OUTISO" -report_el_torito plain 2>&1 | head -20
echo "XONG"