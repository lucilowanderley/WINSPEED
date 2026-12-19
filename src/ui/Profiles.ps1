# ============================================================================
#  Interface: escanear o PC, marcadores de estado e perfis do usuario
# ============================================================================

function Set-WSMarker {
    param($Marker, [string]$Text, [string]$Brush)
    if (-not $Marker) { return }
    if (-not $Text) { $Marker.Visibility = 'Collapsed'; return }
    $Marker.Child.Text = $Text
    $Marker.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, $Brush)
    $Marker.Child.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $Brush)
    $Marker.Visibility = 'Visible'
}

function Add-WSRowMarkers {
    <#
    .SYNOPSIS
        Cria um selo (oculto) ao lado do titulo de cada linha do grupo.
    #>
    param([string]$Group)
    if (-not $sync.Markers) { $sync.Markers = @{} }
    $sync.Markers[$Group] = @{}
    foreach ($k in $sync.Controls[$Group].Keys) {
        $titleRow = $sync.Controls[$Group][$k].Content.Children[0]
        $m = New-WSBadge -Text "..." -Brush SubTextBrush
        $m.Visibility = 'Collapsed'
        [void]$titleRow.Children.Add($m)
        $sync.Markers[$Group][$k] = $m
    }
}

function Set-WSTweakMarkers {
    param($States)
    if (-not $States -or -not $sync.Markers -or -not $sync.Markers['tweaks']) { return }
    foreach ($k in $sync.Markers['tweaks'].Keys) {
        $v = if ($k -eq 'TweakRestorePoint') { '' } else { [string]$States[$k] }
        switch ($v) {
            'aplicado' { Set-WSMarker $sync.Markers['tweaks'][$k] "Já aplicado" 'SuccessBrush' }
            'parcial' { Set-WSMarker $sync.Markers['tweaks'][$k] "Parcial" 'WarningBrush' }
            'nao' { Set-WSMarker $sync.Markers['tweaks'][$k] "Não aplicado" 'SubTextBrush' }
            default { Set-WSMarker $sync.Markers['tweaks'][$k] $null $null }
        }
    }
}

function Set-WSFeatureMarkers {
    param($States)
    if (-not $States -or -not $sync.Markers -or -not $sync.Markers['features']) { return }
    foreach ($k in $sync.Markers['features'].Keys) {
        if ($null -eq $States[$k]) { Set-WSMarker $sync.Markers['features'][$k] $null $null }
        elseif ($States[$k]) { Set-WSMarker $sync.Markers['features'][$k] "Instalado" 'SuccessBrush' }
        else { Set-WSMarker $sync.Markers['features'][$k] "Não instalado" 'SubTextBrush' }
    }
}

function Update-WSTweakStatus {
    Start-WSJob -Background -Name "Verificando ajustes aplicados" -ScriptBlock { Get-WSAllTweakStates } -OnComplete {
        $st = @($args[0] | Where-Object { $_ -is [hashtable] })[-1]
        if ($st) { $sync.TweakStates = $st; Set-WSTweakMarkers -States $st }
    } | Out-Null
}

function Update-WSFeatureStatus {
    Start-WSJob -Background -Name "Verificando recursos ativados" -ScriptBlock { Get-WSFeatureStates } -OnComplete {
        $st = @($args[0] | Where-Object { $_ -is [hashtable] })[-1]
        if ($st) { $sync.FeatureStates = $st; Set-WSFeatureMarkers -States $st }
    } | Out-Null
}

function Select-WSAppliedTweaks {
    <#
    .SYNOPSIS
        Marca na lista exatamente os ajustes que ja estao aplicados neste PC.
    #>
    $st = $sync.TweakStates
    if (-not $st -or -not $sync.Controls['tweaks']) { return 0 }
    $n = 0
    foreach ($k in $sync.Controls['tweaks'].Keys) {
        $on = ($st[$k] -eq 'aplicado' -and $k -ne 'TweakRestorePoint')
        $sync.Controls['tweaks'][$k].IsChecked = $on
        if ($on) { $n++ }
    }
    Update-WSTweakCount
    return $n
}

