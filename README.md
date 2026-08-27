<p align="center">
  <img src="assets/logo.png" alt="Epic Library Tool" width="320">
</p>

<h1 align="center">EpicLibraryToolExplode</h1>

<p align="center">
  Move Epic Games Launcher installs between drives &mdash; and repair a library
  that a half-finished move left broken.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: GPL-2.0" src="https://img.shields.io/badge/license-GPL--2.0-blue.svg"></a>
  <img alt="PowerShell 5.1+" src="https://img.shields.io/badge/PowerShell-5.1%2B-5391FE.svg">
  <img alt="Platform: Windows" src="https://img.shields.io/badge/platform-Windows-lightgrey.svg">
  <img alt="Tests: 29" src="https://img.shields.io/badge/tests-29%20passing-brightgreen.svg">
</p>

---

## Why another one of these

Epic tracks every install in two JSON stores:

| Path | Holds |
|---|---|
| `%ProgramData%\Epic\EpicGamesLauncher\Data\Manifests\*.item` | one per game, five path fields each |
| `%ProgramData%\Epic\UnrealEngineLauncher\LauncherInstalled.dat` | one `InstallLocation` per game |

The `.egstore` folder inside a game holds **no absolute paths**, so relocating a
game means moving the folder and rewriting a path prefix in those two places.
Nothing inside the game folder needs editing.

Existing tools do that much. What they don't handle is the failure in between:
the files move, the records don't get patched, and you are left with payload in
the new place and records pointing at the old. The launcher just reports the
game as missing, and nothing on disk says an operation was ever in flight.

That is not hypothetical — it is exactly how this tool came to exist.

So this one:

- **Journals intent before touching anything**, advancing each item
  `pending -> moved -> patched`. A crash leaves the journal behind, and
  `Resume-EpicMove` finishes the job.
- **Repairs libraries broken by any means.** `Repair-EpicLibrary` locates a
  game's files by `InstallationGuid` (via `.egstore\<guid>.manifest`), not by
  folder name, so a match is definitive rather than a guess. It works on moves
  made by hand, by another tool, or by an earlier crash.
- **Knows the difference between a stub, an orphan and an active download.**
  Deleting a game that Epic is mid-way through downloading is a genuinely bad
  outcome, so anything with an `.egstore\bps` staging folder is flagged and the
  cleanup path refuses it by default.
- **Refuses to delete a tracked install**, re-deriving the tracked set at call
  time rather than trusting the caller.

## Install

No install step. Clone it and run it.

```powershell
git clone https://github.com/badjuice/EpicLibraryToolExplode.git
cd EpicLibraryToolExplode
.\epicmv.ps1
```

## Use

Interactive menu:

```powershell
.\epicmv.ps1
```

One-shot:

```powershell
.\epicmv.ps1 -List              # every install, by drive, with status and size
.\epicmv.ps1 -Doctor            # health report
.\epicmv.ps1 -Doctor -Deep      # also search the drives for misplaced files
.\epicmv.ps1 -Repair            # repoint records at files found elsewhere
.\epicmv.ps1 -Resume            # finish an interrupted move
.\epicmv.ps1 -About             # credits, links, licence
.\epicmv.ps1 -Move 'GRIME','DOOM 64' -Destination 'I:\EpicGamesLibrary'
```

As a module:

```powershell
Import-Module .\EpicLibraryToolExplode.psd1

Get-EpicGame | Where-Object { $_.InstallLocation -like 'C:*' } |
    Move-EpicGame -Destination 'I:\EpicGamesLibrary'

Test-EpicLibrary -Deep | Format-EpicReport
Get-EpicUntracked | Where-Object Kind -eq 'Stub' | Remove-EpicUntracked
```

Every state-changing function supports `-WhatIf`.

## Two things that will bite you

**Fully exit the launcher first.** Closing its window only minimises it to the
tray, and it rewrites its records on real exit — overwriting anything changed
while it was resident. `Assert-EpicLauncherClosed` blocks on this; `-Force`
overrides it and warns.

**Moving out of `C:\Program Files` needs an elevated shell,** because deleting
the source folder does.

## Interactive controls

| Key | Action |
|---|---|
| arrows / `j` `k` | move |
| `space` | toggle selection |
| `a` / `n` | select all / none |
| `enter` | confirm |
| `esc` / `q` | cancel |

The folder browser adds `enter` descend, `backspace` up, `d` drive picker,
`n` new folder, `s` select current folder.

Needs a real console host — `ReadKey` is unavailable in the ISE.

