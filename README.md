<p align="center">
  <img src="assets/logo.png" alt="Epic Library Tool" width="320">
</p>

<h1 align="center">EpicLibraryToolExplode</h1>

<p align="center">
  Move Epic Games Launcher installs between drives, and repair a library that a
  half-finished move left broken.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: GPL-2.0" src="https://img.shields.io/badge/license-GPL--2.0-blue.svg"></a>
  <img alt="PowerShell 5.1+" src="https://img.shields.io/badge/PowerShell-5.1%2B-5391FE.svg">
  <img alt="Platform: Windows" src="https://img.shields.io/badge/platform-Windows-lightgrey.svg">
  <img alt="Tests: 29" src="https://img.shields.io/badge/tests-29%20passing-brightgreen.svg">
</p>

---

## How Epic tracks installs

Two JSON files hold every install location on the machine:

| File | Contents |
|---|---|
| `%ProgramData%\Epic\EpicGamesLauncher\Data\Manifests\*.item` | one per game; five path fields each |
| `%ProgramData%\Epic\UnrealEngineLauncher\LauncherInstalled.dat` | one `InstallLocation` per game |

The five fields in a manifest are `InstallLocation`, `ManifestLocation`,
`CompleteManifestPath`, `PendingManifestPath` and `StagingLocation`. All five
share a common prefix, so one prefix replacement fixes the whole file.

The `.egstore` folder inside each game contains no absolute paths. Moving a game
therefore means moving the folder and rewriting a prefix in those two JSON
files. Nothing inside the game folder needs editing.

## The failure this exists for

Move the files, fail to patch the records, and you get a library that is broken
without saying so. The payload sits in the new location, the manifests still
point at the old one, and the launcher reports the game as missing. No file on
disk records that an operation was ever started, so nothing can tell you to
finish it.

That happened to me while moving five games off a full C: drive. Robocopy
succeeded, the patch step died on a malformed regex, and I only found out
because I went looking. This tool is the result.

## What it does about that

Every move writes a journal before touching a file. Each entry advances through
`pending`, `moved`, then `patched`, and the journal is deleted only on success.
Kill the process at any point and `Resume-EpicMove` reads what survived and
finishes the work.

Repair does not depend on that journal existing. `Repair-EpicLibrary` searches
the fixed drives for `.egstore\<guid>.manifest` matching a broken entry's
`InstallationGuid`. Folder names get renamed and guessed at; the GUID is the
same identifier the manifest is keyed by, so a hit is certain. That makes it
work on breakage caused by hand edits, by other tools, or by a crash that
predates this one being installed.

Untracked folders get sorted into three kinds rather than two. A stub holds an
`.egstore` and nothing else, left behind by an uninstall. An orphan holds real
game files the launcher has lost track of. A folder with an `.egstore\bps`
staging directory is mid-download, and deleting one of those destroys an active
install, so cleanup refuses it unless you pass `-Force`.

Deleting a tracked install is refused outright. The tracked set is rebuilt from
both JSON files at the moment of the call, not taken from whatever the caller
passed in.

## Install

No install step. Clone and run.

```powershell
git clone https://github.com/badjuice/EpicLibraryToolExplode.git
cd EpicLibraryToolExplode
.\epicmv.ps1
```

## Use

`.\epicmv.ps1` with no arguments opens the menu. The switches cover one-shot use:

```powershell
.\epicmv.ps1 -List              # every install, by drive, with status and size
.\epicmv.ps1 -Doctor            # health report
.\epicmv.ps1 -Doctor -Deep      # also search the drives for misplaced files
.\epicmv.ps1 -Repair            # repoint records at files found elsewhere
.\epicmv.ps1 -Resume            # finish an interrupted move
.\epicmv.ps1 -About             # credits, links, licence
.\epicmv.ps1 -Move 'GRIME','DOOM 64' -Destination 'I:\EpicGamesLibrary'
```

Everything is also callable as a module:

```powershell
Import-Module .\EpicLibraryToolExplode.psd1

Get-EpicGame | Where-Object { $_.InstallLocation -like 'C:*' } |
    Move-EpicGame -Destination 'I:\EpicGamesLibrary'

Test-EpicLibrary -Deep | Format-EpicReport
Get-EpicUntracked | Where-Object Kind -eq 'Stub' | Remove-EpicUntracked
```

Every state-changing function supports `-WhatIf`.

## Prerequisites

Exit the launcher completely first. Closing the window leaves it running in the
system tray, and it rewrites both JSON files when it finally exits, discarding
anything changed while it was resident. `Assert-EpicLauncherClosed` checks for
five process names and blocks; `-Force` overrides it with a warning.

Moving a game out of `C:\Program Files` requires an elevated shell, because
deleting the source folder does.

## Keyboard controls

| Key | Action |
|---|---|
| arrows, `j`, `k` | move |
| `space` | toggle selection |
| `a`, `n` | select all, select none |
| `enter` | confirm |
| `esc`, `q` | cancel |

