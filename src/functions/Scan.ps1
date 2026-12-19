# ============================================================================
#  Escanear o PC (o que ja esta aplicado) e perfis do usuario
# ============================================================================

function Test-WSRegistryEntry {
    <#
    .SYNOPSIS
        $true se o valor do registro ja esta como o ajuste deixa.
    #>
    param($Reg)
    if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
        New-PSDrive -PSProvider Registry -Name HKU -Root HKEY_USERS | Out-Null
    }
    $current = $null
    if (Test-Path -LiteralPath $Reg.Path) {
        $p = Get-ItemProperty -LiteralPath $Reg.Path -ErrorAction SilentlyContinue
        if ($p -and $p.PSObject.Properties[$Reg.Name]) { $current = $p.($Reg.Name) }
    }
    if ([string]$Reg.Value -eq '<RemoveEntry>') { return ($null -eq $current) }
    if ($null -eq $current) { return $false }
    return ([string]$current -eq [string]$Reg.Value)
}

function Get-WSTweakState {
    <#
    .SYNOPSIS
        Estado de um ajuste no PC: aplicado, parcial, nao (nao aplicado) ou desconhecido
        (ajustes que so executam um script e nao deixam marca verificavel).
    #>
    param([Parameter(Mandatory)][string]$Key)
    $t = $sync.configs.tweaks.$Key
    if (-not $t) { return 'desconhecido' }
    $total = 0; $ok = 0
    foreach ($reg in @($t.registry)) {
        if (-not $reg -or -not $reg.Path -or -not $reg.Name) { continue }
        $total++
        try { if (Test-WSRegistryEntry -Reg $reg) { $ok++ } } catch { }
    }
    foreach ($svc in @($t.service)) {
        if (-not $svc -or -not $svc.Name) { continue }
        $s = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
        if (-not $s) { continue }
        $total++
        if ([string]$s.StartType -eq [string]$svc.StartupType) { $ok++ }
    }
    if ($total -eq 0) { return 'desconhecido' }
    if ($ok -eq $total) { return 'aplicado' }
    if ($ok -eq 0) { return 'nao' }
    return 'parcial'
}

function Get-WSAllTweakStates {
    $states = @{}
    foreach ($item in Get-WSItems $sync.configs.tweaks) {
        try { $states[$item.Key] = Get-WSTweakState -Key $item.Key } catch { $states[$item.Key] = 'desconhecido' }
    }
    return $states
}

function Get-WSFeatureStates {
    <#
    .SYNOPSIS
        $true para os recursos opcionais (features.json) que ja estao ativados.
    #>
    $enabled = @{}
    try {
        foreach ($f in (Get-WindowsOptionalFeature -Online -ErrorAction Stop)) {
            if ([string]$f.State -eq 'Enabled' -or [string]$f.State -eq '2') { $enabled[$f.FeatureName.ToLowerInvariant()] = $true }
        }
    } catch {
        $ErrorActionPreference = 'Continue'
        foreach ($line in (dism.exe /online /get-features /format:table /English 2>&1)) {
            if ([string]$line -match '^\s*(\S+)\s*\|\s*Enabled') { $enabled[$Matches[1].ToLowerInvariant()] = $true }
        }
    }
    $result = @{}
    foreach ($item in Get-WSItems $sync.configs.features) {
        $names = @($item.Value.feature | Where-Object { $_ })
        if ($names.Count -eq 0) { $result[$item.Key] = $null; continue }
        $on = @($names | Where-Object { $enabled.ContainsKey(([string]$_).ToLowerInvariant()) }).Count
        $result[$item.Key] = ($on -eq $names.Count)
    }
    return $result
}

