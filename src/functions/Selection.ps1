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
