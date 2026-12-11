<#
.SYNOPSIS
  First-time setup of vps_bridge on a Windows machine (the same VPS/PC that
  runs MetaTrader 5 -- see mt5_ea/scripts/install-ea.ps1 for the EA side).

.DESCRIPTION
  Double-click 0_Setup-Bridge.bat in this folder (or run this script from
  PowerShell). It does everything that can be automated and, for the few
  things that can't be, shows you exactly what to click/type and waits for
  you to press Enter before moving on.

  Automated:
  - Node.js: checks for it, installs it via winget if missing.
  - `npm install`.
  - .env: created from .env.example, with freshly generated random
    HMAC_SECRET and JWT_SECRET (only while the placeholder is still there --
    a secret you've already customized is never overwritten).
  - OpenSSL: looked for on PATH, in Git for Windows, and in the standard
    OpenSSL for Windows folders; installed via winget if missing.
  - TLS certificate (certs/server.crt + certs/server.key): a self-signed one
    with a proper Subject Alternative Name (localhost, this machine's name
    and IPs, and -PublicHost), so the phone can validate it. An existing
    certificate is kept (with a warning if it is about to expire or has no
    SAN) unless you pass -RegenerateCert.
  - `npm run build`.
  - Windows Firewall rule for the WSS port (needs an elevated PowerShell;
    otherwise you are walked through doing it by hand).
  - A first device access token (JWT) for the Android app.
  - Optionally a Scheduled Task to start the bridge at logon.

  Guided (you do these; the script waits after each):
  - Opening the WSS port in your VPS provider's own firewall, if it has one.
  - Starting the bridge.
  - Entering the URL / secret / token in the Android app.
  - The MT5 GUI-only steps (Algo Trading, hedging account, attach the EA).

  Idempotent: re-running after a successful run just re-installs/rebuilds
  and re-shows the values to paste into the app, without touching your .env
  or certs.

.PARAMETER RegisterStartupTask
  Also registers a Scheduled Task ("MetaTraderX-vps_bridge") that runs
  `npm start` at user logon, so the bridge survives reboots without a
  separate service manager. Off by default.

.PARAMETER EnableBridgeControlPanel
  Only meaningful together with -RegisterStartupTask. Registers `npm run
  supervise` instead of `npm start` -- a thin process supervisor that lets
  mt5_ea's on-chart Control Panel (see mt5_ea/ControlPanel.mqh) stop/restart
  the bridge remotely. Off by default: stopping the bridge disconnects every
  account routed through it, so this is an explicit opt-in, not the default
  startup path.

.PARAMETER RunElevated
  Only together with -RegisterStartupTask, and only when this script runs
  as administrator (right-click 0_Setup-Bridge.bat > Run as administrator).
  Registers the task with "Run with highest privileges", so the bridge, and
  every MetaTrader 5 terminal it starts, runs with administrator rights.
  MT5 installs its updates by itself and, where Windows' User Account
  Control is on, asks for administrator permission on the VPS desktop to do
  it; a terminal started with administrator rights is not asked, so updates
  install without anyone clicking that prompt.
  Off by default, because it is a security trade-off: the bridge listens on
  the internet-facing WSS port, and with this a flaw in it -- or in an EA,
  indicator or DLL running in one of its terminals -- runs with
  administrator rights. Without it the bridge still copies the newest MT5
  build on the VPS into each terminal before starting it
  (TERMINAL_SYNC_PROGRAM_FILES), so a new build normally needs the prompt
  answered once, not once per terminal. Re-run without -RunElevated to undo.

.PARAMETER PublicHost
  The public IP address or DNS name the phone will use to reach this
  machine. Added to the certificate's SAN and used to print the wss:// URL.
  If omitted you are asked for it (Enter to skip).

.PARAMETER DeviceId
  Label for the first access token (JWT "sub"). Default: my-phone.

.PARAMETER RegenerateCert
  Replace an existing certs/server.crt + server.key (the old pair is kept as
  *.bak). Use this when the certificate expired or lacks a SAN.

.PARAMETER Unattended
  Never pause for Enter and never ask questions; manual steps are only
  printed. For scripted/CI use.

.EXAMPLE
  .\setup-windows.ps1

.EXAMPLE
  .\setup-windows.ps1 -PublicHost 203.0.113.10 -RegisterStartupTask

.EXAMPLE
  .\setup-windows.ps1 -RegisterStartupTask -EnableBridgeControlPanel

.EXAMPLE
  .\setup-windows.ps1 -RegisterStartupTask -RunElevated
  (from a PowerShell opened with "Run as administrator")
#>
[CmdletBinding()]
param(
    [switch]$RegisterStartupTask,
    [switch]$EnableBridgeControlPanel,
    [switch]$RunElevated,
    [string]$PublicHost,
    [string]$DeviceId = "my-phone",
    [switch]$RegenerateCert,
    [switch]$Unattended
)

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Warn {
    param([string]$Message)
    Write-Host "!! $Message" -ForegroundColor Yellow
}

function Write-Ok {
    param([string]$Message)
    Write-Host "OK $Message" -ForegroundColor Green
}

# Shows a numbered to-do list for something only the user can do, then waits
# for Enter. In -Unattended mode it only prints.
function Show-ManualStep {
    param(
        [string]$Title,
        [string[]]$Instructions
    )
    Write-Host ""
    Write-Host "------------------------------------------------------------" -ForegroundColor Yellow
    Write-Host " MANUAL STEP: $Title" -ForegroundColor Yellow
    Write-Host "------------------------------------------------------------" -ForegroundColor Yellow
    $n = 1
    foreach ($line in $Instructions) {
        if ($line -eq "") { Write-Host ""; continue }
        if ($line.StartsWith("   ")) { Write-Host "      $($line.Trim())" }
        else { Write-Host "  $n. $line"; $n++ }
    }
    if (-not $Unattended) {
        Write-Host ""
        [void](Read-Host "When you have done this, press Enter to continue")
    }
}

function Confirm-Yes {
    param([string]$Question)
    if ($Unattended) { return $false }
    $answer = Read-Host "$Question [y/N]"
    return ($answer -match '^(y|yes)$')
}

# Winget installs update PATH in the registry but not in this running
# session; re-read it so a freshly installed tool is usable straight away.
function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $user = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = (@($machine, $user) | Where-Object { $_ }) -join ";"
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Find-OpenSsl {
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Join-Path $env:LOCALAPPDATA "Programs")) | Where-Object { $_ }
    $relative = @(
        "Git\usr\bin\openssl.exe",
        "Git\mingw64\bin\openssl.exe",
        "OpenSSL-Win64\bin\openssl.exe",
        "OpenSSL-Win32\bin\openssl.exe",
        "OpenSSL\bin\openssl.exe",
        "FireDaemon OpenSSL 3\bin\openssl.exe"
    )
    foreach ($root in $roots) {
        foreach ($rel in $relative) {
            $candidate = Join-Path $root $rel
            if (Test-Path $candidate) { return $candidate }
        }
    }
    return $null
}

