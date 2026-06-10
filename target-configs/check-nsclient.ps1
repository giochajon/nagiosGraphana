# check-nsclient.ps1
# Run on the Windows target as Administrator to diagnose NSClient++ / NRPE issues.
# Usage: powershell -ExecutionPolicy Bypass -File .\check-nsclient.ps1

# --- Find NSClient++ directory ---
$NscDir = $null
if     (Test-Path "C:\Program Files\NSClient++")      { $NscDir = "C:\Program Files\NSClient++" }
elseif (Test-Path "C:\Program Files (x86)\NSClient++") { $NscDir = "C:\Program Files (x86)\NSClient++" }

$IniFile = $null
if ($NscDir) { $IniFile = Join-Path $NscDir "nsclient.ini" }

function Show-Header($text) {
    Write-Host ""
    Write-Host "=== $text ===" -ForegroundColor Cyan
}

# --- 1. Installation ---
Show-Header "NSClient++ installation"
if ($NscDir) {
    Write-Host "Found at: $NscDir" -ForegroundColor Green
    $exe = Join-Path $NscDir "nscp.exe"
    if (Test-Path $exe) {
        $ver = (& $exe version 2>&1) | Select-Object -First 1
        Write-Host "Version: $ver"
    }
} else {
    Write-Host "NSClient++ NOT found." -ForegroundColor Red
    Write-Host "Download from https://nsclient.org/download/ and install with the NRPE module."
    exit 1
}

# --- 2. Service status ---
Show-Header "Service status"
$svc = Get-Service -Name "nscp" -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.Status -eq "Running") {
        Write-Host "nscp service: $($svc.Status)" -ForegroundColor Green
    } else {
        Write-Host "nscp service: $($svc.Status)" -ForegroundColor Red
        Write-Host "Fix: Start-Service nscp" -ForegroundColor Yellow
    }
} else {
    Write-Host "Service 'nscp' not found." -ForegroundColor Red
}

# --- 3. Port 5666 listening ---
Show-Header "Port 5666 (NRPE)"
$listener = Get-NetTCPConnection -LocalPort 5666 -State Listen -ErrorAction SilentlyContinue
if ($listener) {
    Write-Host "Port 5666 is LISTENING" -ForegroundColor Green
} else {
    Write-Host "Port 5666 is NOT listening - NRPE module may not be enabled in nsclient.ini" -ForegroundColor Red
}

# --- 4. Firewall ---
Show-Header "Windows Firewall - port 5666"
$fwRules = Get-NetFirewallRule -Direction Inbound -Enabled True -ErrorAction SilentlyContinue |
    Where-Object { ($_ | Get-NetFirewallPortFilter).LocalPort -eq "5666" }
if ($fwRules) {
    Write-Host "Firewall rule found:" -ForegroundColor Green
    $fwRules | Select-Object DisplayName, Enabled, Action | Format-Table -AutoSize
} else {
    Write-Host "No inbound firewall rule for port 5666." -ForegroundColor Red
    Write-Host "Fix: New-NetFirewallRule -DisplayName 'NSClient NRPE' -Direction Inbound -Protocol TCP -LocalPort 5666 -Action Allow" -ForegroundColor Yellow
}

# --- 5. nsclient.ini key settings ---
Show-Header "nsclient.ini - allowed hosts"
if ($IniFile -and (Test-Path $IniFile)) {
    $ini = Get-Content $IniFile
    $ini | Select-String "allowed.hosts|allowed_hosts" | ForEach-Object { Write-Host $_ }

    Show-Header "nsclient.ini - modules"
    $ini | Select-String "NRPEServer|CheckSystem|CheckDisk|CheckExternalScripts" |
        ForEach-Object { Write-Host $_ }

    Show-Header "nsclient.ini - NRPE server settings (port / ssl)"
    $ini | Select-String "^\s*(port|use ssl|insecure|ssl)" | ForEach-Object { Write-Host $_ }
} else {
    Write-Host "nsclient.ini not found." -ForegroundColor Red
}

# --- 6. Self-test via nscp ---
Show-Header "Self-test: run each NRPE command locally"
if ($NscDir) {
    $nscp   = Join-Path $NscDir "nscp.exe"
    $checks = @(
        @{ name="check_cpu";       args="check_cpu" },
        @{ name="check_memory";    args="check_memory" },
        @{ name="check_drivesize"; args="check_drivesize drive=c: warn=75% crit=90%" },
        @{ name="check_uptime";    args="check_uptime warn=1d crit=1h" },
        @{ name="check_services";  args="check_service service=W32Time warn=none crit=not running" }
    )
    foreach ($c in $checks) {
        Write-Host -NoNewline "$($c.name): "
        $out = (& $nscp client --query $c.args 2>&1) -join " "
        Write-Host $out
    }
}

# --- 7. NSClient++ log (last 20 lines) ---
Show-Header "NSClient++ log (last 20 lines)"
$logCandidates = @(
    (Join-Path $NscDir "nsclient.log"),
    "$env:TEMP\nsclient.log",
    "C:\Windows\Temp\nsclient.log"
)
$logFile = $logCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($logFile) {
    Write-Host "Log: $logFile"
    Get-Content $logFile -Tail 20
} else {
    Write-Host "Log file not found."
}

# --- 8. What to fix ---
Show-Header "Common fixes for nsclient.ini"
Write-Host ""
Write-Host "1. Allowed hosts - add the Docker host IP:"
Write-Host "   [/settings/default]"
Write-Host "   allowed hosts = 127.0.0.1, 10.0.0.75"
Write-Host ""
Write-Host "2. Enable NRPE module:"
Write-Host "   [/modules]"
Write-Host "   NRPEServer = enabled"
Write-Host ""
Write-Host "3. SSL settings - disable SSL (Linux OpenSSL is incompatible with NSClient++ SSL):"
Write-Host "   [/settings/NRPE/server]"
Write-Host "   use ssl = false"
Write-Host "   insecure = true"
Write-Host ""
Write-Host "4. After editing nsclient.ini:"
Write-Host "   Restart-Service nscp"
