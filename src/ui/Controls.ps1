# ============================================================================
#  Interface: tema e componentes reutilizaveis
# ============================================================================

$WSThemes = @{
    Dark  = @{
        BgBrush = '#0E1016'; SidebarBrush = '#13161F'; CardBrush = '#191D28'; CardHoverBrush = '#212634'; InputBrush = '#11141C'
        BorderBrush = '#272D3B'; TextBrush = '#ECEEF4'; SubTextBrush = '#9099AD'; AccentBrush = '#3B82F6'; AccentHoverBrush = '#5B97F8'
        AccentSoftBrush = '#263B82F6'; AccentTextBrush = '#FFFFFF'; SuccessBrush = '#22C55E'; WarningBrush = '#F59E0B'; DangerBrush = '#F87171'
        SelectedBrush = '#1F2638'
    }
    Light = @{
        BgBrush = '#F3F5F9'; SidebarBrush = '#FFFFFF'; CardBrush = '#FFFFFF'; CardHoverBrush = '#EEF2F8'; InputBrush = '#FFFFFF'
        BorderBrush = '#E1E6EF'; TextBrush = '#151924'; SubTextBrush = '#5D6678'; AccentBrush = '#2563EB'; AccentHoverBrush = '#3B76F0'
        AccentSoftBrush = '#1F2563EB'; AccentTextBrush = '#FFFFFF'; SuccessBrush = '#16A34A'; WarningBrush = '#D97706'; DangerBrush = '#DC2626'
        SelectedBrush = '#EAF0FD'
    }
}

function Set-WSTheme {
    param([ValidateSet('Dark', 'Light')][string]$Theme)
    $palette = $WSThemes[$Theme]
    foreach ($key in $palette.Keys) {
        $color = [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($palette[$key])
        # ::new evita que o PowerShell embrulhe o pincel em um PSObject (o WPF rejeitaria o valor)
        $brush = [System.Windows.Media.SolidColorBrush]::new($color)
        $brush.Freeze()
        $sync.Form.Resources.Remove($key)
        $sync.Form.Resources.Add($key, $brush)
    }
    $sync.Theme = $Theme
    $sync.UI.ThemeLabel.Text = if ($Theme -eq 'Dark') { "Tema escuro" } else { "Tema claro" }
    $sync.UI.ThemeSwitch.IsChecked = ($Theme -eq 'Dark')
}

function Get-WSSettings {
    $file = Join-Path $sync.dir 'configuracoes.json'
    $settings = @{ theme = 'Dark'; packageManager = 'winget' }
    if (Test-Path $file) {
        try {
            $data = Get-Content $file -Raw | ConvertFrom-Json
            if ($data.theme) { $settings.theme = $data.theme }
            if ($data.packageManager) { $settings.packageManager = $data.packageManager }
        } catch { }
    } else {
        # Primeira execucao: segue o tema do Windows
        $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).AppsUseLightTheme
        if ($light -eq 1) { $settings.theme = 'Light' }
    }
    return $settings
}

function Save-WSSettings {
    $file = Join-Path $sync.dir 'configuracoes.json'
    @{ theme = $sync.Theme; packageManager = $sync.PackageManager } | ConvertTo-Json | Set-Content -Path $file -Encoding UTF8
}

function Set-WSRes {
    param($Element, $Property, [string]$Key)
    $Element.SetResourceReference($Property, $Key)
}

function New-WSText {
    param(
        [string]$Text,
        [double]$Size = 13,
        [string]$Weight = 'Normal',
        [string]$Brush = 'TextBrush',
        [switch]$Wrap,
        [string]$Margin = '0',
        [switch]$Trim
    )
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text
    $tb.FontSize = $Size
    $tb.FontWeight = $Weight
    $tb.Margin = $Margin
    if ($Wrap) { $tb.TextWrapping = 'Wrap' }
    if ($Trim) { $tb.TextTrimming = 'CharacterEllipsis' }
    $tb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $Brush)
    return $tb
}

