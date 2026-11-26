# Robot Link Deployment

This procedure installs Robot Link on the BeagleBone Blue and Raspberry Pi 5,
verifies the dedicated USB network, and confirms battery telemetry, OLED
integration and the Pi drive path. The Bone is the TCP server. The Pi is the
reconnecting client.

Git lives on the Mac only. Each board gets a plain rsynced copy in
`~/robot-link` (`make sync`, or the VS Code tasks; see the README) and installs
only its own service. Do not `git pull` on the boards.

## Network

| Machine | Interface | Address | Role |
|---|---|---|---|
| Raspberry Pi 5 | USB Ethernet | `192.168.7.1/24` | TCP client |
| BeagleBone Blue | `usb0` | `192.168.7.2/24` | TCP server |

Confirm both directions before installing services:

```bash
# Pi
ping -c 3 192.168.7.2

# Bone
ping -c 3 192.168.7.1
```

## Install on the BeagleBone

Day to day, deploy from the Mac instead (`make deploy-bone`, or the VS Code
task; see the README). The commands below are the first-time setup and the
reference for what that deploy does.

```bash
# tree is rsynced from the Mac (make sync); no git on the boards
cd ~/robot-link
sudo python3 -m pip install --break-system-packages --force-reinstall .
sudo install -m 644 systemd/robot-link-boned.service \
  /etc/systemd/system/robot-link-boned.service
sudo systemctl daemon-reload
sudo systemctl enable --now robot-link-boned
sudo systemctl restart robot-link-boned
```

If `/etc/default/robot-link-bone` does not exist, start from the example:

```bash
sudo install -m 644 systemd/robot-link-bone.env.example \
  /etc/default/robot-link-bone
```

Robot Link needs its listen address, the battery status path and forwarding
timing, and the balance_bot socket it relays Pi drive commands to:

```text
ROBOT_LINK_LISTEN=192.168.7.2
ROBOT_LINK_BATTERY_FILE=/run/batt_status.json
ROBOT_LINK_BATTERY_INTERVAL=1
ROBOT_LINK_BATTERY_MAX_AGE=120
ROBOT_LINK_PI_SHUTDOWN_DELAY=5
ROBOT_LINK_BALANCE_SOCKET=/tmp/balance_bot.sock
```

An existing `/etc/default/robot-link-bone` is not replaced by an install. One
created from the old example still says `ROBOT_LINK_LISTEN=0.0.0.0`, which
overrides the new default; change it to `192.168.7.2`.

`ROBOT_LINK_LISTEN` must be the USB gadget address. `0.0.0.0` also accepts
connections over the Bone's Wi-Fi, and any such client would occupy the single
Pi slot. If `usb0` is not up yet at boot, the service logs one warning and
waits for the address instead of exiting.

`batt_monitor` owns calibration, thresholds, confirmation, long-term trend,
and the Bone shutdown grace period. Its watch service publishes a unique
`shutdown_event`; Robot Link forwards each event to the Pi exactly once. Do not
configure a second voltage threshold in Robot Link.

Verify the Bone service and its battery source:

```bash
systemctl status robot-link-boned --no-pager
sudo journalctl -u robot-link-boned -n 5 --no-pager   # "listening for Pi on 192.168.7.2:5555"
sudo cat /run/batt_status.json
sudo robot-linkctl status
cat /run/robot-link/status.json                        # role bone, connected, pi_host
```

The battery file should contain fields similar to:

```json
{"voltage":10.757,"status":"ok","shutdown_enabled":1,"critical_samples":0,"shutdown_requested":0,"shutdown_event":0}
```

## Install on the Raspberry Pi

Day to day: `make deploy-pi` from the Mac.

```bash
# tree is rsynced from the Mac (make sync); no git on the boards
cd ~/robot-link
sudo python3 -m pip install --break-system-packages --force-reinstall .
sudo install -m 644 systemd/robot-linkd.service \
  /etc/systemd/system/robot-linkd.service
sudo systemctl daemon-reload
sudo systemctl enable --now robot-linkd
sudo systemctl restart robot-linkd
```

If `/etc/default/robot-link` does not exist, start from the example:

```bash
sudo install -m 644 systemd/robot-link.env.example /etc/default/robot-link
```

Verify the connection:

