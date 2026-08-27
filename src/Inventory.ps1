<#
    Inventory.ps1 -- read Epic's two record stores into objects.

    Epic tracks installs in exactly two places:
      1. <ProgramData>\Epic\EpicGamesLauncher\Data\Manifests\*.item  (one per game)
      2. <ProgramData>\Epic\UnrealEngineLauncher\LauncherInstalled.dat

    The .egstore folder inside each game holds no absolute paths, so relocating
    a game never requires editing anything under the game folder itself.
#>

function Get-EpicGame {
    <#
    .SYNOPSIS
        Every install the launcher currently tracks, with a resolved status.
    .OUTPUTS
        Objects with AppName, DisplayName, InstallLocation, Status and the
        manifest file they came from.
    #>
    [CmdletBinding()]
    param(
        [PSCustomObject] $Context,
        [string[]]       $Name
    )

    if (-not $Context) { $Context = New-EpicContext }
    if (-not (Test-Path -LiteralPath $Context.ManifestRoot)) { return }

    $items = Get-ChildItem -LiteralPath $Context.ManifestRoot -Filter '*.item' -File -ErrorAction SilentlyContinue

    foreach ($item in $items) {
        try {
            $json = Read-EpicText -Path $item.FullName | ConvertFrom-Json
        }
        catch {
            Write-Warning "Unreadable manifest, skipping: $($item.Name)"
            continue
        }

        $install = $json.InstallLocation
        $exe     = if ($json.LaunchExecutable) { Join-Path $install $json.LaunchExecutable } else { $null }

        $status = 'Ok'
        $qualifier = ''
        if ($install) { $qualifier = (Split-Path -Path $install -Qualifier) + '\' }

        if (-not $install) {
            $status = 'Broken'
        }
        elseif ($qualifier -and -not (Test-Path -LiteralPath $qualifier)) {
            $status = 'DriveOffline'
        }
        elseif ($json.PSObject.Properties.Name -contains 'bIsIncompleteInstall' -and $json.bIsIncompleteInstall) {
            # Epic sets this while a download is in flight or paused. Such a
            # game is not broken and must not be treated as one.
            $status = 'Installing'
        }
        elseif (-not (Test-Path -LiteralPath $install)) {
            $status = 'Missing'
        }
        elseif ($exe -and -not (Test-Path -LiteralPath $exe)) {
            $status = 'Incomplete'
        }

        $game = [PSCustomObject]@{
            PSTypeName       = 'Epic.Game'
            AppName          = $json.AppName
            DisplayName      = $json.DisplayName
            InstallLocation  = $install
            LaunchExecutable = $json.LaunchExecutable
            InstallationGuid = $json.InstallationGuid
            InstallSize      = $json.InstallSize
            ManifestFile     = $item.FullName
            FolderName       = if ($install) { Split-Path -Path $install -Leaf } else { $null }
            Status           = $status
        }

        if ($Name) {
            $match = $false
            foreach ($n in $Name) {
                if ($game.DisplayName -like $n -or $game.FolderName -like $n -or $game.AppName -eq $n) {
                    $match = $true
                    break
                }
            }
            if (-not $match) { continue }
        }

        $game
    }
}

function Get-EpicLibraryRoot {
    <#  Distinct parent folders of every tracked install -- i.e. the library
        roots this machine actually uses. #>
    [CmdletBinding()]
    param([PSCustomObject] $Context)

    if (-not $Context) { $Context = New-EpicContext }

    Get-EpicGame -Context $Context |
        Where-Object { $_.InstallLocation } |
        ForEach-Object { Split-Path -Path $_.InstallLocation -Parent } |
        Sort-Object -Unique
}

function Get-EpicUntracked {
    <#
    .SYNOPSIS
        Folders that look like Epic installs but have no manifest.
    .DESCRIPTION
        Two flavours, distinguished because they want different treatment:

          Stub       -- an .egstore and nothing else. Uninstall residue, zero
                        payload, safe to delete.
          Orphan     -- real game files plus an intact .egstore, but the
                        launcher has no record of it. Recoverable via the
                        install-and-pause adoption flow.
          Installing -- an .egstore\bps staging folder is present, meaning Epic
                        is part-way through writing chunks here. Deleting this
                        would destroy an active download, so it is called out
                        separately and the cleanup path refuses it by default.
    #>
    [CmdletBinding()]
    param(
        [PSCustomObject] $Context,
        [string[]]       $LibraryRoot
    )

    if (-not $Context)     { $Context = New-EpicContext }
    if (-not $LibraryRoot) { $LibraryRoot = @(Get-EpicLibraryRoot -Context $Context) }

    $tracked = @{}
    foreach ($g in Get-EpicGame -Context $Context) {
        if ($g.InstallLocation) {
            $tracked[$g.InstallLocation.TrimEnd('\').ToLowerInvariant()] = $true
        }
    }

    foreach ($root in ($LibraryRoot | Sort-Object -Unique)) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }

        $dirs = Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue
        foreach ($dir in $dirs) {
            $key = $dir.FullName.TrimEnd('\').ToLowerInvariant()
            if ($tracked.ContainsKey($key)) { continue }

            $egstore = Join-Path $dir.FullName '.egstore'
            if (-not (Test-Path -LiteralPath $egstore)) { continue }

            $files = @(Get-ChildItem -LiteralPath $dir.FullName -Recurse -File -Force -ErrorAction SilentlyContinue)

            $payload = ($files | Where-Object { $_.FullName -notlike (Join-Path $egstore '*') } |
                        Measure-Object -Property Length -Sum).Sum
            if ($null -eq $payload) { $payload = 0 }

            $lastWrite = $null
            if ($files.Count -gt 0) {
                $lastWrite = ($files | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
            }

            # A bps staging folder means Epic is mid-download here.
            $staging = Test-Path -LiteralPath (Join-Path $egstore 'bps')

            $kind = 'Stub'
            if ($staging)          { $kind = 'Installing' }
            elseif ($payload -gt 0) { $kind = 'Orphan' }

            [PSCustomObject]@{
                PSTypeName = 'Epic.Untracked'
                Name       = $dir.Name
                Path       = $dir.FullName
                SizeBytes  = $payload
                LastWrite  = $lastWrite
                Staging    = $staging
                Kind       = $kind
            }
        }
    }
}

function Find-EpicRelocatedFolder {
    <#
    .SYNOPSIS
        Locate a game's files after they have been moved out from under the
        launcher's records.
    .DESCRIPTION
        Matches on InstallationGuid via .egstore\<guid>.manifest rather than on
        folder name. Name matching would guess; the GUID is the same identifier
        the manifest itself is keyed by, so a hit is definitive.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $InstallationGuid,
        [Parameter(Mandatory)][string[]] $SearchRoot,
        [int] $Depth = 3
    )

    $needle = "$InstallationGuid.manifest"

    foreach ($root in $SearchRoot) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }

        $candidates = Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue |
                      Where-Object { $_.Name -ne '$RECYCLE.BIN' -and $_.Name -ne 'System Volume Information' }

        foreach ($lib in $candidates) {
            $hit = Get-ChildItem -LiteralPath $lib.FullName -Filter $needle -Recurse -Depth $Depth -File -Force -ErrorAction SilentlyContinue |
                   Select-Object -First 1
            if ($hit) {
                # <game>\.egstore\<guid>.manifest -> <game>
                return (Split-Path -Path (Split-Path -Path $hit.FullName -Parent) -Parent)
            }
        }
    }
    return $null
}
