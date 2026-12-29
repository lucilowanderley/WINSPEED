# ============================================================================
#  Ajustes: registro, servicos, scripts e interruptores
# ============================================================================

function Set-WSRegistry {
    param($Name, $Path, $Type, $Value)
    try {
        if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
            New-PSDrive -PSProvider Registry -Name HKU -Root HKEY_USERS | Out-Null
        }
        if ($Value -eq '<RemoveEntry>') {
            if (-not (Test-Path $Path)) { return }
            $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
            if ($null -eq $item) { return }
            Write-WSLog "Removendo $Path\$Name"
            Remove-ItemProperty -Path $Path -Name $Name -Force -ErrorAction Stop | Out-Null
            return
        }
        if (-not (Test-Path $Path)) {
            New-Item -Path $Path -Force -ErrorAction Stop | Out-Null
        }
        Write-WSLog "Definindo $Path\$Name = $Value"
        Set-ItemProperty -Path $Path -Name $Name -Type $Type -Value $Value -Force -ErrorAction Stop | Out-Null
    } catch {
        Write-WSLog "Não foi possível alterar $Path\$Name : $($_.Exception.Message)" -Level WARN
    }
}

function Set-WSService {
    param($Name, $StartupType)
    try {
        $service = Get-Service -Name $Name -ErrorAction Stop
        if ([string]$service.StartType -eq [string]$StartupType) { return }
        Write-WSLog "Serviço $Name -> $StartupType"
        if (($PSVersionTable.PSVersion.Major -lt 7) -and ($StartupType -eq 'AutomaticDelayedStart')) {
            sc.exe config $Name start= delayed-auto | Out-Null
        } else {
            $service | Set-Service -StartupType $StartupType -ErrorAction Stop
        }
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoServiceFoundForGivenName*') { return }
        Write-WSLog "Não foi possível alterar o serviço $Name : $($_.Exception.Message)" -Level WARN
    }
}

function Invoke-WSScript {
    param([string]$Script, [string]$Name)
    try {
        $block = [scriptblock]::Create($Script)
        & $block
    } catch {
        Write-WSLog "Erro ao executar o script de '$Name': $($_.Exception.Message)" -Level WARN
    }
}

function Get-WSRamGB {
    <#
    .SYNOPSIS
        Memoria RAM instalada em GB (soma dos pentes; sem essa informacao, a memoria visivel).
    #>
    $bytes = (Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue | Measure-Object Capacity -Sum).Sum
    if (-not $bytes) { $bytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory }
    return [int][Math]::Round($bytes / 1GB)
}