function Install-OpenSsl {
    $found = Find-OpenSsl
    if ($found) { return $found }

    Write-Warn "OpenSSL was not found (checked PATH, Git for Windows and the standard OpenSSL folders)."
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        Write-Host "Installing OpenSSL via winget (ShiningLight.OpenSSL.Light)..."
        winget install -e --id ShiningLight.OpenSSL.Light --silent --accept-source-agreements --accept-package-agreements
        Update-SessionPath
        $found = Find-OpenSsl
        if ($found) { return $found }
        Write-Warn "winget finished but OpenSSL still can't be found."
    } else {
        Write-Warn "winget isn't available on this machine, so OpenSSL can't be installed automatically."
    }

    while (-not $found) {
        Show-ManualStep -Title "Install OpenSSL" -Instructions @(
            "Open https://slproweb.com/products/Win32OpenSSL.html in a browser.",
            "Download 'Win64 OpenSSL v3.x Light' (the .exe installer, NOT the .msi if both are offered).",
            "Run the installer and accept the defaults (it installs to C:\Program Files\OpenSSL-Win64).",
            "   Alternative: installing Git for Windows (https://git-scm.com/download/win) also provides openssl."
        )
        Update-SessionPath
        $found = Find-OpenSsl
        if (-not $found) {
            if ($Unattended) { break }
            Write-Warn "Still can't find openssl.exe."
            if (-not (Confirm-Yes "Try again?")) { break }
        }
    }
    return $found
}

# vps_bridge/ -- this script lives in vps_bridge/scripts/
$bridgeRoot = Split-Path -Parent $PSScriptRoot

