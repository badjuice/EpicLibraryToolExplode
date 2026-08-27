<#
    Tui.ps1 -- interactive layer.

    Pure Write-Host and [Console]::ReadKey, no dependencies. Every widget is a
    thin shell over the core functions, so anything doable here is equally
    doable from a script.

    On flicker: the naive approach is Clear-Host followed by a repaint, which
    blanks the screen and then fills it -- visibly, on every keystroke. Instead
    each frame is composed into a buffer, the cursor is parked at the origin,
    and lines are overwritten in place, padded to the window width so old text
    is covered. Nothing is ever cleared, so there is no blank moment to see.
    Leftover rows from a previously taller frame are blanked explicitly.

    Needs a real console host; ReadKey is unavailable in the ISE.
#>

$script:EpicLastFrameHeight = 0

function Test-EpicInteractive {
    try { $null = [System.Console]::KeyAvailable; return $true }
    catch { return $false }
}

function Get-EpicConsoleWidth {
    $w = 100
    try { $w = $Host.UI.RawUI.WindowSize.Width - 1 } catch { }
    if ($w -lt 40)  { $w = 40 }
    if ($w -gt 200) { $w = 200 }
    $w
}

function Get-EpicConsoleHeight {
    $h = 30
    try { $h = $Host.UI.RawUI.WindowSize.Height - 1 } catch { }
    if ($h -lt 10) { $h = 10 }
    $h
}

function Get-EpicViewportHeight {
    $h = (Get-EpicConsoleHeight) - 11
    if ($h -lt 5)  { $h = 5 }
    if ($h -gt 30) { $h = 30 }
    $h
}

# ------------------------------------------------------------ frame buffer --

function New-EpicFrame {
    New-Object System.Collections.Generic.List[object]
}

function Add-EpicFrameLine {
    param(
        [Parameter(Mandatory)] $Frame,
        [string] $Text = '',
        [string] $Fg,
        [string] $Bg
    )
    $Frame.Add([PSCustomObject]@{ Text = $Text; Fg = $Fg; Bg = $Bg }) | Out-Null
}

function Show-EpicFrame {
    <#  Paints a composed frame without clearing the screen first. #>
    param([Parameter(Mandatory)] $Frame)

    $width = Get-EpicConsoleWidth
    # Emoji are surrogate pairs: two chars to .NET, two columns on screen. The
    # two roughly cancel, but leave a margin so a full row never wraps.
    $pad = $width - 2

    $positioned = $false
    try {
        [System.Console]::CursorVisible = $false
        [System.Console]::SetCursorPosition(0, 0)
        $positioned = $true
    }
    catch { Clear-Host }

    $max = Get-EpicConsoleHeight
    $count = 0

    foreach ($line in $Frame) {
        if ($count -ge $max) { break }

        $text = $line.Text
        if ($text.Length -gt $pad) { $text = $text.Substring(0, $pad) }
        $text = $text.PadRight($pad)

        $splat = @{ Object = $text }
        if ($line.Fg) { $splat.ForegroundColor = $line.Fg }
        if ($line.Bg) { $splat.BackgroundColor = $line.Bg }
        Write-Host @splat
        $count++
    }

    if ($positioned) {
        for ($i = $count; $i -lt $script:EpicLastFrameHeight -and $i -lt $max; $i++) {
            Write-Host (' ' * $pad)
        }
    }
    $script:EpicLastFrameHeight = $count
}

function Reset-EpicScreen {
    <#  Leave the console usable when a widget exits. #>
    $script:EpicLastFrameHeight = 0
    try { [System.Console]::CursorVisible = $true } catch { }
    Clear-Host
}

function Add-EpicFrameHeader {
    param($Frame, [string] $Title, [string] $Subtitle, [string] $SubtitleColour = 'DarkGray')
    Add-EpicFrameLine $Frame
    Add-EpicFrameLine $Frame ("  $Title") -Fg 'White'
    if ($Subtitle) { Add-EpicFrameLine $Frame ("  $Subtitle") -Fg $SubtitleColour }
    Add-EpicFrameLine $Frame
}

function Write-EpicHeader {
    <#  Static (non-widget) page header. Drawn once, so Clear-Host is fine. #>
    param([string] $Title, [string] $Subtitle)
    Reset-EpicScreen
    Write-Host ''
    Write-Host "  $Title" -ForegroundColor White
    if ($Subtitle) { Write-Host "  $Subtitle" -ForegroundColor DarkGray }
    Write-Host ''
}

