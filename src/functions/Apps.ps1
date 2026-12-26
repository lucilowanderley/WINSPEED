# ============================================================================
#  Aplicativos: WinGet, Chocolatey e apps nativos (AppX)
# ============================================================================

function Test-WSWinget {
    return [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
}

function Test-WSLowMemory {
    <#
    .SYNOPSIS
        $true em PCs com 4 GB de RAM ou menos.
    #>
    if ($null -eq $sync.LowMemory) {
        $bytes = try { [double](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory } catch { 0 }
        $sync.LowMemory = ($bytes -gt 0 -and $bytes -le 4.2GB)
    }
    return [bool]$sync.LowMemory
}

function Get-WSReceivedBytes {
    $total = 0L
    try {
        foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($n.OperationalStatus -eq 'Up' -and $n.NetworkInterfaceType -ne 'Loopback') { $total += $n.GetIPStatistics().BytesReceived }
        }
    } catch { }
    return $total
}

function Invoke-WSPackageTool {
    <#
    .SYNOPSIS
        Executa o WinGet/Chocolatey, mostra o tempo na barra de status e encerra o programa se ele travar.
    .DESCRIPTION
        Espera so o proprio programa. "Start-Process -Wait" espera tambem tudo o que o instalador
        deixou aberto, e a tarefa nunca terminava.
        Travado = por StallSeconds nao escreveu nada, nao baixou nada, quase nao usou o processador
        e nao tem instalador aberto. Com um instalador aberto nunca e encerrado (ha o botao Cancelar).
    .PARAMETER Yield
        Leitura em segundo plano: desiste quando uma tarefa do usuario comeca, para nao disputar
        memoria e o WinGet com a instalacao.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$StallSeconds = 300,
        [switch]$Yield
    )
    $out = Join-Path $env:TEMP ("winspeed-saida-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $r = New-Object PSObject -Property @{ ExitCode = $null; Stalled = $false; Yielded = $false; Output = @() }
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $out
    # Sem guardar o Handle, o PowerShell 5.1 perde o codigo de saida
    [void]$p.Handle
    $started = Get-Date
    $lastChange = $started
    $nextCheck = $started
    $signature = ''
    $baseText = [string]$sync.Status.Text
    try {
        while (-not $p.WaitForExit(1000)) {
            $now = Get-Date
            if ($Yield) {
                if ($sync.Busy) { $r.Yielded = $true; break }
            } else {
                $elapsed = $now - $started
                Set-WSStatus -Text ("{0} - {1}:{2:00}" -f $baseText, [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds) -Percent $sync.Status.Percent
            }
            if ($now -lt $nextCheck) { continue }
            $nextCheck = $now.AddSeconds([Math]::Min(15, [Math]::Max(1, $StallSeconds / 4)))
            $kids = @(Get-WSChildProcesses -ParentId $p.Id | Where-Object { $_.Name -ne 'conhost.exe' })
            $cpu = try { $p.Refresh(); $p.TotalProcessorTime.TotalSeconds } catch { 0 }
            $size = try { (Get-Item -LiteralPath $out -ErrorAction Stop).Length } catch { 0 }
            $new = "{0}|{1}|{2}" -f $size, [Math]::Floor($cpu / 10), [Math]::Floor((Get-WSReceivedBytes) / 5MB)
            if ($kids.Count -or $new -ne $signature) { $signature = $new; $lastChange = $now; continue }
            if (($now - $lastChange).TotalSeconds -ge $StallSeconds) { $r.Stalled = $true; break }
        }
        if ($r.Stalled -or $r.Yielded) {
            foreach ($k in @(Get-WSChildProcesses -ParentId $p.Id)) { Stop-Process -Id $k.ProcessId -Force -ErrorAction SilentlyContinue }
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            [void]$p.WaitForExit(10000)
        } else {
            $r.ExitCode = $p.ExitCode
        }
    } finally {
        if (-not $Yield) { $sync.Status.Text = $baseText }
        $r.Output = @(Get-Content -LiteralPath $out -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '\w{3}' })
        Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
    }
    return $r
}

function Write-WSPackageFailure {
    param([string]$Tool, $Result)
    if ($Result.Stalled) { Write-WSLog "O $Tool ficou parado, sem baixar nem instalar nada, e foi encerrado." -Level WARN; return }
    Write-WSLog "O $Tool terminou com o código $($Result.ExitCode)." -Level WARN
    foreach ($l in @($Result.Output | Select-Object -Last 4)) { Write-WSLog "  $l" -Level WARN }
}

function Wait-WSWingetScan {
    <#
    .SYNOPSIS
        Espera a deteccao de apps em segundo plano soltar o WinGet (ela desiste em cerca de 1 segundo).
    #>
    $end = (Get-Date).AddSeconds(20)
    while ($sync.WingetScan -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 300 }
}

function Install-WSWinget {
    param([switch]$Force)
    if (-not $Force -and (Test-WSWinget)) { return $true }
    Write-WSLog "Instalando/reparando o WinGet..."
    Set-WSStatus -Text "Preparando o WinGet" -Percent -1
    try {
        Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop | Out-Null
    } catch { }
    if (-not $Force -and (Test-WSWinget)) { return $true }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Install-PackageProvider -Name NuGet -Force -ErrorAction Stop | Out-Null
        Install-Module -Name Microsoft.WinGet.Client -Force -AllowClobber -Scope AllUsers -ErrorAction Stop
        Import-Module Microsoft.WinGet.Client -ErrorAction Stop
        Repair-WinGetPackageManager -AllUsers -Latest -ErrorAction Stop | Out-Null
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    } catch {
        Write-WSLog "Falha ao instalar o WinGet: $($_.Exception.Message)" -Level ERROR
    }
    $ok = Test-WSWinget
    if ($ok) { Write-WSLog "WinGet pronto." -Level OK }
    return $ok
}

