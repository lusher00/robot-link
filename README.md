# robot-link

`robot-link` is the persistent control and service connection between the
BeagleBone Blue machine controller and the Raspberry Pi 5 accessory computer.
The Bone remains autonomous and safe without the Pi. The Pi adds higher-level
services such as audio, perception, UI, logging, lidar, SLAM, and later
navigation.

The current implementation runs one TCP session over the USB gadget network:

- BeagleBone: `robot-link-boned`, TCP server at `192.168.7.2:5555`
- Raspberry Pi: `robot-linkd`, reconnecting client at `192.168.7.1`
- Protocol: framed version 2 packets with CRC-16/XMODEM, message types, flags,
  and sequence numbers

The working feature set currently includes:

- automatic reconnect with jittered backoff; a heartbeat timeout ends a dead
  session within about 4.5 s, so a Pi that loses power is noticed and its
  reconnect accepted, not refused as a "second connection"
- the Bone listens on the USB gadget address only, never Wi-Fi, and waits for
  `usb0` at boot instead of crash-looping
- forwarding batt_monitor's confirmed shutdown event to the Pi
- Bone-requested WAV playback and text-to-speech through the Pi I2S output
- Bone battery voltage telemetry to the Pi
- `/run/robot-link/status.json` on **both** boards (`role`, `connected`, and on
  the Pi the Bone voltage), read by the OLED on each
- Pi drive commands: Pi services publish on `/run/robot-link/pi.sock`,
  `robot-linkd` sends `DRIVE_COMMAND`, and `robot-link-boned` relays it to
  balance_bot's IPC socket. balance_bot alone decides whether to apply it.
- `DRIVE_STATUS` back from the Bone: whether balance_bot is actually applying
  the Pi's commands (armed, gate, stick), shown by hailo-tracker's Follow card

The complete planned architecture, including Hailo, ROS 2, lidar, SLAM,
odometry, configuration, and navigation boundaries, is in
[docs/PROTOCOL_DESIGN.md](docs/PROTOCOL_DESIGN.md). It is the design baseline,
not a claim that every listed message and subsystem is implemented today.

## Repository layout

```text
robot_link/                 Python package and daemons
  protocol.py               framing, CRC, message types
  session.py                one TCP session: HELLO/READY, heartbeat, dispatch
  bone_daemon.py            robot-link-boned: TCP server, battery, balance_bot relay
  daemon.py                 robot-linkd: reconnecting client, local API, status file
  services.py               Pi services: shutdown, audio
  drive.py                  DRIVE_COMMAND payload validation
  bone_ctl.py               robot-linkctl (talks to bone.sock or pi.sock)
systemd/                    Pi and Bone service units and environment examples
tests/                      Protocol, session, battery, drive and end-to-end tests
tools/deploy.sh             rsync + install + restart, per board, from the Mac
tools/install_keybindings.py  put the VS Code shortcuts/profiles in user settings
.vscode/, robot-link.code-workspace   VS Code tasks and settings
docs/DEPLOYMENT.md          Installation and operating procedure
docs/PROTOCOL_DESIGN.md     Full architecture and requirements baseline
docs/HANDOFF.md             Current state of the whole accessory stack, and what is left
```

## Developing from the Mac

Git lives on the Mac. The boards get plain copies of the tree in `~/robot-link`
by rsync, and each board installs and runs only its own service:
`robot-link-boned` on the Bone (`boneblue-0`), `robot-linkd` on the Pi
(`pi5-0`). Both names are ssh aliases from `~/.ssh/config`.

Open `robot-link.code-workspace` in VS Code. Tasks (Cmd+Shift+P, "Run Task"),
also in the Makefile and `tools/deploy.sh`:

| Chord | Task | Make |
| --- | --- | --- |
| ⌃⌥⌘B | deploy both (Bone first, then Pi) | `make deploy` |
| ⌃⌥⌘O / P | deploy Bone / Pi only | `make deploy-bone` / `make deploy-pi` |
| ⌃⌥⌘S | sync both, services untouched | `make sync` |
| ⌃⌥⌘U | status on both boards | `make status` |
| ⌃⌥⌘D | drive check: Pi sends zeros, Bone shows the relay | |
| ⌃⌥⌘T / ⇧T | tests on the Mac / on both boards | `make test` / `make test-boards` |
| ⌃⌥⌘G / ⇧G | shell on Bone / Pi | |
| ⌃⌥⌘J / ⇧J | follow the Bone / Pi service journal | |
| ⌃⌥⌘R / ⇧R | run the Bone / Pi daemon in the foreground with `-v` | |

Shortcuts and terminal profiles have to live in your user settings; install
them once with `./tools/install_keybindings.py --apply` (run it without
`--apply` first to see what changes). The foreground-run profiles stop the
service, run the installed daemon with its `/etc/default` file, and restart
the service when you leave, Ctrl-C included.

Boards that were set up with `git clone` still carry a `.git` that is stale
from the first rsync on. Remove it once with the "link: unclone boards" task
(`tools/deploy.sh both unclone`).

Each install also removes the *other* board's unit if it finds one (a
`robot-link-boned` unit left on the Pi, say), because a leftover shows up on the
OLED as a second, dead LINK.

### Shell aliases on the boards

Both boards have the same names for their side of the link. On the Bone they
live in `balance_bot/config/bot_aliases.sh` (and `robot-link-boned` is part of
`botss`/`sbots`/`rbots`); on the Pi in `hailo-tracker/config/tracker_aliases.sh`.
`bhelp link` lists them.

