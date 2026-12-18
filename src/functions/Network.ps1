# ============================================================================
#  Otimizacao da placa de rede e do TCP/IP (com copia de seguranca e desfazer)
# ============================================================================

function Get-WSNetAdapters {
    <#
    .SYNOPSIS
        Placas de rede fisicas, com tipo, velocidade e estado.
    #>
    Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -ne 'Disabled' } | ForEach-Object {
        $wifi = ($_.NdisPhysicalMedium -eq 9) -or ($_.InterfaceDescription -match 'Wi-?Fi|Wireless|802\.11|WLAN')
        [pscustomobject]@{
            Name        = $_.Name
            Description = $_.InterfaceDescription
            Type        = if ($wifi) { 'Wi-Fi' } else { 'Cabo (Ethernet)' }
            Speed       = [string]$_.LinkSpeed
            Status      = if ($_.Status -eq 'Up') { 'Conectada' } else { 'Desconectada' }
            Guid        = [string]$_.InterfaceGuid
            Up          = ($_.Status -eq 'Up')
        }
    }
}

function Get-WSNetBackupPath { Join-Path $sync.dir 'rede-backup.json' }

function Get-WSNetAdapterTuning {
    # Propriedades avancadas da placa: palavra-chave do driver e valor desejado.
    # 'max' = maior valor permitido pelo driver (buffers).
    # (funcao, e nao variavel, para existir tambem nas tarefas em segundo plano)
    return [ordered]@{
    '*ReceiveBuffers'            = 'max'   # mais pacotes na fila: menos perdas em downloads rapidos
    '*TransmitBuffers'           = 'max'   # idem para upload
    '*RSS'                       = '1'     # distribui o trafego entre os nucleos da CPU
    '*LsoV2IPv4'                 = '1'     # a placa divide os envios grandes (upload)
    '*LsoV2IPv6'                 = '1'
    '*TCPChecksumOffloadIPv4'    = '3'     # placa calcula checksums (envio e recebimento)
    '*TCPChecksumOffloadIPv6'    = '3'
    '*UDPChecksumOffloadIPv4'    = '3'
    '*UDPChecksumOffloadIPv6'    = '3'
    '*IPChecksumOffloadIPv4'     = '3'
    '*EEE'                       = '0'     # Energy Efficient Ethernet: causa quedas de velocidade
    'AdvancedEEE'                = '0'
    'EEELinkAdvertisement'       = '0'
    'EnableGreenEthernet'        = '0'     # economia de energia (Realtek)
    'GigaLite'                   = '0'     # limita a 500 Mbps para economizar (Realtek)
    'PowerSavingMode'            = '0'
    'ULPMode'                    = '0'     # Ultra Low Power (Intel)
    '*SelectiveSuspend'          = '0'     # placas USB dormindo
    'MIMOPowerSaveMode'          = '3'     # Wi-Fi: sem economia de energia no MIMO
    'ThroughputBoosterEnabled'   = '1'     # Wi-Fi Intel: aumenta a vazao
    'uAPSDSupport'               = '0'     # Wi-Fi: economia de energia que aumenta a latencia
    }
}

function Get-WSNetTuningPlan {
    <#
    .SYNOPSIS
        Lista o que seria alterado em cada placa (valor atual -> novo), sem alterar nada.
    #>
    param([string[]]$Adapters)
    $plan = New-Object System.Collections.Generic.List[object]
    $WSNetAdapterTuning = Get-WSNetAdapterTuning
    foreach ($name in $Adapters) {
        $props = @(Get-NetAdapterAdvancedProperty -Name $name -AllProperties -ErrorAction SilentlyContinue)
        foreach ($kw in $WSNetAdapterTuning.Keys) {
            $p = $props | Where-Object { $_.RegistryKeyword -eq $kw } | Select-Object -First 1
            if (-not $p) { continue }
            $target = $WSNetAdapterTuning[$kw]
            if ($target -eq 'max') {
                if ($p.NumericParameterMaxValue) {
                    $target = [string]$p.NumericParameterMaxValue
                } elseif ($p.ValidRegistryValues) {
                    $target = [string](@($p.ValidRegistryValues | ForEach-Object { [int]$_ }) | Sort-Object | Select-Object -Last 1)
                } else { continue }
            } elseif ($p.ValidRegistryValues -and ($p.ValidRegistryValues -notcontains $target)) {
                continue
            }
            $current = [string](@($p.RegistryValue)[0])
            if ($current -eq $target) { continue }
            $plan.Add([pscustomobject]@{ Adapter = $name; Keyword = $kw; Display = $p.DisplayName; Current = $current; Target = $target })
        }
    }
    return $plan.ToArray()
}

