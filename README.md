# APOGEE for Windows

The same satellite tracking station as the Arduino UNO Q build, running on a
Windows desktop or laptop. Same catalogue, same astronomy, same web GUI, same
debris tracker, same 185 tests.

Not one line of the orbital mechanics changed. Everything that changed is about
where the program lives, how it starts and who is allowed to reach it — a
scheduled task instead of systemd, a firewall rule instead of Avahi, and a
catalogue that lives outside the source tree.

- **[WINDOWS.md](WINDOWS.md)** — setup, the scheduled task, the firewall, the
  data directory
- **[NOTES.md](NOTES.md)** — the engineering record, which applies in full

## Quick start

```powershell
.\run.cmd
```

Then open the address it prints.
