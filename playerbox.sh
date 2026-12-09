#!/bin/bash
# Playerbox: loops videos from the root of a USB stick (sorted by filename).
#   LOOP_ALL=0 (default): loops one file, file 1 after insert; playerbox-ctl picks another
#   LOOP_ALL=1: loops all files in order as one seamless stream
# LOOP_ALL and MODE can be set per stick in playmode.txt on the stick.
# No stick -> "insert USB" image. Stick without videos -> "no videos" image.
# Runs inside labwc (started by playerbox.service), so mpv talks Wayland, not raw DRM.
#
#   playerbox              player loop (playerbox.service)
#   playerbox boot         apply HOSTNAME / IP from Luminance_player.conf (playerbox-boot.service)
#   playerbox companion    exit 0 if COMPANION=1 (ExecCondition of companion.service)
#   playerbox-ctl CMD      control the player: play N | all | restart | stop
CONF=/boot/firmware/Luminance_player.conf
SHARE=/usr/local/share/playerbox
MNT=/mnt/usb
LIST=/run/playerbox.list
CTL=/run/playerbox.ctl
MODE=3840x2160@25                       # 4K50 glitches on Pi 5
AUDIO=alsa/hdmi:CARD=vc4hdmi0,DEV=0     # HDMI0 (port nearest USB-C power)
HOSTNAME=playerbox IP= GATEWAY= COMPANION=0 STACKED=0

# Reads KEY=VALUE lines from file $1, setting only the keys listed in $2 (prefixed by $3).
# Never sourced: a file on a USB stick must not be able to run commands.
read_conf() {
    local k v
    [ -f "$1" ] || return 0
    while IFS='=' read -r k v || [ -n "$k" ]; do
        k=${k//[[:space:]]/} v=${v%%#*} v=${v//$'\r'/}       # CRLF from Windows editors
        v=${v#"${v%%[![:space:]]*}"} v=${v%"${v##*[![:space:]]}"}
        [[ -n $k && " $2 " == *" $k "* ]] && printf -v "$3$k" '%s' "$v"
    done < "$1"
}
read_conf "$CONF" "MODE AUDIO HOSTNAME IP GATEWAY COMPANION STACKED"
IDLE=; [ "$STACKED" = 1 ] && IDLE=-stacked     # idle screens laid out like stacked videos

case ${0##*/} in playerbox-ctl) set -- ctl "$@" ;; esac
case $1 in
ctl)
    shift
    [[ $* =~ ^(play\ [0-9]+|all|restart|stop)$ ]] ||
        { echo "usage: playerbox-ctl play N | all | restart | stop" >&2; exit 2; }
    # timeout: a stale fifo with no player reading it would block forever
    [ -p "$CTL" ] && timeout 2 bash -c 'echo "$1" > "$2"' _ "$*" "$CTL" ||
        { echo "playerbox is not running" >&2; exit 1; }
    exit 0 ;;
companion)
    [ "$COMPANION" = 1 ]; exit ;;
boot)
    if [[ $HOSTNAME =~ ^[A-Za-z0-9-]{1,63}$ ]]; then
        echo "$HOSTNAME" > /etc/hostname
        hostname "$HOSTNAME"
        sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$HOSTNAME/" /etc/hosts
    fi
    # Static IP as a NetworkManager profile that beats the DHCP one. Root is read-only
    # (RAM overlay), so this is rewritten from Luminance_player.conf on every boot.
    nm=/etc/NetworkManager/system-connections/playerbox.nmconnection
    rm -f "$nm"
    if [ -n "$IP" ]; then
        printf '[connection]\nid=playerbox\ntype=ethernet\ninterface-name=eth0\nautoconnect-priority=100\n\n[ipv4]\nmethod=manual\naddress1=%s\n%s\n' \
            "$IP${GATEWAY:+,$GATEWAY}" "${GATEWAY:+dns=$GATEWAY;}" > "$nm"
        chmod 600 "$nm"
    fi
    exit 0 ;;
esac

# Mounts stick $1 read-only (pulling it can never corrupt it); sets files[] and STICK_*.
load_stick() {
    files=() STICK_LOOP_ALL=0 STICK_MODE=
    mount -o ro "$1" "$MNT" 2>/dev/null || return
    # ponytail: root folder only; skips macOS "._" junk. sort -V: 2 before 10
    mapfile -t files < <(find "$MNT" -maxdepth 1 -type f ! -name '._*' \
        -regextype posix-extended -iregex '.*\.(mp4|mkv|mov|m4v|ts)' | sort -V)
    # -iname: NTFS sticks are case-sensitive
    read_conf "$(find "$MNT" -maxdepth 1 -iname playmode.txt | head -1)" "LOOP_ALL MODE" STICK_
}