```bash
systemctl status robot-linkd --no-pager
sudo journalctl -u robot-linkd -n 30 --no-pager
sudo cat /run/robot-link/status.json
```

`connected:true` means the Pi has a live session to the Bone. `voltage` is the
latest battery sample sent by the Bone. A null voltage means no battery sample
has reached the Pi yet; check `batt_monitor`, restart the Bone service, and
wait for a fresh sample.

Only `robot-linkd.service` belongs on the Pi, and only `robot-link-boned` on
the Bone. `tools/deploy.sh` removes the other board's unit if it finds one; by
hand:

```bash
sudo systemctl disable --now robot-link-boned 2>/dev/null || true
sudo rm -f /etc/systemd/system/robot-link-boned.service
sudo systemctl daemon-reload
```

## Pi drive commands

The path, end to end:

    hailo-tracker follow  --pi.sock-->  robot-linkd  --DRIVE_COMMAND-->  robot-link-boned
        --{"type":"drive"}-->  balance_bot  --telemetry pi_drive-->  robot-link-boned
        --DRIVE_STATUS-->  robot-linkd  --status: bone_control-->  hailo-tracker Follow card

Pi services publish on the local socket `/run/robot-link/pi.sock`, one JSON line
each:

```json
{"op":"drive","x":0.2,"y":0.3,"ttl_ms":300}
```

`x` steers (-1..1, positive turns right), `y` drives (-1..1, positive is
forward), and `ttl_ms` (50..1000) is how long the Bone may apply the command.
Publishers send about 10 per second and never get a reply. `robot-linkd` sends
each as an unacknowledged `DRIVE_COMMAND`; `robot-link-boned` relays it to
balance_bot as `{"type":"drive",...}` on `/tmp/balance_bot.sock`.

balance_bot decides, every control tick, in this order:

| State | Meaning |
| --- | --- |
| `disarmed` | not armed: nothing drives, and the gate is shut |
| `gate closed` | the dashboard's Pi Drive gate is off (the default at boot) |
| `stick` | the SBUS stick is off centre: the operator drives |
| `no command` | gate open, no unexpired Pi command: same as a centred stick |
| `applying` | the Pi's x/y go through the same drive path as the stick |

The transmitter is not needed, and its kill switch is deliberately ignored: the
robot normally runs with the transmitter off, and a receiver in failsafe reports
"kill". The gate opens only while armed and shuts on disarm and e-stop.

balance_bot puts `{"gate","state","applying"}` in every telemetry packet;
`robot-link-boned` keeps a permanent connection to read it and sends
`DRIVE_STATUS` to the Pi on every change and once a second. robot-linkd reports
it as `bone_control` and treats silence for more than 3 s as unknown. While the
link is down hailo-tracker sends no drive commands at all.

To restrict who may publish, set `ROBOT_LINK_LOCAL_GROUP` in
`/etc/default/robot-link` to a group containing the publishing service's user.

Check the path by hand, without the tracker:

```bash
# Pi: zeros for a second (safe even with the gate open)
robot-linkctl drive 0 0 --for 1
# Bone: the relayed command, its age, whether balance_bot took it, and pi_drive
sudo robot-linkctl status
```

First real test: robot on its stand, wheels off the ground, Follow's max drive
and max steer low (0.1 / 0.2), a hand on disarm. Walk the Follow card's
"Bone control" line through `disarmed` -> arm -> `gate closed` -> dashboard Pi
Drive on -> `gate open, waiting` -> Follow on with a target -> `obeying Pi` ->
nudge the stick -> `stick has control` -> disarm -> `disarmed`.

## Install the OLED displays

Both boards run the same program, `oled-utils/oled_status.py`: on the Pi from
its own `~/oled-utils` checkout as `oled-status`, on the Bone as the copy
vendored into balance_bot (installed as `bbb_oled`). Each reads
`/run/robot-link/status.json` and shows a `LINK` row -- `up`, `no pi` / `no
bone`, `waiting`, `off` -- on the pinned BOT page and the SVC page, plus the
battery (the pack on the Bone, the forwarded Bone voltage on the Pi).

Pi, with the tree rsynced from the Mac:

```bash
rsync -av --exclude .git --exclude __pycache__ ~/oled-utils/ pi5-0:oled-utils/   # on the Mac
cd ~/oled-utils                                                                  # on the Pi
sudo python3 -m pip install --break-system-packages luma.oled pillow
sudo ./oled_status.py --probe
sudo ./oled_status.py --install --force
```

