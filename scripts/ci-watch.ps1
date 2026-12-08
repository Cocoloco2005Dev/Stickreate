# Push the current branch, wait for the iOS Fast Verify run, and pull its
# artifacts into %TEMP%\stickreate-ci\<runid>. Prints the run URL and path.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File scripts\ci-watch.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\ci-watch.ps1 -TimeoutMinutes 40

[CmdletBinding()]
param(
    [string]$Branch = "rework",
    [string]$WorkflowName = "iOS Fast Verify",
    [int]$TimeoutMinutes = 30
)

$ErrorActionPreference = "Stop"

function Stop-WithError([string]$Message) {
    Write-Host $Message -ForegroundColor Red
    exit 1
}

$gh = (Get-Command gh -ErrorAction SilentlyContinue)
if (-not $gh) { Stop-WithError "gh CLI not found on PATH" }
$ghPath = $gh.Source

$repoRoot = (git rev-parse --show-toplevel 2>$null)
if (-not $repoRoot) { Stop-WithError "not inside a git repository" }
Push-Location $repoRoot

try {
    Write-Host "Pushing $Branch ..."
    git push origin "HEAD:$Branch"
    if ($LASTEXITCODE -ne 0) { Stop-WithError "git push failed ($LASTEXITCODE)" }

    $head = (git rev-parse HEAD).Trim()
    Write-Host "HEAD $head"

    # The push may take a few seconds to show up as a run.
    $run = $null
    $deadline = (Get-Date).AddSeconds(90)
    while (-not $run -and (Get-Date) -lt $deadline) {
        $json = gh run list --branch=$Branch --limit 10 --json databaseId,status,conclusion,headSha,createdAt,url,workflowName
        if ($LASTEXITCODE -eq 0 -and $json) {
            $runs = $json | ConvertFrom-Json
            $run = $runs | Where-Object { $_.headSha -eq $head -and $_.workflowName -eq $WorkflowName } |
                Sort-Object { [datetime]$_.createdAt } -Descending | Select-Object -First 1
        }
        if (-not $run) { Start-Sleep -Seconds 5 }
    }
    if (-not $run) { Stop-WithError "no '$WorkflowName' run for $head on $Branch" }

    $runId = $run.databaseId
    $runUrl = $run.url
    Write-Host "Watching run $runId"
    Write-Host $runUrl

    $log = Join-Path $env:TEMP "stickreate-ci-watch-$runId.log"
    $errLog = "$log.err"
    $proc = Start-Process -FilePath $ghPath `
        -ArgumentList @("run", "watch", "$runId", "--exit-status", "--interval", "20") `
        -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError $errLog

    $watchDeadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while (-not $proc.HasExited -and (Get-Date) -lt $watchDeadline) {
        Start-Sleep -Seconds 5
        $proc.Refresh()
    }
    if (-not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        Write-Host "watch timed out after $TimeoutMinutes min; artifacts may be missing" -ForegroundColor Yellow
    }

    $info = gh run view "$runId" --json status,conclusion,url | ConvertFrom-Json
    Write-Host ("status={0} conclusion={1}" -f $info.status, $info.conclusion)
    Write-Host $info.url

    # Per-job elapsed time: says which job ate the wall clock.
    $jobsJson = gh run view "$runId" --json jobs
    if ($LASTEXITCODE -eq 0 -and $jobsJson) {
        Write-Host "--- job timings ---"
        foreach ($j in ($jobsJson | ConvertFrom-Json).jobs) {
            if (-not $j.startedAt) { continue }
            $start = [datetime]$j.startedAt
            $end = Get-Date
            if ($j.completedAt) { $end = [datetime]$j.completedAt }
            $secs = [int]($end - $start).TotalSeconds
            Write-Host ("  {0,-26} {1,-12} {2}m{3:00}s" -f $j.name, $j.conclusion, [int]($secs / 60), ($secs % 60))
        }
    }

    # Compiler diagnostics only: unique 'error:' lines, runner path stripped.
    if ($info.conclusion -ne "success") {
        Write-Host "--- compiler errors (unique) ---" -ForegroundColor Yellow
        $errFile = Join-Path $env:TEMP "stickreate-ci-errors-$runId.txt"
        gh run view "$runId" --log-failed > $errFile
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $errFile)) {
            Write-Host "  (gh could not read the failed log)"
        }
        else {
            $repoName = Split-Path -Path $repoRoot -Leaf
            $runnerPrefix = "^/[^:]*?/$([regex]::Escape($repoName))/$([regex]::Escape($repoName))/"
            $errs = @()
            foreach ($line in (Get-Content -Path $errFile)) {
                if ($line -notmatch "error:") { continue }
                # gh prefixes each line with "job<TAB>step<TAB>timestamp ".
                $line = $line -replace "^[^\t]*\t[^\t]*\t[^\t]+? ", ""
                $line = $line -replace $runnerPrefix, ""
                $errs += $line.Trim()
            }
            $uniq = @($errs | Sort-Object -Unique)
            if ($uniq.Count -eq 0) {
                Write-Host "  (no 'error:' lines in the failed log)"
            }
            else {
                $uniq | Select-Object -First 40 | ForEach-Object { Write-Host "  $_" }
                if ($uniq.Count -gt 40) { Write-Host ("  ... {0} more in {1}" -f ($uniq.Count - 40), $errFile) }
            }
        }
    }

    $dest = Join-Path (Join-Path $env:TEMP "stickreate-ci") "$runId"
    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    gh run download "$runId" --dir $dest
    if ($LASTEXITCODE -ne 0) { Write-Host "artifact download failed (run may still be running)" -ForegroundColor Yellow }

    Write-Host "Artifacts: $dest"

    if (Test-Path $log) { Write-Host "--- gh run watch output ---"; Get-Content $log -Tail 20 }

    if ($info.conclusion -ne "success") { exit 1 }
    exit 0
}
finally {
    Pop-Location
}
