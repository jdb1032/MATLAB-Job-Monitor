param(
    [ValidateRange(1, 65535)]
    [int]$Port = 8765
)

$ErrorActionPreference = 'Stop'
$listeners = @(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $Port)
if ($listeners.Count -eq 0) {
    Write-Output "Dashboard is already stopped on port $Port."
    return
}

$stopped = $false
foreach ($processId in ($listeners.OwningProcess | Sort-Object -Unique)) {
    $owner = Get-CimInstance Win32_Process -Filter "ProcessId = $processId"
    if ($owner.Name -notmatch '^python(?:w)?\.exe$' -or
        $owner.CommandLine -notmatch '(?i)(?:^|[\s"\\/])dashboard\.py(?=[\s"]|$)') {
        continue
    }

    $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
    if (-not $process) { continue }
    # Hold the original process handle so a recycled PID cannot be stopped.
    try {
        $null = $process.Handle
        if ($process.StartTime.ToUniversalTime() -ne $owner.CreationDate.ToUniversalTime()) {
            # WMI timestamps carry microsecond precision.
            if ([Math]::Abs(($process.StartTime - $owner.CreationDate).Ticks) -gt 10) { continue }
        }
        $process.Kill()
        if (-not $process.WaitForExit(5000)) { throw "Dashboard did not exit within five seconds." }
        $stopped = $true
    } finally {
        $process.Dispose()
    }
}
if (-not $stopped) { throw "No Python dashboard.py process was identified on port $Port." }
Write-Output "Dashboard stopped on port $Port."

