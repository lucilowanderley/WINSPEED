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
    $smartAll = Get-WSSmartAttributes
    foreach ($d in Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId) {
        $rc = $null
        try { $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
        # Em segundo plano os enums chegam como numeros: converte os dois formatos
        $bus = switch ([string]$d.BusType) { { $_ -in '17', 'NVMe' } { 'NVMe' } { $_ -in '11', 'SATA' } { 'SATA' } { $_ -in '7', 'USB' } { 'USB' } { $_ -in '8', 'RAID' } { 'RAID' } { $_ -in '10', 'SAS' } { 'SAS' } { $_ -in '3', 'ATA' } { 'ATA' } { $_ -in '12', 'SD' } { 'SD' } { $_ -in '13', 'MMC' } { 'eMMC' } default { [string]$d.BusType } }
        $media = switch ([string]$d.MediaType) { { $_ -in '3', 'HDD' } { "HD (disco rígido)" } { $_ -in '4', 'SSD' } { 'SSD' } { $_ -in '5', 'SCM' } { 'SCM' } default { 'Disco' } }
        if ($bus -eq 'NVMe') { $media = 'SSD NVMe' } elseif ($bus -eq 'USB') { $media = "$media externo (USB)" }
        $health = switch ([string]$d.HealthStatus) { { $_ -in '0', 'Healthy' } { 'Healthy' } { $_ -in '1', 'Warning' } { 'Warning' } { $_ -in '2', 'Unhealthy' } { 'Unhealthy' } default { 'Unknown' } }
        $wear = if ($rc -and $null -ne $rc.Wear) { [int]$rc.Wear } else { $null }
        if ($media -notmatch 'SSD') { $wear = $null }   # HD nao tem desgaste de celulas
        $temp = if ($rc -and $rc.Temperature) { [int]$rc.Temperature } else { $null }
        $errors = 0
        if ($rc) { foreach ($n in 'ReadErrorsUncorrected', 'WriteErrorsUncorrected') { if ($rc.$n) { $errors += [int64]$rc.$n } } }
        $failing = [bool]($predict.Values | Where-Object { $_ }) -and $predict.Count -eq 1
        $state = 'ok'; $reasons = @()
        if ($health -eq 'Unhealthy' -or $failing) { $state = 'bad'; $reasons += "o disco relatou falha iminente (SMART)" }
        elseif ($health -eq 'Warning') { $state = 'warn'; $reasons += "o Windows marcou o disco com alerta" }
        if ($null -ne $wear -and $wear -ge 90) { $state = 'bad'; $reasons += "desgaste das células do SSD (vida útil $(100 - $wear)%), sem erros de leitura" } elseif ($null -ne $wear -and $wear -ge 70 -and $state -eq 'ok') { $state = 'warn'; $reasons += "vida útil abaixo de 30%" }
        if ($errors -gt 0 -and $state -eq 'ok') { $state = 'warn'; $reasons += "$errors erro(s) de leitura/gravação não corrigidos" }
        if ($temp -and $temp -ge 70) { if ($state -eq 'ok') { $state = 'warn' }; $reasons += "temperatura alta" }
        # Letras das particoes deste disco (para as acoes de correcao)
        $vols = @(Get-WSDiskLetters -Number ([int]$d.DeviceId) -FriendlyName ([string]$d.FriendlyName) -Serial ([string]$d.SerialNumber))
        $diskInfo = Get-WSDiskMountState -Number ([int]$d.DeviceId)
        $isSystem = $vols -contains $env:SystemDrive
        # Historico do contador de erros: o SMART nunca zera, o que importa e se continua subindo
        $trend = $null
        $key = (([string]$d.SerialNumber).Trim() + '|' + ([string]$d.FriendlyName).Trim())
        try {
            $histFile = Join-Path $sync.dir 'discos.json'
            $hist = @{}
            if (Test-Path $histFile) { (Get-Content $histFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $hist[$_.Name] = $_.Value } }
            $prev = $hist[$key]
            if ($prev) {
                $delta = $errors - [int64]$prev.Errors
                $trend = if ($delta -gt 0) { "subiu $delta desde $($prev.Date)" } elseif ($errors -gt 0) { "não aumentou desde $($prev.Date)" } else { $null }
                if ($delta -gt 0 -and $state -eq 'ok') { $state = 'warn' }
                if ($delta -gt 0) { $reasons += "o número de erros continua aumentando" }
            }
            if (-not $prev -or [int64]$prev.Errors -ne $errors) {
                $hist[$key] = [pscustomobject]@{ Errors = $errors; Date = (Get-Date).ToString('dd/MM/yyyy') }
                New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
                $hist | ConvertTo-Json -Depth 3 | Set-Content -Path $histFile -Encoding UTF8
            }
        } catch { }
        $smart = $smartAll[[int]$d.DeviceId]
        $smartRows = [ordered]@{}
        $smartNames = Get-WSSmartNames
        if ($smart) {
            foreach ($id in 5, 197, 198, 187, 199, 196, 177, 231, 233, 202, 169) {
                if (-not $smart[$id]) { continue }
                $a = $smart[$id]
                $smartRows[$smartNames[$id]] = if ($id -in 177, 231, 233, 202, 169) { "$($a.Current) (normalizado; bruto $($a.Raw))" } else { [string]$a.Raw }
            }
        }
        $diskObj = [pscustomobject]@{ Media = $media; Life = $(if ($null -ne $wear) { 100 - $wear } else { $null }); Errors = $errors; Trend = $trend; Hours = $(if ($rc -and $rc.PowerOnHours) { [int64]$rc.PowerOnHours } else { 0 }); Temp = $temp; Health = $health }
        $diag = Get-WSDiskDiagnosis -Disk $diskObj -Smart $smart
        # O diagnostico detalhado (SMART) define o estado; sem SMART vale o calculo basico acima
        if ($smart -or $diag.Level -eq 'bad') {
            $state = $diag.Level
            if ($health -eq 'Unhealthy' -or $failing) { $state = 'bad' } elseif ($health -eq 'Warning' -and $state -eq 'ok') { $state = 'warn' }
            $reasons = @($diag.Short)
        }
        [pscustomobject]@{
            Pending   = $(if ($smart) { [int64]$smart[197].Raw + [int64]$smart[198].Raw } else { 0 })
            Smart     = $smartRows
            Diagnosis = [string[]]$diag.Text
            Volumes   = [string[]]$vols
            MountNote = $(if ($vols.Count -eq 0) { $diskInfo } else { $null })
            IsSystem  = $isSystem
            Trend     = $trend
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
        $virt = if ($c.VirtualizationFirmwareEnabled) { 'Ativada' } elseif ((Get-CimInstance Win32_ComputerSystem).HypervisorPresent) { Get-WSHypervisorReason } else { 'Desativada na BIOS' }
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
            "Disponível"        = Format-WSSize ($os.FreePhysicalMemory * 1KB)
            "Máximo suportado"  = if ($arr.MaxCapacityEx) { Format-WSSize ([double]$arr.MaxCapacityEx * 1KB) } elseif ($arr.MaxCapacity) { Format-WSSize ([double]$arr.MaxCapacity * 1KB) } else { '' }
        }
        # Mesmo calculo do Gerenciador de Tarefas: total visivel - disponivel. Maquinas virtuais contam como uso.
        $hw.RAM["Como é medido"] = "Igual ao Gerenciador de Tarefas (Desempenho > Memória > Em uso)"
        try {
            $vms = @(Get-VM -ErrorAction Stop | Where-Object { [string]$_.State -in 'Running', '2' })
            if ($vms.Count) {
                $vmMem = ($vms | Measure-Object MemoryAssigned -Sum).Sum
                $hw.RAM["Máquinas virtuais"] = "{0} em {1} VM(s) ligada(s) do Hyper-V: {2}" -f (Format-WSSize $vmMem), $vms.Count, (($vms | ForEach-Object { "$($_.Name) ($(Format-WSSize $_.MemoryAssigned))" }) -join ', ')
            }
        } catch { }
        try {
            $pm = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
            $hw.RAM["Em cache"] = Format-WSSize ([double]$pm.StandbyCacheNormalPriorityBytes + [double]$pm.StandbyCacheReserveBytes + [double]$pm.StandbyCacheCoreBytes + [double]$pm.ModifiedPageListBytes)
            $hw.RAM["Confirmada"] = "{0} de {1}" -f (Format-WSSize ([double]$pm.CommittedBytes)), (Format-WSSize ([double]$pm.CommitLimit))
        } catch { }
        try { $hw.MemTop = @(Get-WSMemoryTop) } catch { }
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
                $nm = [string]$_.Name
                if ($nm -match 'DisplayLink|Idd|Indirect|Mirror|Remote Display|Virtual') { $nm += "  (adaptador de tela USB/virtual, não é a placa de vídeo)" }
                [pscustomobject]@{
                    Name    = $nm
                    VRAM    = if ($vram) { Format-WSSize $vram } else { '' }
                    Driver  = [string]$_.DriverVersion
                    Date    = if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('dd/MM/yyyy') } else { '' }
                    Mode    = if ($_.CurrentHorizontalResolution) { "$($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution) a $($_.CurrentRefreshRate) Hz" } else { '' }
                }
            })
    } catch { }

    # Placas de video sem driver ou com erro nao aparecem no Win32_VideoController
    try {
        foreach ($pd in @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Display'" -ErrorAction Stop)) {
            if ($hw.GPU | Where-Object { $_.Name -like "$($pd.Name)*" }) { continue }
            $hw.GPU += [pscustomobject]@{ Name = "$($pd.Name)  (com problema: código $($pd.ConfigManagerErrorCode))"; VRAM = ''; Driver = ''; Date = ''; Mode = '' }
        }
        $real = @($hw.GPU | Where-Object { $_.Name -notmatch 'adaptador de tela USB' })
        if ($real.Count -eq 0) {
            $cpuName = [string](Get-CimInstance Win32_Processor | Select-Object -First 1).Name
            $hint = if ($cpuName -match '\d{4,5}F\b|\d{4,5}KF\b') { " O processador ($cpuName) não tem vídeo integrado, então deve haver uma placa de vídeo que o Windows não está listando: veja em Drivers se há dispositivo com problema." } else { '' }
            $hw.GPU += [pscustomobject]@{ Name = "Nenhuma placa de vídeo de verdade encontrada.$hint"; VRAM = ''; Driver = ''; Date = ''; Mode = '' }
        }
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
    $r = Invoke-WSChkdsk -Arguments "$Drive /scan"
    [void](Get-WSChkdskSummary $r.Lines)
    if ($r.ExitCode -eq 0) { Write-WSLog "Nenhum problema encontrado no disco $Drive." -Level OK; return $true }
    Write-WSLog "O chkdsk encontrou problemas em $Drive. Use Recursos e reparos > Verificar e reparar o sistema." -Level WARN
    return $false
}


