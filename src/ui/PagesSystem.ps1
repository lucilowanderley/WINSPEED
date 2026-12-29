# ============================================================================
#  Paginas: Bloatware, Limpeza, Inicializacao, Reparos, Atualizacoes,
#           Rede e energia, Configuracoes
# ============================================================================

# ------------------------------------------------------------- Bloatware ----
function Update-WSAppxStatus {
    Start-WSJob -Background -Name "Verificando apps instalados" -ScriptBlock { Get-WSInstalledAppx } -OnComplete {
        $state = @($args[0])[0]
        if (-not $state) { return }
        foreach ($k in $sync.Markers['appx'].Keys) {
            $m = $sync.Markers['appx'][$k]
            if ($state[$k]) {
                $m.Child.Text = "Instalado"
                $m.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'SuccessBrush')
                $m.Child.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SuccessBrush')
            } else {
                $m.Child.Text = "Não instalado"
                $m.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'SubTextBrush')
                $m.Child.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
            }
            $m.Visibility = 'Visible'
        }
    } | Out-Null
}

function Build-WSBloatPage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Remover selecionados" -Icon 0xE74D -Kind Primary -OnClick {
                $keys = Get-WSChecked -Group appx
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
                $names = @($keys | ForEach-Object { "  - " + $sync.configs.appx.items.$_.name }) -join "`n"
                if (-not (Confirm-WSAction -Message "Remover para todos os usuários:`n`n$names`n`nVocê pode reinstalar depois pela Microsoft Store." -Title "Remover apps")) { return }
                Start-WSJob -Name "Removendo $($keys.Count) app(s) do Windows" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Remove-WSAppxList -Keys $Keys } -OnComplete { Update-WSAppxStatus } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Reinstalar selecionados" -Icon 0xE72C -OnClick {
                $keys = Get-WSChecked -Group appx
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
                Start-WSJob -Name "Reinstalando $($keys.Count) app(s)" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Install-WSAppxList -Keys $Keys } -OnComplete { Update-WSAppxStatus } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Selecionar recomendados" -Icon 0xE73A -OnClick {
                foreach ($k in $sync.Controls['appx'].Keys) { $sync.Controls['appx'][$k].IsChecked = ($sync.configs.appx.recommended -contains $k) }
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Limpar seleção" -Icon 0xE894 -OnClick {
                foreach ($cb in $sync.Controls['appx'].Values) { $cb.IsChecked = $false }
            }))
    [void]$Page.Toolbar.Children.Add($actions)

    if (-not $sync.Markers) { $sync.Markers = @{} }
    $sync.Markers['appx'] = @{}
    $byCategory = [ordered]@{}
    foreach ($item in Get-WSItems $sync.configs.appx.items) {
        $cat = $item.Value.category
        if (-not $byCategory.Contains($cat)) { $byCategory[$cat] = New-Object System.Collections.ArrayList }
        [void]$byCategory[$cat].Add($item)
    }
    foreach ($cat in $byCategory.Keys) {
        [void]$Page.Body.Children.Add((New-WSSectionHeader -Title $cat))
        $grid = New-WSUniformGrid -Columns 3 -MinItemWidth 270
        foreach ($item in $byCategory[$cat]) {
            $row = New-WSCheckRow -Group appx -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Page Bloat
            $titleRow = $sync.Controls['appx'][$item.Key].Content.Children[0]
            $marker = New-WSBadge -Text "..." -Brush SubTextBrush
            $marker.Visibility = 'Collapsed'
            [void]$titleRow.Children.Add($marker)
            $sync.Markers['appx'][$item.Key] = $marker
            [void]$grid.Children.Add($row)
        }
        [void]$Page.Body.Children.Add($grid)
    }
    Update-WSAppxStatus
}

# --------------------------------------------------------------- Limpeza ----
function Update-WSCleanupTotal {
    $total = 0L
    foreach ($k in $sync.Controls['cleanup'].Keys) {
        if ($sync.Controls['cleanup'][$k].IsChecked -and $sync.CleanupSizes -and $sync.CleanupSizes[$k] -gt 0) { $total += $sync.CleanupSizes[$k] }
    }
    $sync.UI.CleanupTotal.Text = if ($sync.CleanupSizes) { "Espaço a liberar: " + (Format-WSSize $total) } else { "Clique em Analisar para calcular o espaço" }
}

function Set-WSCleanupSizes {
    param([hashtable]$Sizes)
    if (-not $sync.CleanupSizes) { $sync.CleanupSizes = @{} }
    foreach ($k in $Sizes.Keys) {
        $sync.CleanupSizes[$k] = $Sizes[$k]
        $v = $Sizes[$k]
        if ($sync.CleanupLabels[$k]) { $sync.CleanupLabels[$k].Text = if ($v -lt 0) { "tamanho variável" } else { Format-WSSize $v } }
    }
    Update-WSCleanupTotal
}

function Start-WSCleanupAnalysis {
    param([switch]$Quiet)
    if (-not $sync.CleanupLabels) { return }
    if (-not $Quiet) { foreach ($t in $sync.CleanupLabels.Values) { $t.Text = "calculando..." } }
    Start-WSJob -Background -Name "Analisando o disco" -ScriptBlock { Measure-WSCleanup } -OnComplete {
        $sizes = @($args[0])[0]
        if (-not $sizes) { return }
        Set-WSCleanupSizes -Sizes $sizes
        Set-WSStatus -Text "Análise concluída." -Percent -2
    } | Out-Null
}

