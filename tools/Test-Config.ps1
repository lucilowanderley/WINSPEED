<#
.SYNOPSIS
    Verificacoes estaticas (rodam em qualquer sistema com PowerShell 7):
    - consistencia dos arquivos JSON de configuracao
    - scripts embutidos nos ajustes sem erros de sintaxe
    - todas as funcoes *-WS* chamadas existem
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$fail = New-Object System.Collections.Generic.List[string]
function Fail([string]$m) { $fail.Add($m) }
function Load([string]$n) { Get-Content (Join-Path $root "config/$n.json") -Raw -Encoding UTF8 | ConvertFrom-Json }

$apps = Load apps; $tweaks = Load tweaks; $toggles = Load toggles; $features = Load features
$presets = Load presets; $appx = Load appx; $dns = Load dns; $panels = Load panels

# Apps
$ids = @{}
foreach ($p in $apps.PSObject.Properties) {
    $a = $p.Value
    foreach ($f in 'name', 'category', 'description', 'winget', 'link') { if (-not $a.$f) { Fail "apps.$($p.Name): campo '$f' vazio" } }
    if ($a.novo -and [string]$a.novo -notmatch '^\d{4}-\d{2}-\d{2}$') { Fail "apps.$($p.Name): campo 'novo' deve ser aaaa-MM-dd" }
    if ($a.winget -and $ids.ContainsKey($a.winget)) { Fail "apps.$($p.Name): winget '$($a.winget)' repetido em $($ids[$a.winget])" }
    $ids[$a.winget] = $p.Name
}

# Ajustes e scripts
$validCat = 'essencial', 'privacidade', 'jogos', 'memoria', 'discos', 'janelas', 'avancado'
$allScripts = New-Object System.Collections.Generic.List[object]
foreach ($p in $tweaks.PSObject.Properties) {
    $t = $p.Value
    if ($validCat -notcontains $t.category) { Fail "tweaks.$($p.Name): categoria invalida '$($t.category)'" }
    if (-not $t.registry -and -not $t.service -and -not $t.invokeScript -and -not $t.appx) { Fail "tweaks.$($p.Name): nao faz nada" }
    if ($t.novo -and [string]$t.novo -notmatch '^\d{4}-\d{2}-\d{2}$') { Fail "tweaks.$($p.Name): campo 'novo' deve ser aaaa-MM-dd" }
    foreach ($r in @($t.registry)) {
        if (-not $r) { continue }
        foreach ($f in 'Path', 'Name', 'Type', 'Value', 'OriginalValue') { if ($null -eq $r.$f) { Fail "tweaks.$($p.Name): registro sem '$f'" } }
        if ($r.Path -notmatch '^(HKLM|HKCU|HKU|HKCR):\\') { Fail "tweaks.$($p.Name): caminho invalido $($r.Path)" }
    }
    foreach ($s in @($t.service)) { if ($s -and (-not $s.Name -or -not $s.StartupType -or -not $s.OriginalType)) { Fail "tweaks.$($p.Name): servico incompleto" } }
    foreach ($k in 'invokeScript', 'undoScript') { foreach ($s in @($t.$k)) { if ($s) { $allScripts.Add(@("tweaks.$($p.Name).$k", $s)) } } }
}
foreach ($p in $toggles.PSObject.Properties) {
    $t = $p.Value
    if ($t.type -notin 'toggle', 'combo') { Fail "toggles.$($p.Name): tipo invalido" }
    foreach ($r in @($t.registry)) {
        if ($t.type -eq 'toggle' -and $null -ne $r.DefaultState -and $r.DefaultState -notin 'true', 'false') { Fail "toggles.$($p.Name): DefaultState invalido em $($r.Name)" }
        if ($t.type -eq 'combo') { foreach ($i in $t.items) { if ($null -eq $r.Values.$i) { Fail "toggles.$($p.Name): opcao '$i' sem valor em $($r.Name)" } } }
    }
    foreach ($k in 'invokeScript', 'undoScript') { foreach ($s in @($t.$k)) { if ($s) { $allScripts.Add(@("toggles.$($p.Name).$k", $s)) } } }
}
foreach ($p in $features.PSObject.Properties) { foreach ($s in @($p.Value.invokeScript)) { if ($s) { $allScripts.Add(@("features.$($p.Name)", $s)) } } }