# ----------------------------------------------------------------- widgets --

function Select-EpicItem {
    <#
    .SYNOPSIS
        Arrow-key list picker. Multi-select by default.
    .PARAMETER Colour
        Optional scriptblock taking an item and returning a colour name, used
        for rows that are neither selected nor under the cursor.
    .OUTPUTS
        The chosen items, or $null if cancelled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]] $Item,
        [scriptblock] $Label,
        [scriptblock] $Colour,
        [string]      $Title    = 'Select',
        [string]      $Subtitle,
        [string]      $SubtitleColour = 'DarkGray',
        [switch]      $Single
    )

    if ($Item.Count -eq 0) {
        Write-EpicHeader -Title $Title -Subtitle 'Nothing to choose from.'
        Write-Host '  Press any key to go back.' -ForegroundColor DarkGray
        [void][System.Console]::ReadKey($true)
        Reset-EpicScreen
        return $null
    }

    if (-not $Label) { $Label = { param($x) "$x" } }

    $selected = New-Object 'System.Collections.Generic.HashSet[int]'
    $cursor   = 0
    $offset   = 0
    $script:EpicLastFrameHeight = 0

    try {
        while ($true) {
            $height = Get-EpicViewportHeight
            if ($cursor -lt $offset) { $offset = $cursor }
            if ($cursor -ge $offset + $height) { $offset = $cursor - $height + 1 }

            $frame = New-EpicFrame
            Add-EpicFrameHeader $frame $Title $Subtitle $SubtitleColour

            $last = [Math]::Min($offset + $height, $Item.Count)
            for ($i = $offset; $i -lt $last; $i++) {
                $isCursor = ($i -eq $cursor)
                $isPicked = $selected.Contains($i)

                $marker = '  '
                if (-not $Single) { $marker = if ($isPicked) { '[x] ' } else { '[ ] ' } }
                $pointer = if ($isCursor) { '>' } else { ' ' }

                $text = "  $pointer $marker" + (& $Label $Item[$i])

                if ($isCursor) {
                    Add-EpicFrameLine $frame $text -Fg 'Black' -Bg 'Gray'
                }
                elseif ($isPicked) {
                    Add-EpicFrameLine $frame $text -Fg 'Green'
                }
                else {
                    $c = $null
                    if ($Colour) { $c = & $Colour $Item[$i] }
                    if ($c) { Add-EpicFrameLine $frame $text -Fg $c }
                    else    { Add-EpicFrameLine $frame $text }
                }
            }

            if ($Item.Count -gt $height) {
                Add-EpicFrameLine $frame ("     ... {0}-{1} of {2}" -f ($offset + 1), $last, $Item.Count) -Fg 'DarkGray'
            }

            Add-EpicFrameLine $frame
            if ($Single) {
                Add-EpicFrameLine $frame '  up/down move    enter choose    esc cancel' -Fg 'DarkGray'
            }
            else {
                Add-EpicFrameLine $frame '  up/down move    space toggle    a all    n none' -Fg 'DarkGray'
                Add-EpicFrameLine $frame '  enter confirm   esc cancel' -Fg 'DarkGray'
                Add-EpicFrameLine $frame ("  {0} of {1} selected" -f $selected.Count, $Item.Count) -Fg 'Cyan'
            }

            Show-EpicFrame $frame

            $key = [System.Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow'   { if ($cursor -gt 0) { $cursor-- } }
                'DownArrow' { if ($cursor -lt $Item.Count - 1) { $cursor++ } }
                'Home'      { $cursor = 0 }
                'End'       { $cursor = $Item.Count - 1 }
                'PageUp'    { $cursor = [Math]::Max(0, $cursor - $height) }
                'PageDown'  { $cursor = [Math]::Min($Item.Count - 1, $cursor + $height) }
                'Spacebar'  {
                    if (-not $Single) {
                        if ($selected.Contains($cursor)) { [void]$selected.Remove($cursor) }
                        else { [void]$selected.Add($cursor) }
                    }
                }
                'Enter' {
                    if ($Single) { return @($Item[$cursor]) }
                    if ($selected.Count -eq 0) { return @($Item[$cursor]) }
                    return @($selected | Sort-Object | ForEach-Object { $Item[$_] })
                }
                'Escape' { return $null }
                default {
                    $c = [char]::ToLower($key.KeyChar)
                    if (-not $Single -and $c -eq 'a') { 0..($Item.Count - 1) | ForEach-Object { [void]$selected.Add($_) } }
                    elseif (-not $Single -and $c -eq 'n') { $selected.Clear() }
                    elseif ($c -eq 'k') { if ($cursor -gt 0) { $cursor-- } }
                    elseif ($c -eq 'j') { if ($cursor -lt $Item.Count - 1) { $cursor++ } }
                    elseif ($c -eq 'q') { return $null }
                }
            }
        }
    }
    finally { Reset-EpicScreen }
}