function New-WSIcon {
    param([int]$Code, [double]$Size = 16, [string]$Brush = 'TextBrush', [string]$Margin = '0')
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = [string][char]$Code
    $tb.FontFamily = $sync.Form.FindResource('IconFont')
    $tb.FontSize = $Size
    $tb.Margin = $Margin
    $tb.VerticalAlignment = 'Center'
    $tb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $Brush)
    return $tb
}

function New-WSButton {
    param(
        [string]$Text,
        [int]$Icon = 0,
        [ValidateSet('Primary', 'Secondary', 'Danger')][string]$Kind = 'Secondary',
        [scriptblock]$OnClick,
        $Tag,
        [string]$ToolTip,
        [string]$Margin = '0,0,8,8'
    )
    $b = New-Object System.Windows.Controls.Button
    $b.Style = $sync.Form.FindResource("$($Kind)Button")
    $b.Margin = $Margin
    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Orientation = 'Horizontal'
    if ($Icon) {
        $ico = New-Object System.Windows.Controls.TextBlock
        $ico.Text = [string][char]$Icon
        $ico.FontFamily = $sync.Form.FindResource('IconFont')
        $ico.FontSize = 14
        $ico.VerticalAlignment = 'Center'
        $ico.Margin = '0,0,8,0'
        [void]$panel.Children.Add($ico)
    }
    $label = New-Object System.Windows.Controls.TextBlock
    $label.Text = $Text
    $label.VerticalAlignment = 'Center'
    [void]$panel.Children.Add($label)
    $b.Content = $panel
    if ($null -ne $Tag) { $b.Tag = $Tag }
    if ($ToolTip) { $b.ToolTip = $ToolTip }
    if ($OnClick) { $b.Add_Click($OnClick) }
    return $b
}

function Set-WSButtonText {
    param($Button, [string]$Text)
    $panel = $Button.Content
    $panel.Children[$panel.Children.Count - 1].Text = $Text
}

function New-WSCard {
    param($Child, [string]$Padding = '18', [string]$Margin = '0,0,0,12')
    $b = New-Object System.Windows.Controls.Border
    $b.Style = $sync.Form.FindResource('Card')
    $b.Padding = $Padding
    $b.Margin = $Margin
    if ($Child) { $b.Child = $Child }
    return $b
}

function New-WSStack {
    param([string]$Orientation = 'Vertical', [string]$Margin = '0')
    $s = New-Object System.Windows.Controls.StackPanel
    $s.Orientation = $Orientation
    $s.Margin = $Margin
    return $s
}

function New-WSWrap {
    param([string]$Margin = '0')
    $w = New-Object System.Windows.Controls.WrapPanel
    $w.Margin = $Margin
    return $w
}

function New-WSSectionHeader {
    param([string]$Title, [string]$Subtitle, [string]$Brush = 'TextBrush', [int]$Icon = 0)
    $s = New-WSStack -Margin '0,14,0,10'
    $row = New-WSStack -Orientation Horizontal
    if ($Icon) { [void]$row.Children.Add((New-WSIcon -Code $Icon -Size 16 -Brush $Brush -Margin '0,0,10,0')) }
    [void]$row.Children.Add((New-WSText -Text $Title -Size 16 -Weight SemiBold -Brush $Brush))
    [void]$s.Children.Add($row)
    if ($Subtitle) { [void]$s.Children.Add((New-WSText -Text $Subtitle -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0')) }
    return $s
}

function New-WSBadge {
    param([string]$Text, [string]$Brush = 'AccentBrush')
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = 6
    $b.Padding = '7,2'
    $b.Margin = '8,0,0,2'
    $b.VerticalAlignment = 'Center'
    $b.BorderThickness = 1
    $b.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, $Brush)
    $t = New-WSText -Text $Text -Size 10.5 -Weight SemiBold -Brush $Brush
    $b.Child = $t
    return $b
}

function New-WSNewTag {
    <#
    .SYNOPSIS
        Etiqueta NOVO preenchida, para cartoes e filtros sem espaco para o selo comum.
    #>
    param([string]$Margin = '0')
    $b = New-WSBadge -Text 'NOVO' -Brush AccentTextBrush
    $b.Margin = $Margin
    $b.Padding = '6,1'
    $b.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'AccentBrush')
    $b.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'AccentBrush')
    return $b
}

