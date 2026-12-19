# ============================================================================
#  Paginas: Drivers e ISO personalizada
# ============================================================================

# --------------------------------------------------------------- Drivers ----
function Update-WSDriverProblems {
    $host_ = $sync.UI.DriverProblems
    $host_.Children.Clear()
    [void]$host_.Children.Add((New-WSText -Text "Verificando dispositivos..." -Brush SubTextBrush))
    Start-WSJob -Background -Name "Verificando dispositivos" -ScriptBlock { @(Get-WSProblemDevices) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ })
        $h = $sync.UI.DriverProblems
        $h.Children.Clear()
        if ($list.Count -eq 0) {
            [void]$h.Children.Add((New-WSListRow -Icon 0xE73E -IconBrush SuccessBrush -Title "Nenhum problema encontrado" -Detail "Todos os dispositivos estão funcionando e com driver instalado."))
            $sync.UI.DriverSummary.Text = "Todos os dispositivos estão funcionando"
            return
        }
        $sync.UI.DriverSummary.Text = "$($list.Count) dispositivo(s) com problema"
        foreach ($d in $list) {
            $brush = if ($d.Code -eq 22) { 'SubTextBrush' } elseif ($d.Missing) { 'DangerBrush' } else { 'WarningBrush' }
            $cls = if ($d.Class) { $d.Class } else { "Sem classe" }
            $title = $d.Name
            if ($d.Identity.ReportedName -and $d.Identity.ReportedName -ne $d.Name) { $title = "$($d.Name): $($d.Identity.ReportedName)" }
            $buttons = New-WSStack
            $fix = New-WSButton -Text "Reparar" -Icon 0xE90F -Kind Primary -Tag $d -Margin '0,0,0,6' -ToolTip $d.Advice -OnClick { Start-WSDeviceRepair -Device $this.Tag }
            [void]$buttons.Children.Add($fix)
            $web = New-WSButton -Text "Pesquisar" -Icon 0xE721 -Tag $d -Margin '0' -ToolTip "Pesquisa o aparelho na internet pelo código de identificação" -OnClick {
                $q = [uri]::EscapeDataString("$($this.Tag.Identity.SearchText) driver")
                Start-Process "https://www.bing.com/search?q=$q"
            }
            $web.Padding = '10,5'; $web.FontWeight = 'Normal'
            [void]$buttons.Children.Add($web)
            $ign = New-WSButton -Text "Ignorar" -Icon 0xE7BA -Tag $d -Margin '0,6,0,0' -ToolTip "Remove o aviso deste dispositivo e para de mostrá-lo aqui" -OnClick { Start-WSIgnoreDevice -Device $this.Tag }
            $ign.Padding = '10,5'; $ign.FontWeight = 'Normal'
            [void]$buttons.Children.Add($ign)
            $row = New-WSListRow -Icon 0xE7BA -IconBrush $brush -Title $title -Detail $d.Message -Badge $cls -Right $buttons
            $text = $row.Child.Children[1]
            if ($d.Identity.Summary) { [void]$text.Children.Add((New-WSText -Text ("Identificado: " + $d.Identity.Summary) -Size 11.5 -Wrap -Margin '0,4,0,0')) }
            [void]$text.Children.Add((New-WSText -Text ("Solução: " + $d.Advice) -Size 11.5 -Brush AccentBrush -Wrap -Margin '0,4,0,0'))
            $row.ToolTip = $d.DeviceId
            [void]$h.Children.Add($row)
        }
    } | Out-Null
}

function Start-WSIgnoreDevice {
    param($Device)
    $extra = if ($Device.SoftwareComponent) { "`n`nEste item não é uma peça do PC: é um componente de software que o Windows Update tenta instalar. Se o PC não for compatível, ele fica com código 28 sem causar nenhum problema." } else { '' }
    if (-not (Confirm-WSAction -Message "Ignorar $($Device.Name)?`n`nO WINSPEED remove o dispositivo do Gerenciador de Dispositivos e para de avisar sobre ele. Se o Windows o recriar, ele continua oculto aqui. Dá para desfazer em Drivers > Mostrar ignorados.$extra" -Title "Ignorar dispositivo")) { return }
    Start-WSJob -Name "Ignorando $($Device.Name)" -Arguments @{ Id = $Device.DeviceId; Name = $Device.Name } -ScriptBlock { param($Id, $Name) Add-WSIgnoredDevice -InstanceId $Id -Name $Name } -OnComplete { Update-WSDriverProblems } | Out-Null
}

function Start-WSDeviceRepair {
    param($Device)
    $msg = "O WINSPEED vai tentar consertar:`n$($Device.Name)`n`n$($Device.Advice)`n`nO aparelho pode desconectar por alguns segundos. Continuar?"
    if (-not (Confirm-WSAction -Message $msg -Title "Reparar dispositivo")) { return }
    Start-WSJob -Name "Reparando $($Device.Name)" -Arguments @{ Id = $Device.DeviceId; Hw = [string[]]$Device.HardwareIds; Name = $Device.Name } -ScriptBlock {
        param($Id, $Hw, $Name) Repair-WSDevice -InstanceId $Id -HardwareIds $Hw -Name $Name
    } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Fixed'] })[-1]
        if ($r) {
            $head = if ($r.Fixed) { "Pronto! O dispositivo voltou a funcionar." } else { "Não consegui resolver sozinho." }
            Show-WSMessage -Message ($head + "`n`n" + (($r.Steps | ForEach-Object { "- $_" }) -join "`n")) -Title "Reparar dispositivo" | Out-Null
        }
        Update-WSDriverProblems
        Update-WSInstalledDrivers
    } | Out-Null
}

function Start-WSVendorDriverUpdate {
    param($Driver)
    Start-WSJob -Name "Atualizando $($Driver.Name) pelo fabricante" -Arguments @{ Driver = $Driver } -ScriptBlock {
        param($Driver) Update-WSDriverFromVendor -Driver $Driver
    } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Status'] })[-1]
        if (-not $r) { return }
        $d = $sync.DriverFocus
        switch ($r.Status) {
            'updated' { Show-WSMessage -Message "$($r.Name) atualizado para a versão $($r.Version) ($($r.Source)).`n`nSe o Windows pedir, reinicie o computador." -Title "Atualizar driver" | Out-Null }
            'current' { Show-WSMessage -Message "$($r.Name) já está na versão mais nova publicada pelo fabricante ($($r.Source)).`n`nA data antiga do driver é normal quando o fabricante não lança versões novas." -Title "Atualizar driver" | Out-Null }
            'kept' { Show-WSMessage -Message "Baixei a versão $($r.Version) de $($r.Name), mas o Windows manteve a atual porque ela é a mais adequada para este aparelho." -Title "Atualizar driver" | Out-Null }
            default {
                $msg = "Não encontrei versão nova de $($r.Name) nas fontes automáticas.`n`nQuer procurar também no Windows Update?"
                if ((Show-WSMessage -Message $msg -Title "Atualizar driver" -Buttons YesNo -Icon Question) -eq 'Yes') { Start-WSDriverSearch -Focus $d }
            }
        }
        Update-WSInstalledDrivers
    } | Out-Null
}

function Update-WSInstalledDrivers {
    $h = $sync.UI.DriverList
    $h.Children.Clear()
    [void]$h.Children.Add((New-WSText -Text "Lendo drivers instalados..." -Brush SubTextBrush))
    Start-WSJob -Background -Name "Lendo drivers instalados" -ScriptBlock { @(Get-WSInstalledDrivers) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ })
        $h = $sync.UI.DriverList
        $h.Children.Clear()
        $old = @($list | Where-Object { $_.Years -ge 4 }).Count
        $sync.UI.DriverListInfo.Text = "$($list.Count) drivers de fabricantes instalados" + $(if ($old) { ", $old com mais de 4 anos" } else { "" }) + "."
        $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 380
        foreach ($d in $list) {
            $badge = $null; $bb = 'SubTextBrush'
            if ($d.Years -ge 4) { $badge = "Antigo"; $bb = 'WarningBrush' }
            $detail = "$($d.Provider)  |  versão $($d.Version)" + $(if ($d.Date) { "  |  $($d.Date)" } else { "" })
            $upd = New-WSButton -Text "Atualizar" -Icon 0xE895 -Tag $d -Margin '0' -ToolTip "Baixa e instala a versão mais nova direto do fabricante (NVIDIA ou Catálogo do Microsoft Update)" -OnClick { Update-WSSingleDriver -Driver $this.Tag }
            $upd.Padding = '10,5'; $upd.FontWeight = 'Normal'
            if ($d.Years -ge 4) { $upd.Style = $sync.Form.FindResource('PrimaryButton') }
            $row = New-WSListRow -Icon 0xE772 -IconBrush AccentBrush -Title $d.Name -Detail $detail -Badge $badge -BadgeBrush $bb -Right $upd -Margin '0,0,10,8'
            $row.ToolTip = "$($d.Class)  -  $($d.Inf)"
            [void]$grid.Children.Add($row)
        }
        [void]$h.Children.Add($grid)
    } | Out-Null
}

function Get-WSDriverVendorUrl {
    param([string]$Provider, [string]$Name)
    $q = [uri]::EscapeDataString("$Name driver download")
    switch -Regex ("$Provider $Name") {
        'NVIDIA' { return 'https://www.nvidia.com/pt-br/drivers/' }
        'AMD|Advanced Micro|Radeon' { return 'https://www.amd.com/pt/support/download/drivers.html' }
        'Intel' { return 'https://www.intel.com.br/content/www/br/pt/support/detect.html' }
        'Realtek' { return 'https://www.realtek.com/Download/Index' }
        'Qualcomm|Atheros' { return 'https://www.qualcomm.com/support' }
        'MediaTek' { return 'https://www.mediatek.com/products/connectivity-and-networking' }
        'Broadcom' { return 'https://www.broadcom.com/support/download-search' }
        default { return "https://www.bing.com/search?q=$q" }
    }
}

function Update-WSSingleDriver {
    <#
    .SYNOPSIS
        Procura no Windows Update uma versao nova para um driver especifico; se nao houver, oferece o site do fabricante.
    #>
    param($Driver)
    $sync.DriverFocus = $Driver
    Start-WSVendorDriverUpdate -Driver $Driver
}

function Start-WSDriverSearch {
    param($Focus)
    $sync.DriverFocus = $Focus
    $h = $sync.UI.DriverUpdates
    $h.Children.Clear()
    [void]$h.Children.Add((New-WSListRow -Icon 0xE895 -Title "Procurando no Windows Update..." -Detail "Isso costuma levar de 1 a 3 minutos."))
    $sync.UI.DriverInstallButton.Visibility = 'Collapsed'
    Start-WSJob -Name "Procurando drivers no Windows Update" -ScriptBlock { @(Find-WSDriverUpdates) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ })
        $h = $sync.UI.DriverUpdates
        $h.Children.Clear()
        $sync.Controls['drivers'] = @{}
        $focus = $sync.DriverFocus
        $matched = @()
        if ($focus) {
            $n = $focus.Name
            $matched = @($list | Where-Object { $_.Model -eq $n -or ($_.Title -and $_.Title.IndexOf($n, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or ($_.Model -and $n.IndexOf($_.Model, [StringComparison]::OrdinalIgnoreCase) -ge 0) })
            if ($matched.Count -eq 0) {
                $url = Get-WSDriverVendorUrl -Provider $focus.Provider -Name $n
                $msg = "O Windows Update não tem versão mais nova para:`n$n (versão $($focus.Version))`n`nQuer abrir o site do fabricante para baixar o driver mais recente?"
                if ((Show-WSMessage -Message $msg -Title "Atualizar driver" -Buttons YesNo -Icon Question) -eq 'Yes') { Start-Process $url }
            }
        }
        if ($list.Count -eq 0) {
            [void]$h.Children.Add((New-WSListRow -Icon 0xE73E -IconBrush SuccessBrush -Title "Nenhuma atualização de driver disponível" -Detail "O Windows Update não tem drivers mais novos para este computador. Para placas de vídeo, use também a ferramenta do fabricante abaixo."))
            return
        }
        foreach ($u in $list) {
            $desc = @($u.Manufacturer, $u.Class, $u.Date, $(if ($u.SizeMB) { "$($u.SizeMB) MB" })) | Where-Object { $_ }
            $row = New-WSCheckRow -Group drivers -Key $u.Id -Title $u.Title -Description ($desc -join '  |  ') -Margin '0,0,0,8'
            $sync.Controls['drivers'][$u.Id].IsChecked = ((-not $focus) -or ($matched -contains $u))
            [void]$h.Children.Add($row)
        }
        $sync.UI.DriverInstallButton.Visibility = 'Visible'
        if ($matched.Count) {
            $sync.UI.DriverUpdates.BringIntoView()
            Show-WSMessage -Message "Encontrei versão nova para $($focus.Name). Ela já está marcada: clique em Instalar drivers selecionados." -Title "Atualizar driver" | Out-Null
        }
    } | Out-Null
}

