# ============================================================================
#  Paginas: Inicio, Apps, Ajustes, Personalizar
# ============================================================================

# ---------------------------------------------------------------- Inicio ----
function New-WSStatCard {
    param([string]$Key, [int]$Icon, [string]$Label, [switch]$WithBar)
    $card = New-WSCard -Padding '16' -Margin '0,0,12,12'
    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)
    $iconBox = New-Object System.Windows.Controls.Border
    $iconBox.Width = 40; $iconBox.Height = 40; $iconBox.CornerRadius = 10; $iconBox.VerticalAlignment = 'Top'
    $iconBox.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'AccentSoftBrush')
    $ico = New-WSIcon -Code $Icon -Size 18 -Brush AccentBrush
    $ico.HorizontalAlignment = 'Center'
    $iconBox.Child = $ico
    [void]$grid.Children.Add($iconBox)
    $stack = New-WSStack -Margin '14,0,0,0'
    [void]$stack.Children.Add((New-WSText -Text $Label -Size 11.5 -Brush SubTextBrush))
    $value = New-WSText -Text "Carregando..." -Size 14.5 -Weight SemiBold -Wrap -Margin '0,2,0,0'
    $detail = New-WSText -Text "" -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'
    [void]$stack.Children.Add($value)
    [void]$stack.Children.Add($detail)
    $sync.Home["$Key.Value"] = $value
    $sync.Home["$Key.Detail"] = $detail
    $sync.Home["$Key.Stack"] = $stack
    if ($WithBar) {
        $bar = New-Object System.Windows.Controls.ProgressBar
        $bar.Margin = '0,8,0,0'; $bar.Height = 6; $bar.Maximum = 100
        [void]$stack.Children.Add($bar)
        $sync.Home["$Key.Bar"] = $bar
    }
    [System.Windows.Controls.Grid]::SetColumn($stack, 1)
    [void]$grid.Children.Add($stack)
    $card.Child = $grid
    return $card
}

function Build-WSHomePage {
    param($Page)
    $sync.Home = @{}
    $body = $Page.Body

    # Destaque com a otimizacao rapida
    $hero = New-Object System.Windows.Controls.Border
    $hero.CornerRadius = 16
    $hero.Padding = '30,26'
    $hero.Margin = '0,0,0,16'
    $hero.Background = $sync.Form.FindResource('LogoBrush')
    $hgrid = New-Object System.Windows.Controls.Grid
    $hc0 = New-Object System.Windows.Controls.ColumnDefinition; $hc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $hc1 = New-Object System.Windows.Controls.ColumnDefinition; $hc1.Width = [System.Windows.GridLength]::Auto
    [void]$hgrid.ColumnDefinitions.Add($hc0); [void]$hgrid.ColumnDefinitions.Add($hc1)
    $left = New-WSStack
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = "Deixe seu Windows mais rápido, limpo e privado"
    $t1.FontSize = 23; $t1.FontWeight = 'Bold'; $t1.Foreground = 'White'; $t1.TextWrapping = 'Wrap'
    $t1.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Display, Segoe UI')
    [void]$left.Children.Add($t1)
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = "A otimização rápida cria um ponto de restauração, desativa a telemetria e os apps patrocinados, coloca serviços desnecessários em modo manual e apaga arquivos temporários. Tudo pode ser desfeito."
    $t2.FontSize = 13; $t2.Foreground = 'White'; $t2.Opacity = 0.9; $t2.TextWrapping = 'Wrap'; $t2.MaxWidth = 640; $t2.Margin = '0,8,0,18'; $t2.HorizontalAlignment = 'Left'
    [void]$left.Children.Add($t2)
    $buttons = New-WSStack -Orientation Horizontal
    $quick = New-WSButton -Text "Otimização rápida" -Icon 0xE945 -OnClick { Invoke-WSQuickOptimize }
    $quick.Background = 'White'; $quick.Foreground = '#1E3A8A'; $quick.BorderBrush = 'White'; $quick.Padding = '20,10'
    $choose = New-WSButton -Text "Escolher ajustes" -Icon 0xE762 -OnClick { $sync.UI.NavTweaks.IsChecked = $true }
    $choose.Background = '#26FFFFFF'; $choose.Foreground = 'White'; $choose.BorderBrush = '#55FFFFFF'; $choose.Padding = '20,10'
    [void]$buttons.Children.Add($quick)
    [void]$buttons.Children.Add($choose)
    [void]$left.Children.Add($buttons)
    [void]$hgrid.Children.Add($left)
    $big = New-Object System.Windows.Controls.TextBlock
    $big.Text = [string][char]0xE945
    $big.FontFamily = $sync.Form.FindResource('IconFont')
    $big.FontSize = 110; $big.Foreground = 'White'; $big.Opacity = 0.22; $big.VerticalAlignment = 'Center'; $big.Margin = '20,0,10,0'
    [System.Windows.Controls.Grid]::SetColumn($big, 1)
    [void]$hgrid.Children.Add($big)
    $hero.Child = $hgrid
    [void]$body.Children.Add($hero)

    # Check-up de saude
    [void]$body.Children.Add((New-WSHealthSection))

    # Informacoes do sistema
    [void]$body.Children.Add((New-WSSectionHeader -Title "Seu computador" -Icon 0xE7F4))
    $grid = New-WSUniformGrid -Columns 3 -MinItemWidth 235
    [void]$grid.Children.Add((New-WSStatCard -Key OS -Icon 0xE7F8 -Label "Sistema operacional"))
    [void]$grid.Children.Add((New-WSStatCard -Key CPU -Icon 0xE950 -Label "Processador"))
    [void]$grid.Children.Add((New-WSStatCard -Key GPU -Icon 0xE7F4 -Label "Placa de vídeo"))
    [void]$grid.Children.Add((New-WSStatCard -Key RAM -Icon 0xE964 -Label "Memória RAM" -WithBar))
    [void]$grid.Children.Add((New-WSStatCard -Key Disk -Icon 0xEDA2 -Label "Disco do sistema" -WithBar))
    [void]$grid.Children.Add((New-WSStatCard -Key PC -Icon 0xE977 -Label "Computador"))
    [void]$body.Children.Add($grid)

    # Acoes rapidas
    [void]$body.Children.Add((New-WSSectionHeader -Title "Ações rápidas" -Icon 0xE945))
    $wrap = New-WSWrap
    [void]$wrap.Children.Add((New-WSActionTile -Title "Limpeza rápida" -Description "Apaga temporários, lixeira e cache do Windows Update" -Icon 0xEA99 -Width 300 -OnClick {
                $keys = @(Get-WSCleanupTargets | Where-Object Default | ForEach-Object Key)
                Start-WSJob -Name "Limpeza rápida" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSCleanup -Keys $Keys } -OnComplete {
                    $freed = @($args[0])[-1]
                    Show-WSMessage -Message ("Limpeza concluída! {0} liberados." -f (Format-WSSize $freed)) -Title "Limpeza rápida" | Out-Null
                    Update-WSHomeInfoAsync
                } | Out-Null
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Atualizar todos os apps" -Description "Atualiza os programas instalados usando o WinGet" -Icon 0xE895 -Width 300 -OnClick {
                Start-WSJob -Name "Atualizando todos os aplicativos" -Arguments @{ Manager = $sync.PackageManager } -ScriptBlock { param($Manager) Update-WSAllApps -Manager $Manager } | Out-Null
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Criar ponto de restauração" -Description "Uma cópia de segurança das configurações do sistema" -Icon 0xE777 -Width 300 -OnClick {
                Start-WSJob -Name "Criando ponto de restauração" -ScriptBlock { New-WSRestorePoint -Description 'WINSPEED - manual' } | Out-Null
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Reparar o sistema" -Description "Verifica disco e arquivos do Windows (chkdsk, DISM, SFC)" -Icon 0xE90F -Width 300 -OnClick {
                if (Confirm-WSAction -Message "O reparo pode levar de 10 a 30 minutos. Deseja começar agora?" -Title "Reparar o sistema") {
                    Start-WSJob -Name "Reparando o sistema" -ScriptBlock { Invoke-WSSystemRepair } | Out-Null
                }
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Instalar apps essenciais" -Description "Navegador, compactador, player de vídeo e mais" -Icon 0xE896 -Width 300 -OnClick {
                $sync.UI.NavApps.IsChecked = $true
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Relatório do sistema" -Description "Hardware, programas instalados e drivers com problema" -Icon 0xE9F9 -Width 300 -OnClick {
                Start-WSJob -Name "Gerando relatório do sistema" -ScriptBlock { New-WSReport -Type System } | Out-Null
            }))
    [void]$body.Children.Add($wrap)
    Update-WSHomeInfoAsync
    Update-WSWindowsUpgradeAsync
    Update-WSHealthAsync
}

