# ============================================================================
#  Drivers: dispositivos com problema, atualizacoes, backup e restauracao
# ============================================================================

function Get-WSProblemDevices {
    <#
    .SYNOPSIS
        Lista os dispositivos com erro no Gerenciador de Dispositivos.
    #>
    $messages = @{
        1  = "Não está configurado corretamente"
        3  = "Driver corrompido ou sem memória suficiente"
        10 = "O dispositivo não pode ser iniciado"
        12 = "Não há recursos livres suficientes"
        14 = "Precisa reiniciar o computador"
        18 = "Os drivers precisam ser reinstalados"
        19 = "Configuração no registro corrompida"
        21 = "O Windows está removendo o dispositivo"
        22 = "Dispositivo desativado"
        24 = "Dispositivo ausente ou com driver incompleto"
        28 = "Driver não instalado"
        29 = "Desativado pelo firmware (BIOS)"
        31 = "Não está funcionando corretamente"
        32 = "O serviço do driver está desativado"
        37 = "O driver não pôde ser iniciado"
        39 = "Driver corrompido ou ausente"
        43 = "O dispositivo relatou um problema (erro 43)"
        48 = "Driver bloqueado por incompatibilidade"
        52 = "A assinatura digital do driver não foi verificada"
    }
    $ignored = @(Get-WSIgnoredDevices | ForEach-Object { [string]$_.Id })
    $ignHw = @($ignored | Where-Object { $_ -like 'HW:*' } | ForEach-Object { $_.Substring(3) })
    $devices = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
        Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 0, 45 -and $ignored -notcontains [string]$_.PNPDeviceID -and -not (@($_.HardwareID) | Where-Object { $ignHw -contains $_ }) }
    foreach ($d in $devices) {
        $code = [int]$d.ConfigManagerErrorCode
        $msg = if ($messages.ContainsKey($code)) { $messages[$code] } else { "Problema no dispositivo" }
        $id = Get-WSDeviceIdentity -InstanceId ([string]$d.PNPDeviceID) -Name ([string]$d.Name) -Manufacturer ([string]$d.Manufacturer)
        $o = New-Object PSObject
        $o | Add-Member -NotePropertyName Name -NotePropertyValue $(if ($d.Name) { [string]$d.Name } else { "Dispositivo desconhecido" })
        $o | Add-Member -NotePropertyName Class -NotePropertyValue ([string]$d.PNPClass)
        $o | Add-Member -NotePropertyName Code -NotePropertyValue $code
        $o | Add-Member -NotePropertyName Message -NotePropertyValue "$msg (código $code)"
        $o | Add-Member -NotePropertyName DeviceId -NotePropertyValue ([string]$d.PNPDeviceID)
        $o | Add-Member -NotePropertyName HardwareIds -NotePropertyValue ([string[]]@($d.HardwareID))
        $o | Add-Member -NotePropertyName Missing -NotePropertyValue ($code -eq 28)
        $o | Add-Member -NotePropertyName Identity -NotePropertyValue $id
        $advice = Get-WSDeviceAdvice -Code $code -Usb:($id.Bus -eq 'USB')
        $block = $null; $setup = $null
        if ($code -eq 28) {
            $block = Get-WSDeviceInstallBlock -InstanceId ([string]$d.PNPDeviceID) -HardwareIds @($d.HardwareID) -ClassGuid ([string]$d.ClassGuid)
            $setup = Get-WSSetupApiInfo -InstanceId ([string]$d.PNPDeviceID)
            if ($setup.DriverName) {
                $extra = "o Windows reconhece como '$($setup.DriverName)'" + $(if ($setup.Inf) { " ($($setup.Inf))" } else { '' })
                $id.Summary = if ($id.Summary) { "$($id.Summary); $extra" } else { $extra.Substring(0, 1).ToUpper() + $extra.Substring(1) }
                if (-not $id.SearchText -or $id.SearchText -eq [string]$d.PNPDeviceID) { $id.SearchText = $setup.DriverName }
            }
            if ($block.Blocked) {
                $advice = "A instalação está proibida por uma política do Windows: " + ($block.Reasons -join '; ') + ". O reparo salva uma cópia da política, libera só este aparelho e instala o driver."
            } elseif ($setup.PolicyBlocked) {
                $advice = "O Windows registrou que a instalação foi barrada por política, mas nenhuma restrição local foi encontrada; pode vir da empresa (domínio/Intune) ou de outro otimizador. O reparo tenta reinstalar e mostra o que encontrar."
            }
        }
        $swc = ([string]$d.PNPDeviceID -match '^SWD\\' -or (@($d.HardwareID) -match '^SWC\\').Count -gt 0)
        if ($code -eq 28 -and $setup -and $setup.DriverName -match 'Voice Clarity|Clareza') {
            $advice = "Voice Clarity é um efeito de áudio da Microsoft (reduz ruído e eco do microfone) que o Windows Update instala como componente de software; não é uma peça do PC. " + $(if ($block -and $block.Blocked) { "Uma política está bloqueando a instalação: o Reparar libera só este item. " } else { '' }) + "Se continuar com código 28, este PC não é compatível com ele e o aviso é inofensivo: use Ignorar."
        } elseif ($code -eq 28 -and $swc -and -not ($block -and $block.Blocked)) {
            $advice += " É um componente de software do Windows (não uma peça do PC); se o reparo não resolver, é seguro usar Ignorar."
        }
        $o | Add-Member -NotePropertyName SoftwareComponent -NotePropertyValue $swc
        $o | Add-Member -NotePropertyName Advice -NotePropertyValue $advice
        $o | Add-Member -NotePropertyName PolicyBlock -NotePropertyValue $block
        $o | Add-Member -NotePropertyName DriverName -NotePropertyValue $(if ($setup) { $setup.DriverName } else { $null })
        $o | Add-Member -NotePropertyName ClassGuid -NotePropertyValue ([string]$d.ClassGuid)
        $o
    }
}