# ---------------------------------------------------------------------------
#  Acoes de correcao por disco
# ---------------------------------------------------------------------------

function Get-WSDiskLetters {
    <#
    .SYNOPSIS
        Letras das unidades de um disco fisico. Usa o Storage (Get-Partition) e, se ele nao
        achar nada (comum em gavetas USB), as associacoes do WMI Win32_DiskDrive -> particao -> unidade.
    #>
    param([int]$Number, [string]$FriendlyName, [string]$Serial)
    $letters = @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -match '^[A-Z]$' } | ForEach-Object { "$($_.DriveLetter):" })
    if ($letters.Count) { return $letters }
    $drives = @(Get-CimInstance Win32_DiskDrive -ErrorAction SilentlyContinue)
    $dd = $drives | Where-Object { $_.Index -eq $Number } | Select-Object -First 1
    if (-not $dd -and $Serial) { $dd = $drives | Where-Object { "$($_.SerialNumber)".Trim() -eq $Serial.Trim() } | Select-Object -First 1 }
    if (-not $dd -and $FriendlyName) { $dd = $drives | Where-Object { "$($_.Model)".Trim() -eq $FriendlyName.Trim() } | Select-Object -First 1 }
    if (-not $dd) { return @() }
    $out = @()
    foreach ($part in (Get-CimAssociatedInstance -InputObject $dd -ResultClassName Win32_DiskPartition -ErrorAction SilentlyContinue)) {
        foreach ($ld in (Get-CimAssociatedInstance -InputObject $part -ResultClassName Win32_LogicalDisk -ErrorAction SilentlyContinue)) { if ($ld.DeviceID) { $out += [string]$ld.DeviceID } }
    }
    return @($out | Select-Object -Unique)
}