# ------------------------------------------------------ Check-up de saude ----
function New-WSHealthSection {
    $outer = New-WSStack
    $head = New-Object System.Windows.Controls.Grid
    $hc0 = New-Object System.Windows.Controls.ColumnDefinition; $hc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $hc1 = New-Object System.Windows.Controls.ColumnDefinition; $hc1.Width = [System.Windows.GridLength]::Auto
    [void]$head.ColumnDefinitions.Add($hc0); [void]$head.ColumnDefinitions.Add($hc1)
    $sync.Health = @{}
    $sync.Health.Header = New-WSSectionHeader -Title "Check-up de saúde" -Subtitle "Verificando..." -Icon 0xE95E
    [void]$head.Children.Add($sync.Health.Header)
    $hb = New-WSStack -Orientation Horizontal -Margin '0,14,0,0'
    $hb.VerticalAlignment = 'Top'
    $sync.Health.FixAll = New-WSButton -Text "Resolver tudo" -Icon 0xE90F -Kind Primary -OnClick { Invoke-WSHealthFixAll }
    $sync.Health.FixAll.Visibility = 'Collapsed'
    [void]$hb.Children.Add($sync.Health.FixAll)
    [void]$hb.Children.Add((New-WSButton -Text "Verificar de novo" -Icon 0xE72C -Margin '0,0,0,8' -OnClick { Update-WSHealthAsync }))
    [System.Windows.Controls.Grid]::SetColumn($hb, 1)
    [void]$head.Children.Add($hb)
    [void]$outer.Children.Add($head)

    $layout = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$layout.ColumnDefinitions.Add($c0); [void]$layout.ColumnDefinitions.Add($c1)

    # Anel com a nota
    $ringCard = New-WSCard -Padding '22,18' -Margin '0,0,12,12'
    $ringCard.VerticalAlignment = 'Top'
    $ringStack = New-WSStack
    $ring = New-Object System.Windows.Controls.Grid
    $ring.Width = 150; $ring.Height = 150
    $track = New-Object System.Windows.Shapes.Ellipse
    $track.StrokeThickness = 12
    $track.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'BorderBrush')
    [void]$ring.Children.Add($track)
    $arc = New-Object System.Windows.Shapes.Ellipse
    $arc.StrokeThickness = 12
    $arc.StrokeDashCap = 'Round'
    $arc.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    $arc.RenderTransform = New-Object System.Windows.Media.RotateTransform(-90)
    $arc.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'SuccessBrush')
    $arc.StrokeDashArray = New-Object System.Windows.Media.DoubleCollection
    [void]$arc.StrokeDashArray.Add(0); [void]$arc.StrokeDashArray.Add(1000)
    [void]$ring.Children.Add($arc)
    $center = New-WSStack
    $center.VerticalAlignment = 'Center'; $center.HorizontalAlignment = 'Center'
    $score = New-WSText -Text "--" -Size 38 -Weight Bold
    $score.HorizontalAlignment = 'Center'
    $label = New-WSText -Text "nota" -Size 11.5 -Brush SubTextBrush
    $label.HorizontalAlignment = 'Center'
    [void]$center.Children.Add($score); [void]$center.Children.Add($label)
    [void]$ring.Children.Add($center)
    [void]$ringStack.Children.Add($ring)
    $status = New-WSText -Text "Verificando..." -Size 15 -Weight SemiBold -Margin '0,12,0,0'
    $status.HorizontalAlignment = 'Center'
    [void]$ringStack.Children.Add($status)
    $ringCard.Child = $ringStack
    [void]$layout.Children.Add($ringCard)

    $list = New-WSUniformGrid -Columns 2 -MinItemWidth 300
    [System.Windows.Controls.Grid]::SetColumn($list, 1)
    [void]$layout.Children.Add($list)
    [void]$outer.Children.Add($layout)

    $sync.Health.Arc = $arc
    $sync.Health.Score = $score
    $sync.Health.Status = $status
    $sync.Health.List = $list
    return $outer
}

function Set-WSHealthRing {
    param([int]$Value)
    $arc = $sync.Health.Arc
    $len = [Math]::PI * (150 - 12) / 12   # circunferencia em unidades da espessura
    $dash = New-Object System.Windows.Media.DoubleCollection
    [void]$dash.Add([Math]::Max(0.01, $len * $Value / 100)); [void]$dash.Add(1000)
    $arc.StrokeDashArray = $dash
    $sync.Health.Score.Text = [string]$Value
}

