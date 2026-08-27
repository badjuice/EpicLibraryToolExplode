@{
    RootModule        = 'EpicLibraryToolExplode.psm1'
    ModuleVersion     = '1.1.0'
    GUID              = 'c4f1a9e2-7b3d-4a86-9f52-1e0d8c6b4a37'
    Author            = 'badjuice'
    Copyright         = 'Copyright (C) 2026 badjuice. Licensed under GPL-2.0.'
    Description       = 'Move Epic Games Launcher installs between drives, and repair libraries left broken by a half-finished move.'
    PowerShellVersion = '5.1'

    FunctionsToExport = @(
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
        'Get-EpicGame'
        'Get-EpicLibraryRoot'
        'Get-EpicUntracked'
        'Find-EpicRelocatedFolder'
        'Test-EpicLibrary'
        'Format-EpicReport'
        'Show-EpicGameList'
        'Get-EpicIcon'
        'Get-EpicStatusIcon'
        'Get-EpicStatusColour'
        'Test-EpicEmojiSupport'
        'Test-EpicMovePlan'
        'Move-EpicGame'
        'Resume-EpicMove'
        'Get-EpicJournal'
        'Save-EpicJournal'
        'Clear-EpicJournal'
        'Set-EpicGameLocation'
        'Repair-EpicLibrary'
        'Remove-EpicUntracked'
        'Add-EpicOrphan'
        'Get-EpicDefaultInstallLocation'
        'Set-EpicDefaultInstallLocation'
        'Show-EpicMenu'
        'Show-EpicAbout'
        'Select-EpicItem'
        'Select-EpicFolder'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()

    PrivateData = @{
        PSData = @{
            Tags         = @('Epic', 'GameLibrary', 'Windows')
            ReleaseNotes = 'Journalled moves, GUID-based repair of half-moved installs, TUI.'
        }
    }
}