| Alias | Does |
| --- | --- |
| `links` / `slink` / `rlink` | status / stop / restart this board's link service |
| `linklog` | follow its journal |
| `lstat` | `robot-linkctl status` on this board's socket |
| `linkfg` | run the daemon in the foreground with `-v`; the service restarts after Ctrl-C |
| `linkenv` | edit this board's `/etc/default` file, then restart |
| `rl` | cd to `~/robot-link` |
| Bone: `lsay`, `lsound`, `pioff`, `battj` | speak / play on the Pi, ask the Pi to shut down, show `/run/batt_status.json` |
| Pi: `ldrive X Y --for S`, `lzero`, `linkjson` | send a drive command, send zeros for 1 s, show the status file |

## Install

Install the package on both computers, but install only the service belonging
to that machine. Full commands and configuration are in
[docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

```bash
sudo python3 -m pip install --break-system-packages --force-reinstall .
```

On the Bone:

```bash
sudo install -m 644 systemd/robot-link-boned.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now robot-link-boned
```

On the Pi:

```bash
sudo install -m 644 systemd/robot-linkd.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now robot-linkd
```

## Verify

From the Bone:

```bash
sudo robot-linkctl status
sudo robot-linkctl sound alert.wav
sudo robot-linkctl speak "Battery voltage is eleven point eight volts"
sudo robot-linkctl shutdown --reason test --delay 10
```

From the Pi (`/run/robot-link/pi.sock` is open to local users, no sudo):

```bash
systemctl status robot-linkd --no-pager
robot-linkctl status
cat /run/robot-link/status.json
```

`robot-linkctl` picks `pi.sock` when it exists and `bone.sock` otherwise;
`--socket` overrides. On the Pi, `speak`/`sound`/`shutdown` are not available --
those are Bone-to-Pi requests; the Pi's socket accepts `drive` and `status`.

Healthy status files resemble:

```json
{"role":"pi","connected":true,"bone_host":"192.168.7.2","voltage":11.77,"updated":1790000000.0}
{"role":"bone","connected":true,"pi_host":"192.168.7.1","since":1790000000.0,"updated":1790000000.0}
```

`robot-linkctl status` on the Pi adds the last drive command sent and
`bone_control`, the Bone's own word on whether it is applying Pi commands
(`null` when the Bone has not said so within 3 s). On the Bone it adds the last
relayed command and `pi_drive`, balance_bot's gate and state.

## Test

```bash
make test
```

Use `--dry-run` during bench testing when shutdown or audio commands should be
logged without being executed.

## Findings and gotchas

Things learned the hard way; most are now handled in code, and are here so they
are not reintroduced.

- **A heartbeat that raises inside an unawaited task does nothing.** The first
  session code timed out correctly but nobody awaited the heartbeat task, so a
  silent peer kept the session open until TCP gave up (minutes). The Bone then
  refused the rebooted Pi as a second connection. Receive and heartbeat now run
  side by side and whichever ends first ends the session; sends are bounded by
  the link timeout. Test with a Pi *power cut*, not a reboot: a reboot closes
  TCP cleanly and passes either way.
- **A clean close is logged as `Pi session ended: peer closed`**; a dead peer as
  `Pi session ended: heartbeat timeout`.
- **`0.0.0.0` means Wi-Fi too.** Anything on the LAN could take the single Pi
  slot. The default is now `192.168.7.2`, but an `/etc/default/robot-link-bone`
  copied from the old example overrides it -- check the `ROBOT_LINK_LISTEN` line.
- **Binding to the USB address at boot can race `usb0`.** A fast crash loop
  would hit systemd's start limit (5 in 10 s) and leave the unit failed, so the
  daemon waits for the address instead.
- **The battery loop must never die quietly.** An unreadable
  `/run/batt_status.json` on the first read used to raise and silently stop the
  only task that forwards shutdown events. Every iteration is now contained.
- **Local publishers must never be able to stall the link.** Drive lines on
  `pi.sock` are never answered, so a client that never reads cannot fill the
  socket. Status queries use their own short connection.
- **balance_bot streams telemetry to every IPC client.** robot-link-boned must
  drain it, or balance_bot sees a slow client. It scans the newest `pi_drive`
  object with `bytes.rfind` on 64 KB reads rather than parsing JSON per packet,
  to spare the Bone's single core.
- **balance_bot used to treat each `read()` as one command.** At 10 Hz two drive
  commands can share a read. Its IPC now frames by JSON object.
- **Two robot-link units on one board confuse the OLED.** See the leftover-unit
  note above; `tools/deploy.sh` removes them.
- **Running git on the Mac VM shell can leave `.git/index.lock`.** A read-only
  `git status` from a sandbox that cannot delete leaves an empty lock that blocks
  your next commit. Use `git --no-optional-locks` from any such shell.

## Safety boundary

Robot Link coordinates software behavior; it is not the last line of battery
or motion safety. Balance control, motor limits, e-stop validation, watchdogs,
and hardware undervoltage protection remain local to the Bone or independent
hardware. The Pi may disappear or reboot without preventing the Bone from
keeping the machine safe.

`batt_monitor` exclusively owns voltage thresholds, trend qualification, and
critical-sample confirmation. Robot Link forwards its explicit shutdown event;
it does not make a second voltage decision.

Pi drive commands are proposals. balance_bot keeps balancing no matter what,
applies them only while armed with its dashboard Pi-drive gate open and the SBUS
stick centred (any stick input wins; the transmitter is not needed), shuts the
gate on disarm and e-stop, and treats a command older than its `ttl_ms` as a
centred stick. Silence from the Pi therefore stops the robot within `ttl_ms`.