function Select-EpicFolder {
    <#
    .SYNOPSIS
        Browse the filesystem and pick a folder.
    .OUTPUTS
        The chosen path, or $null if cancelled.
    #>
    [CmdletBinding()]
    param(
        [string] $StartPath,
        [string] $Title = 'Choose a destination folder'
    )

    if (-not $StartPath -or -not (Test-Path -LiteralPath $StartPath)) {
        $StartPath = (Get-Location).Path
    }
    $current = (Resolve-Path -LiteralPath $StartPath).Path
    $cursor  = 0
    $offset  = 0
    $script:EpicLastFrameHeight = 0

    try {
        while ($true) {
            $dirs  = @()
            $error = $null
            try {
                $dirs = @(Get-ChildItem -LiteralPath $current -Directory -Force -ErrorAction Stop |
                          Where-Object { $_.Name -ne '$RECYCLE.BIN' -and $_.Name -ne 'System Volume Information' } |
                          Sort-Object Name)
            }
            catch { $error = "cannot read this folder" }

            $free = Get-EpicFreeSpace -Path $current

            $height = Get-EpicViewportHeight
            if ($cursor -ge $dirs.Count) { $cursor = [Math]::Max(0, $dirs.Count - 1) }
            if ($cursor -lt $offset) { $offset = $cursor }
            if ($cursor -ge $offset + $height) { $offset = $cursor - $height + 1 }

            $frame = New-EpicFrame
            Add-EpicFrameHeader $frame ("{0} {1}" -f (Get-EpicIcon Folder), $Title) `
                                ("{0} free on this drive" -f (Format-EpicSize $free)) 'Cyan'
            Add-EpicFrameLine $frame ("  $current") -Fg 'Yellow'
            Add-EpicFrameLine $frame

            if ($error) {
                Add-EpicFrameLine $frame "    $error" -Fg 'Red'
            }
            elseif ($dirs.Count -eq 0) {
                Add-EpicFrameLine $frame '    (no subfolders)' -Fg 'DarkGray'
            }
            else {
                $last = [Math]::Min($offset + $height, $dirs.Count)
                for ($i = $offset; $i -lt $last; $i++) {
                    if ($i -eq $cursor) {
                        Add-EpicFrameLine $frame ("  > {0}" -f $dirs[$i].Name) -Fg 'Black' -Bg 'Gray'
                    }
                    else {
                        Add-EpicFrameLine $frame ("    {0}" -f $dirs[$i].Name)
                    }
                }
                if ($dirs.Count -gt $height) {
                    Add-EpicFrameLine $frame ("    ... {0}-{1} of {2}" -f ($offset + 1), $last, $dirs.Count) -Fg 'DarkGray'
                }
            }

            Add-EpicFrameLine $frame
            Add-EpicFrameLine $frame '  enter open    backspace up    d drive    n new folder' -Fg 'DarkGray'
            Add-EpicFrameLine $frame '  s select this folder          esc cancel' -Fg 'DarkGray'

            Show-EpicFrame $frame

            $key = [System.Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow'   { if ($cursor -gt 0) { $cursor-- } }
                'DownArrow' { if ($cursor -lt $dirs.Count - 1) { $cursor++ } }
                'Home'      { $cursor = 0 }
                'End'       { $cursor = [Math]::Max(0, $dirs.Count - 1) }
                'PageUp'    { $cursor = [Math]::Max(0, $cursor - $height) }
                'PageDown'  { $cursor = [Math]::Min([Math]::Max(0, $dirs.Count - 1), $cursor + $height) }
                'Enter'      { if ($dirs.Count -gt 0) { $current = $dirs[$cursor].FullName; $cursor = 0; $offset = 0 } }
                'RightArrow' { if ($dirs.Count -gt 0) { $current = $dirs[$cursor].FullName; $cursor = 0; $offset = 0 } }
                'Backspace' {
                    $parent = Split-Path -Path $current -Parent
                    if ($parent) { $current = $parent; $cursor = 0; $offset = 0 }
                }
                'LeftArrow' {
                    $parent = Split-Path -Path $current -Parent
                    if ($parent) { $current = $parent; $cursor = 0; $offset = 0 }
                }
                'Escape' { return $null }
                default {
                    $c = [char]::ToLower($key.KeyChar)
                    if ($c -eq 's') { return $current }
                    elseif ($c -eq 'q') { return $null }
                    elseif ($c -eq 'k') { if ($cursor -gt 0) { $cursor-- } }
                    elseif ($c -eq 'j') { if ($cursor -lt $dirs.Count - 1) { $cursor++ } }
                    elseif ($c -eq 'd') {
                        $drives = @(Get-EpicFixedDrive)
                        $pick = Select-EpicItem -Item $drives -Single `
                                    -Title ("{0} Choose a drive" -f (Get-EpicIcon Drive)) `
                                    -Label { param($d) '{0}   {1} free' -f $d, (Format-EpicSize (Get-EpicFreeSpace -Path $d)) }
                        if ($pick) { $current = $pick[0]; $cursor = 0; $offset = 0 }
                        $script:EpicLastFrameHeight = 0
                    }
                    elseif ($c -eq 'n') {
                        Reset-EpicScreen
                        Write-Host ''
                        Write-Host "  In: $current" -ForegroundColor DarkGray
                        Write-Host '  New folder name: ' -NoNewline -ForegroundColor Cyan
                        $name = Read-Host
                        if ($name) {
                            $newPath = Join-Path $current $name
                            try {
                                if (-not (Test-Path -LiteralPath $newPath)) {
                                    New-Item -ItemType Directory -Path $newPath -Force | Out-Null
                                }
                                $current = $newPath; $cursor = 0; $offset = 0
                            }
                            catch {
                                Write-Host "  Could not create: $($_.Exception.Message)" -ForegroundColor Red
                                Start-Sleep -Seconds 2
                            }
                        }
                        $script:EpicLastFrameHeight = 0
                    }
                }
            }
        }
    }
    finally { Reset-EpicScreen }
}

function Read-EpicConfirm {
    param([string] $Question, [switch] $DefaultYes)

    $hint = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    Write-Host ''
    Write-Host "  $Question $hint " -NoNewline -ForegroundColor Yellow
    $answer = Read-Host
    if (-not $answer) { return [bool]$DefaultYes }
    return ($answer.Trim().ToLower() -in @('y', 'yes'))
}

function Show-EpicPause {
    Write-Host ''
    Write-Host '  Press any key to continue...' -ForegroundColor DarkGray
    [void][System.Console]::ReadKey($true)
}

# -------------------------------------------------------------- about page --

function Show-EpicAbout {
    <#  Credits, links and licence. #>
    [CmdletBinding()]
    param()

    $version = '1.1.0'
    try {
        $m = Get-Module EpicLibraryToolExplode
        if ($m -and $m.Version) { $version = $m.Version.ToString() }
    }
    catch { }

    Reset-EpicScreen
    Write-Host ''
    Write-Host ('  {0} EpicLibraryToolExplode  v{1}' -f (Get-EpicIcon About), $version) -ForegroundColor White
    Write-Host '  ==============================================================' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  Move Epic Games Launcher installs between drives, and repair a' -ForegroundColor Gray
    Write-Host '  library that a half-finished move left broken.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '  Author' -ForegroundColor Cyan
    Write-Host '    badjuice' -ForegroundColor White
    Write-Host '    https://github.com/badjuice/EpicLibraryToolExplode' -ForegroundColor Blue
    Write-Host ''
    Write-Host '  Built with' -ForegroundColor Cyan
    Write-Host '    Claude Code (Anthropic)' -ForegroundColor White
    Write-Host '    https://claude.com/claude-code' -ForegroundColor Blue
    Write-Host ''
    Write-Host '  Licence' -ForegroundColor Cyan
    Write-Host '    GNU General Public License v2.0' -ForegroundColor White
    Write-Host '    This program comes with ABSOLUTELY NO WARRANTY. It is free' -ForegroundColor DarkGray
    Write-Host '    software, and you are welcome to redistribute it under the' -ForegroundColor DarkGray
    Write-Host '    conditions of the GPL-2.0. See the LICENSE file.' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  Why AI was used' -ForegroundColor Cyan
    Write-Host '    Many ideas, little time. I know what I want these tools to do' -ForegroundColor Gray
    Write-Host '    and how they should behave; what I lack is the hours to hand-' -ForegroundColor Gray
    Write-Host '    write every line. Claude Code let me go from a problem I hit' -ForegroundColor Gray
    Write-Host '    on my own machine to something reusable in one sitting, with' -ForegroundColor Gray
    Write-Host '    the design decisions still mine. The tests are real, the tool' -ForegroundColor Gray
    Write-Host '    was verified against a live Epic library, and the reasoning' -ForegroundColor Gray
    Write-Host '    behind each choice is written down in the README.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '  Prior art' -ForegroundColor Cyan
    Write-Host '    Supernova1114/Epic-Games-Library-Relinker' -ForegroundColor DarkGray
    Write-Host '    MinshuG/MoveEpicGamesGames' -ForegroundColor DarkGray
    Write-Host ''

    Show-EpicPause
}

# ------------------------------------------------------------------- menus --

function Show-EpicMenu {
    <#
    .SYNOPSIS
        Interactive entry point for the whole toolkit.
    #>
    [CmdletBinding()]
    param([PSCustomObject] $Context)

    if (-not $Context) { $Context = New-EpicContext }

    if (-not (Test-EpicInteractive)) {
        throw 'This needs a real console host (ReadKey is unavailable here). Run it from a normal PowerShell window.'
    }

    try {
        while ($true) {
            $journal = Get-EpicJournal -Context $Context
            $running = @(Get-EpicLauncherProcess)

            $options = @(
                [PSCustomObject]@{ Key = 'health';  Icon = (Get-EpicIcon Health); Text = 'Health check';             Hint = 'scan the library and report' }
                [PSCustomObject]@{ Key = 'list';    Icon = (Get-EpicIcon List);   Text = 'Installed games';          Hint = 'list everything, by drive' }
                [PSCustomObject]@{ Key = 'move';    Icon = (Get-EpicIcon Move);   Text = 'Move games';               Hint = 'relocate to another drive' }
                [PSCustomObject]@{ Key = 'repair';  Icon = (Get-EpicIcon Repair); Text = 'Repair records';           Hint = 'refind games moved by hand' }
                [PSCustomObject]@{ Key = 'orphan';  Icon = (Get-EpicIcon Orphan); Text = 'Adopt an orphan';          Hint = 're-register a lost install' }
                [PSCustomObject]@{ Key = 'clean';   Icon = (Get-EpicIcon Clean);  Text = 'Clean up';                 Hint = 'delete stubs and orphans' }
                [PSCustomObject]@{ Key = 'default'; Icon = (Get-EpicIcon Folder); Text = 'Default install location'; Hint = 'where new installs go' }
                [PSCustomObject]@{ Key = 'about';   Icon = (Get-EpicIcon About);  Text = 'About and credits';        Hint = 'links, licence, why AI' }
                [PSCustomObject]@{ Key = 'quit';    Icon = (Get-EpicIcon Quit);   Text = 'Quit';                     Hint = '' }
            )
            if ($journal) {
                $options = @([PSCustomObject]@{
                    Key = 'resume'; Icon = (Get-EpicIcon Resume); Text = 'RESUME interrupted operation'; Hint = 'finish what was started'
                }) + $options
            }

            $sub = 'Epic library toolkit'
            $subColour = 'DarkGray'
            if ($running.Count -gt 0) {
                $sub = ('{0} the launcher is RUNNING -- fully exit it before making changes' -f (Get-EpicIcon Warn))
                $subColour = 'Yellow'
            }

            $label = {
                param($o)
                '{0}  {1,-30} {2}' -f $o.Icon, $o.Text, $o.Hint
            }
            $colour = {
                param($o)
                switch ($o.Key) {
                    'resume' { 'Red' }
                    'quit'   { 'DarkGray' }
                    'about'  { 'DarkCyan' }
                    default  { $null }
                }
            }

            $pick = Select-EpicItem -Item $options -Label $label -Colour $colour -Single `
                                    -Title 'EpicLibraryToolExplode' -Subtitle $sub -SubtitleColour $subColour
            if (-not $pick) { return }

            switch ($pick[0].Key) {
                'quit'    { return }
                'health'  { Invoke-EpicMenuHealth  -Context $Context }
                'list'    { Invoke-EpicMenuList    -Context $Context }
                'move'    { Invoke-EpicMenuMove    -Context $Context }
                'repair'  { Invoke-EpicMenuRepair  -Context $Context }
                'orphan'  { Invoke-EpicMenuOrphan  -Context $Context }
                'clean'   { Invoke-EpicMenuClean   -Context $Context }
                'default' { Invoke-EpicMenuDefault -Context $Context }
                'about'   { Show-EpicAbout }
                'resume'  {
                    Write-EpicHeader -Title ('{0} Resume interrupted operation' -f (Get-EpicIcon Resume))
                    try { Resume-EpicMove -Context $Context -Confirm:$false | Format-Table -AutoSize | Out-Host }
                    catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Red }
                    Show-EpicPause
                }
            }
        }
    }
    finally {
        try { [System.Console]::CursorVisible = $true } catch { }
    }
}

