<#
    Doctor.ps1 -- read-only health assessment of the library.

    The interesting case is HalfMoved: the manifest points somewhere that no
    longer exists, but the files are sitting on another drive, identifiable by
    InstallationGuid. That is the state an interrupted move leaves behind, and
    it is silently broken -- the launcher just reports the game as gone.
#>

function Test-EpicLibrary {
    <#
    .SYNOPSIS
        Assess every tracked install plus untracked leftovers. Changes nothing.
    .PARAMETER Deep
        Also search the fixed drives for the files of any broken entry. Slower,
        but this is what identifies a repairable half-moved game.
    .OUTPUTS
        A report object; pipe to Format-EpicReport for a readable rendering.
    #>
    [CmdletBinding()]
    param(
        [PSCustomObject] $Context,
        [switch]         $Deep
    )

    if (-not $Context) { $Context = New-EpicContext }

    $games     = @(Get-EpicGame -Context $Context)
    $untracked = @(Get-EpicUntracked -Context $Context)

    $healthy    = @($games | Where-Object { $_.Status -eq 'Ok' })
    $offline    = @($games | Where-Object { $_.Status -eq 'DriveOffline' })
    $installing = @($games | Where-Object { $_.Status -eq 'Installing' })
    $broken     = @($games | Where-Object { $_.Status -in @('Missing', 'Incomplete', 'Broken') })

    $halfMoved = @()
    if ($Deep -and $broken.Count -gt 0) {
        foreach ($g in $broken) {
            if (-not $g.InstallationGuid) { continue }
            Write-Verbose "Searching for $($g.DisplayName) [$($g.InstallationGuid)]"
            $found = Find-EpicRelocatedFolder -InstallationGuid $g.InstallationGuid -SearchRoot $Context.SearchRoot
            if ($found) {
                $halfMoved += [PSCustomObject]@{
                    PSTypeName  = 'Epic.HalfMoved'
                    DisplayName = $g.DisplayName
                    AppName     = $g.AppName
                    RecordedAt  = $g.InstallLocation
                    FoundAt     = $found
                    Game        = $g
                }
            }
        }
    }

    [PSCustomObject]@{
        PSTypeName     = 'Epic.Report'
        Generated      = Get-Date
        Games          = $games
        Healthy        = $healthy
        Installing     = $installing
        DriveOffline   = $offline
        Broken         = $broken
        HalfMoved      = @($halfMoved)
        Orphans        = @($untracked | Where-Object { $_.Kind -eq 'Orphan' })
        Stubs          = @($untracked | Where-Object { $_.Kind -eq 'Stub' })
        Downloading    = @($untracked | Where-Object { $_.Kind -eq 'Installing' })
        PendingJournal = (Get-EpicJournal -Context $Context)
        DeepScan       = [bool]$Deep
    }
}

function Format-EpicReport {
    <#  Renders a Test-EpicLibrary report for a terminal. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)][PSCustomObject] $Report
    )

    process {
        Write-Host ''
        Write-Host ('  {0} Epic library health' -f (Get-EpicIcon Health)) -ForegroundColor White
        Write-Host '  ---------------------------------------------' -ForegroundColor DarkGray

        $row = '  {0}  {1,-16} {2}'
        Write-Host ($row -f (Get-EpicIcon Ok), 'playable', $Report.Healthy.Count) -ForegroundColor Green

        if ($Report.Installing.Count) {
            Write-Host ($row -f (Get-EpicIcon Down), 'installing', $Report.Installing.Count) -ForegroundColor Cyan
        }
        if ($Report.DriveOffline.Count) {
            Write-Host ($row -f (Get-EpicIcon Sleep), 'drive offline', $Report.DriveOffline.Count) -ForegroundColor DarkYellow
        }
        if ($Report.Broken.Count) {
            Write-Host ($row -f (Get-EpicIcon Bad), 'broken', $Report.Broken.Count) -ForegroundColor Red
        }
        if ($Report.Downloading.Count) {
            Write-Host ($row -f (Get-EpicIcon Down), 'downloading', $Report.Downloading.Count) -ForegroundColor Cyan
        }
        if ($Report.Orphans.Count) {
            Write-Host ($row -f (Get-EpicIcon Ghost), 'orphans', $Report.Orphans.Count) -ForegroundColor Yellow
        }
        if ($Report.Stubs.Count) {
            Write-Host ($row -f (Get-EpicIcon Trash), 'stubs', $Report.Stubs.Count) -ForegroundColor DarkGray
        }

        if ($Report.PendingJournal) {
            Write-Host ''
            Write-Host ('  {0} An interrupted operation is on record.' -f (Get-EpicIcon Warn)) -ForegroundColor Red
            Write-Host ("     started {0}" -f $Report.PendingJournal.Started) -ForegroundColor DarkGray
            Write-Host '     Run with -Resume to finish it.' -ForegroundColor Yellow
        }

        if ($Report.Broken.Count) {
            Write-Host ''
            Write-Host ('  {0} Broken' -f (Get-EpicIcon Bad)) -ForegroundColor Red
            foreach ($g in $Report.Broken) {
                Write-Host ('    {0,-44} ' -f $g.DisplayName) -ForegroundColor White -NoNewline
                Write-Host $g.InstallLocation -ForegroundColor DarkGray
            }
        }

        if ($Report.HalfMoved.Count) {
            Write-Host ''
            Write-Host ('  {0} Repairable -- files found elsewhere (GUID match)' -f (Get-EpicIcon Repair)) -ForegroundColor Cyan
            foreach ($h in $Report.HalfMoved) {
                Write-Host ('    {0}' -f $h.DisplayName) -ForegroundColor White
                Write-Host '      recorded : ' -ForegroundColor DarkGray -NoNewline
                Write-Host $h.RecordedAt -ForegroundColor Red
                Write-Host '      actual   : ' -ForegroundColor DarkGray -NoNewline
                Write-Host $h.FoundAt -ForegroundColor Green
            }
            Write-Host '    Run -Repair to repoint the records.' -ForegroundColor Yellow
        }
        elseif ($Report.Broken.Count -and -not $Report.DeepScan) {
            Write-Host ''
            Write-Host '  Re-run with -Deep to search the drives for these files.' -ForegroundColor DarkGray
        }

        if ($Report.Downloading.Count) {
            Write-Host ''
            Write-Host ('  {0} Downloading -- staging chunks present, leave alone' -f (Get-EpicIcon Down)) -ForegroundColor Cyan
            foreach ($d in $Report.Downloading) {
                Write-Host ('    {0,-30} {1,10}  ' -f $d.Name, (Format-EpicSize $d.SizeBytes)) -ForegroundColor White -NoNewline
                Write-Host $d.Path -ForegroundColor DarkGray
            }
        }

        if ($Report.Orphans.Count) {
            Write-Host ''
            Write-Host ('  {0} Orphans -- real files, no launcher record' -f (Get-EpicIcon Ghost)) -ForegroundColor Yellow
            foreach ($o in $Report.Orphans) {
                Write-Host ('    {0,-30} ' -f $o.Name) -ForegroundColor White -NoNewline
                Write-Host ('{0,10}  ' -f (Format-EpicSize $o.SizeBytes)) -ForegroundColor Yellow -NoNewline
                Write-Host $o.Path -ForegroundColor DarkGray
                if ($o.LastWrite -and $o.LastWrite -gt (Get-Date).AddDays(-1)) {
                    Write-Host ('      {0} written {1} -- may be an active download' -f (Get-EpicIcon Warn), $o.LastWrite) -ForegroundColor Yellow
                }
            }
        }

        if ($Report.Stubs.Count) {
            Write-Host ''
            Write-Host ('  {0} Stubs -- .egstore only, no payload' -f (Get-EpicIcon Trash)) -ForegroundColor DarkGray
            foreach ($s in $Report.Stubs) {
                Write-Host ('    {0,-30} {1}' -f $s.Name, $s.Path) -ForegroundColor DarkGray
            }
        }

        Write-Host ''
    }
}

