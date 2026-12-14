<#
.SYNOPSIS
  Restarts vps_bridge, whether it's running as the Scheduled Task
  setup-windows.ps1 -RegisterStartupTask registers, or as a plain
  `npm start`/`npm run supervise` process.

.DESCRIPTION
  Double-click Restart-Bridge.bat in this same folder to run this with
  -Rebuild baked in -- no arguments to type, and it always pulls +
  rebuilds + restarts.

  - If the "MetaTraderX-vps_bridge" Scheduled Task exists, stops and starts
    it (Stop-ScheduledTask / Start-ScheduledTask) -- the same commands
    vps_bridge/README.md's Updating section documents by hand.
  - Otherwise, finds the running `node .../dist/index.js` (or
    `dist/supervisor.js`, if started via `npm run supervise`) process by its
    command line, stops it, and starts a fresh one in a new window with
    `npm start` (or `npm run supervise` if that's what was running, or if
    -UseSupervisor is passed).
  - Pass -Rebuild to actually UPDATE the bridge instead of just restarting
    whatever's already built: `git pull`, then `npm install`, then
    `npm run build`, then restart -- the exact three steps
    vps_bridge/README.md's Updating section says a pull needs, all in one
    command. Without -Rebuild this script only restarts the currently
    compiled `dist/`, which is a no-op if nothing new has been pulled yet.

  Restarting the bridge disconnects every MT5 terminal currently routed
  through it until each one's own reconnect loop finds it again (a few
  seconds) -- same caveat mt5_ea's on-chart Control Panel already confirms
  before sending either command.

  Also says whether the restarted bridge has administrator rights, which
  the MT5 terminals it starts inherit: with them, MT5 installs its updates
  without the administrator prompt on the VPS desktop. Through the task that
  is the task's own setting (setup-windows.ps1 -RunElevated); a bridge
  started directly gets the rights of this window.

.PARAMETER Rebuild
  Update before restarting: `git pull` (skipped with -SkipPull), then
  `npm install`, then `npm run build`. This is what makes the script an
  actual update, not just a restart -- use it any time you want the bridge
  running the latest committed code, not only after editing locally.

.PARAMETER Branch
  Branch to pull with -Rebuild, passed as `git pull origin <Branch>`. If
  omitted, runs a bare `git pull` against whatever upstream the checked-out
  branch already tracks -- the right default for a VPS that's simply
  sitting on one deploy branch.

.PARAMETER SkipPull
  With -Rebuild, run `npm install`/`npm run build` only -- skip `git pull`.
  Use this if the VPS checkout has local-only changes you don't want
  overwritten, or you're offline.

