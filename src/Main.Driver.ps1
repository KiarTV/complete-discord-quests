# ---------------------------------------------------------------------------
# Driver - REPL/non-interactive entry point. Everything above this has only
# defined functions; this is the first place anything actually runs.
# ---------------------------------------------------------------------------

function Show-Help {
    Write-Host ""
    Write-Host "  Commands" -ForegroundColor DarkCyan
    Write-Host "    <game name>       start a mirror now, alongside any already running" -ForegroundColor Gray
    Write-Host "    <game name> --pick   choose which executable to use, if the first didn't work" -ForegroundColor Gray
    Write-Host "    /queue <game name>   start it once every running mirror has finished" -ForegroundColor Gray
    Write-Host "    /status           show running mirrors and the queue" -ForegroundColor Gray
    Write-Host "    /stop <game name> stop it if running, or cancel it if queued (Tab to autocomplete)" -ForegroundColor Gray
    Write-Host "    /stop all         stop every running mirror and clear the queue" -ForegroundColor Gray
    Write-Host "    /help             show this list" -ForegroundColor Gray
    Write-Host "    /exit             quit (or just press Enter)" -ForegroundColor Gray
    if ($Dev) {
        Write-Host "    /dev [count] [seconds] [niche]   dev: run [100] different games for [15]s each" -ForegroundColor DarkYellow
        Write-Host "    /dev idle [game name]            dev: keep one mirror running whenever you're not playing (Esc leaves)" -ForegroundColor DarkYellow
    }
    Write-Host ""
}

# Typed name -> the game and exe to mirror, or nothing (after printing why).
function Resolve-QuestGame {
    param([string]$RawName, $Apps, [int]$PresetExeChoice = 0, [bool]$Interactive = $true)

    $forcePick = $false
    if ($RawName -match '^(.*?)\s+--?pick$') {
        $RawName = $Matches[1].Trim()
        $forcePick = $true
    }
    # An empty query prefix-matches every name at the same score, so it
    # would silently "match" an arbitrary game (e.g. typing just " --pick").
    if ([string]::IsNullOrWhiteSpace($RawName)) {
        Write-Err2 "Type a game name first, e.g. roblox --pick"
        return
    }

    Write-Step "Resolving `"$RawName`""

    if (-not $Apps) { $Apps = Get-DetectableApps }

    # Not named $matches - that's PowerShell's automatic -match variable
    # (names are case-insensitive), so any -match in between would clobber it.
    # @() so zero results is an empty array rather than $null, which throws
    # "Cannot index into a null array" on the [0] below.
    $gameMatches = @(Find-GameMatch -Apps $apps -Query $RawName)
    if ($gameMatches.Count -eq 0 -or $gameMatches[0].Score -lt 75) {
        $canonical = Resolve-SteamCanonicalName -RawName $RawName
        if ($canonical -and $canonical -ne $RawName) {
            Write-Meta "Steam suggests `"$canonical`" - retrying..."
            $retry = @(Find-GameMatch -Apps $apps -Query $canonical)
            if ($retry.Count -gt 0 -and ($gameMatches.Count -eq 0 -or $retry[0].Score -gt $gameMatches[0].Score)) {
                $gameMatches = $retry
            }
        }
    }

    if ($gameMatches.Count -eq 0) {
        Write-Err2 "No matching game found for `"$RawName`""
        return
    }

    $chosen = $gameMatches[0].App
    if ($gameMatches.Count -gt 1 -and $gameMatches[0].Score -lt 90) {
        Write-Warn2 "Multiple possible matches:"
        for ($i = 0; $i -lt $gameMatches.Count; $i++) {
            Write-Host ("      [{0}] {1}" -f ($i + 1), $gameMatches[$i].App.name) -ForegroundColor Gray
        }
        if ($Interactive) {
            Write-Host -NoNewline "    Pick one (Enter for [1]): " -ForegroundColor DarkGray
            $pick = Read-Host
            $index = 0
            $valid = $pick -and [int]::TryParse($pick, [ref]$index) -and $index -ge 1 -and $index -le $gameMatches.Count
            if ($valid) {
                $chosen = $gameMatches[$index - 1].App
                Write-Ok "Using [$index] $($chosen.name)"
            } elseif ($pick) {
                Write-Meta "'$pick' isn't valid (1-$($gameMatches.Count)), defaulting to [1]"
            }
        } else {
            Write-Meta "Non-interactive, defaulting to [1] $($chosen.name)"
        }
    } else {
        Write-Ok "Matched $($chosen.name)"
    }

    $exe = Select-BestExecutable -Executables $chosen.executables -PresetChoice $PresetExeChoice -ForcePrompt $forcePick
    if (-not $exe) {
        $platformLabel = if ($script:PlatformOS -eq 'darwin') { 'macOS' } else { 'Windows' }
        Write-Err2 "`"$($chosen.name)`" has no known $platformLabel executable in Discord's list"
        return
    }

    # Full relative path, folder included - see Deploy-Stub-Windows.
    Write-Ok "Target exe: $($exe.name)"
    return [PSCustomObject]@{ ExeName = $exe.name; DisplayName = $chosen.name }
}