function Test-WSNew {
    <#
    .SYNOPSIS
        $true se a opcao foi adicionada ao WINSPEED ha 30 dias ou menos (campo "novo", aaaa-MM-dd).
    #>
    param([string]$Date, [datetime]$Today = (Get-Date))
    if (-not $Date) { return $false }
    $added = [datetime]::ParseExact($Date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    return (($Today.Date - $added).TotalDays -le 30)
}

function Set-WSUiAnimation {
    <#
    .SYNOPSIS
        Liga ou desliga as animacoes do Windows (UserPreferencesMask), sem mexer nos outros efeitos visuais.
    #>
    param([Parameter(Mandatory)][bool]$Enabled)
    $path = 'HKCU:\Control Panel\Desktop'
    $mask = (Get-ItemProperty -Path $path -ErrorAction SilentlyContinue).UserPreferencesMask
    if ($mask.Count -lt 8) { $mask = 158, 30, 7, 128, 18, 0, 0, 0 }
    if ($Enabled) {
        $mask[0] = $mask[0] -bor 14     # menus, listas e rolagem
        $mask[1] = $mask[1] -bor 30     # esmaecer menus, selecao e dicas
        $mask[4] = $mask[4] -bor 2      # animacoes dentro das janelas
    } else {
        $mask[0] = $mask[0] -band 241
        $mask[1] = $mask[1] -band 225
        $mask[4] = $mask[4] -band 253
    }
    Set-ItemProperty -Path $path -Name UserPreferencesMask -Type Binary -Value ([byte[]]$mask)
}

function Set-WSDiskPower {
    <#
    .SYNOPSIS
        Desliga a economia de energia dos discos no plano atual (so na tomada). Guarda os valores
        anteriores para o -Undo.
    #>
    param([switch]$Undo)
    $ErrorActionPreference = 'Continue'   # powercfg escreve no stderr
    $store = 'HKCU:\Software\WINSPEED\DiskPower'
    if ($Undo) {
        if (-not (Test-Path $store)) { Write-WSLog "Energia dos discos: nada para desfazer."; return }
        $key = Get-Item -LiteralPath $store
        foreach ($name in @($key.GetValueNames())) {
            $scheme, $sub, $setting = $name -split '\|'
            powercfg.exe /setacvalueindex $scheme $sub $setting ($key.GetValue($name)) 2>&1 | Out-Null
        }
        Remove-Item -LiteralPath $store -Recurse -Force
    } else {
        if ("$(powercfg.exe /getactivescheme)" -notmatch '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}') {
            Write-WSLog "Não foi possível ler o plano de energia atual." -Level WARN
            return
        }
        $scheme = $Matches[0]
        if (-not (Test-Path $store)) { New-Item -Path $store -Force | Out-Null }
        $disk = '0012ee47-9041-4b5d-9b77-535fba8b1442'
        $settings = @(
            @($disk, '6738e2c4-e8a5-4a42-b16a-e040e769756e'),   # desligar o disco apos (0 = nunca)
            @($disk, '0b2d69d7-a2a1-449c-9680-f91c70521c60'),   # energia da conexao SATA/AHCI (0 = ativa)
            @('501a4d13-42af-4429-9fd1-a8218c268e20', 'ee12f906-d277-404b-b6da-e5fa1a576df5')   # PCI Express (0 = desligado)
        )
        foreach ($s in $settings) {
            # /qh tambem mostra opcoes ocultas; os dois ultimos numeros sao tomada e bateria
            $values = @([regex]::Matches((powercfg.exe /qh $scheme $s[0] $s[1] 2>&1 | Out-String), ':\s*0x([0-9a-fA-F]{8})\s') | ForEach-Object { $_.Groups[1].Value })
            if ($values.Count -lt 2) { Write-WSLog "Energia dos discos: opção $($s[1]) não existe neste PC."; continue }
            $name = "$scheme|$($s[0])|$($s[1])"
            if ($null -eq (Get-Item -LiteralPath $store).GetValue($name)) {
                New-ItemProperty -LiteralPath $store -Name $name -Value ([Convert]::ToInt64($values[-2], 16)) -PropertyType QWord -Force | Out-Null
            }
            powercfg.exe /setacvalueindex $scheme $s[0] $s[1] 0 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { Write-WSLog "O Windows recusou a opção de energia $($s[1])." -Level WARN }
        }
    }
    powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
}

function Invoke-WSTweak {
    <#
    .SYNOPSIS
        Aplica ou desfaz um ajuste (tweaks.json) ou interruptor (toggles.json).
    #>
    param(
        [Parameter(Mandatory)][string]$Key,
        [switch]$Undo,
        [ValidateSet('tweaks', 'toggles')][string]$Source = 'tweaks'
    )
    $tweak = $sync.configs.$Source.$Key
    if (-not $tweak) { Write-WSLog "Ajuste desconhecido: $Key" -Level WARN; return }
    if (-not $Undo -and $tweak.minRamGB -and (Get-WSRamGB) -lt [int]$tweak.minRamGB) {
        Write-WSLog "Pulado: $($tweak.name) (este PC tem menos de $($tweak.minRamGB) GB de RAM)" -Level WARN
        if ($null -ne $sync.SkippedTweaks) { [void]$sync.SkippedTweaks.Add([string]$tweak.name) }
        return
    }
    $action = if ($Undo) { 'Desfazendo' } else { 'Aplicando' }
    Write-WSLog "$action : $($tweak.name)"

    foreach ($svc in @($tweak.service)) {
        if (-not $svc) { continue }
        $target = if ($Undo) { $svc.OriginalType } else { $svc.StartupType }
        $expected = if ($Undo) { $svc.StartupType } else { $svc.OriginalType }
        # So altera servicos que ainda estao no valor esperado (respeita mudancas do usuario)
        $current = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
        if ($null -eq $current) { continue }
        if ([string]$current.StartType -ne [string]$expected -and [string]$current.StartType -ne [string]$target) { continue }
        Set-WSService -Name $svc.Name -StartupType $target
    }
    foreach ($reg in @($tweak.registry)) {
        if (-not $reg -or $reg.Values) { continue }
        $value = if ($Undo) { $reg.OriginalValue } else { $reg.Value }
        Set-WSRegistry -Name $reg.Name -Path $reg.Path -Type $reg.Type -Value $value
    }
    $scripts = if ($Undo) { $tweak.undoScript } else { $tweak.invokeScript }
    foreach ($s in @($scripts)) {
        if ($s) { Invoke-WSScript -Script $s -Name $tweak.name }
    }
    if (-not $Undo -and $tweak.appx) {
        foreach ($pkg in $tweak.appx) { Remove-WSAppx -Name $pkg }
        Remove-WSProvisionedAppx -PackageList $tweak.appx
    }
}

function Invoke-WSTweaks {
    <#
    .SYNOPSIS
        Aplica (ou desfaz) uma lista de ajustes mostrando o progresso.
    #>
    param([string[]]$Keys, [switch]$Undo)
    $keys = @($Keys | Where-Object { $_ })
    if ($keys | Where-Object { $_ -ne 'TweakRestorePoint' }) { $sync.RestartNeeded = $true }
    # O ponto de restauracao sempre vem primeiro
    if (-not $Undo -and $keys -contains 'TweakRestorePoint') {
        $keys = @('TweakRestorePoint') + @($keys | Where-Object { $_ -ne 'TweakRestorePoint' })
    }
    $sync.SkippedTweaks = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($key in $keys) {
        $i++
        $name = $sync.configs.tweaks.$key.name
        $verb = if ($Undo) { 'Desfazendo' } else { 'Aplicando' }
        Set-WSStatus -Text "$verb ajustes ($i de $($keys.Count)): $name" -Percent ([int](($i - 1) / [Math]::Max(1, $keys.Count) * 100))
        if ($Undo -and $key -eq 'TweakRestorePoint') { continue }
        Invoke-WSTweak -Key $key -Undo:$Undo
    }
    Set-WSStatus -Percent 100
}

function Get-WSToggleState {
    <#
    .SYNOPSIS
        Retorna $true se o interruptor estiver ligado de acordo com o registro.
    #>
    param([string]$Key)
    $toggle = $sync.configs.toggles.$Key
    if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
        New-PSDrive -PSProvider Registry -Name HKU -Root HKEY_USERS | Out-Null
    }
    foreach ($reg in @($toggle.registry)) {
        $state = $null
        if (Test-Path $reg.Path) {
            $state = (Get-ItemProperty -Path $reg.Path -ErrorAction SilentlyContinue).($reg.Name)
        }
        if ($null -eq $state) {
            switch ([string]$reg.DefaultState) {
                'true' { $state = $reg.Value }
                'false' { $state = $reg.OriginalValue }
            }
        }
        if ([string]$state -ne [string]$reg.Value) { return $false }
    }
    return $true
}

