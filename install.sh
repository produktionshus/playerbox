#!/bin/bash
# Playerbox installer. Raspberry Pi OS Lite 64-bit (Trixie) on a Pi 5, flashed with
# " resize" removed from cmdline.txt (leaves room for the Companion partition):
#   copy this folder to the Pi, then:  sudo bash install.sh
#   Companion box without the player (e.g. a Pi 4):  sudo bash install.sh --companion-only
# Safe to re-run (e.g. after replacing logo.svg). Last step makes the SD card read-only.
set -e
cd "$(dirname "$0")"
ONLY=0; [ "$1" = --companion-only ] && ONLY=1
BOOT=/boot/firmware
SHARE=/usr/local/share/playerbox
DISK=/dev/mmcblk0
USR=${SUDO_USER:-pi}
HOME_DIR=$(getent passwd "$USR" | cut -d: -f6)

[ "$(findmnt -no SOURCE /)" = ${DISK}p2 ] ||
    { echo "Root is not ${DISK}p2 - read-only mode on? Run: sudo raspi-config nonint do_overlayfs 1, reboot" >&2; exit 1; }
mount -o remount,rw $BOOT                # read-only mode also locks the boot partition

# --- Companion data partition: p3, last 2 GiB of the card; p2 (root) grows up to it ---
if [ ! -b ${DISK}p3 ]; then
    total=$(blockdev --getsz $DISK)                       # 512-byte sectors
    p2start=$(cat /sys/block/mmcblk0/mmcblk0p2/start)
    p2size=$(cat /sys/block/mmcblk0/mmcblk0p2/size)
    p3start=$(( (total - 4194304) / 2048 * 2048 ))        # 2 GiB, 1 MiB aligned
    if (( p3start <= p2start + p2size )); then
        echo "No free space for the Companion partition: root already fills the card." >&2
        echo "Re-flash, delete ' resize' from cmdline.txt before first boot, try again." >&2
        exit 1
    fi
    echo "$p2start,$((p3start - p2start))" | sfdisk -N 2 --no-reread --force $DISK
    echo "$p3start,,83" | sfdisk -a --no-reread --force $DISK
    partx -u --nr 2 $DISK
    partx -a --nr 3 $DISK
    resize2fs ${DISK}p2
    mkfs.ext4 -F -L companion ${DISK}p3
    udevadm settle                         # /dev/disk/by-label/companion for the mount unit
fi

apt-get update
(( ONLY )) || apt-get install -y mpv ffmpeg labwc seatd wlr-randr librsvg2-bin fonts-dejavu-core

# playerbox is also needed with --companion-only: "playerbox boot" sets hostname / IP
install -m755 playerbox.sh /usr/local/bin/playerbox
ln -sf playerbox /usr/local/bin/playerbox-ctl
(( ONLY )) || install -m644 playerbox.service /etc/systemd/system/
[ -f $BOOT/Luminance_player.conf ] || install -m644 Luminance_player.conf $BOOT/

# Hostname + static IP from Luminance_player.conf, before the network comes up
cat > /etc/systemd/system/playerbox-boot.service <<'EOF'
[Unit]
Description=Playerbox hostname and network from Luminance_player.conf
DefaultDependencies=no
After=local-fs.target
Before=network-pre.target NetworkManager.service avahi-daemon.service
Wants=network-pre.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/playerbox boot

[Install]
WantedBy=multi-user.target
EOF
# cloud-init did Imager's first-boot setup; later it would reset the hostname
touch /etc/cloud/cloud-init.disabled

# idle screens: idle.svg (with logo.svg) + text -> 4K PNGs. "stop" = logo only.
# *-stacked.png (STACKED=1): idle-wide.svg 5760x1080, halves stacked like the videos.
mkdir -p $SHARE
(( ONLY )) ||
for s in "insert:Indsæt USB med videofil" "empty:Ingen videofiler fundet på USB" "stop:"; do
    sed "s|@TEXT@|${s#*:}|" idle.svg > .idle.svg
    rsvg-convert -w 3840 -h 2160 .idle.svg -o $SHARE/idle-${s%%:*}.png
    sed "s|@TEXT@|${s#*:}|" idle-wide.svg > .idle.svg
    rsvg-convert -w 5760 -h 1080 .idle.svg -o .wide.png
    ffmpeg -y -loglevel error -i .wide.png -filter_complex \
        "split[a][b];[a]crop=2880:1080:0:0[l];[b]crop=2880:1080:2880:0[r];[l][r]vstack,pad=3840:2160:0:0" \
        $SHARE/idle-${s%%:*}-stacked.png
done
rm -f .idle.svg .wide.png

