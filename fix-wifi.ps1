#Requires -Version 5.1
<#
.SYNOPSIS
    Fixes sluggish Wi-Fi network discovery, slow Internet status (NCSI) detection,
    and post-sleep adapter stalls on Intel(R) Dual Band Wireless-AC 8260 ("Беспроводная сеть").
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Continue'
$AdapterName = 'Беспроводная сеть'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BackupPath = Join-Path $ScriptDir 'backup-before-fix.json'

# Standard Windows UAC elevation when launched without Administrator privileges.
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Запрос прав администратора (UAC)...' -ForegroundColor Yellow
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -ArgumentList @(
        '-NoProfile',
        '-NoExit',
        '-ExecutionPolicy', 'Bypass',
        '-File', "`"$($MyInvocation.MyCommand.Path)`""
    )
    exit 0
}

Write-Host '=== Настройка Wi-Fi на ноутбуке ===' -ForegroundColor Cyan

$adapter = Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue
if (-not $adapter) {
    Write-Host "[ERROR] Адаптер '$AdapterName' не найден." -ForegroundColor Red
    exit 1
}

# 1. Save backup of original settings once (do not overwrite an existing backup).
if (-not (Test-Path $BackupPath)) {
    $advKeys = @(
        'RoamAggressiveness', '*PacketCoalescing',
        '*PMARPOffload', '*PMNSOffload', '*PMWiFiRekeyOffload',
        '*WakeOnMagicPacket', '*WakeOnPattern'
    )
    $advBackup = @{}
    foreach ($k in $advKeys) {
        $prop = Get-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword $k -ErrorAction SilentlyContinue
        if ($prop) {
            $advBackup[$k] = [string]($prop.RegistryValue -join ',')
        }
    }
    $ipv6Binding = Get-NetAdapterBinding -Name $AdapterName -ComponentID 'ms_tcpip6' -ErrorAction SilentlyContinue
    $nlaReg = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet' -ErrorAction SilentlyContinue
    $dnsReg = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' -ErrorAction SilentlyContinue

    $backup = [ordered]@{
        SavedAt     = (Get-Date).ToString('o')
        AdapterName = $AdapterName
        Driver      = "$($adapter.DriverProvider) $($adapter.DriverVersion) ($($adapter.DriverDate))"
        Advanced    = $advBackup
        IPv6Enabled = if ($ipv6Binding) { [bool]$ipv6Binding.Enabled } else { $null }
        NlaSvc      = [ordered]@{
            PassivePollPeriod = $nlaReg.PassivePollPeriod
            StaleThreshold    = $nlaReg.StaleThreshold
        }
        Dnscache    = [ordered]@{
            MaxNegativeCacheTtl  = $dnsReg.MaxNegativeCacheTtl
            NegativeSOACacheTime = $dnsReg.NegativeSOACacheTime
            NetFailureCacheTime  = $dnsReg.NetFailureCacheTime
        }
    }
    $backup | ConvertTo-Json -Depth 4 | Set-Content -Path $BackupPath -Encoding UTF8
    Write-Host "[OK] Резервная копия настроек сохранена: $BackupPath" -ForegroundColor Green
}

# 2. Ensure max Wi-Fi performance on both AC and DC power.
$null = powercfg /setacvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 0
$null = powercfg /setdcvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 0
$null = powercfg /setactive SCHEME_CURRENT
Write-Host '[OK] Энергосбережение Wi-Fi в схеме питания: Максимальная производительность (AC и DC).' -ForegroundColor Green

# 3. Optimize Intel AC 8260 advanced properties for faster scan/wake and low latency.
$targetProps = [ordered]@{
    'RoamAggressiveness'  = 2  # 3. Medium (вместо 1. Lowest)
    'CtsToItself'         = 1  # CTS-to-self включено (меньше накладных расходов чем RTS/CTS)
    '*PacketCoalescing'   = 0  # Disabled
    '*PMARPOffload'       = 0  # Disabled
    '*PMNSOffload'        = 0  # Disabled
    '*PMWiFiRekeyOffload' = 0  # Disabled
    '*WakeOnMagicPacket'  = 0  # Disabled
    '*WakeOnPattern'      = 0  # Disabled
}

foreach ($entry in $targetProps.GetEnumerator()) {
    try {
        Set-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword $entry.Key -RegistryValue $entry.Value -NoRestart -ErrorAction Stop
        Write-Host "[OK] $($entry.Key) -> $($entry.Value)" -ForegroundColor Green
    }
    catch {
        Write-Host "[WARN] Не удалось изменить $($entry.Key): $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# 4. Disable unused IPv6 binding on Wi-Fi adapter (no IPv6 routes from router; prevents probe hangs).
try {
    Disable-NetAdapterBinding -Name $AdapterName -ComponentID 'ms_tcpip6' -ErrorAction Stop
    Write-Host '[OK] Отключён IPv6 (ms_tcpip6) на адаптере "Беспроводная сеть".' -ForegroundColor Green
}
catch {
    Write-Host "[WARN] Не удалось отключить ms_tcpip6: $($_.Exception.Message)" -ForegroundColor Yellow
}

# 5. Speed up Windows NCSI connectivity polling and disable negative DNS error caching.
$nlaPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet'
if (Test-Path $nlaPath) {
    Set-ItemProperty -Path $nlaPath -Name 'PassivePollPeriod' -Value 5 -Type DWord
    Set-ItemProperty -Path $nlaPath -Name 'StaleThreshold' -Value 15 -Type DWord
    Write-Host '[OK] NCSI polling ускорен: PassivePollPeriod=5s, StaleThreshold=15s.' -ForegroundColor Green
}

$dnsPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'
if (Test-Path $dnsPath) {
    Set-ItemProperty -Path $dnsPath -Name 'MaxNegativeCacheTtl' -Value 0 -Type DWord
    Set-ItemProperty -Path $dnsPath -Name 'NegativeSOACacheTime' -Value 0 -Type DWord
    Set-ItemProperty -Path $dnsPath -Name 'NetFailureCacheTime' -Value 0 -Type DWord
    Write-Host '[OK] Кэш неудачных DNS-запросов отключён (NetFailureCacheTime=0).' -ForegroundColor Green
}

# 6. Clear DNS and ARP caches and restart Wi-Fi adapter to apply everything cleanly.
Clear-DnsClientCache
$null = netsh interface ip delete arpcache 2>&1
Write-Host '[INFO] Перезапуск адаптера "Беспроводная сеть"...' -ForegroundColor Cyan
Restart-NetAdapter -Name $AdapterName -Confirm:$false
Start-Sleep -Seconds 6

# 7. Verification output.
Write-Host "`n=== Проверка после применения ===" -ForegroundColor Cyan
Get-NetAdapter -Name $AdapterName | Format-Table Name, InterfaceDescription, Status, LinkSpeed, DriverVersion -AutoSize
Get-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword 'RoamAggressiveness','*PacketCoalescing','*PMARPOffload','*PMNSOffload','*PMWiFiRekeyOffload','*WakeOnMagicPacket','*WakeOnPattern' |
    Format-Table DisplayName, RegistryKeyword, DisplayValue -AutoSize
Get-NetAdapterBinding -Name $AdapterName -ComponentID 'ms_tcpip','ms_tcpip6' | Format-Table DisplayName, ComponentID, Enabled -AutoSize
Get-NetConnectionProfile -InterfaceAlias $AdapterName -ErrorAction SilentlyContinue | Format-List Name, NetworkCategory, IPv4Connectivity, IPv6Connectivity

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$networks = netsh wlan show networks
$sw.Stop()
$ssidCount = ($networks | Select-String '^SSID\s+\d+\s+:').Count
Write-Host ("Сканирование соседних Wi-Fi сетей: {0} мс, найдено SSID: {1}" -f $sw.ElapsedMilliseconds, $ssidCount) -ForegroundColor Cyan

Write-Host "`nГотово! Настоятельно рекомендуется также установить финальный официальный драйвер Intel 20.70.32.1 (пакет 22.200.2) для AC 8260." -ForegroundColor Yellow
