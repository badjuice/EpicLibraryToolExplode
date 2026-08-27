<#
    Run-Tests.ps1 -- self-contained test suite. No Pester, no dependencies.

    Every test builds a synthetic Epic library in a temp folder and points a
    Context at it, so nothing here can reach the real launcher's records.

    Usage:  .\test\Run-Tests.ps1
#>
[CmdletBinding()]
param([string] $Filter = '*')

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'EpicLibraryToolExplode.psd1') -Force

# ---------------------------------------------------------------- framework --

$script:Pass = 0
$script:Fail = 0
$script:Failures = @()

function It {
    param([Parameter(Mandatory)][string] $Name, [Parameter(Mandatory)][scriptblock] $Body)

    if ($Name -notlike $Filter) { return }
    try {
        & $Body
        $script:Pass++
        Write-Host ('  PASS  ' + $Name) -ForegroundColor Green
    }
    catch {
        $script:Fail++
        $script:Failures += [PSCustomObject]@{ Name = $Name; Error = $_.Exception.Message }
        Write-Host ('  FAIL  ' + $Name) -ForegroundColor Red
        Write-Host ('        ' + $_.Exception.Message) -ForegroundColor DarkGray
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string] $Because)
    if ($Expected -ne $Actual) {
        throw "expected [$Expected] but got [$Actual]$(if ($Because) { " -- $Because" })"
    }
}

function Assert-True {
    param($Condition, [string] $Because)
    if (-not $Condition) { throw "expected true$(if ($Because) { " -- $Because" })" }
}

function Assert-False {
    param($Condition, [string] $Because)
    if ($Condition) { throw "expected false$(if ($Because) { " -- $Because" })" }
}

function Assert-Throws {
    param([scriptblock] $Body, [string] $Match)
    $threw = $false
    try { & $Body } catch { $threw = $true; $msg = $_.Exception.Message }
    if (-not $threw) { throw 'expected an exception, none was thrown' }
    if ($Match -and $msg -notlike "*$Match*") { throw "expected message like '$Match' but got '$msg'" }
}

# ------------------------------------------------------------------ fixture --

function New-TestLibrary {
    <#  Builds a synthetic library and returns a context plus its paths. #>
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('epictest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

    $manifestRoot = Join-Path $root 'ProgramData\Manifests'
    $installedDat = Join-Path $root 'ProgramData\LauncherInstalled.dat'
    $config       = Join-Path $root 'Config\GameUserSettings.ini'
    $library      = Join-Path $root 'Library'
    $elsewhere    = Join-Path $root 'Elsewhere'

    foreach ($d in @($manifestRoot, $library, $elsewhere, (Split-Path $config -Parent))) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }

    Write-EpicText -Path $installedDat -Text (@{ InstallationList = @() } | ConvertTo-Json -Depth 5)
    Write-EpicText -Path $config -Text "[Launcher]`r`nLastActiveVersion=20.2.1`r`n"

    $ctx = New-EpicContext -ManifestRoot $manifestRoot -InstalledDat $installedDat `
                           -LauncherConfig $config -JournalPath (Join-Path $root 'journal.json') `
                           -SearchRoot @($root)

    [PSCustomObject]@{
        Root      = $root
        Context   = $ctx
        Library   = $library
        Elsewhere = $elsewhere
        Config    = $config
    }
}

