<#
    Move.ps1 -- relocate games, and survive being interrupted.

    The failure this is built around: files move successfully, the manifest
    patch does not, and the library is left silently broken -- payload in the
    new place, records pointing at the old. Nothing on disk says an operation
    was ever in flight, so nothing can tell you to finish it.

    So intent is journalled before anything is touched, and each item's state
    advances (pending -> moved -> patched) as it goes. A crash leaves the
    journal behind; Resume-EpicMove picks it up and completes the work.
#>

function Get-EpicJournal {
    [CmdletBinding()]
    param([PSCustomObject] $Context)

    if (-not $Context) { $Context = New-EpicContext }
    if (-not (Test-Path -LiteralPath $Context.JournalPath)) { return $null }

    try   { return (Read-EpicText -Path $Context.JournalPath | ConvertFrom-Json) }
    catch { Write-Warning "Journal is unreadable: $($Context.JournalPath)"; return $null }
}

function Save-EpicJournal {
    param(
        [Parameter(Mandatory)][PSCustomObject] $Context,
        [Parameter(Mandatory)][PSCustomObject] $Journal
    )
    $dir = Split-Path -Path $Context.JournalPath -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Write-EpicText -Path $Context.JournalPath -Text ($Journal | ConvertTo-Json -Depth 6)
}

function Clear-EpicJournal {
    param([Parameter(Mandatory)][PSCustomObject] $Context)
    if (Test-Path -LiteralPath $Context.JournalPath) {
        Remove-Item -LiteralPath $Context.JournalPath -Force
    }
}

function Invoke-EpicRobocopy {
    <#  /E all subdirectories including empty, /MOVE delete source once copied,
        /DCOPY:DAT preserve directory timestamps.

        Deliberately no /COPYALL: carrying Program Files ACLs onto a data drive
        reproduces permissions that stop games writing next to themselves.
        Letting the destination's own ACLs apply is the correct behaviour. #>
    param(
        [Parameter(Mandatory)][string] $Source,
        [Parameter(Mandatory)][string] $Destination
    )

    $null = & robocopy.exe $Source $Destination /E /MOVE /DCOPY:DAT /R:1 /W:1 /NFL /NDL /NP /NJH /NJS
    $code = $LASTEXITCODE

    # robocopy: 0-7 are success//informational, 8+ are genuine failures.
    if ($code -ge 8) { throw "robocopy failed moving '$Source' to '$Destination' (exit $code)" }
    $code
}

function Set-EpicGameLocation {
    <#  Repoint one game's records from its old prefix to a new one. Patches
        the game's .item and the shared LauncherInstalled.dat. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][PSCustomObject] $Context,
        [Parameter(Mandatory)][string] $ManifestFile,
        [Parameter(Mandatory)][string] $OldLocation,
        [Parameter(Mandatory)][string] $NewLocation
    )

    $changed = @()

    if (Update-EpicPathPrefix -Path $ManifestFile -OldPrefix $OldLocation -NewPrefix $NewLocation) {
        $changed += $ManifestFile
    }
    if ((Test-Path -LiteralPath $Context.InstalledDat) -and
        (Update-EpicPathPrefix -Path $Context.InstalledDat -OldPrefix $OldLocation -NewPrefix $NewLocation)) {
        $changed += $Context.InstalledDat
    }

    $changed
}