function Get-WSDiskMountState {
    <#
    .SYNOPSIS
        Explica por que um disco nao tem letra (offline, somente leitura, sem particao, particao RAW...).
    #>
    param([int]$Number)
    $disk = Get-Disk -Number $Number -ErrorAction SilentlyContinue
    if (-not $disk) { return "O Windows não informou as partições deste disco." }
    if ($disk.IsOffline) { return "O disco está offline no Windows." }
    $parts = @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.Size -gt 100MB -and $_.Type -notin 'Reserved', 'System', 'Recovery' -and -not $_.IsSystem })
    if ($parts.Count -eq 0) { return "O disco não tem partições de dados (pode estar vazio ou com a tabela de partições danificada)." }
    $raw = @($parts | Where-Object { -not (Get-Volume -Partition $_ -ErrorAction SilentlyContinue).FileSystemType -or "$((Get-Volume -Partition $_ -ErrorAction SilentlyContinue).FileSystemType)" -match 'Unknown|RAW' })
    if ($raw.Count -eq $parts.Count) { return "A partição está sem sistema de arquivos reconhecido (RAW). Pode ser dano no disco: não formate se quiser recuperar os dados." }
    return "A partição existe, mas está sem letra de unidade."
}

function Mount-WSDisk {
    <#
    .SYNOPSIS
        Coloca o disco online e da letra as particoes de dados que estao sem letra.
    #>
    param([Parameter(Mandatory)][int]$Number)
    $ErrorActionPreference = 'Continue'
    $done = New-Object System.Collections.Generic.List[string]
    $disk = Get-Disk -Number $Number -ErrorAction SilentlyContinue
    if (-not $disk) { throw "Disco $Number não encontrado." }
    if ($disk.IsOffline) { Set-Disk -Number $Number -IsOffline $false -ErrorAction SilentlyContinue; $done.Add("Disco colocado online.") }
    if ($disk.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false -ErrorAction SilentlyContinue; $done.Add("Proteção contra gravação removida.") }
    Start-Sleep -Seconds 2
    foreach ($p in (Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.Size -gt 100MB -and $_.Type -notin 'Reserved', 'System', 'Recovery' -and -not $_.IsSystem -and -not ($_.DriveLetter -and [string]$_.DriveLetter -match '^[A-Z]$') })) {
        try {
            Add-PartitionAccessPath -DiskNumber $Number -PartitionNumber $p.PartitionNumber -AssignDriveLetter -ErrorAction Stop
            $done.Add("Partição $($p.PartitionNumber) recebeu letra.")
        } catch { $done.Add("Partição $($p.PartitionNumber): não foi possível dar letra ($($_.Exception.Message)).") }
    }
    $letters = @(Get-WSDiskLetters -Number $Number)
    if ($letters.Count) { $done.Add("Unidades disponíveis: " + ($letters -join ', ')); Write-WSLog "Disco $Number montado: $($letters -join ', ')" -Level OK }
    else { $done.Add((Get-WSDiskMountState -Number $Number)) }
    return [pscustomobject]@{ Results = [string[]]$done; Letters = [string[]]$letters }
}