function New-TestGame {
    param(
        [Parameter(Mandatory)] $Fixture,
        [Parameter(Mandatory)][string] $Name,
        [string] $Display,
        [string] $Guid,
        [string] $Exe = 'game.exe',
        [switch] $NoFiles,
        [switch] $Incomplete
    )

    if (-not $Display) { $Display = $Name }
    if (-not $Guid)    { $Guid = [guid]::NewGuid().ToString('N').ToUpper() }

    $install = Join-Path $Fixture.Library $Name

    if (-not $NoFiles) {
        New-Item -ItemType Directory -Path (Join-Path $install '.egstore') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $install $Exe) -Value 'payload' -Encoding Ascii
        Set-Content -LiteralPath (Join-Path $install ".egstore\$Guid.manifest") -Value 'chunked' -Encoding Ascii
    }

    $item = [ordered]@{
        FormatVersion        = 0
        bIsIncompleteInstall = [bool]$Incomplete
        LaunchExecutable     = $Exe
        ManifestLocation     = "$install\.egstore"
        CompleteManifestPath = "$install\.egstore\$Guid.manifest"
        PendingManifestPath  = "$install\.egstore\Pending\$Guid.manifest"
        StagingLocation      = "$install\.egstore/bps"
        InstallLocation      = $install
        InstallationGuid     = $Guid
        DisplayName          = $Display
        AppName              = "app-$Name"
        InstallSize          = 1234
    }
    Write-EpicText -Path (Join-Path $Fixture.Context.ManifestRoot "$Guid.item") -Text ($item | ConvertTo-Json -Depth 5)

    $dat = Read-EpicText -Path $Fixture.Context.InstalledDat | ConvertFrom-Json
    $list = @($dat.InstallationList) + @([PSCustomObject]@{ InstallLocation = $install; AppName = "app-$Name" })
    Write-EpicText -Path $Fixture.Context.InstalledDat -Text (@{ InstallationList = $list } | ConvertTo-Json -Depth 5)

    [PSCustomObject]@{ Name = $Name; Guid = $Guid; Install = $install }
}

function New-TestUntracked {
    param(
        [Parameter(Mandatory)] $Fixture,
        [Parameter(Mandatory)][string] $Name,
        [switch] $WithPayload,
        [switch] $Staging
    )
    $path = Join-Path $Fixture.Library $Name
    New-Item -ItemType Directory -Path (Join-Path $path '.egstore') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $path '.egstore\x.mancpn') -Value '{}' -Encoding Ascii
    if ($WithPayload) { Set-Content -LiteralPath (Join-Path $path 'game.exe') -Value 'payload' -Encoding Ascii }
    if ($Staging) {
        New-Item -ItemType Directory -Path (Join-Path $path '.egstore\bps') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $path '.egstore\bps\chunk.dat') -Value 'partial' -Encoding Ascii
    }
    $path
}