function Test-EpicMovePlan {
    <#  Pre-flight. Returns a plan object with any blocking Problems listed;
        callers refuse to proceed when Problems is non-empty. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][PSCustomObject[]] $Game,
        [Parameter(Mandatory)][string] $Destination
    )

    $problems = @()
    $items    = @()
    $total    = 0

    foreach ($g in $Game) {
        $size = Get-EpicFolderSize -Path $g.InstallLocation
        $total += $size
        $target = Join-Path $Destination $g.FolderName

        if (-not (Test-Path -LiteralPath $g.InstallLocation)) {
            $problems += "$($g.DisplayName): source folder is missing ($($g.InstallLocation))"
        }
        if (Test-Path -LiteralPath $target) {
            $problems += "$($g.DisplayName): destination already exists ($target)"
        }
        if ($g.InstallLocation -and
            $g.InstallLocation.TrimEnd('\').ToLowerInvariant() -eq $target.TrimEnd('\').ToLowerInvariant()) {
            $problems += "$($g.DisplayName): already lives there"
        }

        $items += [PSCustomObject]@{
            Game      = $g
            From      = $g.InstallLocation
            To        = $target
            SizeBytes = $size
        }
    }

    $free = Get-EpicFreeSpace -Path $Destination
    # 1 GB headroom so a move never fills the target drive completely.
    if ($null -ne $free -and $free -lt ($total + 1GB)) {
        $problems += ("not enough space on {0}: need {1}, have {2}" -f `
            (Split-Path -Path $Destination -Qualifier), (Format-EpicSize ($total + 1GB)), (Format-EpicSize $free))
    }

    [PSCustomObject]@{
        PSTypeName  = 'Epic.MovePlan'
        Destination = $Destination
        Items       = $items
        TotalBytes  = $total
        FreeBytes   = $free
        Problems    = $problems
    }
}

function Move-EpicGame {
    <#
    .SYNOPSIS
        Move one or more tracked games to another folder and repoint Epic's
        records at the new location.
    .EXAMPLE
        Move-EpicGame -Name 'GRIME','DOOM 64' -Destination 'I:\EpicGamesLibrary'
    .EXAMPLE
        Get-EpicGame | Where-Object { $_.InstallLocation -like 'C:*' } |
            Move-EpicGame -Destination 'I:\EpicGamesLibrary'
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(ValueFromPipeline)][PSCustomObject[]] $Game,
        [string[]]       $Name,
        [Parameter(Mandatory)][string] $Destination,
        [PSCustomObject] $Context,
        [switch]         $Force
    )

    begin {
        if (-not $Context) { $Context = New-EpicContext }
        $collected = @()
    }

    process {
        if ($Game) { $collected += $Game }
    }

    end {
        if ($Name) { $collected += @(Get-EpicGame -Context $Context -Name $Name) }
        if (-not $collected -or $collected.Count -eq 0) { throw 'No games selected.' }

        Assert-EpicLauncherClosed -Force:$Force

        $existing = Get-EpicJournal -Context $Context
        if ($existing) {
            throw 'An interrupted operation is already on record. Run Resume-EpicMove (or Clear-EpicJournal to discard) first.'
        }

        if (-not (Test-Path -LiteralPath $Destination)) {
            if ($PSCmdlet.ShouldProcess($Destination, 'Create destination folder')) {
                New-Item -ItemType Directory -Path $Destination -Force | Out-Null
            }
        }

        $plan = Test-EpicMovePlan -Game $collected -Destination $Destination
        if ($plan.Problems.Count -gt 0) {
            foreach ($p in $plan.Problems) { Write-Error $p }
            throw "Pre-flight failed with $($plan.Problems.Count) problem(s); nothing was moved."
        }

        $journal = [PSCustomObject]@{
            Operation = 'Move'
            Started   = (Get-Date).ToString('o')
            Items     = @($plan.Items | ForEach-Object {
                [PSCustomObject]@{
                    AppName      = $_.Game.AppName
                    DisplayName  = $_.Game.DisplayName
                    ManifestFile = $_.Game.ManifestFile
                    From         = $_.From
                    To           = $_.To
                    State        = 'pending'
                }
            })
        }

        $target = "$($plan.Items.Count) game(s), $(Format-EpicSize $plan.TotalBytes)"
        if (-not $PSCmdlet.ShouldProcess($target, "Move to $Destination")) { return }

        Save-EpicJournal -Context $Context -Journal $journal

        foreach ($entry in $journal.Items) {
            Write-Verbose "Moving $($entry.DisplayName)"
            Invoke-EpicRobocopy -Source $entry.From -Destination $entry.To | Out-Null
            $entry.State = 'moved'
            Save-EpicJournal -Context $Context -Journal $journal

            $touched = Set-EpicGameLocation -Context $Context -ManifestFile $entry.ManifestFile `
                                            -OldLocation $entry.From -NewLocation $entry.To
            if (-not $touched -or $touched.Count -eq 0) {
                Write-Warning "$($entry.DisplayName): files moved but no record was updated. Journal retained."
            }
            $entry.State = 'patched'
            Save-EpicJournal -Context $Context -Journal $journal

            [PSCustomObject]@{
                PSTypeName  = 'Epic.MoveResult'
                DisplayName = $entry.DisplayName
                From        = $entry.From
                To          = $entry.To
                Records     = $touched
            }
        }

        Clear-EpicJournal -Context $Context
    }
}

function Resume-EpicMove {
    <#
    .SYNOPSIS
        Finish a move that was interrupted, using the journal it left behind.
    .DESCRIPTION
        Items already 'patched' are skipped. Items at 'moved' get their records
        repointed. Items still 'pending' are moved and then patched.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSCustomObject] $Context,
        [switch]         $Force
    )

    if (-not $Context) { $Context = New-EpicContext }

    $journal = Get-EpicJournal -Context $Context
    if (-not $journal) { Write-Host 'Nothing to resume.' -ForegroundColor Green; return }

    Assert-EpicLauncherClosed -Force:$Force

    if (-not $PSCmdlet.ShouldProcess("$($journal.Items.Count) item(s) from $($journal.Started)", 'Resume interrupted move')) {
        return
    }

    foreach ($entry in $journal.Items) {
        if ($entry.State -eq 'patched') { continue }

        if ($entry.State -eq 'pending') {
            if (Test-Path -LiteralPath $entry.From) {
                Invoke-EpicRobocopy -Source $entry.From -Destination $entry.To | Out-Null
            }
            $entry.State = 'moved'
            Save-EpicJournal -Context $Context -Journal $journal
        }

        $touched = Set-EpicGameLocation -Context $Context -ManifestFile $entry.ManifestFile `
                                        -OldLocation $entry.From -NewLocation $entry.To
        $entry.State = 'patched'
        Save-EpicJournal -Context $Context -Journal $journal

        [PSCustomObject]@{
            PSTypeName  = 'Epic.MoveResult'
            DisplayName = $entry.DisplayName
            From        = $entry.From
            To          = $entry.To
            Records     = $touched
        }
    }

    Clear-EpicJournal -Context $Context
}
