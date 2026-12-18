# ============================================================================
#  Diagnostico de hardware: discos (SMART), processador, memoria, placa-mae,
#  video, bateria e teste de memoria
# ============================================================================

function Get-WSDiskHealth {
    <#
    .SYNOPSIS
        Saude dos discos fisicos: estado, temperatura, desgaste (SSD), horas ligadas e erros.
    #>
    $predict = @{}
    try {
        foreach ($p in Get-CimInstance -Namespace root/wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop) { $predict[[string]$p.InstanceName] = [bool]$p.PredictFailure }
    } catch { }
    foreach ($d in Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId) {
        $rc = $null
        try { $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
        # Em segundo plano os enums chegam como numeros: converte os dois formatos
        $bus = switch ([string]$d.BusType) { { $_ -in '17', 'NVMe' } { 'NVMe' } { $_ -in '11', 'SATA' } { 'SATA' } { $_ -in '7', 'USB' } { 'USB' } { $_ -in '8', 'RAID' } { 'RAID' } { $_ -in '10', 'SAS' } { 'SAS' } { $_ -in '3', 'ATA' } { 'ATA' } { $_ -in '12', 'SD' } { 'SD' } { $_ -in '13', 'MMC' } { 'eMMC' } default { [string]$d.BusType } }
        $media = switch ([string]$d.MediaType) { { $_ -in '3', 'HDD' } { "HD (disco rígido)" } { $_ -in '4', 'SSD' } { 'SSD' } { $_ -in '5', 'SCM' } { 'SCM' } default { 'Disco' } }
        if ($bus -eq 'NVMe') { $media = 'SSD NVMe' } elseif ($bus -eq 'USB') { $media = "$media externo (USB)" }
        $health = switch ([string]$d.HealthStatus) { { $_ -in '0', 'Healthy' } { 'Healthy' } { $_ -in '1', 'Warning' } { 'Warning' } { $_ -in '2', 'Unhealthy' } { 'Unhealthy' } default { 'Unknown' } }
        $wear = if ($rc -and $null -ne $rc.Wear) { [int]$rc.Wear } else { $null }
        $temp = if ($rc -and $rc.Temperature) { [int]$rc.Temperature } else { $null }
        $errors = 0
        if ($rc) { foreach ($n in 'ReadErrorsUncorrected', 'WriteErrorsUncorrected') { if ($rc.$n) { $errors += [int64]$rc.$n } } }
        $failing = [bool]($predict.Values | Where-Object { $_ }) -and $predict.Count -eq 1
        $state = 'ok'; $reasons = @()
        if ($health -eq 'Unhealthy' -or $failing) { $state = 'bad'; $reasons += "o disco relatou falha iminente (SMART)" }
        elseif ($health -eq 'Warning') { $state = 'warn'; $reasons += "o Windows marcou o disco com alerta" }
        if ($null -ne $wear -and $wear -ge 90) { $state = 'bad'; $reasons += "vida útil quase no fim" } elseif ($null -ne $wear -and $wear -ge 70 -and $state -eq 'ok') { $state = 'warn'; $reasons += "vida útil abaixo de 30%" }
        if ($errors -gt 0 -and $state -eq 'ok') { $state = 'warn'; $reasons += "$errors erro(s) de leitura/gravação não corrigidos" }
        if ($temp -and $temp -ge 70) { if ($state -eq 'ok') { $state = 'warn' }; $reasons += "temperatura alta" }
        [pscustomobject]@{
            Number    = [int]$d.DeviceId
            Name      = ([string]$d.FriendlyName).Trim()
            Media     = $media
            Bus       = $bus
            SizeGB    = [Math]::Round($d.Size / 1GB)
            Health    = $health
            State     = $state
            Reasons   = ($reasons -join '; ')
            Temp      = $temp
            TempMax   = if ($rc -and $rc.TemperatureMax -and $rc.TemperatureMax -lt 150 -and $rc.TemperatureMax -ge $temp) { [int]$rc.TemperatureMax } else { $null }
            Life      = if ($null -ne $wear) { 100 - $wear } else { $null }
            Hours     = if ($rc -and $rc.PowerOnHours) { [int64]$rc.PowerOnHours } else { $null }
            Cycles    = if ($rc -and $rc.StartStopCycleCount) { [int64]$rc.StartStopCycleCount } else { $null }
            Errors    = $errors
            Firmware  = [string]$d.FirmwareVersion
            Serial    = ([string]$d.SerialNumber).Trim()
        }
    }
}

function Get-WSHardwareInfo {
    <#
    .SYNOPSIS
        Dados detalhados do processador, memoria, placa-mae/BIOS, video e bateria.
    #>
    $hw = [ordered]@{}

    # Processador
    try {
        $c = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $arch = switch ([int]$c.Architecture) { 0 { 'x86' } 9 { 'x64' } 12 { 'ARM64' } default { '' } }
        $virt = if ($c.VirtualizationFirmwareEnabled) { 'Ativada' } elseif ((Get-CimInstance Win32_ComputerSystem).HypervisorPresent) { 'Em uso (Hyper-V)' } else { 'Desativada na BIOS' }
        $hw.CPU = [ordered]@{
            "Modelo"            = ($c.Name -replace '\s+', ' ').Trim()
            "Fabricante"        = [string]$c.Manufacturer
            "Núcleos / threads" = "$($c.NumberOfCores) / $($c.NumberOfLogicalProcessors)"
            "Frequência base"   = "{0:N2} GHz" -f ($c.MaxClockSpeed / 1000)
            "Frequência atual"  = "{0:N2} GHz" -f ($c.CurrentClockSpeed / 1000)
            "Cache L2 / L3"     = "{0} MB / {1} MB" -f [Math]::Round($c.L2CacheSize / 1024, 1), [Math]::Round($c.L3CacheSize / 1024, 1)
            "Soquete"           = if ($c.SocketDesignation -and $c.SocketDesignation -ne 'None') { [string]$c.SocketDesignation } else { '' }
            "Arquitetura"       = $arch
            "Uso agora"         = "$($c.LoadPercentage)%"
            "Virtualização"     = $virt
        }
        try {
            $tz = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop)
            if ($tz.Count) { $hw.CPU['Temperatura (placa)'] = "{0:N0} °C" -f (($tz | Measure-Object CurrentTemperature -Maximum).Maximum / 10 - 273.15) }
        } catch { }
    } catch { }

    # Memoria
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        $arr = Get-CimInstance Win32_PhysicalMemoryArray -ErrorAction SilentlyContinue | Select-Object -First 1
        $os = Get-CimInstance Win32_OperatingSystem
        $type = switch ([int]($mods | Select-Object -First 1).SMBIOSMemoryType) { 20 { 'DDR' } 21 { 'DDR2' } 24 { 'DDR3' } 26 { 'DDR4' } 34 { 'DDR5' } 35 { 'LPDDR5' } 30 { 'LPDDR4' } default { '' } }
        $total = ($mods | Measure-Object Capacity -Sum).Sum
        $speed = ($mods | Measure-Object ConfiguredClockSpeed -Maximum).Maximum
        $maxSpeed = ($mods | Measure-Object Speed -Maximum).Maximum
        $slots = if ($arr.MemoryDevices) { [int]$arr.MemoryDevices } else { $mods.Count }
        $channel = if ($mods.Count -ge 2 -and $mods.Count % 2 -eq 0) { "Provável dual channel" } elseif ($mods.Count -eq 1) { 'Single channel (1 pente)' } else { '' }
        $hw.RAM = [ordered]@{
            "Total"             = Format-WSSize $total
            "Em uso"            = "{0} ({1}%)" -f (Format-WSSize (($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) * 1KB)), [int](($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize * 100)
            "Tipo"              = $type
            "Velocidade"        = if ($speed) { "$speed MT/s" + $(if ($maxSpeed -gt $speed) { " (o pente suporta ${maxSpeed}: ative o XMP/EXPO na BIOS)" }) } else { '' }
            "Pentes / slots"    = "$($mods.Count) de $slots slots ocupados"
            "Canais"            = $channel
            "Máximo suportado"  = if ($arr.MaxCapacityEx) { Format-WSSize ([double]$arr.MaxCapacityEx * 1KB) } elseif ($arr.MaxCapacity) { Format-WSSize ([double]$arr.MaxCapacity * 1KB) } else { '' }
        }
        $hw.RAMModules = @($mods | ForEach-Object {
                [pscustomobject]@{
                    Slot  = ("$($_.DeviceLocator) $($_.BankLabel)").Trim()
                    Size  = Format-WSSize $_.Capacity
                    Speed = if ($_.ConfiguredClockSpeed) { "$($_.ConfiguredClockSpeed) MT/s" } else { '' }
                    Maker = ([string]$_.Manufacturer).Trim()
                    Part  = ([string]$_.PartNumber).Trim()
                }
            })
    } catch { }

    # Placa-mae e BIOS
    try {
        $bb = Get-CimInstance Win32_BaseBoard -ErrorAction Stop
        $bios = Get-CimInstance Win32_BIOS
        $cs = Get-CimInstance Win32_ComputerSystem
        $uefi = switch ($env:firmware_type) { 'UEFI' { 'UEFI' } 'Legacy' { 'Legacy (BIOS antiga)' } default { [string]$env:firmware_type } }
        $sb = try { if (Confirm-SecureBootUEFI -ErrorAction Stop) { 'Ativado' } else { 'Desativado' } } catch { "Indisponível" }
        $tpm = try { $t = Get-Tpm -ErrorAction Stop; if ($t.TpmPresent) { $v = (Get-CimInstance -Namespace root/cimv2/Security/MicrosoftTpm -ClassName Win32_Tpm -ErrorAction SilentlyContinue).SpecVersion; "Presente" + $(if ($v) { " (versão $(([string]$v).Split(',')[0]))" }) } else { "Não encontrado" } } catch { "Indisponível" }
        $hw.Board = [ordered]@{
            "Computador"        = "$($cs.Manufacturer) $($cs.Model)".Trim()
            "Placa-mãe"         = "$($bb.Manufacturer) $($bb.Product)".Trim()
            "BIOS"              = "$($bios.Manufacturer) $($bios.SMBIOSBIOSVersion)".Trim()
            "Data da BIOS"      = if ($bios.ReleaseDate) { ([datetime]$bios.ReleaseDate).ToString('dd/MM/yyyy') } else { '' }
            "Modo de inicialização" = $uefi
            "Secure Boot"       = $sb
            "TPM"               = $tpm
        }
    } catch { }

    # Video
    try {
        $hw.GPU = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object {
                $vram = $null
                try {
                    foreach ($k in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue) {
                        $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
                        if ($p.DriverDesc -eq $_.Name -and $p.'HardwareInformation.qwMemorySize') { $vram = [double]$p.'HardwareInformation.qwMemorySize'; break }
                    }
                } catch { }
                if (-not $vram -and $_.AdapterRAM) { $vram = [double][uint32]$_.AdapterRAM }
                [pscustomobject]@{
                    Name    = [string]$_.Name
                    VRAM    = if ($vram) { Format-WSSize $vram } else { '' }
                    Driver  = [string]$_.DriverVersion
                    Date    = if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('dd/MM/yyyy') } else { '' }
                    Mode    = if ($_.CurrentHorizontalResolution) { "$($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution) a $($_.CurrentRefreshRate) Hz" } else { '' }
                }
            })
    } catch { }

    # Bateria
    try {
        $bat = Get-CimInstance Win32_Battery -ErrorAction Stop | Select-Object -First 1
        if ($bat) {
            $full = (Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1).FullChargedCapacity
            $design = (Get-CimInstance -Namespace root/wmi -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1).DesignedCapacity
            $hw.Battery = [ordered]@{
                "Carga"           = "$($bat.EstimatedChargeRemaining)%"
                "Saúde"           = if ($full -and $design) { "{0}% da capacidade original" -f [int]($full / $design * 100) } else { "Indisponível" }
                "Capacidade"      = if ($full -and $design) { "{0:N0} de {1:N0} mWh" -f $full, $design } else { '' }
            }
        }
    } catch { }
    return [pscustomobject]$hw
}

