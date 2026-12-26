# ============================================================================
#  Tela Seguranca: analise do svchost.exe (as exclusoes do Defender ficam em Defender.ps1)
# ============================================================================

function Build-WSSecurityPage {
    param($Page)
    $body = $Page.Body
    $head = New-WSSectionHeader -Title "Análise do svchost" -Icon 0xEA18 -Subtitle "O svchost.exe é o programa do Windows que roda os serviços, por isso é normal ter dezenas abertos. Malwares costumam imitar o nome dele ou se esconder dentro dele."
    if (Test-WSNew $WSPages.Security.Novo) { [void]$head.Children[0].Children.Add((New-WSBadge -Text 'NOVO')) }
    [void]$body.Children.Add($head)
    $card = New-WSStack
    [void]$card.Children.Add((New-WSText -Wrap -Size 12.5 -Text "A análise confere: pasta e assinatura de cada svchost aberto, quem o abriu, nomes parecidos (scvhost, svch0st...), a DLL de cada serviço e as DLLs carregadas agora. Ela só lê: não encerra, não apaga e não envia nada."))
    $actions = New-WSWrap -Margin '0,14,0,0'
    $sync.UI.SvcHostRun = New-WSButton -Text "Analisar o svchost" -Icon 0xE721 -Kind Primary -OnClick { Start-WSSvcHostAnalysis }
    [void]$actions.Children.Add($sync.UI.SvcHostRun)
    $sync.UI.SvcHostCopy = New-WSButton -Text "Copiar relatório" -Icon 0xE8C8 -OnClick {
        try { [System.Windows.Clipboard]::SetText((Get-WSSvcHostReport -Result $sync.SvcHostResult)); Set-WSStatus -Text "Relatório copiado" -Percent -2 }
        catch { Write-WSLog "Não foi possível copiar o relatório: $($_.Exception.Message)" -Level WARN }
    }
    $sync.UI.SvcHostCopy.Visibility = 'Collapsed'
    [void]$actions.Children.Add($sync.UI.SvcHostCopy)
    [void]$actions.Children.Add((New-WSButton -Text "Segurança do Windows" -Icon 0xE72E -ToolTip "Abre o antivírus do Windows para fazer uma verificação completa" -OnClick { Start-Process 'windowsdefender:' }))
    [void]$card.Children.Add($actions)
    [void]$body.Children.Add((New-WSCard -Child $card))
    $sync.UI.SvcHostResults = New-WSStack
    [void]$body.Children.Add($sync.UI.SvcHostResults)
    [void]$body.Children.Add((New-WSText -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,0' -Text "Esta análise aponta sinais suspeitos e não substitui o antivírus."))
    New-WSDefenderSection -Body $body
}

function Start-WSSvcHostAnalysis {
    try { $mod = Get-WSModuleText -Name svchost } catch { Show-WSMessage -Message $_.Exception.Message -Title "Análise do svchost" -Icon Warning | Out-Null; return }
    Start-WSJob -Name "Analisando o svchost" -Arguments @{ Modulo = $mod } -ScriptBlock { param($Modulo) . ([scriptblock]::Create($Modulo)); Get-WSSvcHostAnalysis } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['SvcHostAnalysis'] })[-1]
        if ($r) { Show-WSSvcHostResult -Result $r }
    } | Out-Null
}

function Show-WSSvcHostResult {
    param($Result)
    $sync.SvcHostResult = $Result
    $sync.UI.SvcHostCopy.Visibility = 'Visible'
    Set-WSButtonText $sync.UI.SvcHostRun "Analisar de novo"
    $list = $sync.UI.SvcHostResults
    $list.Children.Clear()

    $title, $icon, $brush = switch ($Result.State) {
        'bad' { "$($Result.Bad) item(ns) com forte sinal de malware", 0xE7BA, 'DangerBrush' }
        'warn' { "$($Result.Warn) item(ns) para conferir", 0xE7BA, 'WarningBrush' }
        default { "Nenhum sinal de malware no svchost", 0xE73E, 'SuccessBrush' }
    }
    $detail = "$($Result.Processes) processos, $($Result.Services) serviços e $($Result.Files) arquivos conferidos em $($Result.Time)."
    if ($Result.Protected) { $detail += " $($Result.Protected) svchost são protegidos pelo Windows: deles foi conferido o que o Windows deixa ver, sem a lista de DLLs carregadas." }
    if ($Result.State -ne 'ok') { $detail += "`nNão apague nem encerre por conta própria: pesquise o arquivo no VirusTotal e faça uma verificação completa com o seu antivírus." }
    [void]$list.Children.Add((New-WSListRow -Icon $icon -IconBrush $brush -Title $title -Detail $detail))

    $sections = @(
        @{ State = 'bad'; Badge = "SUSPEITO"; Icon = 0xE7BA; Brush = 'DangerBrush' },
        @{ State = 'warn'; Badge = "CONFERIR"; Icon = 0xE7BA; Brush = 'WarningBrush' },
        @{ State = 'info'; Badge = "INFORMAÇÃO"; Icon = 0xE946; Brush = 'SubTextBrush' }
    )
    foreach ($s in $sections) {
        foreach ($it in @($Result.Items | Where-Object State -eq $s.State)) {
            $right = $null
            if ($it.Sha256) {
                $right = New-WSStack -Orientation Horizontal
                [void]$right.Children.Add((New-WSButton -Text "Abrir pasta" -Icon 0xE838 -Margin '0,0,8,0' -Tag $it.Path -OnClick { Start-Process explorer.exe -ArgumentList "/select,`"$($this.Tag)`"" }))
                [void]$right.Children.Add((New-WSButton -Text "VirusTotal" -Icon 0xE721 -Margin '0' -Tag $it.Sha256 -ToolTip "Pesquisa a identificação (SHA-256) no site. O arquivo não é enviado." -OnClick { Start-Process "https://www.virustotal.com/gui/file/$($this.Tag)" }))
            }
            $text = if ($it.Path) { "$($it.Detail)`n$($it.Path)" } else { $it.Detail }
            [void]$list.Children.Add((New-WSListRow -Icon $s.Icon -IconBrush $s.Brush -Title $it.Title -Detail $text -Badge $s.Badge -BadgeBrush $s.Brush -Right $right))
        }
    }
}

function Get-WSSvcHostReport {
    param($Result)
    $lines = @("WINSPEED - Análise do svchost em $($Result.Time)",
        "$($Result.Processes) processos, $($Result.Services) serviços, $($Result.Files) arquivos. Suspeitos: $($Result.Bad). Para conferir: $($Result.Warn).", '')
    foreach ($it in $Result.Items) {
        $lines += "[$($it.State)] $($it.Title): $($it.Detail)"
        if ($it.Path) { $lines += "    $($it.Path)" }
        if ($it.Sha256) { $lines += "    SHA-256: $($it.Sha256)" }
    }
    return $lines -join "`r`n"
}
