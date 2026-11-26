# Robot accessory stack handoff — 2026-09-22

State of the **working trees on the Mac** after the 2026-09-21 session, and what
was seen on the hardware. Git lives on the Mac; the boards get rsynced copies.
Board commands are Ryan's to run.

| Repository | Responsibility | Docs |
| --- | --- | --- |
| `robot-link` | Bone/Pi USB link, Pi local API, drive relay, shutdown forwarding, audio | README, docs/DEPLOYMENT.md, docs/PROTOCOL_DESIGN.md |
| `balance_bot` | Motion controller; Pi drive arbitration; dashboard; vendored Bone OLED | README (*Pi drive*, *IPC*), SETUP_GUIDE |
| `hailo-tracker` | Pi cameras, Hailo inference, tracking, **follow** | README (*Following*, *Developing from the Mac*), INSTALL, SETUP |
| `oled-utils` | OLED status on both boards (LINK, battery) | README |
| `batt_monitor` | Bone AIN5 voltage, shutdown policy and event | README |

Each README now ends with a **Findings and gotchas** section; read those before
changing the matching code.

## Seen working on hardware

- Bone listens on `192.168.7.2:5555` only; Pi reconnects.
- **Pi power cut**: Bone logged the heartbeat timeout and accepted the Pi when
  it came back (the old code refused it for minutes).
- **Battery shutdown forwarding**: a fake `shutdown_event` in
  `/run/batt_status.json` was forwarded and the Pi answered `shutdown scheduled
  in 5.0s`.
- **OLEDs**: `LINK up` on both boards; one LINK row even with a leftover unit.
- **hailo-tracker Follow card**: Bone link `up`, Bone battery 12.01 V, and after
  the balance_bot change, *Bone control: obeying Pi* -- the full
  Pi -> Bone -> balance_bot -> Bone -> Pi status loop works.
- Boxes land on objects (Hailo NMS is y-first; `BOX_ORDER=yxyx`).

## Built and tested at the desk, not yet on the robot

- Non-zero Pi drive actually moving the wheels. The last report was "obeying
  Pi" with x/y = 0 because the follower had no target: the cat was on the
  camera that was not the Follow camera. The Follow card now says *why* it is
  searching, and picking a Follow camera turns its detection on.
- The kill-switch rule was removed from Pi drive (transmitter not needed).

First powered run: on the stand, max drive 0.1 / max steer 0.2, hand on
disarm; steps in robot-link `docs/DEPLOYMENT.md` → *Pi drive commands*.

## Test suites (all passing on the Mac)

| Where | Command | Covers |
| --- | --- | --- |
| robot-link | `make test` | protocol, session timeout, battery loop, drive path end to end incl. DRIVE_STATUS |
| balance_bot | `make test-pi-drive` | who-drives arbitration, expiry, clamping |
| hailo-tracker | `./tests/run_tests.sh` | follow unit tests + 95 pipeline checks (fake cameras, NPU, robot-linkd) |
| batt_monitor | `make test` | shutdown policy |

## Remaining work

1. **First powered Pi-drive run**, then tune Follow gains, target size and TTL.
2. **OLED installer on the Pi** still writes `SupplementaryGroups=i2c gpio` and
   `ProtectHome=yes` (216/GROUP, 200/CHDIR); fixed by hand after each install.
   Make group selection conditional and use `ProtectHome=read-only` under /home.
3. **batt_monitor installers**: `make install` / `make remote-install` bypass the
   three-minute timer; `setup-bone.sh install` overwrites a re-trimmed divider.
   Unify them.
4. **Real shutdown**: the Pi env example ships `ROBOT_LINK_DRY_RUN=1`; verify a
   real power-off with it at 0, and that the 15 s Bone grace is long enough.
5. **Pi voice**: confirm `/usr/local/bin/speak_text` and the MAX98357A route;
   `speak`/`sound` are Bone-to-Pi only (the Pi's local socket takes `drive` and
   `status`).
6. **Hailo after kernel updates**: install matching headers, then
   `dkms autoinstall`; make it part of the update routine.
7. **Colour order**: frames reach the NPU as BGR; check whether RGB improves
   class/confidence.
8. **robot-link leftovers from review**: repeated shutdown requests schedule
   repeated poweroffs; reconnect backoff resets on connect rather than after a
   stable session; `bone_server.py` is an old harness still installed as a
   command.
9. **balance_bot**: `uart_input.c` / `-i ext` are dead code now; `set_mode` is
   accepted but meaningless -- remove when convenient.
10. Lidar / SLAM on the Pi (design in PROTOCOL_DESIGN.md).

## Quick status

Bone:

```bash
botss                          # all bot services incl. robot-link-boned
lstat                          # link, voltage, last Pi drive command, pi_drive
sudo ~/batt_monitor/setup-bone.sh status
cat /run/batt_status.json /run/robot-link/status.json
```

Pi:

```bash
links; lstat; linkjson         # link service, status incl. bone_control, status file
htfollow                       # follow target / why / command / Bone control
systemctl status oled-status hailo-tracker --no-pager
ls -l /dev/hailo0 && curl -fsS http://127.0.0.1:8080/healthz
```