function Build-WSCleanupPage {
    param($Page)
    $bar = New-WSStack
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Limpar selecionados" -Icon 0xEA99 -Kind Primary -OnClick {
                $keys = @($sync.Controls['cleanup'].Keys | Where-Object { $sync.Controls['cleanup'][$_].IsChecked })
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um item." | Out-Null; return }
                if ($keys -contains 'WindowsOld') {
                    if (-not (Confirm-WSAction -Message "Apagar a pasta Windows.old impede voltar para a versão anterior do Windows. Continuar?" -Title "Windows.old")) { return }
                }
                Start-WSJob -Name "Limpando o disco" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSCleanup -Keys $Keys -Detailed } -OnComplete {
                    $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['CleanupFreed'] })[-1]
                    if (-not $r) { Start-WSCleanupAnalysis; return }
                    # Mostra na hora o que sobrou em cada item e depois confere tudo de novo
                    Set-WSCleanupSizes -Sizes $r.Remaining
                    $left = 0L
                    foreach ($v in $r.Remaining.Values) { if ($v -gt 0) { $left += $v } }
                    $msg = "Limpeza concluída! {0} liberados." -f (Format-WSSize $r.CleanupFreed)
                    if ($left -gt 1MB) { $msg += "`n`n{0} não puderam ser apagados porque estão em uso pelo Windows ou por programas abertos. Feche os programas (ou reinicie) e limpe de novo." -f (Format-WSSize $left) }
                    Show-WSMessage -Message $msg -Title "Limpeza" | Out-Null
                    Start-WSCleanupAnalysis -Quiet
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Analisar novamente" -Icon 0xE72C -OnClick { Start-WSCleanupAnalysis }))
    [void]$actions.Children.Add((New-WSButton -Text "Limpeza de Disco do Windows" -Icon 0xEDA2 -ToolTip "Abre a ferramenta cleanmgr do Windows" -OnClick { Start-Process cleanmgr.exe }))
    [void]$bar.Children.Add($actions)
    $sync.UI.CleanupTotal = New-WSText -Text "" -Size 15 -Weight SemiBold -Brush AccentBrush -Margin '0,2,0,6'
    [void]$bar.Children.Add($sync.UI.CleanupTotal)
    [void]$Page.Toolbar.Children.Add($bar)

    $sync.Controls['cleanup'] = @{}
    $sync.CleanupLabels = @{}
    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    foreach ($t in Get-WSCleanupTargets) {
        $card = New-WSCard -Padding '14,12' -Margin '0,0,10,10'
        $g = New-Object System.Windows.Controls.Grid
        $gc0 = New-Object System.Windows.Controls.ColumnDefinition; $gc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
        $gc1 = New-Object System.Windows.Controls.ColumnDefinition; $gc1.Width = [System.Windows.GridLength]::Auto
        [void]$g.ColumnDefinitions.Add($gc0); [void]$g.ColumnDefinitions.Add($gc1)
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.IsChecked = $t.Default
        $cb.Tag = $t.Key
        $content = New-WSStack
        [void]$content.Children.Add((New-WSText -Text $t.Name -Weight SemiBold))
        [void]$content.Children.Add((New-WSText -Text $t.Description -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0'))
        $cb.Content = $content
        $cb.Add_Click({ Update-WSCleanupTotal })
        [void]$g.Children.Add($cb)
        $size = New-WSText -Text "" -Size 12.5 -Weight SemiBold -Brush AccentBrush -Margin '10,0,0,0'
        $size.VerticalAlignment = 'Top'
        [System.Windows.Controls.Grid]::SetColumn($size, 1)
        [void]$g.Children.Add($size)
        $card.Child = $g
        $sync.Controls['cleanup'][$t.Key] = $cb
        $sync.CleanupLabels[$t.Key] = $size
        [void]$grid.Children.Add($card)
    }
    [void]$Page.Body.Children.Add($grid)
    Update-WSCleanupTotal
    Start-WSCleanupAnalysis
}

# --------------------------------------------------------- Inicializacao ----
function Update-WSStartupList {
    $sync.StartupList.Children.Clear()
    [void]$sync.StartupList.Children.Add((New-WSText -Text "Carregando..." -Brush SubTextBrush))
    Start-WSJob -Background -Name "Lendo programas de inicialização" -ScriptBlock { Get-WSStartupItems } -OnComplete {
        $items = @($args[0])
        $sync.StartupList.Children.Clear()
        if ($items.Count -eq 0) {
            [void]$sync.StartupList.Children.Add((New-WSText -Text "Nenhum programa configurado para iniciar com o Windows." -Brush SubTextBrush))
            return
        }
        $enabled = @($items | Where-Object Enabled).Count
        $sync.UI.StartupSummary.Text = "$enabled de $($items.Count) programas abrem com o Windows"
        foreach ($it in $items) {
            $card = New-WSCard -Padding '16,12' -Margin '0,0,0,8'
            $g = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
            $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
            [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1); [void]$g.ColumnDefinitions.Add($c2)
            [void]$g.Children.Add((New-WSIcon -Code 0xE7E8 -Size 18 -Brush AccentBrush -Margin '0,0,14,0'))
            $text = New-WSStack
            $row = New-WSStack -Orientation Horizontal
            [void]$row.Children.Add((New-WSText -Text $it.Name -Weight SemiBold))
            [void]$row.Children.Add((New-WSBadge -Text $it.Location -Brush SubTextBrush))
            [void]$text.Children.Add($row)
            $cmd = New-WSText -Text $it.Command -Size 11.5 -Brush SubTextBrush -Trim -Margin '0,3,0,0'
            $cmd.ToolTip = $it.Command
            [void]$text.Children.Add($cmd)
            [System.Windows.Controls.Grid]::SetColumn($text, 1)
            [void]$g.Children.Add($text)
            $sw = New-Object System.Windows.Controls.CheckBox
            $sw.Style = $sync.Form.FindResource('ToggleSwitch')
            $sw.IsChecked = $it.Enabled
            $sw.Tag = $it
            $sw.VerticalAlignment = 'Center'
            $sw.Margin = '14,0,0,0'
            $sw.ToolTip = "Abrir com o Windows"
            $sw.Add_Click({
                    $item = $this.Tag
                    try {
                        Set-WSStartupItem -Approved $item.Approved -Value $item.Value -Enabled ([bool]$this.IsChecked) -Name $item.Name
                    } catch {
                        Write-WSLog "Não foi possível alterar $($item.Name): $($_.Exception.Message)" -Level WARN
                        $this.IsChecked = -not $this.IsChecked
                    }
                })
            [System.Windows.Controls.Grid]::SetColumn($sw, 2)
            [void]$g.Children.Add($sw)
            $card.Child = $g
            [void]$sync.StartupList.Children.Add($card)
        }
    } | Out-Null
}

function Build-WSStartupPage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar lista" -Icon 0xE72C -OnClick { Update-WSStartupList }))
    [void]$actions.Children.Add((New-WSButton -Text "Gerenciador de Tarefas" -Icon 0xE9D9 -OnClick { Start-Process taskmgr.exe -ArgumentList '/0 /startup' }))
    [void]$actions.Children.Add((New-WSButton -Text "Pasta Inicializar" -Icon 0xE838 -OnClick { Start-Process explorer.exe -ArgumentList ([Environment]::GetFolderPath('Startup')) }))
    [void]$actions.Children.Add((New-WSButton -Text "Instalar Autoruns (avançado)" -Icon 0xE896 -ToolTip "Ferramenta da Microsoft que mostra tudo que inicia com o Windows" -OnClick {
                Start-WSJob -Name "Instalando Autoruns" -ScriptBlock { Invoke-WSApps -Keys @('autoruns') -Action install } | Out-Null
            }))
    [void]$Page.Toolbar.Children.Add($actions)
    $sync.UI.StartupSummary = New-WSText -Text "" -Size 14 -Weight SemiBold -Brush AccentBrush -Margin '0,4,0,2'
    [void]$Page.Toolbar.Children.Add($sync.UI.StartupSummary)
    [void]$Page.Toolbar.Children.Add((New-WSText -Text "Desativar um item não desinstala o programa: ele só deixa de abrir junto com o Windows, exatamente como no Gerenciador de Tarefas. Menos programas na inicialização = Windows ligando mais rápido." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,6'))
    $sync.StartupList = New-WSStack
    [void]$Page.Body.Children.Add($sync.StartupList)
    Update-WSStartupList
}

# --------------------------------------------------------------- Reparos ----
function Build-WSRepairPage {
    param($Page)
    $body = $Page.Body
    [void]$body.Children.Add((New-WSSectionHeader -Title "Reparos do sistema" -Subtitle "Corrigem problemas comuns do Windows. A maioria pede para reiniciar no final." -Icon 0xE90F))
    $wrap = New-WSWrap
    $tiles = @(
        @{ T = "Verificar e reparar o sistema"; D = "chkdsk + DISM + SFC (10 a 30 minutos)"; I = 0xE90F; A = 'SystemRepair' },
        @{ T = "Reparar o Windows Update"; D = "Limpa o cache e reinicia os serviços"; I = 0xE895; A = 'WUReset' },
        @{ T = "Reparo completo do Windows Update"; D = "Inclui DISM, SFC e redefine permissões"; I = 0xE895; A = 'WUResetFull' },
        @{ T = "Redefinir a rede"; D = "Winsock, TCP/IP e cache DNS"; I = 0xE968; A = 'NetReset' },
        @{ T = "Reinstalar o WinGet"; D = "Corrige o instalador de aplicativos"; I = 0xE896; A = 'Winget' },
        @{ T = "Sincronizar o relógio"; D = "Usa os servidores do NTP.br"; I = 0xE823; A = 'Ntp' },
        @{ T = "Criar ponto de restauração"; D = "Cópia de segurança das configurações"; I = 0xE777; A = 'Restore' },
        @{ T = "Restaurar o sistema"; D = "Volta para um ponto de restauração"; I = 0xE7A7; A = 'Rstrui' },
        @{ T = "Corrigir inicialização"; D = "Grava o boot no disco do Windows (erros 0xc00000e9 / 0xc000000e)"; I = 0xE7E8; A = 'BootFix' },
        @{ T = "Ativar servidor SSH"; D = "Acesso remoto seguro pelo OpenSSH"; I = 0xE756; A = 'SSH' },
        @{ T = "Login automático"; D = "Autologon da Sysinternals"; I = 0xE77B; A = 'Autologon' },
        @{ T = "O&O ShutUp10++"; D = "Ajustes finos de privacidade"; I = 0xE72E; A = 'OOSU' },
        @{ T = "Relatório da bateria"; D = "Saúde e capacidade da bateria (notebooks)"; I = 0xE83F; A = 'Battery' }
    )
    foreach ($t in $tiles) {
        [void]$wrap.Children.Add((New-WSActionTile -Title $t.T -Description $t.D -Icon $t.I -Tag $t.A -Width 300 -OnClick { Invoke-WSRepairAction -Action ([string]$this.Tag) }))
    }
    [void]$body.Children.Add($wrap)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Recursos opcionais do Windows" -Subtitle "Componentes extras que o Windows não instala por padrão." -Icon 0xE71D))
    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    foreach ($item in Get-WSItems $sync.configs.features) {
        [void]$grid.Children.Add((New-WSCheckRow -Group features -Key $item.Key -Title $item.Value.name -Description $item.Value.description))
    }
    [void]$body.Children.Add($grid)
    Add-WSRowMarkers -Group features
    Update-WSFeatureStatus
    [void]$body.Children.Add((New-WSButton -Text "Instalar recursos selecionados" -Icon 0xE896 -Kind Primary -Margin '0,4,0,8' -OnClick {
                $keys = Get-WSChecked -Group features
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um recurso." | Out-Null; return }
                Start-WSJob -Name "Instalando recursos do Windows" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Install-WSFeatures -Keys $Keys } -OnComplete {
                    if ($sync.LastJobCancelled) { return }
                    Show-WSMessage -Message "Recursos configurados. Reinicie o computador para concluir." -Title "Recursos" | Out-Null
                } | Out-Null
            }))
    $body.Children[$body.Children.Count - 1].HorizontalAlignment = 'Left'

    [void]$body.Children.Add((New-WSSectionHeader -Title "Painéis clássicos" -Subtitle "Atalhos para as configurações antigas do Windows." -Icon 0xE713))
    $panels = New-WSWrap
    foreach ($item in Get-WSItems $sync.configs.panels) {
        $code = [int][char]([string]$item.Value.icon)[0]
        [void]$panels.Children.Add((New-WSButton -Text $item.Value.name -Icon $code -Tag $item.Value.command -OnClick {
                    $cmd = [string]$this.Tag
                    try {
                        if ($cmd -like 'Start-Process*') { & ([scriptblock]::Create($cmd)) } else { Start-Process $cmd }
                    } catch { Write-WSLog "Não foi possível abrir: $cmd" -Level WARN }
                }))
    }
    [void]$body.Children.Add($panels)
}

function Start-WSBootRepair {
    $lay = $null
    try { $lay = Get-WSBootLayout } catch { }
    $where = if ($lay) { "Windows no disco $($lay.WindowsDisk) ($($lay.WindowsDiskName)); inicialização atual no disco $($lay.BootDisk) ($($lay.BootDiskName)); modo " + $(if ($lay.Uefi) { 'UEFI' } else { 'Legacy' }) + "." } else { '' }
    if (-not (Confirm-WSAction -Message "Corrigir inicialização grava os arquivos de boot no próprio disco do Windows (bcdboot), para o PC ligar mesmo que outro disco falhe ou seja removido. Resolve os erros 0xc00000e9 e 0xc000000e causados por boot em outro disco.`n`n$where`n`nContinuar?" -Title "Corrigir inicialização")) { return }
    Start-WSJob -Name "Corrigindo a inicialização" -ScriptBlock { New-WSRestorePoint -Description "Antes de corrigir a inicialização (WINSPEED)"; Repair-WSBoot } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['BootFixed'] })[-1]
        if (-not $r) { return }
        if ($r.NeedShrink) {
            if (Confirm-WSAction -Message (($r.Steps -join "`n") + "`n`nO WINSPEED pode encolher o $env:SystemDrive em 500 MB e criar a partição EFI. Seus arquivos não são apagados. Continuar?") -Title "Corrigir inicialização") {
                Start-WSJob -Name "Criando a partição de inicialização" -ScriptBlock { Repair-WSBoot -AllowShrink } -OnComplete {
                    $r2 = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['BootFixed'] })[-1]
                    if ($r2) { Show-WSMessage -Message (($r2.Steps | ForEach-Object { "- $_" }) -join "`n") -Title "Corrigir inicialização" | Out-Null }
                } | Out-Null
            }
            return
        }
        Show-WSMessage -Message (($r.Steps | ForEach-Object { "- $_" }) -join "`n") -Title "Corrigir inicialização" -Icon $(if ($r.BootFixed) { 'Information' } else { 'Warning' }) | Out-Null
    } | Out-Null
}