function Install-WSChoco {
    if (Get-Command choco.exe -ErrorAction SilentlyContinue) { return $true }
    Write-WSLog "Instalando o Chocolatey..."
    Set-WSStatus -Text "Instalando o Chocolatey" -Percent -1
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $installer = (New-Object Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1')
        & ([scriptblock]::Create($installer)) | Out-Host
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    } catch {
        Write-WSLog "Falha ao instalar o Chocolatey: $($_.Exception.Message)" -Level ERROR
    }
    return [bool](Get-Command choco.exe -ErrorAction SilentlyContinue)
}

function Invoke-WSWingetPackage {
    <#
    .SYNOPSIS
        Executa o WinGet para um pacote. Retorna $true em caso de sucesso.
    #>
    param(
        [ValidateSet('install', 'uninstall', 'upgrade')][string]$Action,
        [string]$Id
    )
    $arguments = @($Action)
    if ($Id -like 'msstore:*') {
        $arguments += @('--id', $Id.Substring(8), '--source', 'msstore')
    } else {
        $arguments += @('--id', $Id, '--exact', '--source', 'winget')
    }
    if ($Action -ne 'uninstall') { $arguments += '--accept-package-agreements' }
    $arguments += @('--accept-source-agreements', '--silent', '--disable-interactivity')
    Wait-WSWingetScan
    $r = Invoke-WSPackageTool -FilePath 'winget.exe' -Arguments $arguments
    if ($r.ExitCode -eq -1978335231) {
        # 0x8A150001 = erro interno: acontece quando outro WinGet esta aberto ao mesmo tempo
        Write-WSLog "O WinGet estava em uso. Tentando de novo..."
        Start-Sleep -Seconds 8
        $r = Invoke-WSPackageTool -FilePath 'winget.exe' -Arguments $arguments
    }
    # 0x8A15002B = nenhuma atualizacao disponivel / 0x8A150061 = ja instalado
    $okCodes = @(0, -1978335189, -1978335135, -1978335212)
    if (-not $r.Stalled -and $okCodes -contains $r.ExitCode) { return $true }
    Write-WSPackageFailure -Tool 'WinGet' -Result $r
    return $false
}