function Register-WSFilterItem {
    param([string]$Page, $Container, [string]$Text, [string]$Category = '', $CheckBox)
    if (-not $sync.Filter) { $sync.Filter = @{} }
    if (-not $sync.Filter[$Page]) { $sync.Filter[$Page] = New-Object System.Collections.ArrayList }
    [void]$sync.Filter[$Page].Add([pscustomobject]@{ Container = $Container; Text = (Remove-WSDiacritics $Text); Category = $Category; CheckBox = $CheckBox })
}

function New-WSCheckRow {
    <#
    .SYNOPSIS
        Linha com caixa de selecao, titulo e descricao. Registra o controle em $sync.Controls[$Group].
    #>
    param(
        [string]$Group,
        [string]$Key,
        [string]$Title,
        [string]$Description,
        [string]$Badge,
        [string]$BadgeBrush = 'AccentBrush',
        [string]$Margin = '0,0,10,10',
        [double]$Width = [double]::NaN,
        [string]$Page,
        [string]$Category = ''
    )
    $card = New-WSCard -Padding '14,12' -Margin $Margin
    if (-not [double]::IsNaN($Width)) { $card.Width = $Width }
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Tag = $Key
    $cb.VerticalAlignment = 'Top'
    $content = New-WSStack
    $titleRow = New-WSWrap
    $titleText = New-WSText -Text $Title -Weight SemiBold -Wrap
    $titleText.Margin = '0,1,0,0'
    [void]$titleRow.Children.Add($titleText)
    if ($Badge) { [void]$titleRow.Children.Add((New-WSBadge -Text $Badge -Brush $BadgeBrush)) }
    [void]$content.Children.Add($titleRow)
    if ($Description) {
        $d = New-WSText -Text $Description -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0'
        [void]$content.Children.Add($d)
        $cb.ToolTip = $Description
    }
    $cb.Content = $content
    $card.Child = $cb
    if (-not $sync.Controls[$Group]) { $sync.Controls[$Group] = @{} }
    $sync.Controls[$Group][$Key] = $cb
    if ($Page) { Register-WSFilterItem -Page $Page -Container $card -Text "$Title $Description $Key" -Category $Category -CheckBox $cb }
    return $card
}

function New-WSUniformGrid {
    <#
    .SYNOPSIS
        Grade de colunas iguais. Com -MinItemWidth, o numero de colunas se ajusta a largura da janela.
    #>
    param([int]$Columns = 2, [double]$MinItemWidth = 0)
    $g = New-Object System.Windows.Controls.Primitives.UniformGrid
    $g.Columns = $Columns
    if ($MinItemWidth -gt 0) {
        if (-not $sync.Responsive) { $sync.Responsive = New-Object System.Collections.ArrayList }
        [void]$sync.Responsive.Add([pscustomobject]@{ Grid = $g; Max = $Columns; Min = $MinItemWidth })
        Update-WSResponsive -Only $sync.Responsive[$sync.Responsive.Count - 1]
    }
    return $g
}

function Update-WSResponsive {
    param($Only)
    $width = $sync.UI.PageHost.ActualWidth - 24
    if ($width -le 0) { $width = 980 }
    $items = if ($Only) { @($Only) } else { @($sync.Responsive) }
    foreach ($r in $items) {
        if (-not $r) { continue }
        $cols = [Math]::Max(1, [Math]::Min($r.Max, [Math]::Floor($width / $r.Min)))
        if ($r.Grid.Columns -ne $cols) { $r.Grid.Columns = $cols }
    }
}

