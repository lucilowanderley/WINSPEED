# ============================================================================
#  Configuracoes: atalho na Area de Trabalho e usuarios do Windows
# ============================================================================

function New-WSShortcutSection {
    param($Body)
    [void]$Body.Children.Add((New-WSSectionHeader -Title "Atalho na Área de Trabalho" -Subtitle "Abre o WINSPEED com dois cliques, sempre na versão mais nova (como administrador)." -Icon 0xE8A7))
    $card = New-WSCard
    $st = New-WSStack
    $has = Test-Path (Get-WSDesktopShortcutPath)
    $sync.UI.ShortcutInfo = New-WSText -Text $(if ($has) { "O atalho WINSPEED já está na Área de Trabalho." } else { "Ainda não há atalho na Área de Trabalho." }) -Size 12 -Brush $(if ($has) { 'SuccessBrush' } else { 'SubTextBrush' }) -Margin '0,0,0,8'
    [void]$st.Children.Add($sync.UI.ShortcutInfo)
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text $(if ($has) { "Recriar atalho" } else { "Criar atalho na Área de Trabalho" }) -Icon 0xE8A7 -Kind Primary -OnClick {
                try {
                    $l = New-WSDesktopShortcut
                    $sync.UI.ShortcutInfo.Text = "Atalho criado: $l"
                    $sync.UI.ShortcutInfo.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SuccessBrush')
                } catch { Show-WSMessage -Message "Não foi possível criar o atalho: $($_.Exception.Message)" -Icon Warning | Out-Null }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Remover atalho" -Icon 0xE74D -OnClick {
                Remove-Item (Get-WSDesktopShortcutPath) -Force -ErrorAction SilentlyContinue
                $sync.UI.ShortcutInfo.Text = "Atalho removido."
                $sync.UI.ShortcutInfo.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
            }))
    [void]$st.Children.Add($row)
    $card.Child = $st
    [void]$Body.Children.Add($card)
}

function New-WSUsersSection {
    param($Body)
    [void]$Body.Children.Add((New-WSSectionHeader -Title "Usuários do Windows" -Subtitle "Renomeie, adicione ou remova contas deste computador. A conta em uso e o último administrador ficam protegidos." -Icon 0xE716))
    $card = New-WSCard
    $st = New-WSStack
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Adicionar usuário" -Icon 0xE8FA -Kind Primary -OnClick { Show-WSNewUserDialog }))
    [void]$row.Children.Add((New-WSButton -Text "Atualizar lista" -Icon 0xE72C -OnClick { Update-WSUserList }))
    [void]$st.Children.Add($row)
    $sync.UI.UserList = New-WSStack -Margin '0,6,0,0'
    [void]$st.Children.Add($sync.UI.UserList)
    $card.Child = $st
    [void]$Body.Children.Add($card)
    Update-WSUserList
}