function Get-WSVendorName {
    <#
    .SYNOPSIS
        Nome do fabricante a partir do codigo VID (USB) ou VEN (PCI).
    #>
    param([string]$Id, [string]$Bus)
    $usb = @{
        '045E' = 'Microsoft'; '046D' = 'Logitech'; '0BDA' = 'Realtek'; '8087' = 'Intel'; '0A12' = 'Cambridge Silicon Radio (Bluetooth)'; '1532' = 'Razer'
        '0781' = 'SanDisk'; '05AC' = 'Apple'; '04E8' = 'Samsung'; '2717' = 'Xiaomi'; '18D1' = 'Google/Android'; '0E8D' = 'MediaTek'; '1A86' = 'QinHeng (CH340)'
        '10C4' = 'Silicon Labs'; '0403' = 'FTDI'; '067B' = 'Prolific'; '0951' = 'Kingston'; '054C' = 'Sony'; '2109' = 'VIA Labs'; '0CF3' = 'Qualcomm Atheros'
        '13D3' = 'AzureWave'; '04CA' = 'Lite-On'; '0489' = 'Foxconn'; '0B05' = 'ASUS'; '1038' = 'SteelSeries'; '1B1C' = 'Corsair'; '046A' = 'Cherry'
        '093A' = 'PixArt'; '258A' = 'Sinowealth'; '3434' = 'Keychron'; '04F2' = 'Chicony'; '5986' = 'Bison (webcam)'; '0C45' = 'Microdia'; '1BCF' = 'Sunplus'
        '1D6B' = 'Linux Foundation'; '05E3' = 'Genesys Logic'; '0BB4' = 'HTC'; '22B8' = 'Motorola'; '12D1' = 'Huawei'; '2A70' = 'OnePlus'; '1004' = 'LG'
        '0FCE' = 'Sony Ericsson'; '17EF' = 'Lenovo'; '03F0' = 'HP'; '413C' = 'Dell'; '04A9' = 'Canon'; '04B8' = 'Epson'; '04F9' = 'Brother'; '0D8C' = 'C-Media (audio)'
        '1395' = 'Sennheiser/EPOS'; '0B0E' = 'Jabra'; '047F' = 'Plantronics'; '2357' = 'TP-Link'; '0846' = 'Netgear'; '0E0F' = 'VMware'; '0A5C' = 'Broadcom'
        '1209' = 'pid.codes (generico)'; '0483' = 'STMicroelectronics'; '2341' = 'Arduino'; '1A40' = 'Terminus (hub USB)'; '0424' = 'Microchip/SMSC'; '0451' = 'Texas Instruments'
        '174C' = 'ASMedia'; '152D' = 'JMicron'; '0BC2' = 'Seagate'; '1058' = 'Western Digital'; '0930' = 'Toshiba'; '048D' = 'ITE'; '0E6F' = 'PDP (controle)'
        '28DE' = 'Valve (Steam)'; '057E' = 'Nintendo'; '044F' = 'Thrustmaster'; '1430' = 'RedOctane'; '24AE' = 'Rapoo'; '1EA7' = 'SHARKOON'; '04D9' = 'Holtek'
    }
    $pci = @{
        '8086' = 'Intel'; '10DE' = 'NVIDIA'; '1002' = 'AMD'; '1022' = 'AMD'; '10EC' = 'Realtek'; '14E4' = 'Broadcom'; '168C' = 'Qualcomm Atheros'; '17CB' = 'Qualcomm'
        '1B21' = 'ASMedia'; '1969' = 'Qualcomm Atheros (Killer)'; '144D' = 'Samsung'; '15B7' = 'SanDisk/WD'; '1E0F' = 'Kioxia'; '1C5C' = 'SK hynix'; '126F' = 'Silicon Motion'
        '1987' = 'Phison'; '2646' = 'Kingston'; '1912' = 'Renesas'; '1106' = 'VIA'; '1814' = 'Ralink/MediaTek'; '14C3' = 'MediaTek'; '1217' = 'O2Micro'; '1180' = 'Ricoh'
        '1B4B' = 'Marvell'; '1D6A' = 'Aquantia'; '1AE0' = 'Google'; '1414' = 'Microsoft (Hyper-V)'; '15AD' = 'VMware'; '80EE' = 'VirtualBox'; '1AF4' = 'Red Hat (VirtIO)'
        '1C00' = 'ENE'; '1D97' = 'Shenzhen Longsys'; '1CC1' = 'ADATA'; '1DBE' = 'INNOGRIT'; '1E4B' = 'MAXIO'; '197B' = 'JMicron'
    }
    $Id = "$Id".ToUpper()
    if ($Bus -eq 'USB') { if ($usb.ContainsKey($Id)) { return $usb[$Id] } }
    elseif ($pci.ContainsKey($Id)) { return $pci[$Id] }
    return $null
}

function Get-WSDeviceIdentity {
    <#
    .SYNOPSIS
        Descobre qual e o aparelho de verdade por tras de um nome generico
        (ex.: "USB Composite Device"): fabricante, VID/PID, nome que o aparelho
        informa, porta USB e dispositivos filhos.
    #>
    param([string]$InstanceId, [string]$Name, [string]$Manufacturer)
    $ErrorActionPreference = 'Continue'
    $bus = ($InstanceId -split '\\')[0].ToUpper()
    $vendorId = $null; $productId = $null
    if ($InstanceId -match 'VID_([0-9A-F]{4})&PID_([0-9A-F]{4})') { $vendorId = $Matches[1]; $productId = $Matches[2]; $busKind = 'USB' }
    elseif ($InstanceId -match 'VEN_([0-9A-F]{4})&DEV_([0-9A-F]{4})') { $vendorId = $Matches[1]; $productId = $Matches[2]; $busKind = 'PCI' }
    else { $busKind = $bus }
    if ($bus -in 'USB', 'USBSTOR', 'HID') { $busKind = 'USB' }
    $vendor = if ($vendorId) { Get-WSVendorName -Id $vendorId -Bus $busKind } else { $null }
    $reported = $null; $location = $null; $children = @()
    if (Get-Command Get-PnpDeviceProperty -ErrorAction SilentlyContinue) {
        try {
            $props = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc', 'DEVPKEY_Device_LocationInfo', 'DEVPKEY_Device_Children' -ErrorAction SilentlyContinue
            foreach ($p in $props) {
                switch ($p.KeyName) {
                    'DEVPKEY_Device_BusReportedDeviceDesc' { $reported = [string]$p.Data }
                    'DEVPKEY_Device_LocationInfo' { $location = [string]$p.Data }
                    'DEVPKEY_Device_Children' { $children = @($p.Data) }
                }
            }
        } catch { }
    }
    $childNames = @()
    foreach ($c in ($children | Select-Object -First 4)) {
        $cn = (Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($c -replace '\\', '\\')) -ErrorAction SilentlyContinue).Name
        if ($cn) { $childNames += $cn }
    }
    if ($location -match 'Port_#0*(\d+)\.Hub_#0*(\d+)') { $location = "porta USB $($Matches[1]) do hub $($Matches[2])" }
    $parts = @()
    if ($reported -and $reported -ne $Name) { $parts += $reported }
    if ($vendor) { $parts += $vendor }
    elseif ($Manufacturer -and $Manufacturer -notmatch '^\(|Standard|Microsoft|Padr') { $parts += $Manufacturer }
    if ($vendorId) { $parts += $(if ($busKind -eq 'USB') { "VID $vendorId / PID $productId" } else { "fabricante $vendorId / modelo $productId" }) }
    if ($location) { $parts += $location }
    if ($childNames.Count) { $parts += "inclui: " + ($childNames -join ', ') }
    $r = New-Object PSObject
    $r | Add-Member -NotePropertyName Bus -NotePropertyValue $busKind
    $r | Add-Member -NotePropertyName VendorId -NotePropertyValue $vendorId
    $r | Add-Member -NotePropertyName ProductId -NotePropertyValue $productId
    $r | Add-Member -NotePropertyName Vendor -NotePropertyValue $vendor
    $r | Add-Member -NotePropertyName ReportedName -NotePropertyValue $reported
    $r | Add-Member -NotePropertyName Location -NotePropertyValue $location
    $r | Add-Member -NotePropertyName Children -NotePropertyValue ([string[]]$childNames)
    $r | Add-Member -NotePropertyName Summary -NotePropertyValue ($parts -join '  |  ')
    $r | Add-Member -NotePropertyName SearchText -NotePropertyValue $(if ($vendorId) { if ($busKind -eq 'USB') { "VID_$vendorId PID_$productId" } else { "VEN_$vendorId DEV_$productId" } } else { $InstanceId })
    return $r
}

function Get-WSDeviceAdvice {
    <#
    .SYNOPSIS
        O que o botao Reparar vai tentar, conforme o codigo de erro.
    #>
    param([int]$Code, [switch]$Usb)
    switch ($Code) {
        22 { return "O reparo reativa o dispositivo." }
        28 { return "O reparo procura o driver no Windows e no catálogo do fabricante e instala." }
        14 { return "Reinicie o computador para o dispositivo voltar a funcionar." }
        29 { return "Está desligado na BIOS/UEFI. Entre na configuração da placa-mãe e ative o recurso." }
        12 { return "O reparo reinstala o dispositivo para o Windows redistribuir os recursos." }
        { $_ -in 48, 52 } { return "O reparo procura uma versão compatível e assinada do driver e instala." }
        default {
            if ($Usb) { return "O reparo desliga a economia de energia do USB, reinicia o aparelho, reinstala o driver e, se preciso, baixa um driver novo. Se não resolver: troque de porta (de preferência atrás do gabinete, sem hub) e teste o cabo." }
            return "O reparo reinicia o dispositivo, reinstala o driver e, se preciso, baixa um driver novo do fabricante."
        }
    }
}

