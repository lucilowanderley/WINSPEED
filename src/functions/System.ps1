# ============================================================================
#  Sistema: recursos opcionais, reparos, Windows Update, energia, DNS
# ============================================================================

function Install-WSFeatures {
    param([string[]]$Keys)
    $sync.RestartNeeded = $true
    $keys = @($Keys | Where-Object { $_ })
    $i = 0
    foreach ($key in $keys) {
        $i++
        $feature = $sync.configs.features.$key
        Set-WSStatus -Text "Configurando $($feature.name) ($i de $($keys.Count))" -Percent ([int](($i - 1) / $keys.Count * 100))
        Write-WSLog "Configurando recurso: $($feature.name)"
        $failed = $false
        foreach ($name in @($feature.feature)) {
            if (-not $name) { continue }
            try {
                Enable-WindowsOptionalFeature -Online -FeatureName $name -All -NoRestart -ErrorAction Stop | Out-Null
                Write-WSLog "Recurso habilitado: $name" -Level OK
            } catch {
                $failed = $true
                Write-WSLog "Não foi possível habilitar $name : $($_.Exception.Message)" -Level WARN
            }
        }
        if (-not $failed) {
            foreach ($s in @($feature.invokeScript)) { if ($s) { Invoke-WSScript -Script $s -Name $feature.name } }
        }
    }
    Write-WSLog "Reinicie o computador para concluir a instalação dos recursos." -Level WARN
}

function Invoke-WSSystemRepair {
    <#
    .SYNOPSIS
        Verifica o disco (chkdsk), repara a imagem do Windows (DISM) e os arquivos do sistema (SFC).
    #>
    $steps = @(
        @{ Label = 'Verificando o disco (chkdsk)'; Args = '/c chkdsk /scan /perf'; Ok = @(0, 1, 2) },
        @{ Label = 'Reparando a imagem do Windows (DISM)'; Args = '/c dism /online /cleanup-image /restorehealth'; Ok = @(0, 3010) },
        @{ Label = 'Verificando arquivos do sistema (SFC)'; Args = '/c sfc /scannow'; Ok = @(0) }
    )
    $n = 0
    foreach ($step in $steps) {
        $n++
        Set-WSStatus -Text "$($step.Label) - etapa $n de 3" -Percent ([int](($n - 1) / 3 * 100))
        Write-WSLog $step.Label
        $p = Start-Process cmd.exe -ArgumentList $step.Args -NoNewWindow -Wait -PassThru
        if ($step.Ok -contains $p.ExitCode) {
            Write-WSLog "$($step.Label): concluído (código $($p.ExitCode))" -Level OK
        } else {
            Write-WSLog "$($step.Label): terminou com código $($p.ExitCode)" -Level WARN
        }
    }
    $sync.RestartNeeded = $true
    Write-WSLog "Reparo do sistema finalizado. Se algo foi corrigido, reinicie o computador." -Level OK
}

