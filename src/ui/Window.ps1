# ============================================================================
#  Janela principal: navegacao, pesquisa, registro e temporizador
# ============================================================================

$WSPages = [ordered]@{
    Home      = @{ Nav = 'NavHome'; Title = "Início"; Subtitle = "Visão geral do seu PC e otimizações com um clique"; Build = 'Build-WSHomePage'; Search = $false }
    Apps      = @{ Nav = 'NavApps'; Title = "Instalar apps"; Subtitle = "Mais de 330 programas instalados em lote"; Build = 'Build-WSAppsPage'; Search = $true }
    Tweaks    = @{ Nav = 'NavTweaks'; Title = "Ajustes"; Subtitle = "Desempenho, privacidade e jogos (tudo reversível)"; Build = 'Build-WSTweaksPage'; Search = $true }
    Customize = @{ Nav = 'NavCustomize'; Title = "Personalizar"; Subtitle = "Preferências do Windows aplicadas na hora"; Build = 'Build-WSCustomizePage'; Search = $true }
    Bloat     = @{ Nav = 'NavBloat'; Title = "Remover bloatware"; Subtitle = "Apps que vêm com o Windows e que você dispensa"; Build = 'Build-WSBloatPage'; Search = $true }
    Cleanup   = @{ Nav = 'NavCleanup'; Title = "Limpeza"; Subtitle = "Libere espaço apagando arquivos desnecessários"; Build = 'Build-WSCleanupPage'; Search = $false }
    Startup   = @{ Nav = 'NavStartup'; Title = "Inicialização"; Subtitle = "Escolha quais programas abrem junto com o Windows"; Build = 'Build-WSStartupPage'; Search = $false }
    Security  = @{ Nav = 'NavSecurity'; Title = "Segurança"; Subtitle = "Procura sinais de malware no svchost e administra as exclusões do Windows Defender"; Build = 'Build-WSSecurityPage'; Search = $false; Novo = '2026-12-26' }
    Repair    = @{ Nav = 'NavRepair'; Title = "Recursos e reparos"; Subtitle = "Reparos do sistema, recursos opcionais e painéis clássicos"; Build = 'Build-WSRepairPage'; Search = $false }
    Updates   = @{ Nav = 'NavUpdates'; Title = "Atualizações"; Subtitle = "Controle como o Windows Update funciona"; Build = 'Build-WSUpdatesPage'; Search = $false }
    Drivers   = @{ Nav = 'NavDrivers'; Title = "Drivers"; Subtitle = "Encontre dispositivos com problema, atualize e faça backup dos drivers"; Build = 'Build-WSDriversPage'; Search = $false }
    Hardware  = @{ Nav = 'NavHardware'; Title = "Hardware"; Subtitle = "Saúde dos discos, processador, memória, placa-mãe, vídeo e teste de memória"; Build = 'Build-WSHardwarePage'; Search = $false }
    Network   = @{ Nav = 'NavNetwork'; Title = "Rede e energia"; Subtitle = "DNS, ferramentas de rede e planos de energia"; Build = 'Build-WSNetworkPage'; Search = $false }
    Iso       = @{ Nav = 'NavIso'; Title = "ISO personalizada"; Subtitle = "Crie uma instalação do Windows mais leve, sem bloatware e sem exigências"; Build = 'Build-WSIsoPage'; Search = $false }
    Settings  = @{ Nav = 'NavSettings'; Title = "Configurações"; Subtitle = "Preferências do WINSPEED, atalho, usuários do Windows, perfis e backup"; Build = 'Build-WSSettingsPage'; Search = $false }
}

# Como cada tela atualiza o que mostra depois que uma acao muda o PC
$WSPageRefresh = @{
    Cleanup   = { Start-WSCleanupAnalysis }
    Startup   = { Update-WSStartupList }
    Bloat     = { Update-WSAppxStatus }
    Apps      = { Update-WSAppInventory }
    Tweaks    = { Update-WSTweakStatus }
    Repair    = { Update-WSFeatureStatus }
    Customize = { Update-WSToggleStates }
    Drivers   = { Update-WSDriverProblems; Update-WSInstalledDrivers }
    Hardware  = { Update-WSHardwarePage }
    Network   = { Update-WSNetAdapterList }
}

