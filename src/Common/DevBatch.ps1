# ---------------------------------------------------------------------------
# Dev-only batch mode - runs many different games back to back for a few
# seconds each (e.g. for "played N different games" style badges). Only
# reachable via the /dev batch REPL command, which only exists when the
# script is started with -Dev - the `irm | iex` one-liner can't pass
# parameters, so regular users never see it. Blocks the prompt while it
# runs; Esc aborts.
# ---------------------------------------------------------------------------

function Get-DevBatchGames {
    param($Apps, [int]$Count, [ValidateSet('popular', 'niche')][string]$Mode = 'popular')

    # The detectable list is self-registered by any developer, so lots of
    # entries are obscure/test apps. Storefront links are the same "this is
    # a real release" signal Find-GameMatch tie-breaks on.
    $candidates = foreach ($app in $Apps) {
        $exe = @($app.executables | Where-Object { $_.os -eq $script:AppOsKey -and -not $_.is_launcher -and $_.name -notlike '>*' }) | Select-Object -First 1
        if ($exe) {
            [PSCustomObject]@{
                ExeName = $exe.name
                DisplayName = $app.name
                Links = Get-StorefrontLinkCount $app
            }
        }
    }

    # Skip exe names several apps share (game.exe, launcher.exe, ...) -
    # Discord could credit any one of those apps, quite possibly one that
    # already counted, so they're not reliably a *different* game. Keyed on
    # the bare filename, folder ignored, to stay on the safe side.
    $exeCounts = @{}
    foreach ($c in $candidates) {
        $key = (Split-Path $c.ExeName -Leaf).ToLowerInvariant()
        $exeCounts[$key] = 1 + [int]$exeCounts[$key]
    }
    $unique = @($candidates | Where-Object { $_.ExeName -and $exeCounts[(Split-Path $_.ExeName -Leaf).ToLowerInvariant()] -eq 1 })

    if ($Mode -eq 'niche') {
        # Exactly one storefront link is mostly small real Steam releases
        # (~6k of them); zero links is mostly tools/emulators/test apps
        # ("imgui sample", Mudlet, ...), so those stay excluded. Random, so
        # repeated runs keep hitting games that haven't counted yet.
        $pool = @($unique | Where-Object { $_.Links -eq 1 })
        return @($pool | Get-Random -Count ([math]::Min($Count, $pool.Count)))
    }
    # Random sample from a pool ~3x bigger than asked for, so the picks stay
    # well-known but rerunning doesn't replay the exact same list (and
    # Get-Random also shuffles the play order).
    $pool = @($unique | Sort-Object -Property Links -Descending | Select-Object -First ($Count * 3))
    return @($pool | Get-Random -Count ([math]::Min($Count, $pool.Count)))
}

function Test-DevBatchAbort {
    # KeyAvailable throws when stdin is redirected - treat that as "no key".
    try {
        while ([Console]::KeyAvailable) {
            if ([Console]::ReadKey($true).Key -eq 'Escape') { return $true }
        }
    } catch {
    }
    return $false
}

function Remove-DevStub {
    param([string]$Target)
    # 100 copies of the stub would otherwise pile up in the mirrors dir.
    # The image can stay locked for a moment after the process exits.
    for ($try = 0; $try -lt 10 -and $Target -and (Test-Path -LiteralPath $Target); $try++) {
        Remove-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $Target) { Start-Sleep -Milliseconds 200 }
    }
    # Also drop the now-empty game folders the stub was nested in.
    $dir = if ($Target) { Split-Path $Target }
    while ($dir -and $dir.Length -gt $script:MirrorsDir.Length -and -not (Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        $dir = Split-Path $dir
    }
}

function Invoke-DevBatch {
    param([int]$Count = 100, [int]$Seconds = 15, [string]$Mode = 'popular')

    if ((Test-MirrorActive) -or $script:MirrorQueue.Count -gt 0) {
        Write-Err2 "A mirror is running or queued - /stop all first"
        return
    }

    $games = @(Get-DevBatchGames -Apps (Get-DetectableApps) -Count $Count -Mode $Mode)
    if ($games.Count -eq 0) {
        Write-Err2 "No games with a known executable for this platform"
        return
    }

    $minutes = [math]::Ceiling($games.Count * ($Seconds + 3) / 60)
    Write-Step "Dev batch ($Mode): $($games.Count) games x ${Seconds}s (~$minutes min) - press Esc to abort"

    $ok = 0
    $failed = 0
    $aborted = $false
    for ($i = 0; $i -lt $games.Count; $i++) {
        $g = $games[$i]
        Write-Host ("  [{0,3}/{1}] {2} ({3})" -f ($i + 1), $games.Count, $g.DisplayName, $g.ExeName) -ForegroundColor Gray

        $script:MirrorNameMap[$g.ExeName] = $g.DisplayName
        # One bad game mustn't take down a ~25 minute run.
        $target = $null
        try {
            $target = Deploy-Stub -ExeName $g.ExeName
            $proc = Start-Mirror -ExePath $target -Seconds $Seconds

            if ($proc.Alive) {
                # The stub exits on its own after $Seconds; the grace period only
                # matters if it somehow doesn't.
                $deadline = (Get-Date).AddSeconds($Seconds + 5)
                while ((Get-Date) -lt $deadline -and (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)) {
                    if (Test-DevBatchAbort) { $aborted = $true; break }
                    Start-Sleep -Milliseconds 250
                }
                Stop-MirrorProcess -ProcessId $proc.Id
                $ok++
            } else {
                $failed++
            }
        } catch {
            Write-Err2 "Failed: $($_.Exception.Message)"
            $failed++
        } finally {
            Remove-DevStub -Target $target
        }

        if ($aborted) {
            Write-Warn2 "Aborted after $($i + 1) of $($games.Count)"
            break
        }
    }

    Write-Ok "Dev batch done - $ok ran, $failed failed to start"
}