function Get-WSDeviceErrorCode {
    param([string]$InstanceId)
    $d = Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($InstanceId -replace '\\', '\\')) -ErrorAction SilentlyContinue
    if (-not $d) { return -1 }
    return [int]$d.ConfigManagerErrorCode
}

function Disable-WSUsbPowerSaving {
    <#
    .SYNOPSIS
        Desliga a suspensao seletiva do USB e o "permitir que o computador desligue
        este dispositivo" no aparelho e nos hubs USB.
    #>
    param([string]$InstanceId)
    $ErrorActionPreference = 'Continue'
    $usbGroup = '2a737441-1930-4402-8d77-b2bebba308a3'; $suspend = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    & powercfg.exe /setacvalueindex SCHEME_CURRENT $usbGroup $suspend 0 2>&1 | Out-Null
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT $usbGroup $suspend 0 2>&1 | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
    $n = 0
    foreach ($p in (Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable -ErrorAction SilentlyContinue)) {
        $iid = ($p.InstanceName -replace '_\d+$', '')
        if ($iid -like 'USB\*' -or ($InstanceId -and $iid -eq $InstanceId)) {
            if ($p.Enable) { try { Set-CimInstance -InputObject $p -Property @{ Enable = $false } -ErrorAction Stop; $n++ } catch { } }
        }
    }
    Write-WSLog "Economia de energia do USB desligada ($n dispositivo(s) USB não serão mais desligados pelo Windows)." -Level OK
}

function Restart-WSDevice {
    param([string]$InstanceId)
    $ErrorActionPreference = 'Continue'
    $out = & pnputil.exe /restart-device "$InstanceId" 2>&1
    if ($LASTEXITCODE -eq 0) { return }
    # Windows sem /restart-device: desativa e ativa
    Disable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction SilentlyContinue
}

function Repair-WSDevice {
    <#
    .SYNOPSIS
        Tenta consertar um dispositivo com erro, do passo mais leve ao mais forte,
        conferindo depois de cada passo se o erro sumiu.
    #>
    param([Parameter(Mandatory)][string]$InstanceId, [string[]]$HardwareIds, [string]$Name)
    $ErrorActionPreference = 'Continue'
    $steps = New-Object System.Collections.Generic.List[string]
    $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
    $label = if ($Name) { $Name } else { $InstanceId }
    Write-WSLog "Reparando $label (código $code)"
    $ok = { param($c) $c -eq 0 -or $c -eq -1 }
    $isUsb = $InstanceId -match '^(USB|HID|USBSTOR)\\'

    if ($code -eq 14) { $sync.RestartNeeded = $true; $steps.Add("O Windows pede para reiniciar o computador."); }
    if ($code -eq 29) { $steps.Add("O dispositivo está desligado na BIOS/UEFI. Ative-o na configuração da placa-mãe.") }
    if ($code -in 14, 29) { return [pscustomobject]@{ Fixed = $false; Code = $code; Steps = [string[]]$steps } }

    if ($code -eq 28) {
        $dev = Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($InstanceId -replace '\\', '\\')) -ErrorAction SilentlyContinue
        $classGuid = if ($dev) { [string]$dev.ClassGuid } else { '' }
        $ids = if ($HardwareIds) { $HardwareIds } elseif ($dev) { [string[]]@($dev.HardwareID) } else { @() }
        $block = Get-WSDeviceInstallBlock -InstanceId $InstanceId -HardwareIds $ids -ClassGuid $classGuid
        if ($block.Blocked) {
            Set-WSStatus -Text "Liberando a política de instalação" -Percent 15
            $bak = Clear-WSDeviceInstallBlock -Block $block -InstanceId $InstanceId -HardwareIds $ids -ClassGuid $classGuid
            $steps.Add("Política que proibia a instalação liberada (" + ($block.Reasons -join '; ') + "). Cópia da política original: $bak")
            & pnputil.exe /scan-devices 2>&1 | Out-Null
            Start-Sleep -Seconds 5
            $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        } elseif ((Get-WSSetupApiInfo -InstanceId $InstanceId).PolicyBlocked) {
            $steps.Add("O Windows barrou a instalação por política, mas não há restrição local neste PC. Se o PC é de empresa, a regra vem do domínio/Intune; senão, veja em gpedit.msc > Configuração do Computador > Modelos Administrativos > Sistema > Instalação de Dispositivo > Restrições.")
        }
    }

    if ($code -eq 22) {
        Set-WSStatus -Text "Reativando $label" -Percent 20
        Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        $steps.Add("Dispositivo reativado.")
    }
    if (-not (& $ok $code) -and $isUsb) {
        Set-WSStatus -Text "Desligando a economia de energia do USB" -Percent 25
        Disable-WSUsbPowerSaving -InstanceId $InstanceId
        $steps.Add("Economia de energia do USB desligada.")
    }
    if (-not (& $ok $code) -and $code -ne 28) {
        Set-WSStatus -Text "Reiniciando $label" -Percent 40
        Restart-WSDevice -InstanceId $InstanceId
        Start-Sleep -Seconds 3
        $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        $steps.Add("Dispositivo reiniciado.")
    }
    if (-not (& $ok $code)) {
        Set-WSStatus -Text "Reinstalando $label" -Percent 55
        & pnputil.exe /remove-device "$InstanceId" 2>&1 | Out-Null
        Start-Sleep -Seconds 2
        & pnputil.exe /scan-devices 2>&1 | Out-Null
        Start-Sleep -Seconds 5
        $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        $steps.Add("Dispositivo removido e detectado de novo (driver reinstalado).")
    }
    if (-not (& $ok $code) -and $HardwareIds) {
        Set-WSStatus -Text "Procurando driver do fabricante" -Percent 70
        $drv = Find-WSCatalogDriver -HardwareIds $HardwareIds
        if ($drv) {
            $r = Install-WSCatalogDriver -Driver $drv
            if ($r.Installed) {
                $steps.Add("Driver do fabricante instalado: $($drv.Title).")
                Start-Sleep -Seconds 3
                $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
            } else { $steps.Add("O driver $($drv.Title) foi baixado, mas o Windows não o aceitou para este aparelho.") }
        } else { $steps.Add("Nenhum driver deste aparelho no catálogo do fabricante.") }
    }
    $fixed = & $ok $code
    if ($fixed) { Write-WSLog "$label voltou a funcionar." -Level OK }
    else {
        if ($isUsb) { $steps.Add("Ainda com erro (código $code). Troque de porta USB (prefira as de trás do gabinete, sem hub), teste outro cabo e reinicie o computador. Se o erro seguir em outro PC, o aparelho está com defeito.") }
        else { $steps.Add("Ainda com erro (código $code). Reinicie o computador e tente de novo; se continuar, atualize a BIOS e o chipset pelo site do fabricante.") }
        Write-WSLog "$label continua com erro (código $code)." -Level WARN
    }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Fixed = [bool]$fixed; Code = $code; Steps = [string[]]$steps }
}

# ---------------------------------------------------------------------------
#  Drivers direto do fabricante: Catalogo do Microsoft Update e NVIDIA
# ---------------------------------------------------------------------------

function Get-WSCatalogQueries {
    <#
    .SYNOPSIS
        Transforma IDs de hardware em buscas para o catalogo, da mais especifica a mais geral.
    #>
    param([string[]]$HardwareIds)
    $q = New-Object System.Collections.Generic.List[string]
    foreach ($h in $HardwareIds) {
        if (-not $h) { continue }
        $h = $h.ToUpper()
        if ($h -match 'VID_([0-9A-F]{4})&PID_([0-9A-F]{4})') { $c = "VID_$($Matches[1])&PID_$($Matches[2])" }
        elseif ($h -match '(VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}&SUBSYS_[0-9A-F]{8})') { $c = $Matches[1] }
        elseif ($h -match '(VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4})') { $c = $Matches[1] }
        elseif ($h -match '^ACPI\\(?:VEN_)?([A-Z0-9]{3,4})&?(?:DEV_)?([0-9A-F]{4})') { $c = "ACPI\$($Matches[1])$($Matches[2])" }
        else { $c = $h -replace '&REV_[0-9A-F]+', '' }
        if (-not $q.Contains($c)) { $q.Add($c) }
        if ($q.Count -ge 3) { break }
    }
    return [string[]]$q
}