function Reset-WSWindowsUpdate {
    param([switch]$Aggressive)
    $sync.RestartNeeded = $true
    if ($Aggressive) { Invoke-WSSystemRepair }
    Set-WSStatus -Text "Parando serviços do Windows Update" -Percent 10
    foreach ($svc in @('BITS', 'wuauserv', 'appidsvc', 'cryptsvc')) { Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue }

    Set-WSStatus -Text "Limpando arquivos temporários do Windows Update" -Percent 25
    Remove-Item "$env:ALLUSERSPROFILE\Application Data\Microsoft\Network\Downloader\qmgr*.dat" -ErrorAction SilentlyContinue
    $stamp = Get-Date -Format 'yyyyMMddHHmmss'
    if ($Aggressive) {
        Rename-Item "$env:SystemRoot\SoftwareDistribution\DataStore" "DataStore.bak$stamp" -ErrorAction SilentlyContinue
        Rename-Item "$env:SystemRoot\System32\catroot2" "catroot2.bak$stamp" -ErrorAction SilentlyContinue
        $sd = 'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWLOCRRC;;;AU)(A;;CCLCSWRPWPDTLOCRRC;;;PU)'
        sc.exe sdset bits $sd | Out-Null
        sc.exe sdset wuauserv $sd | Out-Null
    }
    Rename-Item "$env:SystemRoot\SoftwareDistribution\Download" "Download.bak$stamp" -ErrorAction SilentlyContinue
    Remove-Item "$env:SystemRoot\WindowsUpdate.log" -ErrorAction SilentlyContinue

    Set-WSStatus -Text "Registrando novamente as DLLs do Windows Update" -Percent 45
    $dlls = 'atl.dll', 'urlmon.dll', 'mshtml.dll', 'shdocvw.dll', 'browseui.dll', 'jscript.dll', 'vbscript.dll', 'scrrun.dll', 'msxml.dll', 'msxml3.dll',
        'msxml6.dll', 'actxprxy.dll', 'softpub.dll', 'wintrust.dll', 'dssenh.dll', 'rsaenh.dll', 'gpkcsp.dll', 'sccbase.dll', 'slbcsp.dll', 'cryptdlg.dll',
        'oleaut32.dll', 'ole32.dll', 'shell32.dll', 'initpki.dll', 'wuapi.dll', 'wuaueng.dll', 'wuaueng1.dll', 'wucltui.dll', 'wups.dll', 'wups2.dll',
        'wuweb.dll', 'qmgr.dll', 'qmgrprxy.dll', 'wucltux.dll', 'muweb.dll', 'wuwebv.dll'
    foreach ($dll in $dlls) {
        $path = Join-Path "$env:SystemRoot\System32" $dll
        if (Test-Path $path) { Start-Process -FilePath regsvr32.exe -ArgumentList '/s', $path -NoNewWindow -Wait }
    }

    Set-WSStatus -Text "Removendo configurações de WSUS e políticas antigas" -Percent 65
    foreach ($name in 'AccountDomainSid', 'PingID', 'SusClientId') {
        Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate' -Name $name -ErrorAction SilentlyContinue
    }
    Remove-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($name in 'BranchReadinessLevel', 'DeferFeatureUpdatesPeriodInDays', 'DeferQualityUpdatesPeriodInDays') {
        Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings' -Name $name -ErrorAction SilentlyContinue
    }

    Set-WSStatus -Text "Redefinindo o Winsock" -Percent 75
    netsh winsock reset | Out-Null
    Get-BitsTransfer -AllUsers -ErrorAction SilentlyContinue | Remove-BitsTransfer -ErrorAction SilentlyContinue

    Set-WSStatus -Text "Iniciando os serviços do Windows Update" -Percent 85
    Set-Service -Name BITS -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name wuauserv -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name appidsvc -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name cryptsvc -StartupType Automatic -ErrorAction SilentlyContinue
    foreach ($svc in @('BITS', 'wuauserv', 'appidsvc', 'cryptsvc')) { Start-Service -Name $svc -ErrorAction SilentlyContinue }

    Set-WSStatus -Text "Procurando atualizações" -Percent 95
    try { (New-Object -ComObject Microsoft.Update.AutoUpdate).DetectNow() } catch { }
    Start-Process -FilePath 'usoclient.exe' -ArgumentList 'StartInteractiveScan' -ErrorAction SilentlyContinue
    Write-WSLog "Windows Update redefinido. Reinicie o computador." -Level OK
}

