# check-windows-exporter.ps1
# Run on the Windows target as Administrator to diagnose windows_exporter issues.
# Usage: powershell -ExecutionPolicy Bypass -File .\check-windows-exporter.ps1

function Show-Header($text) {
    Write-Host ""
    Write-Host "=== $text ===" -ForegroundColor Cyan
}

function Show-OK($text)   { Write-Host $text -ForegroundColor Green  }
function Show-WARN($text) { Write-Host $text -ForegroundColor Yellow }
function Show-FAIL($text) { Write-Host $text -ForegroundColor Red    }

# --- 1. Installation ---
Show-Header "windows_exporter installation"

$svcName = "windows_exporter"
$svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue

# Find the binary via the service or common paths
$exePath = $null
if ($svc) {
    $wmi = Get-WmiObject Win32_Service -Filter "Name='$svcName'" -ErrorAction SilentlyContinue
    if ($wmi) { $exePath = ($wmi.PathName -replace '"','').Split(' ')[0] }
}
if (-not $exePath) {
    $candidates = @(
        "C:\Program Files\windows_exporter\windows_exporter.exe",
        "C:\windows_exporter\windows_exporter.exe"
    )
    $exePath = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}

if ($exePath -and (Test-Path $exePath)) {
    Show-OK "Binary: $exePath"
    $ver = (Get-Item $exePath).VersionInfo.ProductVersion
    if ($ver) { Write-Host "Version: $ver" }
} else {
    Show-FAIL "windows_exporter binary not found."
    Write-Host "Download from: https://github.com/prometheus-community/windows_exporter/releases"
    Write-Host "Install: msiexec /i windows_exporter-*.msi ENABLED_COLLECTORS=cpu,memory,logical_disk,net,os,system,cs"
    exit 1
}

# --- 2. Service status ---
Show-Header "Service status"
if ($svc) {
    if ($svc.Status -eq "Running") {
        Show-OK "windows_exporter service: $($svc.Status)"
    } else {
        Show-FAIL "windows_exporter service: $($svc.Status)"
        Show-WARN "Fix: Start-Service windows_exporter"
    }
    $startType = (Get-WmiObject Win32_Service -Filter "Name='$svcName'").StartMode
    Write-Host "Start mode: $startType"
} else {
    Show-FAIL "Service 'windows_exporter' not found."
    Show-WARN "The MSI should have registered it. Try reinstalling."
}

# --- 3. Port 9182 listening ---
Show-Header "Port 9182 (Prometheus metrics)"
$listener = Get-NetTCPConnection -LocalPort 9182 -State Listen -ErrorAction SilentlyContinue
if ($listener) {
    Show-OK "Port 9182 is LISTENING"
    $pid9182 = ($listener | Select-Object -First 1).OwningProcess
    $proc = Get-Process -Id $pid9182 -ErrorAction SilentlyContinue
    if ($proc) { Write-Host "Held by PID $pid9182 ($($proc.Name))" }
} else {
    Show-FAIL "Port 9182 is NOT listening."
    if ($svc -and $svc.Status -ne "Running") {
        Show-WARN "Service is not running - start it first: Start-Service windows_exporter"
    } else {
        Show-WARN "Service is running but not bound to 9182. Check --telemetry.addr flag or service arguments."
    }
}

# --- 4. Service command line / collectors ---
Show-Header "Service command line (collectors and listen address)"
if ($exePath) {
    $wmi2 = Get-WmiObject Win32_Service -Filter "Name='$svcName'" -ErrorAction SilentlyContinue
    if ($wmi2 -and $wmi2.PathName) {
        Write-Host $wmi2.PathName
    } else {
        Show-WARN "Could not read service command line."
    }
}

# --- 5. Firewall ---
Show-Header "Windows Firewall - port 9182"
$fwRules = Get-NetFirewallRule -Direction Inbound -Enabled True -ErrorAction SilentlyContinue |
    Where-Object {
        try { ($_ | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue).LocalPort -eq "9182" } catch { $false }
    }
if ($fwRules) {
    Show-OK "Firewall rule found:"
    $fwRules | Select-Object DisplayName, Enabled, Action | Format-Table -AutoSize
} else {
    Show-FAIL "No inbound firewall rule for port 9182."
    Show-WARN "Fix:"
    Write-Host "  New-NetFirewallRule -DisplayName 'windows_exporter' -Direction Inbound -Protocol TCP -LocalPort 9182 -Action Allow"
}

# --- 6. Local HTTP test ---
Show-Header "Local HTTP test (http://localhost:9182/metrics)"
try {
    $resp = Invoke-WebRequest -Uri "http://localhost:9182/metrics" -UseBasicParsing -TimeoutSec 5 -ErrorAction Stop
    Show-OK "HTTP $($resp.StatusCode) - metrics endpoint is responding."
    $lineCount = ($resp.Content -split "`n").Count
    Write-Host "Response: $lineCount lines"
    # Show a few metric names
    $sample = ($resp.Content -split "`n") | Where-Object { $_ -match "^# HELP" } | Select-Object -First 8
    Write-Host "Sample metrics:"
    $sample | ForEach-Object { Write-Host "  $_" }
} catch {
    Show-FAIL "HTTP request failed: $($_.Exception.Message)"
    if ($listener) {
        Show-WARN "Port is listening but HTTP failed - possible bind address issue (listening on 127.0.0.1 only?)"
        Show-WARN "Check service args for --telemetry.addr=:9182 (not 127.0.0.1:9182)"
    } else {
        Show-WARN "Port is not listening - service may not be running."
    }
}

# --- 7. Remote reachability hint ---
Show-Header "Remote access"
$myIPs = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -ne "127.0.0.1" }).IPAddress
Write-Host "This machine's IP addresses:"
$myIPs | ForEach-Object { Write-Host "  $_" }
Write-Host ""
Write-Host "From the Prometheus/Docker host, test with:"
foreach ($ip in $myIPs) {
    Write-Host "  curl http://${ip}:9182/metrics | head -5"
}

# --- 8. Recent Event Log entries ---
Show-Header "Event Log - windows_exporter (last 10 entries)"
$events = Get-EventLog -LogName Application -Source "*windows_exporter*" -Newest 10 -ErrorAction SilentlyContinue
if ($events) {
    $events | Select-Object TimeGenerated, EntryType, Message | Format-Table -AutoSize -Wrap
} else {
    Write-Host "No Application log entries for windows_exporter."
    # Try System log
    $sysevt = Get-EventLog -LogName System -Newest 5 -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match "windows_exporter" }
    if ($sysevt) {
        $sysevt | Select-Object TimeGenerated, EntryType, Message | Format-Table -AutoSize -Wrap
    } else {
        Write-Host "No System log entries either. Check service status above."
    }
}

# --- 9. Summary ---
Show-Header "Summary"
$ok = $true
if (-not $svc -or $svc.Status -ne "Running") { Show-FAIL "Service not running"; $ok = $false }
if (-not $listener)                           { Show-FAIL "Port 9182 not listening"; $ok = $false }
if (-not $fwRules)                            { Show-WARN "No firewall rule for 9182 (needed for remote access)" }
if ($ok) {
    Show-OK "windows_exporter appears healthy locally."
    Write-Host "If Prometheus still can't scrape, check:"
    Write-Host "  1. Firewall rule allows the Docker host IP"
    Write-Host "  2. Service is listening on 0.0.0.0:9182, not 127.0.0.1:9182"
    Write-Host "  3. prometheus.yml has the correct IP and port (9182)"
}