function Get-WSAllToggleStates {
    $states = @{}
    foreach ($item in Get-WSItems $sync.configs.toggles) {
        try {
            if ($item.Value.type -eq 'combo') {
                $states[$item.Key] = Get-WSComboState -Key $item.Key
            } else {
                $states[$item.Key] = Get-WSToggleState -Key $item.Key
            }
        } catch { $states[$item.Key] = $null }
    }
    return $states
}

function Get-WSComboState {
    param([string]$Key)
    $combo = $sync.configs.toggles.$Key
    foreach ($option in $combo.items) {
        $match = $true
        foreach ($reg in @($combo.registry)) {
            $expected = $reg.Values.$option
            $current = $null
            if (Test-Path $reg.Path) { $current = (Get-ItemProperty -Path $reg.Path -ErrorAction SilentlyContinue).($reg.Name) }
            if ($expected -eq '<RemoveEntry>') {
                if ($null -ne $current -and [string]$current -ne [string]$reg.DefaultValue) { $match = $false }
            } elseif ([string]$current -ne [string]$expected) { $match = $false }
        }
        if ($match) { return $option }
    }
    return $combo.items[0]
}

function Set-WSCombo {
    param([string]$Key, [string]$Option)
    $combo = $sync.configs.toggles.$Key
    Write-WSLog "$($combo.name): $Option"
    foreach ($reg in @($combo.registry)) {
        Set-WSRegistry -Name $reg.Name -Path $reg.Path -Type $reg.Type -Value $reg.Values.$Option
    }
}

