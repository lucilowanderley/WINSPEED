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
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        Set-ItemProperty -Path $key -Name 'SystemRestorePointCreationFrequency' -Type DWord -Value 0 -Force
        Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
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