# --- Companion: data on p3. A mount unit, not fstab: the read-only overlay turns
# fstab mounts read-only too. Runs only on boxes with COMPANION=1 (always with --companion-only). ---
cat > /etc/systemd/system/var-lib-companion.mount <<'EOF'
[Unit]
Description=Companion data (writable while root is read-only)

[Mount]
What=/dev/disk/by-label/companion
Where=/var/lib/companion
Type=ext4
Options=noatime

[Install]
WantedBy=local-fs.target
EOF
mkdir -p /etc/systemd/system/companion.service.d
cat > /etc/systemd/system/companion.service.d/playerbox.conf <<'EOF'
[Unit]
RequiresMountsFor=/var/lib/companion

[Service]
Environment=XDG_CONFIG_HOME=/var/lib/companion
EOF
(( ONLY )) || echo 'ExecCondition=/usr/local/bin/playerbox companion' \
    >> /etc/systemd/system/companion.service.d/playerbox.conf
systemctl daemon-reload
systemctl enable --now var-lib-companion.mount
command -v companion-update >/dev/null ||
    curl -fsSL https://raw.githubusercontent.com/bitfocus/companion-pi/main/install.sh | COMPANION_BUILD=stable bash
chown companion:companion /var/lib/companion
# Stream Decks (Elgato): companion-pi left no udev rule, so hidraw stayed root-only
echo 'SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0fd9", MODE="0660", GROUP="companion"' \
    > /etc/udev/rules.d/50-companion.rules

# --- Tailscale: login state lives on p3 (bind-mounted), else every boot logs it out.
# Mount first, so tailscaled never writes its state to the read-only root. ---
mkdir -p /var/lib/companion/tailscale /var/lib/tailscale
cat > /etc/systemd/system/var-lib-tailscale.mount <<'EOF'
[Unit]
Description=Tailscale state on the writable partition
Requires=var-lib-companion.mount
After=var-lib-companion.mount

[Mount]
What=/var/lib/companion/tailscale
Where=/var/lib/tailscale
Type=none
Options=bind

[Install]
WantedBy=local-fs.target
EOF
mkdir -p /etc/systemd/system/tailscaled.service.d
printf '[Unit]\nRequiresMountsFor=/var/lib/tailscale\n' > /etc/systemd/system/tailscaled.service.d/playerbox.conf
systemctl daemon-reload
systemctl enable --now var-lib-tailscale.mount
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
# Lets the box be a subnet router (tailscale up --advertise-routes=...) for the VLAN
echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-tailscale.conf
sysctl -q -p /etc/sysctl.d/99-tailscale.conf   # now, not only from next boot

# --- SSH: key login only. authorized_keys (your PC's public key) must be in this folder,
# so password login is never switched off before a key is in place. ---
install -d -m700 -o "$USR" -g "$USR" "$HOME_DIR/.ssh"
# Key for Companion's Generic SSH module: ssh pi@127.0.0.1 playerbox-ctl ...
(( ONLY )) || [ -f "$HOME_DIR/.ssh/companion_ed25519" ] ||
    sudo -u "$USR" ssh-keygen -q -t ed25519 -N '' -C companion -f "$HOME_DIR/.ssh/companion_ed25519"
cat authorized_keys "$HOME_DIR/.ssh/companion_ed25519.pub" "$HOME_DIR/.ssh/authorized_keys" 2>/dev/null |
    sort -u > .keys
install -m600 -o "$USR" -g "$USR" .keys "$HOME_DIR/.ssh/authorized_keys"
rm .keys
if [ -f authorized_keys ]; then
    echo "PasswordAuthentication no" > /etc/ssh/sshd_config.d/playerbox.conf
else
    echo "WARNING: no authorized_keys in this folder - SSH password login stays on." >&2
fi

systemctl enable ssh playerbox-boot
if (( ! ONLY )); then
    systemctl enable seatd playerbox
    systemctl disable getty@tty1         # no login prompt on screen
fi

# wired network only (not --companion-only) + silent boot: no wifi/bt; no text, cursor or screen blanking
(( ONLY )) || grep -q disable-wifi $BOOT/config.txt || \
    printf '\n[all]\ndtoverlay=disable-wifi\ndtoverlay=disable-bt\n' >> $BOOT/config.txt
grep -q consoleblank $BOOT/cmdline.txt || \
    sed -i '1 s/$/ quiet loglevel=3 logo.nologo consoleblank=0 vt.global_cursor_default=0/' $BOOT/cmdline.txt
sed -i 's/ video=HDMI-A-1:[^ ]*//' $BOOT/cmdline.txt   # mode is set by playerbox via MODE

raspi-config nonint do_overlayfs 0
(( ONLY )) && echo "Done." || echo "Done. Companion SSH key: sudo cat $HOME_DIR/.ssh/companion_ed25519"
echo "Tailscale (once per box): sudo tailscale up  - then: sudo reboot"
