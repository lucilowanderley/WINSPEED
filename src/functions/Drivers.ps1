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
    $devices = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
        Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 0, 45 }
    foreach ($d in $devices) {
        $code = [int]$d.ConfigManagerErrorCode
        $msg = if ($messages.ContainsKey($code)) { $messages[$code] } else { "Problema no dispositivo" }
        [pscustomobject]@{
            Name     = if ($d.Name) { $d.Name } else { "Dispositivo desconhecido" }
            Class    = [string]$d.PNPClass
            Code     = $code
            Message  = "$msg (código $code)"
            DeviceId = [string]$d.PNPDeviceID
            Missing  = ($code -eq 28)
        }
    }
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