function Remove-TestLibrary {
    param($Fixture)
    if (Test-Path -LiteralPath $Fixture.Root) {
        Remove-Item -LiteralPath $Fixture.Root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# --------------------------------------------------------------------- tests --

Write-Host ''
Write-Host '  EpicLibraryToolExplode test suite' -ForegroundColor White
Write-Host '  ---------------------------------' -ForegroundColor DarkGray

Write-Host ''
Write-Host '  path escaping' -ForegroundColor Cyan

It 'doubles backslashes for JSON' {
    Assert-Equal 'C:\\Program Files\\Epic Games' (ConvertTo-EpicJsonPath 'C:\Program Files\Epic Games')
}

It 'trims a trailing separator before escaping' {
    Assert-Equal 'I:\\EpicGamesLibrary' (ConvertTo-EpicJsonPath 'I:\EpicGamesLibrary\')
}

It 'escapes a bare drive root without producing an empty result' {
    Assert-Equal 'I:' (ConvertTo-EpicJsonPath 'I:\')
}

Write-Host ''
Write-Host '  record patching' -ForegroundColor Cyan

It 'rewrites all five path fields in one pass' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $manifest = Join-Path $f.Context.ManifestRoot "$($g.Guid).item"

        $changed = Update-EpicPathPrefix -Path $manifest -OldPrefix $g.Install -NewPrefix 'X:\NewLib\GRIME'
        Assert-True $changed 'should report a change'

        $json = Read-EpicText -Path $manifest | ConvertFrom-Json
        Assert-Equal 'X:\NewLib\GRIME' $json.InstallLocation
        Assert-Equal 'X:\NewLib\GRIME\.egstore' $json.ManifestLocation
        Assert-True ($json.CompleteManifestPath -like 'X:\NewLib\GRIME\.egstore\*') 'complete manifest path'
        Assert-True ($json.PendingManifestPath  -like 'X:\NewLib\GRIME\.egstore\Pending\*') 'pending manifest path'
        Assert-Equal 'X:\NewLib\GRIME\.egstore/bps' $json.StagingLocation
    }
    finally { Remove-TestLibrary $f }
}

It 'preserves BOM and CRLF byte-for-byte' {
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        $bom  = [byte[]](0xEF, 0xBB, 0xBF)
        $body = [System.Text.Encoding]::UTF8.GetBytes("[Launcher]`r`nPath=C:\\Old\\Game`r`nOther=keep`r`n")
        [System.IO.File]::WriteAllBytes($tmp, ($bom + $body))

        $null = Update-EpicPathPrefix -Path $tmp -OldPrefix 'C:\Old' -NewPrefix 'I:\New'

        $after = [System.IO.File]::ReadAllBytes($tmp)
        Assert-Equal 0xEF $after[0] 'BOM byte 1'
        Assert-Equal 0xBB $after[1] 'BOM byte 2'
        Assert-Equal 0xBF $after[2] 'BOM byte 3'

        $text = [System.Text.Encoding]::UTF8.GetString($after)
        Assert-True ($text.Contains("`r`n")) 'CRLF preserved'
        Assert-False ($text.Contains("`n`n")) 'no doubled newlines'
        Assert-True ($text.Contains('I:\\New\\Game')) 'path rewritten'
        Assert-True ($text.Contains('Other=keep')) 'unrelated lines untouched'
    }
    finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

It 'reports no change when the prefix is absent' {
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        Write-EpicText -Path $tmp -Text '{"InstallLocation": "D:\\Other\\Game"}'
        Assert-False (Update-EpicPathPrefix -Path $tmp -OldPrefix 'C:\Nope' -NewPrefix 'I:\New')
    }
    finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host '  inventory' -ForegroundColor Cyan

It 'reads tracked games and marks healthy ones Ok' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME' -Display 'GRIME'
        $null = New-TestGame -Fixture $f -Name 'DOOM64' -Display 'DOOM 64'

        $games = @(Get-EpicGame -Context $f.Context)
        Assert-Equal 2 $games.Count
        Assert-Equal 2 (@($games | Where-Object { $_.Status -eq 'Ok' }).Count)
    }
    finally { Remove-TestLibrary $f }
}

It 'marks a game Missing when its folder is gone' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        Remove-Item -LiteralPath $g.Install -Recurse -Force

        $game = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Equal 'Missing' $game.Status
    }
    finally { Remove-TestLibrary $f }
}

It 'marks a game Incomplete when the folder exists but the exe does not' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        Remove-Item -LiteralPath (Join-Path $g.Install 'game.exe') -Force

        $game = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Equal 'Incomplete' $game.Status
    }
    finally { Remove-TestLibrary $f }
}

It 'filters games by display name' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME' -Display 'GRIME'
        $null = New-TestGame -Fixture $f -Name 'DOOM64' -Display 'DOOM 64'

        $hit = @(Get-EpicGame -Context $f.Context -Name 'DOOM 64')
        Assert-Equal 1 $hit.Count
        Assert-Equal 'DOOM 64' $hit[0].DisplayName
    }
    finally { Remove-TestLibrary $f }
}

It 'separates stubs from orphans by payload' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $null = New-TestUntracked -Fixture $f -Name 'DeadStub'
        $null = New-TestUntracked -Fixture $f -Name 'RealOrphan' -WithPayload

        $untracked = @(Get-EpicUntracked -Context $f.Context)
        Assert-Equal 2 $untracked.Count 'tracked game must not appear'
        Assert-Equal 'Stub'   (@($untracked | Where-Object { $_.Name -eq 'DeadStub' })[0].Kind)
        Assert-Equal 'Orphan' (@($untracked | Where-Object { $_.Name -eq 'RealOrphan' })[0].Kind)
    }
    finally { Remove-TestLibrary $f }
}