function Invoke-QuestMirror {
    param([string]$RawName, [int]$PresetExeChoice = 0, [bool]$Interactive = $true, [bool]$Queue = $false)

    $game = Resolve-QuestGame -RawName $RawName -PresetExeChoice $PresetExeChoice -Interactive $Interactive
    if (-not $game) { return }

    # Discord credits several mirrors at once (confirmed live), so games start
    # immediately alongside each other; /queue opts into waiting instead.
    if ($Queue -and (Test-MirrorActive)) {
        $script:MirrorQueue.Enqueue([PSCustomObject]@{ ExeName = $game.ExeName; DisplayName = $game.DisplayName })
        Write-Ok "Queued `"$($game.DisplayName)`" - starts automatically once every running mirror finishes (position $($script:MirrorQueue.Count))"
        return
    }

    # Re-copying the stub over a running exe would fail on the file lock.
    if (@(Get-ActiveMirrorInfo | Where-Object { $_.ExeName -eq $game.ExeName }).Count -gt 0) {
        Write-Warn2 "$($game.DisplayName) is already running"
        return
    }

    Start-MirrorForGame -ExeName $game.ExeName -DisplayName $game.DisplayName
}

Initialize-Platform

if ($Idle) {
    if (-not $Dev) {
        Write-Err2 "-Idle is a dev feature - start the script with -Dev -Idle"
        exit 1
    }
    try {
        Invoke-DevIdle -RawName $GameName
    } catch {
        Write-Err2 "Unexpected error: $($_.Exception.Message)"
        exit 1
    }
} elseif ($GameName) {
    try {
        Invoke-QuestMirror -RawName $GameName -PresetExeChoice $ExeChoice -Interactive $false
    } catch {
        Write-Err2 "Unexpected error: $($_.Exception.Message)"
        exit 1
    }
} else {
    Write-BigBanner
    $platformLabel = if ($script:PlatformOS -eq 'darwin') { 'macOS' } else { 'Windows' }
    Write-Meta "Platform: $platformLabel"
    if ($Dev) { Write-Meta "Dev mode on - /dev [count] [seconds] [niche] and /dev idle [game] available" }
    Write-Meta "Each mirror runs ~17.5 min. Type /help for commands."

    while ($true) {
        Write-Host ""
        $gameInput = Read-MirrorCommand

        if ([string]::IsNullOrWhiteSpace($gameInput) -or $gameInput.Trim() -eq '/exit') {
            break
        }

        switch -Regex ($gameInput.Trim()) {
            '^/help$' { Show-Help; continue }
            '^/status$' { Show-ActiveMirrors; continue }
            '^/stop\s+all$' { Stop-AllMirrors; continue }
            '^/stop\s+(.+)$' { Stop-Mirror -Query $Matches[1].Trim(); continue }
            '^/queue\s+(.+)$' {
                Write-Divider
                try {
                    Invoke-QuestMirror -RawName $Matches[1].Trim() -Interactive $true -Queue $true
                } catch {
                    Write-Err2 "Unexpected error: $($_.Exception.Message)"
                }
                continue
            }
            '^/dev\s+idle(?:\s+(.+))?$' {
                if (-not $Dev) { Write-Err2 "Dev commands need the script started with -Dev"; continue }
                Write-Divider
                try {
                    Invoke-DevIdle -RawName $Matches[1]
                } catch {
                    Write-Err2 "Unexpected error: $($_.Exception.Message)"
                }
                continue
            }
            '^/dev(?:\s+batch)?(?:\s+(\d+))?(?:\s+(\d+))?(?:\s+(niche|popular))?$' {
                if (-not $Dev) { Write-Err2 "Dev commands need the script started with -Dev"; continue }
                $count = if ($Matches[1]) { [int]$Matches[1] } else { 100 }
                $secs = if ($Matches[2]) { [int]$Matches[2] } else { 15 }
                $mode = if ($Matches[3]) { $Matches[3].ToLowerInvariant() } else { 'popular' }
                Write-Divider
                try {
                    Invoke-DevBatch -Count $count -Seconds $secs -Mode $mode
                } catch {
                    Write-Err2 "Unexpected error: $($_.Exception.Message)"
                }
                continue
            }
            '^/' {
                # Otherwise a mistyped command gets looked up as a game name
                # and silently starts a mirror for whatever it fuzzy-matches.
                Write-Err2 "Unknown command '$($gameInput.Trim())' - type /help"
                continue
            }
            default {
                Write-Divider
                try {
                    Invoke-QuestMirror -RawName $gameInput -Interactive $true
                } catch {
                    Write-Err2 "Unexpected error: $($_.Exception.Message)"
                }
                continue
            }
        }
    }

    Write-Host ""
    if ($script:MirrorQueue.Count -gt 0) {
        Write-Warn2 "$($script:MirrorQueue.Count) queued game(s) will NOT start - the queue only advances while this window is open"
    }
    Write-Meta "Bye - running mirrors keep going until they expire."
}
