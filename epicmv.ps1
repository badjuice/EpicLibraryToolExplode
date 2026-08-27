<#
.SYNOPSIS
    Epic Library Tool -- entry point.

.DESCRIPTION
    With no arguments, opens the interactive menu. The switches below cover the
    common one-shot cases so the tool is usable from a script or a shortcut.

.EXAMPLE
    .\epicmv.ps1
    Interactive menu.

.EXAMPLE
    .\epicmv.ps1 -Doctor -Deep
    Health report, searching the drives for misplaced game files.

.EXAMPLE
    .\epicmv.ps1 -List
    Every tracked install, grouped by drive, with status and size.

.EXAMPLE
    .\epicmv.ps1 -About
    Version, credits, links and licence.

.EXAMPLE
    .\epicmv.ps1 -Repair
    Repoint records for any game whose files were moved out from under them.

.EXAMPLE
    .\epicmv.ps1 -Move 'GRIME','DOOM 64' -Destination 'I:\EpicGamesLibrary'
    Non-interactive move.

.NOTES
    Fully exit the Epic Games Launcher first. Closing its window only minimises
    it to the tray, and it rewrites its records on real exit -- which would
    overwrite anything changed while it was resident.

    Moving a game out of C:\Program Files needs an elevated shell, because
    deleting the source folder does.
#>
[CmdletBinding(DefaultParameterSetName = 'Menu')]
param(
    [Parameter(ParameterSetName = 'Doctor')]
    [switch] $Doctor,

    [Parameter(ParameterSetName = 'Doctor')]
    [switch] $Deep,

    [Parameter(ParameterSetName = 'Repair')]
    [switch] $Repair,

    [Parameter(ParameterSetName = 'Resume')]
    [switch] $Resume,

    [Parameter(ParameterSetName = 'List')]
    [switch] $List,

    [Parameter(ParameterSetName = 'About')]
    [switch] $About,

    [Parameter(ParameterSetName = 'Move', Mandatory)]
    [string[]] $Move,

    [Parameter(ParameterSetName = 'Move', Mandatory)]
    [string] $Destination,

    [switch] $Force
)

$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'EpicLibraryToolExplode.psd1') -Force

switch ($PSCmdlet.ParameterSetName) {
    'Doctor' {
        Test-EpicLibrary -Deep:$Deep | Format-EpicReport
    }
    'Repair' {
        Repair-EpicLibrary -Force:$Force | Format-Table -AutoSize
    }
    'Resume' {
        Resume-EpicMove -Force:$Force | Format-Table -AutoSize
    }
    'List' {
        Show-EpicGameList
    }
    'About' {
        Show-EpicAbout
    }
    'Move' {
        Move-EpicGame -Name $Move -Destination $Destination -Force:$Force | Format-Table -AutoSize
    }
    default {
        Show-EpicMenu
    }
}
