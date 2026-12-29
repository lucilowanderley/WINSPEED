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

# Tamanho da janela em telas de notebook (area util ja sem a barra de tarefas, em unidades do WPF)
foreach ($t in @(
        @{ N = '1920x1080 a 100%'; W = 1920; H = 1032; S = 1 }, @{ N = '1920x1080 a 150%'; W = 1280; H = 672; S = 1 },
        @{ N = '1366x768 a 100%'; W = 1366; H = 720; S = 1 }, @{ N = '1366x768 a 125%'; W = 1092.8; H = 566.4; S = 1 },
        @{ N = '1366x768 a 150%'; W = 910.7; H = 464; S = 0.82 }, @{ N = '1024x768 a 100%'; W = 1024; H = 720; S = 0.98 })) {
    $f = Get-WSWindowFit -AreaWidth $t.W -AreaHeight $t.H
    Write-Host ("Janela em {0}: {1:N0} x {2:N0}, escala {3:N2}" -f $t.N, $f.Width, $f.Height, $f.Scale)
    if ($f.Width -gt $t.W -or $f.Height -gt $t.H -or $f.MinWidth -gt $f.Width -or $f.MinHeight -gt $f.Height) { $failures.Add("Janela nao cabe em $($t.N)") }
    if ([Math]::Abs($f.Scale - $t.S) -gt 0.01) { $failures.Add("Escala errada em $($t.N): $($f.Scale)") }
}
# Abertura real no monitor do executor: a janela inteira fica dentro da area util
$window.ShowActivated = $false
$window.Show()
Wait-UI 500
$area = Get-WSScreenArea
$desc = "janela $($window.Left),$($window.Top) $($window.ActualWidth) x $($window.ActualHeight); area util $area; tela $([System.Windows.SystemParameters]::PrimaryScreenWidth) x $([System.Windows.SystemParameters]::PrimaryScreenHeight)"
Write-Host "Abertura: $desc"
if ($window.Left -lt $area.Left - 1 -or $window.Top -lt $area.Top - 1 -or $window.Left + $window.ActualWidth -gt $area.Right + 1 -or $window.Top + $window.ActualHeight -gt $area.Bottom + 1) { $failures.Add("Janela abriu fora da tela: $desc") }
# Maximizada nao pode passar da area util (o conteudo tem margem de 7 para a borda que sobra)
$window.WindowState = 'Maximized'
Wait-UI 500
$p1 = $sync.UI.RootBorder.PointToScreen((New-Object System.Windows.Point(0, 0)))
$p2 = $sync.UI.RootBorder.PointToScreen((New-Object System.Windows.Point($sync.UI.RootBorder.ActualWidth, $sync.UI.RootBorder.ActualHeight)))
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
Write-Host "Maximizada: conteudo de $p1 a $p2; area util $wa"
if ($p1.X -lt $wa.Left - 1 -or $p1.Y -lt $wa.Top - 1 -or $p2.X -gt $wa.Right + 1 -or $p2.Y -gt $wa.Bottom + 1) { $failures.Add("Maximizada passa da area util: $p1 a $p2, area $wa") }
$window.WindowState = 'Normal'
# Telas pequenas simuladas: capturas para conferir se nada fica cortado
foreach ($t in @(@{ N = '1366x768-125'; W = 1092; H = 566 }, @{ N = '1366x768-150'; W = 910; H = 464 })) {
    Set-WSWindowFit -Area (New-Object System.Windows.Rect(0, 0, $t.W, $t.H))
    $window.Width = $t.W; $window.Height = $t.H
    Wait-UI 300
    if ($window.ActualWidth -gt $t.W + 1 -or $window.ActualHeight -gt $t.H + 1) { $failures.Add("Janela maior que a tela $($t.N): $($window.ActualWidth) x $($window.ActualHeight)") }
    foreach ($pg in 'Home', 'Apps', 'Tweaks') {
        $sync.UI[$WSPages[$pg].Nav].IsChecked = $true
        if ($pg -eq 'Home') { Show-WSPage -Name Home }
        Wait-Jobs 180
        Save-Shot "00-Tela-$($t.N)-$pg"
    }
    Show-WSRestartPanel
    Save-Shot "00-Tela-$($t.N)-Reiniciar"
    Hide-WSRestartPanel
}
$sync.UI.NavHome.IsChecked = $true

# O resto do teste usa o tamanho normal
Set-WSWindowFit -Area (New-Object System.Windows.Rect(0, 0, 1920, 1040))
$window.Left = 0; $window.Top = 0
$window.Width = 1280; $window.Height = 820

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

# ISO: lista de bloatware escolhivel
$sync.UI.NavIso.IsChecked = $true
Wait-UI 300
$nIsoAppx = @($sync.Controls['isoappx'].Values | Where-Object { $_.IsChecked }).Count
if ($sync.Controls['isoappx'].Count -lt 20 -or $nIsoAppx -lt 5) { $failures.Add("Lista de bloatware da ISO: $nIsoAppx de $($sync.Controls['isoappx'].Count)") }
$sync.Pages['Iso'].Scroll.ScrollToVerticalOffset(560)
Save-Shot '33-Iso-bloatware'