function Invoke-WSPcScan {
    <#
    .SYNOPSIS
        Le o estado atual do PC em todas as areas do WINSPEED.
    .PARAMETER IncludeApps
        Tambem lista os programas instalados pelo WinGet (mais lento).
    #>
    param([switch]$IncludeApps)
    Set-WSStatus -Text "Escaneando ajustes" -Percent 10
    $tweaks = Get-WSAllTweakStates
    Set-WSStatus -Text "Escaneando personalização" -Percent 30
    $toggles = Get-WSAllToggleStates
    Set-WSStatus -Text "Escaneando apps nativos" -Percent 50
    $appx = Get-WSInstalledAppx
    Set-WSStatus -Text "Escaneando recursos do Windows" -Percent 65
    $features = Get-WSFeatureStates
    $apps = @()
    if ($IncludeApps) {
        Set-WSStatus -Text "Escaneando programas instalados" -Percent 80
        try { $apps = @(Get-WSInstalledApps) } catch { $apps = @() }
    }
    $applied = @($tweaks.Keys | Where-Object { $tweaks[$_] -eq 'aplicado' })
    $partial = @($tweaks.Keys | Where-Object { $tweaks[$_] -eq 'parcial' })
    $removed = @($appx.Keys | Where-Object { -not $appx[$_] })
    $featOn = @($features.Keys | Where-Object { $features[$_] })
    Write-WSLog ("Escaneamento: {0} ajuste(s) aplicado(s), {1} parcial(is), {2} app(s) nativo(s) removido(s), {3} recurso(s) ativo(s)" -f $applied.Count, $partial.Count, $removed.Count, $featOn.Count) -Level OK
    $r = New-Object PSObject
    $r | Add-Member NoteProperty ScanTweaks $tweaks
    $r | Add-Member NoteProperty ScanToggles $toggles
    $r | Add-Member NoteProperty ScanAppx $appx
    $r | Add-Member NoteProperty ScanFeatures $features
    $r | Add-Member NoteProperty ScanApps $apps
    $r | Add-Member NoteProperty Applied $applied
    $r | Add-Member NoteProperty Partial $partial
    $r | Add-Member NoteProperty Removed $removed
    $r | Add-Member NoteProperty FeaturesOn $featOn
    $r | Add-Member NoteProperty When ((Get-Date).ToString('dd/MM/yyyy HH:mm'))
    return $r
}

function ConvertTo-WSScanProfile {
    <#
    .SYNOPSIS
        Transforma o resultado do escaneamento em um perfil (mesmo formato do arquivo de ajustes).
    #>
    param([Parameter(Mandatory)]$Scan, [string]$Name, [string]$Theme)
    $p = [ordered]@{}
    $p.perfil = $Name
    $p.origem = 'escaneamento'
    $p.apps = @($Scan.ScanApps | Sort-Object)
    $p.tweaks = @($Scan.Applied | Where-Object { $_ -ne 'TweakRestorePoint' } | Sort-Object)
    $p.features = @($Scan.FeaturesOn | Sort-Object)
    $p.appx = @($Scan.Removed | Sort-Object)
    $tg = [ordered]@{}
    foreach ($k in ($Scan.ScanToggles.Keys | Sort-Object)) {
        $v = $Scan.ScanToggles[$k]
        if ($null -ne $v) { $tg[$k] = $v }
    }
    $p.toggles = $tg
    if ($Theme) { $p.tema = $Theme }
    $p.winspeed = $sync.version
    $p.salvoEm = (Get-Date).ToString('dd/MM/yyyy HH:mm')
    return $p
}

# ---------------------------------------------------------------- Perfis ----
function Get-WSProfileDir { Join-Path $sync.dir 'perfis' }

function Get-WSProfileFileName {
    param([string]$Name)
    $safe = ($Name -replace '[\\/:*?"<>|]', '_').Trim()
    if (-not $safe) { $safe = 'perfil' }
    return (Join-Path (Get-WSProfileDir) ($safe + '.json'))
}

function Save-WSProfile {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Data)
    New-Item -Path (Get-WSProfileDir) -ItemType Directory -Force | Out-Null
    $Data.perfil = $Name
    $file = Get-WSProfileFileName -Name $Name
    $Data | ConvertTo-Json -Depth 6 | Set-Content -Path $file -Encoding UTF8
    Write-WSLog "Perfil '$Name' salvo em $file" -Level OK
    return $file
}

function Get-WSProfiles {
    $dir = Get-WSProfileDir
    if (-not (Test-Path $dir)) { return @() }
    $list = foreach ($f in (Get-ChildItem -LiteralPath $dir -Filter *.json -File | Sort-Object LastWriteTime -Descending)) {
        $d = $null
        try { $d = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        $o = New-Object PSObject
        $o | Add-Member NoteProperty Name $(if ($d -and $d.perfil) { [string]$d.perfil } else { $f.BaseName })
        $o | Add-Member NoteProperty Path $f.FullName
        $o | Add-Member NoteProperty Origin $(if ($d -and $d.origem) { [string]$d.origem } else { 'selecao' })
        $o | Add-Member NoteProperty Saved $(if ($d -and $d.salvoEm) { [string]$d.salvoEm } else { $f.LastWriteTime.ToString('dd/MM/yyyy HH:mm') })
        $o | Add-Member NoteProperty Counts ("{0} ajustes, {1} apps nativos, {2} personalizações, {3} programas" -f @($d.tweaks).Where({ $_ }).Count, @($d.appx).Where({ $_ }).Count, @($d.toggles.PSObject.Properties).Count, @($d.apps).Where({ $_ }).Count)
        $o
    }
    return @($list)
}
