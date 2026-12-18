# ============================================================================
#  Check-up de saude do computador (nota de 0 a 100 e pontos de atencao)
# ============================================================================

function Get-WSHealthCheck {
    <#
    .SYNOPSIS
        Faz verificacoes rapidas (somente leitura) e devolve a nota e a lista.
        State: ok, warn (atencao) ou bad (problema). Fix: pagina ou acao sugerida.
    #>
    $checks = New-Object System.Collections.Generic.List[object]
    function Add-Check($Title, $Value, $Detail, $State, $Fix, $FixText, [int]$Icon) {
        $checks.Add([pscustomobject]@{ Title = $Title; Value = $Value; Detail = $Detail; State = $State; Fix = $Fix; FixText = $FixText; Icon = $Icon })
    }

    # Memoria e tempo ligado
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $total = [double]$os.TotalVisibleMemorySize * 1KB
        $free = [double]$os.FreePhysicalMemory * 1KB
        $pct = [int](($total - $free) / $total * 100)
        $st = if ($pct -ge 90) { 'bad' } elseif ($pct -ge 80) { 'warn' } else { 'ok' }
        Add-Check "Memória RAM em uso" "$pct%" ("{0} livres de {1}" -f (Format-WSSize $free), (Format-WSSize $total)) $st 'Startup' "Ver inicialização" 0xE964
        $hours = [int]((Get-Date) - $os.LastBootUpTime).TotalHours
        $up = if ($hours -ge 48) { "{0} dias" -f [Math]::Floor($hours / 24) } else { "$hours h" }
        $st = if ($hours -ge 168) { 'bad' } elseif ($hours -ge 72) { 'warn' } else { 'ok' }
        $det = if ($st -eq 'ok') { "Desde o último reinício" } else { "Reiniciar libera memória e conclui atualizações" }
        Add-Check "Tempo ligado" $up $det $st 'Restart' "Reiniciar" 0xE823
    } catch { }

    # Disco do sistema
    try {
        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop
        $freePct = [int]($disk.FreeSpace / $disk.Size * 100)
        $st = if ($freePct -lt 5 -or $disk.FreeSpace -lt 5GB) { 'bad' } elseif ($freePct -lt 12 -or $disk.FreeSpace -lt 15GB) { 'warn' } else { 'ok' }
        Add-Check "Espaço no disco $env:SystemDrive" ("{0} livres" -f (Format-WSSize $disk.FreeSpace)) "$freePct% do disco disponível" $st 'Cleanup' "Fazer limpeza" 0xEDA2
    } catch { }

    # Temporarios
    try {
        $tmp = Get-WSPathSize -Paths @($env:TEMP, "$env:SystemRoot\Temp")
        $st = if ($tmp -ge 3GB) { 'bad' } elseif ($tmp -ge 700MB) { 'warn' } else { 'ok' }
        Add-Check "Arquivos temporários" (Format-WSSize $tmp) "Pastas TEMP do usuário e do Windows" $st 'Cleanup' "Fazer limpeza" 0xEA99
    } catch { }

    # Inicializacao
    try {
        $items = @(Get-WSStartupItems)
        $on = @($items | Where-Object Enabled).Count
        $st = if ($on -ge 15) { 'bad' } elseif ($on -ge 9) { 'warn' } else { 'ok' }
        Add-Check "Programas na inicialização" "$on" "$on de $($items.Count) abrem junto com o Windows" $st 'Startup' "Revisar" 0xE7E8
    } catch { }

    # Antivirus
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $age = [int]$mp.AntivirusSignatureAge
        if (-not $mp.RealTimeProtectionEnabled) {
            Add-Check "Antivírus" "Proteção desligada" "A proteção em tempo real do Microsoft Defender está desativada" 'bad' 'Defender' "Abrir Segurança" 0xEA18
        } elseif ($age -gt 7) {
            Add-Check "Antivírus" "Desatualizado" "Definições com $age dias" 'warn' 'Defender' "Abrir Segurança" 0xEA18
        } else {
            Add-Check "Antivírus" "Ativo" "Microsoft Defender em dia" 'ok' $null $null 0xEA18
        }
    } catch {
        try {
            $av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop)
            if ($av.Count) { Add-Check "Antivírus" "Ativo" (($av.displayName | Select-Object -Unique) -join ', ') 'ok' $null $null 0xEA18 }
        } catch { }
    }

    # Firewall
    try {
        $off = @(Get-NetFirewallProfile -ErrorAction Stop | Where-Object { -not $_.Enabled })
        if ($off.Count) { Add-Check "Firewall" "Desligado" ("Perfis sem proteção: " + ($off.Name -join ', ')) 'bad' 'Firewall' "Abrir Firewall" 0xE72E }
        else { Add-Check "Firewall" "Ativo" "Todas as redes protegidas" 'ok' $null $null 0xE72E }
    } catch { }

    # Drivers
    try {
        $bad = @(Get-WSProblemDevices)
        if ($bad.Count) { Add-Check "Drivers" "$($bad.Count) com problema" "Dispositivos com alerta no Gerenciador de Dispositivos" 'warn' 'Drivers' "Ver drivers" 0xE772 }
        else { Add-Check "Drivers" "Tudo certo" "Nenhum dispositivo com problema" 'ok' $null $null 0xE772 }
    } catch { }

    # Reinicio pendente
    try {
        $r = Test-WSPendingReboot
        if ($r.Pending) { Add-Check "Reinício pendente" "Sim" ("Aguardando: " + ($r.Reasons -join ', ')) 'warn' 'Restart' "Reiniciar" 0xE777 }
        else { Add-Check "Reinício pendente" "Não" "Nada aguardando reinício" 'ok' $null $null 0xE777 }
    } catch { }

    # Telemetria
    try {
        $tel = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' -Name AllowTelemetry -ErrorAction SilentlyContinue).AllowTelemetry
        if ($null -ne $tel -and [int]$tel -le 1) { Add-Check "Privacidade" "Telemetria reduzida" "Coleta de dados no mínimo" 'ok' $null $null 0xE7B3 }
        else { Add-Check "Privacidade" "Telemetria ativa" "O Windows envia dados de uso para a Microsoft" 'warn' 'Tweaks' "Ver ajustes" 0xE7B3 }
    } catch { }

    $score = 100
    foreach ($c in $checks) { if ($c.State -eq 'warn') { $score -= 7 } elseif ($c.State -eq 'bad') { $score -= 15 } }
    $score = [Math]::Max(5, $score)
    $all = $checks.ToArray()
    $warn = 0
    foreach ($c in $all) { if ($c.State -ne 'ok') { $warn++ } }
    $result = New-Object PSObject
    $result | Add-Member -NotePropertyName Score -NotePropertyValue ([int]$score)
    $result | Add-Member -NotePropertyName Checks -NotePropertyValue $all
    $result | Add-Member -NotePropertyName Warnings -NotePropertyValue $warn
    $result | Add-Member -NotePropertyName Time -NotePropertyValue ((Get-Date).ToString('HH:mm'))
    return $result
}
