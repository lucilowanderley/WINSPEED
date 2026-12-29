# ============================================================================
#  Versao do Windows: compara com a ultima publicada pela Microsoft e atualiza
# ============================================================================

function Get-WSWindowsReleases {
    <#
    .SYNOPSIS
        Le a tabela oficial "Windows release health" (versoes, data e ultima build).
    #>
    param([ValidateSet('11', '10')][string]$Product = '11')
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $url = if ($Product -eq '11') { 'https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information' } else { 'https://learn.microsoft.com/en-us/windows/release-health/release-information' }
    $html = (Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 40 -ErrorAction Stop).Content
    $t0 = $html.IndexOf('<table'); $t1 = $html.IndexOf('</table>', $t0)
    if ($t0 -lt 0 -or $t1 -lt 0) { throw "Página da Microsoft mudou de formato" }
    $table = $html.Substring($t0, $t1 - $t0)
    foreach ($row in [regex]::Matches($table, '<tr[^>]*>(.*?)</tr>', 'Singleline')) {
        $cells = @([regex]::Matches($row.Groups[1].Value, '<td[^>]*>(.*?)</td>', 'Singleline') | ForEach-Object { ([regex]::Replace($_.Groups[1].Value, '<[^>]+>', '')).Trim() })
        if ($cells.Count -lt 8) { continue }
        $build = $cells[7]
        if ($build -notmatch '^(\d+)\.(\d+)$') { continue }
        $o = New-Object PSObject
        $o | Add-Member -NotePropertyName Version -NotePropertyValue $cells[0]
        $o | Add-Member -NotePropertyName Available -NotePropertyValue $cells[2]
        $o | Add-Member -NotePropertyName EndHome -NotePropertyValue $cells[3]
        $o | Add-Member -NotePropertyName Build -NotePropertyValue ([int]$Matches[1])
        $o | Add-Member -NotePropertyName Revision -NotePropertyValue ([int]$Matches[2])
        $o | Add-Member -NotePropertyName LatestBuild -NotePropertyValue $build
        $o
    }
}

function Test-WSWindows11Ready {
    <#
    .SYNOPSIS
        Confere os requisitos do Windows 11. Usa primeiro o veredito do proprio Windows
        (avaliador de compatibilidade) e completa com TPM, UEFI/Secure Boot, RAM e disco.
    #>
    $ErrorActionPreference = 'Continue'
    $issues = New-Object System.Collections.Generic.List[string]
    $verdict = $null
    try {
        $base = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\TargetVersionUpgradeExperienceIndicators'
        $k = Get-ChildItem $base -ErrorAction Stop | Sort-Object PSChildName | Select-Object -Last 1
        $p = Get-ItemProperty $k.PSPath
        if ($p.UpgEx) { $verdict = [string]$p.UpgEx }
        if ($p.RedReason -and $p.RedReason -ne 'None') {
            foreach ($r in ([string]$p.RedReason -split '\s+')) {
                $txt = switch ($r) { 'TPM' { "TPM 2.0 ausente ou desativado" } 'CpuFms' { "Processador fora da lista do Windows 11" } 'CpuModel' { "Processador fora da lista do Windows 11" } 'UefiSecureBoot' { "Inicialização segura (Secure Boot) ou UEFI desligados" } 'Memory' { "Menos de 4 GB de RAM" } 'SystemDriveSize' { "Disco do sistema menor que 64 GB" } 'SSE42' { "Processador sem SSE4.2" } 'PopCnt' { "Processador sem POPCNT" } default { $r } }
                if ($txt -and -not $issues.Contains($txt)) { $issues.Add($txt) }
            }
        }
    } catch { }
    try {
        $tpm = Get-CimInstance -Namespace root\cimv2\security\microsofttpm -ClassName Win32_Tpm -ErrorAction Stop
        if (-not $tpm -or "$($tpm.SpecVersion)" -notmatch '^2\.0') { if (-not $issues.Contains("TPM 2.0 ausente ou desativado")) { $issues.Add("TPM 2.0 ausente ou desativado") } }
    } catch { }
    if ($env:firmware_type -and $env:firmware_type -ne 'UEFI') { $issues.Add("O PC inicia no modo Legacy/BIOS (precisa de UEFI)") }
    $ram = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
    if ($ram -lt 3.8GB) { $issues.Add("Menos de 4 GB de RAM") }
    $free = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'").FreeSpace
    $space = $free -ge 20GB
    return [pscustomobject]@{ Ready = ($issues.Count -eq 0 -and $verdict -ne 'Red'); Verdict = $verdict; Issues = [string[]]$issues; FreeGB = [Math]::Round($free / 1GB); EnoughSpace = $space }
}

