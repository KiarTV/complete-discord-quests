# ---------------------------------------------------------------------------
# Dev-only idle mode - keeps one mirror running while no real game is, and
# stops it as soon as one launches. Reachable via /dev idle [game] or
# -Dev -Idle [-GameName x]. Blocks the prompt while it runs; Esc leaves.
# Windows only: real games are recognized by their exe path and window.
# ---------------------------------------------------------------------------

# Lookup of ProcessName -> the list entries with that filename, built once.
function New-GameProcessIndex {
    param($Apps)

    $index = @{}
    foreach ($app in $Apps) {
        foreach ($e in $app.executables) {
            if ($e.os -ne $script:AppOsKey -or $e.is_launcher -or -not $e.name) { continue }
            # A leading '>' means "this bare filename" (>hl2.exe).
            $path = $e.name.TrimStart('>').ToLowerInvariant()
            # Bare javaw.exe would match every Java app - see the title check
            # in Get-RealGame instead.
            if ($path -eq 'javaw.exe') { continue }
            $key = $path.Substring($path.LastIndexOf('/') + 1) -replace '\.exe$'
            $entry = $index[$key]
            if (-not $entry) {
                $entry = [PSCustomObject]@{ AppId = $app.id; AppName = $app.name; Shared = $false; Paths = @{} }
                $index[$key] = $entry
            } elseif ($entry.AppId -ne $app.id) {
                $entry.Shared = $true
            }
            $entry.Paths["/$path"] = $app.name
        }
    }
    foreach ($key in 'java', 'javaw') {
        if (-not $index[$key]) { $index[$key] = [PSCustomObject]@{ AppId = $null; AppName = $null; Shared = $true; Paths = @{} } }
        $index[$key].Shared = $true
    }
    return $index
}

