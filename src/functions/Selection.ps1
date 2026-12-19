# ============================================================================
#  Exportar / importar selecoes e execucao automatica (-Config -Run)
# ============================================================================

function Get-WSSelection {
    $selection = [ordered]@{ apps = @(); tweaks = @(); features = @(); appx = @(); toggles = [ordered]@{} }
    foreach ($group in 'apps', 'tweaks', 'features', 'appx') {
        $boxes = $sync.Controls[$group]
        if (-not $boxes) { continue }
        $selection[$group] = @($boxes.Keys | Where-Object { $boxes[$_].IsChecked } | Sort-Object)
    }
    if ($sync.Controls['toggles']) {
        foreach ($k in $sync.Controls['toggles'].Keys) {
            $c = $sync.Controls['toggles'][$k]
            if ($c -is [System.Windows.Controls.ComboBox]) { $selection.toggles[$k] = [string]$c.SelectedItem }
            elseif ($null -ne $c.IsChecked) { $selection.toggles[$k] = [bool]$c.IsChecked }
        }
    }
    return $selection
}

function Read-WSConfigFile {
    param([string]$Path)
    if ($Path -match '^https?://') {
        return (Invoke-RestMethod -Uri $Path -UseBasicParsing)
    }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Invoke-WSAutoRun {
    <#
    .SYNOPSIS
        Aplica um arquivo de configuracao sem abrir a interface.
        Exemplo: winspeed.ps1 -Config C:\meu-pc.json -Run
    #>
    param([string]$Path)
    $cfg = Read-WSConfigFile -Path $Path
    Write-WSLog "Execução automática com $Path"
    if ($cfg.tweaks) { Invoke-WSTweaks -Keys $cfg.tweaks }
    if ($cfg.toggles) {
        foreach ($p in $cfg.toggles.PSObject.Properties) {
            $t = $sync.configs.toggles.($p.Name)
            if (-not $t) { continue }
            if ($t.type -eq 'combo') { Set-WSCombo -Key $p.Name -Option $p.Value }
            else { Invoke-WSTweak -Key $p.Name -Source toggles -Undo:(-not [bool]$p.Value) }
        }
    }
    if ($cfg.appx) { Remove-WSAppxList -Keys $cfg.appx }
    if ($cfg.features) { Install-WSFeatures -Keys $cfg.features }
    if ($cfg.apps) {
        $manager = if ($cfg.packageManager) { $cfg.packageManager } else { 'winget' }
        Invoke-WSApps -Keys $cfg.apps -Action install -Manager $manager | Out-Null
    }
    Write-WSLog "Execução automática finalizada." -Level OK
}

# ---------------------------------------------------------------------------
#  Selecao do usuario salva automaticamente (minha-selecao.json)
# ---------------------------------------------------------------------------

$WSSelectionPageGroups = @{ Apps = 'apps'; Tweaks = 'tweaks'; Bloat = 'appx'; Repair = 'features' }

function Get-WSAutoSelectionPath { Join-Path $sync.dir 'minha-selecao.json' }

function Read-WSAutoSelection {
    $p = Get-WSAutoSelectionPath
    if (-not (Test-Path $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Get-WSMergedSelection {
    <#
    .SYNOPSIS
        Selecao atual das telas ja abertas; as que ainda nao foram abertas vem do arquivo salvo.
    #>
    $saved = Read-WSAutoSelection
    $sel = Get-WSSelection
    foreach ($g in 'apps', 'tweaks', 'features', 'appx') {
        if (-not $sync.Controls[$g] -and $saved -and $saved.PSObject.Properties[$g]) { $sel[$g] = @($saved.$g) }
    }
    if (-not $sync.TogglesLoaded) {
        if ($saved -and $saved.toggles) { $sel.toggles = $saved.toggles } else { $sel.Remove('toggles') }
    }
    $sel.packageManager = $sync.PackageManager
    if ($sync.Theme) { $sel.tema = $sync.Theme }
    $sel.winspeed = $sync.version
    $sel.salvoEm = (Get-Date).ToString('dd/MM/yyyy HH:mm')
    return $sel
}

function Save-WSAutoSelection {
    <#
    .SYNOPSIS
        Grava a selecao quando ela muda (chamado pelo relogio da interface).
    #>
    if (-not $sync.SelectionRestored) { return }
    $sig = (@('apps', 'tweaks', 'features', 'appx') | ForEach-Object {
            $b = $sync.Controls[$_]
            if ($b) { "$_=" + ((@($b.Keys | Where-Object { $b[$_].IsChecked } | Sort-Object)) -join ',') }
        }) -join '|'
    if ($sig -eq $sync.SelectionSignature) { return }
    $first = -not $sync.SelectionSignature
    $sync.SelectionSignature = $sig
    if ($first) { return }   # primeira leitura: nada mudou ainda
    try {
        New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
        Get-WSMergedSelection | ConvertTo-Json -Depth 5 | Set-Content -Path (Get-WSAutoSelectionPath) -Encoding UTF8
        if ($sync.UI.TweaksSavedInfo) { $sync.UI.TweaksSavedInfo.Text = "Sua seleção é salva automaticamente (" + (Get-Date).ToString('HH:mm') + ")" }
    } catch { }
}

function Restore-WSPageSelection {
    <#
    .SYNOPSIS
        Ao abrir uma tela com caixas de selecao, marca o que o usuario tinha escolhido da ultima vez.
    #>
    param([string]$Name)
    $g = $WSSelectionPageGroups[$Name]
    if (-not $g) { return }
    $sync.SelectionRestored = $true
    $sync.SelectionSignature = $null
    $saved = Read-WSAutoSelection
    if (-not $saved -or -not $saved.PSObject.Properties[$g]) { return }
    $boxes = $sync.Controls[$g]
    if (-not $boxes) { return }
    $wanted = @($saved.$g)
    foreach ($k in $boxes.Keys) { $boxes[$k].IsChecked = ($wanted -contains $k) }
    if ($g -eq 'apps' -and (Get-Command Update-WSAppCount -ErrorAction SilentlyContinue)) { Update-WSAppCount }
    if ($g -eq 'tweaks' -and (Get-Command Update-WSTweakCount -ErrorAction SilentlyContinue)) { Update-WSTweakCount }
    Write-WSLog "Seleção anterior restaurada em ${Name}: $($wanted.Count) item(ns)."
}

function Get-WSScriptCopy {
    <#
    .SYNOPSIS
        Copia do winspeed.ps1 oficial (ultima release, SHA-256 conferido) para gravar na ISO.
    #>
    param([Parameter(Mandatory)][string]$Destination)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'WINSPEED' }
    $url = 'https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/winspeed.ps1'; $hash = $null
    try {
        $rel = Invoke-RestMethod 'https://api.github.com/repos/lucilowanderley/WINSPEED/releases/latest' -Headers $headers -TimeoutSec 30
        $a = $rel.assets | Where-Object { $_.name -eq 'winspeed.ps1' } | Select-Object -First 1
        $h = $rel.assets | Where-Object { $_.name -eq 'winspeed.ps1.sha256' } | Select-Object -First 1
        if ($a) { $url = $a.browser_download_url }
        if ($h) { $hash = (([string](Invoke-RestMethod $h.browser_download_url -Headers $headers)).Trim() -split '\s+')[0].ToUpper() }
    } catch { }
    Save-WSDownload -Url $url -Path $Destination
    if ($hash -and (Get-FileHash $Destination -Algorithm SHA256).Hash -ne $hash) {
        Remove-Item $Destination -Force
        throw "O winspeed.ps1 baixado não confere com o SHA-256 oficial."
    }
}