Write-Step "Checking for Node.js"
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) {
    Write-Warn "Node.js was not found on PATH."
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        Write-Host "Installing Node.js LTS via winget..."
        winget install -e --id OpenJS.NodeJS.LTS --silent --accept-source-agreements --accept-package-agreements
        Update-SessionPath
        $node = Get-Command node -ErrorAction SilentlyContinue
    }
    if (-not $node) {
        Show-ManualStep -Title "Install Node.js" -Instructions @(
            "Open https://nodejs.org/ in a browser.",
            "Download the LTS installer (the big green button) and run it with the defaults.",
            "Make sure 'Add to PATH' stays ticked.",
            "   Then close this window and run 0_Setup-Bridge.bat again (a NEW window is needed so PATH updates)."
        )
        exit 0
    }
}
Write-Ok "Found node $(node --version)"

Set-Location $bridgeRoot

Write-Step "Installing npm dependencies"
npm install
if ($LASTEXITCODE -ne 0) { throw "npm install failed (exit code $LASTEXITCODE)" }

Write-Step "Preparing .env"
$envPath = Join-Path $bridgeRoot ".env"
$envExamplePath = Join-Path $bridgeRoot ".env.example"

if (-not (Test-Path $envPath)) {
    Copy-Item -Path $envExamplePath -Destination $envPath
    Write-Host "Created .env from .env.example"
} else {
    Write-Host ".env already exists -- leaving it alone"
}

# RandomNumberGenerator.Create() + GetBytes() (rather than the newer static
# ::Fill()) works on both Windows PowerShell 5.1 (.NET Framework) and
# PowerShell 7 (.NET/.NET Core), since many Windows VPS images still default
# to 5.1.
function New-RandomHexSecret {
    $secretBytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($secretBytes) } finally { $rng.Dispose() }
    return -join ($secretBytes | ForEach-Object { $_.ToString('x2') })
}

function Get-EnvValue {
    param([string]$Name, [string]$Default = "")
    $line = Get-Content -Path $envPath | Where-Object { $_ -match "^\s*$Name=" } | Select-Object -First 1
    if (-not $line) { return $Default }
    $value = ($line -replace "^\s*$Name=", "").Trim()
    if ($value -eq "") { return $Default }
    return $value
}

$envContent = Get-Content -Path $envPath -Raw

$hmacPlaceholder = "HMAC_SECRET=change-me-to-a-long-random-secret"
if ($envContent.Contains($hmacPlaceholder)) {
    $secret = New-RandomHexSecret
    $envContent = $envContent.Replace($hmacPlaceholder, "HMAC_SECRET=$secret")
    Set-Content -Path $envPath -Value $envContent -NoNewline
    Write-Ok "Generated a random HMAC_SECRET into .env"
} else {
    Write-Host "HMAC_SECRET in .env is already customized -- leaving it alone"
}

# The JWT secret signs the WSS handshake token. Left at the public
# .env.example placeholder, anyone can mint a valid token, so the JWT layer
# (and its per-device account scoping) would protect nothing.
$jwtPlaceholder = "JWT_SECRET=change-me-to-a-different-long-random-secret"
$envContent = Get-Content -Path $envPath -Raw
if ($envContent.Contains($jwtPlaceholder)) {
    $jwtSecret = New-RandomHexSecret
    $envContent = $envContent.Replace($jwtPlaceholder, "JWT_SECRET=$jwtSecret")
    Set-Content -Path $envPath -Value $envContent -NoNewline
    Write-Ok "Generated a random JWT_SECRET into .env"
} else {
    Write-Host "JWT_SECRET in .env is already customized -- leaving it alone"
}

# Where the phone will reach us. Needed for the certificate's SAN and the
# wss:// URL printed at the end.
$wssPort = [int](Get-EnvValue -Name "WSS_PORT" -Default "8443")
if (-not $PublicHost -and -not $Unattended) {
    Write-Host ""
    Write-Host "What public IP address or DNS name will your phone use to reach this machine?"
    Write-Host "(Your VPS provider's dashboard shows the IP. Press Enter to skip -- you can re-run later with -PublicHost.)"
    $PublicHost = (Read-Host "Public IP / hostname").Trim()
}