function Search-WSCatalog {
    <#
    .SYNOPSIS
        Busca no Catalogo do Microsoft Update (onde os fabricantes publicam os drivers).
    #>
    param([string]$Query)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $url = 'https://www.catalog.update.microsoft.com/Search.aspx?q=' + [uri]::EscapeDataString($Query)
    $html = (Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) WINSPEED' -TimeoutSec 40 -ErrorAction Stop).Content
    $rows = [regex]::Matches($html, '<tr id="([0-9a-f-]{36})_R\d+"[^>]*>(.*?)</tr>', 'Singleline')
    foreach ($m in $rows) {
        $cells = [regex]::Matches($m.Groups[2].Value, '<td[^>]*>(.*?)</td>', 'Singleline') | ForEach-Object { ([regex]::Replace(([regex]::Replace($_.Groups[1].Value, '<[^>]+>', ' ')), '\s+', ' ')).Trim() }
        $cells = @($cells)
        if ($cells.Count -lt 7) { continue }
        $ver = $null; try { $ver = [version]$cells[5] } catch { }
        $date = $null; try { $date = [datetime]::ParseExact($cells[4], 'M/d/yyyy', [Globalization.CultureInfo]::InvariantCulture) } catch { }
        $o = New-Object PSObject
        $o | Add-Member -NotePropertyName Id -NotePropertyValue $m.Groups[1].Value
        $o | Add-Member -NotePropertyName Title -NotePropertyValue ([System.Net.WebUtility]::HtmlDecode($cells[1]))
        $o | Add-Member -NotePropertyName Products -NotePropertyValue ([System.Net.WebUtility]::HtmlDecode($cells[2]))
        $o | Add-Member -NotePropertyName Classification -NotePropertyValue $cells[3]
        $o | Add-Member -NotePropertyName Date -NotePropertyValue $date
        $o | Add-Member -NotePropertyName Version -NotePropertyValue $ver
        $o | Add-Member -NotePropertyName Size -NotePropertyValue (($cells[6] -split ' ')[0..1] -join ' ')
        $o
    }
}

function Find-WSCatalogDriver {
    <#
    .SYNOPSIS
        Encontra o driver mais novo para Windows 10/11 (x64) que serve nos IDs de hardware informados.
        Com -NewerThan, so devolve se for mais novo que a versao instalada.
    #>
    param([string[]]$HardwareIds, [string]$NewerThan)
    $ErrorActionPreference = 'Continue'
    $installed = $null; if ($NewerThan) { try { $installed = [version]$NewerThan } catch { } }
    foreach ($q in (Get-WSCatalogQueries -HardwareIds $HardwareIds)) {
        try { $found = @(Search-WSCatalog -Query $q) } catch { Write-WSLog "Catálogo do Microsoft Update indisponível: $($_.Exception.Message)" -Level WARN; return $null }
        $ok = @($found | Where-Object {
                $_.Version -and $_.Classification -like 'Drivers*' -and $_.Products -match 'Windows 1[01]' -and
                $_.Title -notmatch 'ARM64' -and $_.Products -notmatch 'ARM64'
            } | Sort-Object Version, Date -Descending)
        if ($ok.Count -eq 0) { continue }
        $best = $ok[0]
        if ($installed -and $best.Version -le $installed) { return $null }
        return $best
    }
    return $null
}

function Get-WSCatalogDownloadUrl {
    param([string]$Id)
    $body = 'updateIDs=' + [uri]::EscapeDataString('[{"size":0,"languages":"","uidInfo":"' + $Id + '","updateID":"' + $Id + '"}]')
    $html = (Invoke-WebRequest -Uri 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) WINSPEED' -TimeoutSec 40 -ErrorAction Stop).Content
    $m = [regex]::Matches($html, "files\[\d+\]\.url = '([^']+)'")
    return @($m | ForEach-Object { $_.Groups[1].Value })
}

function Save-WSDownload {
    <#
    .SYNOPSIS
        Baixa um arquivo (BITS, com WebClient como alternativa).
    #>
    param([string]$Url, [string]$Path)
    New-Item -Path (Split-Path $Path) -ItemType Directory -Force | Out-Null
    try { Start-BitsTransfer -Source $Url -Destination $Path -ErrorAction Stop }
    catch {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        (New-Object System.Net.WebClient).DownloadFile($Url, $Path)
    }
    if (-not (Test-Path $Path)) { throw "Download falhou: $Url" }
}

function Install-WSCatalogDriver {
    <#
    .SYNOPSIS
        Baixa o pacote do catalogo, extrai e instala com o pnputil. O Windows so troca
        o driver se o novo servir no aparelho e for melhor que o atual.
    #>
    param([Parameter(Mandatory)]$Driver)
    $ErrorActionPreference = 'Continue'
    $dir = Join-Path $sync.dir "drivers\$($Driver.Id)"
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item $dir -ItemType Directory -Force | Out-Null
    Write-WSLog "Baixando do fabricante: $($Driver.Title) ($($Driver.Size))"
    $urls = @(Get-WSCatalogDownloadUrl -Id $Driver.Id)
    if ($urls.Count -eq 0) { Write-WSLog "O catálogo não devolveu o link de download." -Level WARN; return [pscustomobject]@{ Installed = $false } }
    $i = 0
    foreach ($u in $urls) {
        $i++
        $file = Join-Path $dir ("pacote$i" + [IO.Path]::GetExtension(([uri]$u).AbsolutePath))
        Save-WSDownload -Url $u -Path $file
        $x = Join-Path $dir "x$i"
        New-Item $x -ItemType Directory -Force | Out-Null
        & expand.exe -F:* "$file" "$x" 2>&1 | Out-Null
        # Alguns pacotes trazem outro .cab dentro
        foreach ($inner in (Get-ChildItem $x -Filter *.cab -Recurse -ErrorAction SilentlyContinue)) { & expand.exe -F:* "$($inner.FullName)" "$($inner.DirectoryName)" 2>&1 | Out-Null }
    }
    if (-not (Get-ChildItem $dir -Filter *.inf -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) {
        Write-WSLog "O pacote baixado não tem drivers (.inf)." -Level WARN
        return [pscustomobject]@{ Installed = $false }
    }
    $out = & pnputil.exe /add-driver "$dir\*.inf" /subdirs /install 2>&1
    $code = $LASTEXITCODE
    foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
    # 0 = ok; 3010 = ok, reiniciar; 259 = nada a fazer (driver atual ja e melhor)
    if ($code -eq 3010) { $sync.RestartNeeded = $true }
    $installed = $code -in 0, 3010
    if ($installed) { Write-WSLog "Driver instalado: $($Driver.Title)" -Level OK } else { Write-WSLog "O Windows não trocou o driver (código $code)." -Level WARN }
    return [pscustomobject]@{ Installed = $installed; ExitCode = $code }
}

function ConvertTo-WSNvidiaVersion {
    # 32.0.15.6094 -> 560.94
    param([string]$DriverVersion)
    $d = ($DriverVersion -replace '\D', '')
    if ($d.Length -lt 5) { return $null }
    $d = $d.Substring($d.Length - 5)
    return "{0}.{1}" -f $d.Substring(0, 3), $d.Substring(3)
}

function Find-WSNvidiaDriver {
    <#
    .SYNOPSIS
        Consulta o site da NVIDIA pelo driver Game Ready mais novo da placa instalada.
    #>
    param([string]$GpuName)
    $ErrorActionPreference = 'Continue'
    $gpu = if ($GpuName) { [pscustomobject]@{ Name = $GpuName; DriverVersion = '' } } else { Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1 }
    if (-not $gpu) { return $null }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $name = ($gpu.Name -replace '^NVIDIA\s+', '').Trim()
    $xml = [xml](Invoke-WebRequest -Uri 'https://www.nvidia.com/Download/API/lookupValueSearch.aspx?TypeID=3' -UseBasicParsing -TimeoutSec 40 -ErrorAction Stop).Content
    $entry = $xml.LookupValueSearch.LookupValues.LookupValue | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $entry) { $entry = $xml.LookupValueSearch.LookupValues.LookupValue | Where-Object { $name -like "$($_.Name)*" } | Sort-Object { $_.Name.Length } -Descending | Select-Object -First 1 }
    if (-not $entry) { Write-WSLog "Placa $name não encontrada na lista da NVIDIA." -Level WARN; return $null }
    $api = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=$($entry.ParentID)&pfid=$($entry.Value)&osID=57&languageCode=1033&isWHQL=1&dch=1&sort1=0&numberOfResults=1"
    $json = (Invoke-WebRequest -Uri $api -UseBasicParsing -TimeoutSec 40 -ErrorAction Stop).Content | ConvertFrom-Json
    $info = @($json.IDS)[0].downloadInfo
    if (-not $info -or -not $info.DownloadURL) { return $null }
    $current = ConvertTo-WSNvidiaVersion -DriverVersion $gpu.DriverVersion
    $newer = $true
    if ($current) { try { $newer = ([version]$info.Version -gt [version]$current) } catch { } }
    $o = New-Object PSObject
    $o | Add-Member -NotePropertyName Gpu -NotePropertyValue $gpu.Name
    $o | Add-Member -NotePropertyName Version -NotePropertyValue ([string]$info.Version)
    $o | Add-Member -NotePropertyName Installed -NotePropertyValue $current
    $o | Add-Member -NotePropertyName Newer -NotePropertyValue $newer
    $o | Add-Member -NotePropertyName Url -NotePropertyValue ([string]$info.DownloadURL)
    $o | Add-Member -NotePropertyName Size -NotePropertyValue ([string]$info.DownloadURLFileSize)
    return $o
}