function Invoke-WSRepairAction {
    param([string]$Action)
    switch ($Action) {
        'BootFix' { Start-WSBootRepair }
        'SystemRepair' {
            if (Confirm-WSAction -Message "O reparo pode levar de 10 a 30 minutos. Deseja começar agora?" -Title "Reparar o sistema") {
                Start-WSJob -Name "Reparando o sistema" -ScriptBlock { Invoke-WSSystemRepair } | Out-Null
            }
        }
        'WUReset' { Start-WSJob -Name "Reparando o Windows Update" -ScriptBlock { Reset-WSWindowsUpdate } | Out-Null }
        'WUResetFull' {
            if (Confirm-WSAction -Message "O reparo completo inclui DISM e SFC e pode levar mais de 30 minutos. Continuar?" -Title "Reparo completo") {
                Start-WSJob -Name "Reparo completo do Windows Update" -ScriptBlock { Reset-WSWindowsUpdate -Aggressive } | Out-Null
            }
        }
        'NetReset' {
            if (Confirm-WSAction -Message "A rede será redefinida e será necessário reiniciar o computador. Continuar?" -Title "Redefinir a rede") {
                Start-WSJob -Name "Redefinindo a rede" -ScriptBlock { Reset-WSNetwork } | Out-Null
            }
        }
        'Winget' { Start-WSJob -Name "Reinstalando o WinGet" -ScriptBlock { Install-WSWinget -Force } | Out-Null }
        'Ntp' { Start-WSJob -Name "Sincronizando o relógio" -ScriptBlock { Set-WSNtpPool } | Out-Null }
        'Restore' { Start-WSJob -Name "Criando ponto de restauração" -ScriptBlock { New-WSRestorePoint -Description 'WINSPEED - manual' } | Out-Null }
        'Rstrui' { Start-Process rstrui.exe }
        'SSH' { Start-WSJob -Name "Ativando o servidor SSH" -ScriptBlock { Enable-WSSSHServer } | Out-Null }
        'Autologon' { Start-WSJob -Name "Abrindo o Autologon" -ScriptBlock { Start-WSExternalTool -Tool Autologon } | Out-Null }
        'OOSU' { Start-WSJob -Name "Abrindo o O&O ShutUp10++" -ScriptBlock { Start-WSExternalTool -Tool OOSU } | Out-Null }
        'Battery' { Start-WSJob -Name "Gerando relatório da bateria" -ScriptBlock { New-WSReport -Type Battery } | Out-Null }
    }
}

