<#
.SYNOPSIS
    Teste da interface no Windows (usado no GitHub Actions).
    Carrega o winspeed.ps1 compilado sem abrir a janela de forma interativa,
    monta todas as paginas, executa as leituras (sem alterar o sistema) e
    salva capturas de tela de cada pagina em PNG.
#>
param([string]$Output = (Join-Path $PSScriptRoot '..\capturas'))

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
New-Item -Path $Output -ItemType Directory -Force | Out-Null

$code = [IO.File]::ReadAllText((Join-Path $root 'winspeed.ps1'))
$marker = $code.IndexOf('#  Ponto de entrada')
if ($marker -lt 0) { throw 'Marcador do ponto de entrada nao encontrado.' }
$prelude = $code.Substring(0, $code.LastIndexOf("`n", $marker - 3))
. ([scriptblock]::Create($prelude))

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$failures = New-Object System.Collections.Generic.List[string]

function Wait-UI([int]$Milliseconds = 300) {
    $end = (Get-Date).AddMilliseconds($Milliseconds)
    do {
        $sync.Form.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
        Update-WSUi
        Start-Sleep -Milliseconds 40
    } while ((Get-Date) -lt $end)
}

function Wait-Jobs([int]$TimeoutSeconds = 120) {
    $end = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($sync.Jobs.Count -gt 0 -and (Get-Date) -lt $end) { Wait-UI 200 }
    if ($sync.Jobs.Count -gt 0) { $failures.Add("Tarefas nao terminaram: " + (($sync.Jobs | ForEach-Object Name) -join ', ')) }
}

function Save-Shot([string]$Name) {
    Wait-UI 400
    $w = [int]$sync.Form.ActualWidth; $h = [int]$sync.Form.ActualHeight
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $dv = New-Object System.Windows.Media.DrawingVisual
    $dc = $dv.RenderOpen()
    $rect = New-Object System.Windows.Rect(0, 0, $w, $h)
    $dc.DrawRectangle($sync.Form.Resources['BgBrush'], $null, $rect)
    $dc.DrawRectangle((New-Object System.Windows.Media.VisualBrush($sync.UI.RootBorder)), $null, $rect)
    $dc.Close()
    $rtb.Render($dv)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $file = Join-Path $Output "$Name.png"
    $fs = [IO.File]::Create($file); $enc.Save($fs); $fs.Close()
    Write-Host "Captura: $file"
}

# Erros registrados como ERROR no log contam como falha
$sync.TestErrors = New-Object System.Collections.ArrayList

Initialize-WSRunspacePool
$window = Initialize-WSWindow
$window.WindowStartupLocation = 'Manual'
$window.Left = 0; $window.Top = 0
$window.Width = 1280; $window.Height = 820
$window.ShowActivated = $false
$window.Show()

Set-WSTheme -Theme Dark
foreach ($name in $WSPages.Keys) {
    $sync.UI[$WSPages[$name].Nav].IsChecked = $true
    if ($name -eq 'Home') { Show-WSPage -Name Home }
    Wait-Jobs 180
    if (-not $sync.Pages[$name]) { $failures.Add("Pagina $name nao foi criada") }
    Save-Shot ("{0:D2}-{1}" -f ([array]::IndexOf(@($WSPages.Keys), $name) + 1), $name)
}

# Pesquisa e filtros
$sync.UI.NavApps.IsChecked = $true
$sync.UI.SearchBox.Text = 'navegador'
Wait-UI 300
$visible = @($sync.Filter['Apps'] | Where-Object { $_.Container.Visibility -eq 'Visible' }).Count
Write-Host "Pesquisa 'navegador': $visible apps visiveis"
if ($visible -lt 5) { $failures.Add("Pesquisa por 'navegador' mostrou so $visible apps") }
Save-Shot '20-Apps-pesquisa'
$sync.UI.SearchBox.Text = ''

# Perfil de ajustes
$sync.UI.NavTweaks.IsChecked = $true
Set-WSPreset -Name 'Recomendado'
$checked = (Get-WSChecked -Group tweaks).Count
if ($checked -lt 5) { $failures.Add("Perfil Recomendado marcou so $checked ajustes") }
Save-Shot '21-Ajustes-perfil'

# Exportacao da selecao
$sel = Get-WSSelection
if (@($sel.tweaks).Count -ne $checked) { $failures.Add('Exportacao nao refletiu a selecao de ajustes') }

# Tema claro
Set-WSTheme -Theme Light
$sync.UI.NavHome.IsChecked = $true
Save-Shot '30-Inicio-claro'
$sync.UI.NavApps.IsChecked = $true
Save-Shot '31-Apps-claro'
$sync.UI.NavTweaks.IsChecked = $true
Save-Shot '32-Ajustes-claro'
Set-WSTheme -Theme Dark

# Registro aberto
Switch-WSLogPanel
$sync.UI.NavHome.IsChecked = $true
Save-Shot '40-Registro'

# Leituras usadas pela interface (nao alteram o sistema)
foreach ($check in @(
        @{ N = 'Get-WSSystemInfo'; S = { Get-WSSystemInfo } },
        @{ N = 'Get-WSAllToggleStates'; S = { Get-WSAllToggleStates } },
        @{ N = 'Get-WSStartupItems'; S = { Get-WSStartupItems } },
        @{ N = 'Get-WSInstalledAppx'; S = { Get-WSInstalledAppx } },
        @{ N = 'Measure-WSCleanup'; S = { Measure-WSCleanup } },
        @{ N = 'Test-WSDNSLatency'; S = { Test-WSDNSLatency } })) {
    try {
        $r = & $check.S
        Write-Host ("{0}: OK ({1})" -f $check.N, (($r | ConvertTo-Json -Depth 2 -Compress) -replace '(.{300}).+', '$1...'))
    } catch {
        $failures.Add("$($check.N): $($_.Exception.Message)")
    }
}

$logText = $sync.UI.LogBox.Text
$window.Close()
$sync.RunspacePool.Close()

$errorsInLog = @($logText -split "`n" | Where-Object { $_ -match '\] ERROR ' })
foreach ($e in $errorsInLog) { $failures.Add("Log: $e") }
Set-Content -Path (Join-Path $Output 'registro.txt') -Value $logText -Encoding UTF8

if ($failures.Count) {
    $failures | ForEach-Object { Write-Host "FALHA: $_" -ForegroundColor Red }
    exit 1
}
Write-Host "Teste de interface concluido sem falhas." -ForegroundColor Green