function Get-WSMemoryTestResult {
    <#
    .SYNOPSIS
        Resultado do ultimo Diagnostico de Memoria do Windows (evento 1101/1201).
    #>
    try {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-MemoryDiagnostics-Results' } -MaxEvents 1 -ErrorAction Stop
        $ok = $e.Id -eq 1201 -or $e.Message -match "no errors|nenhum erro|não detectou"
        return [pscustomobject]@{ Date = $e.TimeCreated.ToString('dd/MM/yyyy HH:mm'); Ok = [bool]$ok; Message = ($e.Message -split "`n")[0].Trim() }
    } catch { return $null }
}

function Start-WSMemoryTest {
    <#
    .SYNOPSIS
        Agenda o Diagnostico de Memoria do Windows para o proximo reinicio.
    #>
    param([switch]$RestartNow)
    & bcdedit.exe /bootsequence '{memdiag}' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        # Sem acesso ao BCD: abre a ferramenta, que pergunta quando reiniciar
        Start-Process "$env:SystemRoot\System32\mdsched.exe"
        return 'dialog'
    }
    $sync.RestartNeeded = $true
    Write-WSLog "Teste de memória agendado para o próximo reinício (leva de 10 a 30 minutos)." -Level OK
    if ($RestartNow) { Restart-WSComputer -Mode Restart -Delay 5 }
    return 'scheduled'
}

function Start-WSDiskScan {
    <#
    .SYNOPSIS
        Verifica o sistema de arquivos sem desmontar o disco (chkdsk /scan, somente leitura).
    #>
    param([string]$Drive = $env:SystemDrive)
    $ErrorActionPreference = 'Continue'
    Write-WSLog "Verificando o disco $Drive (chkdsk /scan)..."
    $out = & chkdsk.exe $Drive /scan 2>&1
    foreach ($l in $out) { $t = "$l".Trim(); if ($t -and $t -notmatch '^\d+ por cento|percent complete|^Progress') { Write-WSLog "  $t" } }
    if ($LASTEXITCODE -eq 0) { Write-WSLog "Nenhum problema encontrado no disco $Drive." -Level OK; return $true }
    Write-WSLog "O chkdsk encontrou problemas em $Drive. Use Recursos e reparos > Verificar e reparar o sistema." -Level WARN
    return $false
}
