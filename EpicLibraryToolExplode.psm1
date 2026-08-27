<#
    EpicLibraryTool -- move Epic Games Launcher installs between drives, and
    repair libraries that a half-finished move left broken.
#>

$script:SourceRoot = Join-Path $PSScriptRoot 'src'

foreach ($file in @('Context.ps1', 'Inventory.ps1', 'Doctor.ps1', 'Move.ps1', 'Maintenance.ps1', 'Tui.ps1')) {
    $path = Join-Path $script:SourceRoot $file
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing source file: $path" }
    . $path
}

Export-ModuleMember -Function @(
    # context and helpers
    'New-EpicContext'
    'Get-EpicFixedDrive'
    'Get-EpicLauncherProcess'
    'Assert-EpicLauncherClosed'
    'Get-EpicFolderSize'
    'Get-EpicFreeSpace'
    'Format-EpicSize'
    'Update-EpicPathPrefix'
    'ConvertTo-EpicJsonPath'
    'Read-EpicText'
    'Write-EpicText'

    # inventory
    'Get-EpicGame'
    'Get-EpicLibraryRoot'
    'Get-EpicUntracked'
    'Find-EpicRelocatedFolder'

    # doctor
    'Test-EpicLibrary'
    'Format-EpicReport'
    'Show-EpicGameList'

    # presentation
    'Get-EpicIcon'
    'Get-EpicStatusIcon'
    'Get-EpicStatusColour'
    'Test-EpicEmojiSupport'

    # move
    'Test-EpicMovePlan'
    'Move-EpicGame'
    'Resume-EpicMove'
    'Get-EpicJournal'
    'Save-EpicJournal'
    'Clear-EpicJournal'
    'Set-EpicGameLocation'

    # maintenance
    'Repair-EpicLibrary'
    'Remove-EpicUntracked'
    'Add-EpicOrphan'
    'Get-EpicDefaultInstallLocation'
    'Set-EpicDefaultInstallLocation'

    # interactive
    'Show-EpicMenu'
    'Show-EpicAbout'
    'Select-EpicItem'
    'Select-EpicFolder'
)
