<#
.SYNOPSIS
  APOGEE on Windows: setup, run, background task, firewall, status.

.DESCRIPTION
  The board build uses deploy.sh, systemd and Avahi. None of those exist here,
  so this replaces them:

    systemd unit      -> a Scheduled Task triggered at logon
    journalctl        -> a log file under the data directory
    apogee.local      -> printed LAN address (Windows has no mDNS responder)
    ufw / iptables    -> a Windows Defender Firewall rule, private profile only

  Usage:
    .\apogee.ps1 setup         create the virtualenv and install dependencies
    .\apogee.ps1 start         run in this window (Ctrl+C to stop)
    .\apogee.ps1 install-task  start automatically at logon, no console window
    .\apogee.ps1 remove-task   stop starting automatically; keeps the data
    .\apogee.ps1 status        health, catalogue age and freshness
    .\apogee.ps1 logs          follow the log file
    .\apogee.ps1 allow-lan     open the port to the local network (needs admin)
    .\apogee.ps1 block-lan     close it again (needs admin)
    .\apogee.ps1 open          open the UI in the default browser
    .\apogee.ps1 test          run the test suite

  Written for Windows PowerShell 5.1, which ships with Windows and has no
  '&&', no ternary and no null-coalescing operator. It runs unchanged on
  PowerShell 7.
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('setup', 'start', 'install-task', 'remove-task', 'status',
                 'logs', 'allow-lan', 'block-lan', 'open', 'test', 'help')]
    [string]$Command = 'help'
)

$ErrorActionPreference = 'Stop'

$Here = Split-Path -Parent $MyInvocation.MyCommand.Definition
$Venv = Join-Path $Here '.venv'
$VenvPy = Join-Path $Venv 'Scripts\python.exe'
$VenvPyw = Join-Path $Venv 'Scripts\pythonw.exe'
$Entry = Join-Path $Here 'python\main.py'
$TaskName = 'APOGEE satellite tracking station'

if ($env:APOGEE_PORT) { $Port = $env:APOGEE_PORT } else { $Port = '8090' }
if ($env:APOGEE_DATA_DIR) {
    $DataDir = $env:APOGEE_DATA_DIR
} else {
    $DataDir = Join-Path $env:LOCALAPPDATA 'APOGEE'
}
$LogFile = Join-Path $DataDir 'apogee.log'

function Write-Info  { param($m) Write-Host "[apogee] $m" -ForegroundColor Cyan }
function Write-Warn  { param($m) Write-Host "[apogee] $m" -ForegroundColor Yellow }
function Write-Fail  { param($m) Write-Host "[apogee] $m" -ForegroundColor Red; exit 1 }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Venv {
    if (-not (Test-Path $VenvPy)) {
        Write-Fail "no virtualenv yet. Run:  .\apogee.ps1 setup"
    }
}

function Get-LanAddress {
    # The address someone on the same network would actually type. Filter out
    # loopback, APIPA and the virtual adapters Hyper-V, WSL and Docker leave
    # behind -- offering 172.29.x.x as "the LAN address" sends people in
    # circles.
    try {
        $candidates = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object {
                $_.IPAddress -ne '127.0.0.1' -and
                $_.PrefixOrigin -ne 'WellKnown' -and
                $_.IPAddress -notlike '169.254.*' -and
                $_.InterfaceAlias -notmatch 'Loopback|vEthernet|WSL|Docker|Hyper-V'
            }
        $best = $candidates | Sort-Object -Property InterfaceMetric | Select-Object -First 1
        if ($best) { return $best.IPAddress }
    } catch {
        # Get-NetIPAddress is absent on very old builds; not worth failing over.
    }
    return $null
}

# --- commands --------------------------------------------------------------