# ---------------------------------------------------------- Atualizacoes ----
function New-WSChoiceCard {
    param([string]$Title, [string]$Badge, [string]$BadgeBrush = 'AccentBrush', [string]$Text, [int]$Icon, [string]$IconBrush = 'AccentBrush', $Button)
    $card = New-WSCard -Padding '20' -Margin '0,0,12,12'
    $s = New-WSStack
    $head = New-WSWrap
    [void]$head.Children.Add((New-WSIcon -Code $Icon -Size 22 -Brush $IconBrush -Margin '0,0,12,4'))
    [void]$head.Children.Add((New-WSText -Text $Title -Size 16 -Weight SemiBold -Margin '0,0,0,4'))
    if ($Badge) { [void]$head.Children.Add((New-WSBadge -Text $Badge -Brush $BadgeBrush)) }
    [void]$s.Children.Add($head)
    [void]$s.Children.Add((New-WSText -Text $Text -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,12,0,16'))
    $Button.HorizontalAlignment = 'Left'
    [void]$s.Children.Add($Button)
    $card.Child = $s
    return $card
}

function Build-WSUpdatesPage {
    param($Page)
    $body = $Page.Body
    $grid = New-WSUniformGrid -Columns 3 -MinItemWidth 230
    $b1 = New-WSButton -Text "Usar o padrão" -Icon 0xE777 -OnClick {
        Start-WSJob -Name "Restaurando o Windows Update" -ScriptBlock { Set-WSUpdates -Mode Default } | Out-Null
    }
    $b2 = New-WSButton -Text "Aplicar recomendado" -Icon 0xE73E -Kind Primary -OnClick {
        Start-WSJob -Name "Configurando o Windows Update" -ScriptBlock { Set-WSUpdates -Mode Security } | Out-Null
    }
    $b3 = New-WSButton -Text "Desativar" -Icon 0xE711 -Kind Danger -OnClick {
        $msg = "Desativar o Windows Update interrompe as correções de segurança e deixa o computador vulnerável. Os arquivos de atualização baixados também serão apagados.`n`nTem certeza?"
        if ((Show-WSMessage -Message $msg -Title "Desativar o Windows Update" -Buttons YesNo -Icon Warning) -eq 'Yes') {
            Start-WSJob -Name "Desativando o Windows Update" -ScriptBlock { Set-WSUpdates -Mode Disable } | Out-Null
        }
    }
    [void]$grid.Children.Add((New-WSChoiceCard -Title "Padrão" -Icon 0xE895 -Button $b1 -Text "Restaura todas as configurações originais do Windows Update: atualizações, drivers e recursos chegam assim que a Microsoft libera."))
    [void]$grid.Children.Add((New-WSChoiceCard -Title "Recomendado" -Badge "Melhor escolha" -BadgeBrush SuccessBrush -Icon 0xE72E -IconBrush SuccessBrush -Button $b2 -Text "Correções de segurança continuam chegando (com 4 dias de espera). Atualizações grandes de recursos ficam adiadas por 1 ano e o Windows Update deixa de trocar seus drivers."))
    [void]$grid.Children.Add((New-WSChoiceCard -Title "Desativado" -Badge "Não recomendado" -BadgeBrush DangerBrush -Icon 0xE7BA -IconBrush DangerBrush -Button $b3 -Text "Desliga completamente o Windows Update. Use apenas em situações específicas, como máquinas offline. Seu PC deixa de receber correções de segurança."))
    [void]$body.Children.Add($grid)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Atualizações pendentes" -Subtitle "Escolha o que instalar. Corretivas fora de banda (OOB), que a Microsoft solta para consertar problemas de atualizações anteriores, vêm primeiro e são instaladas antes das outras. Ocultar bloqueia a atualização: o Windows não instala sozinho." -Icon 0xE895))
    $ub = New-WSWrap
    [void]$ub.Children.Add((New-WSButton -Text "Procurar atualizações" -Icon 0xE72C -OnClick { Update-WSPendingUpdateList }))
    $sync.UI.UpdInstall = New-WSButton -Text "Instalar selecionadas" -Icon 0xE896 -Kind Primary -OnClick { Start-WSInstallSelectedUpdates }
    $sync.UI.UpdHide = New-WSButton -Text "Ocultar (bloquear) selecionadas" -Icon 0xE8F8 -OnClick { Start-WSHideUpdates -Hidden $true }
    $sync.UI.UpdShow = New-WSButton -Text "Liberar ocultas selecionadas" -Icon 0xE7B3 -OnClick { Start-WSHideUpdates -Hidden $false }
    foreach ($b in $sync.UI.UpdInstall, $sync.UI.UpdHide, $sync.UI.UpdShow) { $b.Visibility = 'Collapsed'; [void]$ub.Children.Add($b) }
    [void]$body.Children.Add($ub)
    $sync.UI.UpdList = New-WSStack -Margin '0,4,0,0'
    [void]$sync.UI.UpdList.Children.Add((New-WSListRow -Icon 0xE895 -Title "Ainda não verificado" -Detail "Clique em Procurar atualizações. Leva de 1 a 3 minutos."))
    [void]$body.Children.Add($sync.UI.UpdList)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Ferramentas" -Icon 0xE90F))
    $wrap = New-WSWrap
    [void]$wrap.Children.Add((New-WSActionTile -Title "Abrir o Windows Update" -Description "Verificar atualizações agora" -Icon 0xE895 -Width 300 -OnClick { Start-Process 'ms-settings:windowsupdate' }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Histórico de atualizações" -Description "Ver e desinstalar atualizações" -Icon 0xE81C -Width 300 -OnClick { Start-Process 'ms-settings:windowsupdate-history' }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Reparar o Windows Update" -Description "Quando as atualizações falham ou travam" -Icon 0xE90F -Width 300 -OnClick { Invoke-WSRepairAction -Action WUReset }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Atualizar todos os apps" -Description "Atualiza programas com o WinGet" -Icon 0xE896 -Width 300 -OnClick {
                Start-WSJob -Name "Atualizando todos os aplicativos" -Arguments @{ Manager = $sync.PackageManager } -ScriptBlock { param($Manager) Update-WSAllApps -Manager $Manager } | Out-Null
            }))
    [void]$body.Children.Add($wrap)
}

function Update-WSPendingUpdateList {
    $h = $sync.UI.UpdList
    $h.Children.Clear()
    [void]$h.Children.Add((New-WSListRow -Icon 0xE895 -Title "Procurando no Windows Update..." -Detail "Isso costuma levar de 1 a 3 minutos."))
    foreach ($b in $sync.UI.UpdInstall, $sync.UI.UpdHide, $sync.UI.UpdShow) { $b.Visibility = 'Collapsed' }
    Start-WSJob -Background -Name "Procurando atualizações do Windows" -ScriptBlock { @(Get-WSPendingUpdates) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Kind'] })
        $h = $sync.UI.UpdList
        $h.Children.Clear()
        $sync.Controls['winupd'] = @{}
        $sync.WinUpdList = $list
        if ($list.Count -eq 0) {
            [void]$h.Children.Add((New-WSListRow -Icon 0xE73E -IconBrush SuccessBrush -Title "Nenhuma atualização pendente" -Detail "O Windows está em dia com o que a Microsoft liberou para este PC."))
            return
        }
        foreach ($u in $list) {
            $badge = switch ($u.Kind) { 'OOB' { "Corretiva (fora de banda)" } 'Security' { "Segurança / cumulativa" } 'Preview' { "Prévia opcional" } 'Definition' { "Antivírus" } default { "Outra" } }
            $bb = switch ($u.Kind) { 'OOB' { 'SuccessBrush' } 'Security' { 'AccentBrush' } 'Preview' { 'WarningBrush' } default { 'SubTextBrush' } }
            if ($u.Hidden) { $badge = "Oculta (bloqueada)"; $bb = 'DangerBrush' }
            $desc = @($u.KB, $u.Date, $(if ($u.SizeMB) { "$($u.SizeMB) MB" }), $(if ($u.Reboot) { "pede reinício" }), $(if ($u.Kind -eq 'OOB') { "conserta problemas de atualizações anteriores: instale primeiro" }), $(if ($u.Kind -eq 'Preview') { "versão de teste do próximo mês: só instale se precisar de uma correção dela" })) | Where-Object { $_ }
            $row = New-WSCheckRow -Group winupd -Key $u.Id -Title $u.Title -Description ($desc -join '  |  ') -Badge $badge -BadgeBrush $bb -Margin '0,0,0,8'
            $sync.Controls['winupd'][$u.Id].IsChecked = (-not $u.Hidden) -and $u.Kind -in 'OOB', 'Security', 'Definition'
            [void]$h.Children.Add($row)
        }
        foreach ($b in $sync.UI.UpdInstall, $sync.UI.UpdHide) { $b.Visibility = 'Visible' }
        if (@($list | Where-Object Hidden).Count) { $sync.UI.UpdShow.Visibility = 'Visible' }
    } | Out-Null
}

function Get-WSCheckedUpdates {
    param([bool]$Hidden)
    @($sync.WinUpdList | Where-Object { $_.Hidden -eq $Hidden -and $sync.Controls['winupd'][$_.Id].IsChecked })
}

function Start-WSInstallSelectedUpdates {
    $sel = @(Get-WSCheckedUpdates -Hidden $false) + @(Get-WSCheckedUpdates -Hidden $true)
    if ($sel.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos uma atualização." | Out-Null; return }
    $names = ($sel | Sort-Object Priority | ForEach-Object { "  - $($_.KB) $($_.Title)" }) -join "`n"
    if (-not (Confirm-WSAction -Message "Instalar, nesta ordem (corretivas primeiro):`n`n$names`n`nUm ponto de restauração é criado antes. Continuar?" -Title "Instalar atualizações")) { return }
    Start-WSJob -Name "Instalando $($sel.Count) atualização(ões) do Windows" -Arguments @{ Ids = [string[]]@($sel | ForEach-Object Id) } -ScriptBlock {
        param($Ids)
        New-WSRestorePoint -Description 'WINSPEED - antes de atualizar o Windows'
        Install-WSSelectedUpdates -Ids $Ids
    } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Failed'] })[-1]
        if ($r) {
            $msg = "$($r.Installed) de $($r.Total) atualização(ões) instaladas."
            if ($r.Failed.Count) { $msg += "`n`nFalharam:`n" + (($r.Failed | ForEach-Object { "  - $_" }) -join "`n") + "`n`nUse Reparar o Windows Update e tente de novo." }
            if ($r.Reboot) { $msg += "`n`nReinicie o computador para concluir." }
            Show-WSMessage -Message $msg -Title "Instalar atualizações" | Out-Null
        }
        Update-WSPendingUpdateList
    } | Out-Null
}

function Start-WSHideUpdates {
    param([bool]$Hidden)
    $sel = @(Get-WSCheckedUpdates -Hidden (-not $Hidden))
    if ($sel.Count -eq 0) { Show-WSMessage -Message $(if ($Hidden) { "Selecione as atualizações que quer bloquear." } else { "Selecione as atualizações ocultas que quer liberar." }) | Out-Null; return }
    if ($Hidden -and @($sel | Where-Object { $_.Kind -in 'OOB', 'Security' }).Count) {
        if (-not (Confirm-WSAction -Message "Você está bloqueando atualizações de segurança ou corretivas. Faça isso só se uma delas estiver causando problema, e libere quando a Microsoft publicar a correção.`n`nContinuar?" -Title "Ocultar atualizações")) { return }
    }
    Start-WSJob -Name $(if ($Hidden) { "Bloqueando atualizações" } else { "Liberando atualizações" }) -Arguments @{ Ids = [string[]]@($sel | ForEach-Object Id); H = $Hidden } -ScriptBlock { param($Ids, $H) Set-WSUpdateHidden -Ids $Ids -Hidden $H } -OnComplete { Update-WSPendingUpdateList } | Out-Null
}

# ------------------------------------------------- Teste de velocidade ----
function ConvertTo-WSGaugeFraction {
    # Escala igual a do teste do Windows: 0, 1, 5, 10, 50, 100, 500, 1000 Mbps em distancias iguais
    param([double]$Mbps)
    $ticks = 0, 1, 5, 10, 50, 100, 500, 1000
    if ($Mbps -le 0) { return 0 }
    if ($Mbps -ge 1000) { return 1 }
    for ($i = 1; $i -lt $ticks.Count; $i++) {
        if ($Mbps -le $ticks[$i]) {
            $a = $ticks[$i - 1]; $b = $ticks[$i]
            $f = if ($a -eq 0) { $Mbps / $b } else { [Math]::Log($Mbps / $a) / [Math]::Log($b / $a) }
            return (($i - 1) + $f) / ($ticks.Count - 1)
        }
    }
    return 1
}

function Get-WSGaugePoint {
    param([double]$Fraction, [double]$Radius, [double]$Cx = 150, [double]$Cy = 140)
    $a = [Math]::PI * (1 - $Fraction)
    return New-Object System.Windows.Point(($Cx + $Radius * [Math]::Cos($a)), ($Cy - $Radius * [Math]::Sin($a)))
}

function Set-WSGaugeValue {
    param([double]$Mbps)
    $f = [Math]::Max(0.001, (ConvertTo-WSGaugeFraction -Mbps $Mbps))
    $fig = New-Object System.Windows.Media.PathFigure
    $fig.StartPoint = Get-WSGaugePoint -Fraction 0 -Radius 118
    $seg = New-Object System.Windows.Media.ArcSegment((Get-WSGaugePoint -Fraction $f -Radius 118), (New-Object System.Windows.Size(118, 118)), 0, $false, [System.Windows.Media.SweepDirection]::Clockwise, $true)
    [void]$fig.Segments.Add($seg)
    $geo = New-Object System.Windows.Media.PathGeometry
    [void]$geo.Figures.Add($fig)
    $sync.UI.SpeedArc.Data = $geo
}

function New-WSSpeedTestPanel {
    $panel = New-Object System.Windows.Controls.Border
    $panel.CornerRadius = 12; $panel.Padding = '16,12'; $panel.Width = 340; $panel.VerticalAlignment = 'Top'
    $panel.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'InputBrush')
    $st = New-WSStack
    [void]$st.Children.Add((New-WSText -Text "Teste de velocidade da internet" -Weight SemiBold))
    $cv = New-Object System.Windows.Controls.Canvas
    $cv.Width = 300; $cv.Height = 165; $cv.Margin = '0,6,0,0'; $cv.HorizontalAlignment = 'Center'
    # Arco de fundo
    $bg = New-Object System.Windows.Shapes.Path
    $bg.StrokeThickness = 16; $bg.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'AccentSoftBrush')
    $fig = New-Object System.Windows.Media.PathFigure; $fig.StartPoint = Get-WSGaugePoint -Fraction 0 -Radius 118
    [void]$fig.Segments.Add((New-Object System.Windows.Media.ArcSegment((Get-WSGaugePoint -Fraction 1 -Radius 118), (New-Object System.Windows.Size(118, 118)), 0, $false, [System.Windows.Media.SweepDirection]::Clockwise, $true)))
    $g = New-Object System.Windows.Media.PathGeometry; [void]$g.Figures.Add($fig); $bg.Data = $g
    [void]$cv.Children.Add($bg)
    $sync.UI.SpeedArc = New-Object System.Windows.Shapes.Path
    $sync.UI.SpeedArc.StrokeThickness = 16; $sync.UI.SpeedArc.StrokeStartLineCap = 'Round'; $sync.UI.SpeedArc.StrokeEndLineCap = 'Round'
    $sync.UI.SpeedArc.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'AccentBrush')
    [void]$cv.Children.Add($sync.UI.SpeedArc)
    # Marcas da escala
    $ticks = 0, 1, 5, 10, 50, 100, 500, 1000
    for ($i = 0; $i -lt $ticks.Count; $i++) {
        $pt = Get-WSGaugePoint -Fraction ($i / ($ticks.Count - 1)) -Radius 92
        $t = New-WSText -Text ("{0:N0}" -f $ticks[$i]) -Size 10.5 -Brush SubTextBrush
        $t.Width = 40; $t.TextAlignment = 'Center'
        [System.Windows.Controls.Canvas]::SetLeft($t, $pt.X - 20); [System.Windows.Controls.Canvas]::SetTop($t, $pt.Y - 8)
        [void]$cv.Children.Add($t)
    }
    # Centro: valor ao vivo e botao
    $center = New-WSStack
    $center.Width = 150
    $sync.UI.SpeedValue = New-WSText -Text "" -Size 24 -Weight Bold
    $sync.UI.SpeedValue.TextAlignment = 'Center'; $sync.UI.SpeedValue.HorizontalAlignment = 'Center'
    $sync.UI.SpeedPhase = New-WSText -Text "" -Size 11 -Brush SubTextBrush
    $sync.UI.SpeedPhase.HorizontalAlignment = 'Center'
    $sync.UI.SpeedStart = New-WSButton -Text "Iniciar" -Kind Primary -Margin '0,4,0,0' -OnClick { Start-WSSpeedTest }
    $sync.UI.SpeedStart.HorizontalAlignment = 'Center'
    [void]$center.Children.Add($sync.UI.SpeedValue)
    [void]$center.Children.Add($sync.UI.SpeedPhase)
    [void]$center.Children.Add($sync.UI.SpeedStart)
    [System.Windows.Controls.Canvas]::SetLeft($center, 75); [System.Windows.Controls.Canvas]::SetTop($center, 78)
    [void]$cv.Children.Add($center)
    [void]$st.Children.Add($cv)
    # Resultados
    $res = New-WSUniformGrid -Columns 3 -MinItemWidth 90
    foreach ($k in @(@('Ping', "Ping"), @('Down', "Baixar"), @('Up', "Carregar"))) {
        $c = New-WSStack -Margin '0,4,0,0'
        [void]$c.Children.Add((New-WSText -Text $k[1] -Size 11.5 -Brush SubTextBrush))
        $v = New-WSText -Text "--" -Size 15 -Weight SemiBold
        [void]$c.Children.Add($v)
        $sync.UI["Speed$($k[0])"] = $v
        [void]$res.Children.Add($c)
    }
    [void]$st.Children.Add($res)
    # Escolha do servidor
    $srow = New-WSStack -Orientation Horizontal -Margin '0,8,0,0'
    [void]$srow.Children.Add((New-WSText -Text "Servidor:" -Size 11.5 -Brush SubTextBrush -Margin '0,4,8,0'))
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Width = 210; $cb.FontSize = 11.5
    foreach ($t in @("Automático (menor ping, Speedtest)", "Cloudflare")) { [void]$cb.Items.Add($t) }
    $cb.SelectedIndex = 0
    $sync.UI.SpeedServer = $cb
    $sync.SpeedServers = @()
    $cb.Add_DropDownOpened({ if (-not $sync.SpeedServersLoaded -and -not $sync.SpeedServersLoading -and (Test-WSSpeedConsent)) { Update-WSSpeedServerList } })
    [void]$srow.Children.Add($cb)
    [void]$st.Children.Add($srow)
    $sync.UI.SpeedNote = New-WSText -Text "Usa o Speedtest oficial (Ookla), o mesmo do speedtest.net, no servidor de menor ping. Gasta cerca de 100 a 500 MB." -Size 10.5 -Brush SubTextBrush -Wrap -Margin '0,6,0,0'
    [void]$st.Children.Add($sync.UI.SpeedNote)
    $panel.Child = $st
    Set-WSGaugeValue -Mbps 0
    return $panel
}

