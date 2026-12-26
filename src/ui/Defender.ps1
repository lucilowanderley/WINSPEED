# ============================================================================
#  Seguranca: exclusoes do Windows Defender
#  O codigo que le e muda as exclusoes fica em modulos/defender.ps1 e so e
#  baixado quando a pessoa clica em "Ver exclusoes" ou adiciona uma.
# ============================================================================

$WSExclusionLabels = @{
    Path      = @{ Title = "Pastas e arquivos"; Icon = 0xE8B7 }
    Process   = @{ Title = "Programas (os arquivos que eles abrem)"; Icon = 0xE7AC }
    Extension = @{ Title = "Tipos de arquivo"; Icon = 0xE7C3 }
}

function New-WSDefenderSection {
    param($Body)
    $header = New-WSSectionHeader -Title "Exclusões do Windows Defender" -Subtitle "Veja, adicione e remova o que o antivírus do Windows deixa de verificar. O WINSPEED não cria nenhuma exclusão sozinho." -Icon 0xEA18
    if (Test-WSNew '2026-12-26') { [void]$header.Children[0].Children.Add((New-WSBadge -Text "NOVO")) }
    [void]$Body.Children.Add($header)
    $card = New-WSCard
    $st = New-WSStack
    [void]$st.Children.Add((New-WSText -Text "O que estiver nesta lista não é verificado pelo Defender. Adicione só o que você conhece e confia." -Size 12 -Brush WarningBrush -Wrap -Margin '0,0,0,10'))
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Ver exclusões" -Icon 0xE72C -Kind Primary -OnClick { Update-WSDefenderList }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar pasta" -Icon 0xE8B7 -OnClick {
                $v = Select-WSFolder -Description "Pasta que o Defender não deve verificar"
                if ($v) { Start-WSAddExclusion -Kind Path -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar arquivo" -Icon 0xE8A5 -OnClick {
                $v = Select-WSOpenFile -Title "Arquivo que o Defender não deve verificar"
                if ($v) { Start-WSAddExclusion -Kind Path -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar programa" -Icon 0xE7AC -ToolTip "Os arquivos que o programa abrir deixam de ser verificados. O próprio programa continua sendo." -OnClick {
                $v = Select-WSOpenFile -Title "Programa cujos arquivos abertos não devem ser verificados" -Filter "Programas (*.exe)|*.exe"
                if ($v) { Start-WSAddExclusion -Kind Process -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar tipo de arquivo" -Icon 0xE7C3 -OnClick {
                $v = Read-WSText -Title "Adicionar tipo de arquivo" -Message "Digite a extensão que o Defender não deve verificar, como vhdx. Vale para todos os arquivos desse tipo, em qualquer pasta." -Action "Continuar"
                if ($v) { Start-WSAddExclusion -Kind Extension -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Abrir Segurança do Windows" -Icon 0xE8A7 -OnClick { Start-Process 'windowsdefender:' }))
    [void]$st.Children.Add($row)
    $sync.UI.DefenderList = New-WSStack -Margin '0,6,0,0'
    [void]$st.Children.Add($sync.UI.DefenderList)
    $card.Child = $st
    [void]$Body.Children.Add($card)
}

function Update-WSDefenderList {
    $list = $sync.UI.DefenderList
    if (-not $list) { return }
    $list.Children.Clear()
    [void]$list.Children.Add((New-WSText -Text "Lendo as exclusões..." -Size 12 -Brush SubTextBrush))
    $sync.DefenderError = $null
    Start-WSJob -Name "Exclusões do Defender" -Background -ScriptBlock {
        try {
            . ([scriptblock]::Create((Get-WSModuleText -Name defender)))
            Get-WSDefenderExclusions
        } catch { $sync.DefenderError = $_.Exception.Message }
    } -OnComplete { Show-WSDefenderList -State ($args[0] | Select-Object -First 1) } | Out-Null
}

function Show-WSDefenderList {
    param($State)
    $list = $sync.UI.DefenderList
    $list.Children.Clear()
    if (-not $State -or -not $State.Available) {
        $why = if ($State) { $State.Message } else { "Não foi possível ler as exclusões. $($sync.DefenderError)" }
        if ($State -and $State.OtherAV) { $why = "Quem protege este PC é o $($State.OtherAV), e o Windows Defender está desligado. As exclusões precisam ser feitas no $($State.OtherAV)." }
        [void]$list.Children.Add((New-WSText -Text $why -Size 12.5 -Brush WarningBrush -Wrap))
        return
    }
    if ($State.OtherAV) {
        [void]$list.Children.Add((New-WSText -Text "Quem protege este PC é o $($State.OtherAV). As exclusões abaixo valem só para o Windows Defender; para o $($State.OtherAV), use as configurações dele." -Size 12.5 -Brush WarningBrush -Wrap -Margin '0,0,0,8'))
    } elseif (-not $State.Active) {
        [void]$list.Children.Add((New-WSText -Text "A proteção em tempo real do Defender está desligada neste PC." -Size 12.5 -Brush WarningBrush -Wrap -Margin '0,0,0,8'))
    }
    $items = @($State.Items)
    if (-not $items.Count) {
        [void]$list.Children.Add((New-WSText -Text "Nenhuma exclusão: o Defender verifica tudo." -Size 12.5 -Brush SuccessBrush -Wrap))
        return
    }
    $risky = @($items | Where-Object { $_.Risk }).Count
    if ($risky) {
        [void]$list.Children.Add((New-WSText -Text "$(if ($risky -eq 1) { "1 exclusão arriscada" } else { "$risky exclusões arriscadas" }). Vírus também criam exclusões para não serem encontrados: se você não reconhece alguma, remova." -Size 12.5 -Brush DangerBrush -Wrap -Margin '0,0,0,8'))
    }
    foreach ($kind in 'Path', 'Process', 'Extension') {
        $group = @($items | Where-Object { $_.Kind -eq $kind })
        if (-not $group.Count) { continue }
        [void]$list.Children.Add((New-WSText -Text "$($WSExclusionLabels[$kind].Title) ($($group.Count))" -Size 13 -Weight SemiBold -Margin '0,8,0,6'))
        foreach ($item in $group) {
            $detail = @()
            if ($item.Risk) { $detail += "Arriscada: $($item.Risk)." }
            if ($item.Missing) { $detail += "Não existe mais neste PC." }
            if ($item.Policy) { $detail += "Definida por uma política deste computador; não dá para remover por aqui." }
            $btn = New-WSButton -Text "Remover" -Icon 0xE74D -Kind Danger -Tag $item -OnClick { Start-WSRemoveExclusion -Item $this.Tag }
            $btn.IsEnabled = -not $item.Policy
            $title = if ($kind -eq 'Extension') { '.' + $item.Value.TrimStart('.') } else { $item.Value }
            $p = @{ Icon = $WSExclusionLabels[$kind].Icon; Title = $title; Detail = ($detail -join ' '); Right = $btn }
            if ($item.Risk) { $p.Badge = "ARRISCADA"; $p.BadgeBrush = 'DangerBrush'; $p.IconBrush = 'DangerBrush' }
            [void]$list.Children.Add((New-WSListRow @p))
        }
    }
}

function Start-WSAddExclusion {
    param([string]$Kind, [string]$Value)
    try {
        . ([scriptblock]::Create((Get-WSModuleText -Name defender)))
    } catch { Show-WSMessage -Message $_.Exception.Message -Title "Exclusões do Defender" -Icon Warning | Out-Null; return }
    $v = Format-WSExclusion -Kind $Kind -Value $Value
    $problem = Test-WSExclusionValue -Kind $Kind -Value $v
    if ($problem) { Show-WSMessage -Message $problem -Title "Exclusões do Defender" -Icon Warning | Out-Null; return }
    $what = switch ($Kind) { 'Path' { $v } 'Process' { "os arquivos abertos por $v" } default { "todos os arquivos .$v" } }
    $risk = Get-WSExclusionRisk -Kind $Kind -Value $v
    if ($risk) {
        $ok = Confirm-WSTyped -Title "Exclusão arriscada" -Message "O Defender deixaria de verificar $what.`n`nIsso é arriscado: $risk. Se der, escolha algo mais específico." -Expected 'EXCLUIR' -Action "Adicionar mesmo assim"
    } else {
        $ok = Confirm-WSAction -Message "O Defender vai deixar de verificar $what.`n`nContinue só se você confia nisso. Adicionar?" -Title "Exclusões do Defender"
    }
    if ($ok) { Start-WSExclusionJob -Action Add -Kind $Kind -Value $v }
}

function Start-WSRemoveExclusion {
    param($Item)
    if (-not (Confirm-WSAction -Message "Remover a exclusão de $($Item.Value)?`n`nO arquivo ou pasta não é apagado: o Defender só volta a verificar." -Title "Exclusões do Defender")) { return }
    Start-WSExclusionJob -Action Remove -Kind $Item.Kind -Value $Item.Value
}

function Start-WSExclusionJob {
    param([ValidateSet('Add', 'Remove')][string]$Action, [string]$Kind, [string]$Value)
    $sync.DefenderError = $null
    $name = if ($Action -eq 'Add') { "Adicionando exclusão do Defender" } else { "Removendo exclusão do Defender" }
    Start-WSJob -Name $name -Arguments @{ Acao = $Action; Tipo = $Kind; Valor = $Value } -ScriptBlock {
        param($Acao, $Tipo, $Valor)
        try {
            . ([scriptblock]::Create((Get-WSModuleText -Name defender)))
            if ($Acao -eq 'Add') { Add-WSDefenderExclusion -Kind $Tipo -Value $Valor } else { Remove-WSDefenderExclusion -Kind $Tipo -Value $Valor }
        } catch { $sync.DefenderError = $_.Exception.Message; throw }
    } -OnComplete {
        $err = $sync.DefenderError
        Update-WSDefenderList
        if ($err) { Show-WSMessage -Message "Não deu certo: $err" -Title "Exclusões do Defender" -Icon Warning | Out-Null }
    } | Out-Null
}