function Update-WSHealthAsync {
    if (-not $sync.Health) { return }
    $sync.Health.Header.Children[1].Text = "Verificando..."
    Start-WSJob -Background -Name "Check-up de saúde" -ScriptBlock { Get-WSHealthCheck } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Score'] })[-1]
        if (-not $r) { return }
        $h = $sync.Health
        $h.Header.Children[1].Text = "$($r.Checks.Count) verificações, $($r.Warnings) ponto(s) de atenção  -  feito às $($r.Time)"
        $brush = if ($r.Score -ge 80) { 'SuccessBrush' } elseif ($r.Score -ge 55) { 'WarningBrush' } else { 'DangerBrush' }
        $h.Arc.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, $brush)
        $h.Status.Text = if ($r.Score -ge 80) { "Saúde boa" } elseif ($r.Score -ge 55) { "Precisa de atenção" } else { "Precisa de cuidados" }
        $h.Status.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $brush)

        # Anima a nota de 0 ate o valor
        $h.Target = [int]$r.Score
        $h.Current = 0
        if ($h.Timer) { $h.Timer.Stop() }
        $h.Timer = New-Object System.Windows.Threading.DispatcherTimer
        $h.Timer.Interval = [TimeSpan]::FromMilliseconds(16)
        $h.Timer.Add_Tick({
                $hh = $sync.Health
                $hh.Current = [Math]::Min($hh.Target, $hh.Current + [Math]::Max(1, [int](($hh.Target - $hh.Current) / 8)))
                Set-WSHealthRing -Value $hh.Current
                if ($hh.Current -ge $hh.Target) { $hh.Timer.Stop() }
            })
        $h.Timer.Start()

        $sync.Health.Last = $r
        $autos = @($r.Checks | Where-Object { $_.State -ne 'ok' -and $_.Auto })
        $h.FixAll.Visibility = if ($autos.Count) { 'Visible' } else { 'Collapsed' }
        if ($autos.Count) { Set-WSButtonText -Button $h.FixAll -Text "Resolver tudo ($($autos.Count))" }
        $h.List.Children.Clear()
        foreach ($c in ($r.Checks | Sort-Object @{ Expression = { switch ($_.State) { 'bad' { 0 } 'warn' { 1 } default { 2 } } } })) {
            $dotBrush = switch ($c.State) { 'bad' { 'DangerBrush' } 'warn' { 'WarningBrush' } default { 'SuccessBrush' } }
            $card = New-WSCard -Padding '14,12' -Margin '0,0,10,10'
            $g = New-Object System.Windows.Controls.Grid
            foreach ($w in 'Auto', '*', 'Auto') {
                $cd = New-Object System.Windows.Controls.ColumnDefinition
                $cd.Width = if ($w -eq '*') { New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::Auto }
                [void]$g.ColumnDefinitions.Add($cd)
            }
            $ico = New-WSIcon -Code $c.Icon -Size 17 -Brush $dotBrush -Margin '0,2,12,0'
            $ico.VerticalAlignment = 'Top'
            [void]$g.Children.Add($ico)
            $t = New-WSStack
            [void]$t.Children.Add((New-WSText -Text $c.Title -Size 11.5 -Brush SubTextBrush))
            [void]$t.Children.Add((New-WSText -Text $c.Value -Size 14 -Weight SemiBold -Wrap -Margin '0,1,0,0'))
            [void]$t.Children.Add((New-WSText -Text $c.Detail -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'))
            [System.Windows.Controls.Grid]::SetColumn($t, 1)
            [void]$g.Children.Add($t)
            if ($c.State -ne 'ok' -and $c.Fix) {
                $b = New-WSButton -Text $c.FixText -Tag $c.Fix -Margin '0,8,0,0' -OnClick { Invoke-WSHealthFix -Fix ([string]$this.Tag) }
                $b.Padding = '10,5'; $b.FontWeight = 'Normal'; $b.HorizontalAlignment = 'Left'
                [void]$t.Children.Add($b)
            }
            $card.Child = $g
            [void]$h.List.Children.Add($card)
        }
    } | Out-Null
}

function Invoke-WSHealthFixAll {
    $r = $sync.Health.Last
    if (-not $r) { return }
    $autos = @($r.Checks | Where-Object { $_.State -ne 'ok' -and $_.Auto })
    if ($autos.Count -eq 0) { return }
    $lista = ($autos | ForEach-Object { "  - $($_.Title): $($_.Value)" }) -join "`n"
    $msg = "O WINSPEED vai resolver automaticamente:`n`n$lista`n`nProgramas na inicialização e reinício ficam por sua conta (os botões continuam nos cartões). Continuar?"
    if (-not (Confirm-WSAction -Message $msg -Title "Resolver tudo")) { return }
    Start-WSJob -Name "Resolvendo os pontos de atenção" -Arguments @{ Fixes = [string[]]@($autos | ForEach-Object Auto) } -ScriptBlock { param($Fixes) Invoke-WSHealthAutoFix -Fixes $Fixes } -OnComplete {
        $res = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Done'] })[-1]
        $done = if ($res -and $res.Done.Count) { ($res.Done | ForEach-Object { "  - $_" }) -join "`n" } else { "  (nada pôde ser resolvido automaticamente; veja o registro)" }
        Show-WSMessage -Message "Resolvido:`n`n$done" -Title "Resolver tudo" | Out-Null
        Update-WSHomeInfoAsync
    } | Out-Null
}

function Invoke-WSHealthFix {
    param([string]$Fix)
    switch ($Fix) {
        'Restart' { Show-WSRestartPanel }
        'Defender' { Start-Process 'windowsdefender:' }
        'Firewall' { Start-WSJob -Name "Ligando o firewall" -ScriptBlock { Invoke-WSHealthAutoFix -Fixes @('Firewall') } | Out-Null }
        default {
            $nav = $WSPages[$Fix].Nav
            if ($nav) { $sync.UI[$nav].IsChecked = $true }
        }
    }
}

function Update-WSHomeInfoAsync {
    Start-WSJob -Background -Name "Informações do sistema" -ScriptBlock { Get-WSSystemInfo } -OnComplete {
        $info = @($args[0])[0]
        if (-not $info) { return }
        $h = $sync.Home
        $h['OS.Value'].Text = $info.OS
        $h['OS.Detail'].Text = $info.OSDetail
        $h['CPU.Value'].Text = $info.CPU
        $h['CPU.Value'].ToolTip = $info.CPU
        $h['CPU.Detail'].Text = $info.CPUDetail
        $h['GPU.Value'].Text = $info.GPU
        $h['GPU.Value'].ToolTip = $info.GPU
        $h['GPU.Detail'].Text = $info.GPUDetail
        if ($info.RamTotal) {
            $used = $info.RamTotal - $info.RamFree
            $h['RAM.Value'].Text = "{0} de {1}" -f (Format-WSSize $used), (Format-WSSize $info.RamTotal)
            $pct = [int]($used / $info.RamTotal * 100)
            $h['RAM.Detail'].Text = "$pct% utilizada"
            $h['RAM.Bar'].Value = $pct
        }
        if ($info.DiskTotal) {
            $h['Disk.Value'].Text = "{0} livres de {1}" -f (Format-WSSize $info.DiskFree), (Format-WSSize $info.DiskTotal)
            $pct = [int](($info.DiskTotal - $info.DiskFree) / $info.DiskTotal * 100)
            $type = if ($info.DiskType) { " - $($info.DiskType)" } else { '' }
            $h['Disk.Detail'].Text = "$env:SystemDrive $pct% ocupado$type"
            $h['Disk.Bar'].Value = $pct
        }
        $h['PC.Value'].Text = if ($info.Model) { $info.Model } else { $info.Computer }
        $h['PC.Value'].ToolTip = $h['PC.Value'].Text
        $h['PC.Detail'].Text = "Ligado há $($info.Uptime)"
        if ($info.PowerPlan) { $h['PC.Detail'].Text += " - energia: $($info.PowerPlan)" }
    } | Out-Null
}