function New-WSRestorePoint {
    param([string]$Description = 'WINSPEED')
    try {
        Write-WSLog "Criando ponto de restauração..."
        $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        Set-ItemProperty -Path $key -Name 'SystemRestorePointCreationFrequency' -Type DWord -Value 0 -Force
        # A copia de sombra pode nunca responder (disco com defeito, servico VSS preso)
        Invoke-WSLimited -TimeoutSeconds 300 -Label "O ponto de restauração" -ArgumentList $Description, "$env:SystemDrive\" -ScriptBlock {
            param($Description, $Drive)
            $ProgressPreference = 'SilentlyContinue'
            Enable-ComputerRestore -Drive $Drive -ErrorAction SilentlyContinue
            Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        } | Out-Null
        Write-WSLog "Ponto de restauração criado." -Level OK
        return $true
    } catch {
        Write-WSLog "Não foi possível criar o ponto de restauração: $($_.Exception.Message)" -Level WARN
        return $false
    }
}

function Set-WSClassicContextMenu {
    param([switch]$Undo)
    $clsidPath = 'HKCU:\Software\Classes\CLSID'
    $legacyPath = "$clsidPath\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}"
    $workaroundPath = "$clsidPath\{51668040-5e31-4023-bbe3-149163bd80f1}"
    $markerName = 'WINSPEEDClassicContextMenu'
    if ($Undo) {
        Remove-Item -LiteralPath $legacyPath -Recurse -Force -ErrorAction SilentlyContinue
        $key = Get-Item -LiteralPath $workaroundPath -ErrorAction SilentlyContinue
        if ($key -and $key.GetValue($markerName) -eq 1) {
            Remove-Item -LiteralPath $workaroundPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    } else {
        New-Item -Path $legacyPath -Name InprocServer32 -Value '' -Force | Out-Null
        if (-not (Test-Path -LiteralPath $workaroundPath)) {
            New-Item -Path $workaroundPath -Force | Out-Null
            New-ItemProperty -LiteralPath $workaroundPath -Name $markerName -Value 1 -PropertyType DWord -Force | Out-Null
            New-Item -Path "$workaroundPath\InprocServer32" -Value '' -Force | Out-Null
        }
    }
    Invoke-WSExplorerUpdate -action restart
}

function Set-WSStoreSearch {
    <#
    .SYNOPSIS
        Bloqueia (ou libera) os catalogos de pesquisa da Microsoft Store usados pelo menu Iniciar.
        As permissoes originais sao salvas para que o ajuste possa ser desfeito.
    #>
    param([switch]$Undo)
    $storeData = "$env:LocalAppData\Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalState"
    if (-not (Test-Path -LiteralPath $storeData)) { return }
    $statePath = 'HKCU:\Software\WINSPEED\StoreSearch'
    $section = [System.Security.AccessControl.AccessControlSections]::Access
    $everyone = New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')

    if ($Undo) {
        if (-not (Test-Path $statePath)) { return }
        $stateKey = Get-Item -LiteralPath $statePath
        foreach ($name in @($stateKey.GetValueNames())) {
            $path = if ($name -eq '.') { $storeData } else { Join-Path $storeData $name }
            if (Test-Path -LiteralPath $path) {
                try {
                    $acl = Get-Acl -LiteralPath $path
                    $acl.SetSecurityDescriptorSddlForm($stateKey.GetValue($name), $section)
                    Set-Acl -LiteralPath $path -AclObject $acl
                } catch { Write-WSLog "Não foi possível restaurar permissões de $path" -Level WARN }
            }
            Remove-ItemProperty -LiteralPath $statePath -Name $name -ErrorAction SilentlyContinue
        }
        return
    }

    if (-not (Test-Path $statePath)) { New-Item -Path $statePath -Force | Out-Null }
    $targets = @('.') + @(Get-ChildItem -LiteralPath $storeData -File -Force -ErrorAction SilentlyContinue | Where-Object Name -like 'store*.db' | ForEach-Object Name)
    foreach ($name in $targets) {
        $path = if ($name -eq '.') { $storeData } else { Join-Path $storeData $name }
        try {
            $acl = Get-Acl -LiteralPath $path
            $original = $acl.GetSecurityDescriptorSddlForm($section)
            $existing = (Get-ItemProperty -LiteralPath $statePath -Name $name -ErrorAction SilentlyContinue).$name
            if (-not $existing) {
                New-ItemProperty -LiteralPath $statePath -Name $name -Value $original -PropertyType String -Force | Out-Null
            }
            $rights = if ($name -eq '.') { [System.Security.AccessControl.FileSystemRights]::WriteData } else { [System.Security.AccessControl.FileSystemRights]::FullControl }
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($everyone, $rights, 'Deny')))
            Set-Acl -LiteralPath $path -AclObject $acl
        } catch {
            Write-WSLog "Não foi possível bloquear $path : $($_.Exception.Message)" -Level WARN
        }
    }
}
