# Discord Quest Game Mirror
# Interactive: irm https://raw.githubusercontent.com/KiarTV/complete-discord-quests/master/mirror.ps1 | iex
# Non-interactive (scripting/testing): .\mirror.ps1 -GameName "Roblox" -ExeChoice 2
#
# Resolves a raw game name to the exact executable name Discord's Quest
# detection looks for, then launches a renamed copy of a harmless stub
# process so a process with that image name is running. Only affects your
# own local Discord client's Quest progress detection - no network/account
# tampering.
#
# Runs on Windows (PowerShell 5.1+) and macOS (PowerShell 7+/pwsh - see
# README for the macOS caveats before relying on this).

param(
    [string]$GameName,
    [int]$ExeChoice = 0,
    # Unlocks dev-only REPL commands (/dev batch, /dev idle) - see
    # Common/DevBatch.ps1 and Common/DevIdle.ps1.
    [switch]$Dev,
    # With -Dev: go straight into idle mode, optionally always for -GameName.
    [switch]$Idle,
    # Process names idle mode must not treat as a real game.
    [string[]]$IdleIgnore = @()
)

$ErrorActionPreference = 'Stop'

$MirrorDurationSeconds = [int](17.5 * 60)
$CacheMaxAgeHours = 24
$Version = '2.3.3'

# FIFO of games added with /queue - each starts once every running mirror
# has finished (a plain game name starts immediately instead).
$script:MirrorQueue = New-Object System.Collections.Generic.Queue[object]

# exeName -> game display name, recorded whenever a mirror launches, so
# /stop and /status can work in terms of the game's name instead of its
# renamed stub filename.
$script:MirrorNameMap = @{}