function Set-WSUpdates {
    <#
    .SYNOPSIS
        Modo das atualizacoes: Default (padrao do Windows), Security (recomendado) ou Disable.
    #>
    param([ValidateSet('Default', 'Security', 'Disable')][string]$Mode)
    $sync.RestartNeeded = $true
    $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $au = "$wu\AU"
    $tasks = '\Microsoft\Windows\InstallService\*', '\Microsoft\Windows\UpdateOrchestrator\*', '\Microsoft\Windows\UpdateAssistant\*',
        '\Microsoft\Windows\WaaSMedic\*', '\Microsoft\Windows\WindowsUpdate\*', '\Microsoft\WindowsUpdate\*'

    if ($Mode -eq 'Disable') {
        Write-WSLog "Desativando o Windows Update..." -Level WARN
        Set-WSRegistry -Path $au -Name 'NoAutoUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path $au -Name 'AUOptions' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' -Name 'DODownloadMode' -Type DWord -Value 0
        foreach ($svc in 'BITS', 'wuauserv', 'UsoSvc') {
            Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue
            Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue
        }
        Remove-Item -Path "$env:windir\SoftwareDistribution\*" -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($t in $tasks) { Get-ScheduledTask -TaskPath $t -ErrorAction SilentlyContinue | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null }
        Write-WSLog "Windows Update desativado. Reinicie o computador." -Level WARN
        return
    }

    # Default e Security partem do estado padrao
    foreach ($entry in @(
            @{ Path = $au; Names = 'NoAutoUpdate', 'AUOptions', 'NoAutoRebootWithLoggedOnUsers', 'AUPowerManagement' },
            @{ Path = $wu; Names = 'ExcludeWUDriversInQualityUpdate', 'DeferFeatureUpdates', 'DeferFeatureUpdatesPeriodInDays', 'DeferQualityUpdates', 'DeferQualityUpdatesPeriodInDays', 'DisableWindowsUpdateAccess' },
            @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Names = 'BranchReadinessLevel', 'DeferFeatureUpdatesPeriodInDays', 'DeferQualityUpdatesPeriodInDays' },
            @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata'; Names = @('PreventDeviceMetadataFromNetwork') },
            @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching'; Names = 'DontPromptForWindowsUpdate', 'DontSearchWindowsUpdate', 'DriverUpdateWizardWuSearchEnabled' },
            @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config'; Names = @('DODownloadMode') })) {
        foreach ($name in $entry.Names) { Remove-ItemProperty -Path $entry.Path -Name $name -ErrorAction SilentlyContinue }
    }
    Set-Service -Name BITS -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name wuauserv -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name UsoSvc -StartupType Automatic -ErrorAction SilentlyContinue
    Start-Service -Name UsoSvc -ErrorAction SilentlyContinue
    $medic = 'HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc'
    if ((Get-ItemProperty -Path $medic -Name Start -ErrorAction SilentlyContinue).Start -ne 3) {
        Set-ItemProperty -Path $medic -Name Start -Type DWord -Value 3 -ErrorAction SilentlyContinue
    }
    foreach ($t in $tasks) { Get-ScheduledTask -TaskPath $t -ErrorAction SilentlyContinue | Enable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null }

    if ($Mode -eq 'Security') {
        Write-WSLog "Aplicando configuração recomendada: segurança em dia, recursos adiados."
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata' -Name 'PreventDeviceMetadataFromNetwork' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching' -Name 'DontPromptForWindowsUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching' -Name 'DontSearchWindowsUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching' -Name 'DriverUpdateWizardWuSearchEnabled' -Type DWord -Value 0
        Set-WSRegistry -Path $wu -Name 'ExcludeWUDriversInQualityUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path $wu -Name 'DeferFeatureUpdates' -Type DWord -Value 1
        Set-WSRegistry -Path $wu -Name 'DeferFeatureUpdatesPeriodInDays' -Type DWord -Value 365
        Set-WSRegistry -Path $wu -Name 'DeferQualityUpdates' -Type DWord -Value 1
        Set-WSRegistry -Path $wu -Name 'DeferQualityUpdatesPeriodInDays' -Type DWord -Value 4
        Set-WSRegistry -Path $au -Name 'AUOptions' -Type DWord -Value 3
        Set-WSRegistry -Path $au -Name 'AUPowerManagement' -Type DWord -Value 0
        Write-WSLog "Pronto: drivers não vêm mais pelo Windows Update, atualizações de recursos adiadas por 365 dias e de qualidade por 4 dias." -Level OK
    } else {
        Write-WSLog "Windows Update restaurado ao padrão. Reinicie o computador." -Level OK
    }
}

function Set-WSPowerPlan {
    param([ValidateSet('Ultimate', 'High', 'Balanced', 'Restore')][string]$Plan)
    switch ($Plan) {
        'Ultimate' {
            $output = powercfg /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61
            $guid = ($output | Select-String -Pattern '[A-Fa-f0-9-]{36}').Matches.Value | Select-Object -First 1
            if ($guid) {
                powercfg /changename $guid "Desempenho Máximo (WINSPEED)" | Out-Null
                powercfg /setactive $guid
                Write-WSLog "Plano Desempenho Máximo ativado." -Level OK
            } else { Write-WSLog "Não foi possível criar o plano Desempenho Máximo." -Level WARN }
        }
        'High' { powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c; Write-WSLog "Plano Alto desempenho ativado." -Level OK }
        'Balanced' { powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e; Write-WSLog "Plano Equilibrado ativado." -Level OK }
        'Restore' { powercfg /restoredefaultschemes; Write-WSLog "Planos de energia restaurados ao padrão." -Level OK }
    }
}