function Start-WSUpdateAllDrivers {
    $msg = "O WINSPEED vai atualizar todos os drivers deste computador:`n`n- pelo Windows Update;`n- direto do fabricante: NVIDIA pelo site oficial e os demais pelo Catálogo do Microsoft Update (onde Intel, Realtek, AMD e outros publicam os drivers).`n`nUm ponto de restauração é criado antes. Pode levar vários minutos e pedir para reiniciar. Continuar?"
    if (-not (Confirm-WSAction -Message $msg -Title "Atualizar todos os drivers")) { return }
    Start-WSJob -Name "Atualizando todos os drivers" -ScriptBlock {
        New-WSRestorePoint -Description 'WINSPEED - antes de atualizar drivers'
        $list = @(Find-WSDriverUpdates)
        $wu = if ($list.Count -eq 0) { [pscustomobject]@{ Installed = 0; Total = 0; Reboot = $false } } else { Install-WSDriverUpdates -Ids ([string[]]@($list | ForEach-Object Id)) }
        $vendor = @(Update-WSAllVendorDrivers)
        $o = New-Object PSObject
        $o | Add-Member -NotePropertyName AllDrivers -NotePropertyValue $true
        $o | Add-Member -NotePropertyName WU -NotePropertyValue $wu
        $o | Add-Member -NotePropertyName Vendor -NotePropertyValue $vendor
        $o
    } -OnComplete {
        $all = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['AllDrivers'] })[-1]
        if (-not $all) { return }
        $r = $all.WU
        $upd = @($all.Vendor | Where-Object { $_.Status -eq 'updated' })
        $fail = @($all.Vendor | Where-Object { $_.Status -eq 'failed' })
        $msg = "Windows Update: " + $(if ($r.Total -eq 0) { "nenhum driver novo." } else { "$($r.Installed) de $($r.Total) driver(s) instalados." })
        $msg += "`nDireto do fabricante: " + $(if ($upd.Count) { "$($upd.Count) atualizado(s):`n" + (($upd | ForEach-Object { "  - $($_.Name) -> $($_.Version)" }) -join "`n") } else { "todos já estão na versão mais nova publicada." })
        if ($fail.Count) { $msg += "`n`nNão consegui atualizar: " + (($fail | ForEach-Object Name) -join ', ') + ". Veja o registro para detalhes." }
        if ($r.Reboot -or $upd.Count) { $msg += "`n`nReinicie o computador para concluir (botão Reiniciar, no canto inferior direito)." }
        Show-WSMessage -Message $msg -Title "Atualizar todos os drivers" | Out-Null
        Update-WSDriverProblems
        Update-WSInstalledDrivers
    } | Out-Null
}