function Invoke-WSChocoPackage {
    param(
        [ValidateSet('install', 'uninstall', 'upgrade')][string]$Action,
        [string]$Id
    )
    $r = Invoke-WSPackageTool -FilePath 'choco.exe' -Arguments @($Action, $Id, '-y', '--no-progress', '--limit-output')
    if (-not $r.Stalled -and @(0, 1641, 3010) -contains $r.ExitCode) { return $true }
    Write-WSPackageFailure -Tool 'Chocolatey' -Result $r
    return $false
}

function Get-WSOfficeConfigXml {
    <#
    .SYNOPSIS
        Configuracao da Ferramenta de Implantacao do Office: Microsoft 365 so em portugues (pt-br),
        64 bits, sem Skype/Teams classico/OneDrive antigo (Groove).
    #>
    param([string]$Language = 'pt-br')
    @"
<Configuration>
  <Add OfficeClientEdition="64" Channel="Current">
    <Product ID="O365ProPlusRetail">
      <Language ID="$Language" />
      <ExcludeApp ID="Groove" />
      <ExcludeApp ID="Lync" />
    </Product>
  </Add>
  <Updates Enabled="TRUE" Channel="Current" />
  <Display Level="None" AcceptEULA="TRUE" />
  <Property Name="FORCEAPPSHUTDOWN" Value="TRUE" />
</Configuration>
"@
}