function Start-WSPcScan {
    <#
    .SYNOPSIS
        Escaneia o PC inteiro e marca o estado em todas as telas. -SaveAs grava o resultado como perfil.
    #>
    param([string]$SaveAs, [switch]$IncludeApps)
    Initialize-WSAllPages
    $sync.ScanSaveAs = $SaveAs
    Start-WSJob -Name "Escaneando o PC" -Arguments @{ IncludeApps = [bool]$IncludeApps } -ScriptBlock { param($IncludeApps) Invoke-WSPcScan -IncludeApps:$IncludeApps } -OnComplete {
        $scan = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['ScanTweaks'] })[-1]
        if (-not $scan) { Show-WSMessage -Message "Não foi possível escanear o PC. Veja o registro para detalhes." -Title "Escanear o PC" -Icon Warning | Out-Null; return }
        $sync.LastScan = $scan
        $sync.TweakStates = $scan.ScanTweaks
        $sync.FeatureStates = $scan.ScanFeatures
        Set-WSTweakMarkers -States $scan.ScanTweaks
        Set-WSFeatureMarkers -States $scan.ScanFeatures
        Update-WSAppxStatus
        if ($sync.Controls['toggles']) { Update-WSToggleStates }
        $msg = "Resultado do escaneamento ($($scan.When)):`n`n" +
        "  - Ajustes já aplicados: $(@($scan.Applied).Count) de $(@($scan.ScanTweaks.Keys).Count)`n" +
        "  - Ajustes parciais: $(@($scan.Partial).Count)`n" +
        "  - Apps nativos já removidos: $(@($scan.Removed).Count) de $(@($scan.ScanAppx.Keys).Count)`n" +
        "  - Recursos do Windows ativados: $(@($scan.FeaturesOn).Count)`n"
        if (@($scan.ScanApps).Count) { $msg += "  - Programas do catálogo instalados: $(@($scan.ScanApps).Count)`n" }
        if ($sync.UI.ScanSummary) { $sync.UI.ScanSummary.Text = ($msg -replace "`n`n", "`n").Trim() }
        if ($sync.ScanSaveAs) {
            $p = ConvertTo-WSScanProfile -Scan $scan -Name $sync.ScanSaveAs -Theme $sync.Theme
            $file = Save-WSProfile -Name $sync.ScanSaveAs -Data $p
            Update-WSProfileList
            Show-WSMessage -Message ($msg + "`nPerfil '$($sync.ScanSaveAs)' salvo com o estado deste PC, as personalizações e o tema do WINSPEED:`n$file`n`nCarregue o perfil em outro PC (ou na ISO personalizada) para repetir tudo.") -Title "Escanear o PC" | Out-Null
        } else {
            $msg += "`nOs selos 'Já aplicado', 'Instalado' e 'Ativado' aparecem em cada tela.`n`nMarcar na tela Ajustes só o que já está aplicado neste PC?"
            if (Confirm-WSAction -Message $msg -Title "Escanear o PC") {
                $n = Select-WSAppliedTweaks
                Write-WSLog "$n ajuste(s) já aplicados foram marcados na tela Ajustes." -Level OK
            }
        }
    } | Out-Null
}

function Get-WSProfileNameInput {
    $n = if ($sync.UI.ProfileName) { $sync.UI.ProfileName.Text.Trim() } else { '' }
    if (-not $n) { $n = "Meu PC $env:COMPUTERNAME" }
    return $n
}

function Save-WSSelectionProfile {
    Initialize-WSAllPages
    $name = Get-WSProfileNameInput
    $sel = Get-WSMergedSelection
    $sel.origem = 'selecao'
    $file = Save-WSProfile -Name $name -Data $sel
    Update-WSProfileList
    Show-WSMessage -Message "Perfil '$name' salvo com a sua seleção de apps, ajustes, bloatware, recursos, personalizações e o tema:`n$file" -Title "Perfis" | Out-Null
}

function Update-WSProfileList {
    $list = $sync.UI.ProfileList
    if (-not $list) { return }
    $list.Children.Clear()
    $profiles = @(Get-WSProfiles)
    if ($profiles.Count -eq 0) {
        [void]$list.Children.Add((New-WSText -Text "Nenhum perfil salvo ainda." -Size 12 -Brush SubTextBrush -Margin '0,4,0,0'))
        return
    }
    foreach ($p in $profiles) {
        $btns = New-WSStack -Orientation Horizontal
        [void]$btns.Children.Add((New-WSButton -Text "Carregar" -Icon 0xE8E5 -Kind Primary -Tag $p.Path -Margin '0,0,8,0' -OnClick { Import-WSSelection -Path ([string]$this.Tag) }))
        [void]$btns.Children.Add((New-WSButton -Text "Usar na ISO" -Icon 0xE958 -Tag $p.Path -Margin '0,0,8,0' -ToolTip "Usa este perfil na ISO personalizada" -OnClick {
                    $sync.IsoSelectionFile = [string]$this.Tag
                    $sync.UI.NavIso.IsChecked = $true
                    Initialize-WSPage -Name Iso
                    $sync.Controls['iso']['MySelection'].IsChecked = $true
                    Update-WSIsoSelectionInfo
                }))
        [void]$btns.Children.Add((New-WSButton -Text "Excluir" -Icon 0xE74D -Tag $p.Path -Margin '0' -OnClick {
                    $f = [string]$this.Tag
                    if (Confirm-WSAction -Message "Excluir o perfil $([IO.Path]::GetFileNameWithoutExtension($f))?" -Title "Perfis") {
                        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
                        Update-WSProfileList
                    }
                }))
        $badge = if ($p.Origin -eq 'escaneamento') { "Escaneado do PC" } else { "Minha seleção" }
        [void]$list.Children.Add((New-WSListRow -Icon 0xE77B -Title $p.Name -Detail "Salvo em $($p.Saved): $($p.Counts)" -Badge $badge -BadgeBrush $(if ($p.Origin -eq 'escaneamento') { 'AccentBrush' } else { 'SuccessBrush' }) -Right $btns))
    }
}

