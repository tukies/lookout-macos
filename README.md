<p align="center">
  <img src="docs/images/v0.7/icon.png" width="128" height="128" alt="Lookout icon: a blue radar sweep that has caught one orange blip">
</p>

<h1 align="center">Lookout</h1>

<p align="center">
  <b>A light menu bar monitor for macOS that tells you what's running, why,<br>
  and what got left behind.</b>
</p>

<p align="center">
  <a href="https://github.com/tukies/lookout-macos/releases/latest"><img src="https://img.shields.io/github/v/release/tukies/lookout-macos?label=release&color=34c759&cacheSeconds=3600" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-555" alt="Universal">
  <img src="https://img.shields.io/badge/notarized-Developer%20ID-0a84ff" alt="Notarized">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="Apache 2.0"></a>
  <a href="https://buymeacoffee.com/tukie"><img src="https://img.shields.io/badge/Buy%20Me%20A%20Coffee-ffdd00?logo=buymeacoffee&logoColor=black" alt="Buy Me A Coffee"></a>
</p>

<p align="center">
  <a href="https://github.com/tukies/lookout-macos/releases/latest"><b>Download</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#light-by-design">Footprint</a> ·
  <a href="#fan-control">Fan control</a> ·
  <a href="#build-from-source">Build</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/v0.7/processes-dark.png">
    <img src="docs/images/v0.7/processes-light.png" width="460" alt="Lookout's Processes tab: an abandoned headless Chrome at 383% CPU flagged with a Quit button, mds_stores busier than usual, and processes grouped under their parents">
  </picture>
</p>

## Why

A test script exits, and the headless Chrome it started doesn't. Its GPU helper keeps
drawing a blank page in software, on four cores, for hours. The fans spin up, the battery
drains, and Activity Monitor shows a row called *Google Chrome Helper*.

Lookout says what it is instead: an **abandoned headless Google Chrome**, started from a
temporary profile, whose parent has exited, using 383% CPU. Click **Quit** and it's gone.

It does the same for everything else: every process gets a plain-English note, groups
under the process that started it, and is compared with **its own usual**, not a fixed limit.
And it does all of this while barely registering in its own list.

## Features

<table>
  <tr>
    <td width="33%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/v0.7/memory-dark.png">
        <img src="docs/images/v0.7/memory-light.png" alt="Memory tab: apps, wired, compressed and cached memory, pressure, and memory by app">
      </picture>
      <b>Memory</b>
    </td>
    <td width="33%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/v0.7/fans-dark.png">
        <img src="docs/images/v0.7/fans-light.png" alt="Fans tab: both fans at a fixed 3,600 rpm, with Auto, Quiet, Medium and Max">
      </picture>
      <b>Fans</b>
    </td>
    <td width="33%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/v0.7/history-dark.png">
        <img src="docs/images/v0.7/history-light.png" alt="History tab: CPU and temperature over 24 hours and the heaviest programs">
      </picture>
      <b>History</b>
    </td>
  </tr>
</table>

**🔎 Catches what's left running.** Processes whose parent has exited are flagged with their
whole tree: headless and automation browsers (`--headless`, `--remote-debugging-port`,
`--enable-automation`) and dev runtimes such as node, python, vite or chromedriver that
`launchctl` doesn't manage. The flag names the temporary profile or script it came from.

**📈 Knows each process's usual.** Every program's CPU goes into a local SQLite history once
a minute. You're alerted when something runs well above *its own* normal (three minutes over
both 20% and 1.5× its 95th percentile + 10 for the past week), not when a compiler does what
compilers do.

