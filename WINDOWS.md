# APOGEE on Windows

The same satellite tracking station as the Arduino UNO Q build, running on a
Windows desktop or laptop. Same catalogue, same astronomy, same web GUI, same
debris tracker, same 185 tests.

`NOTES.md` is the engineering record and still applies in full — the
verification, the accuracy honesty, the upstream discipline and the debris
subsystem are unchanged. **This file is the only place the two builds differ.**

---

## Getting started

```
.\apogee.ps1 setup
.\apogee.ps1 start
```

Then open <http://127.0.0.1:8090>. Or just double-click `run.cmd`, which does
both and opens the browser for you.

First run fetches ~30 CelesTrak groups spaced 2.5 seconds apart (about two
minutes), then computes the pass schedule in the background. The UI is usable
the whole time — the schedule fills in as it goes, priority categories first.

Needs **Python 3.11 or newer**. Every dependency has a prebuilt `win_amd64`
wheel, so no compiler and no Visual Studio Build Tools are required.

If PowerShell refuses to run the script — *"running scripts is disabled on this
system"* — that is the default execution policy, not a fault. Use `run.cmd`,
which bypasses it for that one invocation without changing any machine
setting.

---

## What is different, and why

### Where the catalogue lives

`%LOCALAPPDATA%\APOGEE` — about 110 MB once populated.

**Local, never Roaming.** On a domain-joined or Microsoft-account machine,
`%APPDATA%` is synchronised at every sign-in and sign-out. A 99 MB SQLite file
and a 10 MB HTTP cache in there would be copied across the network twice a day,
for data that is meaningless on any other machine.

It is outside the source tree for the same reason the board build keeps it
outside: replacing or deleting the program folder must not discard the
catalogue. Re-fetching means ~30 CelesTrak groups plus a 6.7 MB SATCAT, which
is exactly the load the fetch layer exists to prevent.

Override with `APOGEE_DATA_DIR` if you want it on another drive.

### It binds to loopback by default

The board binds `0.0.0.0`, because it is a dedicated appliance on a home LAN.
A laptop is not. Binding all interfaces on Windows raises a Defender Firewall
prompt the first time, and clicking through it exposes the station on every
network the machine subsequently joins — including hotel and café Wi-Fi.

To reach it from a phone or another computer:

```
.\apogee.ps1 allow-lan      # elevated window; private + domain profiles only
```

That adds a firewall rule scoped to private and domain networks (never public),
sets `APOGEE_HOST=0.0.0.0` for your account, and prints the LAN address.
`.\apogee.ps1 block-lan` reverses both.

### There is no `apogee.local`

The board publishes itself over Avahi. Windows ships no mDNS responder, so
there is nothing equivalent to install. `allow-lan` prints the IP address
instead. For a stable name, give the machine a DHCP reservation on your router
and add a `hosts` entry on the devices that need it.

### The service is a Scheduled Task

```
.\apogee.ps1 install-task    # starts at logon, restarts on failure
.\apogee.ps1 remove-task
```

| systemd | here |
|---|---|
| `Restart=always`, `RestartSec=10` | `-RestartCount 999 -RestartInterval 1 minute` |
| `StartLimitIntervalSec=0` | no start limit — restarts indefinitely, on purpose |
| `Wants=network-online.target` | `-StartWhenAvailable` |
| `journalctl -u apogee -f` | `.\apogee.ps1 logs` |
| `MemoryMax=900M` | not set; see below |

It runs at **logon**, not at boot, and therefore as you rather than as a
service account. That is the deliberate trade: a boot-time task would need
either an elevated registration or a stored password, and it would then have no
access to your user profile — including `%LOCALAPPDATA%`, where the catalogue
lives. If you genuinely need it up without anyone logged in, run it under a
dedicated account with `APOGEE_DATA_DIR` pointed somewhere that account owns.

The task runs `pythonw.exe`, not `python.exe`, so no console window appears at
logon. That has a consequence the code has to handle: under `pythonw` both
`sys.stdout` and `sys.stderr` are `None`, and a `StreamHandler` built on them
raises on the first record — every log line lost, and the station looking like
it hung at startup. `main.py` detects it and logs to `APOGEE_LOG_FILE` instead,
which `install-task` sets to `%LOCALAPPDATA%\APOGEE\apogee.log`.

There is no memory cap. systemd's `MemoryMax` exists on the board because a
2 GB device running a full-catalogue pass sweep is genuinely close to the
limit; a Windows machine with 8 GB or more is not, and Windows job objects are
a clumsier way to arrange the same thing.

### No LED matrix