Write-Step "Checking for a TLS certificate"
$certDir = Join-Path $bridgeRoot "certs"
$certPath = Join-Path $certDir "server.crt"
$keyPath = Join-Path $certDir "server.key"
New-Item -ItemType Directory -Force -Path $certDir | Out-Null

$haveCert = (Test-Path $certPath) -and (Test-Path $keyPath)
if ($haveCert -and -not $RegenerateCert) {
    Write-Host "certs/server.crt and certs/server.key already exist -- leaving them alone"
    try {
        $existing = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($certPath)
        $daysLeft = [int]($existing.NotAfter - (Get-Date)).TotalDays
        $hasSan = ($existing.Extensions | Where-Object { $_.Oid.Value -eq "2.5.29.17" }) -ne $null
        if ($daysLeft -lt 30) {
            Write-Warn "The certificate expires in $daysLeft day(s) -- re-run with -RegenerateCert before then, or the bridge won't be reachable."
        }
        if (-not $hasSan) {
            Write-Warn "The certificate has no Subject Alternative Name, so modern clients may reject it. Re-run with -RegenerateCert."
        }
    } catch {
        Write-Warn "Could not inspect the existing certificate: $($_.Exception.Message)"
    }
} else {
    $opensslPath = Install-OpenSsl
    if (-not $opensslPath) {
        Write-Warn "No OpenSSL -- skipping certificate generation. Install it and re-run this script, or put your own certs/server.crt + certs/server.key in place (see README.md)."
    } else {
        if ($haveCert) {
            Copy-Item -Path $certPath -Destination "$certPath.bak" -Force
            Copy-Item -Path $keyPath -Destination "$keyPath.bak" -Force
            Write-Host "Backed up the old pair to server.crt.bak / server.key.bak"
        }

        # Subject Alternative Names: localhost, this machine, its IPv4
        # addresses, and the public host the user gave us.
        $dns = New-Object System.Collections.Generic.List[string]
        $ips = New-Object System.Collections.Generic.List[string]
        $dns.Add("localhost"); $ips.Add("127.0.0.1")
        if ($env:COMPUTERNAME) { $dns.Add($env:COMPUTERNAME.ToLower()) }
        try {
            Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
                Where-Object { $_.IPAddress -and $_.IPAddress -notlike "169.254.*" } |
                ForEach-Object { if (-not $ips.Contains($_.IPAddress)) { $ips.Add($_.IPAddress) } }
        } catch { }
        if ($PublicHost) {
            $parsed = $null
            if ([System.Net.IPAddress]::TryParse($PublicHost, [ref]$parsed)) {
                if (-not $ips.Contains($PublicHost)) { $ips.Add($PublicHost) }
            } elseif (-not $dns.Contains($PublicHost)) {
                $dns.Add($PublicHost)
            }
        }
        $altNames = @()
        $i = 1; foreach ($d in $dns) { $altNames += "DNS.$i = $d"; $i++ }
        $i = 1; foreach ($ip in $ips) { $altNames += "IP.$i = $ip"; $i++ }

        # An explicit -config file: older OpenSSL builds fail `req` outright
        # when they can't locate their default openssl.cnf, which is common
        # for a Windows install.
        $cnfPath = Join-Path $env:TEMP "mtx-openssl-$([guid]::NewGuid().ToString('N')).cnf"
        $cnf = @(
            "[req]",
            "distinguished_name = dn",
            "x509_extensions = v3",
            "prompt = no",
            "[dn]",
            "CN = $(if ($PublicHost) { $PublicHost } else { 'localhost' })",
            "[v3]",
            "basicConstraints = CA:FALSE",
            "keyUsage = digitalSignature, keyEncipherment",
            "extendedKeyUsage = serverAuth",
            "subjectAltName = @alt",
            "[alt]"
        ) + $altNames
        Set-Content -Path $cnfPath -Value $cnf -Encoding ASCII
        try {
            Write-Host "Generating a self-signed certificate with $opensslPath"
            Write-Host "  SAN: $((@($dns | ForEach-Object { "DNS:$_" }) + @($ips | ForEach-Object { "IP:$_" })) -join ', ')"
            & $opensslPath req -x509 -newkey rsa:2048 -nodes -keyout $keyPath -out $certPath -days 825 -config $cnfPath
            if ($LASTEXITCODE -ne 0) { throw "openssl failed to generate the certificate (exit code $LASTEXITCODE)" }
        } finally {
            Remove-Item -Path $cnfPath -Force -ErrorAction SilentlyContinue
        }
        Write-Ok "Wrote $certPath and $keyPath (valid 825 days)"
        Write-Warn "This is a self-signed certificate: in the Android app, turn on 'Allow self-signed certificates' (or replace it with a real certificate later)."
    }
}