function Install-WSOffice {
    <#
    .SYNOPSIS
        Instala o Microsoft 365 so em portugues pela Ferramenta de Implantacao do Office (oficial).
        O pacote do WinGet instala em ingles e o Windows passava a mostrar dois "Office".
    #>
    param([string]$Language = 'pt-br')
    $ErrorActionPreference = 'Continue'
    $dir = Join-Path $sync.dir 'office'
    New-Item -Path $dir -ItemType Directory -Force | Out-Null
    $setup = Join-Path $dir 'setup.exe'
    Save-WSDownload -Url 'https://officecdn.microsoft.com/pr/wsus/setup.exe' -Path $setup
    $sig = Get-AuthenticodeSignature -FilePath $setup
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Remove-Item $setup -Force -ErrorAction SilentlyContinue
        throw "A assinatura da Ferramenta de Implantação do Office não confere."
    }
    $cfg = Join-Path $dir 'office-pt-br.xml'
    [IO.File]::WriteAllText($cfg, (Get-WSOfficeConfigXml -Language $Language), (New-Object System.Text.UTF8Encoding($false)))
    Write-WSLog "Instalando o Microsoft 365 só em $Language (pode levar de 10 a 30 minutos)..."
    $p = Start-Process -FilePath $setup -ArgumentList @('/configure', "`"$cfg`"") -WorkingDirectory $dir -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0) { Write-WSLog "A instalação do Office terminou com código $($p.ExitCode)." -Level WARN; return $false }
    return $true
}

function Invoke-WSApps {
    <#
    .SYNOPSIS
        Instala, atualiza ou desinstala os aplicativos selecionados.
    #>
    param(
        [string[]]$Keys,
        [ValidateSet('install', 'uninstall')][string]$Action = 'install',
        [ValidateSet('winget', 'choco')][string]$Manager = 'winget'
    )
    $keys = @($Keys | Where-Object { $_ })
    if ($keys.Count -eq 0) { return }
    $needsWinget = ($Manager -eq 'winget') -or @($keys | Where-Object { $sync.configs.apps.$_.choco -in @('na', '', $null) }).Count -gt 0
    if ($Manager -eq 'choco' -and -not (Install-WSChoco)) { $Manager = 'winget'; $needsWinget = $true }
    if ($needsWinget -and -not (Install-WSWinget)) {
        Write-WSLog "O WinGet não está disponível. Instale o 'Instalador de Aplicativo' pela Microsoft Store." -Level ERROR
        return
    }
    $ok = New-Object System.Collections.ArrayList
    $fail = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($key in $keys) {
        $i++
        $app = $sync.configs.apps.$key
        if (-not $app) { continue }
        $verb = if ($Action -eq 'install') { 'Instalando' } else { 'Desinstalando' }
        Set-WSStatus -Text "$verb $($app.name) ($i de $($keys.Count))" -Percent ([int](($i - 1) / $keys.Count * 100))
        Write-WSLog "$verb $($app.name)..."
        $useChoco = ($Manager -eq 'choco') -and $app.choco -and ($app.choco -ne 'na')
        try {
            if ($key -eq 'office' -and $Action -eq 'install') {
                $result = Install-WSOffice
            } elseif ($useChoco) {
                $result = Invoke-WSChocoPackage -Action $Action -Id $app.choco
            } else {
                $result = Invoke-WSWingetPackage -Action $Action -Id $app.winget
                # Plano B em PCs com pouca memoria, onde o WinGet pode travar ou falhar
                if (-not $result -and $Action -eq 'install' -and $app.choco -and $app.choco -ne 'na' -and -not $sync.Cancelling -and (Test-WSLowMemory)) {
                    Write-WSLog "Tentando instalar $($app.name) pelo Chocolatey..."
                    if (Install-WSChoco) { $result = Invoke-WSChocoPackage -Action install -Id $app.choco }
                }
            }
        } catch {
            $result = $false
            Write-WSLog $_.Exception.Message -Level WARN
        }
        if ($result) {
            [void]$ok.Add($app.name)
            Write-WSLog "$($app.name): OK" -Level OK
        } else {
            [void]$fail.Add($app.name)
            Write-WSLog "$($app.name): falhou" -Level WARN
        }
    }
    Set-WSStatus -Percent 100
    Write-WSLog ("Resumo: {0} com sucesso, {1} com falha." -f $ok.Count, $fail.Count) -Level $(if ($fail.Count) { 'WARN' } else { 'OK' })
    if ($fail.Count) { Write-WSLog ("Falharam: " + ($fail -join ', ')) -Level WARN }
    return [pscustomobject]@{ Ok = @($ok); Failed = @($fail) }
}

function Update-WSAllApps {
    param([ValidateSet('winget', 'choco')][string]$Manager = 'winget')
    if ($Manager -eq 'choco') {
        if (-not (Install-WSChoco)) { return }
        $r = Invoke-WSPackageTool -FilePath 'choco.exe' -Arguments @('upgrade', 'all', '-y', '--no-progress')
        if ($r.Stalled -or @(0, 1641, 3010) -notcontains $r.ExitCode) { Write-WSPackageFailure -Tool 'Chocolatey' -Result $r }
        return
    }
    if (-not (Install-WSWinget)) { return }
    Write-WSLog "Atualizando todos os aplicativos com o WinGet..."
    Wait-WSWingetScan
    $r = Invoke-WSPackageTool -FilePath 'winget.exe' -Arguments @('upgrade', '--all', '--include-unknown', '--accept-package-agreements', '--accept-source-agreements', '--silent', '--disable-interactivity')
    if ($r.Stalled -or $r.ExitCode -ne 0) { Write-WSPackageFailure -Tool 'WinGet' -Result $r }
}

function Get-WSInstalledApps {
    <#
    .SYNOPSIS
        Retorna as chaves (apps.json) dos aplicativos ja instalados, usando "winget export".
    #>
    param([switch]$Yield)
    if (-not (Install-WSWinget)) { return @() }
    $file = Join-Path $env:TEMP ("winspeed-export-{0}.json" -f [guid]::NewGuid().ToString('N'))
    $sync.WingetScan = $true
    try { [void](Invoke-WSPackageTool -FilePath 'winget.exe' -Arguments @('export', '-o', "`"$file`"", '--accept-source-agreements', '--disable-interactivity') -Yield:$Yield) }
    finally { $sync.WingetScan = $false }
    $ids = @{}
    if (Test-Path $file) {
        $data = Get-Content $file -Raw | ConvertFrom-Json
        foreach ($source in $data.Sources) {
            $prefix = if ($source.SourceDetails.Name -eq 'msstore') { 'msstore:' } else { '' }
            foreach ($pkg in $source.Packages) { $ids[($prefix + $pkg.PackageIdentifier).ToLowerInvariant()] = $true }
        }
        Remove-Item $file -Force -ErrorAction SilentlyContinue
    }
    $installed = foreach ($item in Get-WSItems $sync.configs.apps) {
        if ($item.Value.winget -and $ids.ContainsKey($item.Value.winget.ToLowerInvariant())) { $item.Key }
    }
    return @($installed)
}