function Get-WSWindowsUpgradeStatus {
    <#
    .SYNOPSIS
        Diz se ha build (atualizacao mensal) ou versao (ex.: 25H2 -> 26H2) mais nova para este PC.
    #>
    $ErrorActionPreference = 'Continue'
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int]$cv.CurrentBuildNumber; $ubr = [int]$cv.UBR
    $isWin11 = $build -ge 22000
    $r = New-Object PSObject
    foreach ($n in 'Product', 'Version', 'Build', 'Current', 'Latest', 'NewVersion', 'NewVersionBuild', 'NewRevision', 'EndOfSupport', 'Ready', 'Issues', 'EnoughSpace', 'FreeGB', 'Error', 'State', 'Summary') { $r | Add-Member -NotePropertyName $n -NotePropertyValue $null }
    $r.Product = if ($isWin11) { '11' } else { '10' }
    $r.Version = [string]$cv.DisplayVersion
    $r.Build = $build
    $r.Current = "$build.$ubr"
    if ([string]$cv.EditionID -match 'LTSC|EnterpriseS|IoT') { $r.State = 'ltsc'; $r.Summary = "Edição LTSC: só recebe atualizações de segurança, sem versões novas."; return $r }
    try { $rel = @(Get-WSWindowsReleases -Product $r.Product) } catch { $r.Error = $_.Exception.Message; $r.State = 'error'; $r.Summary = "Não foi possível consultar a Microsoft agora."; return $r }
    $mine = $rel | Where-Object { $_.Build -eq $build } | Select-Object -First 1
    if ($mine) {
        $r.Latest = $mine.LatestBuild
        if ($mine.Revision -gt $ubr) { $r.NewRevision = $mine.LatestBuild }
        $r.EndOfSupport = $mine.EndHome
    }
    $myDate = if ($mine) { $mine.Available } else { '0000' }
    $newer = @($rel | Where-Object { $_.Available -gt $myDate -and $_.Build -ne $build } | Sort-Object Available -Descending)
    $ready = $null
    if ($newer.Count) {
        $r.NewVersion = $newer[0].Version
        $r.NewVersionBuild = $newer[0].LatestBuild
    }
    if (-not $isWin11) {
        $ready = Test-WSWindows11Ready
        $r.NewVersion = "Windows 11"
        $r.NewVersionBuild = $null
    } elseif ($r.NewVersion) { $ready = Test-WSWindows11Ready }
    if ($ready) { $r.Ready = $ready.Ready; $r.Issues = $ready.Issues; $r.EnoughSpace = $ready.EnoughSpace; $r.FreeGB = $ready.FreeGB }
    if ($r.NewVersion -and $r.Ready) { $r.State = 'feature'; $r.Summary = "Nova versão disponível: $($r.NewVersion)" + $(if ($r.NewVersionBuild) { " (build $($r.NewVersionBuild))" }) }
    elseif ($r.NewVersion) { $r.State = 'incompatible'; $r.Summary = "$($r.NewVersion) disponível, mas este PC não atende: " + ($r.Issues -join '; ') }
    elseif ($r.NewRevision) { $r.State = 'cumulative'; $r.Summary = "Atualização disponível: build $($r.NewRevision)" }
    else { $r.State = 'current'; $r.Summary = "Atualizado: última build da $($r.Version) ($($r.Latest))" }
    if ($r.State -eq 'incompatible' -and $r.NewRevision) { $r.Summary += ". Atualização mensal disponível: build $($r.NewRevision)" }
    return $r
}

