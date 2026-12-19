# ============================================================================
#  ISO personalizada: Windows mais leve, sem exigencias e com conta local
#  Etapas: montar ISO > copiar > exportar so a edicao escolhida > editar a
#  imagem offline (bloatware, registro, drivers) > autounattend.xml > ISO/USB
# ============================================================================

function Get-WSIsoInfo {
    <#
    .SYNOPSIS
        Monta a ISO e le as edicoes disponiveis em install.wim/install.esd.
    #>
    param([Parameter(Mandatory)][string]$IsoPath)
    if (-not (Test-Path -LiteralPath $IsoPath)) { throw "Arquivo não encontrado: $IsoPath" }
    $image = Get-DiskImage -ImagePath $IsoPath -ErrorAction Stop
    if (-not $image.Attached) {
        Write-WSLog "Montando $IsoPath"
        Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -ErrorAction Stop | Out-Null
    }
    $letter = $null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not $letter -and $clock.Elapsed.TotalSeconds -lt 60) {
        Start-Sleep -Milliseconds 500
        $letter = (Get-DiskImage -ImagePath $IsoPath | Get-Volume).DriveLetter
    }
    if (-not $letter) { throw "A ISO foi montada, mas o Windows não atribuiu uma letra de unidade." }
    $drive = "${letter}:"
    $wim = Join-Path $drive 'sources\install.wim'
    if (-not (Test-Path $wim)) { $wim = Join-Path $drive 'sources\install.esd' }
    if (-not (Test-Path $wim)) {
        Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
        throw "Esta ISO não parece ser de instalação do Windows (install.wim/install.esd não encontrado)."
    }
    $editions = foreach ($img in Get-WindowsImage -ImagePath $wim -ErrorAction Stop) {
        $d = Get-WindowsImage -ImagePath $wim -Index $img.ImageIndex -ErrorAction SilentlyContinue
        [pscustomobject]@{
            Index     = [int]$img.ImageIndex
            Name      = [string]$img.ImageName
            EditionId = [string]$d.EditionId
            Version   = [string]$d.Version
            Language  = [string](@($d.Languages)[0])
            Arch      = switch ([int]$d.Architecture) { 0 { 'x86' } 9 { 'x64' } 12 { 'ARM64' } default { '' } }
            SizeGB    = [Math]::Round($img.ImageSize / 1GB, 1)
        }
    }
    Write-WSLog ("ISO montada em {0}: {1} edição(ões)" -f $drive, @($editions).Count) -Level OK
    return [pscustomobject]@{
        IsoPath  = $IsoPath
        Drive    = $drive
        Wim      = $wim
        Editions = @($editions)
        Win11    = [bool](@($editions | Where-Object { $_.Name -match 'Windows 11' -or $_.Version -match '^10\.0\.2[2-9]' }).Count)
    }
}

function Dismount-WSIso {
    param([string]$IsoPath)
    if ($IsoPath) { Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null }
}

function Get-WSIsoUsbDisks {
    <#
    .SYNOPSIS
        Pendrives/discos USB que podem receber o instalador.
    #>
    Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Size -ge 7GB } | ForEach-Object {
        [pscustomobject]@{ Number = $_.Number; Name = $_.FriendlyName; SizeGB = [Math]::Round($_.Size / 1GB, 1) }
    }
}

function Find-WSOscdimg {
    $cmd = Get-Command oscdimg.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($root in @("${env:ProgramFiles(x86)}\Windows Kits", "$env:ProgramFiles\Windows Kits",
            "$env:LOCALAPPDATA\Microsoft\WinGet\Packages", "$env:ProgramFiles\WinGet\Packages")) {
        if (-not $root -or -not (Test-Path $root)) { continue }
        $found = Get-ChildItem $root -Recurse -Filter oscdimg.exe -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\(x86|arm|arm64)\\' } | Select-Object -First 1
        if (-not $found) { $found = Get-ChildItem $root -Recurse -Filter oscdimg.exe -ErrorAction SilentlyContinue | Select-Object -First 1 }
        if ($found) { return $found.FullName }
    }
    foreach ($link in @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\oscdimg.exe", "$env:ProgramFiles\WinGet\Links\oscdimg.exe")) {
        if (Test-Path -LiteralPath $link) { return $link }
    }
    return $null
}