function Update-WSUserList {
    $list = $sync.UI.UserList
    if (-not $list) { return }
    $list.Children.Clear()
    $users = @(try { Get-WSLocalUsers } catch { Write-WSLog "Usuários: $($_.Exception.Message)" -Level WARN })
    foreach ($u in ($users | Sort-Object @{ E = { -not $_.Enabled } }, @{ E = { $_.BuiltIn } }, Name)) {
        if ($u.BuiltIn -and -not $u.Enabled) { continue }   # contas internas desativadas (Convidado, WDAGUtility...)
        $b = New-Object System.Windows.Controls.Border
        $b.BorderThickness = '0,0,0,1'; $b.Padding = '0,8'
        $b.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'BorderBrush')
        $g = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = '*'
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
        $g.ColumnDefinitions.Add($c0); $g.ColumnDefinitions.Add($c1)
        $info = New-WSStack
        $title = $u.Name + $(if ($u.FullName -and $u.FullName -ne $u.Name) { "  ($($u.FullName))" })
        [void]$info.Children.Add((New-WSText -Text $title -Size 13.5 -Weight SemiBold))
        $tags = @($(if ($u.Admin) { "Administrador" } else { "Padrão" }))
        if ($u.Microsoft) { $tags += "conta Microsoft" }
        if ($u.Current) { $tags += "em uso agora" }
        if (-not $u.Enabled) { $tags += "desativada" }
        if ($u.LastLogon) { $tags += "último acesso $($u.LastLogon)" }
        if ($u.ProfilePath) { $tags += $u.ProfilePath }
        [void]$info.Children.Add((New-WSText -Text ($tags -join "  ·  ") -Size 11.5 -Brush SubTextBrush -Wrap))
        [System.Windows.Controls.Grid]::SetColumn($info, 0)
        [void]$g.Children.Add($info)
        $btns = New-WSStack -Orientation Horizontal
        $btns.VerticalAlignment = 'Center'
        [void]$btns.Children.Add((New-WSButton -Text "Renomear" -Icon 0xE8AC -Tag $u -Margin '0,0,6,0' -OnClick { Start-WSRenameUser -User $this.Tag }))
        $adm = New-WSButton -Text $(if ($u.Admin) { "Tornar padrão" } else { "Tornar administrador" }) -Icon 0xE7EF -Tag $u -Margin '0,0,6,0' -OnClick { Start-WSToggleAdmin -User $this.Tag }
        $adm.IsEnabled = -not $u.Current
        [void]$btns.Children.Add($adm)
        $rm = New-WSButton -Text "Remover" -Icon 0xE74D -Kind Danger -Tag $u -Margin '0' -OnClick { Start-WSRemoveUser -User $this.Tag }
        $rm.IsEnabled = -not $u.Current -and -not $u.BuiltIn
        if ($u.Current) { $rm.ToolTip = "Não dá para remover a conta em uso" }
        [void]$btns.Children.Add($rm)
        [System.Windows.Controls.Grid]::SetColumn($btns, 1)
        [void]$g.Children.Add($btns)
        $b.Child = $g
        [void]$list.Children.Add($b)
    }
}

function Start-WSRenameUser {
    param($User)
    $new = Read-WSText -Title "Renomear usuário" -Message "Novo nome de login de '$($User.Name)' (até 20 caracteres). A pasta $($User.ProfilePath) continua com o nome antigo; isso é normal e não atrapalha.$(if ($User.Microsoft) { "`n`nEsta é uma conta Microsoft: o nome mostrado na tela de entrada vem da conta Microsoft (account.microsoft.com)." })" -Default $User.Name -Action "Continuar"
    if ($null -eq $new) { return }
    $new = $new.Trim()
    $full = Read-WSText -Title "Renomear usuário" -Message "Nome completo exibido na tela de entrada (pode ter espaços e acentos). Deixe igual ao login se preferir." -Default $(if ($User.FullName) { $User.FullName } else { $new }) -Action "Renomear"
    if ($null -eq $full) { return }
    try {
        [void](Rename-WSLocalUser -Name $User.Name -NewName $new -FullName $full.Trim())
        Show-WSMessage -Message "Pronto. O novo nome aparece na tela de entrada depois de sair da conta ou reiniciar." -Title "Renomear usuário" | Out-Null
    } catch { Show-WSMessage -Message "Não foi possível renomear: $($_.Exception.Message)" -Title "Renomear usuário" -Icon Warning | Out-Null }
    Update-WSUserList
}

function Start-WSToggleAdmin {
    param($User)
    $to = -not $User.Admin
    $msg = if ($to) { "Dar permissão de administrador para '$($User.Name)'? Administradores podem instalar programas e mudar qualquer configuração." } else { "Tornar '$($User.Name)' um usuário padrão (sem permissão de administrador)?" }
    if (-not (Confirm-WSAction -Message $msg -Title "Tipo de conta")) { return }
    try { [void](Set-WSLocalUserAdmin -Name $User.Name -Admin $to) } catch { Show-WSMessage -Message $_.Exception.Message -Title "Tipo de conta" -Icon Warning | Out-Null }
    Update-WSUserList
}