function Show-EpicGameList {
    <#
    .SYNOPSIS
        Print every tracked install, grouped by drive, with status and size.
    #>
    [CmdletBinding()]
    param(
        [PSCustomObject] $Context,
        [switch]         $NoSize
    )

    if (-not $Context) { $Context = New-EpicContext }

    $games = @(Get-EpicGame -Context $Context | Sort-Object DisplayName)
    if ($games.Count -eq 0) {
        Write-Host ''
        Write-Host '  No installs found.' -ForegroundColor Yellow
        Write-Host ''
        return
    }

    Write-Host ''
    Write-Host ('  {0} Installed games ({1})' -f (Get-EpicIcon List), $games.Count) -ForegroundColor White
    Write-Host '  ---------------------------------------------' -ForegroundColor DarkGray

    $grouped = $games | Group-Object {
        if ($_.InstallLocation) { Split-Path -Path $_.InstallLocation -Qualifier } else { '??' }
    } | Sort-Object Name

    $grandTotal = 0

    foreach ($group in $grouped) {
        $free = Get-EpicFreeSpace -Path ($group.Name + '\')
        Write-Host ''
        Write-Host ('  {0} {1}' -f (Get-EpicIcon Drive), $group.Name) -ForegroundColor Cyan -NoNewline
        if ($null -ne $free) {
            Write-Host ('   {0} free' -f (Format-EpicSize $free)) -ForegroundColor DarkGray
        }
        else { Write-Host '' }

        $driveTotal = 0
        foreach ($g in ($group.Group | Sort-Object DisplayName)) {
            $size = $null
            if (-not $NoSize) {
                $size = Get-EpicFolderSize -Path $g.InstallLocation
                $driveTotal += $size
            }

            $name = $g.DisplayName
            if ($name.Length -gt 44) { $name = $name.Substring(0, 41) + '...' }

            Write-Host ('    {0} ' -f (Get-EpicStatusIcon $g.Status)) -NoNewline
            Write-Host ('{0,-44} ' -f $name) -ForegroundColor White -NoNewline
            if ($NoSize) { Write-Host ('{0,10} ' -f '') -NoNewline }
            else { Write-Host ('{0,10} ' -f (Format-EpicSize $size)) -ForegroundColor DarkGray -NoNewline }
            Write-Host (' {0}' -f $g.Status) -ForegroundColor (Get-EpicStatusColour $g.Status)
        }

        $grandTotal += $driveTotal
        if (-not $NoSize) {
            Write-Host ('       {0,-44} {1,10}' -f '', (Format-EpicSize $driveTotal)) -ForegroundColor DarkGray
        }
    }

    if (-not $NoSize) {
        Write-Host ''
        Write-Host ('  total on disk: {0}' -f (Format-EpicSize $grandTotal)) -ForegroundColor Cyan
    }
    Write-Host ''
}
