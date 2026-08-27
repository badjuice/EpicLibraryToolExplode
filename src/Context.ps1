<#
    Context.ps1 -- where the tool looks, and how it touches files.

    Every public function accepts a -Context. Nothing below reads a hardcoded
    machine path, which is what lets the test suite point the entire toolkit at
    a synthetic library in a temp directory.
#>

# Latin-1 round-trips all 256 byte values, so decoding a file, editing ASCII
# path text, and re-encoding returns every other byte untouched -- encoding,
# BOM and CRLF included. Epic is particular about its own records; a
# ConvertFrom-Json / ConvertTo-Json round trip would silently reformat them.
$script:EpicEncoding = [System.Text.Encoding]::GetEncoding(28591)

$script:EpicProcessNames = @(
    'EpicGamesLauncher'
    'EpicWebHelper'
    'UnrealCEFSubProcess'
    'EpicOnlineServicesUserHelper'
    'EpicOnlineServicesInstallHelper'
)

# Emoji only render properly in a modern terminal. Windows Terminal sets
# WT_SESSION; the legacy conhost draws boxes instead, so fall back to ASCII
# there. Force either way with $env:EPICTOOL_ICONS = 'emoji' | 'ascii'.
function Test-EpicEmojiSupport {
    if ($env:EPICTOOL_ICONS -eq 'emoji') { return $true }
    if ($env:EPICTOOL_ICONS -eq 'ascii') { return $false }
    if ($env:WT_SESSION) { return $true }
    return $false
}

$script:EpicIconsEmoji = @{
    Health = [char]::ConvertFromUtf32(0x1FA7A)   # stethoscope
    Move   = [char]::ConvertFromUtf32(0x1F4E6)   # package
    Repair = [char]::ConvertFromUtf32(0x1F527)   # wrench
    Orphan = [char]::ConvertFromUtf32(0x1F9E9)   # puzzle piece
    Clean  = [char]::ConvertFromUtf32(0x1F9F9)   # broom
    Folder = [char]::ConvertFromUtf32(0x1F4C1)   # file folder
    List   = [char]::ConvertFromUtf32(0x1F3AE)   # video game
    About  = [char]::ConvertFromUtf32(0x2139)    # information
    Quit   = [char]::ConvertFromUtf32(0x1F6AA)   # door
    Resume = [char]::ConvertFromUtf32(0x23EF)    # play/pause
    Ok     = [char]::ConvertFromUtf32(0x2705)    # check mark
    Bad    = [char]::ConvertFromUtf32(0x274C)    # cross mark
    Warn   = [char]::ConvertFromUtf32(0x26A0)    # warning
    Sleep  = [char]::ConvertFromUtf32(0x1F4A4)   # zzz
    Down   = [char]::ConvertFromUtf32(0x2B07)    # down arrow
    Ghost  = [char]::ConvertFromUtf32(0x1F47B)   # ghost
    Trash  = [char]::ConvertFromUtf32(0x1F5D1)   # wastebasket
    Drive  = [char]::ConvertFromUtf32(0x1F4BE)   # floppy disk
}

$script:EpicIconsAscii = @{
    Health = '[+]'; Move  = '[>]'; Repair = '[~]'; Orphan = '[?]'
    Clean  = '[x]'; Folder= '[/]'; List   = '[=]'; About  = '[i]'
    Quit   = '[q]'; Resume= '[!]'; Ok     = ' ok '; Bad   = 'FAIL'
    Warn   = 'WARN'; Sleep= 'off '; Down  = ' dl '; Ghost = 'orph'
    Trash  = 'stub'; Drive= '[D]'
}

function Get-EpicIcon {
    param([Parameter(Mandatory)][string] $Name)
    $table = if (Test-EpicEmojiSupport) { $script:EpicIconsEmoji } else { $script:EpicIconsAscii }
    if ($table.ContainsKey($Name)) { return $table[$Name] }
    ' '
}

function Get-EpicStatusIcon {
    param([Parameter(Mandatory)][string] $Status)
    switch ($Status) {
        'Ok'           { Get-EpicIcon Ok }
        'Installing'   { Get-EpicIcon Down }
        'DriveOffline' { Get-EpicIcon Sleep }
        'Incomplete'   { Get-EpicIcon Warn }
        default        { Get-EpicIcon Bad }
    }
}

function Get-EpicStatusColour {
    param([Parameter(Mandatory)][string] $Status)
    switch ($Status) {
        'Ok'           { 'Green' }
        'Installing'   { 'Cyan' }
        'DriveOffline' { 'DarkYellow' }
        'Incomplete'   { 'Yellow' }
        default        { 'Red' }
    }
}