In the folder browser, `enter` descends, `backspace` goes up, `d` opens the
drive picker, `n` creates a folder, and `s` selects the current one.

A real console host is required; `ReadKey` throws in the ISE.

Icons are emoji when `WT_SESSION` is set and ASCII otherwise, because the legacy
`conhost` draws emoji as replacement boxes. Override with
`$env:EPICTOOL_ICONS = 'emoji'` or `'ascii'`.

### How the menu avoids flicker

Calling `Clear-Host` and repainting blanks the screen and refills it on every
keystroke, which is visible. Instead each frame is built in a buffer, the cursor
is moved to 0,0, and rows are overwritten in place, padded to the window width
so old text is covered. Rows left over from a taller previous frame are blanked
individually. The screen is never cleared, so there is no blank interval to see.

## Orphan adoption needs the launcher UI

Writing a `.item` file for an orphan requires `LaunchExecutable` and
`AppVersionString`. Both live only inside `.egstore\<guid>.manifest`, which is
Epic's binary chunked format; the first four bytes are `0C C0 BE 44`, little
endian for magic `0x44BEC00C`. Parsing that format to hand the launcher a
fabricated record is more work and more risk than a procedure Epic already
supports, so `Add-EpicOrphan` stages the folder and prints the install-and-pause
steps instead.

## Tests

```powershell
.\test\Run-Tests.ps1
```

29 tests, no dependencies. Pester is skipped on purpose: the version bundled
with Windows is 3.4.0, whose syntax differs from Pester 5 enough that tests
written for one fail on the other.

Each test builds a synthetic library under `%TEMP%` and points a `Context` at
it. That `Context` object carries every path the toolkit reads, so no function
contains a hardcoded machine path and no test can reach the real launcher's
records.

Coverage: backslash escaping, byte-exact preservation of encoding, BOM and CRLF,
all five manifest fields, the six install statuses, stub against orphan against
active download, GUID-based relocation search, half-move detection and repair,
move pre-flight checks, journalled moves, resume after interruption, refusal to
delete tracked installs or live downloads, and the launcher default-location
key.

Verified against a live library of 28 installed games spread over three drives.
A full health scan of that library takes 2.1 seconds.

## Project layout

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

## Path escaping and file encoding

Paths inside Epic's JSON are backslash-escaped, so rewriting a prefix means
turning `C:\Program Files\Epic Games` into `C:\\Program Files\\Epic Games`.
The code does this with `String.Replace` and never with `-replace`. The regex
operator needs a second layer of escaping, and getting that wrong produces
`-replace '\','\'`, which PowerShell parses without complaint and then rejects
at runtime as an invalid pattern. That is the exact line that left my library
half-moved, and `[Parser]::ParseFile` reports it as valid syntax.

Files are read and written through Latin-1, which maps all 256 byte values to
distinct characters and back. Decoding a file, editing ASCII path text, and
re-encoding therefore returns every unrelated byte unchanged, including the BOM
and CRLF line endings. Round-tripping through `ConvertFrom-Json` and
`ConvertTo-Json` would reformat the whole file, and Epic is particular about the
records it wrote.

Robocopy runs without `/COPYALL`. Copying the ACLs from `C:\Program Files` onto
a data drive reproduces permissions that stop games writing next to their own
executables; letting the destination's inherited ACLs apply is correct.

## Why AI was used to build this

Many ideas, little time.

I know what I want my tools to do and how they should behave. What I do not have
is the hours to hand-write a PowerShell module, a TUI and 29 tests for a problem
I hit once on my own machine. This started as moving five games off a C: drive
with 2 GB free. It became a tool because the move broke halfway and I wanted
something that could not fail the same way twice.

I built it with [Claude Code](https://claude.com/claude-code). The design calls
are mine: the journal, GUID matching instead of folder names, refusing to touch
folders with staging chunks, and declining to fabricate manifests for orphans.
The tests run and pass. The tool was checked against a real library, not a
mock-up. The reasoning behind each decision is written down above rather than
left for you to infer.

The code is here and it is GPL-2.0. Read it, fork it, or rewrite it by hand.

## Prior art

Useful references while working this out:

- [Supernova1114/Epic-Games-Library-Relinker](https://github.com/Supernova1114/Epic-Games-Library-Relinker)
- [MinshuG/MoveEpicGamesGames](https://github.com/MinshuG/MoveEpicGamesGames)
- Epic's [official instructions](https://www.epicgames.com/help/epic-games-store-c-32735058/launcher-support-c-36403860/how-to-move-an-installed-game-from-the-epic-games-launcher-to-another-directory-on-your-computer-a12469649)
  for moving one game at a time

## Licence

GPL-2.0. See [LICENSE](LICENSE).

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE.

## Credits

Built by [badjuice](https://github.com/badjuice) with
[Claude Code](https://claude.com/claude-code).
