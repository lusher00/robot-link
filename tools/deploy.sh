#!/bin/bash
# Deploy robot-link from this Mac to the BeagleBone and/or the Raspberry Pi.
#
#   tools/deploy.sh bone|pi|both [install|sync|test|status|unclone]
#
#   install  (default) rsync, pip install, refresh that board's systemd unit,
#            restart its service, show its status
#   sync     rsync the tree only; the running service is not touched
#   test     rsync, then run the unit tests on the board
#   status   service state and robot-linkctl status; no sync
#
# Each board gets only its own service: robot-link-boned on the Bone,
# robot-linkd on the Pi. With "both", the Bone goes first so the Pi, which is
# the reconnecting client, finds the new server already listening.
#
# Hosts are ssh aliases (see ~/.ssh/config); override with
#   ROBOT_LINK_BONE_SSH=... ROBOT_LINK_PI_SSH=... tools/deploy.sh ...
#
# Git lives on the Mac only. The tree lands in ~/robot-link on each board as
# plain files; --delete keeps it an exact copy. A board that still has a .git
# from an earlier "git pull" deploy keeps it (rsync never touches excluded
# paths) but it is stale from then on: "unclone" once removes it, so nobody
# pulls on the board by mistake.
#
#   tools/deploy.sh bone|pi|both unclone
set -euo pipefail

BONE=${ROBOT_LINK_BONE_SSH:-boneblue-0}
PI=${ROBOT_LINK_PI_SSH:-pi5-0}
DIR=robot-link

cd "$(dirname "${BASH_SOURCE[0]}")/.."

target=${1:-}
action=${2:-install}
case "$target" in bone|pi|both) ;; *) sed -n '2,28p' "$0"; exit 2 ;; esac

EXCLUDES=(--exclude .git --exclude __pycache__ --exclude '*.pyc' --exclude .DS_Store
          --exclude .vscode --exclude build --exclude dist --exclude '*.egg-info'
          --exclude .venv --exclude logs)

host_of() { [ "$1" = bone ] && echo "$BONE" || echo "$PI"; }
unit_of() { [ "$1" = bone ] && echo robot-link-boned || echo robot-linkd; }
other_unit_of() { [ "$1" = bone ] && echo robot-linkd || echo robot-link-boned; }

do_sync() {
    local host; host=$(host_of "$1")
    echo "== sync -> $host:~/$DIR"
    rsync -az --delete "${EXCLUDES[@]}" ./ "$host:$DIR/"
}

do_install() {
    local host unit other; host=$(host_of "$1"); unit=$(unit_of "$1"); other=$(other_unit_of "$1")
    do_sync "$1"
    echo "== install on $host, restart $unit"
    # Each board runs exactly one of the two daemons. A leftover unit for the
    # other board's daemon shows up on the OLED as a second, dead LINK, so any
    # found here is disabled and removed.
    ssh -t "$host" "if [ -f /etc/systemd/system/$other.service ]; then \
            echo 'removing leftover $other unit'; \
            sudo systemctl disable --now $other 2>/dev/null; \
            sudo rm -f /etc/systemd/system/$other.service; fi; \
        cd ~/$DIR \
        && sudo python3 -m pip install --break-system-packages --force-reinstall --no-deps -q . \
        && sudo install -m 644 systemd/$unit.service /etc/systemd/system/$unit.service \
        && sudo systemctl daemon-reload \
        && sudo systemctl restart $unit \
        && sleep 1 \
        && systemctl --no-pager -l status $unit | head -15"
}

do_test() {
    local host; host=$(host_of "$1")
    do_sync "$1"
    echo "== tests on $host"
    ssh -t "$host" "cd ~/$DIR && python3 -m unittest discover -s tests"
}

do_status() {
    local host unit; host=$(host_of "$1"); unit=$(unit_of "$1")
    echo "== $1 ($host)"
    if [ "$1" = bone ]; then
        ssh -t "$host" "systemctl is-active $unit batt_monitor.timer batt_monitor 2>/dev/null | paste -sd' ' - | sed 's/^/services: /'; \
            sudo robot-linkctl --socket /run/robot-link/bone.sock status"
    else
        ssh -t "$host" "systemctl is-active $unit hailo-tracker 2>/dev/null | paste -sd' ' - | sed 's/^/services: /'; \
            robot-linkctl --socket /run/robot-link/pi.sock status; cat /run/robot-link/status.json; echo"
    fi
}

boards() { [ "$target" = both ] && echo "bone pi" || echo "$target"; }

for b in $(boards); do
    case "$action" in
        install) do_install "$b" ;;
        sync)    do_sync "$b" ;;
        test)    do_test "$b" ;;
        status)  do_status "$b" ;;
        unclone) h=$(host_of "$b"); echo "== remove ~/$DIR/.git on $h"
                 ssh "$h" "rm -rf ~/$DIR/.git && echo removed" ;;
        *) echo "unknown action: $action" >&2; exit 2 ;;
    esac
done
