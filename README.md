# Lookout

A light menu bar monitor for macOS 14+: processes explained in plain English, memory,
fans you can read and set, history in SQLite, and alerts when something runs above its
own usual or keeps running after whatever started it has gone.

## Install

Download `Lookout-<version>.dmg` from [Releases](https://github.com/tukies/lookout-macos/releases),
open it and drag **Lookout** onto **Applications**. It runs in the menu bar (no Dock icon).
Needs macOS 14 or later, Apple silicon or Intel.

## What it does

- **Processes**: CPU (percent of one core) and memory per process, with a one-line note on
  what it is. Click a row for its usual CPU, how long it has run, its parent, its arguments,
  Quit and Force Quit.
- **Left running**: processes whose parent exited are flagged with their whole tree: headless
  or automation browsers (`--headless`, `--remote-debugging-port`, `--enable-automation`)
  and dev runtimes (node, python, vite, chromedriver…) that `launchctl` doesn't manage.
  The flag names the temporary profile or script it came from.
- **Above its usual**: every executable's per-minute CPU goes into SQLite. An alert fires
  after 3 straight minutes above both 20% and 1.5× its 95th percentile + 10 over the last
  week, once it has 4 hours of history. Before that, only a process holding 90% or more
  for 5 minutes is flagged.
- **Memory**: apps, wired, compressed and cached memory, pressure, swap, and memory by app
  (every helper counted under its app). Hover an app and click ✕ to force quit all of its
  processes at once.
- **Fans**: speed, minimum and maximum of each fan, CPU and GPU temperature. Auto, or one fixed
  speed for all fans (Quiet, Medium, Max or a slider).
- **History**: CPU and temperature over 1 h, 24 h or 7 days, and the heaviest executables.

## Footprint

Measured on an M3 Pro (`proc_pid_rusage`, panel closed, after it settled):

| | Lookout | System Sentinel 1.0.2 |
|---|---|---|
| CPU | 0.35% of one core | ~7% |
| Memory | 18 MB | 73–80 MB |
| Wakeups | 0.8 / s | ~10 / s |
| App size | 1.7 MB | 18 MB binary |
| Processes launched | `launchctl list` once a minute, `ps` once a minute for root processes | `ps`, `top`, `netstat`, `system_profiler`, … |
| Network | none | GitHub, Cloudflare, Google, Apple… |

How: your own processes come straight from the kernel (`proc_pid_rusage`). Only root
processes need `ps`, which runs every 60 s while the panel is closed and every 10 s while it
is open. Sampling runs every 10 s with the panel closed (2 s open) on a timer with 20%
tolerance, so macOS can batch the wakeups. With the panel closed nothing is drawn except the
menu bar label. History is written once a minute in one transaction. The SMC is read every 30 s while the panel is closed.

## Build and run

```bash
scripts/build-app.sh            # build/Lookout.app
scripts/build-app.sh --install  # copy to ~/Applications and open it
swift test
```

`Lookout --snapshot <dir>` renders every tab, light and dark, to PNG and quits.

Open at Login is off until you turn it on (gear menu).

## Fan control

Reading fans needs nothing. Setting them needs root, so **Install Fan Helper…** (Fans tab)
copies `lookout-fanctl` to `/Library/PrivilegedHelperTools/` (owned by root) and adds
`/etc/sudoers.d/lookout-fanctl`, which lets only that one program run as root without a
password. macOS asks for your password once. The helper accepts only `status`,
`set <fan> <rpm>` (checked against the fan's own minimum and maximum) and
`auto [<fan>|all]`.

Fans go back to Auto when Lookout quits (including on SIGTERM), and on launch if a crash
left them fixed. On Apple silicon M3 and later the helper sets `Ftst` before taking a fan
and clears it once every fan is back on Auto, returning control to macOS's thermal management.

Remove it from the gear menu, or:

```bash
sudo rm /etc/sudoers.d/lookout-fanctl /Library/PrivilegedHelperTools/lookout-fanctl
```

## Data

`~/Library/Application Support/Lookout/history.sqlite`: `proc_minute (key, m, name, cpu, mem)`
and `sys_minute (m, cpu, mem, fan, temp)`, where `m` is minutes since 1970. Kept 30 days.

## Releasing

```bash
LOOKOUT_SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
LOOKOUT_NOTARY_PROFILE=lookout-notary \
scripts/release.sh 0.6.0
```

Builds a universal app, signs it and the fan helper with the hardened runtime, wraps it in
a drag-to-Applications disk image, notarizes and staples it, and writes `dist/Lookout-0.6.0.dmg`
plus its SHA-256. Create the notary profile once with
`xcrun notarytool store-credentials lookout-notary`.

## License

Apache 2.0, see [LICENSE](LICENSE). The SMC struct layout and many of the process notes are
adapted from [System Sentinel](https://github.com/andrewbakercloudscale/system-sentinel)
(MIT, Andrew Baker); its notice is in [NOTICE](NOTICE).