function Get-WSActivePowerPlan {
    $line = powercfg /getactivescheme
    if ($line -match '\((.+)\)') { return $Matches[1] }
    return ''
}

function Set-WSDNS {
    param([string]$Provider)
    $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
    if (-not $adapters) { Write-WSLog "Nenhuma placa de rede conectada." -Level WARN; return }
    foreach ($adapter in $adapters) {
        try {
            if ($Provider -eq 'DHCP') {
                Remove-WSSplitDns -Quiet
                Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ResetServerAddresses -ErrorAction Stop
                Write-WSLog "$($adapter.Name): DNS automático (DHCP)" -Level OK
                continue
            }
            $dns = $sync.configs.dns.$Provider
            $v4 = @(@($dns.Primary, $dns.Secondary) | Where-Object { $_ })
            $v6 = @(@($dns.Primary6, $dns.Secondary6) | Where-Object { $_ })
            if (Get-Command Add-DnsClientDohServerAddress -ErrorAction SilentlyContinue) {
                if ($dns.DohTemplate) {
                    foreach ($ip in ($v4 + $v6)) {
                        try {
                            if (Get-DnsClientDohServerAddress -ServerAddress $ip -ErrorAction SilentlyContinue) {
                                Set-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $dns.DohTemplate -AllowFallbackToUdp $true -AutoUpgrade $true -ErrorAction Stop | Out-Null
                            } else {
                                Add-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $dns.DohTemplate -AllowFallbackToUdp $true -AutoUpgrade $true -ErrorAction Stop | Out-Null
                            }
                        } catch { }
                    }
                }
            }
            Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses ($v4 + $v6) -ErrorAction Stop
            Write-WSLog "$($adapter.Name): DNS $($dns.name) ($($v4 -join ', '))" -Level OK
        } catch {
            Write-WSLog "$($adapter.Name): não foi possível alterar o DNS: $($_.Exception.Message)" -Level WARN
        }
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

function Send-WSDnsQuery {
    <#
    .SYNOPSIS
        Envia uma consulta DNS (tipo A) direto por UDP e devolve o tempo em ms, ou $null se nao respondeu.
        Sem o cache e as novas tentativas do Windows, que distorciam a medicao.
    #>
    param([string]$Server, [string]$Name, [int]$TimeoutMs = 1500)
    $id = Get-Random -Minimum 1 -Maximum 65535
    $bytes = New-Object System.Collections.Generic.List[byte]
    $bytes.AddRange([byte[]]@([byte]($id -shr 8), [byte]($id -band 0xFF), 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
    foreach ($label in $Name.Split('.')) {
        $l = [Text.Encoding]::ASCII.GetBytes($label)
        $bytes.Add([byte]$l.Length); $bytes.AddRange($l)
    }
    $bytes.AddRange([byte[]]@(0x00, 0x00, 0x01, 0x00, 0x01))
    $packet = $bytes.ToArray()
    $udp = New-Object System.Net.Sockets.UdpClient
    try {
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $udp.Connect($Server, 53)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void]$udp.Send($packet, $packet.Length)
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $resp = $udp.Receive([ref]$remote)
            if ($resp.Length -ge 4 -and $resp[0] -eq [byte]($id -shr 8) -and $resp[1] -eq [byte]($id -band 0xFF)) {
                $sw.Stop()
                if (($resp[3] -band 0x0F) -ne 0) { return $null }   # erro do servidor
                return [Math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            }
        }
        return $null
    } catch { return $null } finally { $udp.Close() }
}

function Get-WSCurrentDns {
    <#
    .SYNOPSIS
        Servidores DNS (IPv4) que o Windows usa agora nas placas conectadas.
    #>
    try {
        $up = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object Status -eq 'Up' | ForEach-Object ifIndex)
        @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.InterfaceIndex -in $up } | ForEach-Object ServerAddresses | Where-Object { $_ } | Select-Object -Unique)
    } catch { @() }
}