**Known issue:** the installer still generates `SupplementaryGroups=i2c gpio`
and `ProtectHome=yes`. The Pi image has no `gpio` group (exit 216/GROUP) and
`ProtectHome=yes` hides the script under `/home` (exit 200/CHDIR). After
installing, edit the unit to:

```ini
SupplementaryGroups=i2c
ProtectHome=read-only
```

then:

```bash
sudo systemctl daemon-reload
sudo systemctl reset-failed oled-status
sudo systemctl restart oled-status
systemctl status oled-status --no-pager
```

A reinstall rewrites the unit and brings the problem back until the installer is
fixed. The Bone copy is installed by balance_bot's `make install-oled`, which
runs as part of its normal deploy when the vendored file changes.

Run the end-to-end OLED diagnostic with:

```bash
cd ~/oled-utils
sudo ./oled_check.py --draw
```

## Functional checks

From the Bone:

```bash
sudo robot-linkctl status
sudo robot-linkctl sound alert.wav
sudo robot-linkctl speak "Robot Link audio test"
```

Use the shutdown command only when an orderly Pi shutdown is safe:

```bash
sudo robot-linkctl shutdown --reason test --delay 10
```

Dead-peer detection -- cut the Pi's **power** (a reboot closes TCP cleanly and
proves nothing) while watching the Bone:

```bash
sudo journalctl -u robot-link-boned -f
```

Within about 5 s: `Pi session ended: heartbeat timeout`. When the Pi is back:
`Pi connected from ('192.168.7.1', ...)` with no `rejecting second Pi
connection` before it.

Battery-shutdown forwarding without draining the pack -- pretend to be
batt_monitor for one write on the Bone (balance_bot reads the same file, so not
with the robot armed):

```bash
echo '{"voltage":9.5,"status":"critical","shutdown_requested":1,"shutdown_event":999001}' | sudo tee /run/batt_status.json
```

Expect `forwarded battery shutdown event 999001 at 9.500 V`, the Pi's
`shutdown scheduled in 5.0s`, and the Pi powering off (unless
`ROBOT_LINK_DRY_RUN=1`). batt_monitor overwrites the file on its next sample; the
Bone itself does not shut down, that is batt_monitor's decision.

## Troubleshooting

### The Pi is refused after a reboot or power cut

Old code only: `rejecting second Pi connection` in the Bone journal meant the
Bone still held the dead session. The heartbeat fix ends it within ~4.5 s; if
you see this, the Bone is running an old install -- redeploy it.

### Bone log shows "cannot listen on 192.168.7.2:5555 yet"

`usb0` has no address yet. The daemon retries every second and says
`listening for Pi` once it has one. If it never does, check the gadget network
(`ip -4 addr show usb0`).

### Pi status is connected but voltage is null

The Pi has a session but no battery sample yet. The OLED shows `BATT waiting`.

```bash
# Bone
systemctl status batt_monitor robot-link-boned --no-pager
sudo cat /run/batt_status.json
sudo systemctl restart robot-link-boned

# Pi
sudo systemctl restart robot-linkd
sleep 5
cat /run/robot-link/status.json
```

### OLED BATT row says `stale`

A battery file exists but stopped updating. On the Bone: is batt_monitor's
watcher running (it starts three minutes after boot)? On the Pi: is the link up?

### Follow card says "Bone control: unknown"

robot-linkd has not had a `DRIVE_STATUS` from the Bone in 3 s: the Bone is
running an older robot-link, or robot-link-boned cannot reach balance_bot
(`sudo robot-linkctl status` shows `pi_drive: balance_bot down`).

### Follow card says "obeying Pi" but nothing moves

The Bone is applying the Pi's command, and the command is zero: the follower has
no target. The Target line says why (wrong Follow camera, detection off, track
not confirmed, class not in the list).

### OLED exits with 216 GROUP / 200 CHDIR

See the known installer issue under "Install the OLED displays".

### OLED service runs but the panel is dark

```bash
cd ~/oled-utils
sudo ./oled_check.py --draw
journalctl -u oled-status -n 30 --no-pager
```

The diagnostic checks the unit, I2C device permissions, display address,
Python modules, initialization, and an actual test draw.