function Get-WSChkdskSummary {
    param($Output)
    $keep = @($Output | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -notmatch '^\d+ (por cento|percent)|percent complete|^Progress|^Est.gio|^Stage' })
    foreach ($l in $keep) { Write-WSLog "  $l" }
    return $keep
}

function Invoke-WSChkdsk {
    <#
    .SYNOPSIS
        Roda o chkdsk pelo cmd em UTF-8 (chcp 65001): acentos certos e argumentos sem interferencia do PowerShell.
        -Answer responde a pergunta "agendar para o proximo reinicio?".
    #>
    param([Parameter(Mandatory)][string]$Arguments, [string]$Answer)
    $cmd = "chcp 65001 >nul & " + $(if ($Answer) { "(echo $Answer& echo $Answer) | " } else { '' }) + "chkdsk.exe $Arguments"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:windir 'System32\cmd.exe'
    $psi.Arguments = "/d /c `"$cmd`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $lines = @(($out + "`n" + $errTask.Result) -split "`r?`n" | ForEach-Object { ($_ -split "`r")[-1] } | Where-Object { $_.Trim() })
    $code = $p.ExitCode
    if ($lines -match '(?i)par.metro inv.lido|invalid parameter') { $code = 99 }
    return [pscustomobject]@{ ExitCode = $code; Lines = [string[]]$lines }
}

function Invoke-WSDiskCheck {
    <#
    .SYNOPSIS
        Verifica ou corrige as particoes de um disco com o chkdsk.
        Scan = so leitura, sem desmontar. Fix = corrige o sistema de arquivos (/f).
        Surface = /r: procura setores ruins e move os dados legiveis (demorado).
        A particao do Windows nao pode ser desmontada: a correcao fica agendada para o proximo reinicio.
    #>
    param([Parameter(Mandatory)][int]$Number, [ValidateSet('Scan', 'Fix', 'Surface')][string]$Mode = 'Scan')
    $ErrorActionPreference = 'Continue'
    $vols = @(Get-WSDiskLetters -Number $Number)
    $results = New-Object System.Collections.Generic.List[string]
    $reboot = $false
    if ($vols.Count -eq 0) { $results.Add("O disco $Number não tem partições com letra para verificar."); return [pscustomobject]@{ Results = [string[]]$results; Reboot = $false; Problems = $false } }
    $problems = $false
    $i = 0
    foreach ($v in $vols) {
        $i++
        $fs = (Get-Volume -DriveLetter $v[0] -ErrorAction SilentlyContinue).FileSystemType
        Set-WSStatus -Text "chkdsk em $v ($i de $($vols.Count))" -Percent -1
        if ($Mode -eq 'Scan') {
            Write-WSLog "Verificando $v (chkdsk /scan, só leitura)..."
            $a = if ("$fs" -match 'NTFS|ReFS') { "$v /scan" } else { "$v" }
            $r = Invoke-WSChkdsk -Arguments $a
            [void](Get-WSChkdskSummary $r.Lines)
            if ($r.ExitCode -eq 0) { $results.Add("${v} nenhum problema no sistema de arquivos.") }
            elseif ($r.ExitCode -eq 99) { $problems = $true; $results.Add("${v} o chkdsk não aceitou o comando. Veja o registro.") }
            else { $problems = $true; $results.Add("${v} foram encontrados problemas. Use Corrigir erros.") }
            continue
        }
        $flag = if ($Mode -eq 'Surface') { '/r' } else { '/f' }
        if ($v -eq $env:SystemDrive) {
            Write-WSLog "Agendando chkdsk $v $flag para o próximo reinício..."
            $r = Invoke-WSChkdsk -Arguments "$v $flag" -Answer $(if ((Get-Culture).TwoLetterISOLanguageName -eq 'pt') { 'S' } else { 'Y' })
            [void](Get-WSChkdskSummary $r.Lines)
            & fsutil.exe dirty set $v 2>&1 | Out-Null
            $reboot = $true
            $results.Add("${v} é a partição do Windows. A correção foi agendada e roda no próximo reinício (não desligue o PC durante).")
            continue
        }
        Write-WSLog "Corrigindo $v (chkdsk $flag /x). Programas com arquivos abertos nesse disco perdem o acesso por um instante."
        $r = Invoke-WSChkdsk -Arguments "$v $flag /x"
        $code = $r.ExitCode
        [void](Get-WSChkdskSummary $r.Lines)
        switch ($code) {
            0 { $results.Add("${v} nenhum erro encontrado.") }
            1 { $results.Add("${v} erros encontrados e corrigidos.") }
            2 { $results.Add("${v} limpeza feita, sem erros graves.") }
            default { $problems = $true; $results.Add("${v} o chkdsk não conseguiu corrigir tudo (código $code). Veja o registro.") }
        }
    }
    if ($reboot) { $sync.RestartNeeded = $true }
    $results.Add("O chkdsk confere o sistema de arquivos (pastas, índices e setores marcados). A saúde física do disco (desgaste, setores realocados, erros do SMART) aparece no cartão do disco e não muda com o chkdsk.")
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Results = [string[]]$results; Reboot = $reboot; Problems = $problems }
}

function Optimize-WSDisk {
    <#
    .SYNOPSIS
        Otimiza as particoes de um disco: TRIM no SSD, desfragmentacao no HD.
    #>
    param([Parameter(Mandatory)][int]$Number)
    $ErrorActionPreference = 'Continue'
    $disk = Get-PhysicalDisk | Where-Object { [int]$_.DeviceId -eq $Number } | Select-Object -First 1
    $ssd = [string]$disk.MediaType -in '4', 'SSD' -or [string]$disk.BusType -in '17', 'NVMe'
    $results = New-Object System.Collections.Generic.List[string]
    foreach ($v in (Get-WSDiskLetters -Number $Number)) {
        $p = [pscustomobject]@{ DriveLetter = $v[0] }
        $fs = (Get-Volume -DriveLetter $v[0] -ErrorAction SilentlyContinue).FileSystemType
        if ("$fs" -notmatch 'NTFS|ReFS') { $results.Add("${v}: sistema de arquivos $fs não precisa de otimização."); continue }
        Set-WSStatus -Text $(if ($ssd) { "TRIM em $v" } else { "Desfragmentando $v (pode demorar)" }) -Percent -1
        try {
            if ($ssd) { Optimize-Volume -DriveLetter $p.DriveLetter -ReTrim -ErrorAction Stop; $results.Add("${v}: TRIM concluído.") }
            else { Optimize-Volume -DriveLetter $p.DriveLetter -Defrag -ErrorAction Stop; $results.Add("${v}: desfragmentação concluída.") }
            Write-WSLog "$v otimizado." -Level OK
        } catch {
            $results.Add("${v}: não foi possível otimizar ($($_.Exception.Message)).")
            Write-WSLog "Falha ao otimizar ${v}: $($_.Exception.Message)" -Level WARN
        }
    }
    if ($results.Count -eq 0) { $results.Add("O disco $Number não tem partições com letra para otimizar.") }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Results = [string[]]$results }
}

function Backup-WSDiskFiles {
    <#
    .SYNOPSIS
        Copia os arquivos de um disco com risco para outra pasta (robocopy, poucas tentativas
        em setores ruins para nao travar). No disco do Windows copia so a pasta Usuarios.
    #>
    param([Parameter(Mandatory)][int]$Number, [Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Continue'
    $destDisk = $null
    try { $destDisk = (Get-Partition -DriveLetter $Destination[0] -ErrorAction Stop).DiskNumber } catch { }
    if ($destDisk -eq $Number) { throw "O destino está no mesmo disco. Escolha uma pasta em outro disco." }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HHmm'
    $copied = New-Object System.Collections.Generic.List[string]
    foreach ($p in (Get-WSDiskLetters -Number $Number | ForEach-Object { [pscustomobject]@{ DriveLetter = $_[0] } })) {
        $src = if ("$($p.DriveLetter):" -eq $env:SystemDrive) { "$env:SystemDrive\Users" } else { "$($p.DriveLetter):\" }
        $dst = Join-Path $Destination ("Backup_{0}_{1}" -f $p.DriveLetter, $stamp)
        Set-WSStatus -Text "Copiando $src para $dst" -Percent -1
        Write-WSLog "Copiando $src para $dst (arquivos ilegíveis são pulados)..."
        & robocopy.exe $src $dst /E /R:1 /W:1 /MT:8 /XJ /NP /NFL /NDL /XD '$RECYCLE.BIN' 'System Volume Information' /XF pagefile.sys hiberfil.sys swapfile.sys 2>&1 |
            ForEach-Object { $t = "$_".Trim(); if ($t -match '^(Dirs|Files|Bytes|Diret|Arquivos)\s*:') { Write-WSLog "  $t" } }
        $code = $LASTEXITCODE
        if ($code -lt 8) { $copied.Add("$src -> $dst") } else { $copied.Add("$src -> $dst (alguns arquivos não puderam ser lidos; veja o registro)") }
    }
    Set-WSStatus -Percent 100
    Write-WSLog "Backup concluído." -Level OK
    return [pscustomobject]@{ Copied = [string[]]$copied }
}

# ---------------------------------------------------------------------------
#  Atributos SMART detalhados (discos SATA) e diagnostico especifico
# ---------------------------------------------------------------------------

function Get-WSSmartNames {
    return @{
    1 = "Taxa de erros de leitura"; 5 = "Setores realocados"; 9 = "Horas ligado"; 10 = "Repetições de giro"; 12 = "Ligações"
    171 = "Falhas de programação"; 172 = "Falhas de apagamento"; 177 = "Desgaste (nivelamento)"; 179 = "Blocos reserva usados"
    181 = "Falhas de programação"; 182 = "Falhas de apagamento"; 184 = "Erros ponta a ponta"; 187 = "Erros não corrigíveis relatados"
    188 = "Tempo esgotado de comando"; 194 = "Temperatura"; 196 = "Eventos de realocação"; 197 = "Setores pendentes"
    198 = "Setores incorrigíveis (offline)"; 199 = "Erros de transmissão (cabo SATA)"; 202 = "Vida útil usada"
    231 = "Vida útil restante (SSD)"; 233 = "Desgaste da memória (SSD)"; 169 = "Vida útil restante"
    }
}

function Get-WSSmartAttributes {
    <#
    .SYNOPSIS
        Le os atributos SMART brutos (MSStorageDriver_FailurePredictData) por numero do disco.
        Retorna @{ <numero> = @{ <id> = @{ Current; Worst; Raw } } }.
    #>
    $byPnp = @{}
    try {
        foreach ($p in Get-CimInstance -Namespace root/wmi -ClassName MSStorageDriver_FailurePredictData -ErrorAction Stop) {
            $v = [byte[]]$p.VendorSpecific
            if (-not $v -or $v.Length -lt 362) { continue }
            $attrs = @{}
            for ($i = 0; $i -lt 30; $i++) {
                $o = 2 + $i * 12
                $id = [int]$v[$o]
                if ($id -eq 0) { continue }
                $raw = [int64]0
                for ($b = 5; $b -ge 0; $b--) { $raw = ($raw -shl 8) + [int64]$v[$o + 5 + $b] }
                $attrs[$id] = @{ Current = [int]$v[$o + 3]; Worst = [int]$v[$o + 4]; Raw = $raw }
            }
            $byPnp[(([string]$p.InstanceName) -replace '_\d+$', '').ToUpperInvariant()] = $attrs
        }
    } catch { }
    $result = @{}
    if ($byPnp.Count -eq 0) { return $result }
    foreach ($dd in (Get-CimInstance Win32_DiskDrive -ErrorAction SilentlyContinue)) {
        $k = ([string]$dd.PNPDeviceID).ToUpperInvariant()
        if ($byPnp.ContainsKey($k)) { $result[[int]$dd.Index] = $byPnp[$k] }
    }
    return $result
}

function Get-WSDiskDiagnosis {
    <#
    .SYNOPSIS
        Explica em portugues o que os numeros do disco significam e o que fazer.
    #>
    param($Disk, $Smart)
    $ssd = $Disk.Media -match 'SSD'
    $realloc = if ($Smart -and $Smart[5]) { $Smart[5].Raw } else { $null }
    $pending = if ($Smart -and $Smart[197]) { $Smart[197].Raw } else { $null }
    $offline = if ($Smart -and $Smart[198]) { $Smart[198].Raw } else { $null }
    $crc = if ($Smart -and $Smart[199]) { $Smart[199].Raw } else { $null }
    $reported = if ($Smart -and $Smart[187]) { $Smart[187].Raw } else { $null }
    $lines = New-Object System.Collections.Generic.List[string]
    $short = New-Object System.Collections.Generic.List[string]
    $level = 'ok'
    $bump = { param($l) if ($l -eq 'bad' -or ($l -eq 'warn' -and $script:lvl -eq 'ok')) { $script:lvl = $l } }
    $script:lvl = 'ok'
    if ($null -ne $Disk.Life -and $Disk.Life -le 10) {
        & $bump 'bad'
        $short.Add("desgaste das células do SSD (vida útil $($Disk.Life)%), sem erros de leitura")
        $lines.Add("Desgaste: as células de memória do SSD chegaram ao limite de gravações previsto pelo fabricante (vida útil $($Disk.Life)%). Isso não é erro de leitura: o disco ainda lê e grava, mas pode passar a funcionar só para leitura ou parar sem aviso. Copie os arquivos importantes e planeje a troca; não use como disco principal.")
    } elseif ($null -ne $Disk.Life -and $Disk.Life -le 30) {
        & $bump 'warn'
        $short.Add("vida útil do SSD em $($Disk.Life)%")
        $lines.Add("Desgaste: restam $($Disk.Life)% da vida útil das células do SSD. Funciona normalmente, mas já vale manter backup em dia.")
    }
    $growing = $Disk.Trend -match '^subiu'
    if (($realloc -gt 0) -or ($pending -gt 0) -or ($offline -gt 0)) {
        $severe = $growing -or $realloc -gt 50 -or $pending -ge 10 -or $offline -ge 10
        & $bump $(if ($severe) { 'bad' } else { 'warn' })
        $short.Add("$([int64]$pending + [int64]$offline) setor(es) pendente(s)/incorrigível(is), $([int64]$realloc) realocado(s)" + $(if ($severe) { ", aumentando" } else { ", estáveis" }))
        $txt = "Setores: $([int64]$realloc) realocado(s), $([int64]$pending) pendente(s), $([int64]$offline) incorrigível(is)."
        if ($pending -gt 0 -and -not $severe) { $txt += " Pendente é um setor que falhou numa leitura e aguarda ser regravado: ao ser regravado o disco o conserta ou troca por um reserva. Poucos e estáveis não indicam que o disco está morrendo. Para resolver: faça backup e use Reescrever o disco inteiro (apaga tudo) ou a Varredura de setores." }
        elseif ($severe) { $txt += " São muitos ou estão aumentando: copie os arquivos agora e troque o disco." }
        else { $txt += " O disco já trocou esses setores por reservas; acompanhe se o número sobe." }
        $lines.Add($txt)
    }
    if ($crc -gt 0) {
        & $bump 'warn'
        $short.Add("$crc erro(s) de cabo SATA")
        $lines.Add("Erros de transmissão: $crc. Não é defeito do disco: é o cabo SATA ou o conector (o contador nunca zera; só preocupa se subir). Se subir, troque o cabo ou a porta SATA da placa-mãe.")
    }
    if ($Disk.Errors -gt 0) {
        $noDefect = ($Smart -and $realloc -eq 0 -and $pending -eq 0 -and -not ($offline -gt 0))
        if ($Smart -and -not $noDefect -and -not $growing) {
            & $bump 'warn'
            $lines.Add("Erros não corrigidos: $($Disk.Errors), compatíveis com os setores pendentes acima" + $(if ($Disk.Trend) { " ($($Disk.Trend))" } else { '' }) + ".")
        } elseif ($growing) {
            & $bump 'bad'
            $short.Add("erros de leitura aumentando")
            $lines.Add("Erros não corrigidos: $($Disk.Errors), e o número $($Disk.Trend). O disco está piorando: faça backup agora.")
        } elseif ($noDefect) {
            & $bump 'warn'
            $short.Add("$($Disk.Errors) erro(s) antigo(s), sem defeito físico")
            $lines.Add("Erros não corrigidos: $($Disk.Errors) registrado(s) pelo próprio disco em algum momento dos $('{0:N0}' -f [int64]$Disk.Hours) horas de uso, mas sem setores realocados ou pendentes" + $(if ($Disk.Trend) { " e sem aumento ($($Disk.Trend))" } else { '' }) + ". Costuma vir de queda de energia ou mau contato no cabo; não indica defeito ativo. O WINSPEED acompanha e avisa se o número subir.")
        } else {
            & $bump 'warn'
            $short.Add("$($Disk.Errors) erro(s) de leitura não corrigidos")
            $lines.Add("Erros não corrigidos: $($Disk.Errors). O disco não informa os atributos de setores ao Windows, então não dá para separar defeito físico de um erro antigo. Faça backup e rode a Varredura de setores.")
        }
    }
    if ($reported -gt 0 -and -not ($Disk.Errors -gt 0)) {
        & $bump 'warn'
        $lines.Add("O disco relatou $reported erro(s) de leitura não corrigível(is) ao sistema. Faça backup e rode a Varredura de setores.")
    }
    if ($Disk.Temp -ge 70) { & $bump 'warn'; $short.Add("temperatura alta"); $lines.Add("Temperatura alta ($($Disk.Temp) °C): melhore a ventilação do gabinete.") }
    if ($Disk.Health -eq 'Unhealthy') { & $bump 'bad'; $short.Add("o disco relatou falha iminente"); $lines.Add("O próprio disco avisou falha iminente (SMART). Copie os arquivos agora.") }
    $lines.Add("Importante: Verificar/Corrigir erros (chkdsk) confere o sistema de arquivos (pastas, índices). A saúde física vem dos números acima, que o chkdsk não muda. 'Estado no Windows' é um aviso geral que só muda quando o próprio disco declara falha; os atributos detalhados avisam bem antes.")
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Level $script:lvl
    $o | Add-Member NoteProperty Text ([string[]]$lines)
    $o | Add-Member NoteProperty Short ([string[]]$short)
    return $o
}

function Get-WSMemoryTop {
    <#
    .SYNOPSIS
        Programas que mais usam memoria (conjunto de trabalho privado, como no Gerenciador de Tarefas),
        somando os processos de mesmo nome, mais as maquinas virtuais do Hyper-V.
    #>
    param([int]$Top = 12)
    $rows = @{}
    $counts = @{}
    try {
        foreach ($p in (Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -ErrorAction Stop)) {
            if ($p.Name -in '_Total', 'Idle') { continue }
            $n = ([string]$p.Name) -replace '#\d+$', ''
            $rows[$n] = [double]$rows[$n] + [double]$p.WorkingSetPrivate
            $counts[$n] = [int]$counts[$n] + 1
        }
    } catch {
        foreach ($p in (Get-Process)) { $rows[$p.ProcessName] = [double]$rows[$p.ProcessName] + [double]$p.WorkingSet64; $counts[$p.ProcessName] = [int]$counts[$p.ProcessName] + 1 }
    }
    $desc = @{}
    try { foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { if (-not $desc[$p.ProcessName] -and $p.Description) { $desc[$p.ProcessName] = [string]$p.Description } } } catch { }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($k in $rows.Keys) {
        $label = if ($k -match '^vmmem') { "Máquinas virtuais (vmmem)" } elseif ($desc[$k] -and $desc[$k] -ne $k) { "$($desc[$k]) ($k)" } else { $k }
        if ($label.Length -gt 48) { $label = $label.Substring(0, 45) + '...' }
        if ($counts[$k] -gt 1) { $label += " - $($counts[$k]) processos" }
        $list.Add([pscustomobject]@{ Name = $label; Bytes = $rows[$k] })
    }
    try {
        foreach ($vm in @(Get-VM -ErrorAction Stop | Where-Object { [string]$_.State -in 'Running', '2' })) {
            $list.Add([pscustomobject]@{ Name = "VM do Hyper-V: $($vm.Name)"; Bytes = [double]$vm.MemoryAssigned })
        }
    } catch { }
    return @($list | Sort-Object Bytes -Descending | Select-Object -First $Top)
}


function Get-WSHypervisorReason {
    <#
    .SYNOPSIS
        Com o hipervisor do Windows ligado a BIOS informa a virtualizacao como "desligada";
        descobre quem ligou o hipervisor (nem sempre e o recurso Hyper-V).
    #>
    $who = New-Object System.Collections.Generic.List[string]
    $names = [ordered]@{
        'Microsoft-Hyper-V-All'            = "recurso Hyper-V"
        'VirtualMachinePlatform'           = "Plataforma de Máquina Virtual (WSL 2 / Android)"
        'HypervisorPlatform'               = "Plataforma do Hipervisor do Windows (VirtualBox/VMware)"
        'Containers-DisposableClientVM'    = "Área Restrita do Windows (Sandbox)"
    }
    foreach ($f in $names.Keys) {
        try {
            $st = (Get-WindowsOptionalFeature -Online -FeatureName $f -ErrorAction Stop).State
            if ([string]$st -in 'Enabled', '2') { $who.Add($names[$f]) }
        } catch { }
    }
    try {
        $dg = Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        if (@($dg.SecurityServicesRunning) -contains 2) { $who.Add("Integridade de memória (Segurança do Windows > Isolamento de núcleo)") }
        elseif ([int]$dg.VirtualizationBasedSecurityStatus -eq 2) { $who.Add("Segurança baseada em virtualização (VBS)") }
    } catch { }
    if ($who.Count) { return "Ligada na BIOS e em uso pelo Windows: " + ($who -join ', ') }
    return "Ligada na BIOS e em uso pelo hipervisor do Windows"
}