function New-WSActionTile {
    <#
    .SYNOPSIS
        Botao grande com icone, titulo e descricao (acoes rapidas).
    #>
    param([string]$Title, [string]$Description, [int]$Icon, [scriptblock]$OnClick, $Tag, [double]$Width = 300, [string]$Kind = 'Secondary')
    $b = New-Object System.Windows.Controls.Button
    $b.Style = $sync.Form.FindResource("$($Kind)Button")
    $b.Width = $Width
    $b.Margin = '0,0,10,10'
    $b.Padding = '14,12'
    $b.HorizontalContentAlignment = 'Left'
    $b.FontWeight = 'Normal'
    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)
    $iconBox = New-Object System.Windows.Controls.Border
    $iconBox.Width = 38; $iconBox.Height = 38; $iconBox.CornerRadius = 10; $iconBox.VerticalAlignment = 'Top'
    $primary = ($Kind -eq 'Primary')
    if ($primary) {
        $iconBox.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(0x33, 255, 255, 255))
    } else {
        $iconBox.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'AccentSoftBrush')
    }
    $ico = New-WSIcon -Code $Icon -Size 17 -Brush $(if ($primary) { 'AccentTextBrush' } else { 'AccentBrush' })
    $ico.HorizontalAlignment = 'Center'
    $iconBox.Child = $ico
    [void]$grid.Children.Add($iconBox)
    $text = New-WSStack -Margin '12,0,0,0'
    [void]$text.Children.Add((New-WSText -Text $Title -Weight SemiBold -Wrap -Brush $(if ($primary) { 'AccentTextBrush' } else { 'TextBrush' })))
    if ($Description) {
        $d = New-WSText -Text $Description -Size 11.5 -Brush $(if ($primary) { 'AccentTextBrush' } else { 'SubTextBrush' }) -Wrap -Margin '0,2,0,0'
        if ($primary) { $d.Opacity = 0.85 }
        [void]$text.Children.Add($d)
    }
    [System.Windows.Controls.Grid]::SetColumn($text, 1)
    [void]$grid.Children.Add($text)
    $grid.Width = $Width - 30
    $b.Content = $grid
    if ($null -ne $Tag) { $b.Tag = $Tag }
    if ($OnClick) { $b.Add_Click($OnClick) }
    return $b
}