foreach ($p in $presets.PSObject.Properties) {
    foreach ($k in $p.Value.tweaks) { if (-not $tweaks.$k) { Fail "presets.$($p.Name): ajuste inexistente $k" } }
}
foreach ($k in $appx.recommended) { if (-not $appx.items.$k) { Fail "appx.recommended: item inexistente $k" } }
foreach ($p in $appx.items.PSObject.Properties) { if (-not $p.Value.packageId) { Fail "appx.$($p.Name): sem packageId" } }
foreach ($p in $dns.PSObject.Properties) { if (-not $p.Value.Primary -or -not $p.Value.name) { Fail "dns.$($p.Name): incompleto" } }
foreach ($p in $panels.PSObject.Properties) { if (-not $p.Value.command) { Fail "panels.$($p.Name): sem comando" } }

# Funcoes definidas no codigo-fonte
$defined = @{}
foreach ($f in Get-ChildItem (Join-Path $root 'src') -Recurse -Filter *.ps1) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
    foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $defined[$fn.Name] = $true }
}
function Test-Calls($ast, [string]$where) {
    foreach ($cmd in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $cmd.GetCommandName()
        if ($name -and $name -match '-WS' -and -not $defined.ContainsKey($name)) { Fail "${where}: funcao inexistente '$name'" }
    }
}

foreach ($s in $allScripts) {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($s[1], [ref]$null, [ref]$errors)
    if ($errors.Count) { Fail "$($s[0]): erro de sintaxe: $($errors[0].Message)" }
    Test-Calls $ast $s[0]
    # Comandos que podem esperar para sempre: use Invoke-WSProcess, Set-WSServiceState e Invoke-WSWingetPackage
    foreach ($m in [regex]::Matches($s[1], '(?m)^(?!\s*#).*(Start-Process\b.*\s-Wait\b|\bwinget(\.exe)?\s+(install|uninstall|upgrade)\b|\b(Stop|Start|Restart)-Service\b|\bCheckpoint-Computer\b)')) {
        Fail "$($s[0]): comando sem limite de tempo: $($m.Value.Trim())"
    }
}
foreach ($f in Get-ChildItem (Join-Path $root 'src') -Recurse -Filter *.ps1) {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
    if ($errors.Count) { Fail "$($f.Name): erro de sintaxe: $($errors[0].Message)" }
    Test-Calls $ast $f.Name
}

# Strings com Build-* referenciadas na tabela de paginas
$window = Get-Content (Join-Path $root 'src/ui/Window.ps1') -Raw
foreach ($m in [regex]::Matches($window, "Build = '([^']+)'")) { if (-not $defined.ContainsKey($m.Groups[1].Value)) { Fail "Window.ps1: pagina usa funcao inexistente $($m.Groups[1].Value)" } }

# XAML
try { [xml](Get-Content (Join-Path $root 'xaml/MainWindow.xaml') -Raw) | Out-Null } catch { Fail "MainWindow.xaml invalido: $($_.Exception.Message)" }

$summary = "{0} apps, {1} ajustes, {2} personalizacoes, {3} recursos, {4} apps nativos, {5} scripts verificados" -f `
    @($apps.PSObject.Properties).Count, @($tweaks.PSObject.Properties).Count, @($toggles.PSObject.Properties).Count,
    @($features.PSObject.Properties).Count, @($appx.items.PSObject.Properties).Count, $allScripts.Count
if ($fail.Count) {
    $fail | ForEach-Object { Write-Host "ERRO: $_" -ForegroundColor Red }
    throw "$($fail.Count) problema(s) encontrados."
}
Write-Host "OK: $summary" -ForegroundColor Green
