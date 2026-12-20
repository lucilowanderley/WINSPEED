# ============================================================================
#  Usuarios locais do Windows: listar, renomear, adicionar e remover
# ============================================================================

function Get-WSAdminGroupName {
    # Nome do grupo Administradores no idioma do Windows (pelo SID fixo)
    return ([Security.Principal.SecurityIdentifier]'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
}

function Get-WSLocalUsers {
    <#
    .SYNOPSIS
        Lista as contas locais com tipo (administrador/padrao), conta Microsoft e se e a conta em uso.
    #>
    $ErrorActionPreference = 'Continue'
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $admins = @()
    try { $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { [string]$_.SID }) }
    catch { $admins = @(& net.exe localgroup (Get-WSAdminGroupName) 2>$null) }
    foreach ($u in @(Get-LocalUser)) {
        $sid = [string]$u.SID
        $builtin = $sid -match '-(500|501|503|504)$'
        $o = New-Object PSObject
        $o | Add-Member NoteProperty Name $u.Name
        $o | Add-Member NoteProperty FullName $u.FullName
        $o | Add-Member NoteProperty Enabled ([bool]$u.Enabled)
        $o | Add-Member NoteProperty Sid $sid
        $o | Add-Member NoteProperty Admin ([bool]($admins -contains $sid -or $admins -contains $u.Name))
        $o | Add-Member NoteProperty Microsoft ([string]$u.PrincipalSource -eq 'MicrosoftAccount')
        $o | Add-Member NoteProperty Current ($sid -eq $me)
        $o | Add-Member NoteProperty BuiltIn $builtin
        $o | Add-Member NoteProperty LastLogon $(if ($u.LastLogon) { $u.LastLogon.ToString('dd/MM/yyyy HH:mm') } else { $null })
        $prof = Get-CimInstance Win32_UserProfile -Filter "SID='$sid'" -ErrorAction SilentlyContinue
        $o | Add-Member NoteProperty ProfilePath $(if ($prof) { $prof.LocalPath } else { $null })
        $o
    }
}