function Update-WSWindowsUpgradeAsync {
    $st = $sync.Home['OS.Stack']
    if (-not $st) { return }
    if (-not $sync.Home['OS.Upgrade']) {
        $box = New-WSStack -Margin '0,8,0,0'
        [void]$st.Children.Add($box)
        $sync.Home['OS.Upgrade'] = $box
    }
    $box = $sync.Home['OS.Upgrade']
    $box.Children.Clear()
    [void]$box.Children.Add((New-WSText -Text "Procurando versão mais nova..." -Size 11.5 -Brush SubTextBrush))
    Start-WSJob -Background -Name "Verificando versão do Windows" -ScriptBlock { Get-WSWindowsUpgradeStatus } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['State'] })[-1]
        $box = $sync.Home['OS.Upgrade']
        $box.Children.Clear()
        if (-not $r) { return }
        $sync.WindowsUpgrade = $r
        $brush = switch ($r.State) { 'current' { 'SuccessBrush' } { $_ -in 'feature', 'cumulative' } { 'AccentBrush' } 'incompatible' { 'WarningBrush' } default { 'SubTextBrush' } }
        [void]$box.Children.Add((New-WSText -Text $r.Summary -Size 11.5 -Brush $brush -Wrap))
        if ($r.EndOfSupport -and $r.EndOfSupport -match '^\d{4}-\d{2}-\d{2}$') {
            [void]$box.Children.Add((New-WSText -Text ("Esta versão recebe atualizações até " + ([datetime]$r.EndOfSupport).ToString('dd/MM/yyyy')) -Size 11 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'))
        } elseif ($r.EndOfSupport -match 'End of') {
            [void]$box.Children.Add((New-WSText -Text "Esta versão não recebe mais atualizações nas edições Home e Pro." -Size 11 -Brush WarningBrush -Wrap -Margin '0,2,0,0'))
        }
        if ($r.State -in 'feature', 'cumulative' -or ($r.State -eq 'incompatible' -and $r.NewRevision)) {
            $txt = if ($r.State -eq 'feature') { "Atualizar para $($r.NewVersion)" } else { "Instalar atualização" }
            $b = New-WSButton -Text $txt -Icon 0xE896 -Kind Primary -Margin '0,6,0,0' -OnClick { Start-WSWindowsUpgrade }
            $b.Padding = '10,5'; $b.HorizontalAlignment = 'Left'
            [void]$box.Children.Add($b)
        }
    } | Out-Null
}

function Start-WSWindowsUpgrade {
    $r = $sync.WindowsUpgrade
    if (-not $r) { return }
    if ($r.State -eq 'feature') {
        $msg = "Atualizar o Windows $($r.Product) $($r.Version) para $($r.NewVersion).`n`nO WINSPEED tenta primeiro pelo Windows Update (mais rápido) e, se ainda não estiver liberada para este PC, usa o Assistente de Instalação oficial da Microsoft. Os dois mantêm seus arquivos, programas e configurações, leva de 30 minutos a 2 horas e reinicia o PC algumas vezes.`n`nAntes: crie um ponto de restauração (Ações rápidas) e deixe o notebook na tomada."
        if (-not $r.EnoughSpace) { $msg += "`n`nAtenção: só há $($r.FreeGB) GB livres no $env:SystemDrive. A atualização precisa de uns 20 GB; faça a Limpeza antes." }
        $checks = @(Test-WSUpgradeSafety)
        $blocks = @($checks | Where-Object Level -eq 'block')
        $warns = @($checks | Where-Object Level -eq 'warn')
        if ($checks.Count) { $msg += "`n`nVerificação de segurança:`n" + (($checks | ForEach-Object { $(switch ($_.Level) { 'block' { "[IMPEDE] " } 'warn' { "[ATENÇÃO] " } default { "- " } }) + $_.Text }) -join "`n") }
        if ($blocks.Count) {
            Show-WSMessage -Message ($msg + "`n`nResolva os itens marcados com IMPEDE antes de atualizar.") -Title "Atualizar o Windows" -Icon Warning | Out-Null
            return
        }
        if ($warns | Where-Object { $_.Text -match 'Corrigir inicializa' }) {
            if (Confirm-WSAction -Message ($msg + "`n`nCorrigir a inicialização agora (recomendado) antes de atualizar?") -Title "Atualizar o Windows") { Start-WSBootRepair; return }
        }
        if (-not (Confirm-WSAction -Message ($msg + "`n`nContinuar?") -Title "Atualizar o Windows")) { return }
        $isWin11 = ($r.Product -eq '11')
        Start-WSJob -Name "Atualizando o Windows para $($r.NewVersion)" -Arguments @{ V = [string]$r.NewVersion; W11 = $isWin11 } -ScriptBlock {
            param($V, $W11)
            New-WSRestorePoint -Description "Antes do upgrade do Windows (WINSPEED)"
            if ($W11 -and $V -match '^\d{2}H\d$') {
                $wu = Install-WSFeatureUpdateViaWU -Version $V
                if ($wu.Installed) { return "A versão $V foi instalada pelo Windows Update. Reinicie o PC para concluir (botão Reiniciar, embaixo)." }
            }
            [void](Start-WSWindowsUpgradeAssistant)
            return "O Windows Update ainda não oferece a $V para este PC, então abri o Assistente de Instalação oficial. O app Verificação de Integridade do PC já foi instalado, então ele não vai mais ficar pedindo. Clique em Atualizar/Aceitar e instalar nele."
        } -OnComplete {
            $m = @($args[0] | Where-Object { $_ -is [string] })[-1]
            if ($m) { Show-WSMessage -Message $m -Title "Atualizar o Windows" | Out-Null }
        } | Out-Null
        return
    }
    # Atualizacao mensal: abre a lista para escolher o que instalar (corretivas primeiro)
    $sync.UI.NavUpdates.IsChecked = $true
    Update-WSPendingUpdateList
}