function Install-WSNvidiaDriver {
    <#
    .SYNOPSIS
        Baixa o instalador oficial da NVIDIA e instala em modo silencioso (sem reiniciar).
    #>
    param([Parameter(Mandatory)]$Driver)
    $ErrorActionPreference = 'Continue'
    if ($Driver.Url -notmatch '^https://[a-z0-9.-]+\.nvidia\.com/') { throw "Link de download inesperado: $($Driver.Url)" }
    $file = Join-Path $sync.dir "drivers\nvidia-$($Driver.Version).exe"
    if (-not (Test-Path $file)) {
        Write-WSLog "Baixando o driver NVIDIA $($Driver.Version) ($($Driver.Size)). Pode demorar..."
        Set-WSStatus -Text "Baixando o driver NVIDIA $($Driver.Version) ($($Driver.Size))" -Percent -1
        Save-WSDownload -Url $Driver.Url -Path $file
    }
    $sig = Get-AuthenticodeSignature -FilePath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'NVIDIA') {
        Remove-Item $file -Force -ErrorAction SilentlyContinue
        throw "A assinatura digital do instalador da NVIDIA não confere. Download descartado."
    }
    Set-WSStatus -Text "Instalando o driver NVIDIA $($Driver.Version) (a tela pode piscar)" -Percent -1
    Write-WSLog "Instalando o driver NVIDIA $($Driver.Version). A tela pode piscar algumas vezes."
    $p = Start-Process -FilePath $file -ArgumentList '-s', '-noreboot', '-noeula' -Wait -PassThru
    $ok = $p.ExitCode -in 0, 1
    $sync.RestartNeeded = $true
    if ($ok) { Write-WSLog "Driver NVIDIA $($Driver.Version) instalado." -Level OK } else { Write-WSLog "O instalador da NVIDIA terminou com código $($p.ExitCode)." -Level WARN }
    return [pscustomobject]@{ Installed = $ok; ExitCode = $p.ExitCode }
}

function Update-WSDriverFromVendor {
    <#
    .SYNOPSIS
        Atualiza um driver direto da fonte do fabricante: NVIDIA pelo site da NVIDIA,
        os demais pelo Catalogo do Microsoft Update. Devolve Status updated/current/notfound/failed.
    #>
    param([Parameter(Mandatory)]$Driver)
    $ErrorActionPreference = 'Continue'
    $r = New-Object PSObject
    $r | Add-Member -NotePropertyName Name -NotePropertyValue $Driver.Name
    $r | Add-Member -NotePropertyName Status -NotePropertyValue 'notfound'
    $r | Add-Member -NotePropertyName Version -NotePropertyValue $null
    $r | Add-Member -NotePropertyName Source -NotePropertyValue $null
    try {
        if ($Driver.Class -eq 'DISPLAY' -and "$($Driver.Provider) $($Driver.Name)" -match 'NVIDIA') {
            $nv = Find-WSNvidiaDriver -GpuName $Driver.Name
            if ($nv) {
                $nv.Installed = ConvertTo-WSNvidiaVersion -DriverVersion $Driver.Version
                try { $nv.Newer = ([version]$nv.Version -gt [version]$nv.Installed) } catch { }
                $r.Source = 'NVIDIA'; $r.Version = $nv.Version
                if (-not $nv.Newer) { $r.Status = 'current'; return $r }
                $i = Install-WSNvidiaDriver -Driver $nv
                $r.Status = if ($i.Installed) { 'updated' } else { 'failed' }
                return $r
            }
        }
        $ids = @($Driver.HardwareId) | Where-Object { $_ }
        if (-not $ids) { return $r }
        $any = Find-WSCatalogDriver -HardwareIds $ids
        if (-not $any) { return $r }
        $r.Source = "Catálogo do Microsoft Update"
        $r.Version = [string]$any.Version
        $cur = $null; try { $cur = [version]$Driver.Version } catch { }
        if ($cur -and $any.Version -le $cur) { $r.Status = 'current'; return $r }
        $i = Install-WSCatalogDriver -Driver $any
        # Confere no aparelho: o Windows so troca se o driver novo for o mais adequado
        $now = if ($Driver.DeviceId) { Get-WSDeviceDriverVersion -DeviceId $Driver.DeviceId } else { $null }
        if ($now -and $cur) {
            $r.Status = if ([version]$now -gt $cur) { 'updated' } else { 'kept' }
            if ($r.Status -eq 'kept') { Write-WSLog "$($Driver.Name): o Windows manteve a versão $($Driver.Version), que é a mais adequada para este aparelho." }
        } else {
            $r.Status = if ($i.Installed) { 'updated' } else { 'failed' }
        }
    } catch {
        Write-WSLog "Falha ao atualizar $($Driver.Name): $($_.Exception.Message)" -Level WARN
        $r.Status = 'failed'
    }
    return $r
}

function Get-WSDeviceDriverVersion {
    param([string]$DeviceId)
    $d = Get-CimInstance Win32_PnPSignedDriver -Filter ("DeviceID='{0}'" -f ($DeviceId -replace '\\', '\\')) -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($d) { return [string]$d.DriverVersion }
    return $null
}

function Update-WSAllVendorDrivers {
    <#
    .SYNOPSIS
        Confere todos os drivers de fabricantes e instala as versoes mais novas.
    #>
    $list = @(Get-WSInstalledDrivers | Where-Object { $_.HardwareId })
    $results = @()
    $i = 0
    foreach ($d in $list) {
        $i++
        Set-WSStatus -Text "Conferindo no fabricante: $($d.Name) ($i de $($list.Count))" -Percent ([int]($i / [Math]::Max(1, $list.Count) * 100))
        $results += Update-WSDriverFromVendor -Driver $d
    }
    return $results
}