# ---------------------------------------------------------------------------
#  Apps nativos do Windows (AppX)
# ---------------------------------------------------------------------------

function Remove-WSAppx {
    param([string]$Name)
    Write-WSLog "Removendo $Name..."
    $packages = Get-AppxPackage -Name "*$Name*" -AllUsers -ErrorAction SilentlyContinue | Sort-Object PackageFullName -Unique
    foreach ($pkg in $packages) {
        try {
            Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop
        } catch {
            try { Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop } catch {
                Write-WSLog "Não foi possível remover $($pkg.Name): $($_.Exception.Message)" -Level WARN
            }
        }
    }
}

function Remove-WSProvisionedAppx {
    <#
    .SYNOPSIS
        Remove pacotes provisionados para que nao voltem em novos usuarios.
    #>
    param([string[]]$PackageList)
    if (-not $PackageList) { return }
    $command = {
        $provisioned = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
        foreach ($name in $args) {
            $provisioned | Where-Object DisplayName -Like "*$name*" | ForEach-Object {
                try { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction Stop | Out-Null } catch { }
            }
        }
    }
    # O modulo Appx funciona melhor no Windows PowerShell 5.1
    powershell.exe -NoProfile -NonInteractive -Command $command -args $PackageList 2>&1 | Out-Null
}

function Remove-WSAppxList {
    param([string[]]$Keys)
    $keys = @($Keys | Where-Object { $_ })
    $i = 0
    $names = New-Object System.Collections.ArrayList
    foreach ($key in $keys) {
        $i++
        $item = $sync.configs.appx.items.$key
        Set-WSStatus -Text "Removendo $($item.name) ($i de $($keys.Count))" -Percent ([int](($i - 1) / $keys.Count * 100))
        Remove-WSAppx -Name $item.packageId
        [void]$names.Add($item.packageId)
    }
    Set-WSStatus -Text "Removendo pacotes provisionados" -Percent -1
    Remove-WSProvisionedAppx -PackageList $names
}

function Install-WSAppxList {
    param([string[]]$Keys)
    if (-not (Install-WSWinget)) { return }
    $keys = @($Keys | Where-Object { $_ })
    $i = 0
    foreach ($key in $keys) {
        $i++
        $item = $sync.configs.appx.items.$key
        Set-WSStatus -Text "Reinstalando $($item.name) ($i de $($keys.Count))" -Percent ([int](($i - 1) / $keys.Count * 100))
        if ($item.storeId) {
            $ok = Invoke-WSWingetPackage -Action install -Id "msstore:$($item.storeId)"
            if ($ok) { Write-WSLog "$($item.name) reinstalado." -Level OK } else { Write-WSLog "Falha ao reinstalar $($item.name)." -Level WARN }
        }
    }
}

function Get-WSInstalledAppx {
    $installed = @{}
    foreach ($pkg in (Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue)) { $installed[$pkg.Name.ToLowerInvariant()] = $true }
    $result = @{}
    foreach ($item in Get-WSItems $sync.configs.appx.items) {
        $id = $item.Value.packageId.ToLowerInvariant()
        $result[$item.Key] = [bool]($installed.Keys | Where-Object { $_ -like "*$id*" } | Select-Object -First 1)
    }
    return $result
}

# ---------------------------------------------------------------------------
#  Todos os programas instalados (registro do Windows), dentro ou fora do catalogo
# ---------------------------------------------------------------------------