function Install-WSWindowsUpdates {
    <#
    .SYNOPSIS
        Baixa e instala as atualizacoes de software pendentes do Windows Update
        (atualizacao cumulativa mensal, .NET, Defender), sem drivers e sem as opcionais de visualizacao.
    #>
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    Set-WSStatus -Text "Procurando atualizações do Windows" -Percent -1
    Write-WSLog "Procurando atualizações do Windows..."
    $res = $searcher.Search("IsInstalled=0 and Type='Software' and IsHidden=0")
    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $res.Updates) {
        if ($u.BrowseOnly) { continue }
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        [void]$coll.Add($u); Write-WSLog "  $($u.Title)"
    }
    if ($coll.Count -eq 0) { Write-WSLog "Nenhuma atualização pendente no Windows Update." -Level OK; return [pscustomobject]@{ Installed = 0; Total = 0; Reboot = $false; Titles = @() } }
    Set-WSStatus -Text "Baixando $($coll.Count) atualização(ões)" -Percent -1
    $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
    Set-WSStatus -Text "Instalando $($coll.Count) atualização(ões)" -Percent -1
    $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
    $out = $inst.Install()
    $ok = 0; $titles = @()
    for ($i = 0; $i -lt $coll.Count; $i++) { if ($out.GetUpdateResult($i).ResultCode -in 2, 3) { $ok++; $titles += $coll.Item($i).Title } }
    if ($out.RebootRequired) { $sync.RestartNeeded = $true }
    Write-WSLog "$ok de $($coll.Count) atualização(ões) instaladas." -Level OK
    return [pscustomobject]@{ Installed = $ok; Total = $coll.Count; Reboot = [bool]$out.RebootRequired; Titles = [string[]]$titles }
}

function Install-WSFeatureUpdateViaWU {
    <#
    .SYNOPSIS
        Tenta a versao nova pelo proprio Windows Update (caminho oficial para 25H2 -> 26H2:
        pacote de ativacao pequeno, uma reinicializacao). Usa por alguns minutos a politica
        "versao de destino" e depois remove, para nao travar o PC nessa versao.
    #>
    param([Parameter(Mandatory)][string]$Version)
    $ErrorActionPreference = 'Continue'
    $key = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $had = Get-ItemProperty $key -ErrorAction SilentlyContinue
    $result = [pscustomobject]@{ Found = $false; Installed = $false; Reboot = $false; Title = $null; Error = $null }
    try {
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        Set-ItemProperty $key -Name TargetReleaseVersion -Value 1 -Type DWord
        Set-ItemProperty $key -Name ProductVersion -Value 'Windows 11' -Type String
        Set-ItemProperty $key -Name TargetReleaseVersionInfo -Value $Version -Type String
        Set-WSStatus -Text "Procurando a versão $Version no Windows Update" -Percent -1
        Write-WSLog "Procurando a versão $Version no Windows Update (caminho oficial, mais rápido)..."
        $session = New-Object -ComObject Microsoft.Update.Session
        $session.ClientApplicationID = 'WINSPEED'
        $res = $session.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0")
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in $res.Updates) {
            if ($u.Title -match [regex]::Escape($Version) -or $u.Title -match 'Feature update|Atualiza.{1,3}o de recursos|enablement|habilita') {
                if (-not $u.EulaAccepted) { $u.AcceptEula() }
                [void]$coll.Add($u); Write-WSLog "  $($u.Title)"; $result.Title = $u.Title
            }
        }
        if ($coll.Count -eq 0) { Write-WSLog "O Windows Update ainda não oferece a $Version para este PC." -Level WARN; return $result }
        $result.Found = $true
        Set-WSStatus -Text "Baixando a versão $Version" -Percent -1
        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
        Set-WSStatus -Text "Instalando a versão $Version" -Percent -1
        $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
        $out = $inst.Install()
        $result.Installed = ($out.ResultCode -in 2, 3)
        $result.Reboot = [bool]$out.RebootRequired
        if ($result.Reboot) { $sync.RestartNeeded = $true }
        if ($result.Installed) { Write-WSLog "Versão $Version instalada pelo Windows Update. Reinicie para concluir." -Level OK }
        else { Write-WSLog "O Windows Update não conseguiu instalar (código $($out.ResultCode))." -Level WARN }
    } catch { $result.Error = $_.Exception.Message; Write-WSLog "Windows Update: $($result.Error)" -Level WARN }
    finally {
        foreach ($n in 'TargetReleaseVersion', 'ProductVersion', 'TargetReleaseVersionInfo') {
            if ($had -and $null -ne $had.$n) { Set-ItemProperty $key -Name $n -Value $had.$n } else { Remove-ItemProperty $key -Name $n -ErrorAction SilentlyContinue }
        }
    }
    return $result
}