# First running process that is a real game, as "game (process.exe)", or $null.
function Get-RealGame {
    param($Index)

    # Split again: `powershell -File` passes "a,b" as one string.
    $ignored = @($IdleIgnore -split ',' | ForEach-Object { $_.Trim() -replace '\.exe$' })
    # Discord's list misses plenty of games, so anything with a window that
    # runs from a store's game folder counts too.
    $gameFolders = '/steamapps/common/([^/]+)/|/XboxGames/([^/]+)/|/Epic Games/(?!Launcher/)([^/]+)/'

    foreach ($p in Get-Process) {
        if ($p.ProcessName -in $ignored) { continue }
        $path = [QuestMirrorNative]::GetProcessPath($p.Id)
        if ($path -and $path.StartsWith($script:MirrorsDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($path) { $path = $path.Replace('\', '/') }

        $entry = $Index[$p.ProcessName]
        $folder = if ($path -match $gameFolders) { $Matches[1] + $Matches[2] + $Matches[3] }
        # shortcut: UWP games are missed (their window belongs to
        # ApplicationFrameHost), look the window up there if one matters.
        if ((-not $entry -and -not $folder) -or $p.MainWindowHandle -eq [IntPtr]::Zero) { continue }

        if ($path) {
            foreach ($suffix in $entry.Paths.Keys) {
                if ($path.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { return "$($entry.Paths[$suffix]) ($($p.ProcessName))" }
            }
            if ($folder) { return "$folder ($($p.ProcessName))" }
        } elseif (-not $entry.Shared) {
            # Unreadable path: elevated or anti-cheat - or a process (maybe our
            # own mirror) that is just exiting, which must not count.
            $exited = $false
            try { $exited = $p.HasExited } catch { }
            if (-not $exited) { return "$($entry.AppName) ($($p.ProcessName))" }
        }

        # Minecraft Java runs in a generic javaw.exe, and Lunar etc. don't use
        # the main class Discord's entry asks for, so go by title.
        # shortcut: modpacks that rename the window are missed, check the
        # command line for .minecraft if that comes up.
        if ($p.ProcessName -in 'java', 'javaw' -and
            $p.MainWindowTitle -match 'Minecraft(?! server)|Lunar Client|Badlion|Feather Client') {
            return "$($p.MainWindowTitle) ($($p.ProcessName))"
        }
    }
    return $null
}

# Stops by path rather than PID: Ctrl+C can land inside Start-Mirror, after
# the launch but before it has returned a PID.
function Stop-IdleMirror {
    param([string]$Target)
    if (-not $Target) { return }
    foreach ($p in @(Get-ActiveMirrorProcesses)) {
        $path = $null
        try { $path = $p.Path } catch { }
        if ($path -eq $Target) { Stop-MirrorProcess -ProcessId $p.Id }
    }
    Remove-DevStub -Target $Target
}

function Invoke-DevIdle {
    param([string]$RawName)

    if ($script:PlatformOS -ne 'win32') {
        Write-Err2 "Idle mode only works on Windows"
        return
    }

    $checkSeconds = 5
    $quietSeconds = 60
    $mirrorSeconds = 60 * 60

    $apps = Get-DetectableApps
    if ($RawName) {
        # Prints its own error when nothing matches.
        $game = Resolve-QuestGame -RawName $RawName -Apps $apps -PresetExeChoice $ExeChoice -Interactive $false
        if (-not $game) { return }
    } else {
        # -Count 1 would only choose between the 3 most linked games.
        $game = Get-DevBatchGames -Apps $apps -Count 100 | Select-Object -First 1
        if (-not $game) {
            Write-Err2 "No games with a known executable for this platform"
            return
        }
    }
    $index = New-GameProcessIndex -Apps $apps
    # Idle mode can run all day - don't keep the whole parsed list in memory.
    $apps = $null

    Write-Step "Idle mode: $($game.DisplayName) - press Esc to leave"

    $target = $null
    $mirrorId = $null
    $lastState = $null
    $quietSince = Get-Date
    try {
        while ($true) {
            # Games added with /queue still get their turn while idle blocks the prompt.
            Invoke-QueuePump

            $realGame = Get-RealGame -Index $index
            if ($realGame) { $quietSince = Get-Date }
            $active = @(Get-ActiveMirrorProcesses)
            $others = @($active | Where-Object { $_.Id -ne $mirrorId })

            $state = if ($realGame) {
                "Paused - $realGame is running"
            } elseif (-not (Get-Process -Name Discord, DiscordPTB, DiscordCanary -ErrorAction SilentlyContinue)) {
                "Waiting for Discord to start"
            } elseif ($others.Count -gt 0) {
                "Waiting for another mirror to finish ($($others[0].ProcessName))"
            } elseif ($target -and $active.Count -gt 0) {
                $lastState
            } elseif (((Get-Date) - $quietSince).TotalSeconds -lt $quietSeconds) {
                "Waiting for $quietSeconds seconds without a game"
            }

            if ($target -and ($state -ne $lastState -or -not $state)) {
                Stop-IdleMirror -Target $target
                $target = $null
                $mirrorId = $null
            }

            if (-not $state) {
                # A failed start mustn't end idle mode.
                try {
                    $script:MirrorNameMap[$game.ExeName] = $game.DisplayName
                    $target = Deploy-Stub -ExeName $game.ExeName
                    $proc = Start-Mirror -ExePath $target -Seconds $mirrorSeconds
                    if (-not $proc.Alive) { throw "it exited right away" }
                    $mirrorId = $proc.Id
                    $state = "Started $($game.DisplayName)"
                } catch {
                    $state = "Couldn't start $($game.DisplayName): $($_.Exception.Message)"
                    Stop-IdleMirror -Target $target
                    $target = $null
                    # Retry after the quiet period, not on every check.
                    $quietSince = Get-Date
                }
            }

            if ($state -ne $lastState) { Write-Meta "[$(Get-Date -Format 'HH:mm:ss')] $state" }
            $lastState = $state

            $deadline = (Get-Date).AddSeconds($checkSeconds)
            while ((Get-Date) -lt $deadline) {
                if (Test-DevBatchAbort) { return }
                Start-Sleep -Milliseconds 200
            }
        }
    } finally {
        Stop-IdleMirror -Target $target
        Write-Meta "Idle mode stopped"
    }
}