function Get-WSInstalledPrograms {
    <#
    .SYNOPSIS
        Lista os programas de "Aplicativos instalados" (chaves Uninstall do registro).
    #>
    $paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $seen = @{}
    $list = foreach ($p in $paths) {
        foreach ($e in (Get-ItemProperty -Path $p -ErrorAction SilentlyContinue)) {
            $n = [string]$e.DisplayName
            if (-not $n -or $e.SystemComponent -eq 1 -or $e.ParentKeyName -or $e.ReleaseType -match 'Update|Hotfix' -or $n -match '^(Security Update|Update for|Hotfix)') { continue }
            if (-not $e.UninstallString -and -not $e.QuietUninstallString) { continue }
            $k = ($n + '|' + $e.DisplayVersion).ToLowerInvariant()
            if ($seen.ContainsKey($k)) { continue }
            $seen[$k] = $true
            $o = New-Object PSObject
            $o | Add-Member NoteProperty Name $n.Trim()
            $o | Add-Member NoteProperty Version ([string]$e.DisplayVersion)
            $o | Add-Member NoteProperty Publisher ([string]$e.Publisher)
            $o | Add-Member NoteProperty SizeMB $(if ($e.EstimatedSize) { [Math]::Round([double]$e.EstimatedSize / 1024) } else { $null })
            $o | Add-Member NoteProperty Uninstall ([string]$e.UninstallString)
            $o | Add-Member NoteProperty QuietUninstall ([string]$e.QuietUninstallString)
            $o
        }
    }
    return @($list | Sort-Object Name)
}

function Get-WSAppInventory {
    <#
    .SYNOPSIS
        Detecta os apps do catalogo instalados (WinGet + nome no registro) e lista os demais programas.
    .PARAMETER Quick
        So o registro do Windows, sem abrir o WinGet.
    #>
    param([switch]$Quick)
    $catalog = @()
    try { if (-not $Quick -and -not $sync.Busy -and (Test-WSWinget)) { $catalog = @(Get-WSInstalledApps -Yield) } } catch { }
    $programs = @(Get-WSInstalledPrograms)
    $names = @($programs | ForEach-Object { $_.Name.ToLowerInvariant() })
    $matched = @{}
    foreach ($item in Get-WSItems $sync.configs.apps) {
        $an = ([string]$item.Value.name).ToLowerInvariant()
        if ($catalog -contains $item.Key) { $matched[$an] = $true; continue }
        if ($an.Length -ge 4 -and ($names | Where-Object { $_ -eq $an -or $_.StartsWith("$an ") } | Select-Object -First 1)) {
            $catalog += $item.Key; $matched[$an] = $true
        }
    }
    $catNames = @(Get-WSItems $sync.configs.apps | Where-Object { $catalog -contains $_.Key } | ForEach-Object { ([string]$_.Value.name).ToLowerInvariant() })
    $others = @($programs | Where-Object { $n = $_.Name.ToLowerInvariant(); -not ($catNames | Where-Object { $n -eq $_ -or $n.StartsWith("$_ ") }) })
    $o = New-Object PSObject
    $o | Add-Member NoteProperty CatalogInstalled ([string[]]@($catalog | Select-Object -Unique))
    $o | Add-Member NoteProperty OtherPrograms $others
    Write-WSLog ("Detectados: {0} app(s) do catálogo e {1} outro(s) programa(s) instalados." -f @($catalog | Select-Object -Unique).Count, $others.Count) -Level OK
    return $o
}

function Uninstall-WSProgram {
    <#
    .SYNOPSIS
        Desinstala um programa pelo comando registrado (silencioso quando o programa oferece).
    #>
    param([Parameter(Mandatory)][string]$Name, [string]$Uninstall, [string]$QuietUninstall)
    $ErrorActionPreference = 'Continue'
    $cmd = if ($QuietUninstall) { $QuietUninstall } else { $Uninstall }
    if (-not $cmd) { Write-WSLog "$Name não tem desinstalador registrado." -Level WARN; return $false }
    if ($cmd -match 'msiexec(\.exe)?\s+/[IX]\s*(\{[0-9A-Fa-f-]+\})') { $cmd = "msiexec.exe /X $($Matches[2]) /qb /norestart" }
    Write-WSLog "Desinstalando $Name..."
    $p = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', "`"$cmd`"" -Wait -PassThru -WindowStyle Normal
    $ok = $p.ExitCode -in 0, 3010, 1605, 1641
    if ($ok) { Write-WSLog "$Name desinstalado." -Level OK } else { Write-WSLog "O desinstalador de $Name terminou com código $($p.ExitCode)." -Level WARN }
    return $ok
}