`APOGEE_MATRIX` defaults to **off**. The matrix driver talks to the UNO Q's
microcontroller through `arduino.app_utils`, the Bridge that exists only inside
the Arduino App Lab container. There is nothing on a Windows host for it to
reach, and the "Arm LED matrix" button reports the driver as unavailable rather
than failing silently.

The driver and its 40 tests are kept rather than stripped out, so this stays a
straight port that can be diffed against the board build. `matrix.py` runs
against its stub and every test still passes.

### Console encoding

Windows consoles run on the ANSI code page unless told otherwise. This project
logs non-ASCII — degree signs, arrows, transliterated satellite names — and
writing those to a `cp1252` stream raises `UnicodeEncodeError` *inside the
logging handler*. The logging module swallows it, prints a traceback to stderr
and drops the record, so the failure looks like a tracker misbehaving at random
rather than an encoding problem. `main.py` reconfigures both streams to UTF-8
with replacement before installing any handler.

### uvloop

Absent. It does not build on Windows at all. `uvicorn[standard]` already
excludes it by environment marker, so the extra resolves cleanly and uvicorn
falls back to the stock asyncio loop. No measurable difference for a
single-worker server that spends its time inside numpy.

---

## Performance

Measured on this machine, against the live 13,130-object catalogue:

| Operation | Windows laptop | UNO Q, for scale |
|---|---|---|
| Debris profiles for the whole catalogue | 0.26 s | ~5 s |
| Conjunction screening, ISS, 6 h, 4,000 candidates | 0.4 s | ~8 s |
| Live look angles, whole catalogue | 68 ms | ~1.4 s |
| Full 48 h pass sweep | ~55 s | ~21 min |
| Browser propagation of the served catalogue | 9.3 ms/frame | 11.7 ms |

A desktop is roughly 20× the board on the pass sweep, so the schedule is
complete in about a minute instead of twenty. Raising
`APOGEE_CONJUNCTION_MAX` above its board-friendly default of 4,000 is
worthwhile here — for a target in the Starlink shell the screening currently
drops ~5,000 shell-overlapping candidates and says so in the results header.
10,000 costs about a second.

---

## Commands

| | |
|---|---|
| `.\apogee.ps1 setup` | virtualenv and dependencies |
| `.\apogee.ps1 start` | run in the foreground, Ctrl+C to stop |
| `.\apogee.ps1 install-task` | start at logon, no console window |
| `.\apogee.ps1 remove-task` | stop starting at logon; keeps the catalogue |
| `.\apogee.ps1 status` | health, catalogue age, freshness verdict |
| `.\apogee.ps1 logs` | follow the log file |
| `.\apogee.ps1 allow-lan` / `block-lan` | firewall and bind address (admin) |
| `.\apogee.ps1 open` | open the UI |
| `.\apogee.ps1 test` | the full 185-test suite |
| `run.cmd` | double-click: setup if needed, start, open the browser |

`status` distinguishes *up* from *healthy*. A station serving a month-old
catalogue is running but is not fine, and the freshness line is the only place
that says so.

---

## Environment

Everything in the `NOTES.md` table applies. Windows-specific defaults:

| Variable | Windows default | Board default |
|---|---|---|
| `APOGEE_DATA_DIR` | `%LOCALAPPDATA%\APOGEE` | `/app/data` or `~/.apogee` |
| `APOGEE_HOST` | `127.0.0.1` | `0.0.0.0` |
| `APOGEE_MATRIX` | off | on |
| `APOGEE_LOG_FILE` | unset; set by `install-task` | — |

To make one stick for your account:

```
[Environment]::SetEnvironmentVariable('APOGEE_INCLUDE_DEBRIS', '1', 'User')
```

New shells and the scheduled task pick it up; the one you typed it in does not.

---

## Troubleshooting

**"running scripts is disabled on this system"** — the default execution
policy. Use `run.cmd`, or `powershell -ExecutionPolicy Bypass -File .\apogee.ps1 start`.

**Port 8090 already in use** — `netstat -ano | findstr :8090` names the owner.
Set `APOGEE_PORT` to something else.

**The catalogue will not refresh** — expected within eight hours of the last
successful fetch. The floor is enforced in `fetch.py` and cannot be overridden
from the UI, deliberately; CelesTrak serves this for free. `.\apogee.ps1 status`
shows the age.

**Reachable from this machine but not from a phone** — `allow-lan` sets
`APOGEE_HOST` for your *account*, and a process already running does not see
it. Restart APOGEE, and confirm you are on the same subnet.

**Windows Defender scans the data directory** — a 99 MB SQLite file rewritten
by every pass sweep can attract real-time scanning and slow the sweep
noticeably. Excluding `%LOCALAPPDATA%\APOGEE` is safe: nothing executable is
ever written there.