# Screen mode is re-checked every second: after a mode switch (or HDMI replug) the sink
# re-handshakes and labwc falls back to the screen's preferred mode (e.g. 1080p60).
# wlr-randr wants the exact refresh: 3840x2160@25.000000Hz, listed as "3840x2160 px, 25.000000 Hz".
fix_mode() {   # returns 0 if it switched the mode
    local m=${STICK_MODE:-$MODE} modes res hz
    res=${m%@*} hz=$(LC_ALL=C printf %.6f "${m#*@}" 2>/dev/null) || return 1
    modes=$(wlr-randr --output HDMI-A-1 2>/dev/null) || return 1
    grep -q "$res px, $hz Hz.*current" <<< "$modes" && return 1    # already right
    grep -q "$res px, $hz Hz" <<< "$modes" || return 1              # screen can't do it
    wlr-randr --output HDMI-A-1 --mode "$res@${hz}Hz"
    sleep 2   # ponytail: mpv started during the mode switch stays black; fixed wait
}

# Sets $want: an image, "all", or the number of the file to loop.
pick() {
    if [ -z "$mounted" ]; then want=$SHARE/idle-insert$IDLE.png
    elif [ ${#files[@]} -eq 0 ]; then want=$SHARE/idle-empty$IDLE.png
    elif [ "$sel" = stop ]; then want=$SHARE/idle-stop$IDLE.png
    else want=$sel; fi
}

start_player() {
    if [[ $want == *.png ]]; then                  # stills aren't dmabufs -> gpu VO
        mpv --fs --vo=gpu --no-audio --image-display-duration=inf \
            --no-osc --osd-level=0 --really-quiet "$want" 3<&- &
    else
        local list=("${files[@]}")
        [ "$want" = all ] || list=("${files[want-1]}")
        # ffmpeg concat list: one line per file, ' in names escaped as '\''
        for f in "${list[@]}"; do echo "file '${f//\'/\'\\\'\'}'"; done > "$LIST"
        # ffmpeg loops the list as one endless stream, so mpv never sees a file change
        # (with mpv's own looping/EDL, dmabuf-wayland mixed frames of old and new file).
        # dmabuf-wayland: decoded frames go straight to the compositor (zero-copy);
        # raw-DRM paths failed on Pi 5 at 4K (GL drops frames, overlay shears them).
        ffmpeg -loglevel error -stream_loop -1 -f concat -safe 0 -i "$LIST" \
            -c copy -f mpegts - 3<&- |
            mpv --fs --vo=dmabuf-wayland --hwdec=drm --audio-device="$AUDIO" \
                --no-osc --osd-level=0 --really-quiet - 3<&- &
    fi
    pid=$!
}

mkdir -p "$MNT"
rm -f "$CTL"; mkfifo -m 622 "$CTL"     # writable by pi, so Companion can ssh pi@127.0.0.1
exec 3<> "$CTL"                        # read-write: opening never blocks
mounted= show= pid= sel=1 files=()
while true; do
    dev=$(ls /dev/disk/by-id/usb-*-part1 2>/dev/null | head -1)
    if [ "$dev" != "$mounted" ]; then           # stick inserted, removed or swapped
        mountpoint -q "$MNT" && umount -l "$MNT"
        mounted=$dev files=() STICK_MODE= STICK_LOOP_ALL=0
        [ -n "$dev" ] && load_stick "$dev"
        sel=1; [ "$STICK_LOOP_ALL" = 1 ] && sel=all
    fi
    fix_mode && show=                           # new mode -> restart mpv
    pick
    if [ "$want" != "$show" ] || ! kill -0 "$pid" 2>/dev/null; then   # changed, or mpv died
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        start_player; show=$want
    fi
    # Wait up to 1 s for a playerbox-ctl command; this is also the loop's sleep.
    if read -t 1 -u 3 cmd; then
        case $cmd in
        "play "*) n=${cmd#play }; (( n >= 1 && n <= ${#files[@]} )) && sel=$n show= ;;
        all|stop) sel=$cmd show= ;;
        restart)  show= ;;
        esac
    fi
done