function Build-WSDriversPage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar todos" -Icon 0xE896 -Kind Primary -ToolTip "Procura e instala de uma vez todos os drivers novos do Windows Update" -OnClick { Start-WSUpdateAllDrivers }))
    [void]$actions.Children.Add((New-WSButton -Text "Procurar atualizações" -Icon 0xE895 -OnClick { Start-WSDriverSearch -Focus $null }))
    [void]$actions.Children.Add((New-WSButton -Text "Verificar de novo" -Icon 0xE72C -ToolTip "Procura alterações de hardware e atualiza as listas" -OnClick {
                Start-WSJob -Background -Name "Verificando hardware" -ScriptBlock { Update-WSDeviceScan } -OnComplete {
                    Update-WSDriverProblems
                    Update-WSInstalledDrivers
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Fazer backup" -Icon 0xE78C -ToolTip "Salva uma cópia dos drivers para reinstalar depois de formatar" -OnClick {
                $start = [Environment]::GetFolderPath('MyDocuments')
                $folder = Select-WSFolder -Description "Escolha onde salvar o backup dos drivers (uma subpasta será criada)" -Start $start
                if (-not $folder) { return }
                $dest = Join-Path $folder ("Drivers_{0}_{1}" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd'))
                Start-WSJob -Name "Fazendo backup dos drivers" -Arguments @{ Destination = $dest } -ScriptBlock { param($Destination) Backup-WSDrivers -Destination $Destination } -OnComplete {
                    $r = @($args[0])[-1]
                    if ($r -and $r.Count) {
                        Show-WSMessage -Message "$($r.Count) drivers salvos em:`n$($r.Path)`n`nDepois de formatar, use Restaurar backup e escolha essa pasta." -Title "Backup dos drivers" | Out-Null
                    }
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Backup completo" -Icon 0xE78C -ToolTip "Drivers + dados da BIOS + chave do Windows + inicialização" -OnClick { Start-WSFullBackup }))
    [void]$actions.Children.Add((New-WSButton -Text "Restaurar backup" -Icon 0xE777 -OnClick {
                $folder = Select-WSFolder -Description "Escolha a pasta do backup dos drivers" -Start ([Environment]::GetFolderPath('MyDocuments'))
                if (-not $folder) { return }
                if (-not (Confirm-WSAction -Message "Instalar todos os drivers encontrados em:`n$folder ?" -Title "Restaurar drivers")) { return }
                Start-WSJob -Name "Restaurando drivers" -Arguments @{ Path = $folder } -ScriptBlock { param($Path) Restore-WSDrivers -Path $Path } -OnComplete {
                    Update-WSDriverProblems
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Gerenciador de Dispositivos" -Icon 0xE7F8 -OnClick { Start-Process devmgmt.msc }))
    [void]$actions.Children.Add((New-WSButton -Text "Mostrar ignorados" -Icon 0xE7B3 -ToolTip "Volta a mostrar os dispositivos que você mandou ignorar" -OnClick {
                $n = @(Get-WSIgnoredDevices).Count
                if ($n -eq 0) { Show-WSMessage -Message "Nenhum dispositivo ignorado." -Title "Dispositivos ignorados" | Out-Null; return }
                if (Confirm-WSAction -Message "$n dispositivo(s) ignorado(s). Voltar a mostrar todos?" -Title "Dispositivos ignorados") { Clear-WSIgnoredDevices; Update-WSDriverProblems }
            }))
    [void]$Page.Toolbar.Children.Add($actions)
    $sync.UI.DriverSummary = New-WSText -Text "" -Size 14 -Weight SemiBold -Brush AccentBrush -Margin '0,4,0,0'
    [void]$Page.Toolbar.Children.Add($sync.UI.DriverSummary)

    $body = $Page.Body
    [void]$body.Children.Add((New-WSSectionHeader -Title "Dispositivos com problema" -Subtitle "Itens que aparecem com alerta no Gerenciador de Dispositivos." -Icon 0xE7BA))
    $sync.UI.DriverProblems = New-WSStack
    [void]$body.Children.Add($sync.UI.DriverProblems)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Atualizações de drivers" -Subtitle "Drivers mais novos publicados pelos fabricantes no Windows Update (os mesmos de Configurações > Windows Update > Atualizações opcionais)." -Icon 0xE895))
    $sync.UI.DriverUpdates = New-WSStack
    [void]$sync.UI.DriverUpdates.Children.Add((New-WSListRow -Icon 0xE895 -IconBrush SubTextBrush -Title "Ainda não verificado" -Detail "Clique em Procurar atualizações para ver se há drivers novos."))
    [void]$body.Children.Add($sync.UI.DriverUpdates)
    $sync.UI.DriverInstallButton = New-WSButton -Text "Instalar drivers selecionados" -Icon 0xE896 -Kind Primary -Margin '0,4,0,8' -OnClick {
        $ids = @($sync.Controls['drivers'].Keys | Where-Object { $sync.Controls['drivers'][$_].IsChecked })
        if ($ids.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um driver." | Out-Null; return }
        Start-WSJob -Name "Instalando drivers" -Arguments @{ Ids = [string[]]$ids } -ScriptBlock { param($Ids) Install-WSDriverUpdates -Ids $Ids } -OnComplete {
            $r = @($args[0])[-1]
            if ($r) {
                $msg = "$($r.Installed) de $($r.Total) driver(s) instalados."
                if ($r.Reboot) { $msg += "`n`nReinicie o computador para concluir (botão Reiniciar, no canto inferior direito)." }
                Show-WSMessage -Message $msg -Title "Drivers" | Out-Null
            }
            Start-WSDriverSearch -Focus $null
            Update-WSDriverProblems
        } | Out-Null
    }
    $sync.UI.DriverInstallButton.HorizontalAlignment = 'Left'
    $sync.UI.DriverInstallButton.Visibility = 'Collapsed'
    [void]$body.Children.Add($sync.UI.DriverInstallButton)

    [void]$body.Children.Add((New-WSSectionHeader -Title "BIOS / UEFI" -Subtitle "Versão da BIOS da placa-mãe, procura de atualização e backup completo (drivers + dados da BIOS) para reinstalar depois de formatar." -Icon 0xE977))
    $bc = New-WSCard
    $bs = New-WSStack
    $sync.UI.BiosText = New-WSText -Text "Lendo a BIOS..." -Size 13 -Weight SemiBold -Wrap
    [void]$bs.Children.Add($sync.UI.BiosText)
    $sync.UI.BiosNote = New-WSText -Text "" -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,10'
    [void]$bs.Children.Add($sync.UI.BiosNote)
    $br = New-WSWrap
    [void]$br.Children.Add((New-WSButton -Text "Procurar atualização da BIOS" -Icon 0xE895 -Kind Primary -OnClick { Start-WSBiosCheck }))
    [void]$br.Children.Add((New-WSButton -Text "Site do fabricante" -Icon 0xE774 -OnClick {
                if ($sync.BiosSupportUrl) { Start-Process $sync.BiosSupportUrl } else { Start-WSBiosCheck }
            }))
    [void]$br.Children.Add((New-WSButton -Text "Backup completo (drivers + BIOS)" -Icon 0xE78C -ToolTip "Todos os drivers, dados da BIOS e da placa, chave do Windows gravada na placa, configuração de inicialização e lista de dispositivos" -OnClick { Start-WSFullBackup }))
    [void]$bs.Children.Add($br)
    $bc.Child = $bs
    [void]$body.Children.Add($bc)
    Update-WSBiosInfo

    [void]$body.Children.Add((New-WSSectionHeader -Title "Ferramentas dos fabricantes" -Subtitle "Para placa de vídeo, o driver do fabricante costuma ser mais novo que o do Windows Update." -Icon 0xE7F4))
    $wrap = New-WSWrap
    foreach ($t in @(
            @{ T = "NVIDIA App"; D = "Drivers GeForce e RTX (site oficial)"; U = 'https://www.nvidia.com/pt-br/software/nvidia-app/' },
            @{ T = "AMD Software: Adrenalin"; D = "Drivers Radeon e Ryzen (site oficial)"; U = 'https://www.amd.com/pt/support/download/drivers.html' },
            @{ T = "Intel Driver & Support Assistant"; D = "Mantém drivers Intel (vídeo, Wi-Fi, chipset) em dia"; K = 'inteldsa' },
            @{ T = "Snappy Driver Installer"; D = "Pacote de drivers offline, útil sem internet"; K = 'sdio' },
            @{ T = "Display Driver Uninstaller"; D = "Remove completamente o driver de vídeo antes de reinstalar"; K = 'ddu' })) {
        [void]$wrap.Children.Add((New-WSActionTile -Title $t.T -Description $t.D -Icon 0xE7F4 -Tag $t -Width 300 -OnClick {
                    $t = $this.Tag
                    if ($t.U) { Start-Process $t.U; return }
                    if ($t.K) {
                        Start-WSJob -Name "Instalando $($t.T)" -Arguments @{ Key = $t.K } -ScriptBlock { param($Key) Invoke-WSApps -Keys @($Key) -Action install } | Out-Null
                        return
                    }
                    Start-WSJob -Name "Instalando $($t.T)" -Arguments @{ Id = $t.A } -ScriptBlock { param($Id) Invoke-WSWingetPackage -Id $Id -Action install } | Out-Null
                }))
    }
    [void]$body.Children.Add($wrap)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Drivers instalados" -Subtitle "Drivers de fabricantes neste computador. Clique em Atualizar para procurar uma versão nova no Windows Update ou no site do fabricante." -Icon 0xE772))
    $sync.UI.DriverListInfo = New-WSText -Text "" -Size 12 -Brush SubTextBrush -Margin '0,0,0,8'
    [void]$body.Children.Add($sync.UI.DriverListInfo)
    $sync.UI.DriverList = New-WSStack
    [void]$body.Children.Add($sync.UI.DriverList)

    Update-WSDriverProblems
    Update-WSInstalledDrivers
}

# ----------------------------------------------------- ISO personalizada ----
function New-WSStepCard {
    param([int]$Number, [string]$Title, [string]$Subtitle)
    $card = New-WSCard -Padding '22,18' -Margin '0,0,0,14'
    $s = New-WSStack
    $head = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$head.ColumnDefinitions.Add($c0); [void]$head.ColumnDefinitions.Add($c1)
    $circle = New-Object System.Windows.Controls.Border
    $circle.Width = 30; $circle.Height = 30; $circle.CornerRadius = 15; $circle.VerticalAlignment = 'Top'
    $circle.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'AccentSoftBrush')
    $num = New-WSText -Text ([string]$Number) -Weight Bold -Brush AccentBrush
    $num.HorizontalAlignment = 'Center'
    $circle.Child = $num
    [void]$head.Children.Add($circle)
    $t = New-WSStack -Margin '14,2,0,0'
    [void]$t.Children.Add((New-WSText -Text $Title -Size 16 -Weight SemiBold -Wrap))
    if ($Subtitle) { [void]$t.Children.Add((New-WSText -Text $Subtitle -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0')) }
    [System.Windows.Controls.Grid]::SetColumn($t, 1)
    [void]$head.Children.Add($t)
    [void]$s.Children.Add($head)
    $content = New-WSStack -Margin '44,14,0,0'
    [void]$s.Children.Add($content)
    $card.Child = $s
    return [pscustomobject]@{ Card = $card; Content = $content }
}

function Get-WSIsoOptions {
    $c = $sync.Controls['iso']
    $opt = @{}
    foreach ($k in $c.Keys) { $opt[$k] = [bool]$c[$k].IsChecked }
    $opt.UserName = $sync.UI.IsoUser.Text.Trim()
    $opt.Password = $sync.UI.IsoPassword.Password
    $boxes = $sync.Controls['isoappx']
    $opt.AppxList = @($boxes.Keys | Where-Object { $boxes[$_].IsChecked } | ForEach-Object { $sync.configs.appx.items.$_.packageId } | Where-Object { $_ })
    if ($opt.AppxList.Count -eq 0) { $opt.RemoveBloat = $false }
    $info = $sync.IsoInfo
    $ed = $info.Editions[$sync.UI.IsoEdition.SelectedIndex]
    $opt.IsoPath = $info.IsoPath
    $opt.Drive = $info.Drive
    $opt.Wim = $info.Wim
    $opt.Index = $ed.Index
    $opt.Arch = $ed.Arch
    $opt.WorkDir = $sync.UI.IsoWorkDir.Text.Trim()
    if ($opt.MySelection) { $opt.SelectionJson = Get-WSIsoSelectionJson }
    return $opt
}

function Update-WSIsoSelectionInfo {
    if (-not $sync.UI.IsoSelInfo -or -not $sync.Controls['isotweaks']) { return }
    $c = { param($g) @($sync.Controls[$g].Values | Where-Object { $_.IsChecked }).Count }
    $tg = if ($sync.UI.IsoTogglesOn.IsChecked) { "$($sync.Controls['isotoggles'].Count) personalizações" } else { "sem personalizações" }
    $src = if ($sync.IsoProfileName) { "Perfil: $($sync.IsoProfileName). " } else { '' }
    $sync.UI.IsoSelInfo.Text = $src + ("No primeiro login: {0} ajustes, {1}, {2} apps para instalar, {3} apps removidos." -f (& $c 'isotweaks'), $tg, (& $c 'isoapps'), (& $c 'isoappx'))
}

function New-WSIsoGroup {
    <#
    .SYNOPSIS
        Secao recolhivel da ISO com caixas compactas (so o nome) para um grupo.
    #>
    param([string]$Title, [string]$Group, $Items, [int]$Columns = 3)
    $wrap = New-WSStack -Margin '0,6,0,6'
    $head = New-WSButton -Text $Title -Icon 0xE70D -Margin '0,0,0,6'
    $head.HorizontalAlignment = 'Left'
    $grid = New-WSUniformGrid -Columns $Columns -MinItemWidth 230
    $grid.Visibility = 'Collapsed'
    $head.Tag = $grid
    $head.Add_Click({ $this.Tag.Visibility = if ($this.Tag.Visibility -eq 'Visible') { 'Collapsed' } else { 'Visible' } })
    $sync.Controls[$Group] = @{}
    foreach ($it in $Items) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = $it.Name
        $cb.Tag = $it.Key
        $cb.Margin = '0,3,10,3'
        $cb.ToolTip = $it.Tip
        $cb.Add_Click({ Update-WSIsoSelectionInfo })
        $cb.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
        $sync.Controls[$Group][$it.Key] = $cb
        [void]$grid.Children.Add($cb)
    }
    [void]$wrap.Children.Add($head)
    [void]$wrap.Children.Add($grid)
    return $wrap
}

function New-WSIsoFirstLogonPanel {
    $card = New-WSCard -Padding '16,14' -Margin '0,2,10,12'
    $st = New-WSStack
    $h = New-WSWrap
    [void]$h.Children.Add((New-WSText -Text "Primeiro login: ajustes, personalizações e apps" -Size 14 -Weight SemiBold -Margin '0,4,16,8'))
    $imp = New-WSButton -Text "Importar meu perfil" -Icon 0xE8E5 -Kind Primary -Margin '0,0,8,8' -OnClick { Select-WSIsoProfile }
    [void]$h.Children.Add($imp)
    $cur = New-WSButton -Text "Usar minha seleção atual" -Icon 0xE73A -Margin '0,0,8,8' -OnClick { $sync.IsoProfileName = $null; Import-WSIsoSelection -Data (Get-WSMergedSelection) }
    $cur.Padding = '12,6'; $cur.FontWeight = 'Normal'
    [void]$h.Children.Add($cur)
    [void]$st.Children.Add($h)
    $sync.UI.IsoSelInfo = New-WSText -Text "" -Size 12 -Brush AccentBrush -Wrap -Margin '0,0,0,6'
    [void]$st.Children.Add($sync.UI.IsoSelInfo)
    [void]$st.Children.Add((New-WSText -Text "Aplicado no primeiro login do Windows instalado pela ISO. Os apps precisam de internet. Clique em cada grupo para ver e mudar." -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,0,0,6'))
    $tw = @(Get-WSItems $sync.configs.tweaks | Where-Object { $_.Key -ne 'TweakRestorePoint' } | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Name = $_.Value.name; Tip = $_.Value.description } })
    [void]$st.Children.Add((New-WSIsoGroup -Title "Ajustes" -Group isotweaks -Items $tw))
    $sync.UI.IsoTogglesOn = New-Object System.Windows.Controls.CheckBox
    $sync.UI.IsoTogglesOn.Content = "Aplicar as personalizações abaixo (marcado = ligado, desmarcado = desligado)"
    $sync.UI.IsoTogglesOn.Margin = '0,6,0,0'
    $sync.UI.IsoTogglesOn.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
    $sync.UI.IsoTogglesOn.Add_Click({ Update-WSIsoSelectionInfo })
    [void]$st.Children.Add($sync.UI.IsoTogglesOn)
    $tg = @(Get-WSItems $sync.configs.toggles | Where-Object { $_.Value.type -ne 'combo' } | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Name = $_.Value.name; Tip = $_.Value.description } })
    [void]$st.Children.Add((New-WSIsoGroup -Title "Personalizações" -Group isotoggles -Items $tg))
    $ap = @(Get-WSItems $sync.configs.apps | Sort-Object { $_.Value.name } | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Name = $_.Value.name; Tip = $_.Value.description } })
    [void]$st.Children.Add((New-WSIsoGroup -Title "Apps para instalar" -Group isoapps -Items $ap -Columns 4))
    $card.Child = $st
    $card.Visibility = if ($sync.Controls['iso']['MySelection'].IsChecked) { 'Visible' } else { 'Collapsed' }
    $sync.UI.IsoFirstPanel = $card
    return $card
}

function Import-WSIsoSelection {
    <#
    .SYNOPSIS
        Preenche bloatware, ajustes, personalizacoes e apps da ISO a partir de um perfil/selecao.
    #>
    param($Data, [switch]$Quiet)
    if (-not $Data -or -not $sync.Controls['isotweaks']) { return }
    $get = { param($n) if ($Data -is [System.Collections.IDictionary]) { $Data[$n] } else { $Data.$n } }
    $tw = @(& $get 'tweaks' | Where-Object { $_ }); $ap = @(& $get 'apps' | Where-Object { $_ }); $ax = @(& $get 'appx' | Where-Object { $_ }); $tg = & $get 'toggles'
    foreach ($k in $sync.Controls['isotweaks'].Keys) { $sync.Controls['isotweaks'][$k].IsChecked = ($tw -contains $k) }
    foreach ($k in $sync.Controls['isoapps'].Keys) { $sync.Controls['isoapps'][$k].IsChecked = ($ap -contains $k) }
    if ($ax.Count) {
        foreach ($k in $sync.Controls['isoappx'].Keys) { $sync.Controls['isoappx'][$k].IsChecked = ($ax -contains $k) }
        $sync.Controls['iso']['RemoveBloat'].IsChecked = $true
        $sync.UI.IsoAppxPanel.Visibility = 'Visible'
        Update-WSIsoAppxCount
    }
    $sync.IsoCombos = @{}
    $has = $false
    if ($tg) {
        $props = if ($tg -is [System.Collections.IDictionary]) { $tg.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Value = $_.Value } } } else { $tg.PSObject.Properties }
        foreach ($p in $props) {
            $has = $true
            if ($sync.Controls['isotoggles'].ContainsKey($p.Name)) { $sync.Controls['isotoggles'][$p.Name].IsChecked = [bool]$p.Value }
            elseif ($p.Value -is [string]) { $sync.IsoCombos[$p.Name] = $p.Value }
        }
    }
    $sync.UI.IsoTogglesOn.IsChecked = $has
    $sync.IsoFeatures = @(& $get 'features' | Where-Object { $_ })
    $sync.IsoTheme = & $get 'tema'
    if (-not $Quiet) {
        $sync.Controls['iso']['MySelection'].IsChecked = $true
        $sync.UI.IsoFirstPanel.Visibility = 'Visible'
    }
    Update-WSIsoSelectionInfo
}

function Select-WSIsoProfile {
    $profiles = @(Get-WSProfiles)
    $items = @($profiles | ForEach-Object { "$($_.Name)  ($($_.Saved), $($_.Counts))" }) + @("Outro arquivo...")
    $pick = Select-WSListItem -Title "Importar meu perfil" -Message "Escolha o perfil que vai preencher a ISO (bloatware, ajustes, personalizações e apps). Perfis são criados em Configurações > Escanear o PC e perfis." -Items $items
    if ($null -eq $pick) { return }
    $path = if ($pick -lt $profiles.Count) { $profiles[$pick].Path } else { Select-WSOpenFile -Filter "Perfil do WINSPEED (*.json)|*.json" -Title "Importar perfil" }
    if ($path) { Import-WSIsoProfile -Path $path }
}

function Import-WSIsoProfile {
    param([Parameter(Mandatory)][string]$Path)
    $d = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $sync.IsoProfileName = if ($d.perfil) { [string]$d.perfil } else { [IO.Path]::GetFileNameWithoutExtension($Path) }
    Import-WSIsoSelection -Data $d
    Write-WSLog "Perfil '$($sync.IsoProfileName)' carregado na ISO personalizada." -Level OK
}

function Get-WSIsoSelectionJson {
    $pick = { param($g) @($sync.Controls[$g].Keys | Where-Object { $sync.Controls[$g][$_].IsChecked } | Sort-Object) }
    $sel = [ordered]@{
        tweaks         = & $pick 'isotweaks'
        apps           = & $pick 'isoapps'
        appx           = & $pick 'isoappx'
        features       = @($sync.IsoFeatures | Where-Object { $_ })
        packageManager = 'winget'
    }
    if ($sync.UI.IsoTogglesOn.IsChecked) {
        $t = [ordered]@{}
        foreach ($k in ($sync.Controls['isotoggles'].Keys | Sort-Object)) { $t[$k] = [bool]$sync.Controls['isotoggles'][$k].IsChecked }
        foreach ($k in @($sync.IsoCombos.Keys)) { $t[$k] = $sync.IsoCombos[$k] }
        $sel.toggles = $t
    }
    if ($sync.IsoTheme) { $sel.tema = $sync.IsoTheme }
    if ($sync.IsoProfileName) { $sel.perfil = $sync.IsoProfileName }
    return ($sel | ConvertTo-Json -Depth 5)
}

function Test-WSIsoReady {
    if (-not $sync.IsoInfo) { Show-WSMessage -Message "Escolha primeiro o arquivo ISO do Windows (etapa 1)." -Title "ISO personalizada" -Icon Warning | Out-Null; return $false }
    if ($sync.Controls['iso']['LocalAccount'].IsChecked) {
        $u = $sync.UI.IsoUser.Text.Trim()
        if ($u -and ($u -match '["/\\\[\]:;|=,+*?<>@%]' -or $u.Length -gt 20)) {
            Show-WSMessage -Message "O nome de usuário não pode ter mais de 20 caracteres nem usar estes símbolos: `" / \ [ ] : ; | = , + * ? < > @ %" -Title "Nome de usuário" -Icon Warning | Out-Null
            return $false
        }
    }
    if (-not $sync.UI.IsoWorkDir.Text.Trim()) { Show-WSMessage -Message "Informe a pasta de trabalho." -Icon Warning | Out-Null; return $false }
    return $true
}

function Update-WSIsoUsbList {
    $sync.UI.IsoUsb.Items.Clear()
    [void]$sync.UI.IsoUsb.Items.Add("Procurando pendrives...")
    $sync.UI.IsoUsb.SelectedIndex = 0
    Start-WSJob -Background -Name "Procurando pendrives" -ScriptBlock { @(Get-WSIsoUsbDisks) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ })
        $sync.IsoUsbDisks = $list
        $sync.UI.IsoUsb.Items.Clear()
        if ($list.Count -eq 0) { [void]$sync.UI.IsoUsb.Items.Add("Nenhum pendrive de 8 GB ou mais encontrado") }
        foreach ($d in $list) { [void]$sync.UI.IsoUsb.Items.Add(("Disco {0}: {1} ({2} GB)" -f $d.Number, $d.Name, $d.SizeGB)) }
        $sync.UI.IsoUsb.SelectedIndex = 0
    } | Out-Null
}

function Update-WSIsoAppxCount {
    $boxes = $sync.Controls['isoappx']
    $n = @($boxes.Values | Where-Object { $_.IsChecked }).Count
    $sync.UI.IsoAppxTitle.Text = "Apps que serão removidos ($n de $($boxes.Count))"
}

function Start-WSIsoBuild {
    param([ValidateSet('Iso', 'Usb')][string]$Target)
    if (-not (Test-WSIsoReady)) { return }
    $opt = Get-WSIsoOptions
    $args_ = @{ Options = $opt; Output = $null; Disk = -1; Reuse = $null; Scheme = (Get-WSIsoUsbScheme) }
    if ($Target -eq 'Iso') {
        $name = "Windows_WINSPEED_{0}.iso" -f (Get-Date -Format 'yyyy-MM-dd')
        $out = Select-WSSaveFile -Filter "Imagem ISO (*.iso)|*.iso" -Title "Salvar a ISO personalizada" -FileName $name -Folder ([Environment]::GetFolderPath('Desktop'))
        if (-not $out) { return }
        $args_.Output = $out
    } else {
        $idx = $sync.UI.IsoUsb.SelectedIndex
        if (-not $sync.IsoUsbDisks -or $idx -lt 0 -or $idx -ge @($sync.IsoUsbDisks).Count) {
            Show-WSMessage -Message "Conecte um pendrive de pelo menos 8 GB e clique em Atualizar." -Title "Pendrive" -Icon Warning | Out-Null; return
        }
        $disk = @($sync.IsoUsbDisks)[$idx]
        $msg = "TODOS os arquivos do pendrive serão APAGADOS:`n`nDisco $($disk.Number): $($disk.Name) ($($disk.SizeGB) GB)`n`nTem certeza?"
        if ((Show-WSMessage -Message $msg -Title "Apagar o pendrive" -Buttons YesNo -Icon Warning) -ne 'Yes') { return }
        $args_.Disk = [int]$disk.Number
    }
    if ($sync.IsoBuilt -and (Test-Path (Join-Path $sync.IsoBuilt 'sources\install.wim'))) {
        $answer = Show-WSMessage -Message "Os arquivos da instalação já foram preparados antes. Usar os mesmos arquivos (mais rápido)?`n`nEscolha Não se você mudou as opções." -Title "ISO personalizada" -Buttons YesNo -Icon Question
        if ($answer -eq 'Yes') { $args_.Reuse = $sync.IsoBuilt }
    }
    Start-WSJob -Name "Criando a instalação personalizada do Windows" -Arguments $args_ -ScriptBlock {
        param($Options, $Output, $Disk, $Reuse, $Scheme)
        $folder = $Reuse
        if (-not $folder) {
            $r = New-WSCustomIso -Options $Options
            $folder = $r.Folder
            $sync.IsoBuilt = $folder
            $sync.IsoInfo = $null
        }
        if ($Output) { $result = Export-WSIsoFile -Folder $folder -Output $Output; return "ISO criada com sucesso:`n$result" }
        if ($Disk -ge 0) { $usb = Write-WSIsoUsb -Folder $folder -DiskNumber $Disk -Scheme $Scheme; return "Pendrive pronto ($usb).`n`nPara instalar, ligue o computador pelo pendrive (menu de boot: F8, F11, F12 ou Esc, depende do fabricante)." }
    } -OnComplete {
        $msg = @($args[0] | Where-Object { $_ -is [string] })[-1]
        if (-not $sync.IsoInfo) {
            $sync.UI.IsoPath.Text = "A ISO original foi desmontada. Escolha de novo para criar outra versão."
            $sync.UI.IsoEdition.Items.Clear()
        }
        if ($msg) { Show-WSMessage -Message $msg -Title "ISO personalizada" | Out-Null }
    } | Out-Null
}

function Get-WSIsoUsbScheme {
    if ($sync.UI.IsoUsbScheme -and $sync.UI.IsoUsbScheme.SelectedIndex -eq 1) { 'GPT' } else { 'MBR' }
}

function New-WSCloneWindowsCard {
    $card = New-WSCard -Padding '18,16' -Margin '0,4,10,12'
    $st = New-WSStack
    $h = New-WSStack -Orientation Horizontal -Margin '0,0,0,6'
    [void]$h.Children.Add((New-WSIcon -Code 0xE8C8 -Size 18 -Brush AccentBrush -Margin '0,0,10,0'))
    [void]$h.Children.Add((New-WSText -Text "Clonar meu Windows para uma nova instalação" -Size 15 -Weight SemiBold))
    [void]$st.Children.Add($h)
    [void]$st.Children.Add((New-WSText -Text "Cria um instalador que coloca ESTE Windows, com seus programas, configurações, usuários e arquivos do disco do sistema, em outro disco ou outro PC. A captura vem de uma cópia congelada do disco, então nada muda neste computador. Usa a ISO da etapa 1 só para iniciar." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,8'))
    [void]$st.Children.Add((New-WSText -Text "Limites: só o disco do sistema entra (D:, E: não). Em outro PC a ativação pode pedir chave ou conta Microsoft. Computador no domínio da empresa precisa ser religado ao domínio. Hardware muito diferente pode exigir drivers novos." -Size 11.5 -Brush WarningBrush -Wrap -Margin '0,0,0,8'))
    $sync.Controls['isoclone'] = @{}
    $opts = New-WSWrap
    foreach ($o in @(
            @{ K = 'PortableStorage'; T = "Preparar para outra placa-mãe (liga os drivers genéricos de disco AHCI/NVMe)"; V = $true },
            @{ K = 'Bypass'; T = "Pular TPM/Secure Boot/CPU no instalador"; V = $true })) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = $o.T; $cb.IsChecked = $o.V; $cb.Margin = '0,2,18,8'
        $cb.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
        $sync.Controls['isoclone'][$o.K] = $cb
        [void]$opts.Children.Add($cb)
    }
    [void]$st.Children.Add($opts)
    $sync.UI.CloneEstimate = New-WSText -Text "" -Size 12 -Brush AccentBrush -Wrap -Margin '0,0,0,8'
    [void]$st.Children.Add($sync.UI.CloneEstimate)
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Clonar para arquivo ISO" -Icon 0xEDA2 -Kind Primary -OnClick { Start-WSCloneBuild -Target Iso }))
    [void]$row.Children.Add((New-WSButton -Text "Clonar para o pendrive" -Icon 0xE88E -OnClick { Start-WSCloneBuild -Target Usb }))
    [void]$row.Children.Add((New-WSButton -Text "Calcular tamanho" -Icon 0xE9D9 -OnClick { Update-WSCloneEstimate }))
    [void]$st.Children.Add($row)
    $card.Child = $st
    return $card
}

function Update-WSCloneEstimate {
    try { $mod = Get-WSModuleText -Name clone } catch { Show-WSMessage -Message $_.Exception.Message -Title "Clonar meu Windows" -Icon Warning | Out-Null; return }
    Start-WSJob -Background -Name "Calculando o tamanho do clone" -Arguments @{ Modulo = $mod } -ScriptBlock { param($Modulo) . ([scriptblock]::Create($Modulo)); Get-WSCloneEstimate } -OnComplete {
        $e = @($args[0] | Where-Object { $_.PSObject.Properties['Need'] })[0]
        if (-not $e) { return }
        $sync.CloneEstimate = $e
        $extra = @()
        if ($e.Domain) { $extra += "PC está em domínio" }
        if ($e.BitLocker -eq 'On') { $extra += "BitLocker ligado: o clone sai sem criptografia" }
        $sync.UI.CloneEstimate.Text = ("{0} (build {1}). Dados no disco do sistema: {2}. Clone estimado: {3}. Espaço livre necessário na pasta de trabalho: {4}. {5}" -f $e.Name, $e.Build, (Format-WSSize $e.Used), (Format-WSSize $e.Wim), (Format-WSSize $e.Need), ($extra -join '. ')).Trim()
    } | Out-Null
}

function Start-WSCloneBuild {
    param([ValidateSet('Iso', 'Usb')][string]$Target)
    if (-not $sync.IsoInfo) { Show-WSMessage -Message "Escolha primeiro a ISO oficial do Windows (etapa 1). Ela é usada só para iniciar o instalador; a versão dela deve ser a mesma ou mais nova que a deste PC." -Title "Clonar meu Windows" -Icon Warning | Out-Null; return }
    $work = $sync.UI.IsoWorkDir.Text.Trim()
    if (-not $work) { Show-WSMessage -Message "Informe a pasta de trabalho (etapa 3). De preferência em outro disco, não no C:." -Icon Warning | Out-Null; return }
    $args_ = @{ Drive = $sync.IsoInfo.Drive; IsoPath = $sync.IsoInfo.IsoPath; WorkDir = (Join-Path $work 'clone'); Output = $null; Disk = -1; Scheme = (Get-WSIsoUsbScheme)
        PortableStorage = [bool]$sync.Controls['isoclone']['PortableStorage'].IsChecked; Bypass = [bool]$sync.Controls['isoclone']['Bypass'].IsChecked }
    if ($Target -eq 'Iso') {
        $out = Select-WSSaveFile -Filter "Imagem ISO (*.iso)|*.iso" -Title "Salvar o clone do Windows" -FileName ("Clone_{0}_{1}.iso" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd'))
        if (-not $out) { return }
        if ($out.Substring(0, 2) -ieq $env:SystemDrive) {
            if ((Show-WSMessage -Message "Salvar o clone no próprio disco do sistema deixa o processo mais lento e ocupa muito espaço. Continuar mesmo assim?" -Title "Clonar meu Windows" -Buttons YesNo -Icon Question) -ne 'Yes') { return }
        }
        $args_.Output = $out
    } else {
        $idx = $sync.UI.IsoUsb.SelectedIndex
        if (-not $sync.IsoUsbDisks -or $idx -lt 0 -or $idx -ge @($sync.IsoUsbDisks).Count) {
            Show-WSMessage -Message "Conecte um pendrive (ou HD externo USB) grande o bastante e clique em Atualizar na etapa 3." -Title "Pendrive" -Icon Warning | Out-Null; return
        }
        $disk = @($sync.IsoUsbDisks)[$idx]
        $msg = "TODOS os arquivos do disco USB serão APAGADOS:`n`nDisco $($disk.Number): $($disk.Name) ($($disk.SizeGB) GB)`n`nTem certeza?"
        if ((Show-WSMessage -Message $msg -Title "Apagar o pendrive" -Buttons YesNo -Icon Warning) -ne 'Yes') { return }
        $args_.Disk = [int]$disk.Number
    }
    try { $args_.Modulo = Get-WSModuleText -Name clone } catch { Show-WSMessage -Message $_.Exception.Message -Title "Clonar meu Windows" -Icon Warning | Out-Null; return }
    $msg = "O WINSPEED vai copiar o Windows deste PC para um instalador. Leva de 30 a 90 minutos e o PC pode ficar lento. Feche programas abertos para o clone sair consistente.`n`nNada é apagado deste computador.`n`nComeçar?"
    if ((Show-WSMessage -Message $msg -Title "Clonar meu Windows" -Buttons YesNo -Icon Question) -ne 'Yes') { return }
    Start-WSJob -Name "Clonando o Windows para uma nova instalação" -Arguments $args_ -ScriptBlock {
        param($Drive, $IsoPath, $WorkDir, $Output, $Disk, $Scheme, $PortableStorage, $Bypass, $Modulo)
        . ([scriptblock]::Create($Modulo))
        $r = New-WSCloneIso -Drive $Drive -IsoPath $IsoPath -WorkDir $WorkDir -PortableStorage:$PortableStorage -Bypass:$Bypass
        $sync.IsoInfo = $null
        if ($Output) { $f = Export-WSIsoFile -Folder $r.Folder -Output $Output; return "Clone pronto:`n$f`n`nPara instalar em outro disco ou PC, inicie por ele e escolha o disco de destino. Se o instalador recusar a imagem, use RESTAURAR-CLONE.cmd (instruções no LEIA-ME-WINSPEED.txt)." }
        if ($Disk -ge 0) { $usb = Write-WSIsoUsb -Folder $r.Folder -DiskNumber $Disk -Scheme $Scheme; return "Pendrive com o clone pronto ($usb).`n`nInicie o PC de destino por ele e escolha o disco. Se o instalador recusar a imagem, aperte Shift+F10 e rode $usb\RESTAURAR-CLONE.cmd." }
    } -OnComplete {
        $m = @($args[0] | Where-Object { $_ -is [string] })[-1]
        if (-not $sync.IsoInfo) {
            $sync.UI.IsoPath.Text = "A ISO original foi desmontada. Escolha de novo para criar outra versão."
            $sync.UI.IsoEdition.Items.Clear()
        }
        if ($m) { Show-WSMessage -Message $m -Title "Clonar meu Windows" | Out-Null }
    } | Out-Null
}

function Build-WSIsoPage {
    param($Page)
    $body = $Page.Body
    [void]$body.Children.Add((New-WSText -Text "Monte um instalador do Windows 10/11 sem bloatware, sem exigência de TPM e com conta local. Nada muda neste computador: o resultado é um arquivo ISO ou um pendrive para instalar onde quiser. A escolha do disco durante a instalação continua manual, por segurança." -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,0,0,14'))

    # 1. ISO
    $s1 = New-WSStepCard -Number 1 -Title "Escolha a ISO oficial do Windows" -Subtitle "Baixe no site da Microsoft (gratuito) e selecione o arquivo aqui."
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Escolher arquivo ISO" -Icon 0xE8E5 -Kind Primary -OnClick {
                $file = Select-WSOpenFile -Filter "Imagem ISO (*.iso)|*.iso" -Title "Escolha a ISO do Windows"
                if (-not $file) { return }
                $old = $sync.IsoInfo
                $sync.IsoInfo = $null
                $sync.UI.IsoPath.Text = "Abrindo $file ..."
                $sync.UI.IsoEdition.Items.Clear()
                Start-WSJob -Name "Lendo a ISO" -Arguments @{ Path = $file; Old = $(if ($old) { $old.IsoPath }) } -ScriptBlock {
                    param($Path, $Old)
                    if ($Old -and $Old -ne $Path) { Dismount-WSIso -IsoPath $Old }
                    Get-WSIsoInfo -IsoPath $Path
                } -OnComplete {
                    $info = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Editions'] })[-1]
                    if (-not $info) { $sync.UI.IsoPath.Text = "Não foi possível ler a ISO. Veja o registro para detalhes."; return }
                    $sync.IsoInfo = $info
                    $sync.UI.IsoPath.Text = "$($info.IsoPath)  (montada em $($info.Drive))"
                    $sync.UI.IsoEdition.Items.Clear()
                    $sel = 0; $i = 0
                    foreach ($e in $info.Editions) {
                        [void]$sync.UI.IsoEdition.Items.Add(("{0}  ({1}, {2}, {3} GB)" -f $e.Name, $e.Arch, $e.Language, $e.SizeGB))
                        if ($e.EditionId -eq 'Professional') { $sel = $i }
                        $i++
                    }
                    $sync.UI.IsoEdition.SelectedIndex = $sel
                    $sync.UI.IsoEditionRow.Visibility = 'Visible'
                    if (-not $info.Win11) { Write-WSLog "A ISO não parece ser do Windows 11. As opções de requisitos só se aplicam ao Windows 11." -Level WARN }
                } | Out-Null
            }))
    $dl = New-WSButton -Text "Baixar a ISO no site da Microsoft" -Icon 0xE896 -OnClick { Start-Process 'https://www.microsoft.com/pt-br/software-download/windows11' }
    [void]$row.Children.Add($dl)
    [void]$s1.Content.Children.Add($row)
    $sync.UI.IsoPath = New-WSText -Text "Nenhuma ISO escolhida." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'
    [void]$s1.Content.Children.Add($sync.UI.IsoPath)
    $edRow = New-WSStack -Margin '0,10,0,0'
    [void]$edRow.Children.Add((New-WSText -Text "Edição que será instalada" -Weight SemiBold -Margin '0,0,0,6'))
    $sync.UI.IsoEdition = New-Object System.Windows.Controls.ComboBox
    $sync.UI.IsoEdition.MaxWidth = 520
    $sync.UI.IsoEdition.HorizontalAlignment = 'Left'
    $sync.UI.IsoEdition.MinWidth = 360
    [void]$edRow.Children.Add($sync.UI.IsoEdition)
    [void]$edRow.Children.Add((New-WSText -Text "Só essa edição fica no instalador, o que deixa o arquivo bem menor. Com licença digital (já ativada antes), a mesma edição ativa sozinha." -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,6,0,0'))
    $edRow.Visibility = 'Collapsed'
    $sync.UI.IsoEditionRow = $edRow
    [void]$s1.Content.Children.Add($edRow)
    [void]$body.Children.Add($s1.Card)

    # 2. Opcoes
    $s2 = New-WSStepCard -Number 2 -Title "Personalize o Windows" -Subtitle "Tudo é aplicado na própria imagem, antes da instalação."
    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    $sync.Controls['iso'] = @{}
    foreach ($o in @(
            @{ K = 'Bypass'; T = "Instalar em qualquer PC"; D = "Sem exigir TPM 2.0, Secure Boot, processador da lista e 4 GB de RAM (Windows 11)."; On = $true; B = "Popular" },
            @{ K = 'LocalAccount'; T = "Conta local, sem conta Microsoft"; D = "Cria o usuário abaixo e pula as telas de login online."; On = $true },
            @{ K = 'RemoveBloat'; T = "Remover bloatware"; D = "Você escolhe abaixo quais apps saem: Clipchamp, Notícias, Clima, Solitaire, Copilot, Xbox e outros."; On = $true },
            @{ K = 'Privacy'; T = "Privacidade e sem anúncios"; D = "Telemetria mínima, sem Copilot, sem sugestões no Iniciar e sem apps instalados sozinhos."; On = $true },
            @{ K = 'Brazil'; T = "Padrão brasileiro"; D = "Teclado ABNT2, horário de Brasília e formatos de data e moeda do Brasil."; On = $true },
            @{ K = 'NoBitLocker'; T = "Sem criptografia automática do disco"; D = "Evita perder arquivos se a chave de recuperação do BitLocker for esquecida."; On = $true },
            @{ K = 'ShowExtensions'; T = "Mostrar extensões de arquivo"; D = "Exibe .exe, .pdf, .docx e evita cair em arquivos falsos."; On = $true },
            @{ K = 'RemoveOneDrive'; T = "Sem OneDrive"; D = "O OneDrive não é instalado para os usuários."; On = $false },
            @{ K = 'TaskbarLeft'; T = "Menu Iniciar à esquerda"; D = "Barra de tarefas alinhada como no Windows 10."; On = $false },
            @{ K = 'ClassicMenu'; T = "Menu de contexto clássico"; D = "Botão direito completo, sem o `"Mostrar mais opções`"."; On = $false },
            @{ K = 'Shortcut'; T = "Atalho do WINSPEED na área de trabalho"; D = "Depois da instalação, o WINSPEED fica a um clique para otimizar o PC novo."; On = $true },
            @{ K = 'MySelection'; T = "Aplicar meus ajustes do WINSPEED"; D = "No primeiro login, aplica a sua seleção salva (ajustes, personalizações, bloatware e apps; os apps precisam de internet)."; On = $false; B = "Novo" },
            @{ K = 'Drivers'; T = "Incluir os drivers deste PC"; D = "Ideal para reinstalar neste mesmo computador: Wi-Fi, rede e SSD funcionam na hora."; On = $false })) {
        $row = New-WSCheckRow -Group iso -Key $o.K -Title $o.T -Description $o.D -Badge $o.B -BadgeBrush SuccessBrush
        $sync.Controls['iso'][$o.K].IsChecked = $o.On
        [void]$grid.Children.Add($row)
    }
    [void]$s2.Content.Children.Add($grid)
    # Escolha dos apps que saem da imagem
    $bloat = New-WSCard -Padding '16,14' -Margin '0,2,10,12'
    $bs = New-WSStack
    $bh = New-WSWrap
    $sync.UI.IsoAppxTitle = New-WSText -Text "Apps que serão removidos" -Size 14 -Weight SemiBold -Margin '0,4,16,8'
    [void]$bh.Children.Add($sync.UI.IsoAppxTitle)
    $skip = 'AppxMicrosoft_WindowsCalculator', 'AppxMicrosoft_WindowsAlarms', 'AppxMicrosoft_MicrosoftStickyNotes'
    $sync.IsoAppxRecommended = @($sync.configs.appx.recommended | Where-Object { $_ -notin $skip })
    foreach ($p in @(@{ T = "Recomendados"; M = 'rec' }, @{ T = "Todos"; M = 'all' }, @{ T = "Nenhum"; M = 'none' })) {
        $b = New-WSButton -Text $p.T -Tag $p.M -Margin '0,0,8,8' -OnClick {
            $mode = [string]$this.Tag
            foreach ($k in $sync.Controls['isoappx'].Keys) {
                $sync.Controls['isoappx'][$k].IsChecked = switch ($mode) { 'all' { $true } 'none' { $false } default { $k -in $sync.IsoAppxRecommended } }
            }
            Update-WSIsoAppxCount
        }
        $b.Padding = '12,6'; $b.FontWeight = 'Normal'
        [void]$bh.Children.Add($b)
    }
    [void]$bs.Children.Add($bh)
    [void]$bs.Children.Add((New-WSText -Text "Marque o que deve sair do Windows instalado. Os apps desmarcados continuam no sistema." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,10'))
    $ag = New-WSUniformGrid -Columns 3 -MinItemWidth 250
    $sync.Controls['isoappx'] = @{}
    foreach ($item in (Get-WSItems $sync.configs.appx.items | Sort-Object { $_.Value.name })) {
        if (-not $item.Value.packageId) { continue }
        $row = New-WSCheckRow -Group isoappx -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Margin '0,0,8,8'
        $row.Padding = '10,8'
        $cb = $sync.Controls['isoappx'][$item.Key]
        $cb.IsChecked = ($item.Key -in $sync.IsoAppxRecommended)
        $cb.Add_Click({ Update-WSIsoAppxCount })
        [void]$ag.Children.Add($row)
    }
    [void]$bs.Children.Add($ag)
    $bloat.Child = $bs
    $sync.UI.IsoAppxPanel = $bloat
    [void]$s2.Content.Children.Add($bloat)
    $sync.Controls['iso']['RemoveBloat'].Add_Click({ $sync.UI.IsoAppxPanel.Visibility = if ($this.IsChecked) { 'Visible' } else { 'Collapsed' } })
    Update-WSIsoAppxCount

    # Primeiro login: ajustes, personalizacoes e apps (editaveis aqui mesmo)
    [void]$s2.Content.Children.Add((New-WSIsoFirstLogonPanel))
    $sync.Controls['iso']['MySelection'].Add_Click({ $sync.UI.IsoFirstPanel.Visibility = if ($this.IsChecked) { 'Visible' } else { 'Collapsed' }; Update-WSIsoSelectionInfo })
    Import-WSIsoSelection -Data (Get-WSMergedSelection) -Quiet

    $acc = New-WSWrap -Margin '0,6,0,0'
    $u = New-WSStack -Margin '0,0,16,8'
    [void]$u.Children.Add((New-WSText -Text "Nome do usuário" -Weight SemiBold -Margin '0,0,0,6'))
    $sync.UI.IsoUser = New-Object System.Windows.Controls.TextBox
    $sync.UI.IsoUser.Width = 240
    $sync.UI.IsoUser.Text = 'Usuario'
    $sync.UI.IsoUser.MaxLength = 20
    [void]$u.Children.Add($sync.UI.IsoUser)
    [void]$acc.Children.Add($u)
    $pw = New-WSStack -Margin '0,0,16,8'
    [void]$pw.Children.Add((New-WSText -Text "Senha (opcional)" -Weight SemiBold -Margin '0,0,0,6'))
    $sync.UI.IsoPassword = New-Object System.Windows.Controls.PasswordBox
    $sync.UI.IsoPassword.Width = 240
    [void]$pw.Children.Add($sync.UI.IsoPassword)
    [void]$acc.Children.Add($pw)
    [void]$s2.Content.Children.Add($acc)
    [void]$s2.Content.Children.Add((New-WSText -Text "A senha fica gravada no arquivo de instalação: use uma senha provisória e troque depois. Deixe em branco para entrar sem senha." -Size 11.5 -Brush SubTextBrush -Wrap))
    $sync.Controls['iso']['LocalAccount'].Add_Click({ $sync.UI.IsoUser.IsEnabled = $sync.UI.IsoPassword.IsEnabled = [bool]$this.IsChecked })
    [void]$body.Children.Add($s2.Card)

    # 3. Gerar
    $s3 = New-WSStepCard -Number 3 -Title "Crie o instalador" -Subtitle "Leva de 15 a 40 minutos e precisa de cerca de 20 GB livres na pasta de trabalho."
    $wd = New-WSWrap
    [void]$wd.Children.Add((New-WSText -Text "Pasta de trabalho" -Weight SemiBold -Margin '0,0,12,8'))
    $sync.UI.IsoWorkDir = New-Object System.Windows.Controls.TextBox
    $sync.UI.IsoWorkDir.Width = 300
    $sync.UI.IsoWorkDir.Margin = '0,0,8,8'
    $sync.UI.IsoWorkDir.Text = Join-Path $env:SystemDrive 'WINSPEED_ISO'
    [void]$wd.Children.Add($sync.UI.IsoWorkDir)
    [void]$wd.Children.Add((New-WSButton -Text "Alterar" -Icon 0xE8DA -OnClick {
                $f = Select-WSFolder -Description "Escolha a pasta de trabalho (precisa de uns 20 GB livres)"
                if ($f) { $sync.UI.IsoWorkDir.Text = Join-Path $f 'WINSPEED_ISO' }
            }))
    [void]$s3.Content.Children.Add($wd)

    $out = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    $isoCard = New-WSCard -Padding '16' -Margin '0,6,10,0'
    $ic = New-WSStack
    [void]$ic.Children.Add((New-WSText -Text "Arquivo ISO" -Size 14 -Weight SemiBold))
    [void]$ic.Children.Add((New-WSText -Text "Para usar no Ventoy, Rufus, máquina virtual ou guardar para depois." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,12'))
    $b = New-WSButton -Text "Criar arquivo ISO" -Icon 0xEDA2 -Kind Primary -Margin '0' -OnClick { Start-WSIsoBuild -Target Iso }
    $b.HorizontalAlignment = 'Left'
    [void]$ic.Children.Add($b)
    $isoCard.Child = $ic
    [void]$out.Children.Add($isoCard)
    $usbCard = New-WSCard -Padding '16' -Margin '0,6,10,0'
    $uc = New-WSStack
    [void]$uc.Children.Add((New-WSText -Text "Pendrive de instalação" -Size 14 -Weight SemiBold))
    [void]$uc.Children.Add((New-WSText -Text "Mínimo de 8 GB. Todo o conteúdo do pendrive será apagado." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,10'))
    $usbRow = New-WSWrap
    $sync.UI.IsoUsb = New-Object System.Windows.Controls.ComboBox
    $sync.UI.IsoUsb.Width = 250
    $sync.UI.IsoUsb.Margin = '0,0,8,8'
    [void]$usbRow.Children.Add($sync.UI.IsoUsb)
    [void]$usbRow.Children.Add((New-WSButton -Text "Atualizar" -Icon 0xE72C -OnClick { Update-WSIsoUsbList }))
    [void]$uc.Children.Add($usbRow)
    $sync.UI.IsoUsbScheme = New-Object System.Windows.Controls.ComboBox
    $sync.UI.IsoUsbScheme.Width = 330
    $sync.UI.IsoUsbScheme.Margin = '0,0,8,8'
    $sync.UI.IsoUsbScheme.HorizontalAlignment = 'Left'
    [void]$sync.UI.IsoUsbScheme.Items.Add("MBR: inicia em BIOS Legacy e em UEFI (recomendado)")
    [void]$sync.UI.IsoUsbScheme.Items.Add("GPT: só UEFI")
    $sync.UI.IsoUsbScheme.SelectedIndex = 0
    $sync.UI.IsoUsbScheme.ToolTip = "MBR funciona nos dois modos de inicialização. O Windows instalado usa MBR se o PC iniciar em Legacy e GPT se iniciar em UEFI."
    [void]$uc.Children.Add($sync.UI.IsoUsbScheme)
    $b2 = New-WSButton -Text "Gravar no pendrive" -Icon 0xE88E -Kind Primary -Margin '0' -OnClick { Start-WSIsoBuild -Target Usb }
    $b2.HorizontalAlignment = 'Left'
    [void]$uc.Children.Add($b2)
    $usbCard.Child = $uc
    [void]$out.Children.Add($usbCard)
    [void]$s3.Content.Children.Add($out)
    [void]$body.Children.Add($s3.Card)
    [void]$body.Children.Add((New-WSCloneWindowsCard))

    Update-WSIsoUsbList
}


# -------------------------------------------------------------- Hardware ----
function New-WSBrowserMemoryRow {
    <#
    .SYNOPSIS
        Botoes "Economizar memoria no Chrome/Edge" e "Desfazer" (ajuste TweakBrowserMemory, por politica).
    #>
    $st = New-WSStack -Margin '0,12,0,0'
    $state = try { Get-WSTweakState -Key TweakBrowserMemory } catch { 'desconhecido' }
    $txt = if ($state -eq 'aplicado') { "Chrome e Edge: economia de memória LIGADA (máxima, sem segundo plano)." } else { "Chrome e Edge: dá para economizar memória suspendendo guias paradas e impedindo que fiquem rodando depois de fechados." }
    [void]$st.Children.Add((New-WSText -Text $txt -Size 12 -Brush $(if ($state -eq 'aplicado') { 'SuccessBrush' } else { 'SubTextBrush' }) -Wrap -Margin '0,0,0,8'))
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Economizar memória no Chrome/Edge" -Icon 0xE945 -Kind Primary -ToolTip $sync.configs.tweaks.TweakBrowserMemory.description -OnClick { Start-WSBrowserMemory }))
    [void]$row.Children.Add((New-WSButton -Text "Desfazer" -Icon 0xE7A7 -OnClick { Start-WSBrowserMemory -Undo }))
    [void]$st.Children.Add($row)
    return $st
}

function Start-WSBrowserMemory {
    param([switch]$Undo)
    $name = if ($Undo) { "Desfazendo a economia de memória do Chrome/Edge" } else { "Economizando memória no Chrome/Edge" }
    Start-WSJob -Name $name -Arguments @{ U = [bool]$Undo } -ScriptBlock { param($U) Invoke-WSTweak -Key TweakBrowserMemory -Undo:$U } -OnComplete {
        Show-WSMessage -Message "Pronto. Feche e abra o Chrome e o Edge para valer.`n`nNas configurações deles vai aparecer 'Gerenciado pela organização': é a política do WINSPEED. Para tirar, use Desfazer." -Title "Chrome e Edge" | Out-Null
    } | Out-Null
}

function New-WSKeyValueCard {
    param([string]$Title, [int]$Icon, $Data, [string]$Margin = '0,0,12,12')
    $card = New-WSCard -Padding '18,16' -Margin $Margin
    $s = New-WSStack
    $head = New-WSStack -Orientation Horizontal -Margin '0,0,0,10'
    [void]$head.Children.Add((New-WSIcon -Code $Icon -Size 16 -Brush AccentBrush -Margin '0,0,10,0'))
    [void]$head.Children.Add((New-WSText -Text $Title -Size 15 -Weight SemiBold))
    [void]$s.Children.Add($head)
    $g = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1)
    $row = 0
    foreach ($k in $Data.Keys) {
        $v = [string]$Data[$k]
        if (-not $v) { continue }
        $rd = New-Object System.Windows.Controls.RowDefinition; $rd.Height = [System.Windows.GridLength]::Auto
        [void]$g.RowDefinitions.Add($rd)
        $kt = New-WSText -Text $k -Size 12.5 -Brush SubTextBrush -Margin '0,3,16,3'
        $kt.VerticalAlignment = 'Top'
        [System.Windows.Controls.Grid]::SetRow($kt, $row)
        [void]$g.Children.Add($kt)
        $vt = New-WSText -Text $v -Size 12.5 -Weight SemiBold -Wrap -Margin '0,3,0,3'
        [System.Windows.Controls.Grid]::SetRow($vt, $row); [System.Windows.Controls.Grid]::SetColumn($vt, 1)
        [void]$g.Children.Add($vt)
        $row++
    }
    [void]$s.Children.Add($g)
    $card.Child = $s
    return $card
}

function New-WSDiskCard {
    param($Disk)
    $brush = switch ($Disk.State) { 'bad' { 'DangerBrush' } 'warn' { 'WarningBrush' } default { 'SuccessBrush' } }
    $label = switch ($Disk.State) { 'bad' { "Problema" } 'warn' { "Atenção" } default { "Saudável" } }
    $card = New-WSCard -Padding '18,16' -Margin '0,0,12,12'
    $s = New-WSStack
    $top = New-Object System.Windows.Controls.Grid
    $tc0 = New-Object System.Windows.Controls.ColumnDefinition; $tc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $tc1 = New-Object System.Windows.Controls.ColumnDefinition; $tc1.Width = [System.Windows.GridLength]::Auto
    [void]$top.ColumnDefinitions.Add($tc0); [void]$top.ColumnDefinitions.Add($tc1)
    $left = New-WSStack
    $head = New-WSWrap -Margin '0,0,0,4'
    [void]$head.Children.Add((New-WSIcon -Code 0xEDA2 -Size 18 -Brush $brush -Margin '0,0,10,0'))
    [void]$head.Children.Add((New-WSText -Text $Disk.Name -Size 15 -Weight SemiBold))
    [void]$head.Children.Add((New-WSBadge -Text $label -Brush $brush))
    [void]$left.Children.Add($head)
    [void]$left.Children.Add((New-WSText -Text ("{0}  |  {1}  |  {2} GB  |  disco {3}" -f $Disk.Media, $Disk.Bus, $Disk.SizeGB, $Disk.Number) -Size 12 -Brush SubTextBrush -Margin '28,0,0,10'))
    [void]$top.Children.Add($left)
    # Letra(s) da unidade em destaque
    $lt = if (@($Disk.Volumes).Count) { (@($Disk.Volumes) -join ' ') } else { "sem letra" }
    $letterBox = New-Object System.Windows.Controls.Border
    $letterBox.CornerRadius = 8; $letterBox.Padding = '12,4'; $letterBox.BorderThickness = 1; $letterBox.VerticalAlignment = 'Top'; $letterBox.Margin = '10,0,0,0'
    $letterBox.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, $(if (@($Disk.Volumes).Count) { 'AccentBrush' } else { 'WarningBrush' }))
    $letterBox.Child = (New-WSText -Text $lt -Size $(if (@($Disk.Volumes).Count) { 20 } else { 12.5 }) -Weight Bold -Brush $(if (@($Disk.Volumes).Count) { 'AccentBrush' } else { 'WarningBrush' }))
    $letterBox.ToolTip = "Letra da unidade no Windows (Explorador de Arquivos)"
    [System.Windows.Controls.Grid]::SetColumn($letterBox, 1)
    [void]$top.Children.Add($letterBox)
    [void]$s.Children.Add($top)
    if ($Disk.Reasons) { [void]$s.Children.Add((New-WSText -Text ("Motivo: " + $Disk.Reasons) -Size 12 -Brush $brush -Wrap -Margin '0,0,0,8')) }
    if ($null -ne $Disk.Life) {
        $lr = New-WSWrap
        [void]$lr.Children.Add((New-WSText -Text "Vida útil restante" -Size 12.5 -Brush SubTextBrush -Margin '0,0,10,0'))
        [void]$lr.Children.Add((New-WSText -Text "$($Disk.Life)%" -Size 12.5 -Weight SemiBold))
        [void]$s.Children.Add($lr)
        $bar = New-Object System.Windows.Controls.ProgressBar
        $bar.Maximum = 100; $bar.Value = $Disk.Life; $bar.Margin = '0,4,0,10'
        $bar.SetResourceReference([System.Windows.Controls.ProgressBar]::ForegroundProperty, $brush)
        [void]$s.Children.Add($bar)
    }
    $data = [ordered]@{}
    if ($Disk.Temp) { $data["Temperatura"] = "$($Disk.Temp) °C" + $(if ($Disk.TempMax) { " (máxima registrada: $($Disk.TempMax) °C)" }) }
    if ($Disk.Hours) { $data["Tempo ligado"] = "{0:N0} horas (~{1:N1} anos)" -f $Disk.Hours, ($Disk.Hours / 8760) }
    if ($Disk.Cycles) { $data["Ligações"] = "{0:N0}" -f $Disk.Cycles }
    $data["Erros não corrigidos"] = [string]$Disk.Errors
    $data["Estado no Windows (geral)"] = switch ($Disk.Health) { 'Healthy' { "Saudável" } 'Warning' { "Alerta" } 'Unhealthy' { "Com falha" } default { "Desconhecido" } }
    if ($Disk.Firmware) { $data["Firmware"] = $Disk.Firmware }
    if (-not $Disk.Temp -and $null -eq $Disk.Life) { $data["SMART detalhado"] = "Este disco não informa temperatura e desgaste ao Windows" }
    $g = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1)
    $row = 0
    foreach ($k in $data.Keys) {
        $rd = New-Object System.Windows.Controls.RowDefinition; $rd.Height = [System.Windows.GridLength]::Auto
        [void]$g.RowDefinitions.Add($rd)
        $kt = New-WSText -Text $k -Size 12.5 -Brush SubTextBrush -Margin '0,2,16,2'
        [System.Windows.Controls.Grid]::SetRow($kt, $row); [void]$g.Children.Add($kt)
        $vt = New-WSText -Text $data[$k] -Size 12.5 -Weight SemiBold -Wrap -Margin '0,2,0,2'
        [System.Windows.Controls.Grid]::SetRow($vt, $row); [System.Windows.Controls.Grid]::SetColumn($vt, 1); [void]$g.Children.Add($vt)
        $row++
    }
    [void]$s.Children.Add($g)
    if ($Disk.Smart -and @($Disk.Smart.Keys).Count) {
        [void]$s.Children.Add((New-WSText -Text "Atributos SMART" -Size 12 -Weight SemiBold -Margin '0,8,0,2'))
        $g2 = New-Object System.Windows.Controls.Grid
        $d0 = New-Object System.Windows.Controls.ColumnDefinition; $d0.Width = [System.Windows.GridLength]::Auto
        $d1 = New-Object System.Windows.Controls.ColumnDefinition; $d1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
        [void]$g2.ColumnDefinitions.Add($d0); [void]$g2.ColumnDefinitions.Add($d1)
        $r2 = 0
        foreach ($k in $Disk.Smart.Keys) {
            $rd = New-Object System.Windows.Controls.RowDefinition; $rd.Height = [System.Windows.GridLength]::Auto
            [void]$g2.RowDefinitions.Add($rd)
            $val = [string]$Disk.Smart[$k]
            $bad = ($k -match 'realocados|pendentes|incorrig|cabo|relatados') -and $val -ne '0'
            $kt = New-WSText -Text $k -Size 12 -Brush SubTextBrush -Margin '0,1,16,1'
            [System.Windows.Controls.Grid]::SetRow($kt, $r2); [void]$g2.Children.Add($kt)
            $vt = New-WSText -Text $val -Size 12 -Weight SemiBold -Brush $(if ($bad) { 'WarningBrush' } else { 'TextBrush' }) -Margin '0,1,0,1'
            [System.Windows.Controls.Grid]::SetRow($vt, $r2); [System.Windows.Controls.Grid]::SetColumn($vt, 1); [void]$g2.Children.Add($vt)
            $r2++
        }
        [void]$s.Children.Add($g2)
    }
    if ($Disk.Errors -gt 0) {
        $note = "O contador de erros é gravado pelo próprio disco e nunca volta a zero, mesmo depois de corrigir."
        if ($Disk.Trend) { $note += " Neste PC: $($Disk.Trend)." } else { $note += " O WINSPEED passa a acompanhar e avisa se ele subir." }
        [void]$s.Children.Add((New-WSText -Text $note -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,8,0,0'))
    }
    if ($Disk.State -ne 'ok' -or @($Disk.Diagnosis).Count -gt 1) {
        $warn = if (@($Disk.Diagnosis).Count) { "Diagnóstico:`n" + ((@($Disk.Diagnosis) | ForEach-Object { "- $_" }) -join "`n") } else { "Faça backup dos arquivos deste disco." }
        $wb = New-Object System.Windows.Controls.Border
        $wb.CornerRadius = 8; $wb.Padding = '12,9'; $wb.Margin = '0,10,0,0'; $wb.BorderThickness = 1
        $wb.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, $(if ($Disk.State -eq 'ok') { 'SubTextBrush' } else { $brush }))
        $wb.Child = (New-WSText -Text $warn -Size 12 -Wrap)
        [void]$s.Children.Add($wb)
    }
    # Acoes de correcao
    $vols = @($Disk.Volumes)
    $acts = New-WSWrap -Margin '0,12,0,0'
    $mk = {
        param($Text, $Icon, $Mode, $Tip, $Kind)
        $b = New-WSButton -Text $Text -Icon $Icon -Kind $Kind -Tag @{ Disk = $Disk; Mode = $Mode } -Margin '0,0,8,8' -ToolTip $Tip -OnClick { Start-WSDiskAction -Disk $this.Tag.Disk -Mode $this.Tag.Mode }
        $b.Padding = '10,6'
        $b
    }
    $risk = $Disk.State -ne 'ok'
    if ($vols.Count -eq 0) {
        [void]$s.Children.Add((New-WSText -Text ("Sem letra de unidade: " + $(if ($Disk.MountNote) { $Disk.MountNote } else { "o Windows não montou nenhuma partição deste disco." }) + " Use Dar letra à unidade para o Windows montar as partições.") -Size 12 -Brush WarningBrush -Wrap -Margin '0,10,0,0'))
        [void]$acts.Children.Add((& $mk "Dar letra à unidade" 0xE710 'Mount' "Coloca o disco online e dá letra às partições de dados" 'Primary'))
    }
    if ($risk) { [void]$acts.Children.Add((& $mk "Copiar arquivos (backup)" 0xE8C8 'Backup' "Copia os arquivos deste disco para outro disco, pulando o que não der para ler" 'Primary')) }
    [void]$acts.Children.Add((& $mk "Verificar erros" 0xE9D9 'Scan' "chkdsk /scan: só leitura, rápido e sem desmontar" 'Secondary'))
    [void]$acts.Children.Add((& $mk "Corrigir erros" 0xE90F 'Fix' "chkdsk /f: corrige o sistema de arquivos" 'Secondary'))
    [void]$acts.Children.Add((& $mk "Varredura de setores" 0xE721 'Surface' "chkdsk /r: procura setores ruins e recupera os dados legíveis (demora horas em HDs grandes)" 'Secondary'))
    [void]$acts.Children.Add((& $mk $(if ($Disk.Media -match 'SSD') { "Otimizar (TRIM)" } else { "Desfragmentar" }) 0xE945 'Optimize' "Otimização do Windows: TRIM no SSD, desfragmentação no HD" 'Secondary'))
    if (-not $risk) { [void]$acts.Children.Add((& $mk "Copiar arquivos (backup)" 0xE8C8 'Backup' "Copia os arquivos deste disco para outro disco" 'Secondary')) }
    if ($Disk.Pending -gt 0 -and -not $Disk.IsSystem) { [void]$acts.Children.Add((& $mk "Reescrever o disco inteiro" 0xE777 'Rewrite' "Grava zeros no disco todo para ele consertar ou trocar os setores pendentes. APAGA TUDO: faça o backup antes" 'Danger')) }
    [void]$acts.Children.Add((& $mk "Clonar disco inteiro" 0xE8C8 'Clone' "Copia o disco todo, setor por setor (partições, Windows e arquivos), para outro disco do mesmo tamanho ou maior" $(if ($risk) { 'Primary' } else { 'Secondary' })))
    [void]$s.Children.Add($acts)
    $card.Child = $s
    return $card
}

function Start-WSDiskAction {
    param($Disk, [string]$Mode)
    $vols = (@($Disk.Volumes) -join ', ')
    $name = "$($Disk.Name) ($vols)"
    if (@($Disk.Volumes).Count -eq 0 -and $Mode -ne 'Mount') {
        if (-not (Confirm-WSAction -Message "Este disco está sem letra de unidade, então o Windows não consegue verificá-lo nem copiar os arquivos.`n`nQuer que o WINSPEED dê uma letra às partições agora? Depois é só clicar de novo." -Title $Disk.Name)) { return }
        $Mode = 'Mount'
    }
    switch ($Mode) {
        'Mount' {
            Start-WSJob -Name "Montando $($Disk.Name)" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Mount-WSDisk -Number $N } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Letters'] })[-1]
                if ($r) { Show-WSMessage -Message (($r.Results | ForEach-Object { "- $_" }) -join "`n") -Title "Dar letra à unidade" | Out-Null }
                Update-WSHardwarePage
            } | Out-Null
        }
        'Scan' {
            Start-WSJob -Name "Verificando $name" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Invoke-WSDiskCheck -Number $N -Mode Scan } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Results'] })[-1]
                if ($r) { Show-WSMessage -Message (($r.Results | ForEach-Object { "- $_" }) -join "`n") -Title "Verificar erros" | Out-Null }
            } | Out-Null
        }
        { $_ -in 'Fix', 'Surface' } {
            $sys = $Disk.IsSystem
            if ($Mode -eq 'Fix') {
                $msg = "Corrigir o sistema de arquivos de $name (chkdsk /f)."
            } else {
                $msg = "Varredura de setores em $name (chkdsk /r). Ela lê o disco inteiro, isola os setores ruins e move os dados que ainda dá para ler.`n`nEm HDs grandes leva horas ($($Disk.SizeGB) GB). Faça backup antes se puder."
            }
            if ($sys) { $msg += "`n`n$env:SystemDrive é a partição do Windows: ela será corrigida no próximo reinício, antes de o Windows abrir." }
            if (@($Disk.Volumes | Where-Object { $_ -ne $env:SystemDrive }).Count) { $msg += "`n`nAs outras partições são corrigidas agora. Feche os arquivos abertos desse disco: ele fica indisponível durante a correção." }
            $msg += "`n`nContinuar?"
            if (-not (Confirm-WSAction -Message $msg -Title $(if ($Mode -eq 'Fix') { "Corrigir erros" } else { "Varredura de setores" }))) { return }
            Start-WSJob -Name "chkdsk em $name" -Arguments @{ N = $Disk.Number; M = $Mode } -ScriptBlock { param($N, $M) Invoke-WSDiskCheck -Number $N -Mode $M } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Results'] })[-1]
                if (-not $r) { return }
                $msg = ($r.Results | ForEach-Object { "- $_" }) -join "`n"
                if ($r.Reboot) { $msg += "`n`nReinicie quando puder (botão Reiniciar, no canto inferior direito)." }
                Show-WSMessage -Message $msg -Title "Correção do disco" | Out-Null
            } | Out-Null
        }
        'Optimize' {
            Start-WSJob -Name "Otimizando $name" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Optimize-WSDisk -Number $N } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Results'] })[-1]
                if ($r) { Show-WSMessage -Message (($r.Results | ForEach-Object { "- $_" }) -join "`n") -Title "Otimizar disco" | Out-Null }
            } | Out-Null
        }
        'Rewrite' {
            $msg1 = "Reescrever o disco inteiro grava zeros em todo o $($Disk.Name) ($($Disk.SizeGB) GB). Ao regravar, o disco conserta os setores pendentes ou os troca por reservas.`n`nISSO APAGA TODOS OS ARQUIVOS das unidades $vols. Não dá para desfazer.`n`nVocê já copiou os arquivos importantes deste disco para outro lugar?"
            $ans = Show-WSMessage -Message $msg1 -Title "Reescrever o disco" -Buttons YesNo -Icon Warning
            if ($ans -ne 'Yes') {
                if (Confirm-WSAction -Message "Faça o backup primeiro. Quer abrir a cópia de arquivos agora?" -Title "Reescrever o disco") { Start-WSDiskAction -Disk $Disk -Mode Backup }
                return
            }
            $word = if (@($Disk.Volumes).Count) { (@($Disk.Volumes)[0]).TrimEnd(':') + ':' } else { 'APAGAR' }
            $ok = Confirm-WSTyped -Title "Reescrever o disco" -Expected $word -Message "Última confirmação. Tudo em $vols ($($Disk.Name)) será apagado e o disco será reescrito por inteiro. Em um HD de $($Disk.SizeGB) GB isso leva cerca de $([Math]::Max(1, [Math]::Round($Disk.SizeGB / 100 * 0.25, 1))) h. Não desligue o PC durante." -Action "Apagar e reescrever"
            if (-not $ok) { return }
            Start-WSJob -Name "Reescrevendo $name" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Reset-WSDiskFull -Number $N } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['ResetOk'] })[-1]
                if (-not $r) { return }
                if ($r.ResetOk) {
                    $sm = if ($null -ne $r.PendingAfter) { "`n`nSetores pendentes: $($r.PendingBefore) antes, $($r.PendingAfter) agora (realocados: $($r.ReallocAfter))." } else { '' }
                    $bad = if ($r.BadMB -gt 0) { "`n`nAtenção: $($r.BadMB) MB não aceitaram gravação. O disco está com defeito físico: não guarde nada importante nele." } else { '' }
                    Show-WSMessage -Message "Disco reescrito em $($r.Minutes) min e pronto para uso na unidade $($r.Letter):.$sm$bad`n`nAgora copie seus arquivos de volta." -Title "Reescrever o disco" | Out-Null
                } else { Show-WSMessage -Message "A reescrita não terminou: $($r.ResetError)" -Title "Reescrever o disco" -Icon Error | Out-Null }
                Update-WSHardwarePage
            } | Out-Null
        }
        'Clone' {
            $targets = @(Get-WSCloneTargets -Source $Disk.Number)
            $ok = @($targets | Where-Object { -not $_.Blocked })
            if ($ok.Count -eq 0) {
                $why = if ($targets.Count) { "`n`n" + (($targets | ForEach-Object { "- Disco $($_.Number) $($_.Name) ($($_.SizeGB) GB): $($_.Blocked)" }) -join "`n") } else { '' }
                Show-WSMessage -Message "Não há outro disco que possa receber o clone. Conecte um disco do mesmo tamanho ou maior que $($Disk.SizeGB) GB (interno ou externo USB).$why" -Title "Clonar disco" -Icon Warning | Out-Null
                return
            }
            $items = @($targets | ForEach-Object { "Disco $($_.Number): $($_.Name)  |  $($_.SizeGB) GB" + $(if ($_.Letters) { "  |  $($_.Letters)" } else { '' }) + $(if ($_.Blocked) { "  (não pode: $($_.Blocked))" } else { '' }) })
            $pick = Select-WSListItem -Title "Clonar $($Disk.Name)" -Message "Escolha o disco que vai RECEBER a cópia. Tudo o que estiver nele será apagado." -Items $items
            if ($null -eq $pick) { return }
            $t = $targets[$pick]
            if ($t.Blocked) { Show-WSMessage -Message "Esse disco não pode receber o clone: $($t.Blocked)." -Title "Clonar disco" -Icon Warning | Out-Null; return }
            $extra = if ($Disk.IsSystem) { "`n`nA origem é o disco do Windows em uso: feche todos os programas antes. No primeiro início pelo disco novo o Windows pode rodar uma verificação rápida." } else { "`n`nDurante a cópia o disco de origem fica indisponível ($vols)." }
            if (-not (Confirm-WSAction -Message "TODOS OS DADOS do disco $($t.Number) ($($t.Name), $($t.SizeGB) GB$(if ($t.Letters) { ", unidades $($t.Letters)" })) serão APAGADOS e substituídos pela cópia de:`n$($Disk.Name) ($($Disk.SizeGB) GB).$extra`n`nContinuar?" -Title "Clonar disco")) { return }
            if (-not (Confirm-WSAction -Message "Última confirmação: apagar o disco $($t.Number) ($($t.Name)) e clonar agora?" -Title "Clonar disco")) { return }
            Start-WSJob -Name "Clonando $name para o disco $($t.Number)" -Arguments @{ S = $Disk.Number; T = $t.Number } -ScriptBlock { param($S, $T) Invoke-WSDiskClone -Source $S -Target $T } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['CloneOk'] })[-1]
                if (-not $r) { return }
                if ($r.CloneOk) {
                    $bad = if ($r.BadMB -gt 0) { "`n`nAtenção: $($r.BadMB) MB não puderam ser lidos na origem (setores com defeito) e foram gravados como zeros. Rode Corrigir erros no disco novo." } else { "`n`nNenhum setor ilegível." }
                    Show-WSMessage -Message "Clone concluído em $($r.Minutes) min.$bad`n`nO disco novo ficou desligado no Windows para não conflitar com o original (os dois têm a mesma identificação). Para usar: desligue o PC, troque o disco antigo pelo novo (ou desconecte o antigo) e ligue. Se o disco novo for maior, aumente a partição em Gerenciamento de disco." -Title "Clonar disco" | Out-Null
                } else {
                    Show-WSMessage -Message "O clone não terminou: $($r.CloneError)" -Title "Clonar disco" -Icon Error | Out-Null
                }
            } | Out-Null
        }
        'Backup' {
            $what = if ($Disk.IsSystem) { "a pasta Usuários (documentos, fotos, área de trabalho) e as outras partições" } else { "todas as partições ($vols)" }
            Show-WSMessage -Message "Escolha uma pasta em OUTRO disco (um HD externo, pendrive ou outro SSD) para receber a cópia de $what." -Title "Copiar arquivos" | Out-Null
            $dest = Select-WSFolder -Description "Pasta de destino do backup (em outro disco)"
            if (-not $dest) { return }
            Start-WSJob -Name "Copiando arquivos de $name" -Arguments @{ N = $Disk.Number; D = $dest } -ScriptBlock { param($N, $D) Backup-WSDiskFiles -Number $N -Destination $D } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Copied'] })[-1]
                if ($r) { Show-WSMessage -Message ("Cópia concluída:`n`n" + (($r.Copied | ForEach-Object { "- $_" }) -join "`n")) -Title "Copiar arquivos" | Out-Null }
            } | Out-Null
        }
    }
}

