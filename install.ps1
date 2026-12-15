<#
.SYNOPSIS
    Installs iCloud Code AutoFill for the current user.

.DESCRIPTION
    What it does, step by step:
      1. copies src\icloud_autofill.ps1 and src\iCloudCodeWatch.cs to %LOCALAPPDATA%\iCloudCodeAutoFill
      2. rewrites the *default* log path inside the copied script (nothing else is touched)
      3. compiles the watchdog with the .NET Framework csc.exe as a windowless (winexe) binary
      4. registers a logon scheduled task that starts the watchdog
      5. starts it once so you can test immediately

    Nothing is installed system-wide, no admin rights are needed, no service is created.

.PARAMETER Uninstall
    Remove the scheduled task, the installed files and the logs.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'iCloudCodeAutoFill'),
    [string]$TaskName   = 'iCloudCodeAutoFill',
    [string]$ProcessName = 'iCloudPasswordsExtensionHelper'
)

$ErrorActionPreference = 'Stop'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = 'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe' }

function Say([string]$m) { Write-Host ("[iCloudCodeAutoFill] " + $m) }

# ---------------------------------------------------------------- uninstall
if ($Uninstall) {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($t) {
        Get-Process -Name 'iCloudCodeWatch' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Say "scheduled task '$TaskName' removed"
    }
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force; Say "removed $InstallDir" }
    Say 'uninstalled.'
    return
}

# ---------------------------------------------------------------- install
if (-not (Test-Path $csc)) { throw 'csc.exe (.NET Framework 4.x) not found - Windows 10/11 normally has it.' }

$script = Join-Path $PSScriptRoot 'src\icloud_autofill.ps1'
$source = Join-Path $PSScriptRoot 'src\iCloudCodeWatch.cs'
foreach ($f in @($script, $source)) { if (-not (Test-Path $f)) { throw "missing file: $f" } }

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item $script (Join-Path $InstallDir 'icloud_autofill.ps1') -Force
Copy-Item $source (Join-Path $InstallDir 'iCloudCodeWatch.cs') -Force

# the only edit ever made to the script: point its default log file at the install dir
$installedScript = Join-Path $InstallDir 'icloud_autofill.ps1'
$logPath = Join-Path $InstallDir 'autofill.log'
$text = Get-Content $installedScript -Raw
$new  = [regex]::Replace($text, "\[string\]\`$LogFile = '[^']*'", "[string]`$LogFile = '$logPath'", 1)
if ($new -ne $text) {
    Set-Content -Path $installedScript -Value $new -Encoding UTF8 -NoNewline
    Say "default log path -> $logPath"
} else {
    Say 'note: could not rewrite the default log path (pattern changed) - keeping the original'
}

Say "compiling watchdog (winexe, no console window)..."
$exe = Join-Path $InstallDir 'iCloudCodeWatch.exe'
& $csc /nologo /target:winexe /optimize+ "/out:$exe" (Join-Path $InstallDir 'iCloudCodeWatch.cs')
if (-not (Test-Path $exe)) { throw 'compile failed' }
Say "built $exe"

$watcherLog = Join-Path $InstallDir 'watch.log'
# the watchdog takes "--name value" options (see src\iCloudCodeWatch.cs)
$taskArgs = '--process "{0}" --script "{1}" --minutes 1 --gone-grace 15 --log "{2}"' -f $ProcessName, $installedScript, $watcherLog

$action  = New-ScheduledTaskAction -Execute $exe -Argument $taskArgs
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $set -Principal $principal `
    -Description 'Watches for the iCloud Passwords 6-digit code dialog and auto-fills it.' -Force | Out-Null
Say "scheduled task '$TaskName' registered (runs at logon)"

Get-Process -Name 'iCloudCodeWatch' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 2
$running = @(Get-Process -Name 'iCloudCodeWatch' -ErrorAction SilentlyContinue).Count
Say ("watchdog running: " + ($running -gt 0))
Say "logs: $watcherLog  and  $logPath"
Say 'done. Open the iCloud Passwords extension in your browser to trigger a real code.'