function Get-WSInstalledDrivers {
    <#
    .SYNOPSIS
        Drivers de fabricantes (exceto os genericos da Microsoft), com versao e data.
    #>
    $now = Get-Date
    Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop |
        Where-Object { $_.DeviceName -and $_.DriverProviderName -and $_.DriverProviderName -notmatch '^(Microsoft|Generic|\(Standard)' } |
        Sort-Object DeviceClass, DeviceName -Unique |
        ForEach-Object {
            $date = $_.DriverDate
            $age = if ($date) { [Math]::Round((($now - $date).TotalDays / 365), 1) } else { $null }
            [pscustomobject]@{
                Name     = [string]$_.DeviceName
                Class    = [string]$_.DeviceClass
                Provider = [string]$_.DriverProviderName
                Version  = [string]$_.DriverVersion
                Date     = if ($date) { $date.ToString('dd/MM/yyyy') } else { '' }
                Years    = $age
                Inf      = [string]$_.InfName
                HardwareId = [string]$_.HardWareID
                DeviceId = [string]$_.DeviceID
            }
        }
}

function Find-WSDriverUpdates {
    <#
    .SYNOPSIS
        Procura drivers novos no Windows Update (mesma fonte de "Atualizações opcionais").
    #>
    Write-WSLog "Procurando drivers no Windows Update. Isso pode levar alguns minutos..."
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    $searcher.ServerSelection = 2   # Windows Update (ignora WSUS)
    $result = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
    $list = foreach ($u in $result.Updates) {
        $date = try { ([datetime]$u.DriverVerDate).ToString('dd/MM/yyyy') } catch { '' }
        [pscustomobject]@{
            Id           = [string]$u.Identity.UpdateID
            Title        = [string]$u.Title
            Class        = [string]$u.DriverClass
            Manufacturer = [string]$u.DriverManufacturer
            Model        = [string]$u.DriverModel
            Date         = $date
            SizeMB       = [Math]::Round($u.MaxDownloadSize / 1MB, 1)
        }
    }
    Write-WSLog ("Drivers disponíveis no Windows Update: {0}" -f @($list).Count) -Level OK
    return $list
}

function Install-WSDriverUpdates {
    <#
    .SYNOPSIS
        Baixa e instala as atualizacoes de driver escolhidas (pelo UpdateID).
    #>
    param([string[]]$Ids)
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    $searcher.ServerSelection = 2
    Set-WSStatus -Text "Localizando os drivers escolhidos" -Percent 5
    $result = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $result.Updates) {
        if ($Ids -contains [string]$u.Identity.UpdateID) {
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$coll.Add($u)
        }
    }
    if ($coll.Count -eq 0) { Write-WSLog "Nenhum dos drivers escolhidos está mais disponível." -Level WARN; return }
    Set-WSStatus -Text "Baixando $($coll.Count) driver(s)" -Percent 20
    $dl = $session.CreateUpdateDownloader()
    $dl.Updates = $coll
    [void]$dl.Download()
    Set-WSStatus -Text "Instalando $($coll.Count) driver(s)" -Percent 60
    $installer = $session.CreateUpdateInstaller()
    $installer.Updates = $coll
    $res = $installer.Install()
    $ok = 0
    for ($i = 0; $i -lt $coll.Count; $i++) {
        $code = $res.GetUpdateResult($i).ResultCode
        $title = $coll.Item($i).Title
        if ($code -in 2, 3) { $ok++; Write-WSLog "Instalado: $title" -Level OK }
        else { Write-WSLog "Falhou (código $code): $title" -Level WARN }
    }
    if ($res.RebootRequired) { $sync.RestartNeeded = $true; Write-WSLog "Reinicie o computador para concluir a instalação dos drivers." -Level WARN }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Installed = $ok; Total = $coll.Count; Reboot = [bool]$res.RebootRequired }
}