function Set-WSPagesStale {
    <#
    .SYNOPSIS
        Marca as telas ja abertas como desatualizadas depois de uma acao.
        A tela atual so e marcada se a acao nao atualizou a tela sozinha.
    #>
    param([bool]$CurrentHandled)
    if (-not $sync.StalePages) { $sync.StalePages = @{} }
    foreach ($n in @($sync.Pages.Keys)) {
        if (-not $WSPageRefresh.ContainsKey($n)) { continue }
        if ($n -eq $sync.CurrentPage -and $CurrentHandled) { continue }
        $sync.StalePages[$n] = $true
    }
}

function Update-WSStalePage {
    param([string]$Name)
    if (-not $sync.StalePages -or -not $sync.StalePages[$Name]) { return }
    $sync.StalePages.Remove($Name)
    try { & $WSPageRefresh[$Name] } catch { Write-WSLog "Não foi possível atualizar a tela ${Name}: $($_.Exception.Message)" -Level WARN }
}

function Initialize-WSPage {
    <#
    .SYNOPSIS
        Cria a pagina na primeira vez em que ela e necessaria.
    #>
    param([string]$Name)
    if ($sync.Pages[$Name]) { return $sync.Pages[$Name] }
    $root = New-Object System.Windows.Controls.Grid
    $r0 = New-Object System.Windows.Controls.RowDefinition; $r0.Height = [System.Windows.GridLength]::Auto
    $r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$root.RowDefinitions.Add($r0); [void]$root.RowDefinitions.Add($r1)
    $toolbar = New-WSStack -Margin '0,0,12,6'
    [void]$root.Children.Add($toolbar)
    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = 'Auto'
    $scroll.HorizontalScrollBarVisibility = 'Disabled'
    $scroll.Padding = '0,0,12,16'
    $body = New-WSStack
    $scroll.Content = $body
    [System.Windows.Controls.Grid]::SetRow($scroll, 1)
    [void]$root.Children.Add($scroll)
    $root.Visibility = 'Collapsed'
    [void]$sync.UI.PageHost.Children.Add($root)
    $page = @{ Root = $root; Toolbar = $toolbar; Body = $body; Scroll = $scroll }
    $sync.Pages[$Name] = $page
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $WSPages[$Name].Build $page
    } catch {
        Write-WSLog "Erro ao montar a página ${Name}: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" -Level ERROR
    }
    Write-WSLog ("Página {0} carregada em {1} ms" -f $Name, $sw.ElapsedMilliseconds)
    try { Restore-WSPageSelection -Name $Name } catch { Write-WSLog "Não foi possível restaurar a seleção: $($_.Exception.Message)" -Level WARN }
    return $page
}

function Show-WSPage {
    param([string]$Name)
    $info = $WSPages[$Name]
    $sync.UI.Form.Cursor = [System.Windows.Input.Cursors]::Wait
    $page = Initialize-WSPage -Name $Name
    $sync.UI.Form.Cursor = $null
    foreach ($p in $sync.Pages.Values) { $p.Root.Visibility = 'Collapsed' }
    $page.Root.Visibility = 'Visible'
    $sync.CurrentPage = $Name
    $sync.UI.PageTitle.Text = $info.Title
    $sync.UI.PageSubtitle.Text = $info.Subtitle
    $sync.UI.SearchHost.Visibility = if ($info.Search) { 'Visible' } else { 'Collapsed' }
    if ($sync.UI.SearchBox.Text) { $sync.UI.SearchBox.Text = '' } else { Update-WSFilter }
    $page.Scroll.ScrollToTop()
    if ($Name -eq 'Home' -and $sync.HealthStale) { $sync.HealthStale = $false; Update-WSHealthAsync }
    Update-WSStalePage -Name $Name
}

function Update-WSFilter {
    $page = $sync.CurrentPage
    $query = Remove-WSDiacritics $sync.UI.SearchBox.Text
    $sync.UI.SearchPlaceholder.Visibility = if ($sync.UI.SearchBox.Text) { 'Collapsed' } else { 'Visible' }
    if (-not $sync.Filter -or -not $sync.Filter[$page]) { return }
    $visibleByCategory = @{}
    foreach ($e in $sync.Filter[$page]) {
        $show = (-not $query) -or $e.Text.Contains($query)
        if ($page -eq 'Apps') {
            if ($sync.AppCategory -and $e.Category -ne $sync.AppCategory) { $show = $false }
            if ($sync.OnlySelected -and -not $e.CheckBox.IsChecked) { $show = $false }
            if ($show) { $visibleByCategory[$e.Category] = $true }
        }
        $e.Container.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
    }
    if ($page -eq 'Apps' -and $sync.AppGroups) {
        foreach ($cat in $sync.AppGroups.Keys) {
            $sync.AppGroups[$cat].Visibility = if ($visibleByCategory[$cat]) { 'Visible' } else { 'Collapsed' }
        }
    }
}