function New-WSProfilesSection {
    <#
    .SYNOPSIS
        Secao "Escanear o PC e perfis" da tela Configuracoes.
    #>
    param($Body)
    [void]$Body.Children.Add((New-WSSectionHeader -Title "Escanear o PC e perfis" -Subtitle "Descubra o que já está configurado neste PC (ajustes, apps nativos, recursos, personalização) e salve como perfil, junto com o tema do WINSPEED. Carregue o perfil depois, em outro PC ou na ISO personalizada." -Icon 0xE773))
    $card = New-WSCard
    $s = New-WSStack
    $nameRow = New-WSStack -Orientation Horizontal -Margin '0,0,0,10'
    [void]$nameRow.Children.Add((New-WSText -Text "Nome do perfil:" -Weight SemiBold -Margin '0,6,10,0'))
    $sync.UI.ProfileName = New-Object System.Windows.Controls.TextBox
    $sync.UI.ProfileName.Width = 280
    $sync.UI.ProfileName.Padding = '6,4'
    $sync.UI.ProfileName.Text = "Meu PC $env:COMPUTERNAME"
    [void]$nameRow.Children.Add($sync.UI.ProfileName)
    [void]$s.Children.Add($nameRow)
    $r = New-WSWrap
    [void]$r.Children.Add((New-WSButton -Text "Escanear o PC e salvar perfil" -Icon 0xE773 -Kind Primary -ToolTip "Lê o que já está aplicado no PC e grava como perfil" -OnClick {
                $apps = Confirm-WSAction -Message "Incluir também os programas instalados (pelo WinGet)? Isso deixa o escaneamento um pouco mais lento." -Title "Escanear o PC"
                Start-WSPcScan -SaveAs (Get-WSProfileNameInput) -IncludeApps:$apps
            }))
    [void]$r.Children.Add((New-WSButton -Text "Só escanear" -Icon 0xE773 -OnClick { Start-WSPcScan }))
    [void]$r.Children.Add((New-WSButton -Text "Salvar minha seleção como perfil" -Icon 0xE74E -OnClick { Save-WSSelectionProfile }))
    [void]$r.Children.Add((New-WSButton -Text "Importar perfil de arquivo" -Icon 0xE8E5 -OnClick {
                $f = Select-WSOpenFile -Filter "Perfil do WINSPEED (*.json)|*.json" -Title "Importar perfil"
                if ($f) {
                    New-Item -Path (Get-WSProfileDir) -ItemType Directory -Force | Out-Null
                    $dest = Join-Path (Get-WSProfileDir) ([IO.Path]::GetFileName($f))
                    if ($f -ne $dest) { Copy-Item -LiteralPath $f -Destination $dest -Force }
                    Update-WSProfileList
                    Import-WSSelection -Path $dest
                }
            }))
    [void]$r.Children.Add((New-WSButton -Text "Abrir pasta de perfis" -Icon 0xE838 -OnClick {
                New-Item -Path (Get-WSProfileDir) -ItemType Directory -Force | Out-Null
                Start-Process explorer.exe -ArgumentList (Get-WSProfileDir)
            }))
    [void]$s.Children.Add($r)
    $sync.UI.ScanSummary = New-WSText -Text "" -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,8'
    [void]$s.Children.Add($sync.UI.ScanSummary)
    $sync.UI.ProfileList = New-WSStack -Margin '0,6,0,0'
    [void]$s.Children.Add($sync.UI.ProfileList)
    $card.Child = $s
    [void]$Body.Children.Add($card)
    Update-WSProfileList
}