**🗂️ Processes, explained and grouped.** A one-line note for what each process is ("Spotlight's
index database", "a tab in Safari", "Chrome's graphics process, drawing in software on the
CPU"), grouped under their parents with group totals: Ghostty › zsh › swift-build ›
swift-frontend. Open a row for a verdict (safe to quit, finishes on its own, don't kill), its
usual CPU and whether it's above that now. The list holds still while your pointer is on it,
and only moves a row when it's clearly overtaken.

**🧠 Memory that makes sense.** Apps, wired, compressed and cached memory, pressure (what
actually matters), swap, and memory by app with every helper counted under its app. Hover an
app and click ✕ to force quit all of it at once; a group that's only a process name, like every
`zsh` of yours, asks for a second click.

**🌀 Fans you control.** Speed and range of each fan, CPU and GPU temperature, and Auto or one
fixed speed (Quiet, Medium, Max or anywhere in between). Fans always go back to Auto when
Lookout quits.

**🕰️ History.** CPU and temperature over the last hour, day or week, and the heaviest programs.

<sub>Screenshots use sample data: `Lookout --snapshot <dir> --demo`.</sub>

## Light by design

A monitor shouldn't be the thing you have to monitor. Measured on an M3 Pro with the panel
closed, once settled:

| | Lookout |
|---|---|
| CPU | **0.35%** of one core |
| Memory | **18 MB** |
| Wakeups | **0.8 per second** |
| Download | **3.5 MB**, universal |
| Network | **none**: no updater, no analytics, no telemetry |

- **Straight from the kernel.** Your own processes are read with `proc_pid_rusage`, one call
  each. Only root processes, which macOS won't describe to an app, need `ps`: once a minute
  with the panel closed.
- **Slow when nobody's looking.** One sample every 10 s with the panel closed and every 2 s
  open, on a timer with 20% tolerance so macOS can batch the wakeups.
- **Nothing drawn in the background.** With the panel closed only the menu bar label updates.
- **One write a minute.** History is written once a minute, in a single transaction.

## Install

1. Download **Lookout-0.7.1.dmg** from [Releases](https://github.com/tukies/lookout-macos/releases/latest).
2. Open it and drag **Lookout** onto **Applications**.
3. Open Lookout. It lives in the menu bar, with no Dock icon.

Signed with a Developer ID and notarized by Apple. macOS 14 or later, Apple silicon or Intel.
**Open at Login** is in the ⚙ menu, off until you turn it on.

## Fan control

Reading fans needs nothing. Setting them needs root, so **Install Fan Helper…** on the Fans
tab copies a small program, `lookout-fanctl`, to `/Library/PrivilegedHelperTools/` and adds a
`sudoers` rule that lets **only that program** run as root. macOS asks for your password once.

The helper only reads (`status`, `keys`, `version`), sets a speed (`set <fan> <rpm>`, checked against
the fan's own minimum and maximum) or hands fans back (`auto`). It accepts nothing else. Fans go back to Auto when Lookout quits,
when it's killed, and on the next launch if a crash left them fixed. On M3 and later it also
hands control back to macOS's thermal management, and checks that it took: if anything still
holds the fans while Lookout is on Auto, the Fans tab says so and offers **Release**.

Updating Lookout doesn't replace the helper. When it needs a newer one, the Fans tab shows
**Update…**.

To remove it, use **⚙ → Remove Fan Helper…**, or:

```bash
sudo rm /etc/sudoers.d/lookout-fanctl /Library/PrivilegedHelperTools/lookout-fanctl
```

## Privacy

Lookout makes no network connections. Everything it records stays in
`~/Library/Application Support/Lookout/history.sqlite`, kept for 30 days:

- `proc_minute (key, m, name, cpu, mem)`: per executable, per minute it was active
- `sys_minute (m, cpu, mem, fan, temp)`: the whole Mac, per minute

`m` is minutes since 1970. Open it with any SQLite tool.

## Build from source

Needs Xcode 26 or later, which compiles the Icon Composer icon.

```bash
git clone https://github.com/tukies/lookout-macos.git
cd lookout-macos
swift test
scripts/build-app.sh --install    # builds build/Lookout.app, copies it to ~/Applications, opens it
```

| | |
|---|---|
| `Sources/LookoutCore` | sampling, SMC and fans, history and baselines, orphan detection, process notes. No UI. |
| `Sources/Lookout` | the SwiftUI menu bar app |
| `Sources/lookout-fanctl` | the root fan helper |
| `scripts/make-icon.swift` | generates the Icon Composer icon in `Resources/AppIcon.icon` |

`Lookout --snapshot <dir> [--demo]` renders every tab, light and dark, to PNG and quits.

### Releasing

```bash
LOOKOUT_SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
LOOKOUT_NOTARY_PROFILE=lookout-notary \
scripts/release.sh 0.7.1
```

Runs the tests, builds a universal app, signs it and the fan helper with the hardened runtime,
wraps it in a drag-to-Applications disk image, notarizes and staples it, and writes
`dist/Lookout-<version>.dmg` with its SHA-256. Create the notary profile once with
`xcrun notarytool store-credentials lookout-notary`.

## Support

Lookout is free. If it spared you roaring fans or a drained battery, you can
[buy me a coffee](https://buymeacoffee.com/tukie).

## License

[Apache 2.0](LICENSE). The SMC struct layout and many of the process notes are adapted from
[System Sentinel](https://github.com/andrewbakercloudscale/system-sentinel) (MIT, Andrew Baker);
its notice is in [NOTICE](NOTICE).