function Switch-WSLogPanel {
    if ($sync.UI.LogPanel.Visibility -eq 'Visible') {
        $sync.UI.LogPanel.Visibility = 'Collapsed'
        $sync.UI.LogButtonText.Text = "Mostrar registro"
    } else {
        $sync.UI.LogPanel.Visibility = 'Visible'
        $sync.UI.LogButtonText.Text = "Ocultar registro"
        $sync.UI.LogBox.ScrollToEnd()
    }
}

function Update-WSUi {
    # Registro de atividades
    # Registro colorido como no terminal: OK verde, WARN amarelo, ERROR vermelho
    $line = $null
    $n = 0
    $box = $sync.UI.LogBox
    $doc = $box.Document
    while ($n -lt 300 -and $sync.LogQueue.TryDequeue([ref]$line)) {
        $n++
        [void]$sync.LogText.AppendLine($line)
        $p = New-Object System.Windows.Documents.Paragraph
        $p.Margin = '0'
        $run = New-Object System.Windows.Documents.Run($line)
        $brush = if ($line -match '^\[[\d:]+\] (OK|WARN|ERROR)') { switch ($Matches[1]) { 'OK' { 'SuccessBrush' } 'WARN' { 'WarningBrush' } 'ERROR' { 'DangerBrush' } } } else { $null }
        if ($brush) { $run.SetResourceReference([System.Windows.Documents.TextElement]::ForegroundProperty, $brush) }
        [void]$p.Inlines.Add($run)
        [void]$doc.Blocks.Add($p)
    }
    if ($n -gt 0) {
        while ($doc.Blocks.Count -gt 2000) { [void]$doc.Blocks.Remove($doc.Blocks.FirstBlock) }
        if ($sync.LogText.Length -gt 300000) { [void]$sync.LogText.Remove(0, $sync.LogText.Length - 200000) }
        $box.ScrollToEnd()
    }
    Update-WSStatusBar
    Update-WSJobs
    $cv = if ($sync.Busy -and -not $sync.Cancelling) { 'Visible' } else { 'Collapsed' }
    if ($sync.UI.BtnCancelJob -and $sync.UI.BtnCancelJob.Visibility -ne $cv) { $sync.UI.BtnCancelJob.Visibility = $cv }
    Update-WSRestartIndicator
    if ($sync.HealthStale -and $sync.CurrentPage -eq 'Home' -and -not $sync.Busy) { $sync.HealthStale = $false; Update-WSHealthAsync }
    if ($sync.StalePages -and $sync.StalePages.Count -gt 0 -and -not $sync.Busy) { Update-WSStalePage -Name $sync.CurrentPage }
    if ($sync.SpeedRunning) { Update-WSSpeedGauge }
    # Salva a selecao do usuario quando ela muda (no maximo a cada 2 segundos)
    if (-not $sync.LastSelSave -or ((Get-Date) - $sync.LastSelSave).TotalSeconds -ge 2) { $sync.LastSelSave = Get-Date; Save-WSAutoSelection }
}

function Update-WSStatusBar {
    $st = $sync.Status
    $text = [string]$st.Text
    if ($sync.Busy -and $sync.BusySince) {
        # O tempo correndo mostra que a tarefa esta viva, mesmo num passo demorado
        $elapsed = (Get-Date) - $sync.BusySince
        $text = "{0} - {1}:{2:00}" -f $text, [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds
    }
    if ($sync.UI.StatusText.Text -ne $text) { $sync.UI.StatusText.Text = $text }
    $bar = $sync.UI.StatusProgress
    if ($st.Percent -eq -2 -or ($st.State -ne 'busy' -and -not $sync.Busy)) {
        $bar.Visibility = 'Collapsed'
    } else {
        $bar.Visibility = 'Visible'
        if ($st.Percent -lt 0) { $bar.IsIndeterminate = $true } else { $bar.IsIndeterminate = $false; $bar.Value = $st.Percent }
    }
    $dot = switch ($st.State) { 'busy' { 'WarningBrush' } 'error' { 'DangerBrush' } default { 'SuccessBrush' } }
    if ($sync.LastDot -ne $dot) {
        $sync.UI.StatusDot.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, $dot)
        $sync.LastDot = $dot
    }
}