function Test-WSDNSLatency {
    <#
    .SYNOPSIS
        Mede o tempo de resposta de cada DNS: 1 consulta de aquecimento e 6 medidas
        por UDP direto; usa a mediana. Inclui o DNS atual (provedor/roteador).
    #>
    $names = 'google.com', 'youtube.com', 'microsoft.com', 'wikipedia.org', 'whatsapp.net', 'globo.com'
    $targets = New-Object System.Collections.Generic.List[object]
    $known = @{}
    foreach ($item in Get-WSItems $sync.configs.dns) {
        $targets.Add([pscustomobject]@{ Key = $item.Key; Name = $item.Value.name; Server = $item.Value.Primary })
        $known[[string]$item.Value.Primary] = $item.Value.name
    }
    foreach ($ip in Get-WSCurrentDns) {
        if ($known.ContainsKey($ip)) { continue }
        $private = $ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.)'
        $label = if ($private) { "Atual: roteador / provedor ($ip)" } else { "Atual: DNS do provedor ($ip)" }
        $targets.Insert(0, [pscustomobject]@{ Key = 'DHCP'; Name = $label; Server = $ip })
    }
    $results = foreach ($t in $targets) {
        [void](Send-WSDnsQuery -Server $t.Server -Name 'example.com' -TimeoutMs 1500)   # aquecimento
        $times = @(foreach ($n in $names) { Send-WSDnsQuery -Server $t.Server -Name $n -TimeoutMs 1500 })
        $ok = @($times | Where-Object { $null -ne $_ } | Sort-Object)
        $ms = if ($ok.Count -ge 3) { [int][Math]::Round($ok[[int][Math]::Floor($ok.Count / 2)]) } else { 9999 }
        $lost = $names.Count - $ok.Count
        [pscustomobject]@{ Key = $t.Key; Name = $t.Name; Ms = $ms; Lost = $lost; Server = $t.Server }
    }
    return @($results | Sort-Object Ms)
}

function Set-WSNtpPool {
    Start-Service w32time -ErrorAction SilentlyContinue
    w32tm /config /update /manualpeerlist:"a.ntp.br,0x8 b.ntp.br,0x8 pool.ntp.org,0x8" /syncfromflags:MANUAL | Out-Null
    Restart-Service w32time -ErrorAction SilentlyContinue
    w32tm /resync | Out-Null
    Write-WSLog "Relógio sincronizado com ntp.br e pool.ntp.org." -Level OK
}

function Reset-WSNetwork {
    netsh winsock reset | Out-Null
    netsh int ip reset | Out-Null
    ipconfig /flushdns | Out-Null
    $sync.RestartNeeded = $true
    Write-WSLog "Configurações de rede redefinidas. Reinicie o computador." -Level OK
}