Icons are emoji in a modern terminal and ASCII in the legacy `conhost`, detected
via `WT_SESSION`. Force either with `$env:EPICTOOL_ICONS = 'emoji'` or `'ascii'`.

### On flicker

The naive way to draw a menu is `Clear-Host` then repaint, which blanks the
screen and refills it — visibly, on every keystroke. Here each frame is composed
into a buffer first, the cursor is parked at the origin, and lines are
overwritten in place, padded to the window width so old text is covered.
Nothing is ever cleared, so there is no blank moment to see.

## Orphan adoption is guided, not automatic

Rebuilding a `.item` for an orphan needs `LaunchExecutable` and
`AppVersionString`, which live only inside `.egstore\<guid>.manifest` — Epic's
binary chunked format (magic `0x44BEC00C`), not JSON. Reverse-engineering that
to hand the launcher a fabricated record is a bad trade against a UI flow Epic
supports directly, so `Add-EpicOrphan` stages the folder and prints the
install-and-pause procedure instead.

## Tests

```powershell
.\test\Run-Tests.ps1
```

29 tests, no dependencies — deliberately not Pester, whose Windows-bundled 3.4
differs sharply in syntax from current versions. Each test builds a synthetic
library in a temp folder and points a `Context` at it, so nothing can reach the
real launcher's records. That injectable `Context` is the whole reason the
toolkit is testable; no function reads a hardcoded machine path.

Covered: path escaping, byte-exact encoding/BOM/CRLF preservation, all five
manifest fields, status classification, stub vs orphan vs active download,
GUID-based relocation search, half-move detection and repair, move pre-flight,
journalled move, resume-after-interruption, refusal to delete tracked installs
or live downloads, and the launcher default-location key.

## Layout

```
EpicLibraryToolExplode.psd1   module manifest
EpicLibraryToolExplode.psm1   loader and exports
epicmv.ps1                    entry point
src/Context.ps1               injectable paths, byte-safe IO, icons, launcher checks
src/Inventory.ps1             read records, find untracked, locate by GUID
src/Doctor.ps1                health assessment, game list, rendering
src/Move.ps1                  journal, pre-flight, move, resume
src/Maintenance.ps1           repair, cleanup, orphans, default location
src/Tui.ps1                   frame buffer, widgets, menus, about
test/Run-Tests.ps1            test runner and fixtures
```

## A note on the escaping

Paths inside Epic's JSON are backslash-escaped, so a prefix rewrite means
turning `C:\Program Files\Epic Games` into `C:\\Program Files\\Epic Games`.
This is done with `String.Replace`, never `-replace`. The regex form needs its
own escaping layer, and when that goes wrong it produces a pattern that is
syntactically valid PowerShell but fails only at runtime — which is exactly how
a move ends up half-applied. Ask me how I know.

Files are read and written through Latin-1, which round-trips all 256 byte
values. Editing ASCII path text and re-encoding therefore returns every other
byte untouched, BOM and CRLF included. A `ConvertFrom-Json` / `ConvertTo-Json`
round trip would silently reformat records that Epic is particular about.

## Why AI was used to build this

Many ideas, little time.

I know what I want my tools to do and how they should behave. What I don't have
is the hours to hand-write every line of a PowerShell module, a TUI and a test
suite for a problem I hit once on my own machine. This started as me trying to
move five games off a full C: drive; it turned into a tool because the move went
wrong halfway and I wanted something that could not fail that way again.

So I used [Claude Code](https://claude.com/claude-code) to build it, with the
design decisions staying mine — the journal, the GUID-based repair, the refusal
to touch live downloads, the choice not to fake manifests for orphans. The tests
are real and they run. The tool was verified against a live Epic library with 28
installed games across four drives, and the reasoning behind each decision is
written down here rather than left implicit.

If that bothers you, the code is right there and it is GPL-2.0. Read it, fork
it, rewrite it by hand.

## Prior art

Worth reading, and useful references while working this out:

- [Supernova1114/Epic-Games-Library-Relinker](https://github.com/Supernova1114/Epic-Games-Library-Relinker)
- [MinshuG/MoveEpicGamesGames](https://github.com/MinshuG/MoveEpicGamesGames)
- Epic's own [official instructions](https://www.epicgames.com/help/epic-games-store-c-32735058/launcher-support-c-36403860/how-to-move-an-installed-game-from-the-epic-games-launcher-to-another-directory-on-your-computer-a12469649)
  for moving a single game

## Licence

GPL-2.0. See [LICENSE](LICENSE).

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE.

## Credits

Built by [badjuice](https://github.com/badjuice) with
[Claude Code](https://claude.com/claude-code).