function Update-WSHardwarePage {
    $sync.UI.HwDisks.Children.Clear()
    [void]$sync.UI.HwDisks.Children.Add((New-WSText -Text "Lendo os discos..." -Brush SubTextBrush))
    $sync.UI.HwInfo.Children.Clear()
    [void]$sync.UI.HwInfo.Children.Add((New-WSText -Text "Lendo o hardware..." -Brush SubTextBrush))
    Start-WSJob -Background -Name "Lendo a saúde dos discos" -ScriptBlock { @(Get-WSDiskHealth) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Media'] })
        $h = $sync.UI.HwDisks
        $h.Children.Clear()
        if ($list.Count -eq 0) { [void]$h.Children.Add((New-WSText -Text "Não foi possível ler os discos." -Brush SubTextBrush)); return }
        $g = New-WSUniformGrid -Columns 2 -MinItemWidth 380
        foreach ($d in $list) { [void]$g.Children.Add((New-WSDiskCard -Disk $d)) }
        [void]$h.Children.Add($g)
    } | Out-Null
    Start-WSJob -Background -Name "Lendo o hardware" -ScriptBlock { Get-WSHardwareInfo; Get-WSMemoryTestResult } -OnComplete {
        $all = @($args[0] | Where-Object { $_ })
        $hw = $all | Where-Object { $_.PSObject.Properties['CPU'] -or $_.PSObject.Properties['RAM'] } | Select-Object -First 1
        $mt = $all | Where-Object { $_.PSObject.Properties['Ok'] } | Select-Object -First 1
        $h = $sync.UI.HwInfo
        $h.Children.Clear()
        if (-not $hw) { [void]$h.Children.Add((New-WSText -Text "Não foi possível ler o hardware." -Brush SubTextBrush)); return }
        $g = New-WSUniformGrid -Columns 2 -MinItemWidth 380
        if ($hw.CPU) { [void]$g.Children.Add((New-WSKeyValueCard -Title "Processador" -Icon 0xE950 -Data $hw.CPU)) }
        if ($hw.RAM) {
            $ram = [ordered]@{}
            foreach ($k in $hw.RAM.Keys) { $ram[$k] = $hw.RAM[$k] }
            $i = 1
            foreach ($m in @($hw.RAMModules)) { $ram["Pente $i"] = (@($m.Size, $m.Speed, $m.Maker, $m.Part, $(if ($m.Slot) { "($($m.Slot))" })) | Where-Object { $_ }) -join '  '; $i++ }
            [void]$g.Children.Add((New-WSKeyValueCard -Title "Memória RAM" -Icon 0xE964 -Data $ram))
            if (@($hw.MemTop).Count) {
                $top = [ordered]@{}
                $i = 1
                foreach ($m in @($hw.MemTop)) { $top["$i. $($m.Name)"] = Format-WSSize $m.Bytes; $i++ }
                $memCard = New-WSKeyValueCard -Title "Quem está usando a memória (maior para menor)" -Icon 0xE964 -Data $top
                [void]$memCard.Child.Children.Add((New-WSBrowserMemoryRow))
                [void]$g.Children.Add($memCard)
            }
        }
        if ($hw.Board) { [void]$g.Children.Add((New-WSKeyValueCard -Title "Placa-mãe e BIOS" -Icon 0xE977 -Data $hw.Board)) }
        foreach ($v in @($hw.GPU)) {
            if (-not $v) { continue }
            [void]$g.Children.Add((New-WSKeyValueCard -Title "Placa de vídeo" -Icon 0xE7F4 -Data ([ordered]@{ "Modelo" = $v.Name; "Memória de vídeo" = $v.VRAM; "Driver" = (@($v.Driver, $v.Date) | Where-Object { $_ }) -join '  de  '; "Tela" = $v.Mode })))
        }
        if ($hw.Battery) { [void]$g.Children.Add((New-WSKeyValueCard -Title "Bateria" -Icon 0xE83F -Data $hw.Battery)) }
        [void]$h.Children.Add($g)
        $sync.UI.MemTestResult.Text = if ($mt) { "Último teste: $($mt.Date) - " + $(if ($mt.Ok) { "nenhum erro encontrado" } else { "FORAM ENCONTRADOS ERROS. A memória pode estar com defeito." }) } else { "Nenhum teste de memória feito neste computador ainda." }
        if ($mt -and -not $mt.Ok) { $sync.UI.MemTestResult.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'DangerBrush') }
    } | Out-Null
}