function Invoke-WSQuickOptimize {
    $preset = $sync.configs.presets.'Recomendado'
    $names = @($preset.tweaks | ForEach-Object { "  - " + $sync.configs.tweaks.$_.name }) -join "`n"
    $msg = "A otimização rápida vai aplicar:`n`n$names`n  - Limpeza de arquivos temporários`n`nDeseja continuar?"
    if (-not (Confirm-WSAction -Message $msg -Title "Otimização rápida")) { return }
    $cleanup = @(Get-WSCleanupTargets | Where-Object Default | ForEach-Object Key)
    Start-WSJob -Name "Otimização rápida" -Arguments @{ Tweaks = [string[]]$preset.tweaks; Cleanup = [string[]]$cleanup } -ScriptBlock {
        param($Tweaks, $Cleanup)
        Invoke-WSTweaks -Keys $Tweaks
        $freed = Invoke-WSCleanup -Keys $Cleanup
        return $freed
    } -OnComplete {
        if ($sync.LastJobCancelled) { return }
        $freed = @($args[0])[-1]
        Show-WSMessage -Message ("Otimização concluída! {0} liberados.`n`nReinicie o computador para que todas as mudanças tenham efeito." -f (Format-WSSize $freed)) -Title "WINSPEED" | Out-Null
        Update-WSHomeInfoAsync
    } | Out-Null
}

# ------------------------------------------------------------------ Apps ----
function Update-WSAppCount {
    $n = @($sync.Controls['apps'].Values | Where-Object { $_.IsChecked }).Count
    Set-WSButtonText -Button $sync.UI.AppsInstallButton -Text "Instalar selecionados ($n)"
    Set-WSButtonText -Button $sync.UI.AppsUninstallButton -Text "Desinstalar ($n)"
}

function Get-WSChecked {
    param([string]$Group)
    $boxes = $sync.Controls[$Group]
    if (-not $boxes) { return @() }
    return @($boxes.Keys | Where-Object { $boxes[$_].IsChecked } | Sort-Object)
}

