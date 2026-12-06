#Requires -Version 5.1
<#
.SYNOPSIS
    Restores Wi-Fi adapter and Windows NCSI/DNS settings from backup-before-fix.json.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Continue'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BackupPath = Join-Path $ScriptDir 'backup-before-fix.json'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', "`"$($MyInvocation.MyCommand.Path)`""
    )
    exit 0
}

if (-not (Test-Path $BackupPath)) {
    Write-Host "[ERROR] Файл резервной копии не найден: $BackupPath" -ForegroundColor Red
    exit 1
}

$backup = Get-Content -Path $BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
$AdapterName = $backup.AdapterName

foreach ($prop in $backup.Advanced.PSObject.Properties) {
    if ($null -ne $prop.Value -and $prop.Value -ne '') {
        Set-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword $prop.Name -RegistryValue ([int]$prop.Value) -NoRestart
        Write-Host "[OK] Восстановлено $($prop.Name) -> $($prop.Value)"
    }
}

if ($backup.IPv6Enabled -eq $true) {
    Enable-NetAdapterBinding -Name $AdapterName -ComponentID 'ms_tcpip6'
    Write-Host '[OK] Включён IPv6 (ms_tcpip6)'
}

$nlaPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet'
if (Test-Path $nlaPath) {
    if ($null -ne $backup.NlaSvc.PassivePollPeriod) {
        Set-ItemProperty -Path $nlaPath -Name 'PassivePollPeriod' -Value ([int]$backup.NlaSvc.PassivePollPeriod) -Type DWord
    }
    if ($null -ne $backup.NlaSvc.StaleThreshold) {
        Set-ItemProperty -Path $nlaPath -Name 'StaleThreshold' -Value ([int]$backup.NlaSvc.StaleThreshold) -Type DWord
    }
}

$dnsPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'
foreach ($dnsKey in @('MaxNegativeCacheTtl', 'NegativeSOACacheTime', 'NetFailureCacheTime')) {
    $val = $backup.Dnscache.$dnsKey
    if ($null -eq $val) {
        Remove-ItemProperty -Path $dnsPath -Name $dnsKey -ErrorAction SilentlyContinue
    }
    else {
        Set-ItemProperty -Path $dnsPath -Name $dnsKey -Value ([int]$val) -Type DWord
    }
}

Restart-NetAdapter -Name $AdapterName -Confirm:$false
Write-Host '[OK] Настройки восстановлены.' -ForegroundColor Green