function Enable-WSSSHServer {
    if ((Get-WindowsCapability -Name 'OpenSSH.Server*' -Online | Select-Object -First 1).State -ne 'Installed') {
        Write-WSLog "Instalando o servidor OpenSSH (pode demorar)..."
        Get-WindowsCapability -Name 'OpenSSH.Server*' -Online | Add-WindowsCapability -Online | Out-Null
    }
    Set-Service -Name sshd -StartupType Automatic
    Start-Service -Name sshd
    Set-Service -Name ssh-agent -StartupType Automatic -ErrorAction SilentlyContinue
    Start-Service -Name ssh-agent -ErrorAction SilentlyContinue
    if (-not (Get-NetFirewallRule -Name 'sshd' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
    } else {
        Set-NetFirewallRule -Name 'sshd' -Enabled True
    }
    Write-WSLog "Servidor OpenSSH ativo na porta 22. Chaves de administrador: $env:ProgramData\ssh\administrators_authorized_keys" -Level OK
}

function Start-WSExternalTool {
    param([ValidateSet('OOSU', 'Autologon')][string]$Tool)
    $folder = Join-Path $sync.dir 'ferramentas'
    switch ($Tool) {
        'OOSU' {
            $file = Join-Path $folder 'OOSU10.exe'
            Save-WSFile -Uri 'https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe' -Destination $file -Label 'O&O ShutUp10++'
            Start-Process -FilePath $file
        }
        'Autologon' {
            $file = Join-Path $folder 'Autologon.exe'
            Save-WSFile -Uri 'https://live.sysinternals.com/Autologon.exe' -Destination $file -Label 'Autologon'
            Start-Process -FilePath $file -ArgumentList '/accepteula'
        }
    }
}

function Get-WSSystemInfo {
    $info = [ordered]@{}
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        $caption = $os.Caption -replace '^Microsoft\s+', ''
        if ([int]$os.BuildNumber -ge 22000) { $caption = $caption -replace 'Windows 10', 'Windows 11' }
        $info.OS = $caption
        $info.OSDetail = "Versão $($cv.DisplayVersion) - build $($os.BuildNumber).$($cv.UBR)"
        $up = (Get-Date) - $os.LastBootUpTime
        $info.Uptime = if ($up.Days -gt 0) { "{0} d {1} h {2} min" -f $up.Days, $up.Hours, $up.Minutes } else { "{0} h {1} min" -f $up.Hours, $up.Minutes }
        $info.RamTotal = [double]$os.TotalVisibleMemorySize * 1KB
        $info.RamFree = [double]$os.FreePhysicalMemory * 1KB
    } catch { }
    try {
        $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
        $info.CPU = ($cpu.Name -replace '\s+', ' ').Trim()
        $info.CPUDetail = "$($cpu.NumberOfCores) núcleos / $($cpu.NumberOfLogicalProcessors) threads"
    } catch { }
    try {
        # Ignora adaptadores virtuais (monitor indireto "MS Idd", acesso remoto, espelhamento)
        $all = @(Get-CimInstance Win32_VideoController)
        $real = @($all | Where-Object { $_.Name -notmatch 'Basic|Remote|Virtual|Parsec|Meta|Idd|Indirect|Mirror|DisplayLink|Citrix|VNC|spacedesk|Splashtop|Duet|Sunshine|Hyper-V' })
        $gpu = $real | Sort-Object @{ Expression = { if ($_.Name -match 'NVIDIA|AMD|Radeon|Intel|Arc') { 0 } else { 1 } } }, @{ Expression = { -[double]$_.AdapterRAM } } | Select-Object -First 1
        if (-not $gpu) { $gpu = $all | Select-Object -First 1 }
        $info.GPU = $gpu.Name
        $info.GPUDetail = "Driver $($gpu.DriverVersion)"
    } catch { }
    try {
        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'"
        $info.DiskTotal = [double]$disk.Size
        $info.DiskFree = [double]$disk.FreeSpace
        $media = ''
        try {
            $number = (Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':') -ErrorAction Stop).DiskNumber
            $pd = Get-PhysicalDisk | Where-Object { $_.DeviceId -eq [string]$number } | Select-Object -First 1
            $media = [string]$pd.MediaType
            if ($pd.BusType -eq 'NVMe') { $media = 'SSD NVMe' }
        } catch { }
        $info.DiskType = $media
    } catch { }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem
        $info.Model = "$($cs.Manufacturer) $($cs.Model)".Trim()
        $info.IsLaptop = ($cs.PCSystemType -eq 2)
        $info.User = $env:USERNAME
        $info.Computer = $env:COMPUTERNAME
    } catch { }
    try { $info.PowerPlan = Get-WSActivePowerPlan } catch { }
    return [pscustomobject]$info
}

function New-WSReport {
    param([ValidateSet('Battery', 'System')][string]$Type)
    $folder = Join-Path $sync.dir 'relatorios'
    if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm'
    switch ($Type) {
        'Battery' {
            $file = Join-Path $folder "bateria_$stamp.html"
            powercfg /batteryreport /output "$file" | Out-Null
        }
        'System' {
            $file = Join-Path $folder "sistema_$stamp.txt"
            $lines = New-Object System.Collections.ArrayList
            $si = Get-WSSystemInfo
            [void]$lines.Add("Relatório do sistema - WINSPEED $($sync.version) - $(Get-Date)")
            [void]$lines.Add(('=' * 60))
            foreach ($p in $si.PSObject.Properties) { [void]$lines.Add(("{0,-12}: {1}" -f $p.Name, $p.Value)) }
            [void]$lines.Add('')
            [void]$lines.Add('Programas instalados:')
            $paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
            Get-ItemProperty $paths -ErrorAction SilentlyContinue | Where-Object DisplayName | Sort-Object DisplayName -Unique |
                ForEach-Object { [void]$lines.Add(("  {0} {1}" -f $_.DisplayName, $_.DisplayVersion)) }
            [void]$lines.Add('')
            [void]$lines.Add('Drivers com problema:')
            Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -ne 0 } |
                ForEach-Object { [void]$lines.Add(("  {0} (código {1})" -f $_.Name, $_.ConfigManagerErrorCode)) }
            [IO.File]::WriteAllLines($file, $lines, [Text.Encoding]::UTF8)
        }
    }
    if (Test-Path $file) {
        Write-WSLog "Relatório salvo em $file" -Level OK
        Start-Process $file
    } else {
        Write-WSLog "Não foi possível gerar o relatório (computadores sem bateria não geram relatório de bateria)." -Level WARN
    }
}