function Get-WSRegValue {
    param([string]$Path, [string]$Name)
    try { return (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

function Optimize-WSNetwork {
    <#
    .SYNOPSIS
        Ajusta TCP/IP e as placas de rede para maxima velocidade de download e upload.
        Salva os valores originais em rede-backup.json para o Undo-WSNetwork.
    .PARAMETER LowLatency
        Tambem desativa o algoritmo de Nagle (respostas mais rapidas em jogos e chamadas).
    #>
    param([switch]$LowLatency)
    $ErrorActionPreference = 'Continue'
    $adapters = @(Get-WSNetAdapters)
    if ($adapters.Count -eq 0) { throw "Nenhuma placa de rede encontrada." }
    $backupPath = Get-WSNetBackupPath
    $backup = [ordered]@{ Date = (Get-Date).ToString('s'); Adapters = @(); Power = @(); Registry = @(); Global = @{} }
    $hadBackup = Test-Path $backupPath

    # 1. Copia de seguranca do estado atual
    Set-WSStatus -Text "Rede: salvando a configuração atual" -Percent 5
    try {
        $tcp = Get-NetTCPSetting -SettingName Internet -ErrorAction Stop
        $backup.Global.AutoTuning = [string]$tcp.AutoTuningLevelLocal
        $backup.Global.Heuristics = [string]$tcp.ScalingHeuristics
        $backup.Global.Congestion = [string]$tcp.CongestionProvider
    } catch { }
    try {
        $off = Get-NetOffloadGlobalSetting -ErrorAction Stop
        $backup.Global.RSS = [string]$off.ReceiveSideScaling
        $backup.Global.RSC = [string]$off.ReceiveSegmentCoalescing
    } catch { }
    $plan = @(Get-WSNetTuningPlan -Adapters @($adapters.Name))
    $backup.Adapters = @($plan | ForEach-Object { @{ Adapter = $_.Adapter; Keyword = $_.Keyword; Value = $_.Current } })
    foreach ($a in $adapters) {
        try {
            $pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction Stop
            $backup.Power += @{ Adapter = $a.Name; Allow = [string]$pm.AllowComputerToTurnOffDevice }
        } catch { }
    }
    $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    $regs = @(@{ Path = $mm; Name = 'NetworkThrottlingIndex'; Value = 0xffffffff }, @{ Path = $mm; Name = 'SystemResponsiveness'; Value = 10 })
    if ($LowLatency) {
        foreach ($a in $adapters) {
            $ip = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.Guid)"
            if (Test-Path $ip) {
                $regs += @{ Path = $ip; Name = 'TcpAckFrequency'; Value = 1 }
                $regs += @{ Path = $ip; Name = 'TCPNoDelay'; Value = 1 }
            }
        }
    }
    foreach ($r in $regs) { $backup.Registry += @{ Path = $r.Path; Name = $r.Name; Value = (Get-WSRegValue $r.Path $r.Name) } }
    if ($hadBackup) {
        Write-WSLog "Já existe uma cópia da configuração original de rede; ela foi mantida para o Desfazer."
    } else {
        $backup | ConvertTo-Json -Depth 5 | Set-Content -Path $backupPath -Encoding UTF8
        Write-WSLog "Configuração original salva em $backupPath"
    }

    # 2. TCP/IP global
    Set-WSStatus -Text "Rede: ajustando o TCP/IP" -Percent 25
    $global = @(
        @{ D = "Ajuste automático da janela TCP (downloads rápidos)"; A = 'int tcp set global autotuninglevel=normal' },
        @{ D = "Sem limitação heurística da janela TCP"; A = 'int tcp set heuristics disabled' },
        @{ D = "Receive Side Scaling (vários núcleos)"; A = 'int tcp set global rss=enabled' },
        @{ D = "Receive Segment Coalescing (menos uso de CPU)"; A = 'int tcp set global rsc=enabled' },
        @{ D = "Controle de congestionamento CUBIC"; A = 'int tcp set supplemental template=internet congestionprovider=cubic' }
    )
    foreach ($g in $global) {
        $out = & netsh.exe ($g.A -split ' ') 2>&1
        if ($LASTEXITCODE -eq 0) { Write-WSLog "  OK: $($g.D)" -Level OK } else { Write-WSLog "  Ignorado: $($g.D) ($(([string]$out).Trim()))" -Level WARN }
    }
    foreach ($r in $regs) {
        try {
            if (-not (Test-Path $r.Path)) { New-Item -Path $r.Path -Force | Out-Null }
            Set-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -Type DWord -Force -ErrorAction Stop
        } catch { Write-WSLog "  Não foi possível gravar $($r.Name): $($_.Exception.Message)" -Level WARN }
    }
    Write-WSLog "  OK: sem limite de banda para multimídia (NetworkThrottlingIndex)" -Level OK
    if ($LowLatency) { Write-WSLog "  OK: algoritmo de Nagle desativado (menor latência)" -Level OK }

    # 3. Placas de rede
    $i = 0
    foreach ($a in $adapters) {
        $i++
        Set-WSStatus -Text "Rede: ajustando $($a.Name) ($i de $($adapters.Count))" -Percent (40 + [int](50 * $i / $adapters.Count))
        Write-WSLog "Placa: $($a.Name) - $($a.Description)"
        foreach ($p in @($plan | Where-Object Adapter -eq $a.Name)) {
            try {
                Set-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword $p.Keyword -RegistryValue $p.Target -NoRestart -ErrorAction Stop
                Write-WSLog "  OK: $($p.Display): $($p.Current) -> $($p.Target)" -Level OK
            } catch { Write-WSLog "  Ignorado: $($p.Display) ($($_.Exception.Message))" -Level WARN }
        }
        try {
            Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction Stop
            Write-WSLog "  OK: o Windows não desliga mais a placa para economizar energia" -Level OK
        } catch { }
    }

    # 4. Reinicia as placas para aplicar (a conexao cai por alguns segundos)
    Set-WSStatus -Text "Rede: reiniciando as placas (a internet cai por alguns segundos)" -Percent 92
    foreach ($a in $adapters) { Restart-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction SilentlyContinue }
    & ipconfig.exe /flushdns 2>&1 | Out-Null
    Set-WSStatus -Percent 100
    Write-WSLog ("Rede otimizada: {0} placa(s), {1} propriedade(s) alterada(s)." -f $adapters.Count, $plan.Count) -Level OK
    return [pscustomobject]@{ Adapters = $adapters.Count; Changes = $plan.Count }
}

function Undo-WSNetwork {
    <#
    .SYNOPSIS
        Volta a configuracao de rede salva antes da primeira otimizacao.
    #>
    $ErrorActionPreference = 'Continue'
    $path = Get-WSNetBackupPath
    if (-not (Test-Path $path)) { throw "Não há cópia da configuração de rede: a otimização não foi aplicada por este computador." }
    $b = Get-Content $path -Raw | ConvertFrom-Json
    Set-WSStatus -Text "Rede: restaurando a configuração original" -Percent 20
    if ($b.Global.AutoTuning) { & netsh.exe int tcp set global "autotuninglevel=$($b.Global.AutoTuning.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.Heuristics) { & netsh.exe int tcp set heuristics ($b.Global.Heuristics.ToLower()) 2>&1 | Out-Null }
    if ($b.Global.RSS) { & netsh.exe int tcp set global "rss=$($b.Global.RSS.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.RSC) { & netsh.exe int tcp set global "rsc=$($b.Global.RSC.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.Congestion) { & netsh.exe int tcp set supplemental template=internet "congestionprovider=$($b.Global.Congestion.ToLower())" 2>&1 | Out-Null }
    foreach ($r in @($b.Registry)) {
        if ($null -eq $r.Value) { Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue }
        else { Set-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -Type DWord -Force -ErrorAction SilentlyContinue }
    }
    foreach ($p in @($b.Adapters)) {
        try { Set-NetAdapterAdvancedProperty -Name $p.Adapter -RegistryKeyword $p.Keyword -RegistryValue $p.Value -NoRestart -ErrorAction Stop }
        catch { Write-WSLog "Não foi possível restaurar $($p.Keyword) em $($p.Adapter)" -Level WARN }
    }
    foreach ($p in @($b.Power)) {
        if ($p.Allow -in 'Enabled', 'Disabled') { Set-NetAdapterPowerManagement -Name $p.Adapter -AllowComputerToTurnOffDevice $p.Allow -NoRestart -ErrorAction SilentlyContinue }
    }
    Set-WSStatus -Text "Rede: reiniciando as placas" -Percent 80
    foreach ($name in @($b.Adapters.Adapter + $b.Power.Adapter | Select-Object -Unique)) { if ($name) { Restart-NetAdapter -Name $name -Confirm:$false -ErrorAction SilentlyContinue } }
    Remove-Item $path -Force
    Set-WSStatus -Percent 100
    Write-WSLog "Configuração de rede original restaurada." -Level OK
}