function Test-WSSpeedConsent {
    $f = Join-Path $sync.dir 'speedtest\licenca-aceita.txt'
    if (Test-Path $f) { return $true }
    $ok = Confirm-WSAction -Message "O teste usa o Speedtest CLI oficial da Ookla (o mesmo do site speedtest.net), que escolhe o servidor mais próximo e dá resultados iguais aos do site.`n`nEle é gratuito para uso pessoal e não comercial, de acordo com a licença e a política de privacidade da Ookla (speedtest.net/about/eula e speedtest.net/about/privacy). O resultado do teste é enviado para a Ookla.`n`nAceitar e usar o Speedtest? (Se não, o teste usa os servidores da Cloudflare.)" -Title "Teste de velocidade"
    if ($ok) {
        New-Item -Path (Split-Path $f) -ItemType Directory -Force | Out-Null
        Set-Content -Path $f -Value (Get-Date).ToString('dd/MM/yyyy HH:mm') -Encoding UTF8
    } else { $sync.UI.SpeedServer.SelectedIndex = 1 }
    return $ok
}

function Update-WSSpeedServerList {
    $sync.SpeedServersLoading = $true
    Start-WSJob -Background -Name "Listando servidores do Speedtest" -ScriptBlock { Get-WSSpeedServers } -OnComplete {
        $sync.SpeedServersLoading = $false
        $list = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Id'] })
        if (-not $list.Count) { return }
        $sync.SpeedServersLoaded = $true
        $sync.SpeedServers = $list
        $cb = $sync.UI.SpeedServer
        $sel = $cb.SelectedIndex
        while ($cb.Items.Count -gt 2) { $cb.Items.RemoveAt(2) }
        foreach ($s in $list) { [void]$cb.Items.Add($s.Name) }
        $cb.SelectedIndex = [Math]::Max(0, $sel)
    } | Out-Null
}

function Start-WSSpeedTest {
    if ($sync.SpeedRunning) { return }
    $idx = $sync.UI.SpeedServer.SelectedIndex
    $engine = 'auto'; $server = 0
    if ($idx -eq 1) { $engine = 'cloudflare' }
    elseif ($idx -ge 2) { $server = [int]$sync.SpeedServers[$idx - 2].Id; $engine = 'ookla' }
    if ($engine -ne 'cloudflare' -and -not (Test-WSSpeedConsent)) { $engine = 'cloudflare' }
    $sync.SpeedRunning = $true
    $sync.UI.SpeedStart.Visibility = 'Collapsed'
    foreach ($k in 'Ping', 'Down', 'Up') { $sync.UI["Speed$k"].Text = "--" }
    $sync.UI.SpeedPhase.Text = "conectando..."
    Start-WSJob -Background -Name "Teste de velocidade" -Arguments @{ E = $engine; S = $server } -ScriptBlock { param($E, $S) Invoke-WSSpeedTest -Engine $E -ServerId $S } -OnComplete {
        $sync.SpeedRunning = $false
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Down'] })[-1]
        $sync.UI.SpeedStart.Visibility = 'Visible'
        Set-WSButtonText -Button $sync.UI.SpeedStart -Text "Testar de novo"
        if (-not $r) { $sync.UI.SpeedPhase.Text = "falhou: sem conexão"; $sync.UI.SpeedValue.Text = ""; Set-WSGaugeValue -Mbps 0; return }
        $sync.UI.SpeedPing.Text = "$($r.Ping) ms"
        $sync.UI.SpeedDown.Text = "$($r.Down) Mbps"
        $sync.UI.SpeedUp.Text = "$($r.Up) Mbps"
        $sync.UI.SpeedValue.Text = "$($r.Down)"
        $sync.UI.SpeedPhase.Text = "Mbps (download)"
        $sync.UI.SpeedNote.Text = "Servidor: $($r.Server)" + $(if ($r.Isp) { "  |  Provedor: $($r.Isp)" } else { '' }) + "  |  Variação do ping (jitter): $($r.Jitter) ms"
        $sync.SpeedResultUrl = $r.Url
        Set-WSGaugeValue -Mbps $r.Down
    } | Out-Null
}