# ---------------------------------------------------------------------------
#  DNS publico + dominios internos do provedor (NRPT: regra por sufixo)
# ---------------------------------------------------------------------------

function Get-WSIspDnsInfo {
    <#
    .SYNOPSIS
        DNS entregues pelo provedor/roteador (DHCP) e sufixos de dominio da rede, mesmo que o DNS ja tenha sido trocado.
    #>
    $servers = New-Object System.Collections.Generic.List[string]
    $suffixes = New-Object System.Collections.Generic.List[string]
    foreach ($a in @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
        $key = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.InterfaceGuid)"
        $p = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        foreach ($ip in (([string]$p.DhcpNameServer) -split '[ ,]+')) { if ($ip -and -not $servers.Contains($ip)) { $servers.Add($ip) } }
        if ($p.DhcpDomain -and -not $suffixes.Contains([string]$p.DhcpDomain)) { $suffixes.Add([string]$p.DhcpDomain) }
        $c = Get-DnsClient -InterfaceIndex $a.ifIndex -ErrorAction SilentlyContinue
        if ($c.ConnectionSpecificSuffix -and -not $suffixes.Contains([string]$c.ConnectionSpecificSuffix)) { $suffixes.Add([string]$c.ConnectionSpecificSuffix) }
        if ($servers.Count -eq 0 -and -not $p.NameServer) {
            foreach ($ip in @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)) { if (-not $servers.Contains($ip)) { $servers.Add($ip) } }
        }
    }
    foreach ($s in @((Get-DnsClientGlobalSetting -ErrorAction SilentlyContinue).SuffixSearchList)) { if ($s -and -not $suffixes.Contains($s)) { $suffixes.Add($s) } }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty IspServers ([string[]]@($servers | Where-Object { $_ -and $_.Trim() }))
    $o | Add-Member NoteProperty Suffixes ([string[]]@($suffixes | Where-Object { $_ -notmatch '^(home|lan|local|localdomain|reddog\.microsoft\.com)$|cloudapp\.net$|internal\.cloudapp' }))
    $o | Add-Member NoteProperty Rules @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'WINSPEED' } | ForEach-Object { "$(@($_.Namespace) -join ',') -> $(@($_.NameServers) -join ',')" })
    return $o
}

function Set-WSSplitDns {
    <#
    .SYNOPSIS
        Usa um DNS publico (ex.: Cloudflare) para tudo e manda so os dominios internos informados
        para os DNS do provedor (regras NRPT). Primario/secundario nao resolve: o DNS publico
        responde "nao existe" para nomes internos e o Windows nao pergunta ao secundario.
    #>
    param([string]$Provider = 'Cloudflare', [Parameter(Mandatory)][string[]]$Suffixes, [Parameter(Mandatory)][string[]]$IspServers)
    Remove-WSSplitDns -Quiet
    Set-WSDNS -Provider $Provider
    foreach ($s in $Suffixes) {
        $ns = '.' + $s.Trim().TrimStart('.')
        if ($ns -eq '.') { continue }
        Add-DnsClientNrptRule -Namespace $ns -NameServers $IspServers -Comment 'WINSPEED' -ErrorAction Stop
        Write-WSLog "Domínio interno $ns -> DNS do provedor ($($IspServers -join ', '))" -Level OK
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

function Remove-WSSplitDns {
    param([switch]$Quiet)
    $rules = @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'WINSPEED' })
    foreach ($r in $rules) { Remove-DnsClientNrptRule -Name $r.Name -Force -ErrorAction SilentlyContinue }
    if (-not $Quiet) { Write-WSLog "$($rules.Count) regra(s) de domínio interno removida(s)." -Level OK }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}