function Test-WSPcHealthCheck {
    if (Test-Path (Join-Path $env:ProgramFiles 'PCHealthCheck\PCHealthCheck.exe')) { return $true }
    foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
        if (Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'PC Health Check|Integridade do PC' }) { return $true }
    }
    return $false
}

function Install-WSPcHealthCheck {
    <#
    .SYNOPSIS
        Instala o app "Verificacao de Integridade do PC" (Microsoft). Sem ele o Assistente de
        Instalacao do Windows 11 fica pedindo o app em loop.
    #>
    $ErrorActionPreference = 'Continue'
    $exe = Join-Path $env:ProgramFiles 'PCHealthCheck\PCHealthCheck.exe'
    if (Test-WSPcHealthCheck) { return $exe }
    $msi = Join-Path $sync.dir 'WindowsPCHealthCheckSetup.msi'
    Write-WSLog "Instalando o app Verificação de Integridade do PC (exigido pelo Assistente)..."
    Save-WSDownload -Url 'https://aka.ms/GetPCHealthCheckApp' -Path $msi
    $sig = Get-AuthenticodeSignature -FilePath $msi
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Remove-Item $msi -Force -ErrorAction SilentlyContinue
        throw "A assinatura do instalador da Verificação de Integridade do PC não confere."
    }
    $p = Invoke-WSProcess -FilePath msiexec.exe -Arguments @('/i', "`"$msi`"", '/qn', '/norestart') -Label "O instalador da Verificação de Integridade"
    Remove-Item $msi -Force -ErrorAction SilentlyContinue
    if ($p.ExitCode -notin 0, 3010, 1638) { throw "A instalação da Verificação de Integridade do PC falhou (código $($p.ExitCode))." }
    if (-not (Test-WSPcHealthCheck)) { Write-WSLog "O instalador terminou (código $($p.ExitCode)), mas o app não aparece como instalado." -Level WARN }
    Write-WSLog "Verificação de Integridade do PC instalada." -Level OK
    return $exe
}

function Start-WSWindowsUpgradeAssistant {
    <#
    .SYNOPSIS
        Baixa o Assistente de Instalação do Windows 11 (oficial da Microsoft) e abre.
        Instala antes a Verificacao de Integridade do PC, que o Assistente exige.
    #>
    $ErrorActionPreference = 'Continue'
    [void](Install-WSPcHealthCheck)
    $file = Join-Path $sync.dir 'Windows11InstallationAssistant.exe'
    Write-WSLog "Baixando o Assistente de Instalação do Windows 11 (Microsoft)..."
    Save-WSDownload -Url 'https://go.microsoft.com/fwlink/?linkid=2171764' -Path $file
    $sig = Get-AuthenticodeSignature -FilePath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Remove-Item $file -Force -ErrorAction SilentlyContinue
        throw "A assinatura digital do assistente não confere. Download descartado."
    }
    Get-Process Windows11InstallationAssistant -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath $file
    Write-WSLog "Assistente aberto. Siga as telas dele: a instalação mantém arquivos e programas e reinicia o PC algumas vezes." -Level OK
    return $true
}

# ---------------------------------------------------------------------------
#  Atualizacoes pendentes, uma a uma (escolher, priorizar corretivas, ocultar)
# ---------------------------------------------------------------------------

function Get-WSUpdateKbTypes {
    <#
    .SYNOPSIS
        Le o historico oficial de atualizacoes (release health) e marca quais KBs sao
        corretivas fora de banda (OOB) e quais sao previas opcionais (semana D).
    #>
    param([ValidateSet('11', '10')][string]$Product = '11')
    $types = @{}
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $url = if ($Product -eq '11') { 'https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information' } else { 'https://learn.microsoft.com/en-us/windows/release-health/release-information' }
        $html = (Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 40 -ErrorAction Stop).Content
        foreach ($row in [regex]::Matches($html, '<tr[^>]*>(.*?)</tr>', 'Singleline')) {
            $text = [regex]::Replace($row.Groups[1].Value, '<[^>]+>', ' ')
            $kb = [regex]::Match($row.Groups[1].Value, '(?:KB|help/)(\d{6,7})')
            if (-not $kb.Success) { continue }
            $id = 'KB' + $kb.Groups[1].Value
            if ($text -match '\bOOB\b') { $types[$id] = 'OOB' }
            elseif ($text -match '\b\d{4}-\d{2}\s+D\b' -and -not $types.ContainsKey($id)) { $types[$id] = 'Preview' }
            elseif (-not $types.ContainsKey($id)) { $types[$id] = 'Monthly' }
        }
    } catch { Write-WSLog "Não foi possível ler o histórico de atualizações da Microsoft: $($_.Exception.Message)" -Level WARN }
    return $types
}

function Get-WSPendingUpdates {
    <#
    .SYNOPSIS
        Lista as atualizacoes do Windows Update (pendentes e ocultas), com KB, tipo e prioridade.
        Prioridade: 1 corretiva fora de banda, 2 seguranca/cumulativa, 3 outras, 4 previa opcional.
    #>
    $ErrorActionPreference = 'Continue'
    $product = if ([int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber -ge 22000) { '11' } else { '10' }
    $kbTypes = Get-WSUpdateKbTypes -Product $product
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    Write-WSLog "Procurando atualizações do Windows..."
    $list = @()
    foreach ($q in "IsInstalled=0 and Type='Software' and IsHidden=0", "IsInstalled=0 and Type='Software' and IsHidden=1") {
        $res = $searcher.Search($q)
        foreach ($u in $res.Updates) {
            $kb = if ($u.KBArticleIDs.Count) { 'KB' + $u.KBArticleIDs.Item(0) } else { '' }
            $cats = @(foreach ($c in $u.Categories) { [string]$c.Name }) -join ', '
            $title = [string]$u.Title
            $kind = if ($kbTypes[$kb] -eq 'OOB' -or $title -match 'out-of-band|fora de banda|OOB') { 'OOB' }
            elseif ($kbTypes[$kb] -eq 'Preview' -or $title -match "Preview|Visualiza|Prévia") { 'Preview' }
            elseif ($cats -match "Security|Segurança|Critical|Crítica" -or $title -match 'Cumulative|Cumulativa') { 'Security' }
            elseif ($cats -match 'Definition|Defini') { 'Definition' }
            else { 'Other' }
            $prio = switch ($kind) { 'OOB' { 1 } 'Security' { 2 } 'Definition' { 3 } 'Other' { 3 } 'Preview' { 4 } }
            $o = New-Object PSObject
            $o | Add-Member -NotePropertyName Id -NotePropertyValue ([string]$u.Identity.UpdateID)
            $o | Add-Member -NotePropertyName KB -NotePropertyValue $kb
            $o | Add-Member -NotePropertyName Title -NotePropertyValue $title
            $o | Add-Member -NotePropertyName Kind -NotePropertyValue $kind
            $o | Add-Member -NotePropertyName Priority -NotePropertyValue $prio
            $o | Add-Member -NotePropertyName Categories -NotePropertyValue $cats
            $o | Add-Member -NotePropertyName SizeMB -NotePropertyValue ([Math]::Round($u.MaxDownloadSize / 1MB, 1))
            $o | Add-Member -NotePropertyName Date -NotePropertyValue $(try { ([datetime]$u.LastDeploymentChangeTime).ToString('dd/MM/yyyy') } catch { '' })
            $o | Add-Member -NotePropertyName Hidden -NotePropertyValue ([bool]$u.IsHidden)
            $o | Add-Member -NotePropertyName Optional -NotePropertyValue ([bool]$u.BrowseOnly)
            $o | Add-Member -NotePropertyName Reboot -NotePropertyValue ([int]$u.InstallationBehavior.RebootBehavior -gt 0)
            $list += $o
        }
    }
    Write-WSLog ("Atualizações encontradas: {0} pendente(s), {1} oculta(s)." -f @($list | Where-Object { -not $_.Hidden }).Count, @($list | Where-Object Hidden).Count) -Level OK
    return @($list | Sort-Object Hidden, Priority, Title)
}

function Install-WSSelectedUpdates {
    <#
    .SYNOPSIS
        Instala so as atualizacoes escolhidas, na ordem de prioridade (corretivas primeiro).
    #>
    param([Parameter(Mandatory)][string[]]$Ids)
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    Set-WSStatus -Text "Localizando as atualizações escolhidas" -Percent -1
    $res = $searcher.Search("IsInstalled=0 and Type='Software'")
    $chosen = @(foreach ($u in $res.Updates) { if ($Ids -contains [string]$u.Identity.UpdateID) { $u } })
    if ($chosen.Count -eq 0) { Write-WSLog "Nenhuma das atualizações escolhidas está mais disponível." -Level WARN; return [pscustomobject]@{ Installed = 0; Total = 0; Reboot = $false; Failed = @() } }
    # Corretivas fora de banda primeiro, uma por vez: se a cumulativa falhar, a corretiva ja entrou
    $order = @($chosen | Sort-Object @{ Expression = { if ("$($_.Title)" -match 'out-of-band|fora de banda|OOB') { 0 } else { 1 } } })
    $ok = 0; $reboot = $false; $failed = @(); $i = 0
    foreach ($u in $order) {
        $i++
        if ($u.IsHidden) { $u.IsHidden = $false }
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        [void]$coll.Add($u)
        Set-WSStatus -Text "Baixando ($i de $($order.Count)): $($u.Title)" -Percent ([int](($i - 1) / $order.Count * 100))
        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
        Set-WSStatus -Text "Instalando ($i de $($order.Count)): $($u.Title)" -Percent ([int](($i - 0.5) / $order.Count * 100))
        $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
        $r = $inst.Install()
        $code = $r.GetUpdateResult(0).ResultCode
        if ($code -in 2, 3) { $ok++; Write-WSLog "Instalada: $($u.Title)" -Level OK } else { $failed += [string]$u.Title; Write-WSLog "Falhou (código $code): $($u.Title)" -Level WARN }
        if ($r.RebootRequired) { $reboot = $true }
    }
    if ($reboot) { $sync.RestartNeeded = $true }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Installed = $ok; Total = $order.Count; Reboot = $reboot; Failed = [string[]]$failed }
}

function Set-WSUpdateHidden {
    <#
    .SYNOPSIS
        Oculta (bloqueia) ou mostra de novo atualizacoes. Oculta, o Windows nao instala sozinho.
    #>
    param([Parameter(Mandatory)][string[]]$Ids, [bool]$Hidden = $true)
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    $q = if ($Hidden) { "IsInstalled=0 and Type='Software' and IsHidden=0" } else { "IsInstalled=0 and Type='Software' and IsHidden=1" }
    $n = 0
    foreach ($u in $searcher.Search($q).Updates) {
        if ($Ids -contains [string]$u.Identity.UpdateID) {
            try { $u.IsHidden = $Hidden; $n++; Write-WSLog ("{0}: {1}" -f $(if ($Hidden) { "Bloqueada" } else { "Liberada" }), $u.Title) -Level OK }
            catch { Write-WSLog "Não foi possível alterar $($u.Title): $($_.Exception.Message)" -Level WARN }
        }
    }
    return $n
}