function Invoke-EpicMenuList {
    param([PSCustomObject] $Context)

    Write-EpicHeader -Title ('{0} Installed games' -f (Get-EpicIcon List)) -Subtitle 'measuring folders...'
    Show-EpicGameList -Context $Context
    Show-EpicPause
}

function Invoke-EpicMenuHealth {
    param([PSCustomObject] $Context)

    Write-EpicHeader -Title ('{0} Health check' -f (Get-EpicIcon Health))
    $deep = Read-EpicConfirm -Question 'Search all drives for misplaced game files? (slower)' -DefaultYes
    Write-Host ''
    Write-Host '  Working...' -ForegroundColor DarkGray

    $report = Test-EpicLibrary -Context $Context -Deep:$deep
    Reset-EpicScreen
    $report | Format-EpicReport
    Show-EpicPause
}

function Invoke-EpicMenuMove {
    param([PSCustomObject] $Context)

    $games = @(Get-EpicGame -Context $Context | Where-Object { $_.Status -eq 'Ok' } | Sort-Object DisplayName)
    if ($games.Count -eq 0) {
        Write-EpicHeader -Title ('{0} Move games' -f (Get-EpicIcon Move)) -Subtitle 'No healthy installs found.'
        Show-EpicPause
        return
    }

    $sizes = @{}
    foreach ($g in $games) { $sizes[$g.ManifestFile] = Get-EpicFolderSize -Path $g.InstallLocation }

    $label = {
        param($g)
        $n = $g.DisplayName
        if ($n.Length -gt 38) { $n = $n.Substring(0, 35) + '...' }
        '{0,-38} {1,10}   {2}' -f $n, (Format-EpicSize $sizes[$g.ManifestFile]), $g.InstallLocation
    }

    $picked = Select-EpicItem -Item $games -Label $label `
                              -Title ('{0} Move games' -f (Get-EpicIcon Move)) `
                              -Subtitle 'space to tick what to move, enter to continue'
    if (-not $picked) { return }

    $dest = Select-EpicFolder -Title 'Where should they go?' `
                              -StartPath (Split-Path -Path $picked[0].InstallLocation -Parent)
    if (-not $dest) { return }

    $plan = Test-EpicMovePlan -Game $picked -Destination $dest

    Write-EpicHeader -Title ('{0} Confirm move' -f (Get-EpicIcon Move)) -Subtitle "destination: $dest"
    foreach ($i in $plan.Items) {
        Write-Host ('  {0,-40} ' -f $i.Game.DisplayName) -ForegroundColor White -NoNewline
        Write-Host ('{0,10}' -f (Format-EpicSize $i.SizeBytes)) -ForegroundColor Cyan
        Write-Host ('     from  {0}' -f $i.From) -ForegroundColor DarkGray
        Write-Host ('     to    {0}' -f $i.To) -ForegroundColor Green
    }
    Write-Host ''
    Write-Host ('  total {0}' -f (Format-EpicSize $plan.TotalBytes)) -ForegroundColor Cyan -NoNewline
    Write-Host ('     free at destination {0}' -f (Format-EpicSize $plan.FreeBytes)) -ForegroundColor DarkGray

    if ($plan.Problems.Count -gt 0) {
        Write-Host ''
        Write-Host ('  {0} Cannot proceed:' -f (Get-EpicIcon Bad)) -ForegroundColor Red
        foreach ($p in $plan.Problems) { Write-Host "    - $p" -ForegroundColor Red }
        Show-EpicPause
        return
    }

    if (-not (Read-EpicConfirm -Question 'Move them now?')) { return }

    Write-Host ''
    try {
        Move-EpicGame -Game $picked -Destination $dest -Context $Context -Confirm:$false |
            ForEach-Object { Write-Host ('  {0} moved  {1}' -f (Get-EpicIcon Ok), $_.DisplayName) -ForegroundColor Green }
        Write-Host ''
        Write-Host '  Done. Start the launcher and check each title shows LAUNCH.' -ForegroundColor Green
    }
    catch {
        Write-Host ''
        Write-Host ('  {0} Failed: {1}' -f (Get-EpicIcon Bad), $_.Exception.Message) -ForegroundColor Red
        Write-Host '  The journal was kept -- choose RESUME from the menu to finish.' -ForegroundColor Yellow
    }
    Show-EpicPause
}

function Invoke-EpicMenuRepair {
    param([PSCustomObject] $Context)

    Write-EpicHeader -Title ('{0} Repair records' -f (Get-EpicIcon Repair)) -Subtitle 'searching drives for misplaced game files...'
    $report = Test-EpicLibrary -Context $Context -Deep

    if ($report.HalfMoved.Count -eq 0) {
        Write-Host ('  {0} Nothing to repair.' -f (Get-EpicIcon Ok)) -ForegroundColor Green
        if ($report.Broken.Count -gt 0) {
            Write-Host ''
            Write-Host ('  {0} broken entr(ies), but no files were found for them:' -f $report.Broken.Count) -ForegroundColor Yellow
            foreach ($b in $report.Broken) { Write-Host "    $($b.DisplayName)" -ForegroundColor DarkGray }
        }
        Show-EpicPause
        return
    }

    Write-Host ('  {0} Found:' -f (Get-EpicIcon Repair)) -ForegroundColor Cyan
    foreach ($h in $report.HalfMoved) {
        Write-Host "    $($h.DisplayName)" -ForegroundColor White
        Write-Host '      recorded : ' -ForegroundColor DarkGray -NoNewline
        Write-Host $h.RecordedAt -ForegroundColor Red
        Write-Host '      actual   : ' -ForegroundColor DarkGray -NoNewline
        Write-Host $h.FoundAt -ForegroundColor Green
    }

    if (-not (Read-EpicConfirm -Question 'Repoint the records to the actual locations?' -DefaultYes)) { return }

    try {
        Repair-EpicLibrary -Context $Context -Report $report -Confirm:$false |
            ForEach-Object { Write-Host ('  {0} repaired  {1}' -f (Get-EpicIcon Ok), $_.DisplayName) -ForegroundColor Green }
    }
    catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Red }
    Show-EpicPause
}

function Invoke-EpicMenuOrphan {
    param([PSCustomObject] $Context)

    $orphans = @(Get-EpicUntracked -Context $Context | Where-Object { $_.Kind -eq 'Orphan' })
    if ($orphans.Count -eq 0) {
        Write-EpicHeader -Title ('{0} Adopt an orphan' -f (Get-EpicIcon Orphan)) -Subtitle 'No orphaned installs found.'
        Show-EpicPause
        return
    }

    $label = {
        param($o)
        '{0,-30} {1,10}   {2}' -f $o.Name, (Format-EpicSize $o.SizeBytes), $o.Path
    }
    $pick = Select-EpicItem -Item $orphans -Label $label -Single `
                            -Title ('{0} Adopt an orphan' -f (Get-EpicIcon Orphan)) `
                            -Subtitle 'games with files but no launcher record'
    if (-not $pick) { return }

    $move = Read-EpicConfirm -Question 'Move it to a different library folder first?'
    $dest = $null
    if ($move) {
        $dest = Select-EpicFolder -Title 'Move the orphan where?' -StartPath (Split-Path -Path $pick[0].Path -Parent)
        if (-not $dest) { return }
    }

    Reset-EpicScreen
    try {
        if ($dest) { $null = Add-EpicOrphan -Orphan $pick[0] -Destination $dest -Context $Context -Confirm:$false }
        else       { $null = Add-EpicOrphan -Orphan $pick[0] -Context $Context -Confirm:$false }
    }
    catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Red }
    Show-EpicPause
}

function Invoke-EpicMenuClean {
    param([PSCustomObject] $Context)

    $untracked = @(Get-EpicUntracked -Context $Context | Sort-Object Kind, Name)
    if ($untracked.Count -eq 0) {
        Write-EpicHeader -Title ('{0} Clean up' -f (Get-EpicIcon Clean)) -Subtitle 'Nothing untracked found.'
        Show-EpicPause
        return
    }

    $label = {
        param($u)
        $icon = switch ($u.Kind) {
            'Installing' { Get-EpicIcon Down }
            'Orphan'     { Get-EpicIcon Ghost }
            default      { Get-EpicIcon Trash }
        }
        '{0} {1,-10} {2,-28} {3,10}   {4}' -f $icon, $u.Kind, $u.Name, (Format-EpicSize $u.SizeBytes), $u.Path
    }
    $colour = {
        param($u)
        switch ($u.Kind) {
            'Installing' { 'Cyan' }
            'Orphan'     { 'Yellow' }
            default      { 'DarkGray' }
        }
    }

    $picked = Select-EpicItem -Item $untracked -Label $label -Colour $colour `
                              -Title ('{0} Clean up' -f (Get-EpicIcon Clean)) `
                              -Subtitle 'stub = .egstore only    orphan = real files, no record    installing = LEAVE ALONE'
    if (-not $picked) { return }

    $total = ($picked | Measure-Object -Property SizeBytes -Sum).Sum
    Write-EpicHeader -Title ('{0} Confirm deletion' -f (Get-EpicIcon Clean)) `
                     -Subtitle ("{0} item(s), {1}" -f $picked.Count, (Format-EpicSize $total))
    foreach ($p in $picked) {
        $c = if ($p.Kind -eq 'Installing') { 'Red' } else { 'Gray' }
        Write-Host ('  {0,-10} {1}' -f $p.Kind, $p.Path) -ForegroundColor $c
        if ($p.Kind -eq 'Installing') {
            Write-Host ('    {0} staging chunks present -- this looks like an active download' -f (Get-EpicIcon Warn)) -ForegroundColor Red
        }
    }

    $permanent = Read-EpicConfirm -Question 'Delete permanently? (No = send to Recycle Bin)'
    if (-not (Read-EpicConfirm -Question 'Proceed?')) { return }

    try {
        $picked | Remove-EpicUntracked -Context $Context -Permanent:$permanent -Confirm:$false |
            ForEach-Object { Write-Host ('  {0} removed  {1}' -f (Get-EpicIcon Ok), $_.Path) -ForegroundColor Green }
    }
    catch { Write-Host ('  {0} {1}' -f (Get-EpicIcon Bad), $_.Exception.Message) -ForegroundColor Red }
    Show-EpicPause
}

function Invoke-EpicMenuDefault {
    param([PSCustomObject] $Context)

    $current = Get-EpicDefaultInstallLocation -Context $Context
    $sub = if ($current) { "currently: $current" } else { 'not currently set' }

    Write-EpicHeader -Title ('{0} Default install location' -f (Get-EpicIcon Folder)) -Subtitle $sub
    Write-Host '  This is the folder the launcher offers for new installs.' -ForegroundColor DarkGray
    Show-EpicPause

    $dest = Select-EpicFolder -Title 'Default folder for new installs'
    if (-not $dest) { return }

    try {
        $result = Set-EpicDefaultInstallLocation -Path $dest -Context $Context -Confirm:$false
        Write-Host ''
        Write-Host ('  {0} Wrote: {1}' -f (Get-EpicIcon Ok), $result.Written) -ForegroundColor Green
        Write-Host ''
        Write-Host '  Verify in the launcher: click Install on any title and check the' -ForegroundColor DarkGray
        Write-Host '  folder it opens on. That is the behaviour, not just the file.' -ForegroundColor DarkGray
    }
    catch { Write-Host ('  {0} {1}' -f (Get-EpicIcon Bad), $_.Exception.Message) -ForegroundColor Red }
    Show-EpicPause
}