Write-Step "Building"
npm run build
if ($LASTEXITCODE -ne 0) { throw "npm run build failed (exit code $LASTEXITCODE)" }

Write-Step "Windows Firewall: allow inbound TCP $wssPort (phone -> bridge)"
$ruleName = "MetaTraderX vps_bridge WSS ($wssPort)"
$ruleExists = $false
try { $ruleExists = [bool](Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue) } catch { }
if ($ruleExists) {
    Write-Ok "Firewall rule '$ruleName' already exists"
} elseif (Test-IsAdmin) {
    New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort $wssPort -Action Allow -Profile Any | Out-Null
    Write-Ok "Created firewall rule '$ruleName'"
} else {
    Write-Warn "Not running as Administrator, so the firewall rule can't be created automatically."
    Show-ManualStep -Title "Open port $wssPort in Windows Firewall" -Instructions @(
        "Press the Windows key, type 'PowerShell', right-click 'Windows PowerShell' and choose 'Run as administrator'.",
        "Paste this single line and press Enter:",
        "   New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Protocol TCP -LocalPort $wssPort -Action Allow",
        "You can close that window afterwards.",
        "   (Or just re-run 0_Setup-Bridge.bat by right-clicking it > 'Run as administrator'.)"
    )
}

Show-ManualStep -Title "Open port $wssPort at your VPS provider (skip if you run this at home / have no provider firewall)" -Instructions @(
    "Log in to your VPS provider's website (AWS, Azure, Contabo, Hetzner, ...).",
    "Find 'Firewall', 'Security group' or 'Network rules' for this server.",
    "Add an INBOUND rule: protocol TCP, port $wssPort, source 'Any' (or just your phone's/ISP's range).",
    "   Do NOT open port 5555 -- that is the bridge<->MT5 port and must stay local."
)