# ---------------------------------------------------- Reiniciar/desligar ----
function Update-WSRestartIndicator {
    $pending = [bool]$sync.RestartNeeded -or [bool]$sync.OsRestartPending
    if ($sync.RestartShown -eq $pending) { return }
    $sync.RestartShown = $pending
    if ($pending) {
        $sync.UI.RestartDot.Visibility = 'Visible'
        $sync.UI.RestartButtonText.Text = "Reiniciar (pendente)"
        $sync.UI.BtnRestart.ToolTip = "Algumas alterações só terão efeito depois de reiniciar o computador"
    } else {
        $sync.UI.RestartDot.Visibility = 'Collapsed'
        $sync.UI.RestartButtonText.Text = "Reiniciar"
        $sync.UI.BtnRestart.ToolTip = "Reiniciar, abrir a BIOS/UEFI ou desligar o computador"
    }
}

function Start-WSPendingRebootCheck {
    Start-WSJob -Background -Name "Verificando reinício pendente" -ScriptBlock { Test-WSPendingReboot } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Pending'] })[0]
        if (-not $r) { return }
        # So o que o Windows informa; "Alteracoes feitas pelo WINSPEED" vem de $sync.RestartNeeded
        $os = @($r.Reasons | Where-Object { $_ -notlike "Altera*WINSPEED" })
        $sync.OsRestartPending = $os.Count -gt 0
        $sync.RestartReasons = $os
    } | Out-Null
}

function Show-WSRestartPanel {
    $info = "Salve seus arquivos abertos antes de continuar."
    if ($sync.RestartNeeded -or $sync.OsRestartPending) {
        $why = if ($sync.RestartReasons) { " (" + ((@($sync.RestartReasons) | Select-Object -Unique) -join ', ') + ")" } else { "" }
        $info = "O Windows está aguardando um reinício para concluir alterações$why. " + $info
    }
    $sync.UI.RestartInfo.Text = $info
    $opts = $sync.UI.RestartOptions
    if ($opts.Children.Count -eq 0) {
        foreach ($o in @(
                @{ T = "Reiniciar agora"; D = "Fecha os programas e reinicia o Windows"; I = 0xE777; M = 'Restart'; K = 'Primary' },
                @{ T = "Reiniciar na BIOS/UEFI"; D = "Abre a configuração da placa-mãe (boot, virtualização, XMP)"; I = 0xE950; M = 'Firmware'; K = 'Secondary' },
                @{ T = "Opções avançadas de inicialização"; D = "Modo de segurança, reparo de inicialização e restauração"; I = 0xE90F; M = 'Advanced'; K = 'Secondary' },
                @{ T = "Desligar"; D = "Desliga o computador"; I = 0xE7E8; M = 'Shutdown'; K = 'Secondary' })) {
            $tile = New-WSActionTile -Title $o.T -Description $o.D -Icon $o.I -Tag $o.M -Width 410 -Kind $o.K -OnClick { Invoke-WSRestartChoice -Mode ([string]$this.Tag) }
            $tile.Margin = '0,0,0,8'
            [void]$opts.Children.Add($tile)
        }
    }
    $sync.UI.RestartOverlay.Visibility = 'Visible'
}

function Hide-WSRestartPanel { $sync.UI.RestartOverlay.Visibility = 'Collapsed' }

function Invoke-WSRestartChoice {
    param([string]$Mode)
    if ($sync.Busy) {
        $answer = Show-WSMessage -Message "Uma tarefa ainda está em andamento e pode ficar incompleta. Continuar mesmo assim?" -Title "Tarefa em andamento" -Buttons YesNo -Icon Warning
        if ($answer -ne 'Yes') { return }
    }
    $label = switch ($Mode) { 'Restart' { "reiniciar" } 'Firmware' { "reiniciar na BIOS/UEFI" } 'Advanced' { "reiniciar nas opções avançadas" } 'Shutdown' { "desligar" } }
    if (-not (Confirm-WSAction -Message "Os programas abertos serão fechados e o computador vai $label agora. Continuar?" -Title "Confirmar")) { return }
    try {
        Write-WSLog "Usuário escolheu: $label" -Level OK
        Restart-WSComputer -Mode $Mode
        Hide-WSRestartPanel
        Set-WSStatus -Text "O computador vai $label em instantes..." -Percent -2
    } catch {
        Write-WSLog $_.Exception.Message -Level WARN
        Show-WSMessage -Message $_.Exception.Message -Title "Não foi possível $label" -Icon Warning | Out-Null
    }
}