# ISO: ajustes, personalizacoes e apps do primeiro login + importar perfil
foreach ($g in 'isotweaks', 'isotoggles', 'isoapps') { if (-not $sync.Controls[$g] -or $sync.Controls[$g].Count -lt 5) { $failures.Add("ISO sem o grupo $g") } }
$tmpProf = Join-Path $env:TEMP 'ws-perfil-iso.json'
$tw2 = @($sync.Controls['isotweaks'].Keys | Select-Object -First 3)
$ap2 = @($sync.Controls['isoapps'].Keys | Select-Object -First 2)
$tg2 = @($sync.Controls['isotoggles'].Keys | Select-Object -First 1)[0]
$ax2 = @($sync.Controls['isoappx'].Keys | Select-Object -First 4)
$profObj = [ordered]@{ perfil = 'Teste ISO'; tweaks = $tw2; apps = $ap2; appx = $ax2; toggles = @{ $tg2 = $true }; tema = 'Light' }
[IO.File]::WriteAllText($tmpProf, ($profObj | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
Import-WSIsoProfile -Path $tmpProf
$isoJson = Get-WSIsoSelectionJson | ConvertFrom-Json
Write-Host "ISO selecao: $($sync.UI.IsoSelInfo.Text)"
if (@($isoJson.tweaks).Count -ne 3 -or @($isoJson.apps).Count -ne 2 -or @($isoJson.appx).Count -ne 4) { $failures.Add("ISO perfil importado errado: $(@($isoJson.tweaks).Count)/$(@($isoJson.apps).Count)/$(@($isoJson.appx).Count)") }
if (-not $isoJson.toggles -or -not $isoJson.toggles.$tg2) { $failures.Add('ISO: personalizacao do perfil nao veio') }
if ($isoJson.perfil -ne 'Teste ISO' -or $isoJson.tema -ne 'Light') { $failures.Add('ISO: nome/tema do perfil') }
if (-not $sync.Controls['iso']['MySelection'].IsChecked -or $sync.UI.IsoFirstPanel.Visibility -ne 'Visible') { $failures.Add('ISO: importar perfil nao ligou a opcao') }
$sync.Controls['isoapps'][$ap2[0]].IsChecked = $false
if (@((Get-WSIsoSelectionJson | ConvertFrom-Json).apps).Count -ne 1) { $failures.Add('ISO: desmarcar app nao refletiu') }
foreach ($b in @($sync.UI.IsoFirstPanel.Child.Children | Where-Object { $_ -is [System.Windows.Controls.StackPanel] })) {
    if ($b.Children.Count -eq 2 -and $b.Children[0] -is [System.Windows.Controls.Button] -and "$($b.Children[0].Tag)" -match 'UniformGrid') { $b.Children[0].Tag.Visibility = 'Visible' }
}
Wait-UI 300
$sync.UI.IsoFirstPanel.BringIntoView()
Wait-UI 300
Save-Shot '46-Iso-primeiro-login'
if ((Get-WSIsoUsbScheme) -ne 'MBR') { $failures.Add('Pendrive deveria ser MBR por padrao') }
$sync.ScriptDir = $root
. ([scriptblock]::Create((Get-WSModuleText -Name clone)))
if ((Get-Content (Join-Path $root 'winspeed.ps1') -Raw) -match 'Win32_ShadowCopy|PEFirmwareType') { $failures.Add('Codigo do clone voltou para o winspeed.ps1') }
$cmdTxt = Get-WSCloneRestoreCmd
if ($cmdTxt -match '[^\x00-\x7F]' -or $cmdTxt -notmatch 'PEFirmwareType' -or $cmdTxt -notmatch 'APAGAR') { $failures.Add('Script RESTAURAR-CLONE invalido') }
$est = Get-WSCloneEstimate
Write-Host ("Clone estimado: usado {0}, wim {1}, edicao {2}, dominio {3}" -f (Format-WSSize $est.Used), (Format-WSSize $est.Wim), $est.EditionId, $est.Domain)
if ($est.Used -le 1GB) { $failures.Add('Estimativa do clone sem dados') }
Remove-Item $tmpProf -Force -ErrorAction SilentlyContinue

# Painel de reiniciar/desligar (so abre, nao executa nada)
$sync.RestartNeeded = $true
Wait-UI 300
Show-WSRestartPanel
Save-Shot '35-Reiniciar'
if ($sync.UI.RestartOptions.Children.Count -ne 4) { $failures.Add('Painel de reiniciar sem as 4 opcoes') }
Hide-WSRestartPanel
$sync.RestartNeeded = $false

# Disco com risco (dados simulados) para ver o aviso e os botoes de correcao
$sync.UI.NavHardware.IsChecked = $true
Wait-Jobs
$fakeDisk = [pscustomobject]@{ Volumes = [string[]]@('E:'); IsSystem = $false; Trend = 'subiu 12 desde 01/12/2026'; Number = 2; Name = 'ST375064 0NS'; Media = 'HD (disco rígido) externo (USB)'; Bus = 'USB'; SizeGB = 699; Health = 'Healthy'; State = 'warn'; Reasons = '154 erro(s) de leitura/gravação não corrigidos'; Temp = 46; TempMax = $null; Life = $null; Hours = 45282; Cycles = 1679; Errors = 154; Firmware = '0225'; Serial = 'X' }
$sync.UI.HwDisks.Children.Clear()
$fg = New-WSUniformGrid -Columns 2 -MinItemWidth 380
[void]$fg.Children.Add((New-WSDiskCard -Disk $fakeDisk))
$noLetter = $fakeDisk.PSObject.Copy(); $noLetter.Volumes = [string[]]@(); $noLetter | Add-Member -NotePropertyName MountNote -NotePropertyValue 'A partição existe, mas está sem letra de unidade.' -Force
[void]$fg.Children.Add((New-WSDiskCard -Disk $noLetter))
[void]$sync.UI.HwDisks.Children.Add($fg)
Save-Shot '36-Disco-risco'
$sync.UI.NavHome.IsChecked = $true

# Atualizacoes pendentes (lista real do executor)
$sync.UI.NavUpdates.IsChecked = $true
Wait-UI 300
Update-WSPendingUpdateList
Wait-Jobs -TimeoutSeconds 300
Save-Shot '37-Atualizacoes-pendentes'
$sync.UI.NavHome.IsChecked = $true

# Remover bloatware pelo mesmo caminho da interface (diagnostico)
$sync.UI.NavBloat.IsChecked = $true
Wait-Jobs
$ak = @($sync.Controls['appx'].Keys | Sort-Object | Select-Object -First 3)
$before = $sync.LogText.ToString().Length
Start-WSJob -Name "Teste remover appx" -Arguments @{ Keys = [string[]]$ak } -ScriptBlock { param($Keys) Remove-WSAppxList -Keys $Keys } | Out-Null
Wait-Jobs
$tail = $sync.LogText.ToString().Substring([Math]::Min($before, $sync.LogText.ToString().Length))
Write-Host "LOG REMOVER APPX ($($ak -join ',')):"; Write-Host $tail
if ($tail -notmatch 'Removendo') { $failures.Add('Remover bloatware nao executou a remocao') }
$sync.UI.NavHome.IsChecked = $true

# Teste de velocidade pela interface
$sync.UI.NavNetwork.IsChecked = $true
Wait-UI 500
New-Item -Path (Join-Path $sync.dir 'speedtest') -ItemType Directory -Force | Out-Null
Set-Content -Path (Join-Path $sync.dir 'speedtest\licenca-aceita.txt') -Value 'teste'
try { $srv = @(Get-WSSpeedServers); Write-Host "Servidores Speedtest: $(($srv | Select-Object -First 5 | ForEach-Object { "$($_.Id) $($_.Name)" }) -join ' ; ')" } catch { $failures.Add("Speedtest servidores: $($_.Exception.Message)") }
Start-WSSpeedTest
Wait-UI 9000
Save-Shot '39-Velocidade-andamento'
Wait-Jobs -TimeoutSeconds 90
Save-Shot '39-Velocidade'
Write-Host ("Velocidade: ping {0} | baixar {1} | carregar {2} | {3}" -f $sync.UI.SpeedPing.Text, $sync.UI.SpeedDown.Text, $sync.UI.SpeedUp.Text, $sync.UI.SpeedNote.Text)
if ($sync.UI.SpeedNote.Text -notmatch 'Ookla|Speedtest|-') { Write-Host 'Aviso: Speedtest nao foi usado' }
try { $cf = Invoke-WSSpeedTest -Engine cloudflare -Seconds 4; Write-Host "Cloudflare: $($cf.Ping) ms $($cf.Down)/$($cf.Up) Mbps" } catch { $failures.Add("Cloudflare: $($_.Exception.Message)") }
if ($sync.UI.SpeedDown.Text -notmatch 'Mbps') { $failures.Add("Teste de velocidade sem resultado: $($sync.UI.SpeedPhase.Text)") }
$sync.UI.NavHome.IsChecked = $true

# Selecao salva automaticamente e restaurada
$sync.UI.NavTweaks.IsChecked = $true
Wait-UI 2500
$tw = $sync.Controls['tweaks']
$k1 = @($tw.Keys | Where-Object { $_ -ne 'TweakRestorePoint' } | Sort-Object)[0]
foreach ($k in $tw.Keys) { $tw[$k].IsChecked = $false }
$tw[$k1].IsChecked = $true
$sync.LastSelSave = $null
Wait-UI 2500
$sync.LastSelSave = $null
Wait-UI 500
$saved = Read-WSAutoSelection
if (-not $saved -or @($saved.tweaks) -notcontains $k1) { $failures.Add("Selecao nao foi salva automaticamente ($k1)") } else { Write-Host "Selecao salva: $(@($saved.tweaks) -join ',')" }
$tw[$k1].IsChecked = $false
Restore-WSPageSelection -Name Tweaks
if (-not $tw[$k1].IsChecked) { $failures.Add('Selecao salva nao foi restaurada') }
Save-Shot '38-Ajustes-salvar'
foreach ($shot in @(@('39-Ajustes-memoria-discos', 'TweakMemStoreApps'), @('40-Ajustes-janelas', 'TweakMenuDelay'))) {
    $pos = $tw[$shot[1]].TransformToAncestor($sync.Pages['Tweaks'].Body).Transform((New-Object System.Windows.Point(0, 0)))
    $sync.Pages['Tweaks'].Scroll.ScrollToVerticalOffset([Math]::Max(0, $pos.Y - 90))
    Save-Shot $shot[0]
}
$sync.UI.NavHome.IsChecked = $true

# Escanear o PC e salvar perfil (caixas de dialogo respondidas automaticamente)
$origMsg = ${function:Show-WSMessage}
$script:ultimaMsg = ''
function Show-WSMessage { param($Message, $Title, $Buttons, $Icon) $script:ultimaMsg = $Message; 'Yes' }
try {
    $tsK = 'TweakPreventDeviceMetadataFromNetwork'
    Write-Host "Estado $tsK antes: $(Get-WSTweakState -Key $tsK)"
    Invoke-WSTweak -Key $tsK
    $st1 = Get-WSTweakState -Key $tsK
    Invoke-WSTweak -Key $tsK -Undo
    $st2 = Get-WSTweakState -Key $tsK
    Write-Host "Estado $tsK aplicado=$st1 desfeito=$st2"
    if ($st1 -ne 'aplicado' -or $st2 -ne 'nao') { $failures.Add("Get-WSTweakState errado: $st1 / $st2") }
    $sync.UI.NavSettings.IsChecked = $true
    Wait-UI 800
    Start-WSPcScan -SaveAs 'Perfil teste'
    Wait-Jobs -TimeoutSeconds 300
    Wait-UI 500
    Write-Host "SCAN: $($sync.UI.ScanSummary.Text)"
    Write-Host "MSG: $script:ultimaMsg"
    $pf = @(Get-WSProfiles)
    Write-Host ("Perfis: " + (($pf | ForEach-Object { "$($_.Name) [$($_.Origin)] $($_.Counts)" }) -join ' ; '))
    if (-not ($pf | Where-Object { $_.Name -eq 'Perfil teste' -and $_.Origin -eq 'escaneamento' })) { $failures.Add('Perfil do escaneamento nao foi salvo') }
    else {
        $pj = Get-Content -LiteralPath ($pf | Where-Object Name -eq 'Perfil teste').Path -Raw | ConvertFrom-Json
        Write-Host "Perfil json: tema=$($pj.tema) tweaks=$(@($pj.tweaks).Count) appx=$(@($pj.appx).Count) features=$(@($pj.features) -join ',') toggles=$(@($pj.toggles.PSObject.Properties).Count)"
        if (-not $pj.tema -or @($pj.toggles.PSObject.Properties).Count -eq 0) { $failures.Add('Perfil sem tema ou personalizacoes') }
    }
    $sync.UI.ProfileName.Text = 'Selecao teste'
    Save-WSSelectionProfile
    if (@(Get-WSProfiles).Count -lt 2) { $failures.Add('Perfil da selecao nao foi salvo') }
    Save-Shot '41-Perfis'
    $sync.UI.NavTweaks.IsChecked = $true
    Wait-UI 800
    $vis = @($sync.Markers['tweaks'].Values | Where-Object { $_.Visibility -eq 'Visible' }).Count
    Write-Host "Selos visiveis em Ajustes: $vis"
    if ($vis -eq 0) { $failures.Add('Selos de ajustes aplicados nao apareceram') }
    Save-Shot '42-Ajustes-escaneados'
    $sync.UI.NavRepair.IsChecked = $true
    Wait-Jobs -TimeoutSeconds 120
    Wait-UI 800
    Write-Host "Selos de recursos: $(@($sync.Markers['features'].Values | Where-Object { $_.Visibility -eq 'Visible' }).Count)"
} catch { $failures.Add("Escanear/perfil: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)") }
finally { ${function:Show-WSMessage} = $origMsg }
$sync.UI.NavHome.IsChecked = $true

# Instalacao de dispositivo proibida por politica (codigo 28)
try {
    $rk = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions'
    New-Item -Path "$rk\DenyDeviceIDs" -Force | Out-Null
    Set-ItemProperty $rk -Name DenyDeviceIDs -Value 1 -Type DWord
    Set-ItemProperty "$rk\DenyDeviceIDs" -Name 1 -Value 'SWC\WS_TESTE_VOICECLARITY' -Type String
    Set-ItemProperty "$rk\DenyDeviceIDs" -Name 2 -Value 'USB\VID_FFFF' -Type String
    $b = Get-WSDeviceInstallBlock -InstanceId 'SWD\X\1' -HardwareIds @('SWC\WS_TESTE_VOICECLARITY')
    $b2 = Get-WSDeviceInstallBlock -InstanceId 'SWD\Y\1' -HardwareIds @('SWC\OUTRO')
    Write-Host "Politica: bloqueado=$($b.Blocked) ($($b.Reasons -join ';')) outro=$($b2.Blocked)"
    if (-not $b.Blocked -or $b2.Blocked) { $failures.Add('Get-WSDeviceInstallBlock errado') }
    $bak = Clear-WSDeviceInstallBlock -Block $b -InstanceId 'SWD\X\1' -HardwareIds @('SWC\WS_TESTE_VOICECLARITY')
    $left = @(Get-WSPolicyList 'DenyDeviceIDs')
    Write-Host "Depois de liberar: $($left -join ',') backup=$(Test-Path $bak)"
    if ($left -contains 'SWC\WS_TESTE_VOICECLARITY' -or $left -notcontains 'USB\VID_FFFF' -or -not (Test-Path $bak)) { $failures.Add('Clear-WSDeviceInstallBlock errado') }
    $any = Get-CimInstance Win32_PnPEntity | Where-Object { $_.PNPDeviceID -like 'PCI\*' } | Select-Object -First 1
    $si = Get-WSSetupApiInfo -InstanceId $any.PNPDeviceID
    Write-Host "SetupApi $($any.PNPDeviceID): driver=$($si.DriverName) inf=$($si.Inf) politica=$($si.PolicyBlocked)"
    # Lista de ignorados
    Add-WSIgnoredDevice -InstanceId 'SWD\WS\TESTE' -Name 'Teste'
    $ig = @(Get-WSIgnoredDevices)
    Write-Host "Ignorados: $(($ig | ForEach-Object Id) -join ',')"
    if (-not ($ig | Where-Object Id -eq 'SWD\WS\TESTE')) { $failures.Add('Ignorar dispositivo nao gravou') }
    Clear-WSIgnoredDevices
    $pd = @(Get-WSProblemDevices)
    Write-Host "Problemas: $(($pd | ForEach-Object { "$($_.Name) [$($_.Code)] swc=$($_.SoftwareComponent)" }) -join '; ')"
    # Funcoes que rodam em segundo plano nao podem depender de variaveis do script
    $ps = [PowerShell]::Create(); $ps.RunspacePool = $sync.RunspacePool
    [void]$ps.AddScript('(Get-WSDeviceInstallBlock -InstanceId X -HardwareIds @("Y")).Blocked; Get-WSEfiGuid; (Get-WSSmartNames)[5]')
    $bg = $ps.Invoke(); Write-Host "Em segundo plano: $($bg -join ' | ') erros: $($ps.Streams.Error -join ';')"
    if ($ps.Streams.Error.Count) { $failures.Add("Funcao falha em segundo plano: $($ps.Streams.Error[0])") }
} catch { $failures.Add("Politica de dispositivos: $($_.Exception.Message)") }
finally { Remove-Item 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall' -Recurse -Force -ErrorAction SilentlyContinue }

# Discos (SMART detalhado), memoria, BIOS, inicializacao e clone
try {
    $sm = Get-WSSmartAttributes
    Write-Host "SMART: $(@($sm.Keys).Count) disco(s) com atributos"
    foreach ($d in @(Get-WSDiskHealth)) { Write-Host "Disco $($d.Number) $($d.Name) [$($d.State)] $($d.Reasons) | SMART: $(($d.Smart.Keys | ForEach-Object { "$_=$($d.Smart[$_])" }) -join '; ') | Diag: $(@($d.Diagnosis) -join ' / ')" }
    $fake = [pscustomobject]@{ Media = 'SSD'; Life = 0; Errors = 0; Trend = $null; Hours = 87018; Temp = 29; Health = 'Healthy' }
    $dg = Get-WSDiskDiagnosis -Disk $fake -Smart @{ 5 = @{ Raw = 0 }; 197 = @{ Raw = 0 } }
    Write-Host "Diag SSD gasto: $($dg.Level) - $($dg.Text[0])"
    if ($dg.Level -ne 'bad' -or $dg.Text[0] -notmatch 'Desgaste') { $failures.Add('Diagnostico de SSD gasto errado') }
    $fake2 = [pscustomobject]@{ Media = 'HD'; Life = 100; Errors = 2; Trend = 'não aumentou desde 19/12/2026'; Hours = 72692; Temp = 32; Health = 'Healthy' }
    $dg2 = Get-WSDiskDiagnosis -Disk $fake2 -Smart @{ 5 = @{ Raw = 0 }; 197 = @{ Raw = 0 }; 198 = @{ Raw = 0 } }
    Write-Host "Diag HD erro antigo: $($dg2.Level) - $($dg2.Text[0])"
    if ($dg2.Text[0] -notmatch 'indica defeito') { $failures.Add('Diagnostico de erro antigo errado') }
    $mt = @(Get-WSMemoryTop)
    Write-Host ("Memoria top: " + (($mt | Select-Object -First 5 | ForEach-Object { "$($_.Name)=$(Format-WSSize $_.Bytes)" }) -join '; '))
    if ($mt.Count -lt 3) { $failures.Add('Get-WSMemoryTop vazio') }
    $hwi = Get-WSHardwareInfo
    Write-Host "RAM: $(($hwi.RAM.Keys | ForEach-Object { "$_=$($hwi.RAM[$_])" }) -join '; ')"
    Write-Host "GPU: $((@($hwi.GPU) | ForEach-Object Name) -join ' | ')"
    $bu = Find-WSBiosUpdate
    Write-Host "BIOS: $($bu.BiosInfo.Vendor) $($bu.BiosInfo.Model) $($bu.BiosInfo.Version) $($bu.BiosInfo.Date) | $($bu.SupportUrl) | catalogo=$($bu.CatalogDriver.Title) | $($bu.Note)"
    $fb = Backup-WSFullSystem -Destination 'C:\ws_backup_teste'
    Write-Host "Backup completo: $($fb.DriverCount) drivers; arquivos: $((Get-ChildItem C:\ws_backup_teste -Recurse -File | Measure-Object).Count)"
    if (-not (Test-Path 'C:\ws_backup_teste\BIOS\bios-e-placa.txt') -or -not (Test-Path 'C:\ws_backup_teste\dispositivos.csv')) { $failures.Add('Backup completo incompleto') }
    $bl = Get-WSBootLayout
    Write-Host "Boot: uefi=$($bl.Uefi) windows=$($bl.WindowsDisk) boot=$($bl.BootDisk) mesmo=$($bl.BootOnWindowsDisk) local=$([bool]$bl.LocalBootPartition)"
    Write-Host ("Seguranca upgrade: " + ((@(Test-WSUpgradeSafety) | ForEach-Object { "[$($_.Level)] $($_.Text)" }) -join ' || '))
    # Clone de verdade entre dois discos virtuais
    $v1 = 'C:\ws_clone_a.vhdx'; $v2 = 'C:\ws_clone_b.vhdx'
    Remove-Item $v1, $v2 -Force -ErrorAction SilentlyContinue
    "create vdisk file=$v1 maximum=64 type=expandable`nattach vdisk`nconvert gpt`ncreate partition primary`nformat fs=ntfs quick label=ORIGEM`nassign letter=Q" | Set-Content C:\ws_dp1.txt -Encoding ASCII
    & diskpart.exe /s C:\ws_dp1.txt | Out-Null
    Set-Content 'Q:\prova.txt' 'clone WINSPEED ok'
    "create vdisk file=$v2 maximum=80 type=expandable`nattach vdisk" | Set-Content C:\ws_dp2.txt -Encoding ASCII
    & diskpart.exe /s C:\ws_dp2.txt | Out-Null
    $srcN = (Get-Partition -DriveLetter Q).DiskNumber
    $tg = @(Get-WSCloneTargets -Source $srcN)
    Write-Host ("Destinos: " + (($tg | ForEach-Object { "$($_.Number) $($_.Name) $($_.SizeGB)GB bloq=$($_.Blocked)" }) -join ' ; '))
    $dstN = ($tg | Where-Object { -not $_.Blocked -and $_.SizeGB -lt 1 } | Select-Object -First 1).Number
    $cr = Invoke-WSDiskClone -Source $srcN -Target $dstN
    Write-Host "Clone: ok=$($cr.CloneOk) erro=$($cr.CloneError) ruim=$($cr.BadMB) MB em $($cr.Minutes) min"
    "select vdisk file=$v1`ndetach vdisk" | Set-Content C:\ws_dp3.txt -Encoding ASCII
    & diskpart.exe /s C:\ws_dp3.txt | Out-Null
    Set-Disk -Number $dstN -IsOffline $false
    Start-Sleep 2
    $vol = Get-Partition -DiskNumber $dstN | Where-Object { $_.Type -eq 'Basic' } | Select-Object -First 1
    if (-not $vol.DriveLetter -or [string]$vol.DriveLetter -eq "`0") { $vol | Add-PartitionAccessPath -AssignDriveLetter; $vol = Get-Partition -DiskNumber $dstN -PartitionNumber $vol.PartitionNumber }
    $txt = Get-Content ("{0}:\prova.txt" -f $vol.DriveLetter) -ErrorAction SilentlyContinue
    Write-Host "Arquivo no clone: $txt"
    if (-not $cr.CloneOk -or $txt -ne 'clone WINSPEED ok') { $failures.Add('Clone de disco falhou') }
    $rs = Reset-WSDiskFull -Number $dstN
    $after = Get-Partition -DiskNumber $dstN | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -ne "`0" } | Select-Object -First 1
    Write-Host "Reescrita: ok=$($rs.ResetOk) erro=$($rs.ResetError) letra=$($rs.Letter) arquivo antigo existe=$(Test-Path ("{0}:\prova.txt" -f $after.DriveLetter))"
    if (-not $rs.ResetOk -or -not $after -or (Test-Path ("{0}:\prova.txt" -f $after.DriveLetter))) { $failures.Add('Reescrever disco falhou') }
    $ck = Invoke-WSChkdsk -Arguments "$env:SystemDrive /scan"
    Write-Host "chkdsk codigo=$($ck.ExitCode): $(($ck.Lines | Select-Object -Last 4) -join ' | ')"
    if ($ck.ExitCode -eq 99) { $failures.Add('chkdsk recusou o comando') }
    "select vdisk file=$v2`ndetach vdisk" | Set-Content C:\ws_dp4.txt -Encoding ASCII
    & diskpart.exe /s C:\ws_dp4.txt | Out-Null
} catch { $failures.Add("Discos/BIOS/clone: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)") }
$sync.UI.NavHardware.IsChecked = $true
Wait-Jobs -TimeoutSeconds 180
Wait-UI 1500
Save-Shot '43-Hardware-diagnostico'
$sync.UI.NavDrivers.IsChecked = $true
Wait-Jobs -TimeoutSeconds 120
Wait-UI 1500
Save-Shot '44-Drivers-bios'
$sync.UI.NavHome.IsChecked = $true

# Apps: inventario completo e botao individual
try {
    $inv = Get-WSAppInventory
    Write-Host "Inventario: catalogo=$(@($inv.CatalogInstalled) -join ',') | outros=$(@($inv.OtherPrograms).Count): $((@($inv.OtherPrograms) | Select-Object -First 6 | ForEach-Object Name) -join '; ')"
    if (@($inv.OtherPrograms).Count -lt 3) { $failures.Add('Lista de outros programas vazia') }
    $sync.UI.NavApps.IsChecked = $true
    Wait-UI 500
    Update-WSAppInventory -ShowOthers
    Wait-Jobs -TimeoutSeconds 240
    Wait-UI 1000
    Write-Host "Botoes individuais: $(@($sync.AppActionButtons.Keys).Count); outros na tela: $($sync.UI.OtherPrograms.Children.Count)"
    if ($sync.UI.OtherPrograms.Children.Count -lt 2) { $failures.Add('Outros programas nao apareceram na tela Apps') }
    Save-Shot '45-Apps-instalados'
} catch { $failures.Add("Apps inventario: $($_.Exception.Message)") }
$sync.UI.NavHome.IsChecked = $true

# Instalacao de apps: nao fica presa (programa parado, programa que o instalador deixa aberto, disputa com a deteccao)
try {
    $ti = Get-Date
    $r1 = Invoke-WSPackageTool -FilePath 'cmd.exe' -Arguments @('/c', 'start /b ping.exe -n 45 127.0.0.1 >nul & exit 7')
    $s1 = [int]((Get-Date) - $ti).TotalSeconds
    if ($r1.ExitCode -ne 7 -or $s1 -gt 20) { $failures.Add("Instalador que deixa um programa aberto: codigo $($r1.ExitCode) em $s1 s") }
    $ti = Get-Date
    $r2 = Invoke-WSPackageTool -FilePath 'powershell.exe' -Arguments @('-NoProfile', '-Command', 'Start-Sleep 90') -StallSeconds 8
    $s2 = [int]((Get-Date) - $ti).TotalSeconds
    if (-not $r2.Stalled -or $s2 -gt 60) { $failures.Add("Programa parado nao foi encerrado ($s2 s)") }
    $ti = Get-Date
    $sync.Busy = $true
    try { $r3 = Invoke-WSPackageTool -FilePath 'ping.exe' -Arguments @('-n', '45', '127.0.0.1') -Yield } finally { $sync.Busy = $false }
    $s3 = [int]((Get-Date) - $ti).TotalSeconds
    if (-not $r3.Yielded -or $s3 -gt 15) { $failures.Add("Deteccao de apps nao cedeu a vez ($s3 s)") }
    $sync.LowMemory = $true
    $ti = Get-Date
    $r4 = Invoke-WSApps -Keys @('notepadplus') -Action install
    $s4 = [int]((Get-Date) - $ti).TotalSeconds
    if (@($r4.Ok).Count -ne 1) { $failures.Add("Notepad++ nao foi instalado: $(@($sync.LogText.ToString() -split "`n" | Select-Object -Last 6) -join ' / ')") }
    $quick = Get-WSAppInventory -Quick
    if (@($quick.CatalogInstalled) -notcontains 'notepadplus') { $failures.Add('Deteccao rapida nao achou o Notepad++') }
    Write-Host "Instalacao de apps: filho aberto=$s1 s, parado=$s2 s, cedeu=$s3 s, Notepad++=$s4 s"
} catch { $failures.Add("Instalacao de apps: $($_.Exception.Message)") }
finally { $sync.LowMemory = $null }

# Clone: copia de sombra + captura DISM de uma pasta pequena
$cloneDir = Join-Path $env:TEMP 'ws-clone-teste'
$shadowT = $null
try {
    New-Item -Path $cloneDir -ItemType Directory -Force | Out-Null
    $shadowT = New-WSShadowCopy -Link (Join-Path $cloneDir 'sombra')
    $wimT = Join-Path $cloneDir 'teste.wim'
    $cfgT = Join-Path $cloneDir 'WimScript.ini'
    [IO.File]::WriteAllText($cfgT, (Get-WSCloneCaptureConfig), (New-Object System.Text.UnicodeEncoding($false, $true)))
    $pT = Start-Process dism.exe -ArgumentList @('/Capture-Image', "/ImageFile:`"$wimT`"", "/CaptureDir:`"$($shadowT.Path)\Windows\Web`"", '/Name:teste', "/ConfigFile:`"$cfgT`"", '/Compress:fast') -NoNewWindow -Wait -PassThru
    Write-Host "Clone: sombra $($shadowT.Device), dism $($pT.ExitCode), wim $((Get-Item $wimT -ErrorAction SilentlyContinue).Length) bytes"
    if ($pT.ExitCode -ne 0 -or -not (Test-Path $wimT)) { $failures.Add("DISM nao capturou da copia de sombra ($($pT.ExitCode))") }
} catch { $failures.Add("Copia de sombra: $($_.Exception.Message)") }
finally {
    Remove-WSShadowCopy -Shadow $shadowT
    if (Test-Path (Join-Path $cloneDir 'sombra')) { $failures.Add('Link da copia de sombra ficou para tras') }
    Remove-Item $cloneDir -Recurse -Force -ErrorAction SilentlyContinue
}

# Robocopy com barra no final (raiz de unidade, como G:\ da ISO montada)
$rcS = Join-Path $env:TEMP 'ws-rc-origem'; $rcD = Join-Path $env:TEMP 'ws rc destino com espaco'
New-Item -Path "$rcS\sources" -ItemType Directory -Force | Out-Null
Set-Content "$rcS\sources\a.txt" 'x'; Set-Content "$rcS\sources\install.wim" 'y'
try {
    Invoke-WSRobocopy -Source "$rcS\" -Destination $rcD -Extra @('/XF', 'install.wim')
    if (-not (Test-Path "$rcD\sources\a.txt") -or (Test-Path "$rcD\sources\install.wim")) { $failures.Add('Robocopy com barra final copiou errado') }
    if ((ConvertTo-WSRobocopyPath 'G:\') -ne 'G:\.') { $failures.Add('Caminho de raiz para robocopy') }
} catch { $failures.Add("Robocopy com barra final: $($_.Exception.Message)") }
Remove-Item $rcS, $rcD -Recurse -Force -ErrorAction SilentlyContinue

# Cancelar tarefa presa: abre um processo que nao termina e cancela
Wait-Jobs
[void](Start-WSJob -Name "Tarefa presa (teste)" -ScriptBlock { Start-Process -FilePath ping.exe -ArgumentList '-n', '600', '127.0.0.1' -WindowStyle Hidden -Wait; 'terminou' })
Wait-UI 2500
if ($sync.UI.BtnCancelJob.Visibility -ne 'Visible') { $failures.Add('Botao Cancelar nao apareceu durante a tarefa') }
Save-Shot '48-Cancelar-tarefa'
$kidsT = @(Get-WSChildProcesses | Where-Object Name -eq 'PING.EXE')
Stop-WSCurrentJob -Force
$tc = Get-Date
while ($sync.Busy -and ((Get-Date) - $tc).TotalSeconds -lt 20) { Wait-UI 300 }
Write-Host "Cancelar: filhos ping=$($kidsT.Count) ocupado=$($sync.Busy) botao=$($sync.UI.BtnCancelJob.Visibility) status=$($sync.UI.StatusText.Text)"
if ($sync.Busy) { $failures.Add('Cancelar nao encerrou a tarefa presa') }

# Travamentos: nada pode prender a fila de tarefas nem esperar uma resposta no terminal
function Wait-Idle([int]$Seconds) { $t = Get-Date; while ($sync.Busy -and ((Get-Date) - $t).TotalSeconds -lt $Seconds) { Wait-UI 200 }; [int]((Get-Date) - $t).TotalSeconds }
try {
    Wait-Jobs
    # 1. Leituras lentas em segundo plano nao seguram a tarefa do usuario
    $slow = 1..([Math]::Max(4, [Environment]::ProcessorCount) + 1) | ForEach-Object { Start-WSJob -Background -Name "Lenta $_ (teste)" -ScriptBlock { Start-Sleep 25 } }
    [void](Start-WSJob -Name 'Fila (teste)' -ScriptBlock { 'ok' })
    $t1 = Wait-Idle 60
    if ($t1 -gt 12) { $failures.Add("Tarefa do usuario esperou as leituras em segundo plano ($t1 s)") }
    Wait-Jobs

    # 2. Comando que pergunta no terminal da erro em vez de esperar
    $ask = Join-Path $env:TEMP 'ws-pergunta'; New-Item "$ask\sub" -ItemType Directory -Force | Out-Null; Set-Content "$ask\sub\a.txt" 'x'
    [void](Start-WSJob -Name 'Pergunta (teste)' -Arguments @{ P = $ask } -ScriptBlock { param($P) try { Remove-Item $P } catch { }; try { Read-Host 'x' } catch { }; $sync.TestAsk = 'passou' })
    $t2 = Wait-Idle 30
    if ($sync.TestAsk -ne 'passou') { $failures.Add("Comando com pergunta prendeu a tarefa ($t2 s)"); Stop-WSCurrentJob -Force; [void](Wait-Idle 20) }
    Remove-Item $ask -Recurse -Force -ErrorAction SilentlyContinue

    # 3. Cancelar libera a janela mesmo com a tarefa presa num comando que nao pode ser interrompido
    [void](Start-WSJob -Name 'Presa no Windows (teste)' -ScriptBlock { [Threading.Thread]::Sleep(60000) })
    Wait-UI 1000
    Stop-WSCurrentJob -Force
    $t3 = Wait-Idle 30
    if ($sync.Busy) { $failures.Add('Cancelar nao liberou a janela') }
    $sync.TestAfter = $null
    [void](Start-WSJob -Name 'Depois de cancelar (teste)' -ScriptBlock { $sync.TestAfter = 'ok' })
    [void](Wait-Idle 20)
    if ($sync.TestAfter -ne 'ok') { $failures.Add('Depois de cancelar, outra tarefa nao rodou') }

    # 4. Cancelar nao fecha o que ja estava aberto antes da tarefa
    $old = Start-Process ping.exe -ArgumentList '-n', '120', '127.0.0.1' -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 3
    [void](Start-WSJob -Name 'Cancelar (teste)' -ScriptBlock { Start-Sleep 60 })
    Wait-UI 500
    Stop-WSCurrentJob -Force
    [void](Wait-Idle 20)
    if ($old.HasExited) { $failures.Add('Cancelar fechou um programa aberto antes da tarefa') } else { $old.Kill() }

    # 5. Limite de tempo, programa que deixa outro aberto e programa parado com janela
    $t5 = [Diagnostics.Stopwatch]::StartNew(); $msg5 = ''
    try { Invoke-WSLimited -TimeoutSeconds 3 -ScriptBlock { Start-Sleep 60 } } catch { $msg5 = $_.Exception.Message }
    if ($t5.Elapsed.TotalSeconds -gt 15 -or $msg5 -notmatch '3 segundos') { $failures.Add("Limite de tempo falhou: $msg5") }
    if (@(Invoke-WSLimited -ArgumentList (, [string[]]@('a', 'b')) -ScriptBlock { param([string[]]$L) $L.Count })[-1] -ne 2) { $failures.Add('Limite de tempo: lista de argumentos') }
    $t5.Restart()
    $p5 = Invoke-WSProcess -FilePath cmd.exe -Arguments '/c', 'start /b ping.exe -n 45 127.0.0.1 >nul & exit 3'
    if ($p5.ExitCode -ne 3 -or $t5.Elapsed.TotalSeconds -gt 25) { $failures.Add("Invoke-WSProcess: codigo $($p5.ExitCode) em $([int]$t5.Elapsed.TotalSeconds) s") }
    $t5.Restart()
    $p6 = Invoke-WSProcess -FilePath notepad.exe -WindowStyle Normal -IdleSeconds 10 -Only
    if (-not $p6.Stalled -or $t5.Elapsed.TotalSeconds -gt 60) { $failures.Add("Programa parado com janela nao foi encerrado ($([int]$t5.Elapsed.TotalSeconds) s)") }

    # 6. Servicos: para e inicia dentro do limite
    Set-WSServiceState -Name wuauserv -State Running
    Set-WSServiceState -Name wuauserv -State Stopped
    if ((Get-Service wuauserv).Status -notin 'Stopped', 'StopPending') { $failures.Add('Set-WSServiceState nao parou o Windows Update') }

    # 7. O ajuste que ficou 6 minutos preso: a janela final da Limpeza de Disco (sem o DISM, que demora)
    $clean = ($sync.configs.tweaks.TweakDiskCleanup.invokeScript -split "`n" | Where-Object { $_ -match 'cleanmgr\.exe' }) -join "`n"
    $t5.Restart()
    [void](Start-WSJob -Name 'Limpeza de Disco (teste)' -Arguments @{ S = $clean } -ScriptBlock { param($S) Invoke-WSScript -Script $S -Name 'Limpeza de Disco' })
    [void](Wait-Idle 400)
    $t7 = [int]$t5.Elapsed.TotalSeconds
    if ($sync.Busy) { $failures.Add('Limpeza de Disco nao terminou'); Stop-WSCurrentJob -Force; [void](Wait-Idle 20) }
    Write-Host "Travamentos: fila=$t1 s, pergunta=$t2 s, cancelar preso=$t3 s, limpeza de disco=$t7 s"
} catch { $failures.Add("Travamentos: $($_.Exception.Message)") }
if (Get-Process ping -ErrorAction SilentlyContinue | Where-Object { $_.Id -in @($kidsT | ForEach-Object ProcessId) }) { $failures.Add('Cancelar nao fechou o processo preso') }

# Exclusoes do Defender: avisos de risco e ciclo completo (adicionar, listar, remover) com itens de teste
. ([scriptblock]::Create((Get-WSModuleText -Name defender)))
$riscos = @(
    @('Path', 'C:\', $true), @('Path', 'D:', $true), @('Path', 'C:\*', $true), @('Path', '%WINDIR%\System32', $true), @('Path', 'C:\Users\Ana', $true),
    @('Path', 'C:\Users\Ana\Downloads\', $true), @('Path', 'C:\Users\Ana\AppData\Local\Temp\x', $true), @('Path', 'D:\Jogos\*.exe', $true), @('Path', 'C:\Program Files', $true),
    @('Path', 'D:\Jogos', $false), @('Path', 'C:\laragon\www', $false), @('Path', 'C:\Program Files\MeuApp', $false), @('Path', 'C:\Users\Ana\Projetos', $false),
    @('Extension', '.EXE', $true), @('Extension', '*', $true), @('Extension', 'vhdx', $false),
    @('Process', 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe', $true), @('Process', '*.exe', $true), @('Process', 'D:\Jogos\jogo.exe', $false)
)
foreach ($c in $riscos) { if ([bool](Get-WSExclusionRisk -Kind $c[0] -Value $c[1]) -ne $c[2]) { $failures.Add("Exclusoes: risco errado em $($c[0]) $($c[1])") } }
if ((Format-WSExclusion -Kind Extension -Value '*.VHDX') -ne 'vhdx' -or (Format-WSExclusion -Kind Path -Value '"D:\Jogos\"') -ne 'D:\Jogos' -or (Format-WSExclusion -Kind Path -Value 'D:') -ne 'D:\') { $failures.Add('Exclusoes: valor nao padronizado') }
if (-not (Test-WSExclusionValue -Kind Path -Value 'Jogos') -or -not (Test-WSExclusionValue -Kind Extension -Value 'a\b') -or (Test-WSExclusionValue -Kind Path -Value 'D:\Jogos')) { $failures.Add('Exclusoes: validacao') }
$sync.UI.NavSecurity.IsChecked = $true
Update-WSDefenderList; Wait-Jobs
$antes = Get-WSDefenderExclusions
Write-Host "Defender: disponivel=$($antes.Available) ativo=$($antes.Active) outro='$($antes.OtherAV)' $($antes.Message) exclusoes=$(@($antes.Items | ForEach-Object { "$($_.Kind):$($_.Value)$(if ($_.Risk) { '(!)' })" }) -join ' ; ')"
if ($sync.DefenderError) { $failures.Add("Exclusoes: $($sync.DefenderError)") }
if (-not $antes.Available) { $failures.Add('Exclusoes: o Defender nao respondeu neste executor, o ciclo nao foi testado') }
else {
    $origMsg = ${function:Show-WSMessage}; $origTyped = ${function:Confirm-WSTyped}
    $teste = @(@('Path', (Join-Path $env:SystemDrive 'WSTeste Excl')), @('Process', 'C:\WSTeste\app.exe'), @('Extension', 'wsteste'))
    try {
        function Show-WSMessage { param($Message, $Title, $Buttons, $Icon) 'No' }
        Start-WSAddExclusion -Kind Extension -Value 'wsteste'; Wait-Jobs
        if (Find-WSExclusion -Kind Extension -Value 'wsteste') { $failures.Add('Exclusoes: adicionou sem confirmacao') }
        function Show-WSMessage { param($Message, $Title, $Buttons, $Icon) 'Yes' }
        $script:digitou = 0
        function Confirm-WSTyped { $script:digitou++; $false }
        Start-WSAddExclusion -Kind Extension -Value 'exe'; Wait-Jobs
        if ($script:digitou -ne 1 -or (Find-WSExclusion -Kind Extension -Value 'exe')) { $failures.Add('Exclusoes: item arriscado sem a confirmacao forte') }
        foreach ($t in $teste) { Start-WSAddExclusion -Kind $t[0] -Value $t[1]; Wait-Jobs }
        $meio = Get-WSDefenderExclusions
        foreach ($t in $teste) { if (-not @($meio.Items | Where-Object { $_.Kind -eq $t[0] -and $_.Value -eq $t[1] }).Count) { $failures.Add("Exclusoes: nao adicionou $($t[1])") } }
        $sync.Pages['Security'].Scroll.ScrollToEnd()
        Save-Shot '49-Seguranca-exclusoes'
        foreach ($t in $teste) { Start-WSRemoveExclusion -Item ([pscustomobject]@{ Kind = $t[0]; Value = $t[1] }); Wait-Jobs }
        $fim = Get-WSDefenderExclusions
        if ((@($fim.Items | ForEach-Object Value) -join '|') -ne (@($antes.Items | ForEach-Object Value) -join '|')) { $failures.Add("Exclusoes: a lista nao voltou ao que era ($(@($fim.Items | ForEach-Object Value) -join '|'))") }
    } catch { $failures.Add("Exclusoes: $($_.Exception.Message)") }
    finally {
        ${function:Show-WSMessage} = $origMsg; ${function:Confirm-WSTyped} = $origTyped
        foreach ($t in $teste) { try { Remove-WSDefenderExclusion -Kind $t[0] -Value $t[1] } catch { } }
    }
}

# Usuarios do Windows: criar, renomear, tornar admin, remover
try {
    $us = @(Get-WSLocalUsers); Write-Host "Usuarios: $(($us | ForEach-Object { "$($_.Name)[$(if ($_.Admin) {'adm'} else {'pad'})$(if ($_.Current) {',atual'})]" }) -join ' ')"
    if (-not ($us | Where-Object Current)) { $failures.Add('Usuarios: conta atual nao identificada') }
    if (Test-WSUserName 'a/b') { } else { $failures.Add('Usuarios: nome invalido aceito') }
    [void](New-WSLocalUser -Name 'wsteste' -FullName 'Teste WINSPEED' -Password 'Q8#zv!Lm2026pR')
    [void](Rename-WSLocalUser -Name 'wsteste' -NewName 'wsteste2' -FullName 'Teste Renomeado')
    [void](Set-WSLocalUserAdmin -Name 'wsteste2' -Admin $true)
    $t = @(Get-WSLocalUsers) | Where-Object Name -eq 'wsteste2'
    if (-not $t -or $t.FullName -ne 'Teste Renomeado' -or -not $t.Admin) { $failures.Add('Usuarios: criar/renomear/admin') }
    $sync.UI.NavSettings.IsChecked = $true; Wait-UI 400
    Update-WSUserList; Wait-UI 200
    if ($sync.UI.UserList.Children.Count -lt 2) { $failures.Add('Usuarios: lista na tela') }
    $sync.UI.UserList.BringIntoView(); Wait-UI 300
    Save-Shot '47-Usuarios'
    [void](Remove-WSLocalUser -Name 'wsteste2' -DeleteProfile)
    if (Get-LocalUser -Name 'wsteste2' -ErrorAction SilentlyContinue) { $failures.Add('Usuarios: remover') }
    $cur = (@(Get-WSLocalUsers) | Where-Object Current).Name
    try { Remove-WSLocalUser -Name $cur; $failures.Add('Usuarios: deixou remover a conta em uso') } catch { }
} catch { $failures.Add("Usuarios: $($_.Exception.Message)") }
finally { Remove-LocalUser -Name 'wsteste', 'wsteste2' -ErrorAction SilentlyContinue }

# Atalho na Area de Trabalho
try {
    $lnk = New-WSDesktopShortcut
    $b = [IO.File]::ReadAllBytes($lnk)
    $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    Write-Host "Atalho: $lnk admin=$(($b[0x15] -band 0x20) -ne 0) args=$($sc.Arguments)"
    if (($b[0x15] -band 0x20) -eq 0 -or $sc.Arguments -notmatch 'irm .*winspeed\.ps1') { $failures.Add('Atalho do WINSPEED errado') }
    $ico = Join-Path $sync.dir 'winspeed-v2.ico'
    Write-Host "Icone: $($sc.IconLocation) tamanho=$((Get-Item $ico -ErrorAction SilentlyContinue).Length)"
    if ($sc.IconLocation -notmatch 'winspeed-v2\.ico' -or -not (Test-Path $ico)) { $failures.Add('Atalho sem o icone do WINSPEED') }
    else {
        Add-Type -AssemblyName System.Drawing
        $ic = New-Object System.Drawing.Icon($ico, 48, 48)
        $bm = $ic.ToBitmap(); $bm.Save((Join-Path $Output '49-Icone-atalho.png')); Write-Host "Icone carregado: $($bm.Width)x$($bm.Height)"
        $px = $bm.GetPixel(24, 6); if ($px.A -lt 200) { $failures.Add('Icone transparente/vazio') }
    }
    Remove-Item $lnk -Force
} catch { $failures.Add("Atalho: $($_.Exception.Message)") }

# Office so em portugues (ODT): configuracao e assinatura do setup.exe (sem instalar)
[xml]$ox = Get-WSOfficeConfigXml
if (@($ox.Configuration.Add.Product.Language).Count -ne 1 -or $ox.Configuration.Add.Product.Language.ID -ne 'pt-br') { $failures.Add('Office: idioma da configuracao') }
try {
    $odt = Join-Path $env:TEMP 'ws-odt-setup.exe'
    Save-WSDownload -Url 'https://officecdn.microsoft.com/pr/wsus/setup.exe' -Path $odt
    $sg = Get-AuthenticodeSignature $odt
    Write-Host "ODT: $($sg.Status) $($sg.SignerCertificate.Subject)"
    if ($sg.Status -ne 'Valid' -or $sg.SignerCertificate.Subject -notmatch 'Microsoft') { $failures.Add('Office: setup.exe sem assinatura Microsoft') }
    Remove-Item $odt -Force -ErrorAction SilentlyContinue
} catch { $failures.Add("Office ODT: $($_.Exception.Message)") }

# Upgrade: o Assistente exige o app Verificacao de Integridade do PC
try {
    $pc = Install-WSPcHealthCheck; $okPc = Test-WSPcHealthCheck
    $server = (Get-CimInstance Win32_OperatingSystem).ProductType -ne 1
    Write-Host "PC Health Check: instalado=$okPc servidor=$server"
    if (-not $okPc -and -not $server) { $failures.Add('PC Health Check nao instalado') }
}
catch { $failures.Add("PC Health Check: $($_.Exception.Message)") }

# Chrome/Edge: economia de memoria por politica (aplica e desfaz)
Invoke-WSTweak -Key TweakBrowserMemory
$cp = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Google\Chrome' -ErrorAction SilentlyContinue
$ep = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -ErrorAction SilentlyContinue
Write-Host "Chrome: HighEfficiency=$($cp.HighEfficiencyModeEnabled) Savings=$($cp.MemorySaverModeSavings) Background=$($cp.BackgroundModeEnabled); Edge: Sleeping=$($ep.SleepingTabsEnabled) Background=$($ep.BackgroundModeEnabled) Estado=$(Get-WSTweakState -Key TweakBrowserMemory)"
if ($cp.MemorySaverModeSavings -ne 2 -or $cp.BackgroundModeEnabled -ne 0 -or $ep.SleepingTabsEnabled -ne 1) { $failures.Add('Politicas de memoria do Chrome/Edge nao aplicadas') }
if ((Get-WSTweakState -Key TweakBrowserMemory) -ne 'aplicado') { $failures.Add('Estado do ajuste Chrome/Edge') }
Invoke-WSTweak -Key TweakBrowserMemory -Undo
$cp = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Google\Chrome' -ErrorAction SilentlyContinue
if ($null -ne $cp.MemorySaverModeSavings) { $failures.Add('Desfazer Chrome/Edge nao removeu a politica') }

# IA dos navegadores: aplica todas as politicas e desfaz sem deixar nenhuma
$aiRegs = @($sync.configs.tweaks.TweakBrowserAI.registry)
Invoke-WSTweak -Key TweakBrowserAI
$aiState = Get-WSTweakState -Key TweakBrowserAI
$gemini = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Google\Chrome' -ErrorAction SilentlyContinue).GeminiSettings
$ffAi = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox\AIControls\Default' -ErrorAction SilentlyContinue).Value
Write-Host "IA dos navegadores: $($aiRegs.Count) politicas, estado=$aiState GeminiSettings=$gemini Firefox=$ffAi"
if ($aiState -ne 'aplicado' -or $gemini -ne 1 -or $ffAi -ne 'blocked') { $failures.Add('Politicas de IA dos navegadores nao aplicadas') }
Invoke-WSTweak -Key TweakBrowserAI -Undo
$aiLeft = @($aiRegs | Where-Object { Test-WSRegistryEntry -Reg $_ })
if ($aiLeft.Count) { $failures.Add("Desfazer IA dos navegadores deixou: $(@($aiLeft | ForEach-Object { $_.Name }) -join ', ')") }

# Menu de energia: sem Suspender e Hibernar, com Bloquear; desfazer traz Suspender de volta
$flyout = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FlyoutMenuSettings'
Invoke-WSTweak -Key TweakPowerMenu
$pmState = Get-WSTweakState -Key TweakPowerMenu
$pm = Get-ItemProperty $flyout -ErrorAction SilentlyContinue
Write-Host "Menu de energia: estado=$pmState Suspender=$($pm.ShowSleepOption) Hibernar=$($pm.ShowHibernateOption) Bloquear=$($pm.ShowLockOption)"
if ($pmState -ne 'aplicado' -or $pm.ShowSleepOption -ne 0 -or $pm.ShowHibernateOption -ne 0 -or $pm.ShowLockOption -ne 1) { $failures.Add('Menu de energia nao aplicado') }
Invoke-WSTweak -Key TweakPowerMenu -Undo
$pm = Get-ItemProperty $flyout -ErrorAction SilentlyContinue
if ($pm.ShowSleepOption -ne 1 -or $null -ne $pm.ShowHibernateOption) { $failures.Add('Desfazer menu de energia nao restaurou o padrao') }

# Memoria, discos e janelas: aplica, confere e desfaz cada ajuste
$desk = 'HKCU:\Control Panel\Desktop'
$mask0 = (Get-ItemProperty $desk).UserPreferencesMask
$ramReal = Get-WSRamGB
Write-Host "RAM: $ramReal GB; padrao do NTFS: $((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' | Select-Object NtfsDisableLastAccessUpdate, NtfsDisable8dot3NameCreation, NtfsMemoryUsage, DisableDeleteNotification | Out-String).Trim())"
if ($ramReal -lt 1) { $failures.Add('Get-WSRamGB nao leu a memoria') }
$origRam = ${function:Get-WSRamGB}
$sync.SkippedTweaks = New-Object System.Collections.ArrayList
function Get-WSRamGB { 4 }
Invoke-WSTweak -Key TweakMemKernel
if ((Get-WSTweakState -Key TweakMemKernel) -ne 'nao' -or $sync.SkippedTweaks.Count -ne 1) { $failures.Add('Ajuste de 16 GB nao foi pulado em PC com 4 GB') }
function Get-WSRamGB { 32 }
foreach ($item in @(Get-WSItems $sync.configs.tweaks | Where-Object { $_.Value.category -in 'memoria', 'discos', 'janelas' })) {
    if ($item.Key -eq 'TweakDiskPower') {
        # Valores diferentes de zero antes, para provar que aplicar zera e desfazer devolve
        powercfg.exe /setacvalueindex SCHEME_CURRENT 0012ee47-9041-4b5d-9b77-535fba8b1442 6738e2c4-e8a5-4a42-b16a-e040e769756e 600
        powercfg.exe /setacvalueindex SCHEME_CURRENT 0012ee47-9041-4b5d-9b77-535fba8b1442 0b2d69d7-a2a1-449c-9680-f91c70521c60 1
        powercfg.exe /setacvalueindex SCHEME_CURRENT 501a4d13-42af-4429-9fd1-a8218c268e20 ee12f906-d277-404b-b6da-e5fa1a576df5 2
    }
    Invoke-WSTweak -Key $item.Key
    $on = Get-WSTweakState -Key $item.Key
    if ($item.Key -eq 'TweakDiskPower') {
        $pw = Get-Item 'HKCU:\Software\WINSPEED\DiskPower'
        $saved = @($pw.GetValueNames() | ForEach-Object { [pscustomobject]@{ Id = $_ -split '\|'; Old = $pw.GetValue($_) } })
        $read = { param($i) [Convert]::ToInt64(@([regex]::Matches((powercfg.exe /qh $i[0] $i[1] $i[2] | Out-String), ':\s*0x([0-9a-fA-F]{8})\s') | ForEach-Object { $_.Groups[1].Value })[-2], 16) }
        Write-Host "Energia dos discos: $($saved.Count) opcoes, antes=$(@($saved.Old) -join ',')"
        if ((@($saved.Old | Sort-Object) -join ',') -ne '1,2,600') { $failures.Add('Energia dos discos: valores anteriores nao foram guardados') }
        foreach ($s in $saved) { if ((& $read $s.Id) -ne 0) { $failures.Add("Energia dos discos nao aplicada: $($s.Id[2])") } }
        Invoke-WSTweak -Key $item.Key -Undo
        foreach ($s in $saved) { if ((& $read $s.Id) -ne $s.Old) { $failures.Add("Energia dos discos nao desfeita: $($s.Id[2])") } }
        continue
    }
    if ($item.Key -eq 'TweakDiskDefaults') {
        $pf = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters').EnablePrefetcher
        Write-Host "SysMain: $((Get-Service SysMain).StartType) / $((Get-Service SysMain).Status); EnablePrefetcher depois de iniciar=$pf"
    }
    if ($item.Key -eq 'TweakWindowAnimations') {
        $m = (Get-ItemProperty $desk).UserPreferencesMask
        Write-Host "UserPreferencesMask: $($mask0 -join ',') -> $($m -join ',')"
        if (($m[0] -band 0x0E) -or ($m[1] -band 0x1E) -or ($m[4] -band 0x02)) { $failures.Add('Animacoes nao foram desligadas') }
    }
    Invoke-WSTweak -Key $item.Key -Undo
    $bad = @(@($item.Value.registry) | Where-Object {
            $now = (Get-ItemProperty -LiteralPath $_.Path -ErrorAction SilentlyContinue).($_.Name)
            if ($_.OriginalValue -eq '<RemoveEntry>') { $null -ne $now } else { [string]$now -ne [string]$_.OriginalValue }
        } | ForEach-Object Name)
    Write-Host "$($item.Key): aplicado=$on$(if ($bad) { " NAO DESFEITO: $($bad -join ', ')" })"
    if ($on -ne 'aplicado') { $failures.Add("$($item.Key) nao foi aplicado ($on)") }
    if ($bad) { $failures.Add("$($item.Key) nao foi desfeito: $($bad -join ', ')") }
}
$m = (Get-ItemProperty $desk).UserPreferencesMask
if (-not ($m[4] -band 0x02) -or -not ($m[0] -band 0x02)) { $failures.Add('Animacoes nao voltaram ao desfazer') }
Set-ItemProperty -Path $desk -Name UserPreferencesMask -Type Binary -Value ([byte[]]$mask0)
Set-Item function:Get-WSRamGB $origRam

# Etiqueta NOVO: aparece por 30 dias
if (-not (Test-WSNew '2026-12-26' ([datetime]'2027-01-25')) -or (Test-WSNew '2026-12-26' ([datetime]'2027-01-26')) -or (Test-WSNew '')) { $failures.Add('Test-WSNew errado') }
$tagged = @($sync.Controls['tweaks'].Keys | Where-Object { @($sync.Controls['tweaks'][$_].Content.Children[0].Children | Where-Object { $_ -is [System.Windows.Controls.Border] -and $_.Child.Text -eq 'NOVO' }).Count })
$expected = @(Get-WSItems $sync.configs.tweaks | Where-Object { Test-WSNew $_.Value.novo })
Write-Host "Etiqueta NOVO: $($tagged.Count) de $($expected.Count)"
if ($tagged.Count -ne $expected.Count) { $failures.Add('Etiqueta NOVO nao confere com o catalogo') }

# Tela Seguranca: analise do svchost pela interface (a analise em si e testada no Test-Svchost.ps1)
$sync.UI.NavSecurity.IsChecked = $true
Wait-UI 300
if (@($sync.UI.NavSecurity.Content.Children)[-1].Child.Text -ne 'NOVO') { $failures.Add('Menu Seguranca sem a etiqueta NOVO') }
$sync.ScriptDir = $root
Start-WSSvcHostAnalysis
Wait-Jobs -TimeoutSeconds 300
$sv = $sync.SvcHostResult
if (-not $sv) { $failures.Add('Analise do svchost sem resultado') }
else {
    if ((Get-WSSvcHostReport -Result $sv) -notmatch "$($sv.Processes) processos") { $failures.Add('Relatorio do svchost errado') }
    Save-Shot '47-Seguranca-svchost'
    $sv.State = 'bad'; $sv.Bad = 1; $sv.Warn = 1
    $sv.Items = @(
        [pscustomobject]@{ State = 'bad'; Title = 'svchost.exe (processo 4321)'; Detail = "Exemplo de item suspeito."; Path = 'C:\Users\Teste\AppData\Local\Temp\svchost.exe'; Trust = 'unsigned'; Sha256 = ('A' * 64) },
        [pscustomobject]@{ State = 'warn'; Title = 'exemplo.dll'; Detail = "Exemplo de item para conferir."; Path = 'C:\Windows\System32\exemplo.dll'; Trust = 'unsigned'; Sha256 = ('B' * 64) }
    ) + @($sv.Items)
    Show-WSSvcHostResult -Result $sv
    if ($sync.UI.SvcHostResults.Children.Count -ne $sv.Items.Count + 1) { $failures.Add('Tela Seguranca nao mostrou todos os itens') }
    Save-Shot '48-Seguranca-svchost-suspeito'
}
$sync.UI.NavHome.IsChecked = $true

$appsNew = @(Get-WSItems $sync.configs.apps | Where-Object { Test-WSNew $_.Value.novo })
$appsTagged = @($appsNew | Where-Object { $h = $sync.Controls['apps'][$_.Key].Parent; $h -is [System.Windows.Controls.Grid] -and $h.Children.Count -eq 2 -and $h.Children[1].Child.Text -eq 'NOVO' })
Write-Host "Etiqueta NOVO nos apps: $($appsTagged.Count) de $($appsNew.Count)"
if ($appsTagged.Count -ne $appsNew.Count) { $failures.Add('Etiqueta NOVO nos apps nao confere com o catalogo') }

# Filtro da categoria Seguranca (o acento vem do catalogo, este arquivo e ASCII)
$secName = $sync.configs.apps.bitwarden.category
$secChip = @($sync.AppChips | Where-Object { $_.Tag -eq $secName })[0]
if (-not $secChip) { $failures.Add('Filtro da categoria Seguranca nao existe') } else {
    $sync.UI.NavApps.IsChecked = $true
    $secChip.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    Wait-UI 300
    $secShown = @($sync.Filter['Apps'] | Where-Object { $_.Container.Visibility -eq 'Visible' })
    $secExpected = @(Get-WSItems $sync.configs.apps | Where-Object { $_.Value.category -eq $secName }).Count
    Write-Host "Categoria Seguranca: $($secShown.Count) de $secExpected apps"
    if ($secShown.Count -ne $secExpected -or @($secShown | Where-Object Category -ne $secName).Count) { $failures.Add('Filtro Seguranca mostrou os apps errados') }
    Save-Shot '60-Apps-seguranca'
    $sync.AppChips[0].RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $sync.UI.NavHome.IsChecked = $true
}

# DNS: Cloudflare + dominios internos (NRPT)
try {
    $di = Get-WSIspDnsInfo
    Write-Host "DNS provedor: $(@($di.IspServers) -join ',') sufixos: $(@($di.Suffixes) -join ',')"
    $isp = [string[]]@(@($di.IspServers) | Where-Object { $_ }); if (-not $isp.Count) { $isp = [string[]]@('168.63.129.16') }
    Set-WSSplitDns -Provider Cloudflare -Suffixes @('intranet.teste.example') -IspServers $isp
    $rules = @(Get-DnsClientNrptRule | Where-Object Comment -eq 'WINSPEED')
    Write-Host "Regras NRPT: $(($rules | ForEach-Object { "$($_.Namespace) -> $($_.NameServers)" }) -join '; ')"
    if ($rules.Count -ne 1) { $failures.Add('Regra NRPT nao criada') }
    Set-WSDNS -Provider DHCP
    if (@(Get-DnsClientNrptRule | Where-Object Comment -eq 'WINSPEED').Count) { $failures.Add('Regra NRPT nao removida') }
    Write-Host "Resolve depois de voltar: $((Resolve-DnsName github.com -Type A -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress)"
} catch { $failures.Add("DNS dominios internos: $($_.Exception.Message)") }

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
        @{ N = 'Test-WSDNSLatency'; S = { $r = @(Test-WSDNSLatency); if ($r[0].Ms -ge 9999) { throw 'nenhum DNS respondeu' }; ($r | ForEach-Object { "$($_.Name)=$($_.Ms)ms/$($_.Lost)" }) -join '; ' } },
        @{ N = 'Test-WSPendingReboot'; S = { Test-WSPendingReboot } },
        @{ N = 'Get-WSPendingRenames'; S = {
                $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
                $orig = (Get-ItemProperty $key -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
                $dir = 'C:\ws_pfro'; New-Item $dir -ItemType Directory -Force | Out-Null
                Set-Content "$dir\velho.dll" 'x'; (Get-Item "$dir\velho.dll").LastWriteTime = (Get-Date).AddDays(-30)
                Set-Content "$dir\novo.dll" 'x'
                $vals = [string[]]@("\??\$dir\apagar.tmp", '', "\??\$dir\naoexiste.dll", "\??\$dir\a.dll", "\??\$dir\velho.dll", "\??\$dir\b.dll", "\??\$dir\novo.dll", "\??\$dir\c.dll")
                try {
                    Set-ItemProperty $key -Name PendingFileRenameOperations -Value $vals -Type MultiString
                    $r = @(Get-WSPendingRenames)
                } finally {
                    if ($orig) { Set-ItemProperty $key -Name PendingFileRenameOperations -Value $orig -Type MultiString } else { Remove-ItemProperty $key -Name PendingFileRenameOperations -ErrorAction SilentlyContinue }
                }
                if ($r.Count -ne 1 -or $r[0] -notlike '*novo.dll') { throw "Esperava so novo.dll, veio: $($r -join ', ')" }
                $sync.RestartNeeded = $false; $sync.OsRestartPending = $false
                'so a troca nova conta como pendente'
            } },
        @{ N = 'Get-WSDiskHealth'; S = { $d = @(Get-WSDiskHealth); if ($d.Count -eq 0) { throw 'nenhum disco' }; $d } },
        @{ N = 'Get-WSHardwareInfo'; S = { $h = Get-WSHardwareInfo; if (-not $h.CPU -or -not $h.RAM) { throw 'sem CPU/RAM' }; $h } },
        @{ N = 'Get-WSMemoryTestResult'; S = { Get-WSMemoryTestResult } },
        @{ N = 'Get-WSNetAdapters'; S = { @(Get-WSNetAdapters) } },
        @{ N = 'Invoke-WSDiskCheck Scan'; S = { $r = Invoke-WSDiskCheck -Number ([int](Get-Partition -DriveLetter $env:SystemDrive[0]).DiskNumber) -Mode Scan; if (-not $r.Results) { throw 'sem resultado' }; $r.Results -join ' ; ' } },
        @{ N = 'Backup-WSDiskFiles (mesmo disco)'; S = { try { Backup-WSDiskFiles -Number ([int](Get-Partition -DriveLetter $env:SystemDrive[0]).DiskNumber) -Destination "$env:SystemDrive\ws_bk"; throw 'aceitou destino no mesmo disco' } catch { if ($_.Exception.Message -match 'aceitou') { throw }; 'recusou o mesmo disco' } } },
        @{ N = 'Get-WSWindowsReleases'; S = {
                $r11 = @(Get-WSWindowsReleases -Product 11); $r10 = @(Get-WSWindowsReleases -Product 10)
                if ($r11.Count -lt 2 -or $r10.Count -lt 1) { throw "tabela da Microsoft nao lida (11: $($r11.Count), 10: $($r10.Count))" }
                (($r11 + $r10) | ForEach-Object { "$($_.Version)=$($_.LatestBuild) ($($_.Available))" }) -join ' ; '
            } },
        @{ N = 'Get-WSWindowsUpgradeStatus'; S = { $u = Get-WSWindowsUpgradeStatus; "$($u.State): $($u.Summary)" } },
        @{ N = 'Test-WSWindows11Ready'; S = { $t = Test-WSWindows11Ready; "pronto=$($t.Ready) veredito=$($t.Verdict) $($t.Issues -join '; ') livre=$($t.FreeGB)GB" } },
        @{ N = 'Get-WSUpdateKbTypes'; S = { $t = Get-WSUpdateKbTypes -Product 11; $oob = @($t.Keys | Where-Object { $t[$_] -eq 'OOB' }); if ($t.Count -lt 5) { throw "historico nao lido ($($t.Count))" }; "$($t.Count) KBs, OOB: $($oob -join ',')" } },
        @{ N = 'Get-WSPendingUpdates (informativo)'; S = { (@(Get-WSPendingUpdates) | ForEach-Object { "$($_.KB) [$($_.Kind)] $($_.Title)" }) -join ' ; ' } },
        @{ N = 'Get-WSScriptCopy'; S = { $f = Join-Path $env:TEMP 'ws_copy.ps1'; Get-WSScriptCopy -Destination $f; $len = (Get-Item $f).Length; if ($len -lt 100KB) { throw "arquivo pequeno demais ($len)" }; "$len bytes" } },
        @{ N = 'Get-WSDiskLetters'; S = {
                $n = [int](Get-Partition -DriveLetter $env:SystemDrive[0]).DiskNumber
                $l = @(Get-WSDiskLetters -Number $n); if ($l -notcontains $env:SystemDrive) { throw "nao achou $env:SystemDrive no disco $n" }
                # caminho alternativo pelo WMI (o usado em gavetas USB)
                $dd = Get-CimInstance Win32_DiskDrive | Where-Object Index -eq $n
                $w = @(foreach ($p in (Get-CimAssociatedInstance -InputObject $dd -ResultClassName Win32_DiskPartition)) { (Get-CimAssociatedInstance -InputObject $p -ResultClassName Win32_LogicalDisk).DeviceID })
                if ($w -notcontains $env:SystemDrive) { throw 'WMI nao associou a unidade' }
                "$($l -join ',') / WMI: $($w -join ',') / $(Get-WSDiskMountState -Number $n)"
            } },
        @{ N = 'Get-WSDiskHealth volumes'; S = { @(Get-WSDiskHealth) | ForEach-Object { "$($_.Name): $($_.Volumes -join ',') sistema=$($_.IsSystem) erros=$($_.Errors) $($_.Trend)" } } },
        @{ N = 'Get-WSProblemDevices'; S = { @(Get-WSProblemDevices) | ForEach-Object { "$($_.Name): $($_.Identity.Summary)" } } },
        @{ N = 'Get-WSDeviceIdentity'; S = {
                $dev = Get-CimInstance Win32_PnPEntity | Where-Object { $_.PNPDeviceID -match '^(PCI|USB)\\' } | Select-Object -First 3
                if (-not $dev) { return 'sem dispositivos PCI/USB' }
                $dev | ForEach-Object { $i = Get-WSDeviceIdentity -InstanceId $_.PNPDeviceID -Name $_.Name -Manufacturer $_.Manufacturer; "$($_.Name) => $($i.Summary)" }
            } },
        @{ N = 'Get-WSCatalogQueries'; S = {
                $q = Get-WSCatalogQueries -HardwareIds @('PCI\VEN_10EC&DEV_8168&SUBSYS_86771043&REV_15', 'PCI\VEN_10EC&DEV_8168&SUBSYS_86771043', 'PCI\VEN_10EC&DEV_8168')
                if ($q[0] -ne 'VEN_10EC&DEV_8168&SUBSYS_86771043' -or $q[1] -ne 'VEN_10EC&DEV_8168') { throw "Buscas erradas: $($q -join ' ; ')" }
                $u = @(Get-WSCatalogQueries -HardwareIds @('USB\VID_046D&PID_C52B&REV_2411&MI_00'))
                if ($u[0] -ne 'VID_046D&PID_C52B') { throw "Busca USB errada: $u" }
                ($q + $u) -join ' ; '
            } },
        @{ N = 'Find-WSCatalogDriver'; S = {
                $d = Find-WSCatalogDriver -HardwareIds @('PCI\VEN_10EC&DEV_8168')
                if (-not $d -or -not $d.Version) { throw 'Catalogo nao devolveu driver para a placa Realtek 8168' }
                $urls = @(Get-WSCatalogDownloadUrl -Id $d.Id)
                if ($urls.Count -eq 0 -or $urls[0] -notmatch '^https?://') { throw 'Sem link de download' }
                "$($d.Title) | $($d.Version) | $($d.Date) | $($urls[0])"
            } },
        @{ N = 'Install-WSCatalogDriver'; S = {
                # Baixa, extrai e passa pelo pnputil (no executor nao ha placa Realtek, entao nada e trocado)
                $d = Find-WSCatalogDriver -HardwareIds @('PCI\VEN_10EC&DEV_8168')
                $r = Install-WSCatalogDriver -Driver $d
                $infs = @(Get-ChildItem (Join-Path $sync.dir "drivers\$($d.Id)") -Filter *.inf -Recurse).Count
                if ($infs -eq 0) { throw 'Pacote extraido sem .inf' }
                "$infs inf, pnputil $($r.ExitCode)"
            } },
        @{ N = 'Find-WSNvidiaDriver'; S = {
                $out = foreach ($g in 'NVIDIA GeForce RTX 3060', 'NVIDIA GeForce RTX 4060 Laptop GPU', 'NVIDIA GeForce GTX 1650') {
                    $n = Find-WSNvidiaDriver -GpuName $g
                    if (-not $n -or $n.Url -notmatch '^https://[a-z0-9.-]+\.nvidia\.com/') { throw "NVIDIA nao devolveu driver para $g" }
                    "$g => $($n.Version) $($n.Size)"
                }
                $out -join ' ; '
            } },
        @{ N = 'ConvertTo-WSNvidiaVersion'; S = { $v = ConvertTo-WSNvidiaVersion '32.0.15.6094'; if ($v -ne '560.94') { throw "veio $v" }; $v } },
        @{ N = 'Update-WSDriverFromVendor (informativo)'; S = {
                $d = @(Get-WSInstalledDrivers | Where-Object HardwareId | Select-Object -First 1)
                if (-not $d) { return 'sem drivers de fabricante no executor' }
                $r = Update-WSDriverFromVendor -Driver $d[0]
                "$($r.Name): $($r.Status) $($r.Version)"
            } },
        @{ N = 'Get-WSNetTuningPlan'; S = { $a = @(Get-WSNetAdapters); $p = @(Get-WSNetTuningPlan -Adapters @($a.Name)); "$($p.Count) alteracoes: " + (($p | ForEach-Object { "$($_.Keyword) $($_.Current)->$($_.Target)" }) -join '; ') } },
        @{ N = 'Get-WSHealthCheck'; S = { $h = Get-WSHealthCheck; if ($h.Checks.Count -lt 6) { throw "Check-up com so $($h.Checks.Count) verificacoes" }; "nota $($h.Score), $($h.Checks.Count) verificacoes: " + (($h.Checks | ForEach-Object { "$($_.Title)=$($_.State)" }) -join '; ') } },
        @{ N = 'Get-WSProblemDevices'; S = { @(Get-WSProblemDevices) } },
        @{ N = 'Get-WSInstalledDrivers'; S = { $d = @(Get-WSInstalledDrivers); "$($d.Count) drivers" } },
        @{ N = 'Get-WSIsoUsbDisks'; S = { @(Get-WSIsoUsbDisks) } },
        @{ N = 'Find-WSOscdimg'; S = { Find-WSOscdimg } },
        @{ N = 'New-WSAutounattend'; S = {
                $opt = @{ Bypass = $true; LocalAccount = $true; UserName = "Jos$([char]0xE9) & Cia"; Password = 'a<b>"c'; Privacy = $true; Brazil = $true }
                $x = [xml](New-WSAutounattend -Options $opt -Arch x64 -Language pt-BR)
                $ns = New-Object System.Xml.XmlNamespaceManager($x.NameTable); $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
                $name = $x.SelectSingleNode('//u:LocalAccount/u:Name', $ns).InnerText
                if ($name -ne $opt.UserName) { throw "Nome do usuario errado no XML: $name" }
                $cmds = @($x.SelectNodes('//u:SynchronousCommand', $ns)).Count
                if ($cmds -ne 2) { throw "Esperava 2 comandos de primeiro login, veio $cmds" }
                $x.OuterXml.Length
            } },
        @{ N = 'Get-WSFirstLogonScript'; S = {
                $code = Get-WSFirstLogonScript -Options @{ RemoveBloat = $true; AppxList = @('Microsoft.BingNews'); RemoveOneDrive = $true; Privacy = $true; Shortcut = $true; MySelection = $true }
                $errs = $null; [void][System.Management.Automation.PSParser]::Tokenize($code, [ref]$errs)
                if ($errs.Count) { throw "Script de primeiro login invalido: $($errs[0].Message)" }
                $code.Length
            } },
        @{ N = 'Edit-WSOfflineRegistry'; S = {
                # Registro "offline" falso: hives criados com reg save
                $fake = Join-Path $env:TEMP 'ws_offline'
                Remove-Item $fake -Recurse -Force -ErrorAction SilentlyContinue
                New-Item "$fake\Windows\System32\config", "$fake\Users\Default" -ItemType Directory -Force | Out-Null
                & reg.exe add 'HKCU\Software\WSHiveSeed' /v x /t REG_DWORD /d 1 /f | Out-Null
                foreach ($f in "$fake\Windows\System32\config\SOFTWARE", "$fake\Windows\System32\config\SYSTEM", "$fake\Users\Default\NTUSER.DAT") {
                    & reg.exe save 'HKCU\Software\WSHiveSeed' $f /y | Out-Null
                }
                & reg.exe delete 'HKCU\Software\WSHiveSeed' /f | Out-Null
                $opt = @{ Bypass = $true; LocalAccount = $true; Privacy = $true; NoBitLocker = $true; RemoveOneDrive = $true; TaskbarLeft = $true; ShowExtensions = $true; ClassicMenu = $true }
                Edit-WSOfflineRegistry -MountDir $fake -Options $opt
                & reg.exe load 'HKLM\WS_CHECK' "$fake\Windows\System32\config\SYSTEM" | Out-Null
                $v = (Get-ItemProperty 'HKLM:\WS_CHECK\Setup\LabConfig' -ErrorAction SilentlyContinue).BypassTPMCheck
                [GC]::Collect(); Start-Sleep 1
                & reg.exe unload 'HKLM\WS_CHECK' | Out-Null
                if ($v -ne 1) { throw "BypassTPMCheck nao foi gravado no hive offline" }
                'hives editados e descarregados'
            } })) {
    try {
        $r = & $check.S
        Write-Host ("{0}: OK ({1})" -f $check.N, (($r | ConvertTo-Json -Depth 2 -Compress) -replace '(.{300}).+', '$1...'))
    } catch {
        $failures.Add("$($check.N): $($_.Exception.Message)")
    }
}

# Lixeira: coloca 2 MB nela e confere se a limpeza (no runspace, como na interface) zera de verdade
try {
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $binDir = Join-Path "$env:SystemDrive\`$Recycle.Bin" $sid
    New-Item -Path $binDir -ItemType Directory -Force | Out-Null
    $fake = Join-Path $binDir '$RWSTEST.bin'
    # 3 GB: acima de 2 GB a conta do espaco liberado dava erro
    $big = [System.IO.File]::Create($fake); $big.SetLength(3GB); $big.Close()
    # Pasta apagada com caminho longo (mais de 260 caracteres) e arquivo somente leitura, como node_modules
    $deep = Join-Path $binDir ('$RWSDEEP\' + ((1..12 | ForEach-Object { 'pasta_bem_comprida_' + $_ }) -join '\'))
    [void][System.IO.Directory]::CreateDirectory('\\?\' + $deep)
    [System.IO.File]::WriteAllBytes('\\?\' + $deep + '\arquivo.js', (New-Object byte[] 1KB))
    [System.IO.File]::SetAttributes('\\?\' + $deep + '\arquivo.js', 'ReadOnly')
    $ps = [PowerShell]::Create(); $ps.RunspacePool = $sync.RunspacePool
    [void]$ps.AddScript('$before = Get-WSRecycleBinSize; $r = Invoke-WSCleanup -Keys RecycleBin -Detailed; "{0}|{1}|{2}" -f $before, $r.CleanupFreed, $r.Remaining["RecycleBin"]')
    $out = @($ps.Invoke())[-1]
    Write-Host "Limpeza da lixeira (antes|liberado|sobrou): $out"
    $parts = "$out" -split '\|'
    if ([long]$parts[0] -lt 2MB) { $failures.Add("Lixeira: o arquivo de teste nao foi contado ($out)") }
    elseif ([long]$parts[1] -lt 3GB) { $failures.Add("Lixeira: espaco liberado errado ($out)") }
    elseif ([long]$parts[2] -ne 0) { $failures.Add("Lixeira nao foi esvaziada ($out)") }
    if ([System.IO.Directory]::Exists('\\?\' + (Join-Path $binDir '$RWSDEEP'))) { $failures.Add('Lixeira: pasta com caminho longo nao foi apagada') }
} catch { $failures.Add("Lixeira: $($_.Exception.Message)") }

# Telas marcadas como desatualizadas se atualizam ao abrir
$sync.UI.NavCleanup.IsChecked = $true
Wait-Jobs
$sync.UI.NavHome.IsChecked = $true
Wait-UI 200
Set-WSPagesStale -CurrentHandled $true
if (-not $sync.StalePages['Cleanup']) { $failures.Add('Limpeza nao foi marcada como desatualizada') }
$sync.UI.NavCleanup.IsChecked = $true
Wait-UI 200
if ($sync.StalePages['Cleanup']) { $failures.Add('Limpeza nao se atualizou ao abrir') }
Wait-Jobs
$sync.UI.NavHome.IsChecked = $true

# Busca de drivers no Windows Update (pode nao funcionar no executor do GitHub: so informativo)
try {
    $ps = [PowerShell]::Create(); $ps.RunspacePool = $sync.RunspacePool
    [void]$ps.AddScript('@(Find-WSDriverUpdates).Count')
    $h = $ps.BeginInvoke()
    if ($h.AsyncWaitHandle.WaitOne(240000)) { Write-Host "Find-WSDriverUpdates: $($ps.EndInvoke($h)) drivers" } else { Write-Host 'Find-WSDriverUpdates: sem resposta em 4 minutos (ignorado)'; $ps.Stop() }
} catch { Write-Host "Find-WSDriverUpdates (informativo): $($_.Exception.Message)" }
Wait-UI 200
$logText = $sync.LogText.ToString()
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