It 'classifies a folder with bps staging as Installing, not Orphan' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $null = New-TestUntracked -Fixture $f -Name 'GenshinImpact' -WithPayload -Staging

        $u = @(Get-EpicUntracked -Context $f.Context | Where-Object { $_.Name -eq 'GenshinImpact' })[0]
        Assert-Equal 'Installing' $u.Kind 'staging chunks mean a download is in flight'
        Assert-True $u.Staging
    }
    finally { Remove-TestLibrary $f }
}

It 'marks a tracked game Installing when bIsIncompleteInstall is set' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME' -Incomplete
        Remove-Item -LiteralPath (Join-Path $g.Install 'game.exe') -Force

        $game = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Equal 'Installing' $game.Status 'an in-flight download is not broken'
    }
    finally { Remove-TestLibrary $f }
}

It 'keeps an in-progress install out of the broken bucket' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME' -Incomplete
        $report = Test-EpicLibrary -Context $f.Context

        Assert-Equal 0 $report.Broken.Count 'must not be reported as broken'
        Assert-Equal 1 $report.Installing.Count
    }
    finally { Remove-TestLibrary $f }
}

It 'warns when deleting something written to within the last day' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $null = New-TestUntracked -Fixture $f -Name 'FreshStub'

        $target = @(Get-EpicUntracked -Context $f.Context | Where-Object { $_.Name -eq 'FreshStub' })
        $warnings = @()
        $null = $target | Remove-EpicUntracked -Context $f.Context -Permanent -Confirm:$false `
                                               -WarningVariable warnings -WarningAction SilentlyContinue
        Assert-True ($warnings.Count -ge 1) 'a recent-activity warning should be raised'
    }
    finally { Remove-TestLibrary $f }
}

It 'refuses to delete a folder that is mid-download' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $path = New-TestUntracked -Fixture $f -Name 'GenshinImpact' -WithPayload -Staging

        $target = @(Get-EpicUntracked -Context $f.Context | Where-Object { $_.Name -eq 'GenshinImpact' })
        Assert-Throws { $target | Remove-EpicUntracked -Context $f.Context -Permanent -Confirm:$false } 'staging'
        Assert-True (Test-Path -LiteralPath $path) 'download left intact'
    }
    finally { Remove-TestLibrary $f }
}

It 'allows deleting a mid-download folder when forced' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $path = New-TestUntracked -Fixture $f -Name 'GenshinImpact' -WithPayload -Staging

        $target = @(Get-EpicUntracked -Context $f.Context | Where-Object { $_.Name -eq 'GenshinImpact' })
        $null = $target | Remove-EpicUntracked -Context $f.Context -Permanent -Force -Confirm:$false `
                                               -WarningAction SilentlyContinue
        Assert-False (Test-Path -LiteralPath $path) 'removed under -Force'
    }
    finally { Remove-TestLibrary $f }
}

It 'locates a relocated folder by InstallationGuid, not by name' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $moved = Join-Path $f.Elsewhere 'RenamedEntirely'
        Move-Item -LiteralPath $g.Install -Destination $moved

        $found = Find-EpicRelocatedFolder -InstallationGuid $g.Guid -SearchRoot @($f.Root)
        Assert-Equal $moved $found
    }
    finally { Remove-TestLibrary $f }
}

Write-Host ''
Write-Host '  doctor and repair' -ForegroundColor Cyan

It 'detects a half-moved game on a deep scan' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $moved = Join-Path $f.Elsewhere 'GRIME'
        Move-Item -LiteralPath $g.Install -Destination $moved

        $report = Test-EpicLibrary -Context $f.Context -Deep
        Assert-Equal 1 $report.Broken.Count
        Assert-Equal 1 $report.HalfMoved.Count
        Assert-Equal $moved $report.HalfMoved[0].FoundAt
    }
    finally { Remove-TestLibrary $f }
}