function Update-WSSpeedGauge {
    # Chamado pelo relogio da interface enquanto o teste roda
    if (-not $sync.SpeedRunning) { return }
    if (-not ([System.Management.Automation.PSTypeName]'WSNative.Speed').Type) { return }
    $phase = [WSNative.Speed]::Phase
    switch ($phase) {
        'ping' { $sync.UI.SpeedPhase.Text = "medindo o ping..."; $sync.UI.SpeedValue.Text = "" }
        'download' {
            $v = [WSNative.Speed]::Current
            $sync.UI.SpeedPing.Text = "$([Math]::Round([WSNative.Speed]::Ping)) ms"
            $sync.UI.SpeedValue.Text = "{0:N1}" -f $v; $sync.UI.SpeedPhase.Text = "Mbps (baixando)"; Set-WSGaugeValue -Mbps $v
        }
        'upload' {
            $v = [WSNative.Speed]::Current
            $sync.UI.SpeedDown.Text = "{0:N1} Mbps" -f [WSNative.Speed]::Down
            $sync.UI.SpeedValue.Text = "{0:N1}" -f $v; $sync.UI.SpeedPhase.Text = "Mbps (enviando)"; Set-WSGaugeValue -Mbps $v
        }
    }
}

# --------------------------------------------------------- Rede e energia ----
function Update-WSNetAdapterList {
    Start-WSJob -Background -Name "Lendo as placas de rede" -ScriptBlock { @(Get-WSNetAdapters); Test-Path (Get-WSNetBackupPath) } -OnComplete {
        $all = @($args[0])
        $optimized = [bool]($all | Where-Object { $_ -is [bool] } | Select-Object -Last 1)
        $list = @($all | Where-Object { $_ -and $_.PSObject.Properties['Type'] })
        $h = $sync.UI.NetAdapters
        $h.Children.Clear()
        if ($list.Count -eq 0) { [void]$h.Children.Add((New-WSText -Text "Nenhuma placa de rede física encontrada." -Brush SubTextBrush)); return }
        foreach ($a in $list) {
            $row = New-WSWrap -Margin '0,0,0,6'
            $icon = if ($a.Type -eq 'Wi-Fi') { 0xE701 } else { 0xE839 }
            [void]$row.Children.Add((New-WSIcon -Code $icon -Size 16 -Brush $(if ($a.Up) { 'AccentBrush' } else { 'SubTextBrush' }) -Margin '0,0,10,0'))
            [void]$row.Children.Add((New-WSText -Text "$($a.Name)" -Weight SemiBold -Margin '0,0,8,0'))
            [void]$row.Children.Add((New-WSText -Text "$($a.Description)  |  $($a.Type)  |  $($a.Status)$(if ($a.Up) { "  |  $($a.Speed)" })" -Size 12 -Brush SubTextBrush))
            [void]$h.Children.Add($row)
        }
        if ($optimized) {
            $b = New-WSBadge -Text "Otimizada pelo WINSPEED" -Brush SuccessBrush
            $b.HorizontalAlignment = 'Left'; $b.Margin = '0,4,0,0'
            [void]$h.Children.Add($b)
        }
    } | Out-Null
}