function Backup-WSDrivers {
    <#
    .SYNOPSIS
        Exporta todos os drivers de terceiros para uma pasta (pnputil /export-driver).
    #>
    param([Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Continue'
    New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    Write-WSLog "Exportando drivers para $Destination"
    $out = & pnputil.exe /export-driver * "$Destination" 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        Write-WSLog "pnputil não conseguiu exportar ($code). Tentando pelo DISM..." -Level WARN
        Export-WindowsDriver -Online -Destination $Destination -ErrorAction Stop | Out-Null
    }
    $count = @(Get-ChildItem $Destination -Filter *.inf -Recurse -ErrorAction SilentlyContinue).Count
    Write-WSLog "Backup concluído: $count drivers salvos em $Destination" -Level OK
    return [pscustomobject]@{ Path = $Destination; Count = $count }
}

function Restore-WSDrivers {
    <#
    .SYNOPSIS
        Instala todos os drivers (.inf) de uma pasta de backup.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $ErrorActionPreference = 'Continue'
    if (-not (Get-ChildItem $Path -Filter *.inf -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) {
        throw "Nenhum arquivo .inf encontrado em $Path"
    }
    Write-WSLog "Instalando drivers de $Path"
    $out = & pnputil.exe /add-driver "$Path\*.inf" /subdirs /install 2>&1
    foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
    $sync.RestartNeeded = $true
    Write-WSLog "Restauração dos drivers concluída. Reinicie o computador." -Level OK
}

function Update-WSDeviceScan {
    <#
    .SYNOPSIS
        Procura alteracoes de hardware (como "Verificar se há alterações de hardware").
    #>
    $ErrorActionPreference = 'Continue'
    & pnputil.exe /scan-devices 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        # Windows mais antigos nao tem /scan-devices
        Write-WSLog "Esta versão do Windows não permite verificar o hardware por comando. Use o Gerenciador de Dispositivos (Ação > Verificar se há alterações de hardware)." -Level WARN
        return
    }
    Write-WSLog "Verificação de hardware concluída." -Level OK
}

# ---------------------------------------------------------------------------
#  Instalacao proibida pela politica do sistema (codigo 28)
# ---------------------------------------------------------------------------

# Funcao (e nao variavel): as tarefas em segundo plano so enxergam funcoes
function Get-WSDeviceRestrictionsKey { 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions' }

function Get-WSPolicyList {
    param([string]$Name)
    $k = Join-Path (Get-WSDeviceRestrictionsKey) $Name
    if (-not (Test-Path $k)) { return @() }
    $p = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
    return @($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object { [string]$_.Value } | Where-Object { $_ })
}

function Get-WSDeviceInstallBlock {
    <#
    .SYNOPSIS
        Diz se as politicas de "Restricoes de instalacao de dispositivo" impedem este aparelho
        e por que (DenyAll, DenyUnspecified, lista de IDs, classe ou instancia).
    #>
    param([string]$InstanceId, [string[]]$HardwareIds, [string]$ClassGuid)
    $reasons = New-Object System.Collections.Generic.List[string]
    $fixes = New-Object System.Collections.Generic.List[string]
    if (Test-Path (Get-WSDeviceRestrictionsKey)) {
        $r = Get-ItemProperty -Path (Get-WSDeviceRestrictionsKey) -ErrorAction SilentlyContinue
        $ids = @($HardwareIds | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() })
        $match = { param($list) @($list | Where-Object { $ids -contains $_.ToUpperInvariant() -or ($InstanceId -and $_ -ieq $InstanceId) -or ($ClassGuid -and $_ -ieq $ClassGuid) }) }
        if ($r.DenyAll -eq 1) { $reasons.Add("a política 'Impedir a instalação de todos os dispositivos' está ligada"); $fixes.Add('DenyAll') }
        if ($r.DenyUnspecified -eq 1) {
            $allowed = @(& $match (Get-WSPolicyList 'AllowDeviceIDs')) + @(& $match (Get-WSPolicyList 'AllowDeviceClasses')) + @(& $match (Get-WSPolicyList 'AllowInstanceIDs'))
            if ($allowed.Count -eq 0) { $reasons.Add("a política 'Impedir dispositivos não descritos por outras configurações' está ligada"); $fixes.Add('DenyUnspecified') }
        }
        foreach ($pair in @(@('DenyDeviceIDs', "o ID do aparelho está na lista de bloqueio"), @('DenyDeviceClasses', "a classe do aparelho está na lista de bloqueio"), @('DenyInstanceIDs', "este aparelho está na lista de bloqueio"))) {
            if ($r.($pair[0]) -eq 1) {
                $hit = @(& $match (Get-WSPolicyList $pair[0]))
                if ($hit.Count) { $reasons.Add("$($pair[1]) ($($hit -join ', '))"); $fixes.Add($pair[0]) }
            }
        }
    }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Blocked ($reasons.Count -gt 0)
    $o | Add-Member NoteProperty Reasons ([string[]]$reasons)
    $o | Add-Member NoteProperty Fixes ([string[]]$fixes)
    return $o
}

function Get-WSSetupApiInfo {
    <#
    .SYNOPSIS
        Le o setupapi.dev.log: qual driver o Windows escolheu para o aparelho e se a
        ultima tentativa foi barrada por politica.
    #>
    param([Parameter(Mandatory)][string]$InstanceId)
    $log = Join-Path $env:windir 'INF\setupapi.dev.log'
    $o = New-Object PSObject
    $o | Add-Member NoteProperty DriverName $null
    $o | Add-Member NoteProperty Inf $null
    $o | Add-Member NoteProperty PolicyBlocked $false
    if (-not (Test-Path $log)) { return $o }
    try { $text = [IO.File]::ReadAllText($log) } catch { return $o }
    $idx = $text.LastIndexOf($InstanceId, [StringComparison]::OrdinalIgnoreCase)
    if ($idx -lt 0) { return $o }
    $start = $text.LastIndexOf('>>>  [', $idx)
    if ($start -lt 0) { $start = $idx }
    $end = $text.IndexOf('<<<  [Exit status', $idx)
    if ($end -lt 0) { $end = [Math]::Min($text.Length, $idx + 20000) }
    $section = $text.Substring($start, $end - $start)
    $m = [regex]::Matches($section, 'Description\s*-\s*\[([^\]]+)\]')
    if ($m.Count) { $o.DriverName = $m[$m.Count - 1].Groups[1].Value.Trim() }
    $m = [regex]::Matches($section, '(?i)\b(\w+\.inf)\b')
    if ($m.Count) { $o.Inf = $m[$m.Count - 1].Groups[1].Value }
    $o.PolicyBlocked = [bool]($section -match '(?i)(polic|0xe0000248|forbidden|prohibited)')
    return $o
}

function Clear-WSDeviceInstallBlock {
    <#
    .SYNOPSIS
        Faz backup da politica (.reg) e libera so o que impede este aparelho.
    #>
    param([Parameter(Mandatory)]$Block, [string]$InstanceId, [string[]]$HardwareIds, [string]$ClassGuid)
    $ErrorActionPreference = 'Continue'
    New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
    $bak = Join-Path $sync.dir ("politica-dispositivos-{0}.reg" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    & reg.exe export 'HKLM\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions' "$bak" /y 2>&1 | Out-Null
    $ids = @($HardwareIds | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() })
    foreach ($f in $Block.Fixes) {
        if ($f -in 'DenyAll', 'DenyUnspecified') {
            Set-ItemProperty -Path (Get-WSDeviceRestrictionsKey) -Name $f -Value 0 -Type DWord
            Write-WSLog "Política $f desligada (backup em $bak)." -Level OK
            continue
        }
        $k = Join-Path (Get-WSDeviceRestrictionsKey) $f
        $p = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
        foreach ($prop in @($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' })) {
            $v = [string]$prop.Value
            if ($ids -contains $v.ToUpperInvariant() -or ($InstanceId -and $v -ieq $InstanceId) -or ($ClassGuid -and $v -ieq $ClassGuid)) {
                Remove-ItemProperty -Path $k -Name $prop.Name -ErrorAction SilentlyContinue
                Write-WSLog "Removido da lista de bloqueio ${f}: $v (backup em $bak)" -Level OK
            }
        }
    }
    return $bak
}

# ---------------------------------------------------------------------------
#  BIOS: versao atual, atualizacao e backup completo
# ---------------------------------------------------------------------------

function Get-WSBiosInfo {
    $bios = Get-CimInstance Win32_BIOS
    $bb = Get-CimInstance Win32_BaseBoard
    $cs = Get-CimInstance Win32_ComputerSystem
    $date = if ($bios.ReleaseDate) { [datetime]$bios.ReleaseDate } else { $null }
    $oem = ([string]$cs.Manufacturer).Trim()
    $boardMaker = ([string]$bb.Manufacturer).Trim()
    # Em PCs montados o que importa e a placa-mae; em notebooks e PCs de marca, o modelo do computador
    $generic = $oem -match 'System manufacturer|To be filled|Default string|O\.E\.M|^$' -or $oem -eq $boardMaker
    $vendor = if ($generic) { $boardMaker } else { $oem }
    $model = if ($generic) { ([string]$bb.Product).Trim() } else { ([string]$cs.Model).Trim() }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Vendor $vendor
    $o | Add-Member NoteProperty Model $model
    $o | Add-Member NoteProperty Board ("$boardMaker $($bb.Product)".Trim())
    $o | Add-Member NoteProperty Version ([string]$bios.SMBIOSBIOSVersion).Trim()
    $o | Add-Member NoteProperty BiosVendor ([string]$bios.Manufacturer).Trim()
    $o | Add-Member NoteProperty Date $(if ($date) { $date.ToString('dd/MM/yyyy') } else { '' })
    $o | Add-Member NoteProperty AgeYears $(if ($date) { [Math]::Round(((Get-Date) - $date).TotalDays / 365, 1) } else { $null })
    $o | Add-Member NoteProperty Serial ([string]$bios.SerialNumber).Trim()
    $o | Add-Member NoteProperty Firmware ([string]$env:firmware_type)
    return $o
}

function Get-WSBiosSupportLink {
    <#
    .SYNOPSIS
        Pagina oficial de suporte/downloads do fabricante para o modelo (ou numero de serie).
    #>
    param($Info)
    $m = [uri]::EscapeDataString($Info.Model)
    $sn = [uri]::EscapeDataString($Info.Serial)
    switch -Regex ($Info.Vendor) {
        'Gigabyte' { return @{ Url = "https://www.gigabyte.com/br/Search?kw=$m"; Tool = "Q-Flash (tecla End na inicialização) ou @BIOS" } }
        'ASUS' { return @{ Url = "https://www.asus.com/br/support/searchresult/?searchType=support&searchKey=$m"; Tool = "EZ Flash (na BIOS, tecla F2/Del)" } }
        'Micro-Star|MSI' { return @{ Url = "https://br.msi.com/search/$m"; Tool = "M-Flash (na BIOS, tecla Del)" } }
        'ASRock' { return @{ Url = "https://www.asrock.com/support/index.asp?cat=BIOS&search=$m"; Tool = "Instant Flash (na BIOS, tecla F2/Del)" } }
        'Dell' { return @{ Url = "https://www.dell.com/support/home/pt-br/product-support/servicetag/$sn/drivers"; Tool = "Dell Command Update ou o instalador .exe da BIOS" } }
        'Lenovo' { return @{ Url = "https://pcsupport.lenovo.com/br/pt/search?query=$sn"; Tool = "Lenovo Vantage ou o instalador da BIOS" } }
        'HP|Hewlett' { return @{ Url = "https://support.hp.com/br-pt/drivers"; Tool = "HP Support Assistant ou o instalador da BIOS" } }
        'Acer' { return @{ Url = "https://www.acer.com/br-pt/support/product-support/$sn"; Tool = "o instalador da BIOS do site da Acer" } }
        'Positivo' { return @{ Url = "https://www.meupositivo.com.br/suporte"; Tool = "o instalador do site da Positivo" } }
        'Samsung' { return @{ Url = "https://www.samsung.com/br/support/"; Tool = "Samsung Update" } }
        'Microsoft' { return @{ Url = "https://support.microsoft.com/surface"; Tool = "Windows Update" } }
        default { return @{ Url = "https://www.bing.com/search?q=" + [uri]::EscapeDataString("$($Info.Vendor) $($Info.Model) BIOS download"); Tool = "a ferramenta indicada pelo fabricante" } }
    }
}

function Find-WSBiosUpdate {
    <#
    .SYNOPSIS
        Procura BIOS/UEFI mais nova no Windows Update / Catalogo (firmware UEFI, comum em notebooks
        e PCs de marca) e devolve a pagina oficial do fabricante para conferir.
    #>
    $info = Get-WSBiosInfo
    $link = Get-WSBiosSupportLink -Info $info
    $o = New-Object PSObject
    $o | Add-Member NoteProperty BiosInfo $info
    $o | Add-Member NoteProperty SupportUrl $link.Url
    $o | Add-Member NoteProperty Tool $link.Tool
    $o | Add-Member NoteProperty CatalogDriver $null
    $o | Add-Member NoteProperty Note ''
    if ($info.Firmware -ne 'UEFI') {
        $o.Note = "Este PC inicia em modo Legacy: a BIOS só é atualizada pelo site do fabricante."
        return $o
    }
    $fw = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Firmware'" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'System Firmware|Firmware do sistema' })
    $ids = @($fw | ForEach-Object { @($_.HardwareID) } | Where-Object { $_ -match '^UEFI\\RES_' })
    if ($ids.Count) {
        try {
            $drv = Find-WSCatalogDriver -HardwareIds $ids
            if ($drv) { $o.CatalogDriver = $drv }
        } catch { }
    }
    if (-not $o.CatalogDriver) { $o.Note = "Nenhuma BIOS nova publicada no Windows Update para este modelo. Confira no site do fabricante." }
    return $o
}

function Backup-WSFullSystem {
    <#
    .SYNOPSIS
        Backup completo para reinstalar: todos os drivers, dados da BIOS e da placa,
        chave do Windows gravada na placa, configuracao de inicializacao (BCD) e lista de dispositivos.
    #>
    param([Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Continue'
    New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    Set-WSStatus -Text "Exportando drivers" -Percent 10
    $drv = Backup-WSDrivers -Destination (Join-Path $Destination 'Drivers')
    Set-WSStatus -Text "Salvando dados da BIOS" -Percent 60
    $biosDir = Join-Path $Destination 'BIOS'
    New-Item -Path $biosDir -ItemType Directory -Force | Out-Null
    $info = Get-WSBiosInfo
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("WINSPEED - dados da BIOS e da placa-mae ($((Get-Date).ToString('dd/MM/yyyy HH:mm')))")
    $lines.Add("")
    foreach ($p in $info.PSObject.Properties) { $lines.Add(("{0,-12} {1}" -f $p.Name, $p.Value)) }
    $lines.Add("")
    $lines.Add("Para restaurar as CONFIGURACOES da BIOS (nao o arquivo do chip): anote ou fotografe as telas da BIOS,")
    $lines.Add("ou use a funcao de perfis da propria BIOS (Gigabyte: Save & Exit > Save Profiles, salva em pendrive).")
    $lines.Add("O arquivo da BIOS em si e o que o fabricante publica no site; o chip nao pode ser lido com seguranca pelo Windows.")
    $key = $null
    try { $key = (Get-CimInstance SoftwareLicensingService -ErrorAction Stop).OA3xOriginalProductKey } catch { }
    if ($key) {
        $lines.Add("")
        $lines.Add("Chave do Windows gravada na placa (OEM): $key")
    }
    $lines | Set-Content -Path (Join-Path $biosDir 'bios-e-placa.txt') -Encoding UTF8
    Get-CimInstance Win32_BIOS | Format-List * | Out-String -Width 200 | Set-Content (Join-Path $biosDir 'smbios-bios.txt') -Encoding UTF8
    Get-CimInstance Win32_BaseBoard | Format-List * | Out-String -Width 200 | Set-Content (Join-Path $biosDir 'smbios-placa.txt') -Encoding UTF8
    Set-WSStatus -Text "Salvando a inicialização (BCD)" -Percent 75
    & bcdedit.exe /export (Join-Path $biosDir 'inicializacao.bcd') 2>&1 | Out-Null
    Set-WSStatus -Text "Listando dispositivos" -Percent 85
    Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Where-Object { $_.DeviceName } |
        Select-Object DeviceName, Manufacturer, DriverVersion, @{ n = 'DriverDate'; e = { if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('yyyy-MM-dd') } } }, InfName, DeviceID |
        Sort-Object DeviceName | Export-Csv (Join-Path $Destination 'dispositivos.csv') -NoTypeInformation -Encoding UTF8
    @(
        "Como restaurar depois de formatar:",
        "1. Abra o WINSPEED > Drivers > Restaurar backup e escolha a pasta Drivers.",
        "2. A chave do Windows (se houver) esta em BIOS\bios-e-placa.txt; normalmente o Windows ativa sozinho.",
        "3. inicializacao.bcd e a copia da configuracao de boot: so use com orientacao (bcdedit /import)."
    ) | Set-Content (Join-Path $Destination 'LEIA-ME.txt') -Encoding UTF8
    Write-WSLog "Backup completo salvo em $Destination ($($drv.Count) drivers, dados da BIOS, BCD e lista de dispositivos)." -Level OK
    $o = New-Object PSObject
    $o | Add-Member NoteProperty FullPath $Destination
    $o | Add-Member NoteProperty DriverCount $drv.Count
    $o | Add-Member NoteProperty HasKey ([bool]$key)
    return $o
}


# ---------------------------------------------------------------------------
#  Dispositivos ignorados (avisos inofensivos que o usuario escolheu esconder)
# ---------------------------------------------------------------------------

function Get-WSIgnoredDevicesPath { Join-Path $sync.dir 'dispositivos-ignorados.json' }

function Get-WSIgnoredDevices {
    $p = Get-WSIgnoredDevicesPath
    if (-not (Test-Path $p)) { return @() }
    try { return @(Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return @() }
}

function Add-WSIgnoredDevice {
    param([Parameter(Mandatory)][string]$InstanceId, [string]$Name)
    $ErrorActionPreference = 'Continue'
    $list = New-Object System.Collections.ArrayList
    foreach ($i in @(Get-WSIgnoredDevices)) { [void]$list.Add($i) }
    # Guarda tambem os IDs de hardware: componentes de software voltam com outro ID de instancia
    $dev = Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($InstanceId -replace '\\', '\\')) -ErrorAction SilentlyContinue
    [void]$list.Add([pscustomobject]@{ Id = $InstanceId; Name = $Name; Date = (Get-Date).ToString('dd/MM/yyyy') })
    if ($dev -and @($dev.HardwareID).Count) { [void]$list.Add([pscustomobject]@{ Id = "HW:$(@($dev.HardwareID)[0])"; Name = $Name; Date = (Get-Date).ToString('dd/MM/yyyy') }) }
    New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
    $list | ConvertTo-Json -Depth 3 | Set-Content -Path (Get-WSIgnoredDevicesPath) -Encoding UTF8
    & pnputil.exe /remove-device "$InstanceId" 2>&1 | Out-Null
    Write-WSLog "$Name ignorado e removido do Gerenciador de Dispositivos." -Level OK
}

function Clear-WSIgnoredDevices {
    Remove-Item -LiteralPath (Get-WSIgnoredDevicesPath) -Force -ErrorAction SilentlyContinue
    Write-WSLog "Dispositivos ignorados voltaram a aparecer." -Level OK
}
