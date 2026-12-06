<#
    Installer for Cloudflare DDNS for Windows (v2.0)

    Run from an ADMINISTRATOR PowerShell, in the folder that holds this file:

      powershell -ExecutionPolicy Bypass -File .\install.ps1
      powershell -ExecutionPolicy Bypass -File .\install.ps1 -IntervalMinutes 10
      powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall
      powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall -Purge

    What it does:
      1. copies cloudflare-ddns.ps1 to C:\ProgramData\CloudflareDDNS
      2. keeps an existing config.json, or creates one from the example
      3. locks the folder so only SYSTEM and Administrators can read it (it holds the API token)
      4. registers the scheduled task "CloudflareDDNS": runs as SYSTEM, at boot and every N minutes

    Plain ASCII on purpose (runs the same on any Windows language).
#>
[CmdletBinding()]
param(
    [int]$IntervalMinutes = 5,
    [string]$InstallDir = (Join-Path $env:ProgramData 'CloudflareDDNS'),
    [switch]$Uninstall,
    # with -Uninstall: also delete the install folder (config.json, logs, everything)
    [switch]$Purge
)

$ErrorActionPreference = 'Stop'
$TaskName = 'CloudflareDDNS'

$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Please run this from an Administrator PowerShell window.' -ForegroundColor Red
    exit 1
}

function Stop-DdnsTask {
    # stop a run that is in progress, so files are not in use while we replace them
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}

if ($Uninstall) {
    Stop-DdnsTask
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host ('Scheduled task "{0}" removed.' -f $TaskName)
    } else {
        Write-Host ('Scheduled task "{0}" was not installed.' -f $TaskName)
    }
    if ($Purge) {
        if (Test-Path -LiteralPath $InstallDir) {
            Remove-Item -LiteralPath $InstallDir -Recurse -Force
            Write-Host ('Folder {0} deleted (config, token and logs are gone).' -f $InstallDir)
        }
    } else {
        Write-Host ('Files in {0} were left in place (config.json holds your token). Add -Purge to delete them too.' -f $InstallDir)
    }
    exit 0
}

if ($IntervalMinutes -lt 1 -or $IntervalMinutes -gt 1440) {
    Write-Host 'IntervalMinutes must be between 1 and 1440.' -ForegroundColor Red
    exit 1
}

$srcDir    = $PSScriptRoot
$srcScript = Join-Path $srcDir 'cloudflare-ddns.ps1'
if (-not (Test-Path -LiteralPath $srcScript)) {
    Write-Host ('cloudflare-ddns.ps1 not found next to install.ps1 ({0}).' -f $srcDir) -ForegroundColor Red
    exit 1
}

# 1. files
Stop-DdnsTask
if (-not (Test-Path -LiteralPath $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}
$dstScript = Join-Path $InstallDir 'cloudflare-ddns.ps1'
$dstConfig = Join-Path $InstallDir 'config.json'

$sameDir = ((Resolve-Path -LiteralPath $srcDir).Path.TrimEnd('\') -ieq (Resolve-Path -LiteralPath $InstallDir).Path.TrimEnd('\'))
if (-not $sameDir) {
    if (Test-Path -LiteralPath $dstScript) {
        Copy-Item -LiteralPath $dstScript -Destination ($dstScript + '.bak') -Force
    }
    Copy-Item -LiteralPath $srcScript -Destination $dstScript -Force
}
Unblock-File -LiteralPath $dstScript -ErrorAction SilentlyContinue

# 2. config
$configIsNew = $false
if (-not (Test-Path -LiteralPath $dstConfig)) {
    $example = Join-Path $srcDir 'config.json.example'
    if (Test-Path -LiteralPath $example) {
        Copy-Item -LiteralPath $example -Destination $dstConfig
    } else {
        Set-Content -LiteralPath $dstConfig -Encoding ASCII -Value '{ "ApiToken": "YOUR_CLOUDFLARE_API_TOKEN", "ZoneId": "YOUR_CLOUDFLARE_ZONE_ID", "RecordName": "ddns.example.com" }'
    }
    $configIsNew = $true
}

# 3. permissions: only SYSTEM (S-1-5-18) and Administrators (S-1-5-32-544)
#    Set the rule on the folder only, then reset every file inside to inherit it.
#    (Do NOT combine /inheritance:r with /T: that strips the files' own access.)
& takeown.exe /F $InstallDir /R /A /D Y | Out-Null
& icacls.exe $InstallDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' /Q | Out-Null
$aclOk = ($LASTEXITCODE -eq 0)
& icacls.exe (Join-Path $InstallDir '*') /reset /T /C /Q | Out-Null
if ($LASTEXITCODE -ne 0) { $aclOk = $false }
try { $null = Get-Content -LiteralPath $dstConfig -TotalCount 1 -ErrorAction Stop } catch { $aclOk = $false }
if (-not $aclOk) {
    Write-Host 'Warning: folder permissions could not be set correctly. Check with: icacls' $InstallDir -ForegroundColor Yellow
}

# 4. scheduled task
$psExe  = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$action = New-ScheduledTaskAction -Execute $psExe -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $dstScript)

$tBoot = New-ScheduledTaskTrigger -AtStartup
$tBoot.Delay = 'PT1M'
$tLoop = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)

$taskPrincipal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($tBoot, $tLoop) -Principal $taskPrincipal `
    -Settings $settings -Description 'Keeps Cloudflare A records pointing at this network''s public IPv4.' -Force | Out-Null

Write-Host ''
Write-Host ('Installed. Task "{0}" runs as SYSTEM at boot and every {1} minutes.' -f $TaskName, $IntervalMinutes) -ForegroundColor Green
Write-Host ('Folder: {0}' -f $InstallDir)

$placeholder = $false
try {
    $cfg = Get-Content -LiteralPath $dstConfig -Raw -Encoding UTF8 | ConvertFrom-Json
    if (([string]$cfg.ApiToken) -like 'YOUR_*' -or -not $cfg.ApiToken) { $placeholder = $true }
} catch {
    Write-Host ('Warning: could not read config.json: {0}' -f $_.Exception.Message) -ForegroundColor Yellow
    $placeholder = $true
}

if ($configIsNew -or $placeholder) {
    Write-Host ''
    Write-Host 'NEXT: fill in the config file, then test:' -ForegroundColor Yellow
    Write-Host ('  notepad "{0}"' -f $dstConfig)
    Write-Host ('  powershell -ExecutionPolicy Bypass -File "{0}" -Test' -f $dstScript)
} else {
    Write-Host ''
    Write-Host 'Existing config.json kept. Running a test now (changes nothing):'
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $dstScript -Test
}