function Build-WSAppsPage {
    param($Page)
    $sync.AppCategory = ''
    $sync.OnlySelected = $false
    $categories = @("Navegadores", "Comunicação", "Utilitários", "Multimídia", "Documentos e escritório", "Jogos", "Desenvolvimento", "Ferramentas Microsoft", "Ferramentas Pro", "Servidores e streaming", "Segurança")
    $newCategories = @{ "Segurança" = '2026-12-26' }
    foreach ($item in Get-WSItems $sync.configs.apps) { if ($categories -notcontains $item.Value.category) { $categories += $item.Value.category } }

    # Filtros por categoria
    $chips = New-WSWrap -Margin '0,0,0,4'
    $sync.AppChips = New-Object System.Collections.ArrayList
    foreach ($cat in @("Todas") + $categories) {
        $chip = New-Object System.Windows.Controls.Primitives.ToggleButton
        $chip.Style = $sync.Form.FindResource('Chip')
        $chip.Content = $cat
        if (Test-WSNew $newCategories[$cat]) {
            $label = New-WSStack -Orientation Horizontal
            $text = New-Object System.Windows.Controls.TextBlock   # sem cor propria: acompanha a do filtro
            $text.Text = $cat
            [void]$label.Children.Add($text)
            [void]$label.Children.Add((New-WSNewTag -Margin '8,0,0,0'))
            $chip.Content = $label
        }
        $chip.Tag = if ($cat -eq "Todas") { '' } else { $cat }
        $chip.IsChecked = ($cat -eq "Todas")
        $chip.Add_Click({
                foreach ($c in $sync.AppChips) { $c.IsChecked = $false }
                $this.IsChecked = $true
                $sync.AppCategory = [string]$this.Tag
                Update-WSFilter
            })
        [void]$sync.AppChips.Add($chip)
        [void]$chips.Children.Add($chip)
    }
    [void]$Page.Toolbar.Children.Add($chips)

    # Acoes
    $actions = New-WSWrap
    $sync.UI.AppsInstallButton = New-WSButton -Text "Instalar selecionados (0)" -Icon 0xE896 -Kind Primary -OnClick {
        $keys = Get-WSChecked -Group apps
        if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
        Start-WSJob -Name "Instalando $($keys.Count) aplicativo(s)" -Arguments @{ Keys = [string[]]$keys; Manager = $(if ($sync.PackageManager) { [string]$sync.PackageManager } else { 'winget' }) } -ScriptBlock {
            param($Keys, $Manager) Invoke-WSApps -Keys $Keys -Action install -Manager $Manager
        } -OnComplete {
            $r = @($args[0])[-1]
            if ($r) {
                $msg = "Instalação concluída: $(@($r.Ok).Count) com sucesso."
                if (@($r.Failed).Count) { $msg += "`n`nNão foi possível instalar: " + (@($r.Failed) -join ', ') }
                Show-WSMessage -Message $msg -Title "Aplicativos" | Out-Null
            }
            Update-WSAppInventory
        } | Out-Null
    }
    $sync.UI.AppsUninstallButton = New-WSButton -Text "Desinstalar (0)" -Icon 0xE74D -Kind Danger -OnClick {
        $keys = Get-WSChecked -Group apps
        if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
        if (-not (Confirm-WSAction -Message "Desinstalar $($keys.Count) aplicativo(s) selecionado(s)?" -Title "Desinstalar")) { return }
        Start-WSJob -Name "Desinstalando $($keys.Count) aplicativo(s)" -Arguments @{ Keys = [string[]]$keys; Manager = $(if ($sync.PackageManager) { [string]$sync.PackageManager } else { 'winget' }) } -ScriptBlock {
            param($Keys, $Manager) Invoke-WSApps -Keys $Keys -Action uninstall -Manager $Manager
        } -OnComplete { Update-WSAppInventory } | Out-Null
    }
    [void]$actions.Children.Add($sync.UI.AppsInstallButton)
    [void]$actions.Children.Add($sync.UI.AppsUninstallButton)
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar todos os apps" -Icon 0xE895 -OnClick {
                Start-WSJob -Name "Atualizando todos os aplicativos" -Arguments @{ Manager = $sync.PackageManager } -ScriptBlock { param($Manager) Update-WSAllApps -Manager $Manager } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Detectar instalados" -Icon 0xE773 -ToolTip "Marca os apps do catálogo já instalados e lista todos os outros programas do PC" -OnClick { Update-WSAppInventory -ShowOthers }))
    $only = New-Object System.Windows.Controls.Primitives.ToggleButton
    $only.Style = $sync.Form.FindResource('Chip')
    $only.Content = "Mostrar só os selecionados"
    $only.Margin = '0,0,8,8'
    $only.Padding = '14,8'
    $only.Add_Click({ $sync.OnlySelected = [bool]$this.IsChecked; Update-WSFilter })
    [void]$actions.Children.Add($only)
    [void]$actions.Children.Add((New-WSButton -Text "Limpar seleção" -Icon 0xE894 -OnClick {
                foreach ($cb in $sync.Controls['apps'].Values) { $cb.IsChecked = $false }
                Update-WSAppCount
            }))
    [void]$Page.Toolbar.Children.Add($actions)

    # Lista de apps agrupada por categoria
    if (-not $sync.Markers) { $sync.Markers = @{} }
    $sync.Markers['apps'] = @{}
    $sync.AppGroups = @{}
    $groups = @{}
    foreach ($cat in $categories) {
        $section = New-WSStack -Margin '0,0,0,8'
        [void]$section.Children.Add((New-WSSectionHeader -Title $cat))
        $wrap = New-WSWrap
        [void]$section.Children.Add($wrap)
        $groups[$cat] = $wrap
        $sync.AppGroups[$cat] = $section
        [void]$Page.Body.Children.Add($section)
    }
    foreach ($item in Get-WSItems $sync.configs.apps) {
        $app = $item.Value
        $badge = if ($app.foss) { "Livre" } else { '' }
        $card = New-WSCheckRow -Group apps -Key $item.Key -Title $app.name -Description $app.description -Badge $badge -BadgeBrush SuccessBrush `
            -Width 292 -Page Apps -Category $app.category
        $card.Height = 86
        $cb = $sync.Controls['apps'][$item.Key]
        $desc = $cb.Content.Children[1]
        $desc.MaxHeight = 34
        $desc.TextTrimming = 'CharacterEllipsis'
        $cb.ToolTip = "$($app.description)`n$($app.link)`nWinGet: $($app.winget)"
        $cb.Add_Click({ Update-WSAppCount })
        # Selo "Instalado" e link do site
        $titleRow = $cb.Content.Children[0]
        $marker = New-WSBadge -Text "Instalado" -Brush AccentBrush
        $marker.Visibility = 'Collapsed'
        [void]$titleRow.Children.Add($marker)
        $sync.Markers['apps'][$item.Key] = $marker
        $link = New-Object System.Windows.Controls.Button
        $link.Style = $sync.Form.FindResource('LinkButton')
        $link.Content = New-WSIcon -Code 0xE8A7 -Size 12 -Brush SubTextBrush -Margin '8,0,0,0'
        $link.Tag = $app.link
        $link.ToolTip = "Abrir o site: $($app.link)"
        $link.Add_Click({ Start-Process $this.Tag })
        [void]$titleRow.Children.Add($link)
        $act = New-Object System.Windows.Controls.Button
        $act.Style = $sync.Form.FindResource('LinkButton')
        $act.Content = New-WSIcon -Code 0xE896 -Size 12 -Brush AccentBrush -Margin '8,0,0,0'
        $act.Tag = $item.Key
        $act.ToolTip = "Instalar só este app"
        $act.Add_Click({ Start-WSSingleApp -Key ([string]$this.Tag) })
        [void]$titleRow.Children.Add($act)
        if (-not $sync.AppActionButtons) { $sync.AppActionButtons = @{} }
        $sync.AppActionButtons[$item.Key] = $act
        $titleRow.Children[0].MaxWidth = 150
        $titleRow.Children[0].TextWrapping = 'NoWrap'
        $titleRow.Children[0].TextTrimming = 'CharacterEllipsis'
        if (Test-WSNew $app.novo) {
            # Na borda de cima do cartao, para nao tirar espaco do nome e dos botoes
            $tag = New-WSNewTag -Margin '0,-21,0,0'
            $tag.HorizontalAlignment = 'Right'
            $tag.VerticalAlignment = 'Top'
            $tag.IsHitTestVisible = $false
            $holder = New-Object System.Windows.Controls.Grid
            $card.Child = $null
            [void]$holder.Children.Add($cb)
            [void]$holder.Children.Add($tag)
            $card.Child = $holder
        }
        [void]$groups[$app.category].Children.Add($card)
    }
    # Todos os outros programas do PC (aparece depois de Detectar instalados)
    $sync.UI.OtherPrograms = New-WSStack -Margin '0,8,0,8'
    [void]$Page.Body.Children.Add($sync.UI.OtherPrograms)
    Update-WSAppInventory
}

function Set-WSAppInstalledState {
    param([string[]]$Installed)
    $sync.AppsInstalled = @($Installed)
    foreach ($k in $sync.Markers['apps'].Keys) {
        $on = $Installed -contains $k
        $sync.Markers['apps'][$k].Visibility = if ($on) { 'Visible' } else { 'Collapsed' }
        $b = $sync.AppActionButtons[$k]
        if ($b) {
            $b.Content = New-WSIcon -Code $(if ($on) { 0xE74D } else { 0xE896 }) -Size 12 -Brush $(if ($on) { 'DangerBrush' } else { 'AccentBrush' }) -Margin '8,0,0,0'
            $b.ToolTip = if ($on) { "Desinstalar só este app" } else { "Instalar só este app" }
        }
    }
}

function Update-WSAppInventory {
    param([switch]$ShowOthers)
    if ($ShowOthers) { $sync.ShowOtherPrograms = $true }
    # Com pouca memoria, o WinGet so entra na deteccao quando o usuario pede (Detectar instalados)
    $quick = (Test-WSLowMemory) -and -not $ShowOthers
    Start-WSJob -Background -Name "Detectando aplicativos instalados" -Arguments @{ Q = $quick } -ScriptBlock { param($Q) Get-WSAppInventory -Quick:$Q } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['CatalogInstalled'] })[-1]
        if (-not $r) { return }
        Set-WSAppInstalledState -Installed $r.CatalogInstalled
        Set-WSStatus -Text "$(@($r.CatalogInstalled).Count) app(s) do catálogo e $(@($r.OtherPrograms).Count) outro(s) programa(s) instalados." -Percent -2
        if ($sync.ShowOtherPrograms) { Show-WSOtherPrograms -Programs @($r.OtherPrograms) }
    } | Out-Null
}

function Show-WSOtherPrograms {
    param($Programs)
    $box = $sync.UI.OtherPrograms
    if (-not $box) { return }
    $box.Children.Clear()
    [void]$box.Children.Add((New-WSSectionHeader -Title "Outros programas instalados ($(@($Programs).Count))" -Subtitle "Programas do PC que não fazem parte do catálogo do WINSPEED." -Icon 0xE71D))
    foreach ($p in @($Programs)) {
        $detail = (@($p.Version, $p.Publisher, $(if ($p.SizeMB) { "$($p.SizeMB) MB" })) | Where-Object { $_ }) -join '  |  '
        $btn = New-WSButton -Text "Desinstalar" -Icon 0xE74D -Tag $p -Margin '0' -OnClick {
            $pp = $this.Tag
            if (-not (Confirm-WSAction -Message "Desinstalar $($pp.Name)?`n`nO desinstalador do próprio programa pode abrir uma janela." -Title "Desinstalar")) { return }
            Start-WSJob -Name "Desinstalando $($pp.Name)" -Arguments @{ N = $pp.Name; U = $pp.Uninstall; Q = $pp.QuietUninstall } -ScriptBlock { param($N, $U, $Q) Uninstall-WSProgram -Name $N -Uninstall $U -QuietUninstall $Q } -OnComplete { Update-WSAppInventory } | Out-Null
        }
        [void]$box.Children.Add((New-WSListRow -Icon 0xE7B8 -Title $p.Name -Detail $detail -Right $btn -Margin '0,0,0,6'))
    }
}

function Start-WSSingleApp {
    param([string]$Key)
    $app = $sync.configs.apps.$Key
    if (-not $app) { return }
    $installed = @($sync.AppsInstalled) -contains $Key
    $action = if ($installed) { 'uninstall' } else { 'install' }
    if ($installed -and -not (Confirm-WSAction -Message "Desinstalar $($app.name)?" -Title "Desinstalar")) { return }
    $verb = if ($installed) { "Desinstalando" } else { "Instalando" }
    Start-WSJob -Name "$verb $($app.name)" -Arguments @{ Keys = [string[]]@($Key); Action = $action; Manager = [string]$sync.PackageManager } -ScriptBlock {
        param($Keys, $Action, $Manager) if (-not $Manager) { $Manager = 'winget' }; Invoke-WSApps -Keys $Keys -Action $Action -Manager $Manager
    } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Ok'] })[-1]
        if ($r -and @($r.Failed).Count) { Show-WSMessage -Message ("Não foi possível concluir: " + (@($r.Failed) -join ', ') + ". Veja o registro.") -Title "Aplicativos" -Icon Warning | Out-Null }
        Update-WSAppInventory
    } | Out-Null
}

# --------------------------------------------------------------- Ajustes ----
function Update-WSTweakCount {
    $n = (Get-WSChecked -Group tweaks).Count
    Set-WSButtonText -Button $sync.UI.TweaksApplyButton -Text "Aplicar selecionados ($n)"
}

function Set-WSPreset {
    param([string]$Name)
    $preset = $sync.configs.presets.$Name
    foreach ($k in $sync.Controls['tweaks'].Keys) {
        $sync.Controls['tweaks'][$k].IsChecked = ($preset.tweaks -contains $k)
    }
    Update-WSTweakCount
    Set-WSStatus -Text "Perfil '$Name' selecionado. Revise e clique em Aplicar." -Percent -2
}

function Build-WSTweaksPage {
    param($Page)
    $presetRow = New-WSWrap
    $label = New-WSText -Text "Perfis prontos:" -Weight SemiBold -Margin '0,8,12,0'
    [void]$presetRow.Children.Add($label)
    foreach ($p in Get-WSItems $sync.configs.presets) {
        $b = New-WSButton -Text $p.Key -Tag $p.Key -ToolTip $p.Value.description -OnClick { Set-WSPreset -Name $this.Tag }
        [void]$presetRow.Children.Add($b)
    }
    [void]$presetRow.Children.Add((New-WSButton -Text "Limpar" -Icon 0xE894 -OnClick {
                foreach ($cb in $sync.Controls['tweaks'].Values) { $cb.IsChecked = $false }
                Update-WSTweakCount
            }))
    [void]$Page.Toolbar.Children.Add($presetRow)

    $actions = New-WSWrap
    $sync.UI.TweaksApplyButton = New-WSButton -Text "Aplicar selecionados (0)" -Icon 0xE73E -Kind Primary -OnClick {
        $keys = Get-WSChecked -Group tweaks
        if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um ajuste ou escolha um perfil pronto." | Out-Null; return }
        $advanced = @($keys | Where-Object { $sync.configs.tweaks.$_.category -eq 'avancado' } | ForEach-Object { "  - " + $sync.configs.tweaks.$_.name })
        if ($advanced.Count) {
            if (-not (Confirm-WSAction -Message ("Você selecionou ajustes avançados:`n`n" + ($advanced -join "`n") + "`n`nEles alteram ou removem componentes do Windows. Deseja continuar?") -Title "Ajustes avançados")) { return }
        }
        if ($keys -notcontains 'TweakRestorePoint') {
            $answer = Show-WSMessage -Message "Recomendamos criar um ponto de restauração antes. Deseja criar um agora?" -Title "Ponto de restauração" -Buttons YesNo -Icon Question
            if ($answer -eq 'Yes') { $keys = @('TweakRestorePoint') + $keys }
        }
        Start-WSJob -Name "Aplicando $($keys.Count) ajuste(s)" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSTweaks -Keys $Keys } -OnComplete {
            if ($sync.LastJobCancelled) { return }
            $msg = "Ajustes aplicados! Alguns só terão efeito depois de reiniciar o computador."
            if (@($sync.SkippedTweaks).Count) { $msg += "`n`nNão aplicados, porque este PC tem pouca memória RAM para eles:`n  - " + (@($sync.SkippedTweaks) -join "`n  - ") }
            Show-WSMessage -Message $msg -Title "Ajustes" | Out-Null
        } | Out-Null
    }
    [void]$actions.Children.Add($sync.UI.TweaksApplyButton)
    [void]$actions.Children.Add((New-WSButton -Text "Desfazer selecionados" -Icon 0xE7A7 -OnClick {
                $keys = @(Get-WSChecked -Group tweaks | Where-Object { $_ -ne 'TweakRestorePoint' })
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione os ajustes que deseja desfazer." | Out-Null; return }
                if (-not (Confirm-WSAction -Message "Restaurar o padrão do Windows para $($keys.Count) ajuste(s)?" -Title "Desfazer ajustes")) { return }
                Start-WSJob -Name "Desfazendo $($keys.Count) ajuste(s)" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSTweaks -Keys $Keys -Undo } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Escanear o PC" -Icon 0xE773 -ToolTip "Mostra o que já está aplicado neste PC em todas as telas" -OnClick { Start-WSPcScan }))
    [void]$actions.Children.Add((New-WSButton -Text "Marcar os já aplicados" -Icon 0xE73A -ToolTip "Marca na lista só os ajustes que este PC já tem" -OnClick {
                if (-not $sync.TweakStates) { Show-WSMessage -Message "Aguarde a verificação dos ajustes terminar." | Out-Null; return }
                $n = Select-WSAppliedTweaks
                Write-WSLog "$n ajuste(s) já aplicados foram marcados." -Level OK
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Salvar meus ajustes" -Icon 0xE74E -ToolTip "Salva num arquivo .json os ajustes, apps, bloatware e personalizações escolhidos. Serve para outro PC e para a ISO personalizada." -OnClick { Export-WSSelectionDialog }))
    [void]$actions.Children.Add((New-WSButton -Text "Importar ajustes" -Icon 0xE8E5 -ToolTip "Marca as opções de um arquivo .json salvo pelo WINSPEED" -OnClick {
                $f = Select-WSOpenFile -Filter "Configuração do WINSPEED (*.json)|*.json" -Title "Importar ajustes"
                if ($f) { Import-WSSelection -Path $f }
            }))
    [void]$Page.Toolbar.Children.Add($actions)
    $sync.UI.TweaksSavedInfo = New-WSText -Text "Sua seleção é salva automaticamente e volta marcada na próxima vez que você abrir o WINSPEED." -Size 11.5 -Brush SubTextBrush -Margin '0,2,0,4'
    [void]$Page.Toolbar.Children.Add($sync.UI.TweaksSavedInfo)

    $sections = @(
        @{ Id = 'essencial'; Title = "Essenciais"; Sub = "Seguros para qualquer computador. Recomendados para todos."; Icon = 0xE73E; Brush = 'SuccessBrush' },
        @{ Id = 'privacidade'; Title = "Privacidade"; Sub = "Menos rastreamento, anúncios e coleta de dados."; Icon = 0xE72E; Brush = 'AccentBrush' },
        @{ Id = 'jogos'; Title = "Desempenho e jogos"; Sub = "Menos latência e mais prioridade para jogos e programas pesados."; Icon = 0xE7FC; Brush = 'AccentBrush' },
        @{ Id = 'memoria'; Title = "Memória"; Sub = "Menos programas ocupando a RAM sem você usar."; Icon = 0xE950; Brush = 'AccentBrush' },
        @{ Id = 'discos'; Title = "Discos (HD e SSD)"; Sub = "Menos leituras e gravações desnecessárias."; Icon = 0xEDA2; Brush = 'AccentBrush' },
        @{ Id = 'janelas'; Title = "Janelas e menus"; Sub = "Janelas, menus e Explorador abrindo mais rápido."; Icon = 0xE737; Brush = 'AccentBrush' },
        @{ Id = 'avancado'; Title = "Avançados"; Sub = "Use com cuidado: alguns ajustes removem componentes do Windows. Leia a descrição de cada um."; Icon = 0xE7BA; Brush = 'WarningBrush' }
    )
    foreach ($s in $sections) {
        [void]$Page.Body.Children.Add((New-WSSectionHeader -Title $s.Title -Subtitle $s.Sub -Icon $s.Icon -Brush $s.Brush))
        $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
        foreach ($item in Get-WSItems $sync.configs.tweaks) {
            if ($item.Value.category -ne $s.Id) { continue }
            $badge = if (Test-WSNew $item.Value.novo) { 'NOVO' } else { '' }
            $row = New-WSCheckRow -Group tweaks -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Badge $badge -BadgeBrush AccentBrush -Page Tweaks
            $sync.Controls['tweaks'][$item.Key].Add_Click({ Update-WSTweakCount })
            [void]$grid.Children.Add($row)
        }
        [void]$Page.Body.Children.Add($grid)
    }
    $sync.Controls['tweaks']['TweakRestorePoint'].IsChecked = $true
    Update-WSTweakCount
    Add-WSRowMarkers -Group tweaks
    Update-WSTweakStatus
}

# ---------------------------------------------------------- Personalizar ----
function Build-WSCustomizePage {
    param($Page)
    $info = New-WSText -Text "As preferências são aplicadas na hora em que você clica no interruptor. Algumas reiniciam o Explorador de Arquivos (a barra de tarefas pisca por um instante)." -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,0,0,8'
    [void]$Page.Toolbar.Children.Add($info)

    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    foreach ($item in Get-WSItems $sync.configs.toggles) {
        if ($item.Value.type -eq 'combo') { continue }
        $row = New-WSToggleRow -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Page Customize
        $sw = $sync.Controls['toggles'][$item.Key]
        $sw.Add_Click({
                $key = [string]$this.Tag
                $on = [bool]$this.IsChecked
                $name = $sync.configs.toggles.$key.name
                $started = Start-WSJob -Name "$name - $(if ($on) { 'ligando' } else { 'desligando' })" -Arguments @{ Key = $key; On = $on } -ScriptBlock {
                    param($Key, $On) Invoke-WSTweak -Key $Key -Source toggles -Undo:(-not $On)
                }
                if (-not $started) { $this.IsChecked = -not $on }
            })
        [void]$grid.Children.Add($row)
    }
    [void]$Page.Body.Children.Add($grid)

    # Opcoes com lista (ex.: Multiplane Overlay)
    foreach ($item in Get-WSItems $sync.configs.toggles) {
        if ($item.Value.type -ne 'combo') { continue }
        $card = New-WSCard -Padding '16,14' -Margin '0,0,10,10'
        $g = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
        [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1)
        $text = New-WSStack -Margin '0,0,14,0'
        [void]$text.Children.Add((New-WSText -Text $item.Value.name -Weight SemiBold))
        [void]$text.Children.Add((New-WSText -Text $item.Value.description -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0'))
        [void]$g.Children.Add($text)
        $combo = New-Object System.Windows.Controls.ComboBox
        $combo.Width = 240
        $combo.Tag = $item.Key
        $combo.IsEnabled = $false
        $combo.VerticalAlignment = 'Center'
        foreach ($opt in $item.Value.items) { [void]$combo.Items.Add($opt) }
        $combo.Add_SelectionChanged({
                if ($sync.SuppressCombo) { return }
                $key = [string]$this.Tag
                $option = [string]$this.SelectedItem
                Start-WSJob -Name "Multiplane Overlay: $option" -Arguments @{ Key = $key; Option = $option } -ScriptBlock { param($Key, $Option) Set-WSCombo -Key $Key -Option $Option } | Out-Null
            })
        [System.Windows.Controls.Grid]::SetColumn($combo, 1)
        [void]$g.Children.Add($combo)
        $card.Child = $g
        $sync.Controls['toggles'][$item.Key] = $combo
        Register-WSFilterItem -Page Customize -Container $card -Text "$($item.Value.name) $($item.Value.description)"
        [void]$Page.Body.Children.Add($card)
    }

    Update-WSToggleStates
}

function Update-WSToggleStates {
    if (-not $sync.Controls['toggles']) { return }
    Start-WSJob -Background -Name "Lendo preferências" -ScriptBlock { Get-WSAllToggleStates } -OnComplete {
        $states = @($args[0])[0]
        if (-not $states) { return }
        $sync.SuppressCombo = $true
        foreach ($k in $sync.Controls['toggles'].Keys) {
            $c = $sync.Controls['toggles'][$k]
            if ($c -is [System.Windows.Controls.ComboBox]) {
                $c.SelectedItem = $states[$k]
            } else {
                $c.IsChecked = [bool]$states[$k]
            }
            $c.IsEnabled = $true
        }
        $sync.SuppressCombo = $false
        $sync.TogglesLoaded = $true
    } | Out-Null
}
