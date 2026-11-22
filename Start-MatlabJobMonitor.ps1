param([string]$BindAddress, [int]$Port = 8765)

$ErrorActionPreference = 'Stop'
if (-not $BindAddress) {
    $BindAddress = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
        Where-Object { $_.NetworkInterfaceType -eq 'Wireless80211' -and $_.OperationalStatus -eq 'Up' } |
        ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
        Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -notlike '169.254.*' } |
        Select-Object -First 1 -ExpandProperty Address
    if (-not $BindAddress) { throw 'No active Wi-Fi IPv4 address. Pass -BindAddress explicitly.' }
    $BindAddress = $BindAddress.ToString()
}
$url = "http://$($BindAddress):$Port"
function Test-Dashboard {
    try {
        $reply = Invoke-RestMethod -Uri "$url/api/jobs" -TimeoutSec 1
        return ($reply.PSObject.Properties.Name -contains 'jobs' -and
                $reply.PSObject.Properties.Name -contains 'server_time')
    } catch { return $false }
}

$mutex = [System.Threading.Mutex]::new($false, "Local\MATLABJobMonitor-$Port")
try {
    try { $locked = $mutex.WaitOne(12000) }
    catch [System.Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw "Timed out waiting for dashboard startup on port $Port." }
    if (-not (Test-Dashboard)) {
        $python = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
        $process = Start-Process -FilePath $python -ArgumentList @('dashboard.py','--bind',$BindAddress,'--port',$Port) -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -PassThru
        for ($attempt = 0; $attempt -lt 10; $attempt++) {
            if (Test-Dashboard) { break }
            if ($process.HasExited) { throw "Dashboard exited during startup. Check port $Port and address $BindAddress." }
            Start-Sleep -Milliseconds 200
        }
        if (-not (Test-Dashboard)) { throw "Dashboard did not respond at $url." }
    }
    Write-Output "Dashboard: $url/"
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}