Write-Step "Creating the first device access token"
$token = $null
# Windows PowerShell 5.1 turns native stderr output into a terminating error
# under 'Stop'; npm warnings must not abort setup.
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try { $tokenOutput = & npm run --silent issue-token -- --sub $DeviceId 2>&1 | Out-String } finally { $ErrorActionPreference = $prevEap }
# ts-node-dev prints a "[INFO] ... ts-node-dev ver." banner before the token;
# the token is always the last line.
$tokenLine = ($tokenOutput -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
if ($LASTEXITCODE -eq 0 -and $tokenLine -and $tokenLine.Trim() -match '^[\w-]+\.[\w-]+\.[\w-]+$') {
    $token = $tokenLine.Trim()
    Write-Ok "Minted a token for device '$DeviceId'"
} else {
    Write-Warn "Could not mint a token automatically: $($tokenOutput.Trim())"
    Write-Warn "Do it by hand later: npm run issue-token -- --sub $DeviceId"
}

if ($RunElevated -and -not $RegisterStartupTask) {
    Write-Warn "-RunElevated is a setting of the startup task: add -RegisterStartupTask too. Ignoring it."
}

$taskRegistered = $false
if ($RegisterStartupTask) {
    $startupArg = if ($EnableBridgeControlPanel) { "run supervise" } else { "start" }
    # "Limited" is spelled out so that re-running without -RunElevated really
    # takes administrator rights away from a task registered with them.
    $runLevel = "Limited"
    if ($RunElevated) {
        if (Test-IsAdmin) {
            $runLevel = "Highest"
        } else {
            Write-Warn "-RunElevated needs this script to run as administrator (right-click 0_Setup-Bridge.bat > 'Run as administrator', or an elevated PowerShell). Registering the task without administrator rights for now."
        }
    }
    Write-Step "Registering a Scheduled Task to start the bridge at logon (npm $startupArg)"
    $npmCmd = Get-Command npm -ErrorAction Stop
    $action = New-ScheduledTaskAction -Execute $npmCmd.Source -Argument $startupArg -WorkingDirectory $bridgeRoot
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel $runLevel
    Register-ScheduledTask -TaskName "MetaTraderX-vps_bridge" -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    $taskRegistered = $true
    Write-Host "Registered scheduled task 'MetaTraderX-vps_bridge' -- it starts at your next login."
    Write-Host "Run it right now instead of waiting: Start-ScheduledTask -TaskName 'MetaTraderX-vps_bridge'"
    if ($EnableBridgeControlPanel) {
        Write-Host "Bridge Control Panel enabled: mt5_ea's on-chart panel can now stop/restart this bridge (see mt5_ea/ControlPanel.mqh and vps_bridge/src/supervisor.ts)."
    }
    if ($runLevel -eq "Highest") {
        Write-Ok "The task runs with administrator rights ('Run with highest privileges'): MetaTrader 5 installs updates in the terminals the bridge starts without the administrator prompt."
        Write-Warn "Security trade-off: the bridge listens on port $wssPort, and with administrator rights a flaw in it -- or in an EA, indicator or DLL in one of its terminals -- can change anything on this VPS. Keep Windows, Node.js and the bridge up to date. Re-run this setup without -RunElevated to undo."
    } else {
        Write-Host "The task runs without administrator rights. When MetaTrader 5 installs an update, Windows asks for administrator permission on the VPS desktop; the bridge copies the newest build into each terminal before starting it, so that is normally once per new build. To avoid even that, re-run this setup as administrator with -RegisterStartupTask -RunElevated (see 'MetaTrader 5 updates' in vps_bridge/README.md for the trade-off)."
    }
}

# ---- Summary + guided hand-off ------------------------------------------
$hmacNow = Get-EnvValue -Name "HMAC_SECRET"
$hostForUrl = if ($PublicHost) { $PublicHost } else { "<your-server-ip>" }
$wssUrl = "wss://${hostForUrl}:$wssPort"

Write-Step "Setup finished -- values for the Android app"
Write-Host "  Bridge URL   : $wssUrl"
Write-Host "  HMAC secret  : $hmacNow"
if ($token) { Write-Host "  Access token : $token" }
else { Write-Host "  Access token : (not created -- see warning above)" }
Write-Host ""
Write-Warn "Treat the secret and token like passwords: don't screenshot or share them. Copy them to your phone via a password manager or a private note."

if ($taskRegistered) {
    # Through the task, so the bridge gets the task's rights (-RunElevated) and
    # isn't started twice when the task also runs at the next logon.
    Show-ManualStep -Title "Start the bridge" -Instructions @(
        "Sign out of Windows and back in, or start the task straight away from PowerShell:",
        "   Start-ScheduledTask -TaskName 'MetaTraderX-vps_bridge'",
        "From now on it starts by itself when you log in; 1_Restart-Bridge.bat restarts it through the same task."
    )
} else {
    Show-ManualStep -Title "Start the bridge" -Instructions @(
        "Open the folder $bridgeRoot in File Explorer.",
        "Click the address bar, type 'cmd' and press Enter (a black window opens in that folder).",
        "Type:  npm start   and press Enter.",
        "Wait until you see 'WSS server listening'. Keep that window open (or re-run this setup with -RegisterStartupTask to start it automatically at logon)."
    )
}

Show-ManualStep -Title "Connect the Android app" -Instructions @(
    "Install and open the MetaTraderX app on your phone; on first run the Setup screen appears (otherwise tap the Settings gear).",
    "Bridge URL: $wssUrl",
    "HMAC secret: paste the 'HMAC secret' value shown above.",
    "Access token: paste the 'Access token' value shown above.",
    "Turn ON 'Allow self-signed certificates' (needed for the certificate this script created).",
    "Tap Save / Connect. The dashboard should show the bridge as connected (the account stays empty until the EA is attached)."
)

if (-not $Unattended -and (Confirm-Yes "Install the MT5 Expert Advisor on this machine now?")) {
    $installEa = Join-Path (Split-Path -Parent $bridgeRoot) "mt5_ea\scripts\install-ea.ps1"
    if (Test-Path $installEa) {
        & $installEa
    } else {
        Write-Warn "Could not find $installEa"
    }
} else {
    Write-Host "Later: run mt5_ea\scripts\install-ea.ps1 (it also prints the MetaTrader GUI steps)."
}

Write-Step "Done"
Write-Host "Updating later: double-click 1_Restart-Bridge.bat. Re-show these values any time by re-running 0_Setup-Bridge.bat (nothing is overwritten)."