function Start-WSRemoveUser {
    param($User)
    $keep = Show-WSMessage -Message "Remover a conta '$($User.Name)'.`n`nApagar também a pasta do usuário ($($User.ProfilePath)) com documentos, área de trabalho, downloads e fotos?`n`nSim = apaga a conta E os arquivos`nNão = apaga só a conta e mantém a pasta`nCancelar = não faz nada" -Title "Remover usuário" -Buttons YesNoCancel -Icon Warning
    if ($keep -eq 'Cancel' -or $keep -eq 'None') { return }
    $del = ($keep -eq 'Yes')
    $what = if ($del) { "a conta e TODOS os arquivos da pasta $($User.ProfilePath)" } else { "a conta (a pasta $($User.ProfilePath) fica)" }
    if (-not (Confirm-WSTyped -Title "Remover usuário" -Message "Isso apaga $what. Não dá para desfazer.`n`nDigite o nome do usuário para confirmar:" -Expected $User.Name -Action "Remover")) { return }
    Start-WSJob -Name "Removendo o usuário $($User.Name)" -Arguments @{ N = $User.Name; D = $del } -ScriptBlock { param($N, $D) Remove-WSLocalUser -Name $N -DeleteProfile:$D } -OnComplete { Update-WSUserList } | Out-Null
}

function Show-WSNewUserDialog {
    $w = New-Object System.Windows.Window
    $w.Title = "Adicionar usuário"; $w.Owner = $sync.Form; $w.WindowStartupLocation = 'CenterOwner'
    $w.SizeToContent = 'Height'; $w.Width = 520; $w.ResizeMode = 'NoResize'
    $w.Resources.MergedDictionaries.Add($sync.Form.Resources)
    $w.SetResourceReference([System.Windows.Window]::BackgroundProperty, 'BgBrush')
    $s = New-WSStack -Margin '20'
    $mk = {
        param($label, $ctl)
        [void]$s.Children.Add((New-WSText -Text $label -Size 12.5 -Margin '0,0,0,4'))
        $ctl.Padding = '6,4'; $ctl.Margin = '0,0,0,12'; $ctl.FontSize = 13
        [void]$s.Children.Add($ctl)
    }
    $name = New-Object System.Windows.Controls.TextBox; & $mk "Nome de login (até 20 caracteres, sem espaços de preferência)" $name
    $full = New-Object System.Windows.Controls.TextBox; & $mk "Nome completo (opcional, aparece na tela de entrada)" $full
    $pw1 = New-Object System.Windows.Controls.PasswordBox; & $mk "Senha (deixe em branco para entrar sem senha)" $pw1
    $pw2 = New-Object System.Windows.Controls.PasswordBox; & $mk "Repita a senha" $pw2
    $adm = New-Object System.Windows.Controls.CheckBox
    $adm.Content = "Administrador (pode instalar programas e mudar configurações)"; $adm.Margin = '0,0,0,14'
    $adm.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
    [void]$s.Children.Add($adm)
    $err = New-WSText -Text "" -Size 12 -Brush DangerBrush -Wrap -Margin '0,0,0,8'
    [void]$s.Children.Add($err)
    $row = New-WSStack -Orientation Horizontal
    $row.HorizontalAlignment = 'Right'
    $script:WSNewUser = $null
    [void]$row.Children.Add((New-WSButton -Text "Criar usuário" -Kind Primary -Tag @{ W = $w; N = $name; F = $full; P1 = $pw1; P2 = $pw2; A = $adm; E = $err } -OnClick {
                $t = $this.Tag
                $n = $t.N.Text.Trim()
                $e = Test-WSUserName $n
                if (-not $e -and $t.P1.Password -ne $t.P2.Password) { $e = "As senhas não são iguais." }
                if ($e) { $t.E.Text = $e; return }
                $script:WSNewUser = @{ Name = $n; FullName = $t.F.Text.Trim(); Password = $t.P1.Password; Admin = [bool]$t.A.IsChecked }
                $t.W.Close()
            }))
    [void]$row.Children.Add((New-WSButton -Text "Cancelar" -Tag $w -OnClick { $this.Tag.Close() }))
    [void]$s.Children.Add($row)
    $w.Content = $s
    [void]$w.ShowDialog()
    $u = $script:WSNewUser
    if (-not $u) { return }
    try {
        [void](New-WSLocalUser -Name $u.Name -FullName $u.FullName -Password $u.Password -Admin:$u.Admin)
        Show-WSMessage -Message "Usuário '$($u.Name)' criado. Ele aparece na tela de entrada; a pasta dele é criada no primeiro acesso." -Title "Adicionar usuário" | Out-Null
    } catch { Show-WSMessage -Message "Não foi possível criar: $($_.Exception.Message)" -Title "Adicionar usuário" -Icon Warning | Out-Null }
    Update-WSUserList
}