function New-WSToggleRow {
    param([string]$Key, [string]$Title, [string]$Description, [string]$Page)
    $card = New-WSCard -Padding '16,14' -Margin '0,0,10,10'
    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
    [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)
    $text = New-WSStack -Margin '0,0,14,0'
    [void]$text.Children.Add((New-WSText -Text $Title -Weight SemiBold))
    [void]$text.Children.Add((New-WSText -Text $Description -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0'))
    [void]$grid.Children.Add($text)
    $sw = New-Object System.Windows.Controls.CheckBox
    $sw.Style = $sync.Form.FindResource('ToggleSwitch')
    $sw.Tag = $Key
    $sw.IsEnabled = $false
    $sw.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($sw, 1)
    [void]$grid.Children.Add($sw)
    $card.Child = $grid
    if (-not $sync.Controls['toggles']) { $sync.Controls['toggles'] = @{} }
    $sync.Controls['toggles'][$Key] = $sw
    if ($Page) { Register-WSFilterItem -Page $Page -Container $card -Text "$Title $Description" }
    return $card
}

# ------------------------------------------------------------ Dialogos ----
function Select-WSFolder {
    param([string]$Description = "Escolha uma pasta", [string]$Start)
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $Description
    $dlg.ShowNewFolderButton = $true
    if ($Start -and (Test-Path $Start)) { $dlg.SelectedPath = $Start }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.SelectedPath }
    return $null
}

function Select-WSOpenFile {
    param([string]$Filter = "Todos os arquivos (*.*)|*.*", [string]$Title = "Abrir")
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = $Filter
    $dlg.Title = $Title
    if ($dlg.ShowDialog($sync.Form)) { return $dlg.FileName }
    return $null
}

function Select-WSSaveFile {
    param([string]$Filter = "Todos os arquivos (*.*)|*.*", [string]$Title = "Salvar", [string]$FileName, [string]$Folder)
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = $Filter
    $dlg.Title = $Title
    if ($FileName) { $dlg.FileName = $FileName }
    if ($Folder -and (Test-Path $Folder)) { $dlg.InitialDirectory = $Folder }
    if ($dlg.ShowDialog($sync.Form)) { return $dlg.FileName }
    return $null
}

function New-WSListRow {
    <#
    .SYNOPSIS
        Linha de lista com icone, titulo, detalhe e um elemento opcional a direita.
    #>
    param([int]$Icon, [string]$IconBrush = 'AccentBrush', [string]$Title, [string]$Detail, [string]$Badge, [string]$BadgeBrush = 'SubTextBrush', $Right, [string]$Margin = '0,0,0,8')
    $card = New-WSCard -Padding '16,12' -Margin $Margin
    $g = New-Object System.Windows.Controls.Grid
    foreach ($w in 'Auto', '*', 'Auto') {
        $c = New-Object System.Windows.Controls.ColumnDefinition
        $c.Width = if ($w -eq '*') { New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::Auto }
        [void]$g.ColumnDefinitions.Add($c)
    }
    [void]$g.Children.Add((New-WSIcon -Code $Icon -Size 18 -Brush $IconBrush -Margin '0,0,14,0'))
    $text = New-WSStack
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSText -Text $Title -Weight SemiBold -Wrap))
    if ($Badge) { [void]$row.Children.Add((New-WSBadge -Text $Badge -Brush $BadgeBrush)) }
    [void]$text.Children.Add($row)
    if ($Detail) { [void]$text.Children.Add((New-WSText -Text $Detail -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,3,0,0')) }
    [System.Windows.Controls.Grid]::SetColumn($text, 1)
    [void]$g.Children.Add($text)
    if ($Right) {
        $Right.Margin = '14,0,0,0'
        $Right.VerticalAlignment = 'Center'
        [System.Windows.Controls.Grid]::SetColumn($Right, 2)
        [void]$g.Children.Add($Right)
    }
    $card.Child = $g
    return $card
}

function Select-WSListItem {
    <#
    .SYNOPSIS
        Janela simples para escolher um item de uma lista. Devolve o indice ou $null.
    #>
    param([string]$Title, [string]$Message, [string[]]$Items)
    $w = New-Object System.Windows.Window
    $w.Title = $Title
    $w.Owner = $sync.Form
    $w.WindowStartupLocation = 'CenterOwner'
    $w.SizeToContent = 'Height'
    $w.Width = 620
    $w.ResizeMode = 'NoResize'
    $w.Resources.MergedDictionaries.Add($sync.Form.Resources)
    $w.SetResourceReference([System.Windows.Window]::BackgroundProperty, 'BgBrush')
    $s = New-WSStack -Margin '20'
    [void]$s.Children.Add((New-WSText -Text $Message -Wrap -Margin '0,0,0,12'))
    $lb = New-Object System.Windows.Controls.ListBox
    $lb.MinHeight = 80
    $lb.MaxHeight = 260
    $lb.Padding = '4'
    $lb.SetResourceReference([System.Windows.Controls.Control]::BackgroundProperty, 'InputBrush')
    $lb.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
    $lb.SetResourceReference([System.Windows.Controls.Control]::BorderBrushProperty, 'BorderBrush')
    $lb.Margin = '0,0,0,14'
    foreach ($i in $Items) { [void]$lb.Items.Add($i) }
    if ($Items.Count) { $lb.SelectedIndex = 0 }
    [void]$s.Children.Add($lb)
    $row = New-WSStack -Orientation Horizontal
    $row.HorizontalAlignment = 'Right'
    $script:WSPick = $null
    $okB = New-WSButton -Text "Escolher" -Kind Primary -Tag @{ W = $w; L = $lb } -OnClick { $script:WSPick = $this.Tag.L.SelectedIndex; $this.Tag.W.Close() }
    $cancel = New-WSButton -Text "Cancelar" -Tag $w -OnClick { $script:WSPick = $null; $this.Tag.Close() }
    [void]$row.Children.Add($okB); [void]$row.Children.Add($cancel)
    [void]$s.Children.Add($row)
    $w.Content = $s
    [void]$w.ShowDialog()
    if ($null -eq $script:WSPick -or $script:WSPick -lt 0) { return $null }
    return [int]$script:WSPick
}

function Confirm-WSTyped {
    <#
    .SYNOPSIS
        Confirmacao forte: o usuario precisa digitar exatamente -Expected para liberar o botao.
    #>
    param([string]$Title, [string]$Message, [string]$Expected, [string]$Action = "Apagar e continuar")
    $w = New-Object System.Windows.Window
    $w.Title = $Title; $w.Owner = $sync.Form; $w.WindowStartupLocation = 'CenterOwner'
    $w.SizeToContent = 'Height'; $w.Width = 560; $w.ResizeMode = 'NoResize'
    $w.Resources.MergedDictionaries.Add($sync.Form.Resources)
    $w.SetResourceReference([System.Windows.Window]::BackgroundProperty, 'BgBrush')
    $s = New-WSStack -Margin '20'
    [void]$s.Children.Add((New-WSText -Text $Message -Wrap -Margin '0,0,0,12'))
    [void]$s.Children.Add((New-WSText -Text "Para confirmar, digite $Expected abaixo:" -Weight SemiBold -Brush DangerBrush -Margin '0,0,0,6'))
    $tb = New-Object System.Windows.Controls.TextBox
    $tb.Padding = '6,4'; $tb.Margin = '0,0,0,14'; $tb.FontSize = 14
    [void]$s.Children.Add($tb)
    $row = New-WSStack -Orientation Horizontal
    $row.HorizontalAlignment = 'Right'
    $script:WSTypedOk = $false
    $ok = New-WSButton -Text $Action -Kind Danger -Tag $w -OnClick { $script:WSTypedOk = $true; $this.Tag.Close() }
    $ok.IsEnabled = $false
    $tb.Tag = @{ B = $ok; E = $Expected }
    $tb.Add_TextChanged({ $this.Tag.B.IsEnabled = ($this.Text.Trim().ToUpper() -eq $this.Tag.E.ToUpper()) })
    $cancel = New-WSButton -Text "Cancelar" -Kind Primary -Tag $w -OnClick { $script:WSTypedOk = $false; $this.Tag.Close() }
    [void]$row.Children.Add($cancel); [void]$row.Children.Add($ok)
    [void]$s.Children.Add($row)
    $w.Content = $s
    [void]$w.ShowDialog()
    return [bool]$script:WSTypedOk
}

function Read-WSText {
    <#
    .SYNOPSIS
        Janela para digitar um texto. Devolve o texto ou $null (cancelado).
    #>
    param([string]$Title, [string]$Message, [string]$Default = '', [string]$Action = "OK")
    $w = New-Object System.Windows.Window
    $w.Title = $Title; $w.Owner = $sync.Form; $w.WindowStartupLocation = 'CenterOwner'
    $w.SizeToContent = 'Height'; $w.Width = 560; $w.ResizeMode = 'NoResize'
    $w.Resources.MergedDictionaries.Add($sync.Form.Resources)
    $w.SetResourceReference([System.Windows.Window]::BackgroundProperty, 'BgBrush')
    $s = New-WSStack -Margin '20'
    [void]$s.Children.Add((New-WSText -Text $Message -Wrap -Margin '0,0,0,10'))
    $tb = New-Object System.Windows.Controls.TextBox
    $tb.Padding = '6,4'; $tb.Margin = '0,0,0,14'; $tb.FontSize = 13; $tb.Text = $Default
    [void]$s.Children.Add($tb)
    $row = New-WSStack -Orientation Horizontal
    $row.HorizontalAlignment = 'Right'
    $script:WSReadText = $null
    [void]$row.Children.Add((New-WSButton -Text $Action -Kind Primary -Tag @{ W = $w; T = $tb } -OnClick { $script:WSReadText = $this.Tag.T.Text; $this.Tag.W.Close() }))
    [void]$row.Children.Add((New-WSButton -Text "Cancelar" -Tag $w -OnClick { $script:WSReadText = $null; $this.Tag.Close() }))
    [void]$s.Children.Add($row)
    $w.Content = $s
    [void]$w.ShowDialog()
    return $script:WSReadText
}