function Invoke-Setup {
    $python = $null
    foreach ($candidate in @('python', 'py')) {
        $found = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($found) { $python = $found.Source; break }
    }
    if (-not $python) {
        Write-Fail "Python not found. Install 3.11 or newer from python.org or the Microsoft Store, then reopen this window."
    }

    if (-not (Test-Path $VenvPy)) {
        Write-Info "creating virtualenv at $Venv"
        & $python -m venv $Venv
        if ($LASTEXITCODE -ne 0) { Write-Fail "could not create the virtualenv" }
    } else {
        Write-Info "virtualenv already present"
    }

    # Check the interpreter version from inside the venv rather than trusting
    # whichever `python` was on PATH: the launcher may resolve to a different
    # build than the one that created it.
    $version = & $VenvPy -c "import sys; print('%d.%d' % sys.version_info[:2])"
    if ([version]$version -lt [version]'3.11') {
        Write-Fail "Python $version is too old; this needs 3.11 or newer (it uses PEP 604 unions at runtime)."
    }
    Write-Info "using Python $version"

    Write-Info "installing dependencies (all prebuilt wheels, no compiler needed)"
    & $VenvPy -m pip install --quiet --upgrade pip
    & $VenvPy -m pip install --quiet -r (Join-Path $Here 'requirements-windows.txt')
    if ($LASTEXITCODE -ne 0) { Write-Fail "dependency install failed" }

    New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
    Write-Info "data directory: $DataDir"
    Write-Info "ready.  .\apogee.ps1 start"
    Write-Info "First run fetches ~30 CelesTrak groups spaced 2.5 s apart, then"
    Write-Info "computes passes in the background. The UI is usable throughout."
}

function Invoke-Start {
    Assert-Venv
    Write-Info "starting on port $Port -- Ctrl+C to stop"
    Push-Location (Join-Path $Here 'python')
    try {
        & $VenvPy $Entry
    } finally {
        Pop-Location
    }
}

function Invoke-InstallTask {
    Assert-Venv
    if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
        Write-Fail "the ScheduledTasks module is not available on this build of Windows."
    }

    # pythonw.exe, not python.exe: otherwise a console window appears at every
    # logon and stays there. main.py detects the absent stdout and logs to
    # APOGEE_LOG_FILE instead.
    $action = New-ScheduledTaskAction -Execute $VenvPyw -Argument "`"$Entry`"" `
        -WorkingDirectory (Join-Path $Here 'python')
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero)

    Write-Info "registering scheduled task '$TaskName'"
    try {
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
            -Settings $settings -Description 'Self-hosted satellite tracking station' `
            -Force | Out-Null
    } catch {
        Write-Fail "could not register the task: $($_.Exception.Message)`n  Try again from an elevated PowerShell window."
    }

    # The task inherits the user environment, not this shell's, so the log
    # path has to be persisted rather than exported.
    [Environment]::SetEnvironmentVariable('APOGEE_LOG_FILE', $LogFile, 'User')
    Write-Info "logging to $LogFile"
    Write-Info "starting it now"
    Start-ScheduledTask -TaskName $TaskName
    Write-Info "APOGEE will start at every logon.  .\apogee.ps1 status"
}

function Invoke-RemoveTask {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-Warn "no scheduled task registered"
        return
    }
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Info "task removed. The catalogue is untouched at $DataDir"
}

function Invoke-Status {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task) {
        $info = Get-ScheduledTaskInfo -TaskName $TaskName
        Write-Info "task: $($task.State), last run $($info.LastRunTime), result $($info.LastTaskResult)"
    } else {
        Write-Info "task: not registered (running in the foreground, or not running)"
    }

    try {
        $health = Invoke-RestMethod "http://127.0.0.1:$Port/healthz" -TimeoutSec 10
    } catch {
        Write-Warn "not responding on port $Port"
        return
    }

    Write-Host ""
    Write-Host ("  objects            {0:N0}" -f $health.objects)
    if ($null -eq $health.catalog_age_hours) {
        Write-Host "  catalogue age      never refreshed"
    } else {
        Write-Host ("  catalogue age      {0:N1} h" -f $health.catalog_age_hours)
    }
    # 'up' and 'healthy' are different questions: a station serving a
    # month-old catalogue is running but is not fine, and only this line says so.
    if ($health.catalog_stale) {
        Write-Host "  freshness          STALE" -ForegroundColor Red
    } else {
        Write-Host "  freshness          ok" -ForegroundColor Green
    }
    Write-Host "  computing passes   $($health.passes_computing)"
    Write-Host ""
}