It 'repairs a half-moved game so it reads healthy again' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $moved = Join-Path $f.Elsewhere 'GRIME'
        Move-Item -LiteralPath $g.Install -Destination $moved

        $null = Repair-EpicLibrary -Context $f.Context -Force -Confirm:$false -WarningAction SilentlyContinue

        $game = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Equal 'Ok' $game.Status
        Assert-Equal $moved $game.InstallLocation

        $dat = Read-EpicText -Path $f.Context.InstalledDat
        Assert-True ($dat.Contains((ConvertTo-EpicJsonPath $moved))) 'LauncherInstalled.dat repointed too'
    }
    finally { Remove-TestLibrary $f }
}

Write-Host ''
Write-Host '  move planning' -ForegroundColor Cyan

It 'flags a destination collision' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        New-Item -ItemType Directory -Path (Join-Path $f.Elsewhere 'GRIME') -Force | Out-Null

        $game = @(Get-EpicGame -Context $f.Context)[0]
        $plan = Test-EpicMovePlan -Game $game -Destination $f.Elsewhere
        Assert-True ($plan.Problems.Count -ge 1) 'collision should be reported'
        Assert-True (($plan.Problems -join ' ') -like '*already exists*')
    }
    finally { Remove-TestLibrary $f }
}

It 'flags a move to where the game already lives' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $game = @(Get-EpicGame -Context $f.Context)[0]

        $plan = Test-EpicMovePlan -Game $game -Destination $f.Library
        Assert-True (($plan.Problems -join ' ') -like '*already*')
    }
    finally { Remove-TestLibrary $f }
}

Write-Host ''
Write-Host '  move execution' -ForegroundColor Cyan

It 'moves files, repoints records, and clears the journal' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $game = @(Get-EpicGame -Context $f.Context)[0]

        $null = Move-EpicGame -Game $game -Destination $f.Elsewhere -Context $f.Context `
                              -Force -Confirm:$false -WarningAction SilentlyContinue

        $expected = Join-Path $f.Elsewhere 'GRIME'
        Assert-False (Test-Path -LiteralPath $g.Install) 'source folder removed'
        Assert-True  (Test-Path -LiteralPath (Join-Path $expected 'game.exe')) 'payload arrived'

        $after = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Equal $expected $after.InstallLocation
        Assert-Equal 'Ok' $after.Status
        Assert-True ($null -eq (Get-EpicJournal -Context $f.Context)) 'journal cleared on success'
    }
    finally { Remove-TestLibrary $f }
}

It 'refuses to start while a journal is outstanding' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        Save-EpicJournal -Context $f.Context -Journal ([PSCustomObject]@{
            Operation = 'Move'; Started = (Get-Date).ToString('o'); Items = @()
        })

        $game = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Throws { Move-EpicGame -Game $game -Destination $f.Elsewhere -Context $f.Context `
                                      -Force -Confirm:$false -WarningAction SilentlyContinue } 'interrupted operation'
    }
    finally { Remove-TestLibrary $f }
}

It 'resumes an interrupted move whose files already landed' {
    $f = New-TestLibrary
    try {
        # Reproduce the exact half-applied state: payload moved, records stale.
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $dest = Join-Path $f.Elsewhere 'GRIME'
        Move-Item -LiteralPath $g.Install -Destination $dest

        Save-EpicJournal -Context $f.Context -Journal ([PSCustomObject]@{
            Operation = 'Move'
            Started   = (Get-Date).ToString('o')
            Items     = @([PSCustomObject]@{
                AppName      = 'app-GRIME'
                DisplayName  = 'GRIME'
                ManifestFile = (Join-Path $f.Context.ManifestRoot "$($g.Guid).item")
                From         = $g.Install
                To           = $dest
                State        = 'moved'
            })
        })

        $null = Resume-EpicMove -Context $f.Context -Force -Confirm:$false -WarningAction SilentlyContinue

        $after = @(Get-EpicGame -Context $f.Context)[0]
        Assert-Equal 'Ok' $after.Status
        Assert-Equal $dest $after.InstallLocation
        Assert-True ($null -eq (Get-EpicJournal -Context $f.Context)) 'journal cleared'
    }
    finally { Remove-TestLibrary $f }
}