function Build-WSHardwarePage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar" -Icon 0xE72C -OnClick { Update-WSHardwarePage }))
    [void]$actions.Children.Add((New-WSButton -Text "Relatório completo" -Icon 0xE9F9 -ToolTip "Gera um relatório do sistema em HTML" -OnClick {
                Start-WSJob -Name "Gerando relatório do sistema" -ScriptBlock { New-WSReport -Type System } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Informações do sistema" -Icon 0xE946 -OnClick { Start-Process msinfo32.exe }))
    [void]$Page.Toolbar.Children.Add($actions)
    $body = $Page.Body

    [void]$body.Children.Add((New-WSSectionHeader -Title "Saúde dos discos" -Subtitle "Dados SMART informados pelo próprio disco: estado, temperatura, vida útil (SSD), horas ligado e erros." -Icon 0xEDA2))
    $sync.UI.HwDisks = New-WSStack
    [void]$body.Children.Add($sync.UI.HwDisks)
    $dw = New-WSWrap
    [void]$dw.Children.Add((New-WSButton -Text "Verificar erros no disco $env:SystemDrive" -Icon 0xE9D9 -ToolTip "chkdsk /scan: só leitura, não precisa reiniciar" -OnClick {
                Start-WSJob -Name "Verificando o disco $env:SystemDrive" -ScriptBlock { Start-WSDiskScan } -OnComplete {
                    $ok = @($args[0])[-1]
                    $msg = if ($ok) { "Nenhum problema encontrado no disco $env:SystemDrive." } else { "Foram encontrados problemas. Veja os detalhes em Mostrar registro e use Recursos e reparos > Verificar e reparar o sistema." }
                    Show-WSMessage -Message $msg -Title "Verificação do disco" | Out-Null
                } | Out-Null
            }))
    [void]$body.Children.Add($dw)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Teste de memória" -Subtitle "O Diagnóstico de Memória do Windows testa a RAM antes de o Windows carregar. Leva de 10 a 30 minutos e o resultado aparece aqui depois." -Icon 0xE964))
    $mc = New-WSCard
    $ms = New-WSStack
    $sync.UI.MemTestResult = New-WSText -Text "Verificando o último resultado..." -Weight SemiBold -Wrap -Margin '0,0,0,12'
    [void]$ms.Children.Add($sync.UI.MemTestResult)
    $mb = New-WSWrap
    [void]$mb.Children.Add((New-WSButton -Text "Reiniciar e testar agora" -Icon 0xE777 -Kind Primary -OnClick {
                if (-not (Confirm-WSAction -Message "Salve seus arquivos. O computador vai reiniciar e testar a memória (10 a 30 minutos). Continuar?" -Title "Teste de memória")) { return }
                Start-WSJob -Name "Agendando o teste de memória" -ScriptBlock { Start-WSMemoryTest -RestartNow } | Out-Null
            }))
    [void]$mb.Children.Add((New-WSButton -Text "Testar no próximo reinício" -Icon 0xE823 -OnClick {
                Start-WSJob -Name "Agendando o teste de memória" -ScriptBlock { Start-WSMemoryTest } -OnComplete {
                    if (@($args[0])[-1] -eq 'scheduled') { Show-WSMessage -Message "Pronto! O teste roda automaticamente na próxima vez que o computador reiniciar." -Title "Teste de memória" | Out-Null }
                } | Out-Null
            }))
    [void]$ms.Children.Add($mb)
    $mc.Child = $ms
    [void]$body.Children.Add($mc)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Componentes" -Icon 0xE950))
    $sync.UI.HwInfo = New-WSStack
    [void]$body.Children.Add($sync.UI.HwInfo)
    Update-WSHardwarePage
}


function Update-WSBiosInfo {
    Start-WSJob -Background -Name "Lendo a BIOS" -ScriptBlock { Get-WSBiosInfo } -OnComplete {
        $b = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Version'] })[-1]
        if (-not $b -or -not $sync.UI.BiosText) { return }
        $sync.UI.BiosText.Text = "$($b.Vendor) $($b.Model): BIOS $($b.Version)" + $(if ($b.Date) { " de $($b.Date)" } else { '' })
        $age = if ($b.AgeYears -ge 3) { "BIOS com $($b.AgeYears) anos: vale conferir se há versão nova (correções de segurança, compatibilidade com memórias e processadores)." } elseif ($b.AgeYears) { "BIOS com $($b.AgeYears) ano(s)." } else { '' }
        $sync.UI.BiosNote.Text = ("Modo de inicialização: " + $(if ($b.Firmware -eq 'UEFI') { 'UEFI' } else { 'Legacy (BIOS antiga)' }) + ". " + $age).Trim()
    } | Out-Null
}

function Start-WSBiosCheck {
    Start-WSJob -Name "Procurando atualização da BIOS" -ScriptBlock { Find-WSBiosUpdate } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['SupportUrl'] })[-1]
        if (-not $r) { return }
        $sync.BiosSupportUrl = $r.SupportUrl
        $b = $r.BiosInfo
        $msg = "Placa: $($b.Board)`nBIOS atual: $($b.Version)" + $(if ($b.Date) { " de $($b.Date)" } else { '' }) + "`n`n"
        if ($r.CatalogDriver) {
            $msg += "O Windows Update tem uma BIOS/UEFI mais nova: $($r.CatalogDriver.Title) (versão $($r.CatalogDriver.Version)). Ela é instalada pelo Windows Update no próximo reinício (vá em Atualizações > Procurar).`n`n"
        } else {
            $msg += "$($r.Note)`n`n"
        }
        $msg += "Compare a versão acima com a mais nova no site oficial. Para atualizar use $($r.Tool).`n`nCuidados: não desligue o PC durante a atualização, use nobreak se tiver, e não atualize em notebook sem o carregador.`n`nAbrir a página oficial do fabricante agora?"
        if (Confirm-WSAction -Message $msg -Title "Atualização da BIOS") { Start-Process $r.SupportUrl }
    } | Out-Null
}

function Start-WSFullBackup {
    $start = [Environment]::GetFolderPath('MyDocuments')
    $folder = Select-WSFolder -Description "Escolha onde salvar o backup completo (de preferência um pendrive ou outro disco)" -Start $start
    if (-not $folder) { return }
    $dest = Join-Path $folder ("Backup_{0}_{1}" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd'))
    Start-WSJob -Name "Fazendo backup completo" -Arguments @{ Destination = $dest } -ScriptBlock { param($Destination) Backup-WSFullSystem -Destination $Destination } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['FullPath'] })[-1]
        if ($r) {
            $k = if ($r.HasKey) { "`n- a chave do Windows gravada na placa" } else { '' }
            Show-WSMessage -Message "Backup salvo em:`n$($r.FullPath)`n`n- $($r.DriverCount) drivers (pasta Drivers)`n- dados da BIOS e da placa-mãe$k`n- configuração de inicialização (BCD)`n- lista de todos os dispositivos`n`nO arquivo do chip da BIOS não pode ser lido com segurança pelo Windows; se precisar, o site do fabricante tem a BIOS original. Veja LEIA-ME.txt." -Title "Backup completo" | Out-Null
        }
    } | Out-Null
}