function Get-EpicFixedDrive {
    <#  Fixed, ready drives -- the search space for locating relocated folders. #>
    Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType = 3' -ErrorAction SilentlyContinue |
        ForEach-Object { $_.DeviceID + '\' }
}

function New-EpicContext {
    <#
    .SYNOPSIS
        Builds the location set the toolkit operates against.
    .DESCRIPTION
        Defaults target the real launcher. Override any path to run against a
        fixture -- this is the seam the tests use.
    #>
    [CmdletBinding()]
    param(
        [string]   $ManifestRoot,
        [string]   $InstalledDat,
        [string]   $LauncherConfig,
        [string]   $JournalPath,
        [string[]] $SearchRoot
    )

    if (-not $ManifestRoot) {
        $ManifestRoot = Join-Path $env:ProgramData 'Epic\EpicGamesLauncher\Data\Manifests'
    }
    if (-not $InstalledDat) {
        $InstalledDat = Join-Path $env:ProgramData 'Epic\UnrealEngineLauncher\LauncherInstalled.dat'
    }
    if (-not $LauncherConfig) {
        $LauncherConfig = Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher\Saved\Config\WindowsEditor\GameUserSettings.ini'
    }
    if (-not $JournalPath) {
        $JournalPath = Join-Path $env:LOCALAPPDATA 'EpicLibraryTool\journal.json'
    }
    if (-not $SearchRoot) {
        $SearchRoot = @(Get-EpicFixedDrive)
    }

    [PSCustomObject]@{
        PSTypeName     = 'Epic.Context'
        ManifestRoot   = $ManifestRoot
        InstalledDat   = $InstalledDat
        LauncherConfig = $LauncherConfig
        JournalPath    = $JournalPath
        SearchRoot     = @($SearchRoot)
    }
}

function Read-EpicText {
    param([Parameter(Mandatory)][string] $Path)
    $script:EpicEncoding.GetString([System.IO.File]::ReadAllBytes($Path))
}

function Write-EpicText {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Text
    )
    [System.IO.File]::WriteAllBytes($Path, $script:EpicEncoding.GetBytes($Text))
}

function ConvertTo-EpicJsonPath {
    <#  A Windows path as it appears inside Epic's JSON: backslashes doubled.
        String.Replace, never -replace: the regex form needs its own escaping
        layer and silently produces an invalid pattern when that goes wrong. #>
    param([Parameter(Mandatory)][string] $Path)
    $Path.TrimEnd('\').Replace('\', '\\')
}

function EpicReplaceString {
    <#  Ordinal replace, optionally case-insensitive. Deliberately not -replace. #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Text,
        [Parameter(Mandatory)][string] $Old,
        [Parameter(Mandatory)][AllowEmptyString()][string] $New,
        [switch] $IgnoreCase
    )

    if (-not $IgnoreCase) { return $Text.Replace($Old, $New) }

    $cmp = [System.StringComparison]::OrdinalIgnoreCase
    $sb  = New-Object System.Text.StringBuilder
    $i   = 0
    while ($true) {
        $j = $Text.IndexOf($Old, $i, $cmp)
        if ($j -lt 0) { [void]$sb.Append($Text.Substring($i)); break }
        [void]$sb.Append($Text.Substring($i, $j - $i))
        [void]$sb.Append($New)
        $i = $j + $Old.Length
    }
    $sb.ToString()
}

function Update-EpicPathPrefix {
    <#
    .SYNOPSIS
        Repoints every path in one Epic JSON record from OldPrefix to NewPrefix.
    .DESCRIPTION
        A single prefix replace covers all five fields a manifest carries:
        InstallLocation, ManifestLocation, CompleteManifestPath,
        PendingManifestPath and StagingLocation. Returns $true if the file
        changed.
    #>
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $OldPrefix,
        [Parameter(Mandatory)][string] $NewPrefix
    )

    $old  = ConvertTo-EpicJsonPath $OldPrefix
    $new  = ConvertTo-EpicJsonPath $NewPrefix
    $text = Read-EpicText -Path $Path

    if ($text.IndexOf($old, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
        return $false
    }

    $updated = EpicReplaceString -Text $text -Old $old -New $new -IgnoreCase
    if ($updated -ceq $text) { return $false }

    Write-EpicText -Path $Path -Text $updated
    return $true
}

function Get-EpicLauncherProcess {
    Get-Process -Name $script:EpicProcessNames -ErrorAction SilentlyContinue
}

function Assert-EpicLauncherClosed {
    <#  The launcher rewrites its records on exit, so edits made while it runs
        get clobbered. Closing the window is not enough -- it stays resident in
        the tray, which counts as running. #>
    [CmdletBinding()]
    param([switch] $Force)

    $procs = @(Get-EpicLauncherProcess)
    if ($procs.Count -eq 0) { return }

    $names = ($procs | Select-Object -ExpandProperty Name -Unique) -join ', '
    if ($Force) {
        Write-Warning "Epic is running ($names) and -Force was given; it may overwrite these edits on exit."
        return
    }
    throw "Epic is still running ($names). Fully exit it -- right-click the tray icon and choose Exit; closing the window only minimises it."
}

function Get-EpicFreeSpace {
    param([Parameter(Mandatory)][string] $Path)
    $qualifier = Split-Path -Path $Path -Qualifier
    $drive = Get-PSDrive -Name $qualifier.TrimEnd(':') -PSProvider FileSystem -ErrorAction SilentlyContinue
    if (-not $drive) { return $null }
    $drive.Free
}

function Get-EpicFolderSize {
    param([Parameter(Mandatory)][string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0 }
    $sum
}

function Format-EpicSize {
    param([Parameter(Mandatory)][AllowNull()][Nullable[double]] $Bytes)
    if ($null -eq $Bytes) { return 'n/a' }
    if ($Bytes -ge 1GB)   { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB)   { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    ('{0:N0} KB' -f ($Bytes / 1KB))
}