Write-Host ''
Write-Host '  cleanup safety' -ForegroundColor Cyan

It 'refuses to delete a tracked install' {
    $f = New-TestLibrary
    try {
        $g = New-TestGame -Fixture $f -Name 'GRIME'
        $fake = [PSCustomObject]@{ Name = 'GRIME'; Path = $g.Install; SizeBytes = 10; Kind = 'Orphan' }

        Assert-Throws { $fake | Remove-EpicUntracked -Context $f.Context -Permanent -Confirm:$false } 'REFUSING'
        Assert-True (Test-Path -LiteralPath $g.Install) 'install still present'
    }
    finally { Remove-TestLibrary $f }
}

It 'deletes a stub' {
    $f = New-TestLibrary
    try {
        $null = New-TestGame -Fixture $f -Name 'GRIME'
        $stub = New-TestUntracked -Fixture $f -Name 'DeadStub'

        # Fixture files are seconds old, so the recent-activity warning fires by
        # design here; it has its own coverage above.
        $target = @(Get-EpicUntracked -Context $f.Context | Where-Object { $_.Name -eq 'DeadStub' })
        $null = $target | Remove-EpicUntracked -Context $f.Context -Permanent -Confirm:$false `
                                               -WarningAction SilentlyContinue

        Assert-False (Test-Path -LiteralPath $stub) 'stub removed'
    }
    finally { Remove-TestLibrary $f }
}

Write-Host ''
Write-Host '  launcher default location' -ForegroundColor Cyan

It 'inserts the key under [Launcher]' {
    $f = New-TestLibrary
    try {
        $null = Set-EpicDefaultInstallLocation -Path 'I:\EpicGamesLibrary' -Context $f.Context `
                                               -Force -Confirm:$false -WarningAction SilentlyContinue

        Assert-Equal 'I:/EpicGamesLibrary' (Get-EpicDefaultInstallLocation -Context $f.Context)

        $lines = Get-Content -LiteralPath $f.Config
        Assert-Equal '[Launcher]' $lines[0].Trim()
        Assert-True ($lines[1] -like 'DefaultAppInstallLocation=*') 'key sits inside the section'
    }
    finally { Remove-TestLibrary $f }
}

It 'replaces an existing key rather than duplicating it' {
    $f = New-TestLibrary
    try {
        foreach ($p in @('D:\First', 'E:\Second', 'I:\Third')) {
            $null = Set-EpicDefaultInstallLocation -Path $p -Context $f.Context `
                                                   -Force -Confirm:$false -WarningAction SilentlyContinue
        }

        $hits = @(Get-Content -LiteralPath $f.Config | Where-Object { $_ -like 'DefaultAppInstallLocation=*' })
        Assert-Equal 1 $hits.Count 'exactly one key'
        Assert-Equal 'I:/Third' (Get-EpicDefaultInstallLocation -Context $f.Context)
    }
    finally { Remove-TestLibrary $f }
}

# -------------------------------------------------------------------- report --

Write-Host ''
Write-Host '  --------------------------' -ForegroundColor DarkGray
if ($script:Fail -eq 0) {
    Write-Host ("  {0} passed, {1} failed" -f $script:Pass, $script:Fail) -ForegroundColor Green
}
else {
    Write-Host ("  {0} passed, {1} failed" -f $script:Pass, $script:Fail) -ForegroundColor Red
    Write-Host ''
    foreach ($fail in $script:Failures) {
        Write-Host ("  {0}" -f $fail.Name) -ForegroundColor Red
        Write-Host ("    {0}" -f $fail.Error) -ForegroundColor DarkGray
    }
}
Write-Host ''

exit $script:Fail