function Get-WSOscdimg {
    $exe = Find-WSOscdimg
    if ($exe) { return $exe }
    Write-WSLog "Instalando o oscdimg (ferramenta da Microsoft que gera arquivos ISO)..."
    Set-WSStatus -Text "Instalando o oscdimg" -Percent -1
    if (Install-WSWinget) { [void](Invoke-WSWingetPackage -Action install -Id 'Microsoft.OSCDIMG') }
    $exe = Find-WSOscdimg
    if (-not $exe) { throw "Não foi possível instalar o oscdimg. Instale manualmente com: winget install -e --id Microsoft.OSCDIMG" }
    return $exe
}

function ConvertTo-WSRobocopyPath {
    # "G:\" entre aspas vira G:" para o robocopy (a barra escapa a aspa) e ele sai com codigo 16.
    param([string]$Path)
    $p = $Path.TrimEnd('\')
    if ($p -match '^[A-Za-z]:$') { $p += '\.' }
    return $p
}

function Invoke-WSRobocopy {
    param([string]$Source, [string]$Destination, [string[]]$Extra = @())
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $src = ConvertTo-WSRobocopyPath $Source
    $dst = ConvertTo-WSRobocopyPath $Destination
    $args_ = @("`"$src`"", "`"$dst`"", '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1') + $Extra
    $out = & robocopy.exe @args_ 2>&1 | Out-String
    $code = $LASTEXITCODE
    if ($code -ge 8) {
        $detail = (($out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 4) -join ' | '
        throw "Falha ao copiar $Source para $Destination (robocopy código $code). $detail"
    }
}

function Set-WSOfflineReg {
    param([string]$Key, [string]$Name, [string]$Type = 'REG_DWORD', [string]$Value)
    $out = if ($Name) { & reg.exe add $Key /v $Name /t $Type /d $Value /f 2>&1 } else { & reg.exe add $Key /ve /t $Type /d $Value /f 2>&1 }
    if ($LASTEXITCODE -ne 0) { Write-WSLog "Registro offline: falha em $Key\$Name ($out)" -Level WARN }
}

function Edit-WSOfflineRegistry {
    <#
    .SYNOPSIS
        Ajustes gravados direto no registro da imagem (valem para todos os usuarios novos).
    #>
    param([string]$MountDir, [hashtable]$Options)
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $hives = @{
        WS_SOFT = Join-Path $MountDir 'Windows\System32\config\SOFTWARE'
        WS_SYS  = Join-Path $MountDir 'Windows\System32\config\SYSTEM'
        WS_DEF  = Join-Path $MountDir 'Users\Default\NTUSER.DAT'
    }
    foreach ($h in $hives.Keys) {
        & reg.exe load "HKLM\$h" $hives[$h] 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Não foi possível abrir o registro da imagem ($h)." }
    }
    try {
        $S = 'HKLM\WS_SOFT'; $Y = 'HKLM\WS_SYS'; $D = 'HKLM\WS_DEF'
        if ($Options.Bypass) {
            Write-WSLog "Imagem: removendo exigências de TPM, Secure Boot, CPU e RAM"
            foreach ($n in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck') { Set-WSOfflineReg "$Y\Setup\LabConfig" $n REG_DWORD 1 }
            Set-WSOfflineReg "$Y\Setup\MoSetup" 'AllowUpgradesWithUnsupportedTPMOrCPU' REG_DWORD 1
            Set-WSOfflineReg "$D\Control Panel\UnsupportedHardwareNotificationCache" 'SV1' REG_DWORD 0
            Set-WSOfflineReg "$D\Control Panel\UnsupportedHardwareNotificationCache" 'SV2' REG_DWORD 0
        }
        if ($Options.LocalAccount) {
            Set-WSOfflineReg "$S\Microsoft\Windows\CurrentVersion\OOBE" 'BypassNRO' REG_DWORD 1
        }
        if ($Options.Privacy) {
            Write-WSLog "Imagem: telemetria, anúncios e sugestões desativados"
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\DataCollection" 'AllowTelemetry' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\AdvertisingInfo" 'DisabledByGroupPolicy' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\CloudContent" 'DisableWindowsConsumerFeatures' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\CloudContent" 'DisableConsumerAccountStateContent' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\System" 'EnableActivityFeed' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\Windows Chat" 'ChatIcon' REG_DWORD 3
            Set-WSOfflineReg "$S\Microsoft\Windows\CurrentVersion\Communications" 'ConfigureChatAutoInstall' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\WindowsCopilot" 'TurnOffWindowsCopilot' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\WindowsAI" 'DisableAIDataAnalysis' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Dsh" 'AllowNewsAndInterests' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\Explorer" 'DisableSearchBoxSuggestions' REG_DWORD 1
            foreach ($k in 'DevHomeUpdate', 'OutlookUpdate') {
                & reg.exe delete "$S\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\$k" /f 2>&1 | Out-Null
            }
            $cdm = "$D\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            foreach ($n in 'ContentDeliveryAllowed', 'FeatureManagementEnabled', 'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled',
                'PreInstalledAppsEverEnabled', 'SilentInstalledAppsEnabled', 'SoftLandingEnabled', 'SubscribedContentEnabled',
                'SystemPaneSuggestionsEnabled', 'SubscribedContent-310093Enabled', 'SubscribedContent-338388Enabled',
                'SubscribedContent-338389Enabled', 'SubscribedContent-338393Enabled', 'SubscribedContent-353694Enabled',
                'SubscribedContent-353696Enabled') {
                Set-WSOfflineReg $cdm $n REG_DWORD 0
            }
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" 'Enabled' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'Start_IrisRecommendations' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'TaskbarMn' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Search" 'BingSearchEnabled' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Privacy" 'TailoredExperiencesWithDiagnosticDataEnabled' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Siuf\Rules" 'NumberOfSIUFInPeriod' REG_DWORD 0
        }
        if ($Options.NoBitLocker) {
            Write-WSLog "Imagem: criptografia automática do disco (BitLocker) desativada"
            Set-WSOfflineReg "$Y\ControlSet001\Control\BitLocker" 'PreventDeviceEncryption' REG_DWORD 1
        }
        if ($Options.RemoveOneDrive) {
            Write-WSLog "Imagem: OneDrive não será instalado para novos usuários"
            & reg.exe delete "$D\Software\Microsoft\Windows\CurrentVersion\Run" /v OneDriveSetup /f 2>&1 | Out-Null
        }
        if ($Options.TaskbarLeft) {
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'TaskbarAl' REG_DWORD 0
        }
        if ($Options.ShowExtensions) {
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'HideFileExt' REG_DWORD 0
        }
        if ($Options.ClassicMenu) {
            Set-WSOfflineReg "$D\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" '' REG_SZ ''
        }
    } finally {
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        Start-Sleep -Seconds 1
        foreach ($h in $hives.Keys) {
            for ($try = 0; $try -lt 5; $try++) {
                & reg.exe unload "HKLM\$h" 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { break }
                Start-Sleep -Seconds 2
            }
        }
    }
}

function ConvertTo-WSXmlText {
    param([string]$Text)
    return [System.Security.SecurityElement]::Escape($Text)
}

function New-WSAutounattend {
    <#
    .SYNOPSIS
        Gera o autounattend.xml (respostas automaticas da instalacao).
        A escolha do disco continua manual, para ninguem apagar o disco errado.
    #>
    param([hashtable]$Options, [string]$Arch = 'amd64', [string]$Language = 'pt-BR')
    $a = if ($Arch -eq 'ARM64') { 'arm64' } elseif ($Arch -eq 'x86') { 'x86' } else { 'amd64' }
    $common = "processorArchitecture=`"$a`" publicKeyToken=`"31bf3856ad364e35`" language=`"neutral`" versionScope=`"nonSxS`" xmlns:wcm=`"http://schemas.microsoft.com/WMIConfig/2002/State`""
    $lang = if ($Language) { $Language } else { 'pt-BR' }

    $pe = New-Object System.Text.StringBuilder
    if ($Options.Brazil) {
        [void]$pe.AppendLine("    <component name=`"Microsoft-Windows-International-Core-WinPE`" $common>")
        [void]$pe.AppendLine("      <SetupUILanguage><UILanguage>$lang</UILanguage></SetupUILanguage>")
        [void]$pe.AppendLine("      <InputLocale>0416:00010416</InputLocale><SystemLocale>pt-BR</SystemLocale><UILanguage>$lang</UILanguage><UserLocale>pt-BR</UserLocale>")
        [void]$pe.AppendLine("    </component>")
    }
    [void]$pe.AppendLine("    <component name=`"Microsoft-Windows-Setup`" $common>")
    if ($Options.Bypass) {
        [void]$pe.AppendLine("      <RunSynchronous>")
        $order = 1
        foreach ($n in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck') {
            [void]$pe.AppendLine("        <RunSynchronousCommand wcm:action=`"add`"><Order>$order</Order><Path>reg.exe add HKLM\SYSTEM\Setup\LabConfig /v $n /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>")
            $order++
        }
        [void]$pe.AppendLine("      </RunSynchronous>")
    }
    [void]$pe.AppendLine("      <UserData><AcceptEula>true</AcceptEula></UserData>")
    [void]$pe.AppendLine("    </component>")

    $oobe = New-Object System.Text.StringBuilder
    if ($Options.Brazil) {
        [void]$oobe.AppendLine("    <component name=`"Microsoft-Windows-International-Core`" $common>")
        [void]$oobe.AppendLine("      <InputLocale>0416:00010416</InputLocale><SystemLocale>pt-BR</SystemLocale><UILanguage>$lang</UILanguage><UserLocale>pt-BR</UserLocale>")
        [void]$oobe.AppendLine("    </component>")
    }
    [void]$oobe.AppendLine("    <component name=`"Microsoft-Windows-Shell-Setup`" $common>")
    if ($Options.Brazil) { [void]$oobe.AppendLine("      <TimeZone>E. South America Standard Time</TimeZone>") }
    [void]$oobe.AppendLine("      <OOBE>")
    [void]$oobe.AppendLine("        <HideEULAPage>true</HideEULAPage>")
    [void]$oobe.AppendLine("        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>")
    if ($Options.LocalAccount -and $Options.UserName) { [void]$oobe.AppendLine("        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>") }
    if ($Options.Privacy) { [void]$oobe.AppendLine("        <ProtectYourPC>3</ProtectYourPC>") }
    [void]$oobe.AppendLine("      </OOBE>")
    $commands = New-Object System.Collections.Generic.List[string]
    if ($Options.LocalAccount -and $Options.UserName) {
        $user = ConvertTo-WSXmlText $Options.UserName
        $pass = ConvertTo-WSXmlText ([string]$Options.Password)
        [void]$oobe.AppendLine("      <UserAccounts><LocalAccounts><LocalAccount wcm:action=`"add`">")
        [void]$oobe.AppendLine("        <Name>$user</Name><DisplayName>$user</DisplayName><Group>Administrators</Group>")
        [void]$oobe.AppendLine("        <Password><Value>$pass</Value><PlainText>true</PlainText></Password>")
        [void]$oobe.AppendLine("      </LocalAccount></LocalAccounts></UserAccounts>")
        # Entra sozinho uma vez para concluir a configuracao
        [void]$oobe.AppendLine("      <AutoLogon><Username>$user</Username><Enabled>true</Enabled><LogonCount>1</LogonCount><Password><Value>$pass</Value><PlainText>true</PlainText></Password></AutoLogon>")
        $plainUser = ([string]$Options.UserName) -replace "'", "''"
        $commands.Add("powershell.exe -NoProfile -Command `"Set-LocalUser -Name '$plainUser' -PasswordNeverExpires `$true`"")
    }
    $commands.Add('powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\WINSPEED-PrimeiroLogon.ps1')
    [void]$oobe.AppendLine("      <FirstLogonCommands>")
    $order = 1
    foreach ($c in $commands) {
        [void]$oobe.AppendLine("        <SynchronousCommand wcm:action=`"add`"><Order>$order</Order><CommandLine>$(ConvertTo-WSXmlText $c)</CommandLine></SynchronousCommand>")
        $order++
    }
    [void]$oobe.AppendLine("      </FirstLogonCommands>")
    [void]$oobe.AppendLine("    </component>")

    $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<!-- Gerado pelo WINSPEED: https://github.com/lucilowanderley/WINSPEED -->
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="windowsPE">
$($pe.ToString().TrimEnd())
  </settings>
  <settings pass="oobeSystem">
$($oobe.ToString().TrimEnd())
  </settings>
</unattend>
"@
    [void]([xml]$xml)   # valida
    return $xml
}

function Get-WSFirstLogonScript {
    param([hashtable]$Options)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# WINSPEED - executado uma vez no primeiro login')
    $lines.Add('$ErrorActionPreference = ''SilentlyContinue''')
    $lines.Add('Start-Transcript -Path C:\Windows\Setup\Scripts\WINSPEED-PrimeiroLogon.log -Append | Out-Null')
    if ($Options.RemoveBloat -and $Options.AppxList) {
        $list = (@($Options.AppxList) | ForEach-Object { "'$_'" }) -join ','
        $lines.Add("foreach (`$p in @($list)) { Get-AppxPackage -Name `$p | Remove-AppxPackage }")
    }
    if ($Options.RemoveOneDrive) {
        $lines.Add('Stop-Process -Name OneDrive -Force; foreach ($s in "$env:SystemRoot\System32\OneDriveSetup.exe","$env:SystemRoot\SysWOW64\OneDriveSetup.exe") { if (Test-Path $s) { Start-Process $s -ArgumentList ''/uninstall'' -Wait } }')
    }
    if ($Options.Privacy) {
        $lines.Add('Get-ScheduledTask -TaskPath ''\Microsoft\Windows\Application Experience\'' | Disable-ScheduledTask | Out-Null')
        $lines.Add('Get-ScheduledTask -TaskPath ''\Microsoft\Windows\Customer Experience Improvement Program\'' | Disable-ScheduledTask | Out-Null')
        $lines.Add('Set-Service -Name DiagTrack -StartupType Disabled; Stop-Service -Name DiagTrack -Force')
    }
    if ($Options.Shortcut) {
        # Atalho na area de trabalho de todos os usuarios: abre o WINSPEED mais novo (com SHA-256 conferido)
        $lines.Add('$lnk = (New-Object -ComObject WScript.Shell).CreateShortcut("$env:PUBLIC\Desktop\WINSPEED.lnk")')
        $lines.Add('$lnk.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"')
        $lines.Add('$lnk.Arguments = ''-NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/index.ps1 | iex"''')
        $lines.Add('$lnk.IconLocation = "$env:SystemRoot\System32\imageres.dll,-5374"')
        $lines.Add('$lnk.Description = ''WINSPEED - otimizador do Windows''')
        $lines.Add('$lnk.Save()')
    }
    if ($Options.MySelection) {
        # Aplica a selecao salva com o proprio WINSPEED (modo automatico, sem interface)
        $lines.Add('if (Test-Path C:\Windows\Setup\Scripts\winspeed.ps1) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\winspeed.ps1 -Config C:\Windows\Setup\Scripts\winspeed-selecao.json -Run }')
    }
    $lines.Add('Stop-Process -Name explorer -Force')
    $lines.Add('Stop-Transcript | Out-Null')
    return ($lines -join "`r`n")
}

function New-WSCustomIso {
    <#
    .SYNOPSIS
        Gera a midia personalizada. Retorna a pasta com os arquivos prontos.
    #>
    param([Parameter(Mandatory)][hashtable]$Options)
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $work = $Options.WorkDir
    $iso = Join-Path $work 'iso'
    $mount = Join-Path $work 'montagem'
    $src = $Options.Wim
    $index = [int]$Options.Index
    $mounted = $false
    try {
        # 0. Espaco livre
        $driveRoot = [IO.Path]::GetPathRoot($work)
        $free = (Get-PSDrive -Name $driveRoot.Substring(0, 1)).Free
        if ($free -lt 20GB) { throw ("Espaço livre insuficiente em {0}: são necessários 20 GB (há {1})." -f $driveRoot, (Format-WSSize $free)) }
        if (Test-Path $work) {
            Write-WSLog "Limpando a pasta de trabalho anterior"
            & dism.exe /Cleanup-Mountpoints 2>&1 | Out-Null
            Remove-Item $work -Recurse -Force -ErrorAction Stop
        }
        New-Item -Path $iso, $mount -ItemType Directory -Force | Out-Null

        # 1. Copia
        Set-WSStatus -Text "ISO 1/6: copiando os arquivos da ISO" -Percent 5
        Write-WSLog "Copiando $($Options.Drive) para $iso"
        Invoke-WSRobocopy -Source "$($Options.Drive)\" -Destination $iso -Extra @('/XF', 'install.wim', 'install.esd')
        & attrib.exe -r "$iso\*" /s /d 2>&1 | Out-Null

        # 2. So a edicao escolhida (ISO menor; tambem converte ESD em WIM)
        Set-WSStatus -Text "ISO 2/6: separando a edição escolhida (pode levar 10 minutos)" -Percent 15
        $dstWim = Join-Path $iso 'sources\install.wim'
        Write-WSLog "Exportando a edição $index de $src"
        Export-WindowsImage -SourceImagePath $src -SourceIndex $index -DestinationImagePath $dstWim -CompressionType max -ErrorAction Stop | Out-Null
        Dismount-WSIso -IsoPath $Options.IsoPath
        $info = Get-WindowsImage -ImagePath $dstWim -Index 1

        # 3. Edicao offline
        Set-WSStatus -Text "ISO 3/6: abrindo a imagem do Windows" -Percent 35
        Write-WSLog "Montando install.wim em $mount"
        Mount-WindowsImage -ImagePath $dstWim -Index 1 -Path $mount -ErrorAction Stop | Out-Null
        $mounted = $true

        if ($Options.RemoveBloat -and $Options.AppxList) {
            Set-WSStatus -Text "ISO 4/6: removendo bloatware" -Percent 45
            $prov = Get-AppxProvisionedPackage -Path $mount
            foreach ($name in $Options.AppxList) {
                foreach ($p in @($prov | Where-Object { $_.DisplayName -eq $name })) {
                    try {
                        Remove-AppxProvisionedPackage -Path $mount -PackageName $p.PackageName -ErrorAction Stop | Out-Null
                        Write-WSLog "  removido: $($p.DisplayName)"
                    } catch { Write-WSLog "  não removido: $($p.DisplayName) ($($_.Exception.Message))" -Level WARN }
                }
            }
        }

        Set-WSStatus -Text "ISO 4/6: aplicando ajustes" -Percent 55
        Edit-WSOfflineRegistry -MountDir $mount -Options $Options
        $scripts = Join-Path $mount 'Windows\Setup\Scripts'
        New-Item -Path $scripts -ItemType Directory -Force | Out-Null
        if ($Options.MySelection -and $Options.SelectionJson) {
            Set-WSStatus -Text "ISO 4/6: gravando seus ajustes do WINSPEED" -Percent 57
            try {
                Get-WSScriptCopy -Destination (Join-Path $scripts 'winspeed.ps1')
                [IO.File]::WriteAllText((Join-Path $scripts 'winspeed-selecao.json'), $Options.SelectionJson, (New-Object System.Text.UTF8Encoding($false)))
                Write-WSLog "Seus ajustes do WINSPEED vão ser aplicados no primeiro login." -Level OK
            } catch {
                Write-WSLog "Não foi possível gravar o WINSPEED na ISO ($($_.Exception.Message)). Os ajustes não serão aplicados." -Level WARN
                $Options.MySelection = $false
            }
        }
        [IO.File]::WriteAllText((Join-Path $scripts 'WINSPEED-PrimeiroLogon.ps1'), (Get-WSFirstLogonScript -Options $Options), (New-Object System.Text.UTF8Encoding($true)))

        if ($Options.Drivers) {
            Set-WSStatus -Text "ISO 4/6: incluindo os drivers deste computador" -Percent 60
            $drv = Join-Path $work 'drivers'
            New-Item -Path $drv -ItemType Directory -Force | Out-Null
            & pnputil.exe /export-driver * "$drv" 2>&1 | Out-Null
            if (Get-ChildItem $drv -Filter *.inf -Recurse | Select-Object -First 1) {
                Add-WindowsDriver -Path $mount -Driver $drv -Recurse -ErrorAction SilentlyContinue | Out-Null
                Write-WSLog "Drivers adicionados à imagem." -Level OK
            } else {
                Write-WSLog "Nenhum driver de terceiros para incluir." -Level WARN
            }
        }

        Set-WSStatus -Text "ISO 5/6: salvando a imagem (pode levar alguns minutos)" -Percent 70
        Dismount-WindowsImage -Path $mount -Save -ErrorAction Stop | Out-Null
        $mounted = $false

        # Drivers de disco e rede tambem no instalador (boot.wim), para o SSD aparecer
        if ($Options.Drivers) {
            $boot = Join-Path $iso 'sources\boot.wim'
            $critical = @(Get-WindowsDriver -Online -ErrorAction SilentlyContinue | Where-Object { $_.ClassName -in 'SCSIAdapter', 'HDC', 'Net' })
            if ($critical.Count -and (Test-Path $boot)) {
                Write-WSLog "Incluindo $($critical.Count) drivers de disco/rede no instalador"
                Mount-WindowsImage -ImagePath $boot -Index 2 -Path $mount -ErrorAction Stop | Out-Null
                $mounted = $true
                foreach ($d in $critical) { Add-WindowsDriver -Path $mount -Driver $d.OriginalFileName -ErrorAction SilentlyContinue | Out-Null }
                Dismount-WindowsImage -Path $mount -Save -ErrorAction Stop | Out-Null
                $mounted = $false
            }
        }

        # 6. Respostas automaticas e edicao
        Set-WSStatus -Text "ISO 6/6: criando respostas automáticas da instalação" -Percent 85
        $arch = $Options.Arch
        $xml = New-WSAutounattend -Options $Options -Arch $arch -Language ([string]@($info.Languages)[0])
        [IO.File]::WriteAllText((Join-Path $iso 'autounattend.xml'), $xml, (New-Object System.Text.UTF8Encoding($false)))
        Remove-Item (Join-Path $iso 'sources\PID.txt') -Force -ErrorAction SilentlyContinue
        if ($info.EditionId) {
            Set-Content -Path (Join-Path $iso 'sources\ei.cfg') -Value "[EditionID]`r`n$($info.EditionId)`r`n[Channel]`r`nRetail`r`n[VL]`r`n0" -Encoding ASCII
        }
        Remove-Item $mount -Recurse -Force -ErrorAction SilentlyContinue
        Set-WSStatus -Percent 100
        $size = (Get-ChildItem $iso -Recurse -File | Measure-Object Length -Sum).Sum
        Write-WSLog ("Arquivos da instalação prontos em {0} ({1})" -f $iso, (Format-WSSize $size)) -Level OK
        return [pscustomobject]@{ Folder = $iso; Size = $size; Edition = $info.ImageName }
    } catch {
        if ($mounted) {
            Write-WSLog "Descartando a imagem montada..." -Level WARN
            Dismount-WindowsImage -Path $mount -Discard -ErrorAction SilentlyContinue | Out-Null
        }
        Dismount-WSIso -IsoPath $Options.IsoPath
        throw
    }
}

function Export-WSIsoFile {
    <#
    .SYNOPSIS
        Gera o arquivo .iso inicializavel (BIOS e UEFI) com o oscdimg.
    #>
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$Output)
    $oscdimg = Get-WSOscdimg
    Set-WSStatus -Text "Gerando o arquivo ISO" -Percent -1
    $etfs = Join-Path $Folder 'boot\etfsboot.com'
    $efi = Join-Path $Folder 'efi\microsoft\boot\efisys.bin'
    $bootData = if (Test-Path $etfs) { "2#p0,e,b`"$etfs`"#pEF,e,b`"$efi`"" } else { "1#pEF,e,b`"$efi`"" }
    $label = 'WINSPEED_' + (Get-Date -Format 'yyMMdd')
    $arguments = @('-m', '-o', '-u2', '-udfver102', "-bootdata:$bootData", "-l$label", "`"$Folder`"", "`"$Output`"")
    Write-WSLog "oscdimg $($arguments -join ' ')"
    $p = Start-Process -FilePath $oscdimg -ArgumentList $arguments -NoNewWindow -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "O oscdimg terminou com erro (código $($p.ExitCode))." }
    Write-WSLog ("ISO criada: {0} ({1})" -f $Output, (Format-WSSize (Get-Item $Output).Length)) -Level OK
    return $Output
}

function Set-WSUsbBootCode {
    <#
    .SYNOPSIS
        Grava o codigo de boot do BOOTMGR (BIOS Legacy) no pendrive MBR.
    #>
    param([string]$Folder, [string]$Drive)
    $ErrorActionPreference = 'Continue'
    $bs = @((Join-Path $Folder 'boot\bootsect.exe'), (Join-Path $env:WINDIR 'System32\bootsect.exe')) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $bs) { Write-WSLog "bootsect.exe não encontrado: o boot BIOS Legacy usa o setor gravado pela formatação do Windows." -Level WARN; return $false }
    $out = & $bs /nt60 $Drive /force /mbr 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) { Write-WSLog "Código de boot BIOS Legacy gravado no pendrive." -Level OK; return $true }
    Write-WSLog "bootsect retornou $LASTEXITCODE ($($out.Trim())). O pendrive continua iniciando em UEFI." -Level WARN
    return $false
}

function Write-WSIsoUsb {
    <#
    .SYNOPSIS
        Apaga o pendrive e copia o instalador.
        MBR (padrao): particao FAT32 ativa com codigo de boot, inicia em BIOS Legacy e em UEFI.
        GPT: so UEFI.
    #>
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][int]$DiskNumber, [ValidateSet('MBR', 'GPT')][string]$Scheme = 'MBR')
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
    if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem) { throw "Por segurança, só pendrives/discos USB podem ser usados." }
    $total = (Get-ChildItem $Folder -Recurse -File | Measure-Object Length -Sum).Sum
    $room = [Math]::Min([int64]$disk.Size - 2MB, 32GB) - 300MB
    if ($total -gt $room) { throw ("Os arquivos ({0}) não cabem no pendrive (FAT32, até {1}). Use um pendrive maior ou crie o arquivo ISO e grave com o Ventoy." -f (Format-WSSize $total), (Format-WSSize $room)) }
    Set-WSStatus -Text "Pendrive: apagando o disco $DiskNumber" -Percent 5
    Write-WSLog "Apagando o disco $DiskNumber ($($disk.FriendlyName)), esquema $Scheme"
    if ($disk.PartitionStyle -ne 'RAW') { Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop }
    Start-Sleep -Seconds 2
    Initialize-Disk -Number $DiskNumber -PartitionStyle $Scheme -ErrorAction Stop
    $sizeMax = [Math]::Min([int64]$disk.Size - 2MB, 32GB)
    if ($Scheme -eq 'MBR') {
        $part = New-Partition -DiskNumber $DiskNumber -Size $sizeMax -IsActive -AssignDriveLetter -ErrorAction Stop
    } else {
        $part = New-Partition -DiskNumber $DiskNumber -Size $sizeMax -AssignDriveLetter -ErrorAction Stop
    }
    Start-Sleep -Seconds 2
    $part | Format-Volume -FileSystem FAT32 -NewFileSystemLabel 'WINSPEED' -Force -Confirm:$false -ErrorAction Stop | Out-Null
    $letter = (Get-Partition -DiskNumber $DiskNumber -PartitionNumber $part.PartitionNumber).DriveLetter
    if (-not $letter) { throw "O pendrive não recebeu uma letra de unidade." }
    $usb = "${letter}:"
    Set-WSStatus -Text "Pendrive: copiando arquivos (pode levar 15 minutos)" -Percent 20
    $wim = Join-Path $Folder 'sources\install.wim'
    if ((Get-Item $wim).Length -gt 4000MB) {
        Write-WSLog "install.wim maior que 4 GB: dividindo para caber no FAT32"
        New-Item -Path "$usb\sources" -ItemType Directory -Force | Out-Null
        Split-WindowsImage -ImagePath $wim -SplitImagePath "$usb\sources\install.swm" -FileSize 3800 -ErrorAction Stop | Out-Null
        Invoke-WSRobocopy -Source $Folder -Destination "$usb\" -Extra @('/XF', 'install.wim')
    } else {
        Invoke-WSRobocopy -Source $Folder -Destination "$usb\"
    }
    if ($Scheme -eq 'MBR') { [void](Set-WSUsbBootCode -Folder $Folder -Drive $usb) }
    Write-WSLog "Pendrive pronto ($usb). Para instalar, inicie o computador por ele (menu de boot: F8, F11, F12 ou Esc)." -Level OK
    return $usb
}
