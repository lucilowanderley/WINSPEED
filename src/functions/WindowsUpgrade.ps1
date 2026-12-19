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

function Start-WSWindowsUpgradeAssistant {
    <#
    .SYNOPSIS
        Baixa o Assistente de Instalação do Windows 11 (oficial da Microsoft) e abre.
        Ele instala a versão mais nova mantendo arquivos e programas.
    #>
    $ErrorActionPreference = 'Continue'
    $file = Join-Path $sync.dir 'Windows11InstallationAssistant.exe'
    Write-WSLog "Baixando o Assistente de Instalação do Windows 11 (Microsoft)..."
    Save-WSDownload -Url 'https://go.microsoft.com/fwlink/?linkid=2171764' -Path $file
    $sig = Get-AuthenticodeSignature -FilePath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Remove-Item $file -Force -ErrorAction SilentlyContinue
        throw "A assinatura digital do assistente não confere. Download descartado."
    }
    Start-Process -FilePath $file
    Write-WSLog "Assistente aberto. Siga as telas dele: a instalação mantém arquivos e programas e reinicia o PC algumas vezes." -Level OK
    return $true
}
