<#
    Maintenance.ps1 -- repair, cleanup, orphan handling, launcher default.
#>

function Repair-EpicLibrary {
    <#
    .SYNOPSIS
        Repoint records for games whose files were moved out from under them.
    .DESCRIPTION
        Runs a deep scan, then for every entry whose files were located by
        InstallationGuid, rewrites the records to the folder that actually
        holds them. This is the fix for an interrupted move whose journal was
        lost or never existed -- including moves made by hand or by another
        tool.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [PSCustomObject] $Context,
        [PSCustomObject] $Report,
        [switch]         $Force
    )

    if (-not $Context) { $Context = New-EpicContext }
    Assert-EpicLauncherClosed -Force:$Force

    if (-not $Report) {
        Write-Verbose 'Scanning drives for relocated game folders...'
        $Report = Test-EpicLibrary -Context $Context -Deep
    }

    if ($Report.HalfMoved.Count -eq 0) {
        Write-Host 'Nothing to repair.' -ForegroundColor Green
        return
    }

    foreach ($h in $Report.HalfMoved) {
        $what = "$($h.DisplayName): $($h.RecordedAt) -> $($h.FoundAt)"
        if (-not $PSCmdlet.ShouldProcess($what, 'Repoint records')) { continue }

        $touched = Set-EpicGameLocation -Context $Context -ManifestFile $h.Game.ManifestFile `
                                        -OldLocation $h.RecordedAt -NewLocation $h.FoundAt

        [PSCustomObject]@{
            PSTypeName  = 'Epic.RepairResult'
            DisplayName = $h.DisplayName
            From        = $h.RecordedAt
            To          = $h.FoundAt
            Records     = $touched
        }
    }
}

function Remove-EpicUntracked {
    <#
    .SYNOPSIS
        Delete stub or orphan folders the launcher does not track.
    .DESCRIPTION
        Re-derives the tracked set at call time and refuses outright if any
        target turns out to be tracked -- it will not delete a live install
        because a caller passed the wrong thing.

        Also refuses anything classified Installing (an .egstore\bps staging
        folder is present, so Epic is mid-download), and warns about folders
        written to within the last day. -Force overrides both.

        Defaults to the Recycle Bin. Pass -Permanent when reclaiming space on
        the same volume as the bin, where recycling frees nothing.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, ValueFromPipeline)][PSCustomObject[]] $Untracked,
        [PSCustomObject] $Context,
        [switch]         $Permanent,
        [switch]         $Force
    )

    begin {
        if (-not $Context) { $Context = New-EpicContext }

        $tracked = @{}
        foreach ($g in Get-EpicGame -Context $Context) {
            if ($g.InstallLocation) { $tracked[$g.InstallLocation.TrimEnd('\').ToLowerInvariant()] = $g.DisplayName }
        }

        if (-not $Permanent) { Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue }
        $collected = @()
    }

    process { $collected += $Untracked }

    end {
        foreach ($u in $collected) {
            $key = $u.Path.TrimEnd('\').ToLowerInvariant()
            if ($tracked.ContainsKey($key)) {
                throw "REFUSING: '$($u.Path)' is a tracked install ($($tracked[$key])). Nothing was deleted."
            }
            if (-not $Force -and $u.PSObject.Properties.Name -contains 'Kind' -and $u.Kind -eq 'Installing') {
                throw "REFUSING: '$($u.Path)' has an .egstore\bps staging folder -- Epic is mid-download there. Nothing was deleted. Use -Force only if you are certain the download is abandoned."
            }
            if (-not $Force -and $u.PSObject.Properties.Name -contains 'LastWrite' -and $u.LastWrite -and
                $u.LastWrite -gt (Get-Date).AddDays(-1)) {
                Write-Warning "'$($u.Name)' was written to $($u.LastWrite) -- less than a day ago. Check it is not an active download."
            }
        }

        foreach ($u in $collected) {
            if (-not (Test-Path -LiteralPath $u.Path)) { continue }

            $what = "$($u.Path) ($($u.Kind), $(Format-EpicSize $u.SizeBytes))"
            $how  = if ($Permanent) { 'Delete permanently' } else { 'Send to Recycle Bin' }
            if (-not $PSCmdlet.ShouldProcess($what, $how)) { continue }

            if ($Permanent) {
                Remove-Item -LiteralPath $u.Path -Recurse -Force
            }
            else {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
                    $u.Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
            }

            [PSCustomObject]@{
                PSTypeName = 'Epic.RemoveResult'
                Name       = $u.Name
                Path       = $u.Path
                Kind       = $u.Kind
                SizeBytes  = $u.SizeBytes
                Permanent  = [bool]$Permanent
            }
        }
    }
}

function Add-EpicOrphan {
    <#
    .SYNOPSIS
        Stage an orphaned game folder and print the adoption procedure.
    .DESCRIPTION
        Deliberately not automatic. Synthesising a .item manifest would need
        LaunchExecutable and AppVersionString, which live only inside
        .egstore\<guid>.manifest -- Epic's binary chunked format (magic
        0x44BEC00C), not JSON. Reconstructing that to hand the launcher a
        fabricated record is a poor trade against a three-click UI flow that
        Epic supports directly.

        So: optionally move the folder to the library root you want it in, then
        follow the printed steps. The launcher finds the existing files and
        verifies instead of downloading.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, ValueFromPipeline)][PSCustomObject] $Orphan,
        [string]         $Destination,
        [PSCustomObject] $Context
    )

    process {
        if (-not $Context) { $Context = New-EpicContext }

        $finalPath = $Orphan.Path
        if ($Destination) {
            $target = Join-Path $Destination $Orphan.Name
            if (Test-Path -LiteralPath $target) {
                throw "Destination already exists: $target"
            }
            if ($PSCmdlet.ShouldProcess("$($Orphan.Path) -> $target", 'Move orphan')) {
                if (-not (Test-Path -LiteralPath $Destination)) {
                    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
                }
                Invoke-EpicRobocopy -Source $Orphan.Path -Destination $target | Out-Null
                $finalPath = $target
            }
        }

        $parent = Split-Path -Path $finalPath -Parent

        Write-Host ''
        Write-Host "  Adopt '$($Orphan.Name)' back into the launcher" -ForegroundColor Cyan
        Write-Host '  ---------------------------------------------' -ForegroundColor DarkGray
        Write-Host "  Files are at: $finalPath" -ForegroundColor White
        Write-Host ''
        Write-Host '   1. Open the Epic Games Launcher.'
        Write-Host "   2. Find the title in your library and click Install."
        Write-Host "   3. Set the install location to: $parent" -ForegroundColor Yellow
        Write-Host "      (Epic appends the folder name '$($Orphan.Name)' itself.)"
        Write-Host '   4. Start the install, then pause it immediately.'
        Write-Host '   5. Fully exit the launcher (tray icon -> Exit).'
        Write-Host '   6. Reopen and resume. It finds the existing files and verifies'
        Write-Host '      instead of downloading.'
        Write-Host ''

        [PSCustomObject]@{
            PSTypeName      = 'Epic.AdoptionPlan'
            Name            = $Orphan.Name
            Path            = $finalPath
            InstallRoot     = $parent
            SizeBytes       = $Orphan.SizeBytes
        }
    }
}

function Get-EpicDefaultInstallLocation {
    [CmdletBinding()]
    param([PSCustomObject] $Context)

    if (-not $Context) { $Context = New-EpicContext }
    if (-not (Test-Path -LiteralPath $Context.LauncherConfig)) { return $null }

    foreach ($line in (Get-Content -LiteralPath $Context.LauncherConfig)) {
        if ($line -match '^\s*DefaultAppInstallLocation\s*=\s*(.+)$') {
            return $Matches[1].Trim()
        }
    }
    return $null
}

function Set-EpicDefaultInstallLocation {
    <#
    .SYNOPSIS
        Set the folder the launcher offers by default for new installs.
    .DESCRIPTION
        Writes DefaultAppInstallLocation into [Launcher] in the launcher's
        GameUserSettings.ini. Unreal normalises paths to forward slashes, so
        that is the form written.

        The launcher must be fully exited: it rewrites this file on shutdown
        and would overwrite the edit.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string] $Path,
        [PSCustomObject] $Context,
        [switch]         $Force
    )

    if (-not $Context) { $Context = New-EpicContext }
    Assert-EpicLauncherClosed -Force:$Force

    if (-not (Test-Path -LiteralPath $Context.LauncherConfig)) {
        throw "Launcher config not found: $($Context.LauncherConfig)"
    }
    if (-not $PSCmdlet.ShouldProcess($Context.LauncherConfig, "Set default install location to $Path")) {
        return
    }

    $value = 'DefaultAppInstallLocation=' + $Path.TrimEnd('\').Replace('\', '/')
    $text  = Read-EpicText -Path $Context.LauncherConfig

    # Preserve the file's existing line ending style.
    $nl    = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [System.Collections.Generic.List[string]]($text -split "`r`n|`n")

    $existing = $lines.FindIndex({ param($l) $l -match '^\s*DefaultAppInstallLocation\s*=' })
    if ($existing -ge 0) {
        $lines[$existing] = $value
    }
    else {
        $section = $lines.FindIndex({ param($l) $l.Trim() -eq '[Launcher]' })
        if ($section -lt 0) {
            $lines.Insert(0, '[Launcher]')
            $lines.Insert(1, $value)
        }
        else {
            $lines.Insert($section + 1, $value)
        }
    }

    Write-EpicText -Path $Context.LauncherConfig -Text ($lines -join $nl)

    [PSCustomObject]@{
        PSTypeName = 'Epic.DefaultLocation'
        Path       = $Path
        Written    = $value
        ConfigFile = $Context.LauncherConfig
    }
}