.PARAMETER UseSupervisor
  When starting manually (no Scheduled Task, or the task itself needs its
  action's argument known), start with `npm run supervise` instead of
  `npm start`. If no running process is found to inspect, defaults to
  whatever the Scheduled Task's own action already specifies.

.PARAMETER RunElevated
  Run as administrator (right-click 1_Restart-Bridge.bat > Run as
  administrator). Sets the "MetaTraderX-vps_bridge" Scheduled Task to "Run
  with highest privileges" before restarting it, so the bridge and the MT5
  terminals it starts have administrator rights and MT5 installs updates
  without the administrator prompt. Needs the task (setup-windows.ps1
  -RegisterStartupTask). A security trade-off, see "MetaTrader 5 updates"
  in vps_bridge/README.md. Without the switch the task keeps whatever run
  level it has; setup-windows.ps1 without -RunElevated sets it back.

.PARAMETER WaitSeconds
  Seconds to wait between stopping and starting. Default: 3.

.EXAMPLE
  .\restart-bridge.ps1

.EXAMPLE
  .\restart-bridge.ps1 -Rebuild

.EXAMPLE
  .\restart-bridge.ps1 -Rebuild -Branch main

.EXAMPLE
  .\restart-bridge.ps1 -Rebuild -SkipPull

.EXAMPLE
  .\restart-bridge.ps1 -UseSupervisor

.EXAMPLE
  .\restart-bridge.ps1 -Rebuild -RunElevated
  (from a PowerShell opened with "Run as administrator")
#>
[CmdletBinding()]
param(
    [switch]$Rebuild,
    [string]$Branch,
    [switch]$SkipPull,
    [switch]$UseSupervisor,
    [switch]$RunElevated,
    [int]$WaitSeconds = 3
)

$ErrorActionPreference = 'Stop'
$TaskName = "MetaTraderX-vps_bridge"

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Warn {
    param([string]$Message)
    Write-Host "!! $Message" -ForegroundColor Yellow
}

# True when the current folder is inside a git work tree. Run with
# ErrorActionPreference relaxed: under 'Stop', Windows PowerShell 5.1 turns a
# native command's redirected stderr ("fatal: not a git repository") into a
# terminating error, so the not-a-repo branch below could never run.
function Test-GitWorkTree {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        git rev-parse --is-inside-work-tree 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    } finally {
        $ErrorActionPreference = $previous
    }
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

$updatesNote = "MetaTrader 5 updates in the terminals it starts ask for administrator permission on the VPS desktop " +
    "(the bridge copies the newest build into each terminal first, so normally once per new build). To avoid that: " +
    "setup-windows.ps1 -RegisterStartupTask -RunElevated, as administrator -- see 'MetaTrader 5 updates' in vps_bridge/README.md."

# vps_bridge/ -- this script lives in vps_bridge/scripts/
$bridgeRoot = Split-Path -Parent $PSScriptRoot
Set-Location $bridgeRoot

if ($Rebuild) {
    if ($SkipPull) {
        Write-Warn "Skipping git pull (-SkipPull) -- rebuilding whatever is already checked out."
    } else {
        Write-Step "Pulling latest changes"
        if (-not (Test-GitWorkTree)) {
            Write-Warn "$bridgeRoot is not inside a git repository -- skipping git pull."
        } else {
            $status = git status --porcelain
            if ($status) {
                Write-Warn "Uncommitted local changes detected in the repo -- git pull may fail or conflict:"
                Write-Host $status
            }
            if ($Branch) {
                git pull origin $Branch
            } else {
                git pull
            }
            if ($LASTEXITCODE -ne 0) { throw "git pull failed (exit code $LASTEXITCODE) -- resolve it manually (check for local changes or a merge conflict), then re-run." }
        }
    }

    Write-Step "Rebuilding (npm install && npm run build)"
    npm install
    if ($LASTEXITCODE -ne 0) { throw "npm install failed (exit code $LASTEXITCODE)" }
    npm run build
    if ($LASTEXITCODE -ne 0) { throw "npm run build failed (exit code $LASTEXITCODE)" }
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

if ($RunElevated -and -not $task) {
    Write-Warn "-RunElevated sets the run level of the '$TaskName' Scheduled Task, which doesn't exist: run setup-windows.ps1 -RegisterStartupTask -RunElevated as administrator first. Ignoring it."
}

if ($task) {
    if ($RunElevated) {
        if (Test-IsAdmin) {
            $highest = New-ScheduledTaskPrincipal -UserId $task.Principal.UserId -LogonType $task.Principal.LogonType -RunLevel Highest
            Set-ScheduledTask -TaskName $TaskName -Principal $highest | Out-Null
            $task = Get-ScheduledTask -TaskName $TaskName
            Write-Host "Set '$TaskName' to run with highest privileges (administrator rights)."
            Write-Warn "Security trade-off: the bridge listens on the internet-facing WSS port, and with administrator rights a flaw in it, or in an EA, indicator or DLL in one of its terminals, can change anything on this VPS. Undo: setup-windows.ps1 -RegisterStartupTask (without -RunElevated)."
        } else {
            Write-Warn "-RunElevated needs this script to run as administrator (right-click 1_Restart-Bridge.bat > 'Run as administrator'). The task keeps its current run level."
        }
    }
    # "Highest", or its value TASK_RUNLEVEL_HIGHEST = 1, depending on how the CIM property comes back.
    $elevatedTask = @("Highest", "1") -contains "$($task.Principal.RunLevel)"
    Write-Step "Restarting via Scheduled Task '$TaskName'"
    try {
        Stop-ScheduledTask -TaskName $TaskName
        Write-Host "Stopped. Waiting ${WaitSeconds}s..."
        Start-Sleep -Seconds $WaitSeconds
        Start-ScheduledTask -TaskName $TaskName
    } catch {
        Write-Warn "Could not restart the task: $($_.Exception.Message)"
        if ($elevatedTask -and -not (Test-IsAdmin)) {
            Write-Warn "The task runs with administrator rights; right-click 1_Restart-Bridge.bat > 'Run as administrator' and try again."
        }
        exit 1
    }
    Start-Sleep -Seconds 1
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Host "Started. Last run result: $($info.LastTaskResult) (0 = still starting/OK)."
    if ($elevatedTask) {
        Write-Host "The task runs with administrator rights: MetaTrader 5 installs updates in the terminals the bridge starts without the administrator prompt."
    } else {
        Write-Host "The task runs without administrator rights. $updatesNote"
    }
    exit 0
}

Write-Step "No '$TaskName' Scheduled Task found -- looking for a running bridge process"
$candidates = Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and ($_.CommandLine -like "*dist\index.js*" -or $_.CommandLine -like "*dist\supervisor.js*" -or $_.CommandLine -like "*dist/index.js*" -or $_.CommandLine -like "*dist/supervisor.js*") }

$wasSupervised = $false
if ($candidates) {
    foreach ($proc in $candidates) {
        if ($proc.CommandLine -match "supervisor\.js") { $wasSupervised = $true }
    }
    Write-Host "Found $($candidates.Count) running bridge process(es). Stopping..."
    foreach ($proc in $candidates) {
        Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Write-Host "Stopped. Waiting ${WaitSeconds}s..."
    Start-Sleep -Seconds $WaitSeconds
} else {
    Write-Warn "No running bridge process found (dist\index.js or dist\supervisor.js) -- starting fresh."
}

# npm.cmd explicitly: `Get-Command npm` can resolve to npm.ps1, and
# Start-Process on a .ps1 opens it in Notepad instead of running it.
$npmCmd = Get-Command npm.cmd -CommandType Application -ErrorAction Stop | Select-Object -First 1
$useSupervise = $UseSupervisor -or $wasSupervised
$startupArg = if ($useSupervise) { "run supervise" } else { "start" }
$entry = if ($useSupervise) { "supervisor.js" } else { "index.js" }

Write-Step "Starting bridge (npm $startupArg) in a new window"
$launcher = Start-Process -FilePath $npmCmd.Source -ArgumentList $startupArg -WorkingDirectory $bridgeRoot -PassThru

# Do not claim success until node is actually running the bridge.
$deadline = (Get-Date).AddSeconds(20)
$running = $null
while ((Get-Date) -lt $deadline -and -not $running) {
    Start-Sleep -Seconds 1
    $running = Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and ($_.CommandLine -like "*dist\$entry*" -or $_.CommandLine -like "*dist/$entry*") }
    if (-not $running -and $launcher.HasExited) { break }
}
if (-not $running) {
    $code = if ($launcher.HasExited) { " (npm exited with code $($launcher.ExitCode))" } else { "" }
    throw "The bridge did not start within 20s$code. Run 'npm $startupArg' in $bridgeRoot to see why."
}
Write-Host "Started (node PID $(@($running)[0].ProcessId)). Check the new window (or its logs) for 'TCP bridge listening' / 'WSS server listening'."
# A process started from here gets this window's rights.
if (Test-IsAdmin) {
    Write-Host "Started with administrator rights (this window has them): MetaTrader 5 installs updates in the terminals the bridge starts without the administrator prompt."
} else {
    Write-Host "Started without administrator rights. $updatesNote"
}