function Test-WSUserName {
    param([string]$Name)
    if (-not $Name -or $Name.Trim().Length -eq 0) { return "Digite um nome." }
    if ($Name.Length -gt 20) { return "O nome pode ter no máximo 20 caracteres." }
    if ($Name -match '["/\\\[\]:;|=,+*?<>@%]') { return "O nome não pode ter estes símbolos: `" / \ [ ] : ; | = , + * ? < > @ %" }
    if ($Name.Trim('. ') -eq '') { return "Nome inválido." }
    if (Get-LocalUser -Name $Name -ErrorAction SilentlyContinue) { return "Já existe um usuário chamado '$Name'." }
    return $null
}

function Rename-WSLocalUser {
    <#
    .SYNOPSIS
        Renomeia a conta (nome de login) e, se informado, o nome completo exibido.
        A pasta C:\Users\<nome> nao muda (o Windows nao suporta renomear o perfil com seguranca).
    #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$NewName, [string]$FullName)
    $u = Get-LocalUser -Name $Name -ErrorAction Stop
    if ($NewName -ne $Name) {
        $err = Test-WSUserName $NewName
        if ($err) { throw $err }
        Rename-LocalUser -Name $Name -NewName $NewName -ErrorAction Stop
        Write-WSLog "Usuário '$Name' renomeado para '$NewName'." -Level OK
    }
    if ($PSBoundParameters.ContainsKey('FullName')) {
        Set-LocalUser -Name $NewName -FullName $FullName -ErrorAction Stop
        Write-WSLog "Nome exibido de '$NewName': '$FullName'." -Level OK
    }
    return $true
}

function New-WSLocalUser {
    param([Parameter(Mandatory)][string]$Name, [string]$FullName, [string]$Password, [switch]$Admin)
    $err = Test-WSUserName $Name
    if ($err) { throw $err }
    $p = @{ Name = $Name; ErrorAction = 'Stop'; AccountNeverExpires = $true }
    if ($FullName) { $p.FullName = $FullName }
    if ($Password) {
        $p.Password = ConvertTo-SecureString $Password -AsPlainText -Force
        $p.PasswordNeverExpires = $true
    } else { $p.NoPassword = $true }
    try { New-LocalUser @p | Out-Null }
    catch [Microsoft.PowerShell.Commands.InvalidPasswordException] {
        throw "A senha não atende às regras do Windows neste PC (tamanho mínimo, complexidade ou partes do nome do usuário). Use uma senha mais longa, com letras, números e símbolos, sem o nome do usuário."
    }
    if (-not $Password) { Set-LocalUser -Name $Name -PasswordNeverExpires $true -ErrorAction SilentlyContinue }
    $group = if ($Admin) { 'S-1-5-32-544' } else { 'S-1-5-32-545' }
    Add-LocalGroupMember -SID $group -Member $Name -ErrorAction Stop
    Write-WSLog ("Usuário '{0}' criado ({1}{2})." -f $Name, $(if ($Admin) { "administrador" } else { "padrão" }), $(if ($Password) { '' } else { ", sem senha" })) -Level OK
    return $true
}

function Set-WSLocalUserAdmin {
    param([Parameter(Mandatory)][string]$Name, [bool]$Admin)
    if ($Admin) { Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $Name -ErrorAction Stop; Write-WSLog "'$Name' agora é administrador." -Level OK }
    else {
        $others = @(Get-WSLocalUsers | Where-Object { $_.Admin -and $_.Enabled -and $_.Name -ne $Name })
        if (-not $others.Count) { throw "'$Name' é o único administrador ativo. Crie outro administrador antes." }
        Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $Name -ErrorAction Stop
        Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $Name -ErrorAction SilentlyContinue
        Write-WSLog "'$Name' agora é usuário padrão." -Level OK
    }
    return $true
}

function Remove-WSLocalUser {
    <#
    .SYNOPSIS
        Remove a conta. Com -DeleteProfile apaga tambem a pasta C:\Users\<nome> (documentos, area de trabalho).
        Nunca remove a conta em uso nem o ultimo administrador.
    #>
    param([Parameter(Mandatory)][string]$Name, [switch]$DeleteProfile)
    $all = @(Get-WSLocalUsers)
    $u = $all | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if (-not $u) { throw "Usuário '$Name' não encontrado." }
    if ($u.Current) { throw "Não dá para remover a conta que está em uso agora." }
    if ($u.Admin -and -not @($all | Where-Object { $_.Admin -and $_.Enabled -and $_.Name -ne $Name }).Count) { throw "'$Name' é o único administrador ativo." }
    Remove-LocalUser -Name $Name -ErrorAction Stop
    Write-WSLog "Usuário '$Name' removido." -Level OK
    if ($DeleteProfile) {
        $prof = Get-CimInstance Win32_UserProfile -Filter "SID='$($u.Sid)'" -ErrorAction SilentlyContinue
        if ($prof -and -not $prof.Loaded) {
            $prof | Remove-CimInstance -ErrorAction Stop
            Write-WSLog "Pasta do usuário apagada: $($prof.LocalPath)" -Level OK
        } elseif ($prof) { Write-WSLog "A pasta $($prof.LocalPath) está em uso; reinicie e apague depois." -Level WARN }
    }
    return $true
}

# ----------------------------------------------------- Atalho do WINSPEED ----
function Get-WSDesktopShortcutPath {
    return (Join-Path ([Environment]::GetFolderPath('Desktop')) 'WINSPEED.lnk')
}

function New-WSDesktopShortcut {
    <#
    .SYNOPSIS
        Cria o atalho "WINSPEED" na Area de Trabalho. Ele sempre abre a versao mais nova (baixa do GitHub)
        e ja pede para rodar como administrador.
    #>
    $lnk = Get-WSDesktopShortcutPath
    $url = if ($sync.Url) { $sync.Url } else { $WSUrl }
    $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($lnk)
    $s.TargetPath = $ps
    $s.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -Command `"irm '$url' | iex`""
    $s.Description = "WINSPEED - Otimizador do Windows"
    $s.WorkingDirectory = $env:USERPROFILE
    $s.WindowStyle = 7
    $s.IconLocation = "$ps,0"
    $s.Save()
    # Marca "Executar como administrador" (byte 0x15, bit 0x20 do .lnk)
    $bytes = [IO.File]::ReadAllBytes($lnk)
    $bytes[0x15] = $bytes[0x15] -bor 0x20
    [IO.File]::WriteAllBytes($lnk, $bytes)
    Write-WSLog "Atalho criado na Área de Trabalho: $lnk" -Level OK
    return $lnk
}