function Get-WSWindowFit {
    <#
    .SYNOPSIS
        Calcula tamanho, minimos e escala da janela para caber na area util do monitor (tela sem a barra de tarefas).
    .DESCRIPTION
        O layout precisa de pelo menos 1040 x 560. Em telas menores que isso o conteudo e reduzido por igual,
        para nenhum botao ficar cortado.
    #>
    param([double]$AreaWidth, [double]$AreaHeight)
    # 1.0, 1280.0 e 820.0 com casa decimal: com inteiro o PowerShell 5.1 arredonda o resultado
    $scale = [Math]::Min(1.0, [Math]::Min($AreaWidth / 1040, $AreaHeight / 560))
    $scale = [Math]::Max(0.6, $scale)
    return [pscustomobject]@{
        Width     = [Math]::Min(1280.0, $AreaWidth)
        Height    = [Math]::Min(820.0, $AreaHeight)
        MinWidth  = [Math]::Min(1040 * $scale, $AreaWidth)
        MinHeight = [Math]::Min(660.0, $AreaHeight)
        Scale     = $scale
    }
}

function Get-WSScreenArea {
    <#
    .SYNOPSIS
        Area util, nas unidades do WPF, do monitor onde a janela esta (ou onde vai abrir: o do cursor do mouse).
    #>
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $handle = (New-Object System.Windows.Interop.WindowInteropHelper($sync.Form)).Handle
        $screen = if ($handle -ne [IntPtr]::Zero) { [System.Windows.Forms.Screen]::FromHandle($handle) } else { [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position) }
        # Pixels para unidades do WPF: depende da escala do Windows (125%, 150%...)
        $f = [System.Windows.SystemParameters]::PrimaryScreenWidth / [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
        $a = $screen.WorkingArea
        if ($a.Width -gt 0 -and $a.Height -gt 0) { return New-Object System.Windows.Rect(($a.X * $f), ($a.Y * $f), ($a.Width * $f), ($a.Height * $f)) }
    } catch { }
    return [System.Windows.SystemParameters]::WorkArea
}

function Set-WSWindowFit {
    <#
    .SYNOPSIS
        Ajusta a janela ao monitor. Com a janela ja aberta, so encolhe e reposiciona se ela passar da tela.
    #>
    param($Area = (Get-WSScreenArea))
    $w = $sync.Form
    $fit = Get-WSWindowFit -AreaWidth $Area.Width -AreaHeight $Area.Height
    $w.MinWidth = $fit.MinWidth
    $w.MinHeight = $fit.MinHeight
    if (-not $w.IsLoaded) {
        $w.Width = $fit.Width
        $w.Height = $fit.Height
    } elseif ($w.WindowState -eq 'Normal') {
        if ($w.Width -gt $Area.Width) { $w.Width = $Area.Width }
        if ($w.Height -gt $Area.Height) { $w.Height = $Area.Height }
        $w.Left = [Math]::Max($Area.Left, [Math]::Min($w.Left, $Area.Right - $w.Width))
        $w.Top = [Math]::Max($Area.Top, [Math]::Min($w.Top, $Area.Bottom - $w.Height))
    }
    $sync.UI.RootBorder.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($fit.Scale, $fit.Scale)
    # O modo Display so e nitido sem escala
    $mode = if ($fit.Scale -lt 1) { 'Ideal' } else { 'Display' }
    [System.Windows.Media.TextOptions]::SetTextFormattingMode($w, $mode)
    [System.Windows.Shell.WindowChrome]::GetWindowChrome($w).CaptionHeight = 56 * $fit.Scale
    $sync.WorkArea = [System.Windows.SystemParameters]::WorkArea
}