function Build-WSNetworkPage {
    param($Page)
    $body = $Page.Body
    [void]$body.Children.Add((New-WSSectionHeader -Title "Servidor DNS" -Subtitle "Um DNS mais rápido acelera a abertura de sites. Alguns também bloqueiam anúncios e sites maliciosos. Quando o Windows permite, o DNS criptografado (DoH) é ativado." -Icon 0xE774))
    $card = New-WSCard
    $s = New-WSStack
    $row = New-WSWrap
    $combo = New-Object System.Windows.Controls.ComboBox
    $combo.Width = 320
    $combo.Margin = '0,0,10,8'
    $sync.DnsKeys = New-Object System.Collections.ArrayList
    [void]$combo.Items.Add("Automático (do provedor de internet)")
    [void]$sync.DnsKeys.Add('DHCP')
    foreach ($item in Get-WSItems $sync.configs.dns) {
        [void]$combo.Items.Add("$($item.Value.name) - $($item.Value.Primary)")
        [void]$sync.DnsKeys.Add($item.Key)
    }
    $combo.SelectedIndex = 0
    $sync.UI.DnsCombo = $combo
    [void]$row.Children.Add($combo)
    [void]$row.Children.Add((New-WSButton -Text "Aplicar DNS" -Icon 0xE73E -Kind Primary -OnClick {
                $key = $sync.DnsKeys[$sync.UI.DnsCombo.SelectedIndex]
                Start-WSJob -Name "Alterando o DNS" -Arguments @{ Provider = $key } -ScriptBlock { param($Provider) Set-WSDNS -Provider $Provider } | Out-Null
            }))
    [void]$row.Children.Add((New-WSButton -Text "Cloudflare + domínios internos" -Icon 0xE968 -ToolTip "Cloudflare para a internet e os DNS do provedor só para os domínios internos (intranet)" -OnClick { Start-WSSplitDns }))
    [void]$row.Children.Add((New-WSButton -Text "Testar velocidade dos DNS" -Icon 0xEC4A -OnClick {
                $sync.DnsResults.Children.Clear()
                [void]$sync.DnsResults.Children.Add((New-WSText -Text "Testando..." -Brush SubTextBrush))
                Start-WSJob -Name "Testando servidores DNS" -ScriptBlock { Test-WSDNSLatency } -OnComplete {
                    $res = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Ms'] })
                    $sync.DnsResults.Children.Clear()
                    $cur = $res | Where-Object Key -eq 'DHCP' | Sort-Object Ms | Select-Object -First 1
                    $best = $res | Select-Object -First 1
                    if ($cur -and $best -and $best.Key -ne 'DHCP' -and $best.Ms -lt 9999) {
                        $diff = if ($cur.Ms -ge 9999) { "o seu DNS atual não respondeu" } else { "{0} ms mais rápido que o seu DNS atual ({1} ms)" -f ($cur.Ms - $best.Ms), $cur.Ms }
                        [void]$sync.DnsResults.Children.Add((New-WSText -Text "$($best.Name): $diff." -Weight SemiBold -Brush SuccessBrush -Wrap -Margin '0,0,0,8'))
                    } elseif ($best -and $best.Key -eq 'DHCP') {
                        [void]$sync.DnsResults.Children.Add((New-WSText -Text "O seu DNS atual já é o mais rápido daqui. Trocar só vale pela privacidade ou pelo bloqueio de sites maliciosos." -Weight SemiBold -Brush SuccessBrush -Wrap -Margin '0,0,0,8'))
                    }
                    [void]$sync.DnsResults.Children.Add((New-WSText -Text "Mediana de 6 consultas por servidor, direto por UDP (sem cache do Windows)." -Size 11.5 -Brush SubTextBrush -Margin '0,0,0,6'))
                    $first = $true
                    foreach ($r in $res) {
                        $line = New-WSStack -Orientation Horizontal -Margin '0,2'
                        $ms = if ($r.Ms -ge 9999) { "sem resposta" } else { "$($r.Ms) ms" + $(if ($r.Lost) { "  ($($r.Lost) sem resposta)" }) }
                        $t = New-WSText -Text $r.Name -Weight $(if ($first -or $r.Key -eq 'DHCP') { 'SemiBold' } else { 'Normal' })
                        $t.Width = 330
                        [void]$line.Children.Add($t)
                        [void]$line.Children.Add((New-WSText -Text $ms -Brush $(if ($first) { 'SuccessBrush' } else { 'SubTextBrush' }) -Weight SemiBold))
                        if ($first -and $r.Ms -lt 9999) {
                            [void]$line.Children.Add((New-WSBadge -Text "Mais rápido" -Brush SuccessBrush))
                            $idx = $sync.DnsKeys.IndexOf($r.Key)
                            if ($idx -ge 0) { $sync.UI.DnsCombo.SelectedIndex = $idx }
                        }
                        if ($r.Key -eq 'DHCP') { [void]$line.Children.Add((New-WSBadge -Text "Em uso" -Brush AccentBrush)) }
                        [void]$sync.DnsResults.Children.Add($line)
                        $first = $false
                    }
                } | Out-Null
            }))
    [void]$s.Children.Add($row)
    $sync.DnsResults = New-WSStack -Margin '0,6,0,0'
    [void]$s.Children.Add($sync.DnsResults)
    $card.Child = $s
    [void]$body.Children.Add($card)

    # Placa de rede
    [void]$body.Children.Add((New-WSSectionHeader -Title "Otimizar a placa de rede" -Subtitle "Ajusta o TCP/IP e as opções avançadas do driver da placa (buffers, offload, economia de energia) para o máximo de velocidade em navegação, download e upload. A configuração original é salva e pode ser restaurada." -Icon 0xE839))
    $nc = New-WSCard
    $ns = New-WSStack
    $sync.UI.NetAdapters = New-WSStack -Margin '0,0,0,10'
    [void]$sync.UI.NetAdapters.Children.Add((New-WSText -Text "Lendo as placas de rede..." -Brush SubTextBrush))
    [void]$ns.Children.Add($sync.UI.NetAdapters)
    $sync.UI.NetLowLatency = New-Object System.Windows.Controls.CheckBox
    $ll = New-WSStack
    [void]$ll.Children.Add((New-WSText -Text "Priorizar baixa latência (jogos e chamadas de vídeo)" -Weight SemiBold))
    [void]$ll.Children.Add((New-WSText -Text "Desativa o algoritmo de Nagle: o ping fica mais estável, com um pouco mais de pacotes na rede." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'))
    $sync.UI.NetLowLatency.Content = $ll
    $sync.UI.NetLowLatency.Margin = '0,0,0,12'
    [void]$ns.Children.Add($sync.UI.NetLowLatency)
    $nb = New-WSWrap
    [void]$nb.Children.Add((New-WSButton -Text "Otimizar placa de rede" -Icon 0xE945 -Kind Primary -OnClick {
                $msg = "O WINSPEED vai ajustar o TCP/IP e as placas de rede para desempenho máximo.`n`nA internet cai por alguns segundos enquanto as placas reiniciam. A configuração atual é salva e pode ser restaurada com Desfazer.`n`nContinuar?"
                if (-not (Confirm-WSAction -Message $msg -Title "Otimizar placa de rede")) { return }
                Start-WSJob -Name "Otimizando a placa de rede" -Arguments @{ Low = [bool]$sync.UI.NetLowLatency.IsChecked } -ScriptBlock { param($Low) Optimize-WSNetwork -LowLatency:$Low } -OnComplete {
                    $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Changes'] })[-1]
                    if ($r) { Show-WSMessage -Message "Rede otimizada: $($r.Adapters) placa(s) e $($r.Changes) opção(ões) do driver ajustadas, além do TCP/IP.`n`nOs detalhes estão em Mostrar registro. Se notar algum problema, use Desfazer." -Title "Placa de rede" | Out-Null }
                    Update-WSNetAdapterList
                } | Out-Null
            }))
    [void]$nb.Children.Add((New-WSButton -Text "Ver o que será alterado" -Icon 0xE7B3 -OnClick {
                Start-WSJob -Background -Name "Analisando as placas de rede" -ScriptBlock { $a = @(Get-WSNetAdapters); @(Get-WSNetTuningPlan -Adapters @($a.Name)) } -OnComplete {
                    $plan = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Keyword'] })
                    if ($plan.Count -eq 0) { Write-WSLog "As opções do driver das placas já estão otimizadas (o TCP/IP ainda pode ser ajustado)." -Level OK }
                    foreach ($p in $plan) { Write-WSLog ("{0}: {1} = {2} -> {3}" -f $p.Adapter, $p.Display, $p.Current, $p.Target) }
                    if ($sync.UI.LogPanel.Visibility -ne 'Visible') { Switch-WSLogPanel }
                } | Out-Null
            }))
    [void]$nb.Children.Add((New-WSButton -Text "Desfazer" -Icon 0xE7A7 -OnClick {
                if (-not (Confirm-WSAction -Message "Restaurar a configuração de rede de antes da otimização? A internet cai por alguns segundos." -Title "Desfazer")) { return }
                Start-WSJob -Name "Restaurando a configuração de rede" -ScriptBlock { Undo-WSNetwork } -OnComplete { Update-WSNetAdapterList } | Out-Null
            }))
    [void]$ns.Children.Add($nb)
    # Placa de rede a esquerda, teste de velocidade a direita
    $ng = New-Object System.Windows.Controls.Grid
    $gc0 = New-Object System.Windows.Controls.ColumnDefinition; $gc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $gc1 = New-Object System.Windows.Controls.ColumnDefinition; $gc1.Width = [System.Windows.GridLength]::Auto
    [void]$ng.ColumnDefinitions.Add($gc0); [void]$ng.ColumnDefinitions.Add($gc1)
    [void]$ng.Children.Add($ns)
    $speed = New-WSSpeedTestPanel
    $speed.Margin = '20,0,0,0'
    [System.Windows.Controls.Grid]::SetColumn($speed, 1)
    [void]$ng.Children.Add($speed)
    $nc.Child = $ng
    [void]$body.Children.Add($nc)
    Update-WSNetAdapterList

    [void]$body.Children.Add((New-WSSectionHeader -Title "Ferramentas de rede" -Icon 0xE968))
    $wrap = New-WSWrap
    [void]$wrap.Children.Add((New-WSActionTile -Title "Limpar cache DNS" -Description "Resolve sites que não abrem após mudanças" -Icon 0xE72C -Width 300 -OnClick {
                Clear-DnsClientCache -ErrorAction SilentlyContinue; ipconfig /flushdns | Out-Null
                Write-WSLog "Cache DNS limpo." -Level OK
                Set-WSStatus -Text "Cache DNS limpo." -Percent -2
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Redefinir a rede" -Description "Winsock, TCP/IP e DNS" -Icon 0xE968 -Width 300 -OnClick { Invoke-WSRepairAction -Action NetReset }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Ver configuração de IP" -Description "Mostra o resultado no registro" -Icon 0xE9D9 -Width 300 -OnClick {
                $out = ipconfig /all
                foreach ($l in $out) { if ($l.Trim()) { Write-WSLog $l } }
                if ($sync.UI.LogPanel.Visibility -ne 'Visible') { Switch-WSLogPanel }
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Teste de velocidade" -Description "Abre o Speedtest no navegador" -Icon 0xEC4A -Width 300 -OnClick { Start-Process 'https://www.speedtest.net/pt' }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Conexões de rede" -Description "Painel de adaptadores de rede" -Icon 0xE839 -Width 300 -OnClick { Start-Process ncpa.cpl }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Sincronizar o relógio" -Description "Servidores NTP.br" -Icon 0xE823 -Width 300 -OnClick { Invoke-WSRepairAction -Action Ntp }))
    [void]$body.Children.Add($wrap)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Plano de energia" -Subtitle "Planos de alto desempenho aumentam o consumo. Em notebooks na bateria, prefira o Equilibrado." -Icon 0xE83F))
    $sync.UI.PowerPlanText = New-WSText -Text "" -Brush AccentBrush -Weight SemiBold -Margin '0,0,0,10'
    [void]$body.Children.Add($sync.UI.PowerPlanText)
    $pw = New-WSWrap
    foreach ($p in @(
            @{ T = "Desempenho Máximo"; D = "Plano Ultimate Performance: zero economia de energia"; P = 'Ultimate'; I = 0xE945 },
            @{ T = "Alto desempenho"; D = "Prioriza velocidade"; P = 'High'; I = 0xEC4A },
            @{ T = "Equilibrado"; D = "Padrão do Windows, ideal para notebooks"; P = 'Balanced'; I = 0xE83F },
            @{ T = "Restaurar planos padrão"; D = "Remove planos personalizados"; P = 'Restore'; I = 0xE777 })) {
        [void]$pw.Children.Add((New-WSActionTile -Title $p.T -Description $p.D -Icon $p.I -Tag $p.P -Width 300 -OnClick {
                    $plan = [string]$this.Tag
                    if ($plan -eq 'Ultimate' -and (Test-WSLaptop)) {
                        if (-not (Confirm-WSAction -Message "Este computador parece ser um notebook. O plano Desempenho Máximo reduz bastante a duração da bateria. Continuar?" -Title "Plano de energia")) { return }
                    }
                    Start-WSJob -Name "Alterando plano de energia" -Arguments @{ Plan = $plan } -ScriptBlock { param($Plan) Set-WSPowerPlan -Plan $Plan; Get-WSActivePowerPlan } -OnComplete {
                        $sync.UI.PowerPlanText.Text = "Plano atual: " + (@($args[0])[-1])
                    } | Out-Null
                }))
    }
    [void]$body.Children.Add($pw)
    $sync.UI.PowerPlanText.Text = "Plano atual: " + (Get-WSActivePowerPlan)
}

# --------------------------------------------------------- Configuracoes ----
function Initialize-WSAllPages {
    foreach ($name in 'Apps', 'Tweaks', 'Customize', 'Bloat', 'Repair') { Initialize-WSPage -Name $name }
}

function Export-WSSelectionDialog {
    Initialize-WSAllPages
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Filter = "Configuração do WINSPEED (*.json)|*.json"
    $dialog.FileName = "winspeed-$env:COMPUTERNAME.json"
    if (-not $dialog.ShowDialog($sync.Form)) { return }
    $sel = Get-WSMergedSelection
    $sel | ConvertTo-Json -Depth 5 | Set-Content -Path $dialog.FileName -Encoding UTF8
    Write-WSLog "Seleção exportada para $($dialog.FileName)" -Level OK
    Show-WSMessage -Message "Seleção salva em:`n$($dialog.FileName)`n`nUse 'Importar' em outro computador para repetir as mesmas escolhas." -Title "Exportar" | Out-Null
}

function Import-WSSelection {
    param([string]$Path)
    Initialize-WSAllPages
    $cfg = Read-WSConfigFile -Path $Path
    $count = 0
    foreach ($group in 'apps', 'tweaks', 'features', 'appx') {
        $boxes = $sync.Controls[$group]
        if (-not $boxes) { continue }
        $wanted = @($cfg.$group)
        foreach ($k in $boxes.Keys) {
            $boxes[$k].IsChecked = ($wanted -contains $k)
            if ($wanted -contains $k) { $count++ }
        }
    }
    if ($cfg.packageManager) { $sync.PackageManager = $cfg.packageManager }
    if ($cfg.tema -in 'Dark', 'Light' -and $cfg.tema -ne $sync.Theme) { Set-WSTheme -Theme $cfg.tema; Save-WSSettings }
    Update-WSAppCount
    Update-WSTweakCount
    Write-WSLog "Seleção importada de $Path ($count itens marcados)." -Level OK
    if ($cfg.toggles -and @($cfg.toggles.PSObject.Properties).Count -gt 0) {
        if (Confirm-WSAction -Message "O arquivo também tem preferências de personalização. Aplicá-las agora?" -Title "Importar") {
            Start-WSJob -Name "Aplicando preferências importadas" -Arguments @{ Toggles = $cfg.toggles } -ScriptBlock {
                param($Toggles)
                foreach ($p in $Toggles.PSObject.Properties) {
                    $t = $sync.configs.toggles.($p.Name)
                    if (-not $t) { continue }
                    if ($t.type -eq 'combo') { Set-WSCombo -Key $p.Name -Option $p.Value } else { Invoke-WSTweak -Key $p.Name -Source toggles -Undo:(-not [bool]$p.Value) }
                }
            } | Out-Null
        }
    }
    Show-WSMessage -Message "Seleção importada: $count itens marcados nas abas Apps, Ajustes, Bloatware e Recursos. Revise e clique em aplicar/instalar em cada aba." -Title "Importar" | Out-Null
}

function Build-WSSettingsPage {
    param($Page)
    $body = $Page.Body

    [void]$body.Children.Add((New-WSSectionHeader -Title "Aparência" -Icon 0xE790))
    $card = New-WSCard
    $row = New-WSWrap
    foreach ($t in @(@{ N = "Escuro"; V = 'Dark' }, @{ N = "Claro"; V = 'Light' })) {
        [void]$row.Children.Add((New-WSButton -Text $t.N -Tag $t.V -Icon $(if ($t.V -eq 'Dark') { 0xE708 } else { 0xE706 }) -OnClick { Set-WSTheme -Theme ([string]$this.Tag); Save-WSSettings }))
    }
    $card.Child = $row
    [void]$body.Children.Add($card)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Gerenciador de pacotes" -Subtitle "O WinGet já vem no Windows 10 e 11 e é o recomendado. O Chocolatey é instalado automaticamente se você escolhê-lo; apps sem pacote no Chocolatey usam o WinGet." -Icon 0xE7B8))
    $card2 = New-WSCard
    $pm = New-WSWrap
    $sync.PmChips = New-Object System.Collections.ArrayList
    foreach ($m in @(@{ N = "WinGet (recomendado)"; V = 'winget' }, @{ N = "Chocolatey"; V = 'choco' })) {
        $chip = New-Object System.Windows.Controls.Primitives.ToggleButton
        $chip.Style = $sync.Form.FindResource('Chip')
        $chip.Content = $m.N
        $chip.Tag = $m.V
        $chip.Padding = '16,8'
        $chip.IsChecked = ($sync.PackageManager -eq $m.V)
        $chip.Add_Click({
                foreach ($c in $sync.PmChips) { $c.IsChecked = $false }
                $this.IsChecked = $true
                $sync.PackageManager = [string]$this.Tag
                Save-WSSettings
                Write-WSLog "Gerenciador de pacotes: $($sync.PackageManager)"
            })
        [void]$sync.PmChips.Add($chip)
        [void]$pm.Children.Add($chip)
    }
    $card2.Child = $pm
    [void]$body.Children.Add($card2)

    New-WSShortcutSection -Body $body
    New-WSUsersSection -Body $body
    New-WSProfilesSection -Body $body

    [void]$body.Children.Add((New-WSSectionHeader -Title "Backup das seleções" -Subtitle "Salve os apps, ajustes e preferências escolhidos em um arquivo e repita tudo em outro computador (ou após formatar)." -Icon 0xE8C8))
    $card3 = New-WSCard
    $s3 = New-WSStack
    $r3 = New-WSWrap
    [void]$r3.Children.Add((New-WSButton -Text "Exportar seleção" -Icon 0xE74E -Kind Primary -OnClick { Export-WSSelectionDialog }))
    [void]$r3.Children.Add((New-WSButton -Text "Importar seleção" -Icon 0xE8E5 -OnClick {
                $dialog = New-Object Microsoft.Win32.OpenFileDialog
                $dialog.Filter = "Configuração do WINSPEED (*.json)|*.json"
                if ($dialog.ShowDialog($sync.Form)) { Import-WSSelection -Path $dialog.FileName }
            }))
    [void]$s3.Children.Add($r3)
    [void]$s3.Children.Add((New-WSText -Text "Automação: para aplicar um arquivo sem abrir a interface, execute no PowerShell como administrador:" -Size 12 -Brush SubTextBrush -Wrap -Margin '0,6,0,6'))
    $cmd = New-Object System.Windows.Controls.TextBox
    $cmd.IsReadOnly = $true
    $cmd.FontFamily = 'Cascadia Mono, Consolas'
    $cmd.FontSize = 12
    $cmd.Text = "& ([ScriptBlock]::Create((irm $WSUrl))) -Config C:\caminho\winspeed.json -Run"
    [void]$s3.Children.Add($cmd)
    $card3.Child = $s3
    [void]$body.Children.Add($card3)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Registros" -Icon 0xE9D9))
    $card4 = New-WSCard
    $r4 = New-WSWrap
    [void]$r4.Children.Add((New-WSButton -Text "Abrir pasta de logs" -Icon 0xE838 -OnClick { Start-Process explorer.exe -ArgumentList $sync.logDir }))
    [void]$r4.Children.Add((New-WSButton -Text "Abrir pasta do WINSPEED" -Icon 0xE838 -OnClick { Start-Process explorer.exe -ArgumentList $sync.dir }))
    [void]$r4.Children.Add((New-WSButton -Text "Mostrar/ocultar registro" -Icon 0xE9D9 -OnClick { Switch-WSLogPanel }))
    $card4.Child = $r4
    [void]$body.Children.Add($card4)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Sobre" -Icon 0xE946))
    $card5 = New-WSCard
    $s5 = New-WSStack
    [void]$s5.Children.Add((New-WSText -Text "WINSPEED $($sync.version)" -Size 16 -Weight SemiBold))
    [void]$s5.Children.Add((New-WSText -Text "Otimizador do Windows 10 e 11 em português do Brasil: instala apps em lote, aplica ajustes de desempenho e privacidade, remove bloatware, limpa o disco, controla a inicialização, o Windows Update, o DNS e muito mais." -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,4,0,8'))
    [void]$s5.Children.Add((New-WSText -Text "Inspirado no WinUtil, de Chris Titus Tech (licença MIT), de onde vêm parte do catálogo de aplicativos e dos ajustes." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,10'))
    $r5 = New-WSWrap
    [void]$r5.Children.Add((New-WSButton -Text "Página no GitHub" -Icon 0xE8A7 -OnClick { Start-Process 'https://github.com/lucilowanderley/WINSPEED' }))
    [void]$r5.Children.Add((New-WSButton -Text "Projeto WinUtil" -Icon 0xE8A7 -OnClick { Start-Process 'https://github.com/ChrisTitusTech/winutil' }))
    [void]$s5.Children.Add($r5)
    $card5.Child = $s5
    [void]$body.Children.Add($card5)
}


function Start-WSSplitDns {
    Start-WSJob -Background -Name "Lendo os DNS do provedor" -ScriptBlock { Get-WSIspDnsInfo } -OnComplete {
        $i = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['IspServers'] })[-1]
        if (-not $i) { return }
        if (@($i.IspServers).Count -eq 0) { Show-WSMessage -Message "Não encontrei os DNS entregues pelo provedor/roteador (a conexão parece estar com IP fixo). Volte o DNS para Automático, conecte de novo e tente outra vez." -Title "Domínios internos" -Icon Warning | Out-Null; return }
        $cur = if (@($i.Rules).Count) { "`n`nRegras atuais: " + (@($i.Rules) -join '; ') } else { '' }
        $msg = "A internet passa a usar o DNS da Cloudflare, e só os domínios internos abaixo continuam indo para o DNS do provedor ($(@($i.IspServers) -join ', ')).`n`nPrimário Cloudflare + secundário do provedor não funciona: a Cloudflare responde que o nome interno não existe e o Windows não pergunta ao secundário. Por isso o WINSPEED cria uma regra por domínio.`n`nDigite os domínios internos separados por vírgula (ex.: intranet.provedor.com.br, empresa.local). Para desfazer, deixe em branco.$cur"
        $memo = Join-Path $sync.dir 'dns-dominios-internos.txt'
        $def = @($i.Suffixes)
        if (Test-Path $memo) { $def = @((Get-Content $memo -Raw -Encoding UTF8) -split '[,; \r\n]+' | Where-Object { $_ }) + $def }
        $def = @($def | Select-Object -Unique)
        $txt = Read-WSText -Title "Cloudflare + domínios internos" -Message $msg -Default ($def -join ', ') -Action "Aplicar"
        if ($null -eq $txt) { return }
        $suf = @($txt -split '[,; ]+' | Where-Object { $_ })
        try { New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null; Set-Content -Path $memo -Value ($suf -join ', ') -Encoding UTF8 } catch { }
        if ($suf.Count -eq 0) {
            Start-WSJob -Name "Removendo regras de domínio interno" -ScriptBlock { Remove-WSSplitDns } | Out-Null
            return
        }
        Start-WSJob -Name "Aplicando Cloudflare + domínios internos" -Arguments @{ S = [string[]]$suf; I = [string[]]$i.IspServers } -ScriptBlock { param($S, $I) Set-WSSplitDns -Provider Cloudflare -Suffixes $S -IspServers $I } -OnComplete {
            Show-WSMessage -Message "Pronto. A internet usa a Cloudflare e os domínios internos usam o DNS do provedor. Para desfazer, abra de novo e deixe a lista em branco, ou escolha Automático e clique em Aplicar DNS." -Title "Domínios internos" | Out-Null
        } | Out-Null
    } | Out-Null
}