function Invoke-Logs {
    if (-not (Test-Path $LogFile)) {
        Write-Warn "no log file at $LogFile"
        Write-Warn "a foreground run logs to its own window; the log file is written"
        Write-Warn "by the scheduled task, or when APOGEE_LOG_FILE is set."
        return
    }
    Write-Info "following $LogFile -- Ctrl+C to stop"
    Get-Content $LogFile -Tail 100 -Wait
}

function Invoke-AllowLan {
    if (-not (Test-Admin)) {
        Write-Fail "this needs an elevated PowerShell window (right-click, Run as administrator)."
    }
    # Private and Domain only. Adding Public would expose the station on every
    # coffee-shop network the machine ever joins, which is not what anyone
    # opening a port on their home LAN is asking for.
    Write-Info "opening TCP $Port on private and domain networks"
    New-NetFirewallRule -DisplayName "APOGEE $Port" -Direction Inbound `
        -Action Allow -Protocol TCP -LocalPort $Port -Profile Private,Domain `
        -ErrorAction SilentlyContinue | Out-Null

    [Environment]::SetEnvironmentVariable('APOGEE_HOST', '0.0.0.0', 'User')
    $env:APOGEE_HOST = '0.0.0.0'
    Write-Info "APOGEE_HOST set to 0.0.0.0 for your account; restart APOGEE to bind it"

    $address = Get-LanAddress
    if ($address) {
        Write-Info "other machines can then reach it at http://${address}:$Port"
    } else {
        Write-Warn "could not determine a LAN address; check ipconfig"
    }
    Write-Warn "Windows has no mDNS responder, so there is no apogee.local here."
    Write-Warn "Use the IP, or add a DHCP reservation and a hosts entry."
}

function Invoke-BlockLan {
    if (-not (Test-Admin)) {
        Write-Fail "this needs an elevated PowerShell window."
    }
    Remove-NetFirewallRule -DisplayName "APOGEE $Port" -ErrorAction SilentlyContinue
    [Environment]::SetEnvironmentVariable('APOGEE_HOST', '127.0.0.1', 'User')
    $env:APOGEE_HOST = '127.0.0.1'
    Write-Info "firewall rule removed and APOGEE_HOST set back to loopback"
    Write-Info "restart APOGEE for the bind change to take effect"
}

function Invoke-Open {
    Start-Process "http://127.0.0.1:$Port/"
}

function Invoke-Test {
    Assert-Venv
    Push-Location $Here
    try {
        & $VenvPy -m pytest tests -q
    } finally {
        Pop-Location
    }
}

switch ($Command) {
    'setup'        { Invoke-Setup }
    'start'        { Invoke-Start }
    'install-task' { Invoke-InstallTask }
    'remove-task'  { Invoke-RemoveTask }
    'status'       { Invoke-Status }
    'logs'         { Invoke-Logs }
    'allow-lan'    { Invoke-AllowLan }
    'block-lan'    { Invoke-BlockLan }
    'open'         { Invoke-Open }
    'test'         { Invoke-Test }
    default {
        Write-Host ""
        Write-Host "  APOGEE -- self-hosted satellite tracking station"
        Write-Host ""
        Write-Host "  .\apogee.ps1 setup         create the virtualenv, install dependencies"
        Write-Host "  .\apogee.ps1 start         run in this window"
        Write-Host "  .\apogee.ps1 install-task  start automatically at logon"
        Write-Host "  .\apogee.ps1 remove-task   stop starting automatically"
        Write-Host "  .\apogee.ps1 status        health and catalogue freshness"
        Write-Host "  .\apogee.ps1 logs          follow the log file"
        Write-Host "  .\apogee.ps1 allow-lan     open the port to your LAN (admin)"
        Write-Host "  .\apogee.ps1 block-lan     close it again (admin)"
        Write-Host "  .\apogee.ps1 open          open the UI"
        Write-Host "  .\apogee.ps1 test          run the test suite"
        Write-Host ""
        Write-Host "  data directory: $DataDir"
        Write-Host ""
    }
}