function Initialize-WSWindow {
    [xml]$xml = $inputXML
    $reader = New-Object System.Xml.XmlNodeReader $xml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    $sync.Form = $window
    $sync.UI.Form = $window
    $sync.Pages = @{}
    foreach ($node in $xml.SelectNodes('//*')) {
        $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        if ($name) { $sync.UI[$name] = $window.FindName($name) }
    }

    $settings = Get-WSSettings
    $sync.PackageManager = $settings.packageManager
    Set-WSTheme -Theme $settings.theme
    $sync.UI.VersionLabel.Text = "Versão $($sync.version)"
    $window.Title = "WINSPEED $($sync.version)"

    # Botoes da janela
    $sync.UI.BtnMinimize.Add_Click({ $sync.Form.WindowState = 'Minimized' })
    $sync.UI.BtnMaximize.Add_Click({
            $sync.Form.WindowState = if ($sync.Form.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
        })
    $sync.UI.BtnClose.Add_Click({ $sync.Form.Close() })
    $window.Add_StateChanged({
            if ($sync.Form.WindowState -eq 'Maximized') {
                $sync.UI.RootBorder.Margin = '7'
                $sync.UI.MaximizeIcon.Text = [string][char]0xE923
            } else {
                $sync.UI.RootBorder.Margin = '0'
                $sync.UI.MaximizeIcon.Text = [string][char]0xE922
            }
        })
    $window.Add_Closing({
            if ($sync.Busy) {
                $answer = Show-WSMessage -Message "Uma tarefa ainda está em andamento. Fechar agora pode deixá-la incompleta. Fechar mesmo assim?" -Title "Fechar o WINSPEED" -Buttons YesNo -Icon Warning
                if ($answer -ne 'Yes') { $_.Cancel = $true }
            }
        })

    Set-WSWindowFit

    # Tema
    $sync.UI.ThemeSwitch.Add_Click({
            $theme = if ($sync.UI.ThemeSwitch.IsChecked) { 'Dark' } else { 'Light' }
            Set-WSTheme -Theme $theme
            Save-WSSettings
        })

    # Navegacao
    foreach ($name in $WSPages.Keys) {
        $nav = $sync.UI[$WSPages[$name].Nav]
        if (Test-WSNew $WSPages[$name].Novo) {
            # Sem cor propria: o texto acompanha a cor do botao do menu
            $label = New-Object System.Windows.Controls.TextBlock
            $label.Text = $WSPages[$name].Title
            $row = New-WSStack -Orientation Horizontal
            [void]$row.Children.Add($label)
            [void]$row.Children.Add((New-WSBadge -Text 'NOVO'))
            $nav.Content = $row
        }
        $nav.Add_Checked({
                foreach ($k in $WSPages.Keys) {
                    if ($WSPages[$k].Nav -eq $this.Name) { Show-WSPage -Name $k; break }
                }
            })
    }

    # Pesquisa
    $sync.UI.SearchBox.Add_TextChanged({ Update-WSFilter })

    # Grades que se adaptam a largura da janela
    $sync.UI.PageHost.Add_SizeChanged({ Update-WSResponsive })

    # Registro
    $sync.UI.BtnToggleLog.Add_Click({ Switch-WSLogPanel })
    $sync.UI.BtnCancelJob.Add_Click({ Stop-WSCurrentJob })

    # Reiniciar / desligar
    $sync.UI.BtnRestart.Add_Click({ Show-WSRestartPanel })
    $sync.UI.BtnRestartClose.Add_Click({ Hide-WSRestartPanel })
    $sync.UI.RestartOverlay.Add_MouseLeftButtonDown({
            if ($_.OriginalSource -eq $sync.UI.RestartOverlay) { Hide-WSRestartPanel }
        })

    # Temporizador da interface
    $sync.Timer = New-Object System.Windows.Threading.DispatcherTimer
    $sync.Timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $sync.Timer.Add_Tick({
            # Resolucao, escala ou barra de tarefas mudou com a janela aberta
            try {
                if ($sync.WorkArea -ne [System.Windows.SystemParameters]::WorkArea) { Set-WSWindowFit }
                Update-WSUi
            } catch {
                $e = $_.Exception.Message
                if ($sync.LastTimerError -ne $e) { $sync.LastTimerError = $e; Write-WSLog "Erro no temporizador: $e" -Level ERROR }
            }
        })

    # Atalhos de teclado: Ctrl+F pesquisa, F5 recarrega informacoes
    $window.Add_KeyDown({
            if ($_.Key -eq 'Escape' -and $sync.UI.RestartOverlay.Visibility -eq 'Visible') { Hide-WSRestartPanel; return }
            if ($_.Key -eq 'F' -and ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control)) {
                if ($sync.UI.SearchHost.Visibility -eq 'Visible') { [void]$sync.UI.SearchBox.Focus() }
            }
        })

    return $window
}
