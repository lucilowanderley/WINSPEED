<#
    WINSPEED - Otimizador do Windows em Portugues do Brasil
    Versao: 26.12.29
    https://github.com/lucilowanderley/WINSPEED

    Inspirado no WinUtil (Chris Titus Tech), licenca MIT.
    Este arquivo e gerado por Compile.ps1. Nao edite manualmente:
    altere os arquivos em src/, config/ e xaml/ e compile novamente.
#>
param(
    # Caminho de um arquivo .json exportado pelo WINSPEED
    [string]$Config,
    # Aplica o arquivo de -Config sem abrir a interface
    [switch]$Run
)

$WSVersion = '26.12.29'
$WSUrl = 'https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/winspeed.ps1'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# Elevacao: o WINSPEED precisa rodar como administrador
# ---------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "O WINSPEED precisa de permiss$([char]0x00F5)es de administrador. Reabrindo como administrador..." -ForegroundColor Yellow
    $extra = @()
    if ($Config) { $extra += "-Config '$($Config -replace "'", "''")'" }
    if ($Run) { $extra += '-Run' }
    if ($PSCommandPath) {
        $command = "& '$($PSCommandPath -replace "'", "''")' $($extra -join ' ')"
    } else {
        $command = "& ([ScriptBlock]::Create((Invoke-RestMethod '$WSUrl'))) $($extra -join ' ')"
    }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $shell = (Get-Process -Id $PID).Path
    try {
        $style = if ($Run) { 'Normal' } else { 'Minimized' }
        Start-Process -FilePath $shell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded" -Verb RunAs -WindowStyle $style
    } catch {
        Write-Host "N$([char]0x00E3)o foi poss$([char]0x00ED)vel obter permiss$([char]0x00E3)o de administrador: $($_.Exception.Message)" -ForegroundColor Red
    }
    break
}

# WPF exige uma thread STA
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA' -and -not $Run) {
    Write-Host "Reiniciando o PowerShell em modo STA..." -ForegroundColor Yellow
    $extra = @()
    if ($Config) { $extra += "-Config '$($Config -replace "'", "''")'" }
    $command = if ($PSCommandPath) { "& '$($PSCommandPath -replace "'", "''")' $($extra -join ' ')" } else { "& ([ScriptBlock]::Create((Invoke-RestMethod '$WSUrl'))) $($extra -join ' ')" }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList "-STA -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded" -WindowStyle Minimized
    break
}

# ---------------------------------------------------------------------------
# Estado compartilhado entre a interface e as tarefas em segundo plano
# ---------------------------------------------------------------------------
$sync = [Hashtable]::Synchronized(@{})
$sync.version = $WSVersion
$sync.configs = @{}
$sync.dir = Join-Path $env:LOCALAPPDATA 'WINSPEED'
$sync.ScriptDir = if ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { $null }
$sync.Url = $WSUrl
$sync.logDir = Join-Path $sync.dir 'logs'
$sync.logFile = Join-Path $sync.logDir ("winspeed-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))
$sync.LogQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$sync.LogText = New-Object System.Text.StringBuilder
$sync.Status = [Hashtable]::Synchronized(@{ Text = 'Pronto'; Percent = -2; State = 'idle' })
$sync.Jobs = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
$sync.UI = @{}
$sync.Controls = @{}
$sync.Busy = $false
$sync.PackageManager = 'winget'

foreach ($folder in @($sync.dir, $sync.logDir)) {
    if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
}

$Host.UI.RawUI.WindowTitle = "WINSPEED $WSVersion (Administrador)"
Write-Host ''
Write-Host '  __        _____ _   _ ____  ____  _____ _____ ____  ' -ForegroundColor Cyan
Write-Host '  \ \      / /_ _| \ | / ___||  _ \| ____| ____|  _ \ ' -ForegroundColor Cyan
Write-Host '   \ \ /\ / / | ||  \| \___ \| |_) |  _| |  _| | | | |' -ForegroundColor Blue
Write-Host '    \ V  V /  | || |\  |___) |  __/| |___| |___| |_| |' -ForegroundColor Blue
Write-Host '     \_/\_/  |___|_| \_|____/|_|   |_____|_____|____/ ' -ForegroundColor Magenta
Write-Host ''
Write-Host "  Otimizador do Windows em portugu$([char]0x00EA)s - vers$([char]0x00E3)o $WSVersion" -ForegroundColor Gray
Write-Host "  N$([char]0x00E3)o feche esta janela: ela mostra o andamento das tarefas." -ForegroundColor DarkGray
Write-Host ''


#region Apps.ps1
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
        Executa o WinGet/Chocolatey e encerra o programa se ele travar.
    .DESCRIPTION
        Travado = por StallSeconds nao escreveu nada, nao baixou nada, quase nao usou o processador
        nem o disco e nao tem instalador aberto. Com um instalador aberto o limite e InstallerStallSeconds.
    .PARAMETER Yield
        Leitura em segundo plano: desiste quando uma tarefa do usuario comeca, para nao disputar
        memoria e o WinGet com a instalacao.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$StallSeconds = 300,
        [int]$InstallerStallSeconds = 900,
        [switch]$Yield
    )
    $base = Join-Path $env:TEMP ("winspeed-saida-{0}" -f [guid]::NewGuid().ToString('N'))
    $out = "$base.txt"; $err = "$base.erro.txt"
    $r = New-Object PSObject -Property @{ ExitCode = $null; Stalled = $false; Yielded = $false; Output = @() }
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err -ErrorAction Stop
    # Sem guardar o Handle, o PowerShell 5.1 perde o codigo de saida
    [void]$p.Handle
    try {
        $how = Wait-WSProcess -Process $p -AloneSeconds $StallSeconds -IdleSeconds ([Math]::Max($StallSeconds, $InstallerStallSeconds)) -OutputFile $out -Label "O instalador" -Yield:$Yield
        $r.Stalled = $how -eq 'stalled'
        $r.Yielded = $how -eq 'yielded'
        if ($how -eq 'exited') { $r.ExitCode = $p.ExitCode }
    } finally {
        $r.Output = @(Get-Content -LiteralPath $out, $err -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '\w{3}' })
        Remove-Item -LiteralPath $out, $err -Force -ErrorAction SilentlyContinue
    }
    return $r
}

function Write-WSPackageFailure {
    param([string]$Tool, $Result)
    if ($Result.Stalled) { Write-WSLog "O $Tool ficou parado, sem baixar nem instalar nada, e foi encerrado." -Level WARN; return }
    Write-WSLog "O $Tool terminou com o c$([char]0x00F3)digo $($Result.ExitCode)." -Level WARN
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
        Invoke-WSLimited -TimeoutSeconds 90 -ScriptBlock { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop } | Out-Null
    } catch { }
    if (-not $Force -and (Test-WSWinget)) { return $true }
    try {
        Invoke-WSLimited -TimeoutSeconds 900 -Label "A instala$([char]0x00E7)$([char]0x00E3)o do WinGet" -ScriptBlock {
            $ProgressPreference = 'SilentlyContinue'
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            Install-PackageProvider -Name NuGet -Force -ErrorAction Stop | Out-Null
            Install-Module -Name Microsoft.WinGet.Client -Force -AllowClobber -Scope AllUsers -ErrorAction Stop
            Import-Module Microsoft.WinGet.Client -ErrorAction Stop
            Repair-WinGetPackageManager -AllUsers -Latest -ErrorAction Stop | Out-Null
        } | Out-Null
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
        Invoke-WSLimited -TimeoutSeconds 600 -Label "A instala$([char]0x00E7)$([char]0x00E3)o do Chocolatey" -ScriptBlock {
            $ProgressPreference = 'SilentlyContinue'
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $installer = (New-Object Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1')
            & ([scriptblock]::Create($installer))
        } | Out-Null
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
        throw "A assinatura da Ferramenta de Implanta$([char]0x00E7)$([char]0x00E3)o do Office n$([char]0x00E3)o confere."
    }
    $cfg = Join-Path $dir 'office-pt-br.xml'
    [IO.File]::WriteAllText($cfg, (Get-WSOfficeConfigXml -Language $Language), (New-Object System.Text.UTF8Encoding($false)))
    Write-WSLog "Instalando o Microsoft 365 s$([char]0x00F3) em $Language (pode levar de 10 a 30 minutos)..."
    $p = Invoke-WSProcess -FilePath $setup -Arguments @('/configure', "`"$cfg`"") -WorkingDirectory $dir -IdleSeconds 1800 -Label "O instalador do Office"
    if ($p.Stalled) { return $false }
    if ($p.ExitCode -ne 0) { Write-WSLog "A instala$([char]0x00E7)$([char]0x00E3)o do Office terminou com c$([char]0x00F3)digo $($p.ExitCode)." -Level WARN; return $false }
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
        Write-WSLog "O WinGet n$([char]0x00E3)o est$([char]0x00E1) dispon$([char]0x00ED)vel. Instale o 'Instalador de Aplicativo' pela Microsoft Store." -Level ERROR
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
    $packages = @(Get-AppxPackage -Name "*$Name*" -AllUsers -ErrorAction SilentlyContinue | Sort-Object PackageFullName -Unique)
    if ($packages.Count -eq 0) { return }
    # O servico de apps do Windows as vezes nao responde: um pacote preso nao pode parar os outros
    try {
        $errors = Invoke-WSLimited -TimeoutSeconds 240 -Label "A remo$([char]0x00E7)$([char]0x00E3)o de $Name" -ArgumentList (, [string[]]@($packages | ForEach-Object PackageFullName)) -ScriptBlock {
            param([string[]]$FullNames)
            $ProgressPreference = 'SilentlyContinue'
            foreach ($n in $FullNames) {
                try { Remove-AppxPackage -Package $n -AllUsers -ErrorAction Stop } catch {
                    try { Remove-AppxPackage -Package $n -ErrorAction Stop } catch { "${n}: $($_.Exception.Message)" }
                }
            }
        }
        foreach ($e in @($errors)) { if ($e) { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel remover $e" -Level WARN } }
    } catch { Write-WSLog $_.Exception.Message -Level WARN }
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
    Write-WSLog ("Detectados: {0} app(s) do cat$([char]0x00E1)logo e {1} outro(s) programa(s) instalados." -f @($catalog | Select-Object -Unique).Count, $others.Count) -Level OK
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
    if (-not $cmd) { Write-WSLog "$Name n$([char]0x00E3)o tem desinstalador registrado." -Level WARN; return $false }
    if ($cmd -match 'msiexec(\.exe)?\s+/[IX]\s*(\{[0-9A-Fa-f-]+\})') { $cmd = "msiexec.exe /X $($Matches[2]) /qb /norestart" }
    Write-WSLog "Desinstalando $Name..."
    # Pode ter janela esperando o usuario: nunca e encerrado sozinho, mas avisa se ficar parado
    $p = Invoke-WSProcess -FilePath 'cmd.exe' -Arguments @('/c', "`"$cmd`"") -WindowStyle Normal -IdleSeconds 0 -Label "O desinstalador de $Name" -FollowUninstaller
    $ok = $p.ExitCode -in 0, 3010, 1605, 1641
    if ($ok) { Write-WSLog "$Name desinstalado." -Level OK } else { Write-WSLog "O desinstalador de $Name terminou com c$([char]0x00F3)digo $($p.ExitCode)." -Level WARN }
    return $ok
}

#endregion

#region Boot.ps1
# ============================================================================
#  Inicializacao do Windows: onde esta o boot, verificacao antes do upgrade
#  e "Corrigir inicializacao" (bcdboot no proprio disco do Windows)
# ============================================================================

function Get-WSEfiGuid { '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }

function Get-WSBootLayout {
    <#
    .SYNOPSIS
        Em qual disco esta o Windows e em qual esta a particao de inicializacao.
    #>
    $winPart = Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction Stop
    $winDisk = Get-Disk -Number $winPart.DiskNumber
    $uefi = ($env:firmware_type -eq 'UEFI')
    $all = @(Get-Partition -ErrorAction SilentlyContinue)
    $boot = if ($uefi) { @($all | Where-Object { $_.GptType -eq (Get-WSEfiGuid) }) } else { @($all | Where-Object { $_.IsActive }) }
    # A particao que o Windows usou para iniciar (IsSystem) tem prioridade
    $sys = @($all | Where-Object { $_.IsSystem }) | Select-Object -First 1
    if (-not $sys) { $sys = $boot | Select-Object -First 1 }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Uefi $uefi
    $o | Add-Member NoteProperty WindowsDisk ([int]$winPart.DiskNumber)
    $o | Add-Member NoteProperty WindowsDiskName ([string]$winDisk.FriendlyName).Trim()
    $o | Add-Member NoteProperty PartitionStyle ([string]$winDisk.PartitionStyle)
    $o | Add-Member NoteProperty BootDisk $(if ($sys) { [int]$sys.DiskNumber } else { -1 })
    $o | Add-Member NoteProperty BootDiskName $(if ($sys) { ([string](Get-Disk -Number $sys.DiskNumber).FriendlyName).Trim() } else { '' })
    $o | Add-Member NoteProperty BootOnWindowsDisk ($sys -and $sys.DiskNumber -eq $winPart.DiskNumber)
    $o | Add-Member NoteProperty LocalBootPartition (@($boot | Where-Object { $_.DiskNumber -eq $winPart.DiskNumber }) | Select-Object -First 1)
    return $o
}

function Test-WSUpgradeSafety {
    <#
    .SYNOPSIS
        Confere riscos antes de atualizar a versao do Windows. Itens com Level block impedem o upgrade.
    #>
    $items = New-Object System.Collections.Generic.List[object]
    $add = { param($l, $t) $items.Add([pscustomobject]@{ Level = $l; Text = $t }) }
    $lay = $null
    try { $lay = Get-WSBootLayout } catch { & $add 'warn' "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler as parti$([char]0x00E7)$([char]0x00F5)es de inicializa$([char]0x00E7)$([char]0x00E3)o." }
    $disks = @()
    try { $disks = @(Get-WSDiskHealth) } catch { }
    if ($lay) {
        if (-not $lay.BootOnWindowsDisk -and $lay.BootDisk -ge 0) {
            $bd = $disks | Where-Object { $_.Number -eq $lay.BootDisk } | Select-Object -First 1
            $lvl = if ($bd -and $bd.State -eq 'bad') { 'block' } else { 'warn' }
            & $add $lvl "A inicializa$([char]0x00E7)$([char]0x00E3)o do Windows est$([char]0x00E1) no disco $($lay.BootDisk) ($($lay.BootDiskName)), n$([char]0x00E3)o no disco do Windows ($($lay.WindowsDiskName)). Se esse disco falhar ou for desligado, o PC n$([char]0x00E3)o inicia (erros 0xc00000e9 / 0xc000000e). Use 'Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o' antes do upgrade." + $(if ($lvl -eq 'block') { " Esse disco est$([char]0x00E1) com problema." } else { '' })
        }
    }
    $winDisk = if ($lay) { $disks | Where-Object { $_.Number -eq $lay.WindowsDisk } | Select-Object -First 1 } else { $null }
    if ($winDisk -and $winDisk.State -eq 'bad') { & $add 'block' "O disco do Windows ($($winDisk.Name)) est$([char]0x00E1) com problema: $($winDisk.Reasons). Copie seus arquivos e troque o disco antes de atualizar." }
    foreach ($d in $disks) {
        if ($lay -and $d.Number -eq $lay.WindowsDisk) { continue }
        if ($d.Bus -eq 'USB') { & $add 'warn' "Desconecte o disco USB $($d.Name) ($(@($d.Volumes) -join ' ')) durante a atualiza$([char]0x00E7)$([char]0x00E3)o: o instalador pode gravar a inicializa$([char]0x00E7)$([char]0x00E3)o nele." }
        elseif ($d.State -eq 'bad') { & $add 'warn' "O disco $($d.Name) ($(@($d.Volumes) -join ' ')) est$([char]0x00E1) com problema. Se poss$([char]0x00ED)vel, desconecte-o durante a atualiza$([char]0x00E7)$([char]0x00E3)o." }
    }
    $free = (Get-PSDrive $env:SystemDrive[0] -ErrorAction SilentlyContinue).Free
    if ($free -and $free -lt 20GB) { & $add 'block' ("S$([char]0x00F3) h$([char]0x00E1) {0:N1} GB livres no {1}. A atualiza$([char]0x00E7)$([char]0x00E3)o precisa de uns 20 GB: fa$([char]0x00E7)a a Limpeza antes." -f ($free / 1GB), $env:SystemDrive) }
    try { if (Test-WSPendingReboot) { & $add 'warn' "H$([char]0x00E1) um rein$([char]0x00ED)cio pendente. Reinicie o PC antes de come$([char]0x00E7)ar o upgrade." } } catch { }
    & $add 'info' "Um ponto de restaura$([char]0x00E7)$([char]0x00E3)o ser$([char]0x00E1) criado antes de abrir o instalador."
    return $items.ToArray()
}

function Repair-WSBoot {
    <#
    .SYNOPSIS
        Cria/recria os arquivos de inicializacao no proprio disco do Windows (bcdboot),
        para o PC iniciar mesmo sem os outros discos.
    .PARAMETER AllowShrink
        Em UEFI sem particao EFI no disco do Windows: encolhe o C: em 500 MB para criar uma.
    #>
    param([switch]$AllowShrink)
    $ErrorActionPreference = 'Continue'
    $lay = Get-WSBootLayout
    $win = Join-Path $env:SystemDrive 'Windows'
    $steps = New-Object System.Collections.Generic.List[string]
    $ok = $false
    if ($lay.Uefi) {
        $efi = $lay.LocalBootPartition
        if (-not $efi) {
            if (-not $AllowShrink) {
                return [pscustomobject]@{ BootFixed = $false; NeedShrink = $true; Steps = [string[]]@("O disco do Windows n$([char]0x00E3)o tem parti$([char]0x00E7)$([char]0x00E3)o EFI pr$([char]0x00F3)pria. $([char]0x00C9) preciso encolher o $env:SystemDrive em 500 MB para criar uma.") }
            }
            Set-WSStatus -Text "Criando a parti$([char]0x00E7)$([char]0x00E3)o de inicializa$([char]0x00E7)$([char]0x00E3)o" -Percent 30
            $cp = Get-Partition -DriveLetter $env:SystemDrive[0]
            Resize-Partition -DiskNumber $cp.DiskNumber -PartitionNumber $cp.PartitionNumber -Size ($cp.Size - 500MB) -ErrorAction Stop
            $efi = New-Partition -DiskNumber $cp.DiskNumber -Size 300MB -GptType (Get-WSEfiGuid) -ErrorAction Stop
            & format.com "$($efi.AccessPaths[0])" /FS:FAT32 /Q /Y 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) {
                $tmpL = (Get-WSFreeLetter)
                Add-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${tmpL}:\"
                & format.com "${tmpL}:" /FS:FAT32 /Q /Y 2>&1 | Out-Null
                Remove-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${tmpL}:\" -ErrorAction SilentlyContinue
            }
            $steps.Add("Parti$([char]0x00E7)$([char]0x00E3)o EFI de 300 MB criada no disco do Windows.")
        }
        $letter = Get-WSFreeLetter
        Add-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${letter}:\" -ErrorAction Stop
        try {
            Set-WSStatus -Text "Gravando a inicializa$([char]0x00E7)$([char]0x00E3)o (bcdboot)" -Percent 70
            $out = & bcdboot.exe $win /s "${letter}:" /f UEFI 2>&1
            $ok = ($LASTEXITCODE -eq 0)
            foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
        } finally { Remove-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${letter}:\" -ErrorAction SilentlyContinue }
        if ($ok) { $steps.Add("Arquivos de inicializa$([char]0x00E7)$([char]0x00E3)o UEFI gravados no disco do Windows ($($lay.WindowsDiskName)).") }
    } else {
        # Legacy/MBR: usa a particao ativa do disco do Windows ou o proprio C:
        $target = $lay.LocalBootPartition
        if (-not $target) { $target = Get-Partition -DriveLetter $env:SystemDrive[0] }
        $letter = if ($target.DriveLetter -and [string]$target.DriveLetter -ne "`0") { [string]$target.DriveLetter } else { $null }
        $added = $false
        if (-not $letter) {
            $letter = Get-WSFreeLetter
            Add-PartitionAccessPath -DiskNumber $target.DiskNumber -PartitionNumber $target.PartitionNumber -AccessPath "${letter}:\" -ErrorAction Stop
            $added = $true
        }
        try {
            Set-WSStatus -Text "Gravando a inicializa$([char]0x00E7)$([char]0x00E3)o (bcdboot)" -Percent 60
            $out = & bcdboot.exe $win /s "${letter}:" /f BIOS 2>&1
            $ok = ($LASTEXITCODE -eq 0)
            foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
            if ($ok -and $lay.PartitionStyle -match 'MBR|1') {
                Set-Partition -DiskNumber $target.DiskNumber -PartitionNumber $target.PartitionNumber -IsActive $true -ErrorAction SilentlyContinue
                & bootsect.exe /nt60 "${letter}:" /mbr 2>&1 | Out-Null
            }
        } finally { if ($added) { Remove-PartitionAccessPath -DiskNumber $target.DiskNumber -PartitionNumber $target.PartitionNumber -AccessPath "${letter}:\" -ErrorAction SilentlyContinue } }
        if ($ok) { $steps.Add("Arquivos de inicializa$([char]0x00E7)$([char]0x00E3)o gravados na parti$([char]0x00E7)$([char]0x00E3)o $($target.PartitionNumber) do disco do Windows, marcada como ativa.") }
    }
    if ($ok) {
        if (-not $lay.BootOnWindowsDisk) { $steps.Add("Na pr$([char]0x00F3)xima vez que entrar na BIOS, coloque o disco $($lay.WindowsDiskName) em primeiro na ordem de inicializa$([char]0x00E7)$([char]0x00E3)o. Assim o PC liga mesmo sem os outros discos.") }
        Write-WSLog "Inicializa$([char]0x00E7)$([char]0x00E3)o corrigida no disco do Windows." -Level OK
    } else {
        $steps.Add("O bcdboot n$([char]0x00E3)o conseguiu gravar a inicializa$([char]0x00E7)$([char]0x00E3)o. Veja o registro.")
        Write-WSLog "Falha ao corrigir a inicializa$([char]0x00E7)$([char]0x00E3)o." -Level ERROR
    }
    return [pscustomobject]@{ BootFixed = $ok; NeedShrink = $false; Steps = [string[]]$steps }
}

function Get-WSFreeLetter {
    $used = @((Get-PSDrive -PSProvider FileSystem).Name)
    foreach ($c in [char[]]'STUVWXYZRQPONMLKJ') { if ($used -notcontains [string]$c) { return [string]$c } }
    throw "Nenhuma letra de unidade livre."
}

#endregion

#region Cleanup.ps1
# ============================================================================
#  Limpeza de disco e gerenciador de inicializacao
# ============================================================================

function Get-WSCleanupTargets {
    $la = $env:LOCALAPPDATA
    $win = $env:windir
    return @(
        [pscustomobject]@{ Key = 'TempUser'; Name = "Tempor$([char]0x00E1)rios do usu$([char]0x00E1)rio"; Description = "Arquivos da pasta TEMP da sua conta."; Default = $true; Paths = @("$env:TEMP\*") },
        [pscustomobject]@{ Key = 'TempWindows'; Name = "Tempor$([char]0x00E1)rios do Windows"; Description = "Arquivos da pasta Windows\Temp."; Default = $true; Paths = @("$win\Temp\*") },
        [pscustomobject]@{ Key = 'RecycleBin'; Name = "Lixeira"; Description = "Esvazia a lixeira de todas as unidades."; Default = $true; Paths = @(); Special = 'RecycleBin' },
        [pscustomobject]@{ Key = 'WUCache'; Name = "Downloads do Windows Update"; Description = "Atualiza$([char]0x00E7)$([char]0x00F5)es j$([char]0x00E1) instaladas que ficaram no cache."; Default = $true; Paths = @("$win\SoftwareDistribution\Download\*"); Special = 'WUCache' },
        [pscustomobject]@{ Key = 'DeliveryOpt'; Name = "Cache da Otimiza$([char]0x00E7)$([char]0x00E3)o de Entrega"; Description = "Arquivos de atualiza$([char]0x00E7)$([char]0x00E3)o compartilhados com outros PCs."; Default = $true; Paths = @("$win\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache\*"); Special = 'DeliveryOpt' },
        [pscustomobject]@{ Key = 'Thumbnails'; Name = "Cache de miniaturas"; Description = "Miniaturas de imagens e v$([char]0x00ED)deos. S$([char]0x00E3)o recriadas automaticamente."; Default = $true; Paths = @("$la\Microsoft\Windows\Explorer\thumbcache_*.db", "$la\Microsoft\Windows\Explorer\iconcache_*.db") },
        [pscustomobject]@{ Key = 'ErrorReports'; Name = "Relat$([char]0x00F3)rios de erro"; Description = "Relat$([char]0x00F3)rios de travamentos do Windows."; Default = $true; Paths = @("$env:ProgramData\Microsoft\Windows\WER\ReportArchive\*", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue\*", "$la\CrashDumps\*") },
        [pscustomobject]@{ Key = 'Dumps'; Name = "Despejos de mem$([char]0x00F3)ria"; Description = "Arquivos de tela azul (MEMORY.DMP e minidumps)."; Default = $false; Paths = @("$win\MEMORY.DMP", "$win\Minidump\*", "$win\LiveKernelReports\*.dmp") },
        [pscustomobject]@{ Key = 'Logs'; Name = "Logs do sistema"; Description = "Logs antigos do CBS, DISM e da instala$([char]0x00E7)$([char]0x00E3)o do Windows."; Default = $false; Paths = @("$win\Logs\CBS\*.log", "$win\Logs\CBS\*.cab", "$win\Logs\DISM\*.log", "$win\Panther\*.log") },
        [pscustomobject]@{ Key = 'Prefetch'; Name = "Prefetch"; Description = "Cache de inicializa$([char]0x00E7)$([char]0x00E3)o de programas. O Windows recria; o primeiro uso fica um pouco mais lento."; Default = $false; Paths = @("$win\Prefetch\*") },
        [pscustomobject]@{ Key = 'ShaderCache'; Name = "Cache de shaders (DirectX, NVIDIA, AMD)"; Description = "$([char]0x00DA)til se jogos apresentam travadinhas ap$([char]0x00F3)s atualizar o driver. $([char]0x00C9) recriado ao jogar."; Default = $false; Paths = @("$la\D3DSCache\*", "$la\NVIDIA\DXCache\*", "$la\NVIDIA\GLCache\*", "$la\AMD\DxCache\*", "$la\AMD\GLCache\*", "$la\AMD\DxcCache\*") },
        [pscustomobject]@{ Key = 'Chrome'; Name = "Cache do Google Chrome"; Description = "N$([char]0x00E3)o apaga senhas, hist$([char]0x00F3)rico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\Google\Chrome\User Data\*\Cache\Cache_Data\*", "$la\Google\Chrome\User Data\*\Code Cache\*", "$la\Google\Chrome\User Data\*\GPUCache\*") },
        [pscustomobject]@{ Key = 'Edge'; Name = "Cache do Microsoft Edge"; Description = "N$([char]0x00E3)o apaga senhas, hist$([char]0x00F3)rico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\Microsoft\Edge\User Data\*\Cache\Cache_Data\*", "$la\Microsoft\Edge\User Data\*\Code Cache\*", "$la\Microsoft\Edge\User Data\*\GPUCache\*") },
        [pscustomobject]@{ Key = 'Brave'; Name = "Cache do Brave"; Description = "N$([char]0x00E3)o apaga senhas, hist$([char]0x00F3)rico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\BraveSoftware\Brave-Browser\User Data\*\Cache\Cache_Data\*", "$la\BraveSoftware\Brave-Browser\User Data\*\Code Cache\*") },
        [pscustomobject]@{ Key = 'Firefox'; Name = "Cache do Firefox"; Description = "N$([char]0x00E3)o apaga senhas, hist$([char]0x00F3)rico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\Mozilla\Firefox\Profiles\*\cache2\*") },
        [pscustomobject]@{ Key = 'Discord'; Name = "Cache do Discord"; Description = "Imagens e arquivos em cache do Discord."; Default = $false; Paths = @("$env:APPDATA\discord\Cache\Cache_Data\*", "$env:APPDATA\discord\Code Cache\*", "$env:APPDATA\discord\GPUCache\*") },
        [pscustomobject]@{ Key = 'WinSxS'; Name = "Limpeza de componentes do Windows (WinSxS)"; Description = "Remove vers$([char]0x00F5)es antigas de componentes com o DISM. Demora alguns minutos e o tamanho n$([char]0x00E3)o $([char]0x00E9) estimado."; Default = $false; Paths = @(); Special = 'WinSxS' },
        [pscustomobject]@{ Key = 'WindowsOld'; Name = "Instala$([char]0x00E7)$([char]0x00E3)o anterior do Windows (Windows.old)"; Description = "Libera muito espa$([char]0x00E7)o, mas impede voltar para a vers$([char]0x00E3)o anterior do Windows."; Default = $false; Paths = @("$env:SystemDrive\Windows.old"); Special = 'WindowsOld' }
    )
}

function Get-WSPathSize {
    param([string[]]$Paths)
    $total = 0L
    foreach ($p in $Paths) {
        if (-not $p) { continue }
        try {
            $items = Get-Item -Path $p -Force -ErrorAction SilentlyContinue
            foreach ($item in $items) {
                if ($item.PSIsContainer) {
                    $sum = (Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                    if ($sum) { $total += $sum }
                } else {
                    $total += $item.Length
                }
            }
        } catch { }
    }
    return $total
}

function Get-WSRecycleBinDrives {
    # Unidades locais prontas (ignora rede, CD e unidades sem midia)
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        if ($d.DriveType -in 'Fixed', 'Removable' -and $d.IsReady) { $d.RootDirectory.FullName }
    }
}

function Get-WSRecycleBinSize {
    param([switch]$PerDrive)
    $total = 0L
    $per = [ordered]@{}
    foreach ($root in (Get-WSRecycleBinDrives)) {
        $bin = Join-Path $root '$Recycle.Bin'
        if (-not (Test-Path -LiteralPath $bin)) { continue }
        $sum = (Get-ChildItem -LiteralPath $bin -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | Measure-Object -Property Length -Sum).Sum
        if ($sum) { $total += $sum; $per[$root.TrimEnd('\')] = [int64]$sum }
    }
    if ($PerDrive) { return $per }
    return $total
}

function Clear-WSRecycleBin {
    <#
    .SYNOPSIS
        Esvazia a lixeira de todas as unidades e de todas as contas.
        1) API do Windows (SHEmptyRecycleBin); 2) apaga o que sobrou com rd/del usando
        caminhos \\?\ (aceitam mais de 260 caracteres, comuns em pastas como node_modules)
        depois de tirar os atributos somente leitura/sistema.
    #>
    $ErrorActionPreference = 'Continue'
    try {
        if (-not ([System.Management.Automation.PSTypeName]'WSNative.RecycleBin').Type) {
            Add-Type -Namespace WSNative -Name RecycleBin -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SHEmptyRecycleBin(IntPtr hwnd, string pszRootPath, uint dwFlags);'
        }
        # 1 = sem confirmacao, 2 = sem barra de progresso, 4 = sem som
        $hr = [WSNative.RecycleBin]::SHEmptyRecycleBin([IntPtr]::Zero, $null, 7)
        if ($hr -ne 0 -and $hr -ne -2147418113) { Write-WSLog ("API da lixeira devolveu 0x{0:X8}" -f $hr) }
    } catch {
        Write-WSLog "API da lixeira falhou: $($_.Exception.Message)" -Level WARN
    }
    $failed = New-Object System.Collections.Generic.List[string]
    foreach ($root in (Get-WSRecycleBinDrives)) {
        $bin = Join-Path $root '$Recycle.Bin'
        if (-not (Test-Path -LiteralPath $bin)) { continue }
        foreach ($sid in (Get-ChildItem -LiteralPath $bin -Force -Directory -ErrorAction SilentlyContinue)) {
            foreach ($item in (Get-ChildItem -LiteralPath $sid.FullName -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) {
                $long = '\\?\' + $item.FullName
                if ($item.PSIsContainer) {
                    & cmd.exe /c "attrib -r -s -h `"$($item.FullName)\*`" /s /d >nul 2>&1 & rd /s /q `"$long`"" 2>&1 | Out-Null
                } else {
                    & cmd.exe /c "attrib -r -s -h `"$($item.FullName)`" >nul 2>&1 & del /f /a /q `"$long`"" 2>&1 | Out-Null
                }
                if (Test-Path -LiteralPath $item.FullName) {
                    try { Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop } catch { }
                }
                if (Test-Path -LiteralPath $item.FullName) { $failed.Add($item.FullName) }
            }
        }
    }
    if ($failed.Count -gt 0) {
        Write-WSLog "Lixeira: $($failed.Count) item(ns) n$([char]0x00E3)o puderam ser apagados (em uso, sem permiss$([char]0x00E3)o ou disco com erro). Exemplos:" -Level WARN
        foreach ($f in ($failed | Select-Object -First 5)) { Write-WSLog "  $f" -Level WARN }
    }
    $left = Get-WSRecycleBinSize -PerDrive
    foreach ($k in $left.Keys) { Write-WSLog ("Lixeira em {0}: ainda {1}" -f $k, (Format-WSSize $left[$k])) -Level WARN }
}

function Measure-WSCleanup {
    $result = @{}
    $targets = Get-WSCleanupTargets
    $i = 0
    foreach ($t in $targets) {
        $i++
        Set-WSStatus -Text "Analisando: $($t.Name)" -Percent ([int]($i / $targets.Count * 100))
        if ($t.Special -eq 'RecycleBin') { $result[$t.Key] = Get-WSRecycleBinSize }
        elseif ($t.Special -eq 'WinSxS') { $result[$t.Key] = -1 }
        else { $result[$t.Key] = Get-WSPathSize -Paths $t.Paths }
    }
    return $result
}

function Invoke-WSCleanup {
    <#
    .SYNOPSIS
        Limpa os itens escolhidos. Devolve o total liberado ou, com -Detailed,
        um objeto com o total e o tamanho que sobrou em cada item.
    #>
    param([string[]]$Keys, [switch]$Detailed)
    $targets = Get-WSCleanupTargets | Where-Object { $Keys -contains $_.Key }
    $freed = 0L
    $remaining = @{}
    $i = 0
    foreach ($t in $targets) {
        $i++
        Set-WSStatus -Text "Limpando: $($t.Name) ($i de $(@($targets).Count))" -Percent ([int](($i - 1) / [Math]::Max(1, @($targets).Count) * 100))
        Write-WSLog "Limpando: $($t.Name)"
        $before = if ($t.Special -eq 'RecycleBin') { Get-WSRecycleBinSize } elseif ($t.Special -eq 'WinSxS') { 0 } else { Get-WSPathSize -Paths $t.Paths }
        switch ($t.Special) {
            'RecycleBin' { Clear-WSRecycleBin }
            'WUCache' {
                Set-WSServiceState -Name wuauserv, bits -State Stopped
                foreach ($p in $t.Paths) { Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue }
                Set-WSServiceState -Name wuauserv, bits -State Running
            }
            'DeliveryOpt' {
                if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) { Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue }
                foreach ($p in $t.Paths) { Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue }
            }
            'WinSxS' {
                [void](Invoke-WSProcess -FilePath dism.exe -Arguments '/Online', '/Cleanup-Image', '/StartComponentCleanup' -IdleSeconds 0 -Label "A limpeza de componentes (DISM)")
            }
            'WindowsOld' {
                $path = "$env:SystemDrive\Windows.old"
                if (Test-Path $path) {
                    # A resposta do /D muda com o idioma do Windows (S em portugues, Y em ingles)
                    foreach ($yes in 'S', 'Y') { takeown.exe /F $path /R /A /D $yes 2>&1 | Out-Null; if ($LASTEXITCODE -eq 0) { break } }
                    icacls.exe $path /grant '*S-1-5-32-544:F' /T /C /Q 2>&1 | Out-Null
                    Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            default {
                # Preserva os modulos de compatibilidade do PowerShell 7 (remoteIpMoProxy_*) usados pelo Appx
                foreach ($p in $t.Paths) {
                    Get-Item -Path $p -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'remoteIpMoProxy_*' } |
                        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
        $after = if ($t.Special -eq 'RecycleBin') { Get-WSRecycleBinSize } elseif ($t.Special -eq 'WinSxS') { 0 } else { Get-WSPathSize -Paths $t.Paths }
        $diff = [Math]::Max(0.0, [double]$before - [double]$after)   # com 0 inteiro, mais de 2 GB dava erro
        $freed += $diff
        $remaining[$t.Key] = if ($t.Special -eq 'WinSxS') { -1 } else { $after }
        if ($after -gt 1MB) { Write-WSLog ("{0}: {1} ficaram (arquivos em uso ou sem permiss$([char]0x00E3)o)" -f $t.Name, (Format-WSSize $after)) -Level WARN }
        Write-WSLog ("{0}: {1} liberados" -f $t.Name, (Format-WSSize $diff)) -Level OK
    }
    Write-WSLog ("Limpeza conclu$([char]0x00ED)da: {0} liberados no total." -f (Format-WSSize $freed)) -Level OK
    if ($Detailed) {
        $r = New-Object PSObject
        $r | Add-Member -NotePropertyName CleanupFreed -NotePropertyValue $freed
        $r | Add-Member -NotePropertyName Remaining -NotePropertyValue $remaining
        return $r
    }
    return $freed
}

# ---------------------------------------------------------------------------
#  Programas de inicializacao
# ---------------------------------------------------------------------------

function Get-WSStartupSources {
    $approvedHKCU = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $approvedHKLM = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    return @(
        @{ Type = 'Registry'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = "$approvedHKCU\Run"; Label = "Usu$([char]0x00E1)rio atual" },
        @{ Type = 'Registry'; Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = "$approvedHKLM\Run"; Label = "Todos os usu$([char]0x00E1)rios" },
        @{ Type = 'Registry'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = "$approvedHKLM\Run32"; Label = "Todos os usu$([char]0x00E1)rios (32 bits)" },
        @{ Type = 'Folder'; Path = [Environment]::GetFolderPath('Startup'); Approved = "$approvedHKCU\StartupFolder"; Label = "Pasta Inicializar (usu$([char]0x00E1)rio)" },
        @{ Type = 'Folder'; Path = [Environment]::GetFolderPath('CommonStartup'); Approved = "$approvedHKLM\StartupFolder"; Label = "Pasta Inicializar (todos)" }
    )
}

function Get-WSStartupItems {
    $items = New-Object System.Collections.ArrayList
    foreach ($src in Get-WSStartupSources) {
        $entries = @()
        if ($src.Type -eq 'Registry') {
            if (-not (Test-Path $src.Path)) { continue }
            $key = Get-Item -Path $src.Path
            foreach ($name in $key.GetValueNames()) {
                if (-not $name) { continue }
                $entries += [pscustomobject]@{ Name = $name; Command = [string]$key.GetValue($name) }
            }
        } else {
            if (-not $src.Path -or -not (Test-Path -LiteralPath $src.Path)) { continue }
            foreach ($f in Get-ChildItem -LiteralPath $src.Path -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' }) {
                $entries += [pscustomobject]@{ Name = $f.Name; Command = $f.FullName }
            }
        }
        foreach ($e in $entries) {
            $enabled = $true
            $bytes = (Get-ItemProperty -Path $src.Approved -Name $e.Name -ErrorAction SilentlyContinue).($e.Name)
            if ($bytes -is [byte[]] -and $bytes.Length -gt 0) { $enabled = (($bytes[0] -band 1) -eq 0) }
            $display = if ($src.Type -eq 'Folder') { [IO.Path]::GetFileNameWithoutExtension($e.Name) } else { $e.Name }
            [void]$items.Add([pscustomobject]@{
                    Name     = $display
                    Value    = $e.Name
                    Command  = $e.Command
                    Location = $src.Label
                    Approved = $src.Approved
                    Enabled  = $enabled
                })
        }
    }
    return @($items | Sort-Object Name)
}

function Set-WSStartupItem {
    param([string]$Approved, [string]$Value, [bool]$Enabled, [string]$Name)
    if (-not (Test-Path $Approved)) { New-Item -Path $Approved -Force | Out-Null }
    if ($Enabled) {
        $data = [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    } else {
        $data = [byte[]](@(3, 0, 0, 0) + [BitConverter]::GetBytes([DateTime]::Now.ToFileTime()))
    }
    Set-ItemProperty -Path $Approved -Name $Value -Value $data -Type Binary -Force
    $state = if ($Enabled) { 'ativado' } else { 'desativado' }
    Write-WSLog "Inicializa$([char]0x00E7)$([char]0x00E3)o: $Name $state." -Level OK
}

#endregion

#region Clone.ps1
# ============================================================================
#  Clonar o disco inteiro (setor por setor) para outro disco
# ============================================================================

function Initialize-WSCloneType {
    if (([System.Management.Automation.PSTypeName]'WSNative.Clone').Type) { return }
    Add-Type -ReferencedAssemblies System -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace WSNative {
  public static class Clone {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000, SHARE_RW = 3, OPEN_EXISTING = 3;
    const uint NO_BUFFERING = 0x20000000, WRITE_THROUGH = 0x80000000;
    public static long Total, Done, BadBytes;
    public static int BadBlocks;
    public static volatile bool Running, Cancel;
    public static string Error = "";
    static FileStream Open(int n, bool write) {
      SafeFileHandle h = CreateFile(@"\\.\PhysicalDrive" + n, write ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_READ, SHARE_RW, IntPtr.Zero, OPEN_EXISTING, (write ? WRITE_THROUGH : 0), IntPtr.Zero);
      if (h.IsInvalid) throw new IOException("Nao foi possivel abrir o disco " + n + " (erro " + Marshal.GetLastWin32Error() + ")");
      return new FileStream(h, write ? FileAccess.ReadWrite : FileAccess.Read, 1, false);
    }
    public static void Start(int src, int dst, long size, int sector) {
      Total = size; Done = 0; BadBytes = 0; BadBlocks = 0; Error = ""; Cancel = false; Running = true;
      Thread t = new Thread(() => {
        try { Run(src, dst, size, sector); } catch (Exception e) { Error = e.Message; }
        finally { Running = false; }
      });
      t.IsBackground = true; t.Start();
    }
    static void Run(int src, int dst, long size, int sector) {
      if (sector < 512) sector = 512;
      int block = 1024 * 1024;
      byte[] buf = new byte[block];
      byte[] small = new byte[sector];
      using (FileStream r = Open(src, false))
      using (FileStream w = Open(dst, true)) {
        long pos = 0;
        while (pos < size && !Cancel) {
          int len = (int)Math.Min(block, size - pos);
          len -= len % sector;
          if (len <= 0) break;
          bool ok = true;
          try { r.Position = pos; ReadFull(r, buf, len); } catch (IOException) { ok = false; }
          if (!ok) {
            // Bloco com setor ruim: le setor por setor e preenche com zeros o que falhar
            for (int off = 0; off < len; off += sector) {
              try { r.Position = pos + off; ReadFull(r, small, sector); }
              catch (IOException) { Array.Clear(small, 0, sector); BadBytes += sector; }
              Buffer.BlockCopy(small, 0, buf, off, sector);
            }
            BadBlocks++;
          }
          w.Position = pos;
          w.Write(buf, 0, len);
          pos += len;
          Done = pos;
        }
        w.Flush();
      }
      if (Cancel) Error = "cancelado";
    }
    public static void StartZero(int dst, long size, int sector) {
      Total = size; Done = 0; BadBytes = 0; BadBlocks = 0; Error = ""; Cancel = false; Running = true;
      Thread t = new Thread(() => {
        try {
          if (sector < 512) sector = 512;
          byte[] zero = new byte[1024 * 1024];
          using (FileStream w = Open(dst, true)) {
            long pos = 0;
            while (pos < size && !Cancel) {
              int len = (int)Math.Min(zero.Length, size - pos);
              len -= len % sector;
              if (len <= 0) break;
              try { w.Position = pos; w.Write(zero, 0, len); }
              catch (IOException) {
                for (int off = 0; off < len; off += sector) {
                  try { w.Position = pos + off; w.Write(zero, 0, sector); } catch (IOException) { BadBytes += sector; }
                }
                BadBlocks++;
              }
              pos += len; Done = pos;
            }
            w.Flush();
          }
          if (Cancel) Error = "cancelado";
        } catch (Exception e) { Error = e.Message; }
        finally { Running = false; }
      });
      t.IsBackground = true; t.Start();
    }
    static void ReadFull(FileStream s, byte[] b, int len) {
      int got = 0;
      while (got < len) { int n = s.Read(b, got, len - got); if (n <= 0) throw new IOException("fim do disco"); got += n; }
    }
  }
}
'@
}

function Get-WSCloneTargets {
    <#
    .SYNOPSIS
        Discos que podem receber o clone de -Source: outros discos, do mesmo tamanho ou maiores,
        que nao sejam o disco do Windows.
    #>
    param([Parameter(Mandatory)][int]$Source)
    $src = Get-Disk -Number $Source -ErrorAction Stop
    $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction SilentlyContinue).DiskNumber
    foreach ($d in (Get-Disk | Sort-Object Number)) {
        if ($d.Number -eq $Source) { continue }
        $o = New-Object PSObject
        $o | Add-Member NoteProperty Number ([int]$d.Number)
        $o | Add-Member NoteProperty Name ([string]$d.FriendlyName).Trim()
        $o | Add-Member NoteProperty SizeGB ([Math]::Round($d.Size / 1GB, 1))
        $o | Add-Member NoteProperty Letters ((@(Get-WSDiskLetters -Number $d.Number)) -join ' ')
        $why = $null
        if ($d.Number -eq $sysDisk) { $why = "$([char]0x00E9) o disco do Windows" }
        elseif ($d.Size -lt $src.Size) { $why = "menor que o disco de origem ({0:N1} GB)" -f ($src.Size / 1GB) }
        $o | Add-Member NoteProperty Blocked $why
        $o
    }
}

function Invoke-WSDiskClone {
    <#
    .SYNOPSIS
        Copia o disco -Source inteiro para -Target (apaga tudo no destino).
        Setores ilegiveis viram zeros e sao contados. O destino fica offline no fim
        para nao conflitar com o original (mesma assinatura).
    #>
    param([Parameter(Mandatory)][int]$Source, [Parameter(Mandatory)][int]$Target)
    $ErrorActionPreference = 'Stop'
    $src = Get-Disk -Number $Source
    $dst = Get-Disk -Number $Target
    $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction SilentlyContinue).DiskNumber
    if ($Source -eq $Target) { throw "Origem e destino s$([char]0x00E3)o o mesmo disco." }
    if ($Target -eq $sysDisk) { throw "O destino $([char]0x00E9) o disco do Windows. Escolha outro disco." }
    if ($dst.Size -lt $src.Size) { throw "O destino $([char]0x00E9) menor que a origem." }
    $sector = [int]$src.LogicalSectorSize
    if ($dst.LogicalSectorSize -ne $src.LogicalSectorSize) { Write-WSLog "Tamanho de setor diferente entre os discos ($($src.LogicalSectorSize) e $($dst.LogicalSectorSize)); o clone pode n$([char]0x00E3)o iniciar." -Level WARN }
    Initialize-WSCloneType
    $srcWasOnline = -not $src.IsOffline
    $live = ($Source -eq $sysDisk)
    Write-WSLog ("Clonando disco {0} ({1}, {2:N1} GB) para o disco {3} ({4})" -f $Source, $src.FriendlyName, ($src.Size / 1GB), $Target, $dst.FriendlyName)
    # Destino offline: o Windows bloqueia gravacao direta em setores de volumes montados
    if ($dst.IsReadOnly) { Set-Disk -Number $Target -IsReadOnly $false }
    if (-not $dst.IsOffline) { Set-Disk -Number $Target -IsOffline $true }
    # Origem offline (se nao for o Windows) para os arquivos nao mudarem durante a copia
    if (-not $live -and $srcWasOnline) { try { Set-Disk -Number $Source -IsOffline $true } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel pausar o disco de origem; feche os programas que usam esse disco." -Level WARN } }
    $start = Get-Date
    try {
        [WSNative.Clone]::Start($Source, $Target, [int64]$src.Size, $sector)
        while ([WSNative.Clone]::Running) {
            Start-Sleep -Milliseconds 800
            $done = [WSNative.Clone]::Done; $total = [WSNative.Clone]::Total
            $pct = if ($total) { [int]($done * 100 / $total) } else { 0 }
            $secs = ((Get-Date) - $start).TotalSeconds
            $rate = if ($secs -gt 0) { $done / $secs } else { 0 }
            $eta = if ($rate -gt 0) { [TimeSpan]::FromSeconds(($total - $done) / $rate).ToString('hh\:mm\:ss') } else { '--' }
            Set-WSStatus -Text ("Clonando: {0:N1} de {1:N1} GB ({2:N0} MB/s, falta {3})" -f ($done / 1GB), ($total / 1GB), ($rate / 1MB), $eta) -Percent $pct
        }
    } finally {
        if (-not $live -and $srcWasOnline) { try { Set-Disk -Number $Source -IsOffline $false } catch { } }
    }
    $err = [WSNative.Clone]::Error
    $bad = [WSNative.Clone]::BadBytes
    $o = New-Object PSObject
    $o | Add-Member NoteProperty CloneOk (-not $err)
    $o | Add-Member NoteProperty CloneError $err
    $o | Add-Member NoteProperty BadMB ([Math]::Round($bad / 1MB, 2))
    $o | Add-Member NoteProperty Minutes ([Math]::Round(((Get-Date) - $start).TotalMinutes, 1))
    if ($err) { Write-WSLog "Clone interrompido: $err" -Level ERROR }
    else {
        Write-WSLog ("Clone conclu$([char]0x00ED)do em {0} min. Setores ileg$([char]0x00ED)veis: {1:N2} MB (preenchidos com zeros)." -f $o.Minutes, $o.BadMB) -Level OK
    }
    return $o
}


function Reset-WSDiskFull {
    <#
    .SYNOPSIS
        Reescreve o disco inteiro com zeros (APAGA TUDO) e recria uma particao NTFS com a mesma letra.
        Ao regravar, o disco conserta ou troca os setores pendentes por reservas.
    #>
    param([Parameter(Mandatory)][int]$Number)
    $ErrorActionPreference = 'Stop'
    $disk = Get-Disk -Number $Number
    $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction SilentlyContinue).DiskNumber
    if ($Number -eq $sysDisk) { throw "Este $([char]0x00E9) o disco do Windows: n$([char]0x00E3)o pode ser reescrito com o Windows em uso." }
    $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue | ForEach-Object { ([string]$_.Name).Substring(0, 2).ToUpper() })
    $vols = @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -ne "`0" })
    if ($vols | Where-Object { $pf -contains "$($_.DriveLetter):" }) { throw "O arquivo de pagina$([char]0x00E7)$([char]0x00E3)o do Windows est$([char]0x00E1) neste disco. Mude-o de disco antes (Sistema > Configura$([char]0x00E7)$([char]0x00F5)es avan$([char]0x00E7)adas > Desempenho)." }
    $first = $vols | Sort-Object Size -Descending | Select-Object -First 1
    $letter = if ($first) { [string]$first.DriveLetter } else { $null }
    $label = if ($first) { (Get-Volume -DriveLetter $letter -ErrorAction SilentlyContinue).FileSystemLabel } else { '' }
    $before = (Get-WSSmartAttributes)[$Number]
    $pendBefore = if ($before) { [int64]$before[197].Raw } else { $null }
    Initialize-WSCloneType
    Write-WSLog ("Reescrevendo o disco {0} ({1}, {2:N0} GB) com zeros. Tudo nele ser$([char]0x00E1) apagado." -f $Number, $disk.FriendlyName, ($disk.Size / 1GB)) -Level WARN
    if ($disk.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
    if (-not $disk.IsOffline) { Set-Disk -Number $Number -IsOffline $true }
    $start = Get-Date
    [WSNative.Clone]::StartZero($Number, [int64]$disk.Size, [int]$disk.LogicalSectorSize)
    while ([WSNative.Clone]::Running) {
        Start-Sleep -Milliseconds 800
        $done = [WSNative.Clone]::Done; $total = [WSNative.Clone]::Total
        $secs = ((Get-Date) - $start).TotalSeconds
        $rate = if ($secs -gt 0) { $done / $secs } else { 0 }
        $eta = if ($rate -gt 0) { [TimeSpan]::FromSeconds(($total - $done) / $rate).ToString('hh\:mm\:ss') } else { '--' }
        Set-WSStatus -Text ("Reescrevendo: {0:N1} de {1:N1} GB ({2:N0} MB/s, falta {3})" -f ($done / 1GB), ($total / 1GB), ($rate / 1MB), $eta) -Percent $(if ($total) { [int]($done * 100 / $total) } else { 0 })
    }
    $err = [WSNative.Clone]::Error
    $bad = [WSNative.Clone]::BadBytes
    Set-Disk -Number $Number -IsOffline $false
    Start-Sleep -Seconds 2
    $newLetter = $null
    if (-not $err) {
        Set-WSStatus -Text "Criando a parti$([char]0x00E7)$([char]0x00E3)o" -Percent -1
        $d2 = Get-Disk -Number $Number
        if ([string]$d2.PartitionStyle -in 'RAW', '0') { Initialize-Disk -Number $Number -PartitionStyle GPT }
        $part = if ($letter -and -not (Get-PSDrive $letter -ErrorAction SilentlyContinue)) { New-Partition -DiskNumber $Number -UseMaximumSize -DriveLetter $letter } else { New-Partition -DiskNumber $Number -UseMaximumSize -AssignDriveLetter }
        $vol = Format-Volume -Partition $part -FileSystem NTFS -NewFileSystemLabel $(if ($label) { $label } else { 'Dados' }) -Confirm:$false
        $newLetter = [string]$part.DriveLetter
    }
    $after = (Get-WSSmartAttributes)[$Number]
    $o = New-Object PSObject
    $o | Add-Member NoteProperty ResetOk (-not $err)
    $o | Add-Member NoteProperty ResetError $err
    $o | Add-Member NoteProperty BadMB ([Math]::Round($bad / 1MB, 2))
    $o | Add-Member NoteProperty Letter $newLetter
    $o | Add-Member NoteProperty PendingBefore $pendBefore
    $o | Add-Member NoteProperty PendingAfter $(if ($after) { [int64]$after[197].Raw } else { $null })
    $o | Add-Member NoteProperty ReallocAfter $(if ($after) { [int64]$after[5].Raw } else { $null })
    $o | Add-Member NoteProperty Minutes ([Math]::Round(((Get-Date) - $start).TotalMinutes, 1))
    if ($err) { Write-WSLog "Reescrita interrompida: $err" -Level ERROR }
    else { Write-WSLog ("Disco reescrito em {0} min. Pendentes: {1} antes, {2} depois. Unidade {3}: pronta." -f $o.Minutes, $pendBefore, $o.PendingAfter, $newLetter) -Level OK }
    return $o
}

#endregion

#region Core.ps1
# ============================================================================
#  Nucleo: registro de atividades, status, tarefas em segundo plano
# ============================================================================

function Write-WSLog {
    <#
    .SYNOPSIS
        Registra uma mensagem no console, no arquivo de log e no painel da interface.
    #>
    param(
        [Parameter(Position = 0)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OK')][string]$Level = 'INFO',
        [string]$Component = ''
    )
    $line = "[{0}] {1,-5} {2}" -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    $color = switch ($Level) { 'WARN' { 'Yellow' } 'ERROR' { 'Red' } 'OK' { 'Green' } default { 'Gray' } }
    # Clicar no terminal pausa tudo o que escreve nele: com a janela aberta, so a tarefa do terminal escreve
    if ($sync -and $sync.ConsoleQueue) { $sync.ConsoleQueue.Enqueue("$color|$line") } else { Write-Host $line -ForegroundColor $color }
    if ($sync -and $sync.LogQueue) { $sync.LogQueue.Enqueue($line) }
    if ($sync -and $sync.logFile) {
        try { [IO.File]::AppendAllText($sync.logFile, $line + [Environment]::NewLine, [Text.Encoding]::UTF8) } catch { }
    }
}

function Set-WSStatus {
    <#
    .SYNOPSIS
        Atualiza a barra de status. Percent: -1 = indeterminado, -2 = ocultar barra.
    #>
    param(
        [string]$Text,
        [int]$Percent = -1
    )
    if (-not $sync) { return }
    if ($Text) { $sync.Status.Text = $Text }
    $sync.Status.Percent = $Percent
}

function Get-WSItems {
    <#
    .SYNOPSIS
        Converte um objeto de configuracao (PSCustomObject) em pares chave/valor ordenados.
    #>
    param($Object)
    if ($null -eq $Object) { return @() }
    foreach ($p in $Object.PSObject.Properties) {
        [pscustomobject]@{ Key = $p.Name; Value = $p.Value }
    }
}

function Initialize-WSRunspacePool {
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    Get-ChildItem -Path function: | Where-Object { $_.Name -match '-WS' } | ForEach-Object {
        $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry -ArgumentList $_.Name, $_.Definition))
    }
    $iss.Variables.Add((New-Object System.Management.Automation.Runspaces.SessionStateVariableEntry -ArgumentList 'sync', $sync, 'Estado compartilhado do WINSPEED'))
    $iss.ExecutionPolicy = 'Bypass'
    # Sem $Host: um comando que faria uma pergunta no terminal (minimizado) da erro em vez de esperar para sempre.
    # Leituras em segundo plano e tarefas do usuario em filas separadas: num PC de 2 nucleos, duas leituras
    # lentas ocupavam a fila toda, e a instalacao ou os ajustes nem comecavam.
    $sync.RunspacePool = [RunspaceFactory]::CreateRunspacePool($iss)
    [void]$sync.RunspacePool.SetMaxRunspaces([Math]::Max(4, [Environment]::ProcessorCount))
    $sync.RunspacePool.Open()
    $sync.JobPool = [RunspaceFactory]::CreateRunspacePool($iss)
    [void]$sync.JobPool.SetMaxRunspaces(2)
    $sync.JobPool.Open()
}

function Start-WSConsoleWriter {
    <#
    .SYNOPSIS
        Copia o registro para o terminal numa tarefa separada. Se o usuario clicar no terminal (modo de
        selecao), so essa copia para; a janela e as tarefas continuam.
    #>
    $sync.ConsoleQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $rs = [RunspaceFactory]::CreateRunspace($Host)
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('sync', $sync)
    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
            $item = $null
            while ($sync.ConsoleQueue) {
                while ($sync.ConsoleQueue -and $sync.ConsoleQueue.TryDequeue([ref]$item)) {
                    $color, $line = $item -split '\|', 2
                    Write-Host $line -ForegroundColor $color
                }
                Start-Sleep -Milliseconds 200
            }
        }.ToString())
    [void]$ps.BeginInvoke()
}

function Start-WSJob {
    <#
    .SYNOPSIS
        Executa um bloco de script em segundo plano sem travar a interface.
    .PARAMETER Background
        Tarefas leves (leitura de informacoes) que podem rodar junto com outras.
    .PARAMETER OnComplete
        Executado na thread da interface ao terminar. Recebe o resultado como $args[0].
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [hashtable]$Arguments = @{},
        [scriptblock]$OnComplete,
        [switch]$Background
    )
    if (-not $Background) {
        if ($sync.Busy) {
            Show-WSMessage -Message "J$([char]0x00E1) existe uma tarefa em andamento. Aguarde ela terminar para come$([char]0x00E7)ar outra." -Title "Tarefa em andamento" -Icon Information | Out-Null
            return $false
        }
        $sync.Busy = $true
        $sync.BusySince = Get-Date
        $sync.Status.State = 'busy'
        Set-WSStatus -Text "$Name..." -Percent -1
        Write-WSLog "Iniciando: $Name"
    }
    $ps = [PowerShell]::Create()
    $ps.RunspacePool = if ($Background) { $sync.RunspacePool } else { $sync.JobPool }
    [void]$ps.AddScript($ScriptBlock.ToString())
    # GetEnumerator: com uma entrada chamada "Keys", $Arguments.Keys devolveria o valor dela
    foreach ($e in $Arguments.GetEnumerator()) { [void]$ps.AddParameter([string]$e.Key, $e.Value) }
    $job = [pscustomobject]@{
        Name       = $Name
        PowerShell = $ps
        Handle     = $ps.BeginInvoke()
        OnComplete = $OnComplete
        Background = [bool]$Background
        Started    = Get-Date
    }
    [void]$sync.Jobs.Add($job)
    return $true
}

function Update-WSJobs {
    <#
    .SYNOPSIS
        Chamado pelo temporizador da interface: finaliza tarefas concluidas.
    #>
    foreach ($job in @($sync.Jobs)) {
        if (-not $job.Handle.IsCompleted) {
            # Cancelada, mas presa dentro de um comando do Windows que nao aceita ser interrompido: libera a
            # janela; a tarefa se encerra sozinha quando o comando devolver o controle.
            if ($job.PSObject.Properties['CancelledAt'] -and ((Get-Date) - $job.CancelledAt).TotalSeconds -ge 10) {
                $sync.Jobs.Remove($job)
                [void]$sync.JobPool.SetMaxRunspaces($sync.JobPool.GetMaxRunspaces() + 1)
                $sync.Busy = $false
                $sync.Status.State = 'idle'
                Set-WSStatus -Text "Cancelado: $($job.Name)" -Percent -2
                Write-WSLog "Cancelado: $($job.Name). O Windows ainda pode estar terminando o $([char]0x00FA)ltimo passo em segundo plano." -Level WARN
                $sync.HealthStale = $true
                if (Get-Command Set-WSPagesStale -ErrorAction SilentlyContinue) { Set-WSPagesStale -CurrentHandled $false }
            }
            continue
        }
        $sync.Jobs.Remove($job)
        $result = $null
        $failed = $false
        try {
            $result = $job.PowerShell.EndInvoke($job.Handle)
        } catch {
            $failed = $true
            $ex = $_.Exception; while ($ex.InnerException) { $ex = $ex.InnerException }
            if ($job.PSObject.Properties['Cancelled']) { Write-WSLog "Cancelado: $($job.Name)" -Level WARN }
            else { Write-WSLog "Falha em '$($job.Name)': $($ex.Message)" -Level ERROR }
        }
        $job | Add-Member -NotePropertyName Errors -NotePropertyValue @($job.PowerShell.Streams.Error) -Force
        foreach ($err in $job.PowerShell.Streams.Error) {
            if (-not $job.Background) { Write-WSLog "$($job.Name): $err" -Level WARN }
        }
        $job.PowerShell.Dispose()
        if (-not $job.Background) {
            $sync.Busy = $false
            $elapsed = [int]((Get-Date) - $job.Started).TotalSeconds
            if ($job.PSObject.Properties['Cancelled']) {
                $sync.Status.State = 'idle'
                Set-WSStatus -Text "Cancelado: $($job.Name)" -Percent -2
            } elseif ($failed) {
                $sync.Status.State = 'error'
                Set-WSStatus -Text "Erro em: $($job.Name). Veja o registro para detalhes." -Percent -2
            } elseif (@($job.Errors).Count) {
                $sync.Status.State = 'idle'
                Set-WSStatus -Text "Conclu$([char]0x00ED)do com erros: $($job.Name). Veja o registro." -Percent -2
                Write-WSLog "Conclu$([char]0x00ED)do com erros: $($job.Name) em $elapsed s" -Level WARN
            } else {
                $sync.Status.State = 'idle'
                Set-WSStatus -Text "Conclu$([char]0x00ED)do: $($job.Name) ($elapsed s)" -Percent -2
                Write-WSLog "Conclu$([char]0x00ED)do: $($job.Name) em $elapsed s" -Level OK
            }
        }
        if (-not $job.Background) { $sync.LastJobCancelled = [bool]$job.PSObject.Properties['Cancelled'] }
        if ($job.OnComplete) {
            # O aviso de conclusao para o relogio da interface: sem isto a barra ficava em "Instalando..."
            if (-not $job.Background -and (Get-Command Update-WSStatusBar -ErrorAction SilentlyContinue)) { Update-WSStatusBar }
            try { & $job.OnComplete $result } catch { Write-WSLog "Erro ao atualizar a interface: $($_.Exception.Message)" -Level ERROR }
        }
        if (-not $job.Background -and -not $sync.RestartNeeded -and (Get-Command Start-WSPendingRebootCheck -ErrorAction SilentlyContinue)) {
            Start-WSPendingRebootCheck
        }
        # Depois de qualquer acao, o check-up da tela Inicio fica desatualizado
        if (-not $job.Background) {
            $sync.HealthStale = $true
            # As outras telas abertas (Limpeza, Inicializacao, Bloatware...) tambem
            if (Get-Command Set-WSPagesStale -ErrorAction SilentlyContinue) { Set-WSPagesStale -CurrentHandled ([bool]$job.OnComplete) }
        }
    }
}

function Show-WSMessage {
    param(
        [string]$Message,
        [string]$Title = 'WINSPEED',
        [ValidateSet('OK', 'OKCancel', 'YesNo', 'YesNoCancel')][string]$Buttons = 'OK',
        [ValidateSet('None', 'Information', 'Warning', 'Error', 'Question')][string]$Icon = 'Information'
    )
    $owner = $sync.Form
    if ($owner) {
        return [System.Windows.MessageBox]::Show($owner, $Message, $Title, $Buttons, $Icon).ToString()
    }
    return [System.Windows.MessageBox]::Show($Message, $Title, $Buttons, $Icon).ToString()
}

function Confirm-WSAction {
    param([string]$Message, [string]$Title = 'Confirmar')
    return (Show-WSMessage -Message $Message -Title $Title -Buttons YesNo -Icon Question) -eq 'Yes'
}

function Remove-WSDiacritics {
    param([string]$Text)
    if (-not $Text) { return '' }
    $normalized = $Text.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $normalized.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($c) }
    }
    return $sb.ToString().ToLowerInvariant()
}

function Format-WSSize {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return "{0:N1} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N0} MB" -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return "{0:N0} KB" -f ($Bytes / 1KB) }
    return "{0:N0} B" -f $Bytes
}

function Invoke-WSExplorerUpdate {
    <#
    .SYNOPSIS
        Atualiza (refresh) ou reinicia (restart) o Explorador de Arquivos.
    #>
    param([ValidateSet('refresh', 'restart')][string]$action = 'refresh')
    if ($action -eq 'refresh') {
        if (-not ([System.Management.Automation.PSTypeName]'WinSpeedNative').Type) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class WinSpeedNative {
    [DllImport("user32.dll", CharSet = CharSet.Auto, SetLastError = false)]
    public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
}
"@
        }
        $result = [IntPtr]::Zero
        [void][WinSpeedNative]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [IntPtr]::Zero, 'ImmersiveColorSet', 0x2, 100, [ref]$result)
        [void][WinSpeedNative]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [IntPtr]::Zero, 'Environment', 0x2, 100, [ref]$result)
    } else {
        Write-WSLog "Reiniciando o Explorador de Arquivos..."
        $sessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId } | Stop-Process -Force -ErrorAction SilentlyContinue
        # O Windows costuma reabrir sozinho; so abre se ele nao voltar
        for ($i = 0; $i -lt 8; $i++) {
            Start-Sleep -Milliseconds 500
            if (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId }) { return }
        }
        Start-Process explorer.exe
    }
}

function Save-WSFile {
    <#
    .SYNOPSIS
        Baixa um arquivo mostrando o progresso na barra de status. Desiste se a internet parar
        de responder e tenta de novo; nunca deixa um arquivo pela metade no destino.
    #>
    param([string]$Uri, [string]$Destination, [string]$Label = 'arquivo', [int]$Attempts = 3)
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $folder = Split-Path $Destination -Parent
    if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
    $part = "$Destination.parcial"
    $before = [string]$sync.Status.Text
    for ($try = 1; $try -le $Attempts; $try++) {
        $response = $null; $stream = $null; $file = $null
        try {
            $request = [Net.HttpWebRequest]::Create($Uri)
            $request.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) WINSPEED'
            $request.Timeout = 30000
            $request.ReadWriteTimeout = 60000
            $response = $request.GetResponse()
            $total = [long]$response.ContentLength
            $stream = $response.GetResponseStream()
            $file = [IO.File]::Create($part)
            $buffer = New-Object byte[] 262144
            $read = 0L
            $lastPercent = -1
            while (($n = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $file.Write($buffer, 0, $n)
                $read += $n
                if ($total -gt 0) {
                    $percent = [int](($read / $total) * 100)
                    if ($percent -ne $lastPercent) {
                        Set-WSStatus -Text "Baixando $Label ($percent%)" -Percent $percent
                        $lastPercent = $percent
                    }
                }
            }
            $file.Close(); $file = $null
            if ($total -gt 0 -and $read -ne $total) { throw "o download foi interrompido" }
            Move-Item -LiteralPath $part -Destination $Destination -Force
            Set-WSStatus -Text $before -Percent -1
            return
        } catch {
            $reason = $_.Exception.Message
            if ($file) { $file.Close(); $file = $null }
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
            if ($try -ge $Attempts) { throw "N$([char]0x00E3)o foi poss$([char]0x00ED)vel baixar ${Label}: $reason" }
            Write-WSLog "Download de $Label falhou ($reason). Tentando de novo ($($try + 1) de $Attempts)..." -Level WARN
            Start-Sleep -Seconds 3
        } finally {
            if ($file) { $file.Close() }
            if ($stream) { $stream.Close() }
            if ($response) { $response.Close() }
        }
    }
}

function Test-WSLaptop {
    try {
        $type = (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PCSystemType
        return ($type -eq 2)
    } catch { return $false }
}


function Get-WSModuleText {
    <#
    .SYNOPSIS
        Devolve o codigo de um modulo opcional (pasta modulos/ ao lado do script ou baixado do GitHub).
        Usado em jobs com: . ([scriptblock]::Create($Modulo))
    #>
    param([Parameter(Mandatory)][ValidateSet('clone', 'svchost', 'defender')][string]$Name)
    if (-not $sync.Modules) { $sync.Modules = @{} }
    if ($sync.Modules[$Name]) { return $sync.Modules[$Name] }
    $local = @()
    if ($sync.ScriptDir) { $local += Join-Path $sync.ScriptDir "modulos\$Name.ps1" }
    $text = $null
    foreach ($f in $local) { if (Test-Path -LiteralPath $f) { $text = [IO.File]::ReadAllText($f); break } }
    if (-not $text) {
        $url = $(if ($sync.Url) { $sync.Url } else { $WSUrl }) -replace 'winspeed\.ps1$', "modulos/$Name.ps1"
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            # Com limite: algumas telas chamam isto na propria janela
            $request = [Net.HttpWebRequest]::Create($url)
            $request.Timeout = 15000
            $request.ReadWriteTimeout = 15000
            $response = $request.GetResponse()
            try { $text = (New-Object IO.StreamReader($response.GetResponseStream(), [Text.Encoding]::UTF8)).ReadToEnd() } finally { $response.Close() }
        } catch { throw "N$([char]0x00E3)o foi poss$([char]0x00ED)vel baixar o m$([char]0x00F3)dulo '$Name' ($url). Se o antiv$([char]0x00ED)rus bloqueou, adicione o endere$([char]0x00E7)o como confi$([char]0x00E1)vel. Detalhe: $($_.Exception.Message)" }
    }
    if ($text -notmatch 'WINSPEED') { throw "O m$([char]0x00F3)dulo '$Name' baixado n$([char]0x00E3)o $([char]0x00E9) v$([char]0x00E1)lido (o antiv$([char]0x00ED)rus ou a rede devolveu outra p$([char]0x00E1)gina)." }
    $sync.Modules[$Name] = $text
    return $text
}


function Get-WSChildProcesses {
    <#
    .SYNOPSIS
        Processos abertos a partir do WINSPEED (filhos, netos...), do mais novo ao mais antigo.
        O Explorador fica de fora: reiniciado por um ajuste, ele e "pai" de tudo o que o usuario abre.
    .PARAMETER Since
        So os abertos a partir desse momento.
    #>
    param([int]$ParentId = $PID, $Table, [datetime]$Since = [datetime]::MinValue)
    $all = if ($null -ne $Table) { @($Table) } else { @(Get-WSProcessTable) }
    $byParent = @{}
    $born = @{}
    foreach ($p in $all) {
        $born[[int]$p.ProcessId] = $p.CreationDate
        $k = [int]$p.ParentProcessId
        if (-not $byParent.ContainsKey($k)) { $byParent[$k] = New-Object System.Collections.ArrayList }
        [void]$byParent[$k].Add($p)
    }
    $found = @{}
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($ParentId)
    while ($queue.Count) {
        $p = [int]$queue.Dequeue()
        foreach ($c in @($byParent[$p])) {
            if ($null -eq $c) { continue }
            $id = [int]$c.ProcessId
            if ($id -eq $p -or $id -eq $ParentId -or $found.ContainsKey($id) -or $c.Name -eq 'explorer.exe') { continue }
            # O Windows reaproveita numeros de processo: o pai de verdade e mais velho que o filho
            if ($born[$p] -and $c.CreationDate -and $c.CreationDate -lt $born[$p]) { continue }
            if ($c.CreationDate -and $c.CreationDate -lt $Since) { continue }
            $found[$id] = $c
            $queue.Enqueue($id)
        }
    }
    return @($found.Values | Sort-Object CreationDate -Descending)
}

function Stop-WSCurrentJob {
    <#
    .SYNOPSIS
        Cancela a tarefa em andamento: fecha os programas que ela abriu (instalador, desinstalador,
        winget, msiexec...) e interrompe a tarefa.
    #>
    param([switch]$Force)
    $job = @($sync.Jobs | Where-Object { -not $_.Background }) | Select-Object -First 1
    if (-not $job) { return }
    # So o que foi aberto depois que a tarefa comecou: o navegador aberto por um link do WINSPEED nao entra
    $kids = @(Get-WSChildProcesses -Since $job.Started.AddSeconds(-1) | Where-Object { $_.Name -notin 'conhost.exe' })
    $names = (@($kids | ForEach-Object Name | Select-Object -Unique) -join ', ')
    if (-not $Force) {
        $msg = "Cancelar '$($job.Name)'?" + $(if ($names) { "`n`nV$([char]0x00E3)o ser fechados: $names" } else { '' }) + "`n`nSe for uma instala$([char]0x00E7)$([char]0x00E3)o ou desinstala$([char]0x00E7)$([char]0x00E3)o, o programa pode ficar pela metade; rode de novo depois."
        if ((Show-WSMessage -Message $msg -Title "Cancelar tarefa" -Buttons YesNo -Icon Warning) -ne 'Yes') { return }
    }
    $sync.Cancelling = $true
    $job | Add-Member -NotePropertyName Cancelled -NotePropertyValue $true -Force
    $job | Add-Member -NotePropertyName CancelledAt -NotePropertyValue (Get-Date) -Force
    Write-WSLog "Cancelando '$($job.Name)'..." -Level WARN
    foreach ($k in $kids) {
        try { Stop-Process -Id $k.ProcessId -Force -ErrorAction Stop; Write-WSLog "  fechado: $($k.Name) ($($k.ProcessId))" -Level WARN } catch { }
    }
    try { [void]$job.PowerShell.BeginStop($null, $null) } catch { }
    $sync.Cancelling = $false
}

#endregion

#region Drivers.ps1
# ============================================================================
#  Drivers: dispositivos com problema, atualizacoes, backup e restauracao
# ============================================================================

function Get-WSProblemDevices {
    <#
    .SYNOPSIS
        Lista os dispositivos com erro no Gerenciador de Dispositivos.
    #>
    $messages = @{
        1  = "N$([char]0x00E3)o est$([char]0x00E1) configurado corretamente"
        3  = "Driver corrompido ou sem mem$([char]0x00F3)ria suficiente"
        10 = "O dispositivo n$([char]0x00E3)o pode ser iniciado"
        12 = "N$([char]0x00E3)o h$([char]0x00E1) recursos livres suficientes"
        14 = "Precisa reiniciar o computador"
        18 = "Os drivers precisam ser reinstalados"
        19 = "Configura$([char]0x00E7)$([char]0x00E3)o no registro corrompida"
        21 = "O Windows est$([char]0x00E1) removendo o dispositivo"
        22 = "Dispositivo desativado"
        24 = "Dispositivo ausente ou com driver incompleto"
        28 = "Driver n$([char]0x00E3)o instalado"
        29 = "Desativado pelo firmware (BIOS)"
        31 = "N$([char]0x00E3)o est$([char]0x00E1) funcionando corretamente"
        32 = "O servi$([char]0x00E7)o do driver est$([char]0x00E1) desativado"
        37 = "O driver n$([char]0x00E3)o p$([char]0x00F4)de ser iniciado"
        39 = "Driver corrompido ou ausente"
        43 = "O dispositivo relatou um problema (erro 43)"
        48 = "Driver bloqueado por incompatibilidade"
        52 = "A assinatura digital do driver n$([char]0x00E3)o foi verificada"
    }
    $ignored = @(Get-WSIgnoredDevices | ForEach-Object { [string]$_.Id })
    $ignHw = @($ignored | Where-Object { $_ -like 'HW:*' } | ForEach-Object { $_.Substring(3) })
    $devices = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
        Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 0, 45 -and $ignored -notcontains [string]$_.PNPDeviceID -and -not (@($_.HardwareID) | Where-Object { $ignHw -contains $_ }) }
    foreach ($d in $devices) {
        $code = [int]$d.ConfigManagerErrorCode
        $msg = if ($messages.ContainsKey($code)) { $messages[$code] } else { "Problema no dispositivo" }
        $id = Get-WSDeviceIdentity -InstanceId ([string]$d.PNPDeviceID) -Name ([string]$d.Name) -Manufacturer ([string]$d.Manufacturer)
        $o = New-Object PSObject
        $o | Add-Member -NotePropertyName Name -NotePropertyValue $(if ($d.Name) { [string]$d.Name } else { "Dispositivo desconhecido" })
        $o | Add-Member -NotePropertyName Class -NotePropertyValue ([string]$d.PNPClass)
        $o | Add-Member -NotePropertyName Code -NotePropertyValue $code
        $o | Add-Member -NotePropertyName Message -NotePropertyValue "$msg (c$([char]0x00F3)digo $code)"
        $o | Add-Member -NotePropertyName DeviceId -NotePropertyValue ([string]$d.PNPDeviceID)
        $o | Add-Member -NotePropertyName HardwareIds -NotePropertyValue ([string[]]@($d.HardwareID))
        $o | Add-Member -NotePropertyName Missing -NotePropertyValue ($code -eq 28)
        $o | Add-Member -NotePropertyName Identity -NotePropertyValue $id
        $advice = Get-WSDeviceAdvice -Code $code -Usb:($id.Bus -eq 'USB')
        $block = $null; $setup = $null
        if ($code -eq 28) {
            $block = Get-WSDeviceInstallBlock -InstanceId ([string]$d.PNPDeviceID) -HardwareIds @($d.HardwareID) -ClassGuid ([string]$d.ClassGuid)
            $setup = Get-WSSetupApiInfo -InstanceId ([string]$d.PNPDeviceID)
            if ($setup.DriverName) {
                $extra = "o Windows reconhece como '$($setup.DriverName)'" + $(if ($setup.Inf) { " ($($setup.Inf))" } else { '' })
                $id.Summary = if ($id.Summary) { "$($id.Summary); $extra" } else { $extra.Substring(0, 1).ToUpper() + $extra.Substring(1) }
                if (-not $id.SearchText -or $id.SearchText -eq [string]$d.PNPDeviceID) { $id.SearchText = $setup.DriverName }
            }
            if ($block.Blocked) {
                $advice = "A instala$([char]0x00E7)$([char]0x00E3)o est$([char]0x00E1) proibida por uma pol$([char]0x00ED)tica do Windows: " + ($block.Reasons -join '; ') + ". O reparo salva uma c$([char]0x00F3)pia da pol$([char]0x00ED)tica, libera s$([char]0x00F3) este aparelho e instala o driver."
            } elseif ($setup.PolicyBlocked) {
                $advice = "O Windows registrou que a instala$([char]0x00E7)$([char]0x00E3)o foi barrada por pol$([char]0x00ED)tica, mas nenhuma restri$([char]0x00E7)$([char]0x00E3)o local foi encontrada; pode vir da empresa (dom$([char]0x00ED)nio/Intune) ou de outro otimizador. O reparo tenta reinstalar e mostra o que encontrar."
            }
        }
        $swc = ([string]$d.PNPDeviceID -match '^SWD\\' -or (@($d.HardwareID) -match '^SWC\\').Count -gt 0)
        if ($code -eq 28 -and $setup -and $setup.DriverName -match 'Voice Clarity|Clareza') {
            $advice = "Voice Clarity $([char]0x00E9) um efeito de $([char]0x00E1)udio da Microsoft (reduz ru$([char]0x00ED)do e eco do microfone) que o Windows Update instala como componente de software; n$([char]0x00E3)o $([char]0x00E9) uma pe$([char]0x00E7)a do PC. " + $(if ($block -and $block.Blocked) { "Uma pol$([char]0x00ED)tica est$([char]0x00E1) bloqueando a instala$([char]0x00E7)$([char]0x00E3)o: o Reparar libera s$([char]0x00F3) este item. " } else { '' }) + "Se continuar com c$([char]0x00F3)digo 28, este PC n$([char]0x00E3)o $([char]0x00E9) compat$([char]0x00ED)vel com ele e o aviso $([char]0x00E9) inofensivo: use Ignorar."
        } elseif ($code -eq 28 -and $swc -and -not ($block -and $block.Blocked)) {
            $advice += " $([char]0x00C9) um componente de software do Windows (n$([char]0x00E3)o uma pe$([char]0x00E7)a do PC); se o reparo n$([char]0x00E3)o resolver, $([char]0x00E9) seguro usar Ignorar."
        }
        $o | Add-Member -NotePropertyName SoftwareComponent -NotePropertyValue $swc
        $o | Add-Member -NotePropertyName Advice -NotePropertyValue $advice
        $o | Add-Member -NotePropertyName PolicyBlock -NotePropertyValue $block
        $o | Add-Member -NotePropertyName DriverName -NotePropertyValue $(if ($setup) { $setup.DriverName } else { $null })
        $o | Add-Member -NotePropertyName ClassGuid -NotePropertyValue ([string]$d.ClassGuid)
        $o
    }
}

function Get-WSVendorName {
    <#
    .SYNOPSIS
        Nome do fabricante a partir do codigo VID (USB) ou VEN (PCI).
    #>
    param([string]$Id, [string]$Bus)
    $usb = @{
        '045E' = 'Microsoft'; '046D' = 'Logitech'; '0BDA' = 'Realtek'; '8087' = 'Intel'; '0A12' = 'Cambridge Silicon Radio (Bluetooth)'; '1532' = 'Razer'
        '0781' = 'SanDisk'; '05AC' = 'Apple'; '04E8' = 'Samsung'; '2717' = 'Xiaomi'; '18D1' = 'Google/Android'; '0E8D' = 'MediaTek'; '1A86' = 'QinHeng (CH340)'
        '10C4' = 'Silicon Labs'; '0403' = 'FTDI'; '067B' = 'Prolific'; '0951' = 'Kingston'; '054C' = 'Sony'; '2109' = 'VIA Labs'; '0CF3' = 'Qualcomm Atheros'
        '13D3' = 'AzureWave'; '04CA' = 'Lite-On'; '0489' = 'Foxconn'; '0B05' = 'ASUS'; '1038' = 'SteelSeries'; '1B1C' = 'Corsair'; '046A' = 'Cherry'
        '093A' = 'PixArt'; '258A' = 'Sinowealth'; '3434' = 'Keychron'; '04F2' = 'Chicony'; '5986' = 'Bison (webcam)'; '0C45' = 'Microdia'; '1BCF' = 'Sunplus'
        '1D6B' = 'Linux Foundation'; '05E3' = 'Genesys Logic'; '0BB4' = 'HTC'; '22B8' = 'Motorola'; '12D1' = 'Huawei'; '2A70' = 'OnePlus'; '1004' = 'LG'
        '0FCE' = 'Sony Ericsson'; '17EF' = 'Lenovo'; '03F0' = 'HP'; '413C' = 'Dell'; '04A9' = 'Canon'; '04B8' = 'Epson'; '04F9' = 'Brother'; '0D8C' = 'C-Media (audio)'
        '1395' = 'Sennheiser/EPOS'; '0B0E' = 'Jabra'; '047F' = 'Plantronics'; '2357' = 'TP-Link'; '0846' = 'Netgear'; '0E0F' = 'VMware'; '0A5C' = 'Broadcom'
        '1209' = 'pid.codes (generico)'; '0483' = 'STMicroelectronics'; '2341' = 'Arduino'; '1A40' = 'Terminus (hub USB)'; '0424' = 'Microchip/SMSC'; '0451' = 'Texas Instruments'
        '174C' = 'ASMedia'; '152D' = 'JMicron'; '0BC2' = 'Seagate'; '1058' = 'Western Digital'; '0930' = 'Toshiba'; '048D' = 'ITE'; '0E6F' = 'PDP (controle)'
        '28DE' = 'Valve (Steam)'; '057E' = 'Nintendo'; '044F' = 'Thrustmaster'; '1430' = 'RedOctane'; '24AE' = 'Rapoo'; '1EA7' = 'SHARKOON'; '04D9' = 'Holtek'
    }
    $pci = @{
        '8086' = 'Intel'; '10DE' = 'NVIDIA'; '1002' = 'AMD'; '1022' = 'AMD'; '10EC' = 'Realtek'; '14E4' = 'Broadcom'; '168C' = 'Qualcomm Atheros'; '17CB' = 'Qualcomm'
        '1B21' = 'ASMedia'; '1969' = 'Qualcomm Atheros (Killer)'; '144D' = 'Samsung'; '15B7' = 'SanDisk/WD'; '1E0F' = 'Kioxia'; '1C5C' = 'SK hynix'; '126F' = 'Silicon Motion'
        '1987' = 'Phison'; '2646' = 'Kingston'; '1912' = 'Renesas'; '1106' = 'VIA'; '1814' = 'Ralink/MediaTek'; '14C3' = 'MediaTek'; '1217' = 'O2Micro'; '1180' = 'Ricoh'
        '1B4B' = 'Marvell'; '1D6A' = 'Aquantia'; '1AE0' = 'Google'; '1414' = 'Microsoft (Hyper-V)'; '15AD' = 'VMware'; '80EE' = 'VirtualBox'; '1AF4' = 'Red Hat (VirtIO)'
        '1C00' = 'ENE'; '1D97' = 'Shenzhen Longsys'; '1CC1' = 'ADATA'; '1DBE' = 'INNOGRIT'; '1E4B' = 'MAXIO'; '197B' = 'JMicron'
    }
    $Id = "$Id".ToUpper()
    if ($Bus -eq 'USB') { if ($usb.ContainsKey($Id)) { return $usb[$Id] } }
    elseif ($pci.ContainsKey($Id)) { return $pci[$Id] }
    return $null
}

function Get-WSDeviceIdentity {
    <#
    .SYNOPSIS
        Descobre qual e o aparelho de verdade por tras de um nome generico
        (ex.: "USB Composite Device"): fabricante, VID/PID, nome que o aparelho
        informa, porta USB e dispositivos filhos.
    #>
    param([string]$InstanceId, [string]$Name, [string]$Manufacturer)
    $ErrorActionPreference = 'Continue'
    $bus = ($InstanceId -split '\\')[0].ToUpper()
    $vendorId = $null; $productId = $null
    if ($InstanceId -match 'VID_([0-9A-F]{4})&PID_([0-9A-F]{4})') { $vendorId = $Matches[1]; $productId = $Matches[2]; $busKind = 'USB' }
    elseif ($InstanceId -match 'VEN_([0-9A-F]{4})&DEV_([0-9A-F]{4})') { $vendorId = $Matches[1]; $productId = $Matches[2]; $busKind = 'PCI' }
    else { $busKind = $bus }
    if ($bus -in 'USB', 'USBSTOR', 'HID') { $busKind = 'USB' }
    $vendor = if ($vendorId) { Get-WSVendorName -Id $vendorId -Bus $busKind } else { $null }
    $reported = $null; $location = $null; $children = @()
    if (Get-Command Get-PnpDeviceProperty -ErrorAction SilentlyContinue) {
        try {
            $props = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc', 'DEVPKEY_Device_LocationInfo', 'DEVPKEY_Device_Children' -ErrorAction SilentlyContinue
            foreach ($p in $props) {
                switch ($p.KeyName) {
                    'DEVPKEY_Device_BusReportedDeviceDesc' { $reported = [string]$p.Data }
                    'DEVPKEY_Device_LocationInfo' { $location = [string]$p.Data }
                    'DEVPKEY_Device_Children' { $children = @($p.Data) }
                }
            }
        } catch { }
    }
    $childNames = @()
    foreach ($c in ($children | Select-Object -First 4)) {
        $cn = (Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($c -replace '\\', '\\')) -ErrorAction SilentlyContinue).Name
        if ($cn) { $childNames += $cn }
    }
    if ($location -match 'Port_#0*(\d+)\.Hub_#0*(\d+)') { $location = "porta USB $($Matches[1]) do hub $($Matches[2])" }
    $parts = @()
    if ($reported -and $reported -ne $Name) { $parts += $reported }
    if ($vendor) { $parts += $vendor }
    elseif ($Manufacturer -and $Manufacturer -notmatch '^\(|Standard|Microsoft|Padr') { $parts += $Manufacturer }
    if ($vendorId) { $parts += $(if ($busKind -eq 'USB') { "VID $vendorId / PID $productId" } else { "fabricante $vendorId / modelo $productId" }) }
    if ($location) { $parts += $location }
    if ($childNames.Count) { $parts += "inclui: " + ($childNames -join ', ') }
    $r = New-Object PSObject
    $r | Add-Member -NotePropertyName Bus -NotePropertyValue $busKind
    $r | Add-Member -NotePropertyName VendorId -NotePropertyValue $vendorId
    $r | Add-Member -NotePropertyName ProductId -NotePropertyValue $productId
    $r | Add-Member -NotePropertyName Vendor -NotePropertyValue $vendor
    $r | Add-Member -NotePropertyName ReportedName -NotePropertyValue $reported
    $r | Add-Member -NotePropertyName Location -NotePropertyValue $location
    $r | Add-Member -NotePropertyName Children -NotePropertyValue ([string[]]$childNames)
    $r | Add-Member -NotePropertyName Summary -NotePropertyValue ($parts -join '  |  ')
    $r | Add-Member -NotePropertyName SearchText -NotePropertyValue $(if ($vendorId) { if ($busKind -eq 'USB') { "VID_$vendorId PID_$productId" } else { "VEN_$vendorId DEV_$productId" } } else { $InstanceId })
    return $r
}

function Get-WSDeviceAdvice {
    <#
    .SYNOPSIS
        O que o botao Reparar vai tentar, conforme o codigo de erro.
    #>
    param([int]$Code, [switch]$Usb)
    switch ($Code) {
        22 { return "O reparo reativa o dispositivo." }
        28 { return "O reparo procura o driver no Windows e no cat$([char]0x00E1)logo do fabricante e instala." }
        14 { return "Reinicie o computador para o dispositivo voltar a funcionar." }
        29 { return "Est$([char]0x00E1) desligado na BIOS/UEFI. Entre na configura$([char]0x00E7)$([char]0x00E3)o da placa-m$([char]0x00E3)e e ative o recurso." }
        12 { return "O reparo reinstala o dispositivo para o Windows redistribuir os recursos." }
        { $_ -in 48, 52 } { return "O reparo procura uma vers$([char]0x00E3)o compat$([char]0x00ED)vel e assinada do driver e instala." }
        default {
            if ($Usb) { return "O reparo desliga a economia de energia do USB, reinicia o aparelho, reinstala o driver e, se preciso, baixa um driver novo. Se n$([char]0x00E3)o resolver: troque de porta (de prefer$([char]0x00EA)ncia atr$([char]0x00E1)s do gabinete, sem hub) e teste o cabo." }
            return "O reparo reinicia o dispositivo, reinstala o driver e, se preciso, baixa um driver novo do fabricante."
        }
    }
}

function Get-WSDeviceErrorCode {
    param([string]$InstanceId)
    $d = Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($InstanceId -replace '\\', '\\')) -ErrorAction SilentlyContinue
    if (-not $d) { return -1 }
    return [int]$d.ConfigManagerErrorCode
}

function Disable-WSUsbPowerSaving {
    <#
    .SYNOPSIS
        Desliga a suspensao seletiva do USB e o "permitir que o computador desligue
        este dispositivo" no aparelho e nos hubs USB.
    #>
    param([string]$InstanceId)
    $ErrorActionPreference = 'Continue'
    $usbGroup = '2a737441-1930-4402-8d77-b2bebba308a3'; $suspend = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    & powercfg.exe /setacvalueindex SCHEME_CURRENT $usbGroup $suspend 0 2>&1 | Out-Null
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT $usbGroup $suspend 0 2>&1 | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
    $n = 0
    foreach ($p in (Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable -ErrorAction SilentlyContinue)) {
        $iid = ($p.InstanceName -replace '_\d+$', '')
        if ($iid -like 'USB\*' -or ($InstanceId -and $iid -eq $InstanceId)) {
            if ($p.Enable) { try { Set-CimInstance -InputObject $p -Property @{ Enable = $false } -ErrorAction Stop; $n++ } catch { } }
        }
    }
    Write-WSLog "Economia de energia do USB desligada ($n dispositivo(s) USB n$([char]0x00E3)o ser$([char]0x00E3)o mais desligados pelo Windows)." -Level OK
}

function Restart-WSDevice {
    param([string]$InstanceId)
    $ErrorActionPreference = 'Continue'
    $out = & pnputil.exe /restart-device "$InstanceId" 2>&1
    if ($LASTEXITCODE -eq 0) { return }
    # Windows sem /restart-device: desativa e ativa
    Disable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction SilentlyContinue
}

function Repair-WSDevice {
    <#
    .SYNOPSIS
        Tenta consertar um dispositivo com erro, do passo mais leve ao mais forte,
        conferindo depois de cada passo se o erro sumiu.
    #>
    param([Parameter(Mandatory)][string]$InstanceId, [string[]]$HardwareIds, [string]$Name)
    $ErrorActionPreference = 'Continue'
    $steps = New-Object System.Collections.Generic.List[string]
    $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
    $label = if ($Name) { $Name } else { $InstanceId }
    Write-WSLog "Reparando $label (c$([char]0x00F3)digo $code)"
    $ok = { param($c) $c -eq 0 -or $c -eq -1 }
    $isUsb = $InstanceId -match '^(USB|HID|USBSTOR)\\'

    if ($code -eq 14) { $sync.RestartNeeded = $true; $steps.Add("O Windows pede para reiniciar o computador."); }
    if ($code -eq 29) { $steps.Add("O dispositivo est$([char]0x00E1) desligado na BIOS/UEFI. Ative-o na configura$([char]0x00E7)$([char]0x00E3)o da placa-m$([char]0x00E3)e.") }
    if ($code -in 14, 29) { return [pscustomobject]@{ Fixed = $false; Code = $code; Steps = [string[]]$steps } }

    if ($code -eq 28) {
        $dev = Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($InstanceId -replace '\\', '\\')) -ErrorAction SilentlyContinue
        $classGuid = if ($dev) { [string]$dev.ClassGuid } else { '' }
        $ids = if ($HardwareIds) { $HardwareIds } elseif ($dev) { [string[]]@($dev.HardwareID) } else { @() }
        $block = Get-WSDeviceInstallBlock -InstanceId $InstanceId -HardwareIds $ids -ClassGuid $classGuid
        if ($block.Blocked) {
            Set-WSStatus -Text "Liberando a pol$([char]0x00ED)tica de instala$([char]0x00E7)$([char]0x00E3)o" -Percent 15
            $bak = Clear-WSDeviceInstallBlock -Block $block -InstanceId $InstanceId -HardwareIds $ids -ClassGuid $classGuid
            $steps.Add("Pol$([char]0x00ED)tica que proibia a instala$([char]0x00E7)$([char]0x00E3)o liberada (" + ($block.Reasons -join '; ') + "). C$([char]0x00F3)pia da pol$([char]0x00ED)tica original: $bak")
            & pnputil.exe /scan-devices 2>&1 | Out-Null
            Start-Sleep -Seconds 5
            $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        } elseif ((Get-WSSetupApiInfo -InstanceId $InstanceId).PolicyBlocked) {
            $steps.Add("O Windows barrou a instala$([char]0x00E7)$([char]0x00E3)o por pol$([char]0x00ED)tica, mas n$([char]0x00E3)o h$([char]0x00E1) restri$([char]0x00E7)$([char]0x00E3)o local neste PC. Se o PC $([char]0x00E9) de empresa, a regra vem do dom$([char]0x00ED)nio/Intune; sen$([char]0x00E3)o, veja em gpedit.msc > Configura$([char]0x00E7)$([char]0x00E3)o do Computador > Modelos Administrativos > Sistema > Instala$([char]0x00E7)$([char]0x00E3)o de Dispositivo > Restri$([char]0x00E7)$([char]0x00F5)es.")
        }
    }

    if ($code -eq 22) {
        Set-WSStatus -Text "Reativando $label" -Percent 20
        Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        $steps.Add("Dispositivo reativado.")
    }
    if (-not (& $ok $code) -and $isUsb) {
        Set-WSStatus -Text "Desligando a economia de energia do USB" -Percent 25
        Disable-WSUsbPowerSaving -InstanceId $InstanceId
        $steps.Add("Economia de energia do USB desligada.")
    }
    if (-not (& $ok $code) -and $code -ne 28) {
        Set-WSStatus -Text "Reiniciando $label" -Percent 40
        Restart-WSDevice -InstanceId $InstanceId
        Start-Sleep -Seconds 3
        $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        $steps.Add("Dispositivo reiniciado.")
    }
    if (-not (& $ok $code)) {
        Set-WSStatus -Text "Reinstalando $label" -Percent 55
        & pnputil.exe /remove-device "$InstanceId" 2>&1 | Out-Null
        Start-Sleep -Seconds 2
        & pnputil.exe /scan-devices 2>&1 | Out-Null
        Start-Sleep -Seconds 5
        $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
        $steps.Add("Dispositivo removido e detectado de novo (driver reinstalado).")
    }
    if (-not (& $ok $code) -and $HardwareIds) {
        Set-WSStatus -Text "Procurando driver do fabricante" -Percent 70
        $drv = Find-WSCatalogDriver -HardwareIds $HardwareIds
        if ($drv) {
            $r = Install-WSCatalogDriver -Driver $drv
            if ($r.Installed) {
                $steps.Add("Driver do fabricante instalado: $($drv.Title).")
                Start-Sleep -Seconds 3
                $code = Get-WSDeviceErrorCode -InstanceId $InstanceId
            } else { $steps.Add("O driver $($drv.Title) foi baixado, mas o Windows n$([char]0x00E3)o o aceitou para este aparelho.") }
        } else { $steps.Add("Nenhum driver deste aparelho no cat$([char]0x00E1)logo do fabricante.") }
    }
    $fixed = & $ok $code
    if ($fixed) { Write-WSLog "$label voltou a funcionar." -Level OK }
    else {
        if ($isUsb) { $steps.Add("Ainda com erro (c$([char]0x00F3)digo $code). Troque de porta USB (prefira as de tr$([char]0x00E1)s do gabinete, sem hub), teste outro cabo e reinicie o computador. Se o erro seguir em outro PC, o aparelho est$([char]0x00E1) com defeito.") }
        else { $steps.Add("Ainda com erro (c$([char]0x00F3)digo $code). Reinicie o computador e tente de novo; se continuar, atualize a BIOS e o chipset pelo site do fabricante.") }
        Write-WSLog "$label continua com erro (c$([char]0x00F3)digo $code)." -Level WARN
    }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Fixed = [bool]$fixed; Code = $code; Steps = [string[]]$steps }
}

# ---------------------------------------------------------------------------
#  Drivers direto do fabricante: Catalogo do Microsoft Update e NVIDIA
# ---------------------------------------------------------------------------

function Get-WSCatalogQueries {
    <#
    .SYNOPSIS
        Transforma IDs de hardware em buscas para o catalogo, da mais especifica a mais geral.
    #>
    param([string[]]$HardwareIds)
    $q = New-Object System.Collections.Generic.List[string]
    foreach ($h in $HardwareIds) {
        if (-not $h) { continue }
        $h = $h.ToUpper()
        if ($h -match 'VID_([0-9A-F]{4})&PID_([0-9A-F]{4})') { $c = "VID_$($Matches[1])&PID_$($Matches[2])" }
        elseif ($h -match '(VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}&SUBSYS_[0-9A-F]{8})') { $c = $Matches[1] }
        elseif ($h -match '(VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4})') { $c = $Matches[1] }
        elseif ($h -match '^ACPI\\(?:VEN_)?([A-Z0-9]{3,4})&?(?:DEV_)?([0-9A-F]{4})') { $c = "ACPI\$($Matches[1])$($Matches[2])" }
        else { $c = $h -replace '&REV_[0-9A-F]+', '' }
        if (-not $q.Contains($c)) { $q.Add($c) }
        if ($q.Count -ge 3) { break }
    }
    return [string[]]$q
}

function Search-WSCatalog {
    <#
    .SYNOPSIS
        Busca no Catalogo do Microsoft Update (onde os fabricantes publicam os drivers).
    #>
    param([string]$Query)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $url = 'https://www.catalog.update.microsoft.com/Search.aspx?q=' + [uri]::EscapeDataString($Query)
    $html = (Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) WINSPEED' -TimeoutSec 40 -ErrorAction Stop).Content
    $rows = [regex]::Matches($html, '<tr id="([0-9a-f-]{36})_R\d+"[^>]*>(.*?)</tr>', 'Singleline')
    foreach ($m in $rows) {
        $cells = [regex]::Matches($m.Groups[2].Value, '<td[^>]*>(.*?)</td>', 'Singleline') | ForEach-Object { ([regex]::Replace(([regex]::Replace($_.Groups[1].Value, '<[^>]+>', ' ')), '\s+', ' ')).Trim() }
        $cells = @($cells)
        if ($cells.Count -lt 7) { continue }
        $ver = $null; try { $ver = [version]$cells[5] } catch { }
        $date = $null; try { $date = [datetime]::ParseExact($cells[4], 'M/d/yyyy', [Globalization.CultureInfo]::InvariantCulture) } catch { }
        $o = New-Object PSObject
        $o | Add-Member -NotePropertyName Id -NotePropertyValue $m.Groups[1].Value
        $o | Add-Member -NotePropertyName Title -NotePropertyValue ([System.Net.WebUtility]::HtmlDecode($cells[1]))
        $o | Add-Member -NotePropertyName Products -NotePropertyValue ([System.Net.WebUtility]::HtmlDecode($cells[2]))
        $o | Add-Member -NotePropertyName Classification -NotePropertyValue $cells[3]
        $o | Add-Member -NotePropertyName Date -NotePropertyValue $date
        $o | Add-Member -NotePropertyName Version -NotePropertyValue $ver
        $o | Add-Member -NotePropertyName Size -NotePropertyValue (($cells[6] -split ' ')[0..1] -join ' ')
        $o
    }
}

function Find-WSCatalogDriver {
    <#
    .SYNOPSIS
        Encontra o driver mais novo para Windows 10/11 (x64) que serve nos IDs de hardware informados.
        Com -NewerThan, so devolve se for mais novo que a versao instalada.
    #>
    param([string[]]$HardwareIds, [string]$NewerThan)
    $ErrorActionPreference = 'Continue'
    $installed = $null; if ($NewerThan) { try { $installed = [version]$NewerThan } catch { } }
    foreach ($q in (Get-WSCatalogQueries -HardwareIds $HardwareIds)) {
        try { $found = @(Search-WSCatalog -Query $q) } catch { Write-WSLog "Cat$([char]0x00E1)logo do Microsoft Update indispon$([char]0x00ED)vel: $($_.Exception.Message)" -Level WARN; return $null }
        $ok = @($found | Where-Object {
                $_.Version -and $_.Classification -like 'Drivers*' -and $_.Products -match 'Windows 1[01]' -and
                $_.Title -notmatch 'ARM64' -and $_.Products -notmatch 'ARM64'
            } | Sort-Object Version, Date -Descending)
        if ($ok.Count -eq 0) { continue }
        $best = $ok[0]
        if ($installed -and $best.Version -le $installed) { return $null }
        return $best
    }
    return $null
}

function Get-WSCatalogDownloadUrl {
    param([string]$Id)
    $body = 'updateIDs=' + [uri]::EscapeDataString('[{"size":0,"languages":"","uidInfo":"' + $Id + '","updateID":"' + $Id + '"}]')
    $html = (Invoke-WebRequest -Uri 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) WINSPEED' -TimeoutSec 40 -ErrorAction Stop).Content
    $m = [regex]::Matches($html, "files\[\d+\]\.url = '([^']+)'")
    return @($m | ForEach-Object { $_.Groups[1].Value })
}

function Save-WSDownload {
    <#
    .SYNOPSIS
        Baixa um arquivo. Sem BITS: ele repete a conexao por ate 14 dias sem avisar.
    #>
    param([string]$Url, [string]$Path)
    Save-WSFile -Uri $Url -Destination $Path -Label ([IO.Path]::GetFileName($Path))
    if (-not (Test-Path $Path)) { throw "Download falhou: $Url" }
}

function Install-WSCatalogDriver {
    <#
    .SYNOPSIS
        Baixa o pacote do catalogo, extrai e instala com o pnputil. O Windows so troca
        o driver se o novo servir no aparelho e for melhor que o atual.
    #>
    param([Parameter(Mandatory)]$Driver)
    $ErrorActionPreference = 'Continue'
    $dir = Join-Path $sync.dir "drivers\$($Driver.Id)"
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item $dir -ItemType Directory -Force | Out-Null
    Write-WSLog "Baixando do fabricante: $($Driver.Title) ($($Driver.Size))"
    $urls = @(Get-WSCatalogDownloadUrl -Id $Driver.Id)
    if ($urls.Count -eq 0) { Write-WSLog "O cat$([char]0x00E1)logo n$([char]0x00E3)o devolveu o link de download." -Level WARN; return [pscustomobject]@{ Installed = $false } }
    $i = 0
    foreach ($u in $urls) {
        $i++
        $file = Join-Path $dir ("pacote$i" + [IO.Path]::GetExtension(([uri]$u).AbsolutePath))
        Save-WSDownload -Url $u -Path $file
        $x = Join-Path $dir "x$i"
        New-Item $x -ItemType Directory -Force | Out-Null
        & expand.exe -F:* "$file" "$x" 2>&1 | Out-Null
        # Alguns pacotes trazem outro .cab dentro
        foreach ($inner in (Get-ChildItem $x -Filter *.cab -Recurse -ErrorAction SilentlyContinue)) { & expand.exe -F:* "$($inner.FullName)" "$($inner.DirectoryName)" 2>&1 | Out-Null }
    }
    if (-not (Get-ChildItem $dir -Filter *.inf -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) {
        Write-WSLog "O pacote baixado n$([char]0x00E3)o tem drivers (.inf)." -Level WARN
        return [pscustomobject]@{ Installed = $false }
    }
    $out = & pnputil.exe /add-driver "$dir\*.inf" /subdirs /install 2>&1
    $code = $LASTEXITCODE
    foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
    # 0 = ok; 3010 = ok, reiniciar; 259 = nada a fazer (driver atual ja e melhor)
    if ($code -eq 3010) { $sync.RestartNeeded = $true }
    $installed = $code -in 0, 3010
    if ($installed) { Write-WSLog "Driver instalado: $($Driver.Title)" -Level OK } else { Write-WSLog "O Windows n$([char]0x00E3)o trocou o driver (c$([char]0x00F3)digo $code)." -Level WARN }
    return [pscustomobject]@{ Installed = $installed; ExitCode = $code }
}

function ConvertTo-WSNvidiaVersion {
    # 32.0.15.6094 -> 560.94
    param([string]$DriverVersion)
    $d = ($DriverVersion -replace '\D', '')
    if ($d.Length -lt 5) { return $null }
    $d = $d.Substring($d.Length - 5)
    return "{0}.{1}" -f $d.Substring(0, 3), $d.Substring(3)
}

function Find-WSNvidiaDriver {
    <#
    .SYNOPSIS
        Consulta o site da NVIDIA pelo driver Game Ready mais novo da placa instalada.
    #>
    param([string]$GpuName)
    $ErrorActionPreference = 'Continue'
    $gpu = if ($GpuName) { [pscustomobject]@{ Name = $GpuName; DriverVersion = '' } } else { Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1 }
    if (-not $gpu) { return $null }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $name = ($gpu.Name -replace '^NVIDIA\s+', '').Trim()
    $xml = [xml](Invoke-WebRequest -Uri 'https://www.nvidia.com/Download/API/lookupValueSearch.aspx?TypeID=3' -UseBasicParsing -TimeoutSec 40 -ErrorAction Stop).Content
    $entry = $xml.LookupValueSearch.LookupValues.LookupValue | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $entry) { $entry = $xml.LookupValueSearch.LookupValues.LookupValue | Where-Object { $name -like "$($_.Name)*" } | Sort-Object { $_.Name.Length } -Descending | Select-Object -First 1 }
    if (-not $entry) { Write-WSLog "Placa $name n$([char]0x00E3)o encontrada na lista da NVIDIA." -Level WARN; return $null }
    $api = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=$($entry.ParentID)&pfid=$($entry.Value)&osID=57&languageCode=1033&isWHQL=1&dch=1&sort1=0&numberOfResults=1"
    $json = (Invoke-WebRequest -Uri $api -UseBasicParsing -TimeoutSec 40 -ErrorAction Stop).Content | ConvertFrom-Json
    $info = @($json.IDS)[0].downloadInfo
    if (-not $info -or -not $info.DownloadURL) { return $null }
    $current = ConvertTo-WSNvidiaVersion -DriverVersion $gpu.DriverVersion
    $newer = $true
    if ($current) { try { $newer = ([version]$info.Version -gt [version]$current) } catch { } }
    $o = New-Object PSObject
    $o | Add-Member -NotePropertyName Gpu -NotePropertyValue $gpu.Name
    $o | Add-Member -NotePropertyName Version -NotePropertyValue ([string]$info.Version)
    $o | Add-Member -NotePropertyName Installed -NotePropertyValue $current
    $o | Add-Member -NotePropertyName Newer -NotePropertyValue $newer
    $o | Add-Member -NotePropertyName Url -NotePropertyValue ([string]$info.DownloadURL)
    $o | Add-Member -NotePropertyName Size -NotePropertyValue ([string]$info.DownloadURLFileSize)
    return $o
}

function Install-WSNvidiaDriver {
    <#
    .SYNOPSIS
        Baixa o instalador oficial da NVIDIA e instala em modo silencioso (sem reiniciar).
    #>
    param([Parameter(Mandatory)]$Driver)
    $ErrorActionPreference = 'Continue'
    if ($Driver.Url -notmatch '^https://[a-z0-9.-]+\.nvidia\.com/') { throw "Link de download inesperado: $($Driver.Url)" }
    $file = Join-Path $sync.dir "drivers\nvidia-$($Driver.Version).exe"
    if (-not (Test-Path $file)) {
        Write-WSLog "Baixando o driver NVIDIA $($Driver.Version) ($($Driver.Size)). Pode demorar..."
        Set-WSStatus -Text "Baixando o driver NVIDIA $($Driver.Version) ($($Driver.Size))" -Percent -1
        Save-WSDownload -Url $Driver.Url -Path $file
    }
    $sig = Get-AuthenticodeSignature -FilePath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'NVIDIA') {
        Remove-Item $file -Force -ErrorAction SilentlyContinue
        throw "A assinatura digital do instalador da NVIDIA n$([char]0x00E3)o confere. Download descartado."
    }
    Set-WSStatus -Text "Instalando o driver NVIDIA $($Driver.Version) (a tela pode piscar)" -Percent -1
    Write-WSLog "Instalando o driver NVIDIA $($Driver.Version). A tela pode piscar algumas vezes."
    $p = Invoke-WSProcess -FilePath $file -Arguments '-s', '-noreboot', '-noeula' -WindowStyle Normal -Label "O instalador da NVIDIA"
    $ok = $p.ExitCode -in 0, 1
    $sync.RestartNeeded = $true
    if ($ok) { Write-WSLog "Driver NVIDIA $($Driver.Version) instalado." -Level OK } else { Write-WSLog "O instalador da NVIDIA terminou com c$([char]0x00F3)digo $($p.ExitCode)." -Level WARN }
    return [pscustomobject]@{ Installed = $ok; ExitCode = $p.ExitCode }
}

function Update-WSDriverFromVendor {
    <#
    .SYNOPSIS
        Atualiza um driver direto da fonte do fabricante: NVIDIA pelo site da NVIDIA,
        os demais pelo Catalogo do Microsoft Update. Devolve Status updated/current/notfound/failed.
    #>
    param([Parameter(Mandatory)]$Driver)
    $ErrorActionPreference = 'Continue'
    $r = New-Object PSObject
    $r | Add-Member -NotePropertyName Name -NotePropertyValue $Driver.Name
    $r | Add-Member -NotePropertyName Status -NotePropertyValue 'notfound'
    $r | Add-Member -NotePropertyName Version -NotePropertyValue $null
    $r | Add-Member -NotePropertyName Source -NotePropertyValue $null
    try {
        if ($Driver.Class -eq 'DISPLAY' -and "$($Driver.Provider) $($Driver.Name)" -match 'NVIDIA') {
            $nv = Find-WSNvidiaDriver -GpuName $Driver.Name
            if ($nv) {
                $nv.Installed = ConvertTo-WSNvidiaVersion -DriverVersion $Driver.Version
                try { $nv.Newer = ([version]$nv.Version -gt [version]$nv.Installed) } catch { }
                $r.Source = 'NVIDIA'; $r.Version = $nv.Version
                if (-not $nv.Newer) { $r.Status = 'current'; return $r }
                $i = Install-WSNvidiaDriver -Driver $nv
                $r.Status = if ($i.Installed) { 'updated' } else { 'failed' }
                return $r
            }
        }
        $ids = @($Driver.HardwareId) | Where-Object { $_ }
        if (-not $ids) { return $r }
        $any = Find-WSCatalogDriver -HardwareIds $ids
        if (-not $any) { return $r }
        $r.Source = "Cat$([char]0x00E1)logo do Microsoft Update"
        $r.Version = [string]$any.Version
        $cur = $null; try { $cur = [version]$Driver.Version } catch { }
        if ($cur -and $any.Version -le $cur) { $r.Status = 'current'; return $r }
        $i = Install-WSCatalogDriver -Driver $any
        # Confere no aparelho: o Windows so troca se o driver novo for o mais adequado
        $now = if ($Driver.DeviceId) { Get-WSDeviceDriverVersion -DeviceId $Driver.DeviceId } else { $null }
        if ($now -and $cur) {
            $r.Status = if ([version]$now -gt $cur) { 'updated' } else { 'kept' }
            if ($r.Status -eq 'kept') { Write-WSLog "$($Driver.Name): o Windows manteve a vers$([char]0x00E3)o $($Driver.Version), que $([char]0x00E9) a mais adequada para este aparelho." }
        } else {
            $r.Status = if ($i.Installed) { 'updated' } else { 'failed' }
        }
    } catch {
        Write-WSLog "Falha ao atualizar $($Driver.Name): $($_.Exception.Message)" -Level WARN
        $r.Status = 'failed'
    }
    return $r
}

function Get-WSDeviceDriverVersion {
    param([string]$DeviceId)
    $d = Get-CimInstance Win32_PnPSignedDriver -Filter ("DeviceID='{0}'" -f ($DeviceId -replace '\\', '\\')) -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($d) { return [string]$d.DriverVersion }
    return $null
}

function Update-WSAllVendorDrivers {
    <#
    .SYNOPSIS
        Confere todos os drivers de fabricantes e instala as versoes mais novas.
    #>
    $list = @(Get-WSInstalledDrivers | Where-Object { $_.HardwareId })
    $results = @()
    $i = 0
    foreach ($d in $list) {
        $i++
        Set-WSStatus -Text "Conferindo no fabricante: $($d.Name) ($i de $($list.Count))" -Percent ([int]($i / [Math]::Max(1, $list.Count) * 100))
        $results += Update-WSDriverFromVendor -Driver $d
    }
    return $results
}

function Get-WSInstalledDrivers {
    <#
    .SYNOPSIS
        Drivers de fabricantes (exceto os genericos da Microsoft), com versao e data.
    #>
    $now = Get-Date
    Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop |
        Where-Object { $_.DeviceName -and $_.DriverProviderName -and $_.DriverProviderName -notmatch '^(Microsoft|Generic|\(Standard)' } |
        Sort-Object DeviceClass, DeviceName -Unique |
        ForEach-Object {
            $date = $_.DriverDate
            $age = if ($date) { [Math]::Round((($now - $date).TotalDays / 365), 1) } else { $null }
            [pscustomobject]@{
                Name     = [string]$_.DeviceName
                Class    = [string]$_.DeviceClass
                Provider = [string]$_.DriverProviderName
                Version  = [string]$_.DriverVersion
                Date     = if ($date) { $date.ToString('dd/MM/yyyy') } else { '' }
                Years    = $age
                Inf      = [string]$_.InfName
                HardwareId = [string]$_.HardWareID
                DeviceId = [string]$_.DeviceID
            }
        }
}

function Find-WSDriverUpdates {
    <#
    .SYNOPSIS
        Procura drivers novos no Windows Update (mesma fonte de "Atualizacoes opcionais").
    #>
    Write-WSLog "Procurando drivers no Windows Update. Isso pode levar alguns minutos..."
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    $searcher.ServerSelection = 2   # Windows Update (ignora WSUS)
    $result = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
    $list = foreach ($u in $result.Updates) {
        $date = try { ([datetime]$u.DriverVerDate).ToString('dd/MM/yyyy') } catch { '' }
        [pscustomobject]@{
            Id           = [string]$u.Identity.UpdateID
            Title        = [string]$u.Title
            Class        = [string]$u.DriverClass
            Manufacturer = [string]$u.DriverManufacturer
            Model        = [string]$u.DriverModel
            Date         = $date
            SizeMB       = [Math]::Round($u.MaxDownloadSize / 1MB, 1)
        }
    }
    Write-WSLog ("Drivers dispon$([char]0x00ED)veis no Windows Update: {0}" -f @($list).Count) -Level OK
    return $list
}

function Install-WSDriverUpdates {
    <#
    .SYNOPSIS
        Baixa e instala as atualizacoes de driver escolhidas (pelo UpdateID).
    #>
    param([string[]]$Ids)
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'WINSPEED'
    $searcher = $session.CreateUpdateSearcher()
    $searcher.ServerSelection = 2
    Set-WSStatus -Text "Localizando os drivers escolhidos" -Percent 5
    $result = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $result.Updates) {
        if ($Ids -contains [string]$u.Identity.UpdateID) {
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$coll.Add($u)
        }
    }
    if ($coll.Count -eq 0) { Write-WSLog "Nenhum dos drivers escolhidos est$([char]0x00E1) mais dispon$([char]0x00ED)vel." -Level WARN; return }
    Set-WSStatus -Text "Baixando $($coll.Count) driver(s)" -Percent 20
    $dl = $session.CreateUpdateDownloader()
    $dl.Updates = $coll
    [void]$dl.Download()
    Set-WSStatus -Text "Instalando $($coll.Count) driver(s)" -Percent 60
    $installer = $session.CreateUpdateInstaller()
    $installer.Updates = $coll
    $res = $installer.Install()
    $ok = 0
    for ($i = 0; $i -lt $coll.Count; $i++) {
        $code = $res.GetUpdateResult($i).ResultCode
        $title = $coll.Item($i).Title
        if ($code -in 2, 3) { $ok++; Write-WSLog "Instalado: $title" -Level OK }
        else { Write-WSLog "Falhou (c$([char]0x00F3)digo $code): $title" -Level WARN }
    }
    if ($res.RebootRequired) { $sync.RestartNeeded = $true; Write-WSLog "Reinicie o computador para concluir a instala$([char]0x00E7)$([char]0x00E3)o dos drivers." -Level WARN }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Installed = $ok; Total = $coll.Count; Reboot = [bool]$res.RebootRequired }
}

function Backup-WSDrivers {
    <#
    .SYNOPSIS
        Exporta todos os drivers de terceiros para uma pasta (pnputil /export-driver).
    #>
    param([Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Continue'
    New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    Write-WSLog "Exportando drivers para $Destination"
    $out = & pnputil.exe /export-driver * "$Destination" 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        Write-WSLog "pnputil n$([char]0x00E3)o conseguiu exportar ($code). Tentando pelo DISM..." -Level WARN
        Export-WindowsDriver -Online -Destination $Destination -ErrorAction Stop | Out-Null
    }
    $count = @(Get-ChildItem $Destination -Filter *.inf -Recurse -ErrorAction SilentlyContinue).Count
    Write-WSLog "Backup conclu$([char]0x00ED)do: $count drivers salvos em $Destination" -Level OK
    return [pscustomobject]@{ Path = $Destination; Count = $count }
}

function Restore-WSDrivers {
    <#
    .SYNOPSIS
        Instala todos os drivers (.inf) de uma pasta de backup.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $ErrorActionPreference = 'Continue'
    if (-not (Get-ChildItem $Path -Filter *.inf -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) {
        throw "Nenhum arquivo .inf encontrado em $Path"
    }
    Write-WSLog "Instalando drivers de $Path"
    $out = & pnputil.exe /add-driver "$Path\*.inf" /subdirs /install 2>&1
    foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
    $sync.RestartNeeded = $true
    Write-WSLog "Restaura$([char]0x00E7)$([char]0x00E3)o dos drivers conclu$([char]0x00ED)da. Reinicie o computador." -Level OK
}

function Update-WSDeviceScan {
    <#
    .SYNOPSIS
        Procura alteracoes de hardware (como "Verificar se ha alteracoes de hardware").
    #>
    $ErrorActionPreference = 'Continue'
    & pnputil.exe /scan-devices 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        # Windows mais antigos nao tem /scan-devices
        Write-WSLog "Esta vers$([char]0x00E3)o do Windows n$([char]0x00E3)o permite verificar o hardware por comando. Use o Gerenciador de Dispositivos (A$([char]0x00E7)$([char]0x00E3)o > Verificar se h$([char]0x00E1) altera$([char]0x00E7)$([char]0x00F5)es de hardware)." -Level WARN
        return
    }
    Write-WSLog "Verifica$([char]0x00E7)$([char]0x00E3)o de hardware conclu$([char]0x00ED)da." -Level OK
}

# ---------------------------------------------------------------------------
#  Instalacao proibida pela politica do sistema (codigo 28)
# ---------------------------------------------------------------------------

# Funcao (e nao variavel): as tarefas em segundo plano so enxergam funcoes
function Get-WSDeviceRestrictionsKey { 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions' }

function Get-WSPolicyList {
    param([string]$Name)
    $k = Join-Path (Get-WSDeviceRestrictionsKey) $Name
    if (-not (Test-Path $k)) { return @() }
    $p = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
    return @($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object { [string]$_.Value } | Where-Object { $_ })
}

function Get-WSDeviceInstallBlock {
    <#
    .SYNOPSIS
        Diz se as politicas de "Restricoes de instalacao de dispositivo" impedem este aparelho
        e por que (DenyAll, DenyUnspecified, lista de IDs, classe ou instancia).
    #>
    param([string]$InstanceId, [string[]]$HardwareIds, [string]$ClassGuid)
    $reasons = New-Object System.Collections.Generic.List[string]
    $fixes = New-Object System.Collections.Generic.List[string]
    if (Test-Path (Get-WSDeviceRestrictionsKey)) {
        $r = Get-ItemProperty -Path (Get-WSDeviceRestrictionsKey) -ErrorAction SilentlyContinue
        $ids = @($HardwareIds | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() })
        $match = { param($list) @($list | Where-Object { $ids -contains $_.ToUpperInvariant() -or ($InstanceId -and $_ -ieq $InstanceId) -or ($ClassGuid -and $_ -ieq $ClassGuid) }) }
        if ($r.DenyAll -eq 1) { $reasons.Add("a pol$([char]0x00ED)tica 'Impedir a instala$([char]0x00E7)$([char]0x00E3)o de todos os dispositivos' est$([char]0x00E1) ligada"); $fixes.Add('DenyAll') }
        if ($r.DenyUnspecified -eq 1) {
            $allowed = @(& $match (Get-WSPolicyList 'AllowDeviceIDs')) + @(& $match (Get-WSPolicyList 'AllowDeviceClasses')) + @(& $match (Get-WSPolicyList 'AllowInstanceIDs'))
            if ($allowed.Count -eq 0) { $reasons.Add("a pol$([char]0x00ED)tica 'Impedir dispositivos n$([char]0x00E3)o descritos por outras configura$([char]0x00E7)$([char]0x00F5)es' est$([char]0x00E1) ligada"); $fixes.Add('DenyUnspecified') }
        }
        foreach ($pair in @(@('DenyDeviceIDs', "o ID do aparelho est$([char]0x00E1) na lista de bloqueio"), @('DenyDeviceClasses', "a classe do aparelho est$([char]0x00E1) na lista de bloqueio"), @('DenyInstanceIDs', "este aparelho est$([char]0x00E1) na lista de bloqueio"))) {
            if ($r.($pair[0]) -eq 1) {
                $hit = @(& $match (Get-WSPolicyList $pair[0]))
                if ($hit.Count) { $reasons.Add("$($pair[1]) ($($hit -join ', '))"); $fixes.Add($pair[0]) }
            }
        }
    }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Blocked ($reasons.Count -gt 0)
    $o | Add-Member NoteProperty Reasons ([string[]]$reasons)
    $o | Add-Member NoteProperty Fixes ([string[]]$fixes)
    return $o
}

function Get-WSSetupApiInfo {
    <#
    .SYNOPSIS
        Le o setupapi.dev.log: qual driver o Windows escolheu para o aparelho e se a
        ultima tentativa foi barrada por politica.
    #>
    param([Parameter(Mandatory)][string]$InstanceId)
    $log = Join-Path $env:windir 'INF\setupapi.dev.log'
    $o = New-Object PSObject
    $o | Add-Member NoteProperty DriverName $null
    $o | Add-Member NoteProperty Inf $null
    $o | Add-Member NoteProperty PolicyBlocked $false
    if (-not (Test-Path $log)) { return $o }
    try { $text = [IO.File]::ReadAllText($log) } catch { return $o }
    $idx = $text.LastIndexOf($InstanceId, [StringComparison]::OrdinalIgnoreCase)
    if ($idx -lt 0) { return $o }
    $start = $text.LastIndexOf('>>>  [', $idx)
    if ($start -lt 0) { $start = $idx }
    $end = $text.IndexOf('<<<  [Exit status', $idx)
    if ($end -lt 0) { $end = [Math]::Min($text.Length, $idx + 20000) }
    $section = $text.Substring($start, $end - $start)
    $m = [regex]::Matches($section, 'Description\s*-\s*\[([^\]]+)\]')
    if ($m.Count) { $o.DriverName = $m[$m.Count - 1].Groups[1].Value.Trim() }
    $m = [regex]::Matches($section, '(?i)\b(\w+\.inf)\b')
    if ($m.Count) { $o.Inf = $m[$m.Count - 1].Groups[1].Value }
    $o.PolicyBlocked = [bool]($section -match '(?i)(polic|0xe0000248|forbidden|prohibited)')
    return $o
}

function Clear-WSDeviceInstallBlock {
    <#
    .SYNOPSIS
        Faz backup da politica (.reg) e libera so o que impede este aparelho.
    #>
    param([Parameter(Mandatory)]$Block, [string]$InstanceId, [string[]]$HardwareIds, [string]$ClassGuid)
    $ErrorActionPreference = 'Continue'
    New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
    $bak = Join-Path $sync.dir ("politica-dispositivos-{0}.reg" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    & reg.exe export 'HKLM\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions' "$bak" /y 2>&1 | Out-Null
    $ids = @($HardwareIds | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() })
    foreach ($f in $Block.Fixes) {
        if ($f -in 'DenyAll', 'DenyUnspecified') {
            Set-ItemProperty -Path (Get-WSDeviceRestrictionsKey) -Name $f -Value 0 -Type DWord
            Write-WSLog "Pol$([char]0x00ED)tica $f desligada (backup em $bak)." -Level OK
            continue
        }
        $k = Join-Path (Get-WSDeviceRestrictionsKey) $f
        $p = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
        foreach ($prop in @($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' })) {
            $v = [string]$prop.Value
            if ($ids -contains $v.ToUpperInvariant() -or ($InstanceId -and $v -ieq $InstanceId) -or ($ClassGuid -and $v -ieq $ClassGuid)) {
                Remove-ItemProperty -Path $k -Name $prop.Name -ErrorAction SilentlyContinue
                Write-WSLog "Removido da lista de bloqueio ${f}: $v (backup em $bak)" -Level OK
            }
        }
    }
    return $bak
}

# ---------------------------------------------------------------------------
#  BIOS: versao atual, atualizacao e backup completo
# ---------------------------------------------------------------------------

function Get-WSBiosInfo {
    $bios = Get-CimInstance Win32_BIOS
    $bb = Get-CimInstance Win32_BaseBoard
    $cs = Get-CimInstance Win32_ComputerSystem
    $date = if ($bios.ReleaseDate) { [datetime]$bios.ReleaseDate } else { $null }
    $oem = ([string]$cs.Manufacturer).Trim()
    $boardMaker = ([string]$bb.Manufacturer).Trim()
    # Em PCs montados o que importa e a placa-mae; em notebooks e PCs de marca, o modelo do computador
    $generic = $oem -match 'System manufacturer|To be filled|Default string|O\.E\.M|^$' -or $oem -eq $boardMaker
    $vendor = if ($generic) { $boardMaker } else { $oem }
    $model = if ($generic) { ([string]$bb.Product).Trim() } else { ([string]$cs.Model).Trim() }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Vendor $vendor
    $o | Add-Member NoteProperty Model $model
    $o | Add-Member NoteProperty Board ("$boardMaker $($bb.Product)".Trim())
    $o | Add-Member NoteProperty Version ([string]$bios.SMBIOSBIOSVersion).Trim()
    $o | Add-Member NoteProperty BiosVendor ([string]$bios.Manufacturer).Trim()
    $o | Add-Member NoteProperty Date $(if ($date) { $date.ToString('dd/MM/yyyy') } else { '' })
    $o | Add-Member NoteProperty AgeYears $(if ($date) { [Math]::Round(((Get-Date) - $date).TotalDays / 365, 1) } else { $null })
    $o | Add-Member NoteProperty Serial ([string]$bios.SerialNumber).Trim()
    $o | Add-Member NoteProperty Firmware ([string]$env:firmware_type)
    return $o
}

function Get-WSBiosSupportLink {
    <#
    .SYNOPSIS
        Pagina oficial de suporte/downloads do fabricante para o modelo (ou numero de serie).
    #>
    param($Info)
    $m = [uri]::EscapeDataString($Info.Model)
    $sn = [uri]::EscapeDataString($Info.Serial)
    switch -Regex ($Info.Vendor) {
        'Gigabyte' { return @{ Url = "https://www.gigabyte.com/br/Search?kw=$m"; Tool = "Q-Flash (tecla End na inicializa$([char]0x00E7)$([char]0x00E3)o) ou @BIOS" } }
        'ASUS' { return @{ Url = "https://www.asus.com/br/support/searchresult/?searchType=support&searchKey=$m"; Tool = "EZ Flash (na BIOS, tecla F2/Del)" } }
        'Micro-Star|MSI' { return @{ Url = "https://br.msi.com/search/$m"; Tool = "M-Flash (na BIOS, tecla Del)" } }
        'ASRock' { return @{ Url = "https://www.asrock.com/support/index.asp?cat=BIOS&search=$m"; Tool = "Instant Flash (na BIOS, tecla F2/Del)" } }
        'Dell' { return @{ Url = "https://www.dell.com/support/home/pt-br/product-support/servicetag/$sn/drivers"; Tool = "Dell Command Update ou o instalador .exe da BIOS" } }
        'Lenovo' { return @{ Url = "https://pcsupport.lenovo.com/br/pt/search?query=$sn"; Tool = "Lenovo Vantage ou o instalador da BIOS" } }
        'HP|Hewlett' { return @{ Url = "https://support.hp.com/br-pt/drivers"; Tool = "HP Support Assistant ou o instalador da BIOS" } }
        'Acer' { return @{ Url = "https://www.acer.com/br-pt/support/product-support/$sn"; Tool = "o instalador da BIOS do site da Acer" } }
        'Positivo' { return @{ Url = "https://www.meupositivo.com.br/suporte"; Tool = "o instalador do site da Positivo" } }
        'Samsung' { return @{ Url = "https://www.samsung.com/br/support/"; Tool = "Samsung Update" } }
        'Microsoft' { return @{ Url = "https://support.microsoft.com/surface"; Tool = "Windows Update" } }
        default { return @{ Url = "https://www.bing.com/search?q=" + [uri]::EscapeDataString("$($Info.Vendor) $($Info.Model) BIOS download"); Tool = "a ferramenta indicada pelo fabricante" } }
    }
}

function Find-WSBiosUpdate {
    <#
    .SYNOPSIS
        Procura BIOS/UEFI mais nova no Windows Update / Catalogo (firmware UEFI, comum em notebooks
        e PCs de marca) e devolve a pagina oficial do fabricante para conferir.
    #>
    $info = Get-WSBiosInfo
    $link = Get-WSBiosSupportLink -Info $info
    $o = New-Object PSObject
    $o | Add-Member NoteProperty BiosInfo $info
    $o | Add-Member NoteProperty SupportUrl $link.Url
    $o | Add-Member NoteProperty Tool $link.Tool
    $o | Add-Member NoteProperty CatalogDriver $null
    $o | Add-Member NoteProperty Note ''
    if ($info.Firmware -ne 'UEFI') {
        $o.Note = "Este PC inicia em modo Legacy: a BIOS s$([char]0x00F3) $([char]0x00E9) atualizada pelo site do fabricante."
        return $o
    }
    $fw = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Firmware'" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'System Firmware|Firmware do sistema' })
    $ids = @($fw | ForEach-Object { @($_.HardwareID) } | Where-Object { $_ -match '^UEFI\\RES_' })
    if ($ids.Count) {
        try {
            $drv = Find-WSCatalogDriver -HardwareIds $ids
            if ($drv) { $o.CatalogDriver = $drv }
        } catch { }
    }
    if (-not $o.CatalogDriver) { $o.Note = "Nenhuma BIOS nova publicada no Windows Update para este modelo. Confira no site do fabricante." }
    return $o
}

function Backup-WSFullSystem {
    <#
    .SYNOPSIS
        Backup completo para reinstalar: todos os drivers, dados da BIOS e da placa,
        chave do Windows gravada na placa, configuracao de inicializacao (BCD) e lista de dispositivos.
    #>
    param([Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Continue'
    New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    Set-WSStatus -Text "Exportando drivers" -Percent 10
    $drv = Backup-WSDrivers -Destination (Join-Path $Destination 'Drivers')
    Set-WSStatus -Text "Salvando dados da BIOS" -Percent 60
    $biosDir = Join-Path $Destination 'BIOS'
    New-Item -Path $biosDir -ItemType Directory -Force | Out-Null
    $info = Get-WSBiosInfo
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("WINSPEED - dados da BIOS e da placa-mae ($((Get-Date).ToString('dd/MM/yyyy HH:mm')))")
    $lines.Add("")
    foreach ($p in $info.PSObject.Properties) { $lines.Add(("{0,-12} {1}" -f $p.Name, $p.Value)) }
    $lines.Add("")
    $lines.Add("Para restaurar as CONFIGURACOES da BIOS (nao o arquivo do chip): anote ou fotografe as telas da BIOS,")
    $lines.Add("ou use a funcao de perfis da propria BIOS (Gigabyte: Save & Exit > Save Profiles, salva em pendrive).")
    $lines.Add("O arquivo da BIOS em si e o que o fabricante publica no site; o chip nao pode ser lido com seguranca pelo Windows.")
    $key = $null
    try { $key = (Get-CimInstance SoftwareLicensingService -ErrorAction Stop).OA3xOriginalProductKey } catch { }
    if ($key) {
        $lines.Add("")
        $lines.Add("Chave do Windows gravada na placa (OEM): $key")
    }
    $lines | Set-Content -Path (Join-Path $biosDir 'bios-e-placa.txt') -Encoding UTF8
    Get-CimInstance Win32_BIOS | Format-List * | Out-String -Width 200 | Set-Content (Join-Path $biosDir 'smbios-bios.txt') -Encoding UTF8
    Get-CimInstance Win32_BaseBoard | Format-List * | Out-String -Width 200 | Set-Content (Join-Path $biosDir 'smbios-placa.txt') -Encoding UTF8
    Set-WSStatus -Text "Salvando a inicializa$([char]0x00E7)$([char]0x00E3)o (BCD)" -Percent 75
    & bcdedit.exe /export (Join-Path $biosDir 'inicializacao.bcd') 2>&1 | Out-Null
    Set-WSStatus -Text "Listando dispositivos" -Percent 85
    Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Where-Object { $_.DeviceName } |
        Select-Object DeviceName, Manufacturer, DriverVersion, @{ n = 'DriverDate'; e = { if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('yyyy-MM-dd') } } }, InfName, DeviceID |
        Sort-Object DeviceName | Export-Csv (Join-Path $Destination 'dispositivos.csv') -NoTypeInformation -Encoding UTF8
    @(
        "Como restaurar depois de formatar:",
        "1. Abra o WINSPEED > Drivers > Restaurar backup e escolha a pasta Drivers.",
        "2. A chave do Windows (se houver) esta em BIOS\bios-e-placa.txt; normalmente o Windows ativa sozinho.",
        "3. inicializacao.bcd e a copia da configuracao de boot: so use com orientacao (bcdedit /import)."
    ) | Set-Content (Join-Path $Destination 'LEIA-ME.txt') -Encoding UTF8
    Write-WSLog "Backup completo salvo em $Destination ($($drv.Count) drivers, dados da BIOS, BCD e lista de dispositivos)." -Level OK
    $o = New-Object PSObject
    $o | Add-Member NoteProperty FullPath $Destination
    $o | Add-Member NoteProperty DriverCount $drv.Count
    $o | Add-Member NoteProperty HasKey ([bool]$key)
    return $o
}


# ---------------------------------------------------------------------------
#  Dispositivos ignorados (avisos inofensivos que o usuario escolheu esconder)
# ---------------------------------------------------------------------------

function Get-WSIgnoredDevicesPath { Join-Path $sync.dir 'dispositivos-ignorados.json' }

function Get-WSIgnoredDevices {
    $p = Get-WSIgnoredDevicesPath
    if (-not (Test-Path $p)) { return @() }
    try { return @(Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return @() }
}

function Add-WSIgnoredDevice {
    param([Parameter(Mandatory)][string]$InstanceId, [string]$Name)
    $ErrorActionPreference = 'Continue'
    $list = New-Object System.Collections.ArrayList
    foreach ($i in @(Get-WSIgnoredDevices)) { [void]$list.Add($i) }
    # Guarda tambem os IDs de hardware: componentes de software voltam com outro ID de instancia
    $dev = Get-CimInstance Win32_PnPEntity -Filter ("PNPDeviceID='{0}'" -f ($InstanceId -replace '\\', '\\')) -ErrorAction SilentlyContinue
    [void]$list.Add([pscustomobject]@{ Id = $InstanceId; Name = $Name; Date = (Get-Date).ToString('dd/MM/yyyy') })
    if ($dev -and @($dev.HardwareID).Count) { [void]$list.Add([pscustomobject]@{ Id = "HW:$(@($dev.HardwareID)[0])"; Name = $Name; Date = (Get-Date).ToString('dd/MM/yyyy') }) }
    New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
    $list | ConvertTo-Json -Depth 3 | Set-Content -Path (Get-WSIgnoredDevicesPath) -Encoding UTF8
    & pnputil.exe /remove-device "$InstanceId" 2>&1 | Out-Null
    Write-WSLog "$Name ignorado e removido do Gerenciador de Dispositivos." -Level OK
}

function Clear-WSIgnoredDevices {
    Remove-Item -LiteralPath (Get-WSIgnoredDevicesPath) -Force -ErrorAction SilentlyContinue
    Write-WSLog "Dispositivos ignorados voltaram a aparecer." -Level OK
}

#endregion

#region Hardware.ps1
# ============================================================================
#  Diagnostico de hardware: discos (SMART), processador, memoria, placa-mae,
#  video, bateria e teste de memoria
# ============================================================================

function Get-WSDiskHealth {
    <#
    .SYNOPSIS
        Saude dos discos fisicos: estado, temperatura, desgaste (SSD), horas ligadas e erros.
    #>
    $predict = @{}
    try {
        foreach ($p in Get-CimInstance -Namespace root/wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop) { $predict[[string]$p.InstanceName] = [bool]$p.PredictFailure }
    } catch { }
    $smartAll = Get-WSSmartAttributes
    foreach ($d in Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId) {
        $rc = $null
        try { $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
        # Em segundo plano os enums chegam como numeros: converte os dois formatos
        $bus = switch ([string]$d.BusType) { { $_ -in '17', 'NVMe' } { 'NVMe' } { $_ -in '11', 'SATA' } { 'SATA' } { $_ -in '7', 'USB' } { 'USB' } { $_ -in '8', 'RAID' } { 'RAID' } { $_ -in '10', 'SAS' } { 'SAS' } { $_ -in '3', 'ATA' } { 'ATA' } { $_ -in '12', 'SD' } { 'SD' } { $_ -in '13', 'MMC' } { 'eMMC' } default { [string]$d.BusType } }
        $media = switch ([string]$d.MediaType) { { $_ -in '3', 'HDD' } { "HD (disco r$([char]0x00ED)gido)" } { $_ -in '4', 'SSD' } { 'SSD' } { $_ -in '5', 'SCM' } { 'SCM' } default { 'Disco' } }
        if ($bus -eq 'NVMe') { $media = 'SSD NVMe' } elseif ($bus -eq 'USB') { $media = "$media externo (USB)" }
        $health = switch ([string]$d.HealthStatus) { { $_ -in '0', 'Healthy' } { 'Healthy' } { $_ -in '1', 'Warning' } { 'Warning' } { $_ -in '2', 'Unhealthy' } { 'Unhealthy' } default { 'Unknown' } }
        $wear = if ($rc -and $null -ne $rc.Wear) { [int]$rc.Wear } else { $null }
        if ($media -notmatch 'SSD') { $wear = $null }   # HD nao tem desgaste de celulas
        $temp = if ($rc -and $rc.Temperature) { [int]$rc.Temperature } else { $null }
        $errors = 0
        if ($rc) { foreach ($n in 'ReadErrorsUncorrected', 'WriteErrorsUncorrected') { if ($rc.$n) { $errors += [int64]$rc.$n } } }
        $failing = [bool]($predict.Values | Where-Object { $_ }) -and $predict.Count -eq 1
        $state = 'ok'; $reasons = @()
        if ($health -eq 'Unhealthy' -or $failing) { $state = 'bad'; $reasons += "o disco relatou falha iminente (SMART)" }
        elseif ($health -eq 'Warning') { $state = 'warn'; $reasons += "o Windows marcou o disco com alerta" }
        if ($null -ne $wear -and $wear -ge 90) { $state = 'bad'; $reasons += "desgaste das c$([char]0x00E9)lulas do SSD (vida $([char]0x00FA)til $(100 - $wear)%), sem erros de leitura" } elseif ($null -ne $wear -and $wear -ge 70 -and $state -eq 'ok') { $state = 'warn'; $reasons += "vida $([char]0x00FA)til abaixo de 30%" }
        if ($errors -gt 0 -and $state -eq 'ok') { $state = 'warn'; $reasons += "$errors erro(s) de leitura/grava$([char]0x00E7)$([char]0x00E3)o n$([char]0x00E3)o corrigidos" }
        if ($temp -and $temp -ge 70) { if ($state -eq 'ok') { $state = 'warn' }; $reasons += "temperatura alta" }
        # Letras das particoes deste disco (para as acoes de correcao)
        $vols = @(Get-WSDiskLetters -Number ([int]$d.DeviceId) -FriendlyName ([string]$d.FriendlyName) -Serial ([string]$d.SerialNumber))
        $diskInfo = Get-WSDiskMountState -Number ([int]$d.DeviceId)
        $isSystem = $vols -contains $env:SystemDrive
        # Historico do contador de erros: o SMART nunca zera, o que importa e se continua subindo
        $trend = $null
        $key = (([string]$d.SerialNumber).Trim() + '|' + ([string]$d.FriendlyName).Trim())
        try {
            $histFile = Join-Path $sync.dir 'discos.json'
            $hist = @{}
            if (Test-Path $histFile) { (Get-Content $histFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $hist[$_.Name] = $_.Value } }
            $prev = $hist[$key]
            if ($prev) {
                $delta = $errors - [int64]$prev.Errors
                $trend = if ($delta -gt 0) { "subiu $delta desde $($prev.Date)" } elseif ($errors -gt 0) { "n$([char]0x00E3)o aumentou desde $($prev.Date)" } else { $null }
                if ($delta -gt 0 -and $state -eq 'ok') { $state = 'warn' }
                if ($delta -gt 0) { $reasons += "o n$([char]0x00FA)mero de erros continua aumentando" }
            }
            if (-not $prev -or [int64]$prev.Errors -ne $errors) {
                $hist[$key] = [pscustomobject]@{ Errors = $errors; Date = (Get-Date).ToString('dd/MM/yyyy') }
                New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
                $hist | ConvertTo-Json -Depth 3 | Set-Content -Path $histFile -Encoding UTF8
            }
        } catch { }
        $smart = $smartAll[[int]$d.DeviceId]
        $smartRows = [ordered]@{}
        $smartNames = Get-WSSmartNames
        if ($smart) {
            foreach ($id in 5, 197, 198, 187, 199, 196, 177, 231, 233, 202, 169) {
                if (-not $smart[$id]) { continue }
                $a = $smart[$id]
                $smartRows[$smartNames[$id]] = if ($id -in 177, 231, 233, 202, 169) { "$($a.Current) (normalizado; bruto $($a.Raw))" } else { [string]$a.Raw }
            }
        }
        $diskObj = [pscustomobject]@{ Media = $media; Life = $(if ($null -ne $wear) { 100 - $wear } else { $null }); Errors = $errors; Trend = $trend; Hours = $(if ($rc -and $rc.PowerOnHours) { [int64]$rc.PowerOnHours } else { 0 }); Temp = $temp; Health = $health }
        $diag = Get-WSDiskDiagnosis -Disk $diskObj -Smart $smart
        # O diagnostico detalhado (SMART) define o estado; sem SMART vale o calculo basico acima
        if ($smart -or $diag.Level -eq 'bad') {
            $state = $diag.Level
            if ($health -eq 'Unhealthy' -or $failing) { $state = 'bad' } elseif ($health -eq 'Warning' -and $state -eq 'ok') { $state = 'warn' }
            $reasons = @($diag.Short)
        }
        [pscustomobject]@{
            Pending   = $(if ($smart) { [int64]$smart[197].Raw + [int64]$smart[198].Raw } else { 0 })
            Smart     = $smartRows
            Diagnosis = [string[]]$diag.Text
            Volumes   = [string[]]$vols
            MountNote = $(if ($vols.Count -eq 0) { $diskInfo } else { $null })
            IsSystem  = $isSystem
            Trend     = $trend
            Number    = [int]$d.DeviceId
            Name      = ([string]$d.FriendlyName).Trim()
            Media     = $media
            Bus       = $bus
            SizeGB    = [Math]::Round($d.Size / 1GB)
            Health    = $health
            State     = $state
            Reasons   = ($reasons -join '; ')
            Temp      = $temp
            TempMax   = if ($rc -and $rc.TemperatureMax -and $rc.TemperatureMax -lt 150 -and $rc.TemperatureMax -ge $temp) { [int]$rc.TemperatureMax } else { $null }
            Life      = if ($null -ne $wear) { 100 - $wear } else { $null }
            Hours     = if ($rc -and $rc.PowerOnHours) { [int64]$rc.PowerOnHours } else { $null }
            Cycles    = if ($rc -and $rc.StartStopCycleCount) { [int64]$rc.StartStopCycleCount } else { $null }
            Errors    = $errors
            Firmware  = [string]$d.FirmwareVersion
            Serial    = ([string]$d.SerialNumber).Trim()
        }
    }
}

function Get-WSHardwareInfo {
    <#
    .SYNOPSIS
        Dados detalhados do processador, memoria, placa-mae/BIOS, video e bateria.
    #>
    $hw = [ordered]@{}

    # Processador
    try {
        $c = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $arch = switch ([int]$c.Architecture) { 0 { 'x86' } 9 { 'x64' } 12 { 'ARM64' } default { '' } }
        $virt = if ($c.VirtualizationFirmwareEnabled) { 'Ativada' } elseif ((Get-CimInstance Win32_ComputerSystem).HypervisorPresent) { Get-WSHypervisorReason } else { 'Desativada na BIOS' }
        $hw.CPU = [ordered]@{
            "Modelo"            = ($c.Name -replace '\s+', ' ').Trim()
            "Fabricante"        = [string]$c.Manufacturer
            "N$([char]0x00FA)cleos / threads" = "$($c.NumberOfCores) / $($c.NumberOfLogicalProcessors)"
            "Frequ$([char]0x00EA)ncia base"   = "{0:N2} GHz" -f ($c.MaxClockSpeed / 1000)
            "Frequ$([char]0x00EA)ncia atual"  = "{0:N2} GHz" -f ($c.CurrentClockSpeed / 1000)
            "Cache L2 / L3"     = "{0} MB / {1} MB" -f [Math]::Round($c.L2CacheSize / 1024, 1), [Math]::Round($c.L3CacheSize / 1024, 1)
            "Soquete"           = if ($c.SocketDesignation -and $c.SocketDesignation -ne 'None') { [string]$c.SocketDesignation } else { '' }
            "Arquitetura"       = $arch
            "Uso agora"         = "$($c.LoadPercentage)%"
            "Virtualiza$([char]0x00E7)$([char]0x00E3)o"     = $virt
        }
        try {
            $tz = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop)
            if ($tz.Count) { $hw.CPU['Temperatura (placa)'] = "{0:N0} $([char]0x00B0)C" -f (($tz | Measure-Object CurrentTemperature -Maximum).Maximum / 10 - 273.15) }
        } catch { }
    } catch { }

    # Memoria
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        $arr = Get-CimInstance Win32_PhysicalMemoryArray -ErrorAction SilentlyContinue | Select-Object -First 1
        $os = Get-CimInstance Win32_OperatingSystem
        $type = switch ([int]($mods | Select-Object -First 1).SMBIOSMemoryType) { 20 { 'DDR' } 21 { 'DDR2' } 24 { 'DDR3' } 26 { 'DDR4' } 34 { 'DDR5' } 35 { 'LPDDR5' } 30 { 'LPDDR4' } default { '' } }
        $total = ($mods | Measure-Object Capacity -Sum).Sum
        $speed = ($mods | Measure-Object ConfiguredClockSpeed -Maximum).Maximum
        $maxSpeed = ($mods | Measure-Object Speed -Maximum).Maximum
        $slots = if ($arr.MemoryDevices) { [int]$arr.MemoryDevices } else { $mods.Count }
        $channel = if ($mods.Count -ge 2 -and $mods.Count % 2 -eq 0) { "Prov$([char]0x00E1)vel dual channel" } elseif ($mods.Count -eq 1) { 'Single channel (1 pente)' } else { '' }
        $hw.RAM = [ordered]@{
            "Total"             = Format-WSSize $total
            "Em uso"            = "{0} ({1}%)" -f (Format-WSSize (($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) * 1KB)), [int](($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize * 100)
            "Tipo"              = $type
            "Velocidade"        = if ($speed) { "$speed MT/s" + $(if ($maxSpeed -gt $speed) { " (o pente suporta ${maxSpeed}: ative o XMP/EXPO na BIOS)" }) } else { '' }
            "Pentes / slots"    = "$($mods.Count) de $slots slots ocupados"
            "Canais"            = $channel
            "Dispon$([char]0x00ED)vel"        = Format-WSSize ($os.FreePhysicalMemory * 1KB)
            "M$([char]0x00E1)ximo suportado"  = if ($arr.MaxCapacityEx) { Format-WSSize ([double]$arr.MaxCapacityEx * 1KB) } elseif ($arr.MaxCapacity) { Format-WSSize ([double]$arr.MaxCapacity * 1KB) } else { '' }
        }
        # Mesmo calculo do Gerenciador de Tarefas: total visivel - disponivel. Maquinas virtuais contam como uso.
        $hw.RAM["Como $([char]0x00E9) medido"] = "Igual ao Gerenciador de Tarefas (Desempenho > Mem$([char]0x00F3)ria > Em uso)"
        try {
            $vms = @(Get-VM -ErrorAction Stop | Where-Object { [string]$_.State -in 'Running', '2' })
            if ($vms.Count) {
                $vmMem = ($vms | Measure-Object MemoryAssigned -Sum).Sum
                $hw.RAM["M$([char]0x00E1)quinas virtuais"] = "{0} em {1} VM(s) ligada(s) do Hyper-V: {2}" -f (Format-WSSize $vmMem), $vms.Count, (($vms | ForEach-Object { "$($_.Name) ($(Format-WSSize $_.MemoryAssigned))" }) -join ', ')
            }
        } catch { }
        try {
            $pm = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
            $hw.RAM["Em cache"] = Format-WSSize ([double]$pm.StandbyCacheNormalPriorityBytes + [double]$pm.StandbyCacheReserveBytes + [double]$pm.StandbyCacheCoreBytes + [double]$pm.ModifiedPageListBytes)
            $hw.RAM["Confirmada"] = "{0} de {1}" -f (Format-WSSize ([double]$pm.CommittedBytes)), (Format-WSSize ([double]$pm.CommitLimit))
        } catch { }
        try { $hw.MemTop = @(Get-WSMemoryTop) } catch { }
        $hw.RAMModules = @($mods | ForEach-Object {
                [pscustomobject]@{
                    Slot  = ("$($_.DeviceLocator) $($_.BankLabel)").Trim()
                    Size  = Format-WSSize $_.Capacity
                    Speed = if ($_.ConfiguredClockSpeed) { "$($_.ConfiguredClockSpeed) MT/s" } else { '' }
                    Maker = ([string]$_.Manufacturer).Trim()
                    Part  = ([string]$_.PartNumber).Trim()
                }
            })
    } catch { }

    # Placa-mae e BIOS
    try {
        $bb = Get-CimInstance Win32_BaseBoard -ErrorAction Stop
        $bios = Get-CimInstance Win32_BIOS
        $cs = Get-CimInstance Win32_ComputerSystem
        $uefi = switch ($env:firmware_type) { 'UEFI' { 'UEFI' } 'Legacy' { 'Legacy (BIOS antiga)' } default { [string]$env:firmware_type } }
        $sb = try { if (Confirm-SecureBootUEFI -ErrorAction Stop) { 'Ativado' } else { 'Desativado' } } catch { "Indispon$([char]0x00ED)vel" }
        $tpm = try { $t = Get-Tpm -ErrorAction Stop; if ($t.TpmPresent) { $v = (Get-CimInstance -Namespace root/cimv2/Security/MicrosoftTpm -ClassName Win32_Tpm -ErrorAction SilentlyContinue).SpecVersion; "Presente" + $(if ($v) { " (vers$([char]0x00E3)o $(([string]$v).Split(',')[0]))" }) } else { "N$([char]0x00E3)o encontrado" } } catch { "Indispon$([char]0x00ED)vel" }
        $hw.Board = [ordered]@{
            "Computador"        = "$($cs.Manufacturer) $($cs.Model)".Trim()
            "Placa-m$([char]0x00E3)e"         = "$($bb.Manufacturer) $($bb.Product)".Trim()
            "BIOS"              = "$($bios.Manufacturer) $($bios.SMBIOSBIOSVersion)".Trim()
            "Data da BIOS"      = if ($bios.ReleaseDate) { ([datetime]$bios.ReleaseDate).ToString('dd/MM/yyyy') } else { '' }
            "Modo de inicializa$([char]0x00E7)$([char]0x00E3)o" = $uefi
            "Secure Boot"       = $sb
            "TPM"               = $tpm
        }
    } catch { }

    # Video
    try {
        $hw.GPU = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object {
                $vram = $null
                try {
                    foreach ($k in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue) {
                        $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
                        if ($p.DriverDesc -eq $_.Name -and $p.'HardwareInformation.qwMemorySize') { $vram = [double]$p.'HardwareInformation.qwMemorySize'; break }
                    }
                } catch { }
                if (-not $vram -and $_.AdapterRAM) { $vram = [double][uint32]$_.AdapterRAM }
                $nm = [string]$_.Name
                if ($nm -match 'DisplayLink|Idd|Indirect|Mirror|Remote Display|Virtual') { $nm += "  (adaptador de tela USB/virtual, n$([char]0x00E3)o $([char]0x00E9) a placa de v$([char]0x00ED)deo)" }
                [pscustomobject]@{
                    Name    = $nm
                    VRAM    = if ($vram) { Format-WSSize $vram } else { '' }
                    Driver  = [string]$_.DriverVersion
                    Date    = if ($_.DriverDate) { ([datetime]$_.DriverDate).ToString('dd/MM/yyyy') } else { '' }
                    Mode    = if ($_.CurrentHorizontalResolution) { "$($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution) a $($_.CurrentRefreshRate) Hz" } else { '' }
                }
            })
    } catch { }

    # Placas de video sem driver ou com erro nao aparecem no Win32_VideoController
    try {
        foreach ($pd in @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Display'" -ErrorAction Stop)) {
            if ($hw.GPU | Where-Object { $_.Name -like "$($pd.Name)*" }) { continue }
            $hw.GPU += [pscustomobject]@{ Name = "$($pd.Name)  (com problema: c$([char]0x00F3)digo $($pd.ConfigManagerErrorCode))"; VRAM = ''; Driver = ''; Date = ''; Mode = '' }
        }
        $real = @($hw.GPU | Where-Object { $_.Name -notmatch 'adaptador de tela USB' })
        if ($real.Count -eq 0) {
            $cpuName = [string](Get-CimInstance Win32_Processor | Select-Object -First 1).Name
            $hint = if ($cpuName -match '\d{4,5}F\b|\d{4,5}KF\b') { " O processador ($cpuName) n$([char]0x00E3)o tem v$([char]0x00ED)deo integrado, ent$([char]0x00E3)o deve haver uma placa de v$([char]0x00ED)deo que o Windows n$([char]0x00E3)o est$([char]0x00E1) listando: veja em Drivers se h$([char]0x00E1) dispositivo com problema." } else { '' }
            $hw.GPU += [pscustomobject]@{ Name = "Nenhuma placa de v$([char]0x00ED)deo de verdade encontrada.$hint"; VRAM = ''; Driver = ''; Date = ''; Mode = '' }
        }
    } catch { }

    # Bateria
    try {
        $bat = Get-CimInstance Win32_Battery -ErrorAction Stop | Select-Object -First 1
        if ($bat) {
            $full = (Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1).FullChargedCapacity
            $design = (Get-CimInstance -Namespace root/wmi -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1).DesignedCapacity
            $hw.Battery = [ordered]@{
                "Carga"           = "$($bat.EstimatedChargeRemaining)%"
                "Sa$([char]0x00FA)de"           = if ($full -and $design) { "{0}% da capacidade original" -f [int]($full / $design * 100) } else { "Indispon$([char]0x00ED)vel" }
                "Capacidade"      = if ($full -and $design) { "{0:N0} de {1:N0} mWh" -f $full, $design } else { '' }
            }
        }
    } catch { }
    return [pscustomobject]$hw
}

function Get-WSMemoryTestResult {
    <#
    .SYNOPSIS
        Resultado do ultimo Diagnostico de Memoria do Windows (evento 1101/1201).
    #>
    try {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-MemoryDiagnostics-Results' } -MaxEvents 1 -ErrorAction Stop
        $ok = $e.Id -eq 1201 -or $e.Message -match "no errors|nenhum erro|n$([char]0x00E3)o detectou"
        return [pscustomobject]@{ Date = $e.TimeCreated.ToString('dd/MM/yyyy HH:mm'); Ok = [bool]$ok; Message = ($e.Message -split "`n")[0].Trim() }
    } catch { return $null }
}

function Start-WSMemoryTest {
    <#
    .SYNOPSIS
        Agenda o Diagnostico de Memoria do Windows para o proximo reinicio.
    #>
    param([switch]$RestartNow)
    & bcdedit.exe /bootsequence '{memdiag}' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        # Sem acesso ao BCD: abre a ferramenta, que pergunta quando reiniciar
        Start-Process "$env:SystemRoot\System32\mdsched.exe"
        return 'dialog'
    }
    $sync.RestartNeeded = $true
    Write-WSLog "Teste de mem$([char]0x00F3)ria agendado para o pr$([char]0x00F3)ximo rein$([char]0x00ED)cio (leva de 10 a 30 minutos)." -Level OK
    if ($RestartNow) { Restart-WSComputer -Mode Restart -Delay 5 }
    return 'scheduled'
}

function Start-WSDiskScan {
    <#
    .SYNOPSIS
        Verifica o sistema de arquivos sem desmontar o disco (chkdsk /scan, somente leitura).
    #>
    param([string]$Drive = $env:SystemDrive)
    $ErrorActionPreference = 'Continue'
    Write-WSLog "Verificando o disco $Drive (chkdsk /scan)..."
    $r = Invoke-WSChkdsk -Arguments "$Drive /scan"
    [void](Get-WSChkdskSummary $r.Lines)
    if ($r.ExitCode -eq 0) { Write-WSLog "Nenhum problema encontrado no disco $Drive." -Level OK; return $true }
    Write-WSLog "O chkdsk encontrou problemas em $Drive. Use Recursos e reparos > Verificar e reparar o sistema." -Level WARN
    return $false
}


# ---------------------------------------------------------------------------
#  Acoes de correcao por disco
# ---------------------------------------------------------------------------

function Get-WSDiskLetters {
    <#
    .SYNOPSIS
        Letras das unidades de um disco fisico. Usa o Storage (Get-Partition) e, se ele nao
        achar nada (comum em gavetas USB), as associacoes do WMI Win32_DiskDrive -> particao -> unidade.
    #>
    param([int]$Number, [string]$FriendlyName, [string]$Serial)
    $letters = @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -match '^[A-Z]$' } | ForEach-Object { "$($_.DriveLetter):" })
    if ($letters.Count) { return $letters }
    $drives = @(Get-CimInstance Win32_DiskDrive -ErrorAction SilentlyContinue)
    $dd = $drives | Where-Object { $_.Index -eq $Number } | Select-Object -First 1
    if (-not $dd -and $Serial) { $dd = $drives | Where-Object { "$($_.SerialNumber)".Trim() -eq $Serial.Trim() } | Select-Object -First 1 }
    if (-not $dd -and $FriendlyName) { $dd = $drives | Where-Object { "$($_.Model)".Trim() -eq $FriendlyName.Trim() } | Select-Object -First 1 }
    if (-not $dd) { return @() }
    $out = @()
    foreach ($part in (Get-CimAssociatedInstance -InputObject $dd -ResultClassName Win32_DiskPartition -ErrorAction SilentlyContinue)) {
        foreach ($ld in (Get-CimAssociatedInstance -InputObject $part -ResultClassName Win32_LogicalDisk -ErrorAction SilentlyContinue)) { if ($ld.DeviceID) { $out += [string]$ld.DeviceID } }
    }
    return @($out | Select-Object -Unique)
}

function Get-WSDiskMountState {
    <#
    .SYNOPSIS
        Explica por que um disco nao tem letra (offline, somente leitura, sem particao, particao RAW...).
    #>
    param([int]$Number)
    $disk = Get-Disk -Number $Number -ErrorAction SilentlyContinue
    if (-not $disk) { return "O Windows n$([char]0x00E3)o informou as parti$([char]0x00E7)$([char]0x00F5)es deste disco." }
    if ($disk.IsOffline) { return "O disco est$([char]0x00E1) offline no Windows." }
    $parts = @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.Size -gt 100MB -and $_.Type -notin 'Reserved', 'System', 'Recovery' -and -not $_.IsSystem })
    if ($parts.Count -eq 0) { return "O disco n$([char]0x00E3)o tem parti$([char]0x00E7)$([char]0x00F5)es de dados (pode estar vazio ou com a tabela de parti$([char]0x00E7)$([char]0x00F5)es danificada)." }
    $raw = @($parts | Where-Object { -not (Get-Volume -Partition $_ -ErrorAction SilentlyContinue).FileSystemType -or "$((Get-Volume -Partition $_ -ErrorAction SilentlyContinue).FileSystemType)" -match 'Unknown|RAW' })
    if ($raw.Count -eq $parts.Count) { return "A parti$([char]0x00E7)$([char]0x00E3)o est$([char]0x00E1) sem sistema de arquivos reconhecido (RAW). Pode ser dano no disco: n$([char]0x00E3)o formate se quiser recuperar os dados." }
    return "A parti$([char]0x00E7)$([char]0x00E3)o existe, mas est$([char]0x00E1) sem letra de unidade."
}

function Mount-WSDisk {
    <#
    .SYNOPSIS
        Coloca o disco online e da letra as particoes de dados que estao sem letra.
    #>
    param([Parameter(Mandatory)][int]$Number)
    $ErrorActionPreference = 'Continue'
    $done = New-Object System.Collections.Generic.List[string]
    $disk = Get-Disk -Number $Number -ErrorAction SilentlyContinue
    if (-not $disk) { throw "Disco $Number n$([char]0x00E3)o encontrado." }
    if ($disk.IsOffline) { Set-Disk -Number $Number -IsOffline $false -ErrorAction SilentlyContinue; $done.Add("Disco colocado online.") }
    if ($disk.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false -ErrorAction SilentlyContinue; $done.Add("Prote$([char]0x00E7)$([char]0x00E3)o contra grava$([char]0x00E7)$([char]0x00E3)o removida.") }
    Start-Sleep -Seconds 2
    foreach ($p in (Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.Size -gt 100MB -and $_.Type -notin 'Reserved', 'System', 'Recovery' -and -not $_.IsSystem -and -not ($_.DriveLetter -and [string]$_.DriveLetter -match '^[A-Z]$') })) {
        try {
            Add-PartitionAccessPath -DiskNumber $Number -PartitionNumber $p.PartitionNumber -AssignDriveLetter -ErrorAction Stop
            $done.Add("Parti$([char]0x00E7)$([char]0x00E3)o $($p.PartitionNumber) recebeu letra.")
        } catch { $done.Add("Parti$([char]0x00E7)$([char]0x00E3)o $($p.PartitionNumber): n$([char]0x00E3)o foi poss$([char]0x00ED)vel dar letra ($($_.Exception.Message)).") }
    }
    $letters = @(Get-WSDiskLetters -Number $Number)
    if ($letters.Count) { $done.Add("Unidades dispon$([char]0x00ED)veis: " + ($letters -join ', ')); Write-WSLog "Disco $Number montado: $($letters -join ', ')" -Level OK }
    else { $done.Add((Get-WSDiskMountState -Number $Number)) }
    return [pscustomobject]@{ Results = [string[]]$done; Letters = [string[]]$letters }
}

function Get-WSChkdskSummary {
    param($Output)
    $keep = @($Output | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -notmatch '^\d+ (por cento|percent)|percent complete|^Progress|^Est.gio|^Stage' })
    foreach ($l in $keep) { Write-WSLog "  $l" }
    return $keep
}

function Invoke-WSChkdsk {
    <#
    .SYNOPSIS
        Roda o chkdsk pelo cmd em UTF-8 (chcp 65001): acentos certos e argumentos sem interferencia do PowerShell.
        -Answer responde a pergunta "agendar para o proximo reinicio?".
    #>
    param([Parameter(Mandatory)][string]$Arguments, [string]$Answer)
    $cmd = "chcp 65001 >nul & " + $(if ($Answer) { "(echo $Answer& echo $Answer) | " } else { '' }) + "chkdsk.exe $Arguments"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:windir 'System32\cmd.exe'
    $psi.Arguments = "/d /c `"$cmd`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $lines = @(($out + "`n" + $errTask.Result) -split "`r?`n" | ForEach-Object { ($_ -split "`r")[-1] } | Where-Object { $_.Trim() })
    $code = $p.ExitCode
    if ($lines -match '(?i)par.metro inv.lido|invalid parameter') { $code = 99 }
    return [pscustomobject]@{ ExitCode = $code; Lines = [string[]]$lines }
}

function Invoke-WSDiskCheck {
    <#
    .SYNOPSIS
        Verifica ou corrige as particoes de um disco com o chkdsk.
        Scan = so leitura, sem desmontar. Fix = corrige o sistema de arquivos (/f).
        Surface = /r: procura setores ruins e move os dados legiveis (demorado).
        A particao do Windows nao pode ser desmontada: a correcao fica agendada para o proximo reinicio.
    #>
    param([Parameter(Mandatory)][int]$Number, [ValidateSet('Scan', 'Fix', 'Surface')][string]$Mode = 'Scan')
    $ErrorActionPreference = 'Continue'
    $vols = @(Get-WSDiskLetters -Number $Number)
    $results = New-Object System.Collections.Generic.List[string]
    $reboot = $false
    if ($vols.Count -eq 0) { $results.Add("O disco $Number n$([char]0x00E3)o tem parti$([char]0x00E7)$([char]0x00F5)es com letra para verificar."); return [pscustomobject]@{ Results = [string[]]$results; Reboot = $false; Problems = $false } }
    $problems = $false
    $i = 0
    foreach ($v in $vols) {
        $i++
        $fs = (Get-Volume -DriveLetter $v[0] -ErrorAction SilentlyContinue).FileSystemType
        Set-WSStatus -Text "chkdsk em $v ($i de $($vols.Count))" -Percent -1
        if ($Mode -eq 'Scan') {
            Write-WSLog "Verificando $v (chkdsk /scan, s$([char]0x00F3) leitura)..."
            $a = if ("$fs" -match 'NTFS|ReFS') { "$v /scan" } else { "$v" }
            $r = Invoke-WSChkdsk -Arguments $a
            [void](Get-WSChkdskSummary $r.Lines)
            if ($r.ExitCode -eq 0) { $results.Add("${v} nenhum problema no sistema de arquivos.") }
            elseif ($r.ExitCode -eq 99) { $problems = $true; $results.Add("${v} o chkdsk n$([char]0x00E3)o aceitou o comando. Veja o registro.") }
            else { $problems = $true; $results.Add("${v} foram encontrados problemas. Use Corrigir erros.") }
            continue
        }
        $flag = if ($Mode -eq 'Surface') { '/r' } else { '/f' }
        if ($v -eq $env:SystemDrive) {
            Write-WSLog "Agendando chkdsk $v $flag para o pr$([char]0x00F3)ximo rein$([char]0x00ED)cio..."
            $r = Invoke-WSChkdsk -Arguments "$v $flag" -Answer $(if ((Get-Culture).TwoLetterISOLanguageName -eq 'pt') { 'S' } else { 'Y' })
            [void](Get-WSChkdskSummary $r.Lines)
            & fsutil.exe dirty set $v 2>&1 | Out-Null
            $reboot = $true
            $results.Add("${v} $([char]0x00E9) a parti$([char]0x00E7)$([char]0x00E3)o do Windows. A corre$([char]0x00E7)$([char]0x00E3)o foi agendada e roda no pr$([char]0x00F3)ximo rein$([char]0x00ED)cio (n$([char]0x00E3)o desligue o PC durante).")
            continue
        }
        Write-WSLog "Corrigindo $v (chkdsk $flag /x). Programas com arquivos abertos nesse disco perdem o acesso por um instante."
        $r = Invoke-WSChkdsk -Arguments "$v $flag /x"
        $code = $r.ExitCode
        [void](Get-WSChkdskSummary $r.Lines)
        switch ($code) {
            0 { $results.Add("${v} nenhum erro encontrado.") }
            1 { $results.Add("${v} erros encontrados e corrigidos.") }
            2 { $results.Add("${v} limpeza feita, sem erros graves.") }
            default { $problems = $true; $results.Add("${v} o chkdsk n$([char]0x00E3)o conseguiu corrigir tudo (c$([char]0x00F3)digo $code). Veja o registro.") }
        }
    }
    if ($reboot) { $sync.RestartNeeded = $true }
    $results.Add("O chkdsk confere o sistema de arquivos (pastas, $([char]0x00ED)ndices e setores marcados). A sa$([char]0x00FA)de f$([char]0x00ED)sica do disco (desgaste, setores realocados, erros do SMART) aparece no cart$([char]0x00E3)o do disco e n$([char]0x00E3)o muda com o chkdsk.")
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Results = [string[]]$results; Reboot = $reboot; Problems = $problems }
}

function Optimize-WSDisk {
    <#
    .SYNOPSIS
        Otimiza as particoes de um disco: TRIM no SSD, desfragmentacao no HD.
    #>
    param([Parameter(Mandatory)][int]$Number)
    $ErrorActionPreference = 'Continue'
    $disk = Get-PhysicalDisk | Where-Object { [int]$_.DeviceId -eq $Number } | Select-Object -First 1
    $ssd = [string]$disk.MediaType -in '4', 'SSD' -or [string]$disk.BusType -in '17', 'NVMe'
    $results = New-Object System.Collections.Generic.List[string]
    foreach ($v in (Get-WSDiskLetters -Number $Number)) {
        $p = [pscustomobject]@{ DriveLetter = $v[0] }
        $fs = (Get-Volume -DriveLetter $v[0] -ErrorAction SilentlyContinue).FileSystemType
        if ("$fs" -notmatch 'NTFS|ReFS') { $results.Add("${v}: sistema de arquivos $fs n$([char]0x00E3)o precisa de otimiza$([char]0x00E7)$([char]0x00E3)o."); continue }
        Set-WSStatus -Text $(if ($ssd) { "TRIM em $v" } else { "Desfragmentando $v (pode demorar)" }) -Percent -1
        try {
            if ($ssd) { Optimize-Volume -DriveLetter $p.DriveLetter -ReTrim -ErrorAction Stop; $results.Add("${v}: TRIM conclu$([char]0x00ED)do.") }
            else { Optimize-Volume -DriveLetter $p.DriveLetter -Defrag -ErrorAction Stop; $results.Add("${v}: desfragmenta$([char]0x00E7)$([char]0x00E3)o conclu$([char]0x00ED)da.") }
            Write-WSLog "$v otimizado." -Level OK
        } catch {
            $results.Add("${v}: n$([char]0x00E3)o foi poss$([char]0x00ED)vel otimizar ($($_.Exception.Message)).")
            Write-WSLog "Falha ao otimizar ${v}: $($_.Exception.Message)" -Level WARN
        }
    }
    if ($results.Count -eq 0) { $results.Add("O disco $Number n$([char]0x00E3)o tem parti$([char]0x00E7)$([char]0x00F5)es com letra para otimizar.") }
    Set-WSStatus -Percent 100
    return [pscustomobject]@{ Results = [string[]]$results }
}

function Backup-WSDiskFiles {
    <#
    .SYNOPSIS
        Copia os arquivos de um disco com risco para outra pasta (robocopy, poucas tentativas
        em setores ruins para nao travar). No disco do Windows copia so a pasta Usuarios.
    #>
    param([Parameter(Mandatory)][int]$Number, [Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Continue'
    $destDisk = $null
    try { $destDisk = (Get-Partition -DriveLetter $Destination[0] -ErrorAction Stop).DiskNumber } catch { }
    if ($destDisk -eq $Number) { throw "O destino est$([char]0x00E1) no mesmo disco. Escolha uma pasta em outro disco." }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HHmm'
    $copied = New-Object System.Collections.Generic.List[string]
    foreach ($p in (Get-WSDiskLetters -Number $Number | ForEach-Object { [pscustomobject]@{ DriveLetter = $_[0] } })) {
        $src = if ("$($p.DriveLetter):" -eq $env:SystemDrive) { "$env:SystemDrive\Users" } else { "$($p.DriveLetter):\" }
        $dst = Join-Path $Destination ("Backup_{0}_{1}" -f $p.DriveLetter, $stamp)
        Set-WSStatus -Text "Copiando $src para $dst" -Percent -1
        Write-WSLog "Copiando $src para $dst (arquivos ileg$([char]0x00ED)veis s$([char]0x00E3)o pulados)..."
        & robocopy.exe $src $dst /E /R:1 /W:1 /MT:8 /XJ /NP /NFL /NDL /XD '$RECYCLE.BIN' 'System Volume Information' /XF pagefile.sys hiberfil.sys swapfile.sys 2>&1 |
            ForEach-Object { $t = "$_".Trim(); if ($t -match '^(Dirs|Files|Bytes|Diret|Arquivos)\s*:') { Write-WSLog "  $t" } }
        $code = $LASTEXITCODE
        if ($code -lt 8) { $copied.Add("$src -> $dst") } else { $copied.Add("$src -> $dst (alguns arquivos n$([char]0x00E3)o puderam ser lidos; veja o registro)") }
    }
    Set-WSStatus -Percent 100
    Write-WSLog "Backup conclu$([char]0x00ED)do." -Level OK
    return [pscustomobject]@{ Copied = [string[]]$copied }
}

# ---------------------------------------------------------------------------
#  Atributos SMART detalhados (discos SATA) e diagnostico especifico
# ---------------------------------------------------------------------------

function Get-WSSmartNames {
    return @{
    1 = "Taxa de erros de leitura"; 5 = "Setores realocados"; 9 = "Horas ligado"; 10 = "Repeti$([char]0x00E7)$([char]0x00F5)es de giro"; 12 = "Liga$([char]0x00E7)$([char]0x00F5)es"
    171 = "Falhas de programa$([char]0x00E7)$([char]0x00E3)o"; 172 = "Falhas de apagamento"; 177 = "Desgaste (nivelamento)"; 179 = "Blocos reserva usados"
    181 = "Falhas de programa$([char]0x00E7)$([char]0x00E3)o"; 182 = "Falhas de apagamento"; 184 = "Erros ponta a ponta"; 187 = "Erros n$([char]0x00E3)o corrig$([char]0x00ED)veis relatados"
    188 = "Tempo esgotado de comando"; 194 = "Temperatura"; 196 = "Eventos de realoca$([char]0x00E7)$([char]0x00E3)o"; 197 = "Setores pendentes"
    198 = "Setores incorrig$([char]0x00ED)veis (offline)"; 199 = "Erros de transmiss$([char]0x00E3)o (cabo SATA)"; 202 = "Vida $([char]0x00FA)til usada"
    231 = "Vida $([char]0x00FA)til restante (SSD)"; 233 = "Desgaste da mem$([char]0x00F3)ria (SSD)"; 169 = "Vida $([char]0x00FA)til restante"
    }
}

function Get-WSSmartAttributes {
    <#
    .SYNOPSIS
        Le os atributos SMART brutos (MSStorageDriver_FailurePredictData) por numero do disco.
        Retorna @{ <numero> = @{ <id> = @{ Current; Worst; Raw } } }.
    #>
    $byPnp = @{}
    try {
        foreach ($p in Get-CimInstance -Namespace root/wmi -ClassName MSStorageDriver_FailurePredictData -ErrorAction Stop) {
            $v = [byte[]]$p.VendorSpecific
            if (-not $v -or $v.Length -lt 362) { continue }
            $attrs = @{}
            for ($i = 0; $i -lt 30; $i++) {
                $o = 2 + $i * 12
                $id = [int]$v[$o]
                if ($id -eq 0) { continue }
                $raw = [int64]0
                for ($b = 5; $b -ge 0; $b--) { $raw = ($raw -shl 8) + [int64]$v[$o + 5 + $b] }
                $attrs[$id] = @{ Current = [int]$v[$o + 3]; Worst = [int]$v[$o + 4]; Raw = $raw }
            }
            $byPnp[(([string]$p.InstanceName) -replace '_\d+$', '').ToUpperInvariant()] = $attrs
        }
    } catch { }
    $result = @{}
    if ($byPnp.Count -eq 0) { return $result }
    foreach ($dd in (Get-CimInstance Win32_DiskDrive -ErrorAction SilentlyContinue)) {
        $k = ([string]$dd.PNPDeviceID).ToUpperInvariant()
        if ($byPnp.ContainsKey($k)) { $result[[int]$dd.Index] = $byPnp[$k] }
    }
    return $result
}

function Get-WSDiskDiagnosis {
    <#
    .SYNOPSIS
        Explica em portugues o que os numeros do disco significam e o que fazer.
    #>
    param($Disk, $Smart)
    $ssd = $Disk.Media -match 'SSD'
    $realloc = if ($Smart -and $Smart[5]) { $Smart[5].Raw } else { $null }
    $pending = if ($Smart -and $Smart[197]) { $Smart[197].Raw } else { $null }
    $offline = if ($Smart -and $Smart[198]) { $Smart[198].Raw } else { $null }
    $crc = if ($Smart -and $Smart[199]) { $Smart[199].Raw } else { $null }
    $reported = if ($Smart -and $Smart[187]) { $Smart[187].Raw } else { $null }
    $lines = New-Object System.Collections.Generic.List[string]
    $short = New-Object System.Collections.Generic.List[string]
    $level = 'ok'
    $bump = { param($l) if ($l -eq 'bad' -or ($l -eq 'warn' -and $script:lvl -eq 'ok')) { $script:lvl = $l } }
    $script:lvl = 'ok'
    if ($null -ne $Disk.Life -and $Disk.Life -le 10) {
        & $bump 'bad'
        $short.Add("desgaste das c$([char]0x00E9)lulas do SSD (vida $([char]0x00FA)til $($Disk.Life)%), sem erros de leitura")
        $lines.Add("Desgaste: as c$([char]0x00E9)lulas de mem$([char]0x00F3)ria do SSD chegaram ao limite de grava$([char]0x00E7)$([char]0x00F5)es previsto pelo fabricante (vida $([char]0x00FA)til $($Disk.Life)%). Isso n$([char]0x00E3)o $([char]0x00E9) erro de leitura: o disco ainda l$([char]0x00EA) e grava, mas pode passar a funcionar s$([char]0x00F3) para leitura ou parar sem aviso. Copie os arquivos importantes e planeje a troca; n$([char]0x00E3)o use como disco principal.")
    } elseif ($null -ne $Disk.Life -and $Disk.Life -le 30) {
        & $bump 'warn'
        $short.Add("vida $([char]0x00FA)til do SSD em $($Disk.Life)%")
        $lines.Add("Desgaste: restam $($Disk.Life)% da vida $([char]0x00FA)til das c$([char]0x00E9)lulas do SSD. Funciona normalmente, mas j$([char]0x00E1) vale manter backup em dia.")
    }
    $growing = $Disk.Trend -match '^subiu'
    if (($realloc -gt 0) -or ($pending -gt 0) -or ($offline -gt 0)) {
        $severe = $growing -or $realloc -gt 50 -or $pending -ge 10 -or $offline -ge 10
        & $bump $(if ($severe) { 'bad' } else { 'warn' })
        $short.Add("$([int64]$pending + [int64]$offline) setor(es) pendente(s)/incorrig$([char]0x00ED)vel(is), $([int64]$realloc) realocado(s)" + $(if ($severe) { ", aumentando" } else { ", est$([char]0x00E1)veis" }))
        $txt = "Setores: $([int64]$realloc) realocado(s), $([int64]$pending) pendente(s), $([int64]$offline) incorrig$([char]0x00ED)vel(is)."
        if ($pending -gt 0 -and -not $severe) { $txt += " Pendente $([char]0x00E9) um setor que falhou numa leitura e aguarda ser regravado: ao ser regravado o disco o conserta ou troca por um reserva. Poucos e est$([char]0x00E1)veis n$([char]0x00E3)o indicam que o disco est$([char]0x00E1) morrendo. Para resolver: fa$([char]0x00E7)a backup e use Reescrever o disco inteiro (apaga tudo) ou a Varredura de setores." }
        elseif ($severe) { $txt += " S$([char]0x00E3)o muitos ou est$([char]0x00E3)o aumentando: copie os arquivos agora e troque o disco." }
        else { $txt += " O disco j$([char]0x00E1) trocou esses setores por reservas; acompanhe se o n$([char]0x00FA)mero sobe." }
        $lines.Add($txt)
    }
    if ($crc -gt 0) {
        & $bump 'warn'
        $short.Add("$crc erro(s) de cabo SATA")
        $lines.Add("Erros de transmiss$([char]0x00E3)o: $crc. N$([char]0x00E3)o $([char]0x00E9) defeito do disco: $([char]0x00E9) o cabo SATA ou o conector (o contador nunca zera; s$([char]0x00F3) preocupa se subir). Se subir, troque o cabo ou a porta SATA da placa-m$([char]0x00E3)e.")
    }
    if ($Disk.Errors -gt 0) {
        $noDefect = ($Smart -and $realloc -eq 0 -and $pending -eq 0 -and -not ($offline -gt 0))
        if ($Smart -and -not $noDefect -and -not $growing) {
            & $bump 'warn'
            $lines.Add("Erros n$([char]0x00E3)o corrigidos: $($Disk.Errors), compat$([char]0x00ED)veis com os setores pendentes acima" + $(if ($Disk.Trend) { " ($($Disk.Trend))" } else { '' }) + ".")
        } elseif ($growing) {
            & $bump 'bad'
            $short.Add("erros de leitura aumentando")
            $lines.Add("Erros n$([char]0x00E3)o corrigidos: $($Disk.Errors), e o n$([char]0x00FA)mero $($Disk.Trend). O disco est$([char]0x00E1) piorando: fa$([char]0x00E7)a backup agora.")
        } elseif ($noDefect) {
            & $bump 'warn'
            $short.Add("$($Disk.Errors) erro(s) antigo(s), sem defeito f$([char]0x00ED)sico")
            $lines.Add("Erros n$([char]0x00E3)o corrigidos: $($Disk.Errors) registrado(s) pelo pr$([char]0x00F3)prio disco em algum momento dos $('{0:N0}' -f [int64]$Disk.Hours) horas de uso, mas sem setores realocados ou pendentes" + $(if ($Disk.Trend) { " e sem aumento ($($Disk.Trend))" } else { '' }) + ". Costuma vir de queda de energia ou mau contato no cabo; n$([char]0x00E3)o indica defeito ativo. O WINSPEED acompanha e avisa se o n$([char]0x00FA)mero subir.")
        } else {
            & $bump 'warn'
            $short.Add("$($Disk.Errors) erro(s) de leitura n$([char]0x00E3)o corrigidos")
            $lines.Add("Erros n$([char]0x00E3)o corrigidos: $($Disk.Errors). O disco n$([char]0x00E3)o informa os atributos de setores ao Windows, ent$([char]0x00E3)o n$([char]0x00E3)o d$([char]0x00E1) para separar defeito f$([char]0x00ED)sico de um erro antigo. Fa$([char]0x00E7)a backup e rode a Varredura de setores.")
        }
    }
    if ($reported -gt 0 -and -not ($Disk.Errors -gt 0)) {
        & $bump 'warn'
        $lines.Add("O disco relatou $reported erro(s) de leitura n$([char]0x00E3)o corrig$([char]0x00ED)vel(is) ao sistema. Fa$([char]0x00E7)a backup e rode a Varredura de setores.")
    }
    if ($Disk.Temp -ge 70) { & $bump 'warn'; $short.Add("temperatura alta"); $lines.Add("Temperatura alta ($($Disk.Temp) $([char]0x00B0)C): melhore a ventila$([char]0x00E7)$([char]0x00E3)o do gabinete.") }
    if ($Disk.Health -eq 'Unhealthy') { & $bump 'bad'; $short.Add("o disco relatou falha iminente"); $lines.Add("O pr$([char]0x00F3)prio disco avisou falha iminente (SMART). Copie os arquivos agora.") }
    $lines.Add("Importante: Verificar/Corrigir erros (chkdsk) confere o sistema de arquivos (pastas, $([char]0x00ED)ndices). A sa$([char]0x00FA)de f$([char]0x00ED)sica vem dos n$([char]0x00FA)meros acima, que o chkdsk n$([char]0x00E3)o muda. 'Estado no Windows' $([char]0x00E9) um aviso geral que s$([char]0x00F3) muda quando o pr$([char]0x00F3)prio disco declara falha; os atributos detalhados avisam bem antes.")
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Level $script:lvl
    $o | Add-Member NoteProperty Text ([string[]]$lines)
    $o | Add-Member NoteProperty Short ([string[]]$short)
    return $o
}

function Get-WSMemoryTop {
    <#
    .SYNOPSIS
        Programas que mais usam memoria (conjunto de trabalho privado, como no Gerenciador de Tarefas),
        somando os processos de mesmo nome, mais as maquinas virtuais do Hyper-V.
    #>
    param([int]$Top = 12)
    $rows = @{}
    $counts = @{}
    try {
        foreach ($p in (Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -ErrorAction Stop)) {
            if ($p.Name -in '_Total', 'Idle') { continue }
            $n = ([string]$p.Name) -replace '#\d+$', ''
            $rows[$n] = [double]$rows[$n] + [double]$p.WorkingSetPrivate
            $counts[$n] = [int]$counts[$n] + 1
        }
    } catch {
        foreach ($p in (Get-Process)) { $rows[$p.ProcessName] = [double]$rows[$p.ProcessName] + [double]$p.WorkingSet64; $counts[$p.ProcessName] = [int]$counts[$p.ProcessName] + 1 }
    }
    $desc = @{}
    try { foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { if (-not $desc[$p.ProcessName] -and $p.Description) { $desc[$p.ProcessName] = [string]$p.Description } } } catch { }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($k in $rows.Keys) {
        $label = if ($k -match '^vmmem') { "M$([char]0x00E1)quinas virtuais (vmmem)" } elseif ($desc[$k] -and $desc[$k] -ne $k) { "$($desc[$k]) ($k)" } else { $k }
        if ($label.Length -gt 48) { $label = $label.Substring(0, 45) + '...' }
        if ($counts[$k] -gt 1) { $label += " - $($counts[$k]) processos" }
        $list.Add([pscustomobject]@{ Name = $label; Bytes = $rows[$k] })
    }
    try {
        foreach ($vm in @(Get-VM -ErrorAction Stop | Where-Object { [string]$_.State -in 'Running', '2' })) {
            $list.Add([pscustomobject]@{ Name = "VM do Hyper-V: $($vm.Name)"; Bytes = [double]$vm.MemoryAssigned })
        }
    } catch { }
    return @($list | Sort-Object Bytes -Descending | Select-Object -First $Top)
}


function Get-WSHypervisorReason {
    <#
    .SYNOPSIS
        Com o hipervisor do Windows ligado a BIOS informa a virtualizacao como "desligada";
        descobre quem ligou o hipervisor (nem sempre e o recurso Hyper-V).
    #>
    $who = New-Object System.Collections.Generic.List[string]
    $names = [ordered]@{
        'Microsoft-Hyper-V-All'            = "recurso Hyper-V"
        'VirtualMachinePlatform'           = "Plataforma de M$([char]0x00E1)quina Virtual (WSL 2 / Android)"
        'HypervisorPlatform'               = "Plataforma do Hipervisor do Windows (VirtualBox/VMware)"
        'Containers-DisposableClientVM'    = "$([char]0x00C1)rea Restrita do Windows (Sandbox)"
    }
    foreach ($f in $names.Keys) {
        try {
            $st = (Get-WindowsOptionalFeature -Online -FeatureName $f -ErrorAction Stop).State
            if ([string]$st -in 'Enabled', '2') { $who.Add($names[$f]) }
        } catch { }
    }
    try {
        $dg = Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        if (@($dg.SecurityServicesRunning) -contains 2) { $who.Add("Integridade de mem$([char]0x00F3)ria (Seguran$([char]0x00E7)a do Windows > Isolamento de n$([char]0x00FA)cleo)") }
        elseif ([int]$dg.VirtualizationBasedSecurityStatus -eq 2) { $who.Add("Seguran$([char]0x00E7)a baseada em virtualiza$([char]0x00E7)$([char]0x00E3)o (VBS)") }
    } catch { }
    if ($who.Count) { return "Ligada na BIOS e em uso pelo Windows: " + ($who -join ', ') }
    return "Ligada na BIOS e em uso pelo hipervisor do Windows"
}

#endregion

#region Health.ps1
# ============================================================================
#  Check-up de saude do computador (nota de 0 a 100 e pontos de atencao)
# ============================================================================

function Get-WSHealthCheck {
    <#
    .SYNOPSIS
        Faz verificacoes rapidas (somente leitura) e devolve a nota e a lista.
        State: ok, warn (atencao) ou bad (problema). Fix: pagina ou acao sugerida.
    #>
    $checks = New-Object System.Collections.Generic.List[object]
    function Add-Check($Title, $Value, $Detail, $State, $Fix, $FixText, [int]$Icon, $Auto) {
        $checks.Add([pscustomobject]@{ Title = $Title; Value = $Value; Detail = $Detail; State = $State; Fix = $Fix; FixText = $FixText; Icon = $Icon; Auto = $Auto })
    }

    # Memoria e tempo ligado
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $total = [double]$os.TotalVisibleMemorySize * 1KB
        $free = [double]$os.FreePhysicalMemory * 1KB
        $pct = [int](($total - $free) / $total * 100)
        $st = if ($pct -ge 90) { 'bad' } elseif ($pct -ge 80) { 'warn' } else { 'ok' }
        Add-Check "Mem$([char]0x00F3)ria RAM em uso" "$pct%" ("{0} livres de {1}" -f (Format-WSSize $free), (Format-WSSize $total)) $st 'Startup' "Ver inicializa$([char]0x00E7)$([char]0x00E3)o" 0xE964
        $hours = [int]((Get-Date) - $os.LastBootUpTime).TotalHours
        $up = if ($hours -ge 48) { "{0} dias" -f [Math]::Floor($hours / 24) } else { "$hours h" }
        $st = if ($hours -ge 168) { 'bad' } elseif ($hours -ge 72) { 'warn' } else { 'ok' }
        $det = if ($st -eq 'ok') { "Desde o $([char]0x00FA)ltimo rein$([char]0x00ED)cio" } else { "Reiniciar libera mem$([char]0x00F3)ria e conclui atualiza$([char]0x00E7)$([char]0x00F5)es" }
        Add-Check "Tempo ligado" $up $det $st 'Restart' "Reiniciar" 0xE823
    } catch { }

    # Disco do sistema
    try {
        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop
        $freePct = [int]($disk.FreeSpace / $disk.Size * 100)
        $st = if ($freePct -lt 5 -or $disk.FreeSpace -lt 5GB) { 'bad' } elseif ($freePct -lt 12 -or $disk.FreeSpace -lt 15GB) { 'warn' } else { 'ok' }
        Add-Check "Espa$([char]0x00E7)o no disco $env:SystemDrive" ("{0} livres" -f (Format-WSSize $disk.FreeSpace)) "$freePct% do disco dispon$([char]0x00ED)vel" $st 'Cleanup' "Fazer limpeza" 0xEDA2 'Cleanup'
    } catch { }

    # Temporarios
    try {
        $tmp = Get-WSPathSize -Paths @($env:TEMP, "$env:SystemRoot\Temp")
        $st = if ($tmp -ge 3GB) { 'bad' } elseif ($tmp -ge 700MB) { 'warn' } else { 'ok' }
        Add-Check "Arquivos tempor$([char]0x00E1)rios" (Format-WSSize $tmp) "Pastas TEMP do usu$([char]0x00E1)rio e do Windows" $st 'Cleanup' "Fazer limpeza" 0xEA99 'Cleanup'
    } catch { }

    # Inicializacao
    try {
        $items = @(Get-WSStartupItems)
        $on = @($items | Where-Object Enabled).Count
        $st = if ($on -ge 15) { 'bad' } elseif ($on -ge 9) { 'warn' } else { 'ok' }
        Add-Check "Programas na inicializa$([char]0x00E7)$([char]0x00E3)o" "$on" "$on de $($items.Count) abrem junto com o Windows" $st 'Startup' "Revisar" 0xE7E8
    } catch { }

    # Antivirus
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $age = [int]$mp.AntivirusSignatureAge
        $other = @()
        try { $other = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop | Where-Object { $_.displayName -notmatch 'Defender' -and (([int]$_.productState -shr 12) -band 0xF) -eq 1 } | ForEach-Object displayName) } catch { }
        if (-not $mp.RealTimeProtectionEnabled -and $other.Count) {
            Add-Check "Antiv$([char]0x00ED)rus" "Ativo" ("Protegido por " + (($other | Select-Object -Unique) -join ', ')) 'ok' $null $null 0xEA18
        } elseif (-not $mp.RealTimeProtectionEnabled) {
            Add-Check "Antiv$([char]0x00ED)rus" "Prote$([char]0x00E7)$([char]0x00E3)o desligada" "A prote$([char]0x00E7)$([char]0x00E3)o em tempo real do Microsoft Defender est$([char]0x00E1) desativada" 'bad' 'Defender' "Abrir Seguran$([char]0x00E7)a" 0xEA18 'Defender'
        } elseif ($age -gt 7) {
            Add-Check "Antiv$([char]0x00ED)rus" "Desatualizado" "Defini$([char]0x00E7)$([char]0x00F5)es com $age dias" 'warn' 'Defender' "Abrir Seguran$([char]0x00E7)a" 0xEA18 'DefenderUpdate'
        } else {
            Add-Check "Antiv$([char]0x00ED)rus" "Ativo" "Microsoft Defender em dia" 'ok' $null $null 0xEA18
        }
    } catch {
        try {
            $av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop)
            if ($av.Count) { Add-Check "Antiv$([char]0x00ED)rus" "Ativo" (($av.displayName | Select-Object -Unique) -join ', ') 'ok' $null $null 0xEA18 }
        } catch { }
    }

    # Firewall
    try {
        $off = @(Get-NetFirewallProfile -ErrorAction Stop | Where-Object { -not $_.Enabled })
        if ($off.Count) { Add-Check "Firewall" "Desligado" ("Perfis sem prote$([char]0x00E7)$([char]0x00E3)o: " + ($off.Name -join ', ')) 'bad' 'Firewall' "Ativar firewall" 0xE72E 'Firewall' }
        else { Add-Check "Firewall" "Ativo" "Todas as redes protegidas" 'ok' $null $null 0xE72E }
    } catch { }

    # Drivers
    try {
        $bad = @(Get-WSProblemDevices)
        if ($bad.Count) { Add-Check "Drivers" "$($bad.Count) com problema" "Dispositivos com alerta no Gerenciador de Dispositivos" 'warn' 'Drivers' "Ver drivers" 0xE772 'Drivers' }
        else { Add-Check "Drivers" "Tudo certo" "Nenhum dispositivo com problema" 'ok' $null $null 0xE772 }
    } catch { }

    # Reinicio pendente
    try {
        $r = Test-WSPendingReboot
        if ($r.Pending) { Add-Check "Rein$([char]0x00ED)cio pendente" "Sim" ("Aguardando: " + ($r.Reasons -join ', ')) 'warn' 'Restart' "Reiniciar" 0xE777 }
        else { Add-Check "Rein$([char]0x00ED)cio pendente" "N$([char]0x00E3)o" "Nada aguardando rein$([char]0x00ED)cio" 'ok' $null $null 0xE777 }
    } catch { }

    # Telemetria
    try {
        $tel = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' -Name AllowTelemetry -ErrorAction SilentlyContinue).AllowTelemetry
        if ($null -eq $tel) { $tel = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' -Name AllowTelemetry -ErrorAction SilentlyContinue).AllowTelemetry }
        if ($null -ne $tel -and [int]$tel -le 1) { Add-Check "Privacidade" "Telemetria reduzida" "Coleta de dados no m$([char]0x00ED)nimo" 'ok' $null $null 0xE7B3 }
        else { Add-Check "Privacidade" "Telemetria ativa" "O Windows envia dados de uso para a Microsoft" 'warn' 'Tweaks' "Ver ajustes" 0xE7B3 'Telemetry' }
    } catch { }

    $score = 100
    foreach ($c in $checks) { if ($c.State -eq 'warn') { $score -= 7 } elseif ($c.State -eq 'bad') { $score -= 15 } }
    $score = [Math]::Max(5, $score)
    $all = $checks.ToArray()
    $warn = 0
    foreach ($c in $all) { if ($c.State -ne 'ok') { $warn++ } }
    $result = New-Object PSObject
    $result | Add-Member -NotePropertyName Score -NotePropertyValue ([int]$score)
    $result | Add-Member -NotePropertyName Checks -NotePropertyValue $all
    $result | Add-Member -NotePropertyName Warnings -NotePropertyValue $warn
    $result | Add-Member -NotePropertyName Time -NotePropertyValue ((Get-Date).ToString('HH:mm'))
    return $result
}

function Invoke-WSHealthAutoFix {
    <#
    .SYNOPSIS
        Resolve automaticamente os pontos de atencao do check-up que tem solucao segura.
    #>
    param([string[]]$Fixes)
    $ErrorActionPreference = 'Continue'
    $fixes = @($Fixes | Where-Object { $_ } | Select-Object -Unique)
    $done = New-Object System.Collections.Generic.List[string]
    $i = 0
    foreach ($f in $fixes) {
        $i++
        Set-WSStatus -Percent ([int](($i - 1) / $fixes.Count * 100))
        switch ($f) {
            'Cleanup' {
                Set-WSStatus -Text "Resolvendo: limpeza de arquivos tempor$([char]0x00E1)rios"
                $keys = @(Get-WSCleanupTargets | Where-Object Default | ForEach-Object Key)
                $freed = Invoke-WSCleanup -Keys $keys
                $done.Add("Limpeza: $(Format-WSSize $freed) liberados")
            }
            'Defender' {
                Set-WSStatus -Text "Resolvendo: ligando o Microsoft Defender"
                try {
                    Set-MpPreference -DisableRealtimeMonitoring $false -ErrorAction Stop
                    Start-Sleep -Seconds 2
                    if ((Get-MpComputerStatus).RealTimeProtectionEnabled) { $done.Add("Antiv$([char]0x00ED)rus: prote$([char]0x00E7)$([char]0x00E3)o em tempo real ligada") }
                    else { Write-WSLog "O Windows n$([char]0x00E3)o ligou a prote$([char]0x00E7)$([char]0x00E3)o em tempo real (pode estar bloqueada pela Prote$([char]0x00E7)$([char]0x00E3)o contra Adultera$([char]0x00E7)$([char]0x00E3)o ou por uma pol$([char]0x00ED)tica). Abra Seguran$([char]0x00E7)a do Windows e ligue manualmente." -Level WARN }
                } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ligar o Defender: $($_.Exception.Message)" -Level WARN }
                try { Update-MpSignature -ErrorAction Stop; $done.Add("Antiv$([char]0x00ED)rus: defini$([char]0x00E7)$([char]0x00F5)es atualizadas") } catch { }
            }
            'DefenderUpdate' {
                Set-WSStatus -Text "Resolvendo: atualizando o antiv$([char]0x00ED)rus"
                try { Update-MpSignature -ErrorAction Stop; $done.Add("Antiv$([char]0x00ED)rus: defini$([char]0x00E7)$([char]0x00F5)es atualizadas") } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel atualizar o Defender: $($_.Exception.Message)" -Level WARN }
            }
            'Firewall' {
                Set-WSStatus -Text "Resolvendo: ligando o firewall"
                try { Set-NetFirewallProfile -All -Enabled True -ErrorAction Stop; $done.Add("Firewall: ligado em todas as redes") } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ligar o firewall: $($_.Exception.Message)" -Level WARN }
            }
            'Telemetry' {
                Set-WSStatus -Text "Resolvendo: reduzindo a telemetria"
                Invoke-WSTweak -Key 'TweakTelemetry'
                $done.Add("Privacidade: telemetria desativada")
            }
            'Drivers' {
                Set-WSStatus -Text "Resolvendo: procurando drivers no Windows Update"
                try {
                    $list = @(Find-WSDriverUpdates)
                    if ($list.Count) {
                        $r = Install-WSDriverUpdates -Ids ([string[]]@($list | ForEach-Object Id))
                        $done.Add("Drivers: $($r.Installed) de $($r.Total) instalados")
                    } else { Write-WSLog "Nenhum driver novo no Windows Update para o dispositivo com problema. Veja a tela Drivers." -Level WARN }
                } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel procurar drivers: $($_.Exception.Message)" -Level WARN }
            }
        }
    }
    Set-WSStatus -Percent 100
    foreach ($d in $done) { Write-WSLog "  $d" -Level OK }
    return [pscustomobject]@{ Done = @($done) }
}

#endregion

#region Iso.ps1
# ============================================================================
#  ISO personalizada: Windows mais leve, sem exigencias e com conta local
#  Etapas: montar ISO > copiar > exportar so a edicao escolhida > editar a
#  imagem offline (bloatware, registro, drivers) > autounattend.xml > ISO/USB
# ============================================================================

function Get-WSIsoInfo {
    <#
    .SYNOPSIS
        Monta a ISO e le as edicoes disponiveis em install.wim/install.esd.
    #>
    param([Parameter(Mandatory)][string]$IsoPath)
    if (-not (Test-Path -LiteralPath $IsoPath)) { throw "Arquivo n$([char]0x00E3)o encontrado: $IsoPath" }
    $image = Get-DiskImage -ImagePath $IsoPath -ErrorAction Stop
    if (-not $image.Attached) {
        Write-WSLog "Montando $IsoPath"
        Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -ErrorAction Stop | Out-Null
    }
    $letter = $null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not $letter -and $clock.Elapsed.TotalSeconds -lt 60) {
        Start-Sleep -Milliseconds 500
        $letter = (Get-DiskImage -ImagePath $IsoPath | Get-Volume).DriveLetter
    }
    if (-not $letter) { throw "A ISO foi montada, mas o Windows n$([char]0x00E3)o atribuiu uma letra de unidade." }
    $drive = "${letter}:"
    $wim = Join-Path $drive 'sources\install.wim'
    if (-not (Test-Path $wim)) { $wim = Join-Path $drive 'sources\install.esd' }
    if (-not (Test-Path $wim)) {
        Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
        throw "Esta ISO n$([char]0x00E3)o parece ser de instala$([char]0x00E7)$([char]0x00E3)o do Windows (install.wim/install.esd n$([char]0x00E3)o encontrado)."
    }
    $editions = foreach ($img in Get-WindowsImage -ImagePath $wim -ErrorAction Stop) {
        $d = Get-WindowsImage -ImagePath $wim -Index $img.ImageIndex -ErrorAction SilentlyContinue
        [pscustomobject]@{
            Index     = [int]$img.ImageIndex
            Name      = [string]$img.ImageName
            EditionId = [string]$d.EditionId
            Version   = [string]$d.Version
            Language  = [string](@($d.Languages)[0])
            Arch      = switch ([int]$d.Architecture) { 0 { 'x86' } 9 { 'x64' } 12 { 'ARM64' } default { '' } }
            SizeGB    = [Math]::Round($img.ImageSize / 1GB, 1)
        }
    }
    Write-WSLog ("ISO montada em {0}: {1} edi$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es)" -f $drive, @($editions).Count) -Level OK
    return [pscustomobject]@{
        IsoPath  = $IsoPath
        Drive    = $drive
        Wim      = $wim
        Editions = @($editions)
        Win11    = [bool](@($editions | Where-Object { $_.Name -match 'Windows 11' -or $_.Version -match '^10\.0\.2[2-9]' }).Count)
    }
}

function Dismount-WSIso {
    param([string]$IsoPath)
    if ($IsoPath) { Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null }
}

function Get-WSIsoUsbDisks {
    <#
    .SYNOPSIS
        Pendrives/discos USB que podem receber o instalador.
    #>
    Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Size -ge 7GB } | ForEach-Object {
        [pscustomobject]@{ Number = $_.Number; Name = $_.FriendlyName; SizeGB = [Math]::Round($_.Size / 1GB, 1) }
    }
}

function Find-WSOscdimg {
    $cmd = Get-Command oscdimg.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($root in @("${env:ProgramFiles(x86)}\Windows Kits", "$env:ProgramFiles\Windows Kits",
            "$env:LOCALAPPDATA\Microsoft\WinGet\Packages", "$env:ProgramFiles\WinGet\Packages")) {
        if (-not $root -or -not (Test-Path $root)) { continue }
        $found = Get-ChildItem $root -Recurse -Filter oscdimg.exe -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\(x86|arm|arm64)\\' } | Select-Object -First 1
        if (-not $found) { $found = Get-ChildItem $root -Recurse -Filter oscdimg.exe -ErrorAction SilentlyContinue | Select-Object -First 1 }
        if ($found) { return $found.FullName }
    }
    foreach ($link in @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\oscdimg.exe", "$env:ProgramFiles\WinGet\Links\oscdimg.exe")) {
        if (Test-Path -LiteralPath $link) { return $link }
    }
    return $null
}

function Get-WSOscdimg {
    $exe = Find-WSOscdimg
    if ($exe) { return $exe }
    Write-WSLog "Instalando o oscdimg (ferramenta da Microsoft que gera arquivos ISO)..."
    Set-WSStatus -Text "Instalando o oscdimg" -Percent -1
    if (Install-WSWinget) { [void](Invoke-WSWingetPackage -Action install -Id 'Microsoft.OSCDIMG') }
    $exe = Find-WSOscdimg
    if (-not $exe) { throw "N$([char]0x00E3)o foi poss$([char]0x00ED)vel instalar o oscdimg. Instale manualmente com: winget install -e --id Microsoft.OSCDIMG" }
    return $exe
}

function ConvertTo-WSRobocopyPath {
    # "G:\" entre aspas vira G:" para o robocopy (a barra escapa a aspa) e ele sai com codigo 16.
    param([string]$Path)
    $p = $Path.TrimEnd('\')
    if ($p -match '^[A-Za-z]:$') { $p += '\.' }
    return $p
}

function Invoke-WSRobocopy {
    param([string]$Source, [string]$Destination, [string[]]$Extra = @())
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $src = ConvertTo-WSRobocopyPath $Source
    $dst = ConvertTo-WSRobocopyPath $Destination
    $args_ = @($src, $dst, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1') + $Extra
    $out = & robocopy.exe @args_ 2>&1 | Out-String
    $code = $LASTEXITCODE
    if ($code -ge 8) {
        $detail = (($out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 4) -join ' | '
        throw "Falha ao copiar $Source para $Destination (robocopy c$([char]0x00F3)digo $code). $detail"
    }
}

function Set-WSOfflineReg {
    param([string]$Key, [string]$Name, [string]$Type = 'REG_DWORD', [string]$Value)
    $out = if ($Name) { & reg.exe add $Key /v $Name /t $Type /d $Value /f 2>&1 } else { & reg.exe add $Key /ve /t $Type /d $Value /f 2>&1 }
    if ($LASTEXITCODE -ne 0) { Write-WSLog "Registro offline: falha em $Key\$Name ($out)" -Level WARN }
}

function Edit-WSOfflineRegistry {
    <#
    .SYNOPSIS
        Ajustes gravados direto no registro da imagem (valem para todos os usuarios novos).
    #>
    param([string]$MountDir, [hashtable]$Options)
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $hives = @{
        WS_SOFT = Join-Path $MountDir 'Windows\System32\config\SOFTWARE'
        WS_SYS  = Join-Path $MountDir 'Windows\System32\config\SYSTEM'
        WS_DEF  = Join-Path $MountDir 'Users\Default\NTUSER.DAT'
    }
    foreach ($h in $hives.Keys) {
        & reg.exe load "HKLM\$h" $hives[$h] 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "N$([char]0x00E3)o foi poss$([char]0x00ED)vel abrir o registro da imagem ($h)." }
    }
    try {
        $S = 'HKLM\WS_SOFT'; $Y = 'HKLM\WS_SYS'; $D = 'HKLM\WS_DEF'
        if ($Options.Bypass) {
            Write-WSLog "Imagem: removendo exig$([char]0x00EA)ncias de TPM, Secure Boot, CPU e RAM"
            foreach ($n in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck') { Set-WSOfflineReg "$Y\Setup\LabConfig" $n REG_DWORD 1 }
            Set-WSOfflineReg "$Y\Setup\MoSetup" 'AllowUpgradesWithUnsupportedTPMOrCPU' REG_DWORD 1
            Set-WSOfflineReg "$D\Control Panel\UnsupportedHardwareNotificationCache" 'SV1' REG_DWORD 0
            Set-WSOfflineReg "$D\Control Panel\UnsupportedHardwareNotificationCache" 'SV2' REG_DWORD 0
        }
        if ($Options.LocalAccount) {
            Set-WSOfflineReg "$S\Microsoft\Windows\CurrentVersion\OOBE" 'BypassNRO' REG_DWORD 1
        }
        if ($Options.Privacy) {
            Write-WSLog "Imagem: telemetria, an$([char]0x00FA)ncios e sugest$([char]0x00F5)es desativados"
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\DataCollection" 'AllowTelemetry' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\AdvertisingInfo" 'DisabledByGroupPolicy' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\CloudContent" 'DisableWindowsConsumerFeatures' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\CloudContent" 'DisableConsumerAccountStateContent' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\System" 'EnableActivityFeed' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\Windows Chat" 'ChatIcon' REG_DWORD 3
            Set-WSOfflineReg "$S\Microsoft\Windows\CurrentVersion\Communications" 'ConfigureChatAutoInstall' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\WindowsCopilot" 'TurnOffWindowsCopilot' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\WindowsAI" 'DisableAIDataAnalysis' REG_DWORD 1
            Set-WSOfflineReg "$S\Policies\Microsoft\Dsh" 'AllowNewsAndInterests' REG_DWORD 0
            Set-WSOfflineReg "$S\Policies\Microsoft\Windows\Explorer" 'DisableSearchBoxSuggestions' REG_DWORD 1
            foreach ($k in 'DevHomeUpdate', 'OutlookUpdate') {
                & reg.exe delete "$S\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\$k" /f 2>&1 | Out-Null
            }
            $cdm = "$D\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            foreach ($n in 'ContentDeliveryAllowed', 'FeatureManagementEnabled', 'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled',
                'PreInstalledAppsEverEnabled', 'SilentInstalledAppsEnabled', 'SoftLandingEnabled', 'SubscribedContentEnabled',
                'SystemPaneSuggestionsEnabled', 'SubscribedContent-310093Enabled', 'SubscribedContent-338388Enabled',
                'SubscribedContent-338389Enabled', 'SubscribedContent-338393Enabled', 'SubscribedContent-353694Enabled',
                'SubscribedContent-353696Enabled') {
                Set-WSOfflineReg $cdm $n REG_DWORD 0
            }
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" 'Enabled' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'Start_IrisRecommendations' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'TaskbarMn' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Search" 'BingSearchEnabled' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Privacy" 'TailoredExperiencesWithDiagnosticDataEnabled' REG_DWORD 0
            Set-WSOfflineReg "$D\Software\Microsoft\Siuf\Rules" 'NumberOfSIUFInPeriod' REG_DWORD 0
        }
        if ($Options.NoBitLocker) {
            Write-WSLog "Imagem: criptografia autom$([char]0x00E1)tica do disco (BitLocker) desativada"
            Set-WSOfflineReg "$Y\ControlSet001\Control\BitLocker" 'PreventDeviceEncryption' REG_DWORD 1
        }
        if ($Options.RemoveOneDrive) {
            Write-WSLog "Imagem: OneDrive n$([char]0x00E3)o ser$([char]0x00E1) instalado para novos usu$([char]0x00E1)rios"
            & reg.exe delete "$D\Software\Microsoft\Windows\CurrentVersion\Run" /v OneDriveSetup /f 2>&1 | Out-Null
        }
        if ($Options.TaskbarLeft) {
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'TaskbarAl' REG_DWORD 0
        }
        if ($Options.ShowExtensions) {
            Set-WSOfflineReg "$D\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'HideFileExt' REG_DWORD 0
        }
        if ($Options.ClassicMenu) {
            Set-WSOfflineReg "$D\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" '' REG_SZ ''
        }
    } finally {
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        Start-Sleep -Seconds 1
        foreach ($h in $hives.Keys) {
            for ($try = 0; $try -lt 5; $try++) {
                & reg.exe unload "HKLM\$h" 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { break }
                Start-Sleep -Seconds 2
            }
        }
    }
}

function ConvertTo-WSXmlText {
    param([string]$Text)
    return [System.Security.SecurityElement]::Escape($Text)
}

function New-WSAutounattend {
    <#
    .SYNOPSIS
        Gera o autounattend.xml (respostas automaticas da instalacao).
        A escolha do disco continua manual, para ninguem apagar o disco errado.
    #>
    param([hashtable]$Options, [string]$Arch = 'amd64', [string]$Language = 'pt-BR')
    $a = if ($Arch -eq 'ARM64') { 'arm64' } elseif ($Arch -eq 'x86') { 'x86' } else { 'amd64' }
    $common = "processorArchitecture=`"$a`" publicKeyToken=`"31bf3856ad364e35`" language=`"neutral`" versionScope=`"nonSxS`" xmlns:wcm=`"http://schemas.microsoft.com/WMIConfig/2002/State`""
    $lang = if ($Language) { $Language } else { 'pt-BR' }

    $pe = New-Object System.Text.StringBuilder
    if ($Options.Brazil) {
        [void]$pe.AppendLine("    <component name=`"Microsoft-Windows-International-Core-WinPE`" $common>")
        [void]$pe.AppendLine("      <SetupUILanguage><UILanguage>$lang</UILanguage></SetupUILanguage>")
        [void]$pe.AppendLine("      <InputLocale>0416:00010416</InputLocale><SystemLocale>pt-BR</SystemLocale><UILanguage>$lang</UILanguage><UserLocale>pt-BR</UserLocale>")
        [void]$pe.AppendLine("    </component>")
    }
    [void]$pe.AppendLine("    <component name=`"Microsoft-Windows-Setup`" $common>")
    if ($Options.Bypass) {
        [void]$pe.AppendLine("      <RunSynchronous>")
        $order = 1
        foreach ($n in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck') {
            [void]$pe.AppendLine("        <RunSynchronousCommand wcm:action=`"add`"><Order>$order</Order><Path>reg.exe add HKLM\SYSTEM\Setup\LabConfig /v $n /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>")
            $order++
        }
        [void]$pe.AppendLine("      </RunSynchronous>")
    }
    [void]$pe.AppendLine("      <UserData><AcceptEula>true</AcceptEula></UserData>")
    [void]$pe.AppendLine("    </component>")

    $oobe = New-Object System.Text.StringBuilder
    if ($Options.Brazil) {
        [void]$oobe.AppendLine("    <component name=`"Microsoft-Windows-International-Core`" $common>")
        [void]$oobe.AppendLine("      <InputLocale>0416:00010416</InputLocale><SystemLocale>pt-BR</SystemLocale><UILanguage>$lang</UILanguage><UserLocale>pt-BR</UserLocale>")
        [void]$oobe.AppendLine("    </component>")
    }
    [void]$oobe.AppendLine("    <component name=`"Microsoft-Windows-Shell-Setup`" $common>")
    if ($Options.Brazil) { [void]$oobe.AppendLine("      <TimeZone>E. South America Standard Time</TimeZone>") }
    [void]$oobe.AppendLine("      <OOBE>")
    [void]$oobe.AppendLine("        <HideEULAPage>true</HideEULAPage>")
    [void]$oobe.AppendLine("        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>")
    if ($Options.LocalAccount -and $Options.UserName) { [void]$oobe.AppendLine("        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>") }
    if ($Options.Privacy) { [void]$oobe.AppendLine("        <ProtectYourPC>3</ProtectYourPC>") }
    [void]$oobe.AppendLine("      </OOBE>")
    $commands = New-Object System.Collections.Generic.List[string]
    if ($Options.LocalAccount -and $Options.UserName) {
        $user = ConvertTo-WSXmlText $Options.UserName
        $pass = ConvertTo-WSXmlText ([string]$Options.Password)
        [void]$oobe.AppendLine("      <UserAccounts><LocalAccounts><LocalAccount wcm:action=`"add`">")
        [void]$oobe.AppendLine("        <Name>$user</Name><DisplayName>$user</DisplayName><Group>Administrators</Group>")
        [void]$oobe.AppendLine("        <Password><Value>$pass</Value><PlainText>true</PlainText></Password>")
        [void]$oobe.AppendLine("      </LocalAccount></LocalAccounts></UserAccounts>")
        # Entra sozinho uma vez para concluir a configuracao
        [void]$oobe.AppendLine("      <AutoLogon><Username>$user</Username><Enabled>true</Enabled><LogonCount>1</LogonCount><Password><Value>$pass</Value><PlainText>true</PlainText></Password></AutoLogon>")
        $plainUser = ([string]$Options.UserName) -replace "'", "''"
        $commands.Add("powershell.exe -NoProfile -Command `"Set-LocalUser -Name '$plainUser' -PasswordNeverExpires `$true`"")
    }
    $commands.Add('powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\WINSPEED-PrimeiroLogon.ps1')
    [void]$oobe.AppendLine("      <FirstLogonCommands>")
    $order = 1
    foreach ($c in $commands) {
        [void]$oobe.AppendLine("        <SynchronousCommand wcm:action=`"add`"><Order>$order</Order><CommandLine>$(ConvertTo-WSXmlText $c)</CommandLine></SynchronousCommand>")
        $order++
    }
    [void]$oobe.AppendLine("      </FirstLogonCommands>")
    [void]$oobe.AppendLine("    </component>")

    $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<!-- Gerado pelo WINSPEED: https://github.com/lucilowanderley/WINSPEED -->
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="windowsPE">
$($pe.ToString().TrimEnd())
  </settings>
  <settings pass="oobeSystem">
$($oobe.ToString().TrimEnd())
  </settings>
</unattend>
"@
    [void]([xml]$xml)   # valida
    return $xml
}

function Get-WSFirstLogonScript {
    param([hashtable]$Options)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# WINSPEED - executado uma vez no primeiro login')
    $lines.Add('$ErrorActionPreference = ''SilentlyContinue''')
    $lines.Add('Start-Transcript -Path C:\Windows\Setup\Scripts\WINSPEED-PrimeiroLogon.log -Append | Out-Null')
    if ($Options.RemoveBloat -and $Options.AppxList) {
        $list = (@($Options.AppxList) | ForEach-Object { "'$_'" }) -join ','
        $lines.Add("foreach (`$p in @($list)) { Get-AppxPackage -Name `$p | Remove-AppxPackage }")
    }
    if ($Options.RemoveOneDrive) {
        $lines.Add('Stop-Process -Name OneDrive -Force; foreach ($s in "$env:SystemRoot\System32\OneDriveSetup.exe","$env:SystemRoot\SysWOW64\OneDriveSetup.exe") { if (Test-Path $s) { Start-Process $s -ArgumentList ''/uninstall'' -Wait } }')
    }
    if ($Options.Privacy) {
        $lines.Add('Get-ScheduledTask -TaskPath ''\Microsoft\Windows\Application Experience\'' | Disable-ScheduledTask | Out-Null')
        $lines.Add('Get-ScheduledTask -TaskPath ''\Microsoft\Windows\Customer Experience Improvement Program\'' | Disable-ScheduledTask | Out-Null')
        $lines.Add('Set-Service -Name DiagTrack -StartupType Disabled; Stop-Service -Name DiagTrack -Force')
    }
    if ($Options.Shortcut) {
        # Atalho na area de trabalho de todos os usuarios: abre o WINSPEED mais novo (com SHA-256 conferido)
        $lines.Add('$lnk = (New-Object -ComObject WScript.Shell).CreateShortcut("$env:PUBLIC\Desktop\WINSPEED.lnk")')
        $lines.Add('$lnk.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"')
        $lines.Add('$lnk.Arguments = ''-NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/index.ps1 | iex"''')
        $lines.Add('$lnk.IconLocation = "$env:SystemRoot\System32\imageres.dll,-5374"')
        $lines.Add('$lnk.Description = ''WINSPEED - otimizador do Windows''')
        $lines.Add('$lnk.Save()')
    }
    if ($Options.MySelection) {
        # Aplica a selecao salva com o proprio WINSPEED (modo automatico, sem interface)
        $lines.Add('if (Test-Path C:\Windows\Setup\Scripts\winspeed.ps1) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\winspeed.ps1 -Config C:\Windows\Setup\Scripts\winspeed-selecao.json -Run }')
    }
    $lines.Add('Stop-Process -Name explorer -Force')
    $lines.Add('Stop-Transcript | Out-Null')
    return ($lines -join "`r`n")
}

function New-WSCustomIso {
    <#
    .SYNOPSIS
        Gera a midia personalizada. Retorna a pasta com os arquivos prontos.
    #>
    param([Parameter(Mandatory)][hashtable]$Options)
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $work = $Options.WorkDir
    $iso = Join-Path $work 'iso'
    $mount = Join-Path $work 'montagem'
    $src = $Options.Wim
    $index = [int]$Options.Index
    $mounted = $false
    try {
        # 0. Espaco livre
        $driveRoot = [IO.Path]::GetPathRoot($work)
        $free = (Get-PSDrive -Name $driveRoot.Substring(0, 1)).Free
        if ($free -lt 20GB) { throw ("Espa$([char]0x00E7)o livre insuficiente em {0}: s$([char]0x00E3)o necess$([char]0x00E1)rios 20 GB (h$([char]0x00E1) {1})." -f $driveRoot, (Format-WSSize $free)) }
        if (Test-Path $work) {
            Write-WSLog "Limpando a pasta de trabalho anterior"
            & dism.exe /Cleanup-Mountpoints 2>&1 | Out-Null
            Remove-Item $work -Recurse -Force -ErrorAction Stop
        }
        New-Item -Path $iso, $mount -ItemType Directory -Force | Out-Null

        # 1. Copia
        Set-WSStatus -Text "ISO 1/6: copiando os arquivos da ISO" -Percent 5
        Write-WSLog "Copiando $($Options.Drive) para $iso"
        Invoke-WSRobocopy -Source "$($Options.Drive)\" -Destination $iso -Extra @('/XF', 'install.wim', 'install.esd')
        & attrib.exe -r "$iso\*" /s /d 2>&1 | Out-Null

        # 2. So a edicao escolhida (ISO menor; tambem converte ESD em WIM)
        Set-WSStatus -Text "ISO 2/6: separando a edi$([char]0x00E7)$([char]0x00E3)o escolhida (pode levar 10 minutos)" -Percent 15
        $dstWim = Join-Path $iso 'sources\install.wim'
        Write-WSLog "Exportando a edi$([char]0x00E7)$([char]0x00E3)o $index de $src"
        Export-WindowsImage -SourceImagePath $src -SourceIndex $index -DestinationImagePath $dstWim -CompressionType max -ErrorAction Stop | Out-Null
        Dismount-WSIso -IsoPath $Options.IsoPath
        $info = Get-WindowsImage -ImagePath $dstWim -Index 1

        # 3. Edicao offline
        Set-WSStatus -Text "ISO 3/6: abrindo a imagem do Windows" -Percent 35
        Write-WSLog "Montando install.wim em $mount"
        Mount-WindowsImage -ImagePath $dstWim -Index 1 -Path $mount -ErrorAction Stop | Out-Null
        $mounted = $true

        if ($Options.RemoveBloat -and $Options.AppxList) {
            Set-WSStatus -Text "ISO 4/6: removendo bloatware" -Percent 45
            $prov = Get-AppxProvisionedPackage -Path $mount
            foreach ($name in $Options.AppxList) {
                foreach ($p in @($prov | Where-Object { $_.DisplayName -eq $name })) {
                    try {
                        Remove-AppxProvisionedPackage -Path $mount -PackageName $p.PackageName -ErrorAction Stop | Out-Null
                        Write-WSLog "  removido: $($p.DisplayName)"
                    } catch { Write-WSLog "  n$([char]0x00E3)o removido: $($p.DisplayName) ($($_.Exception.Message))" -Level WARN }
                }
            }
        }

        Set-WSStatus -Text "ISO 4/6: aplicando ajustes" -Percent 55
        Edit-WSOfflineRegistry -MountDir $mount -Options $Options
        $scripts = Join-Path $mount 'Windows\Setup\Scripts'
        New-Item -Path $scripts -ItemType Directory -Force | Out-Null
        if ($Options.MySelection -and $Options.SelectionJson) {
            Set-WSStatus -Text "ISO 4/6: gravando seus ajustes do WINSPEED" -Percent 57
            try {
                Get-WSScriptCopy -Destination (Join-Path $scripts 'winspeed.ps1')
                [IO.File]::WriteAllText((Join-Path $scripts 'winspeed-selecao.json'), $Options.SelectionJson, (New-Object System.Text.UTF8Encoding($false)))
                Write-WSLog "Seus ajustes do WINSPEED v$([char]0x00E3)o ser aplicados no primeiro login." -Level OK
            } catch {
                Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel gravar o WINSPEED na ISO ($($_.Exception.Message)). Os ajustes n$([char]0x00E3)o ser$([char]0x00E3)o aplicados." -Level WARN
                $Options.MySelection = $false
            }
        }
        [IO.File]::WriteAllText((Join-Path $scripts 'WINSPEED-PrimeiroLogon.ps1'), (Get-WSFirstLogonScript -Options $Options), (New-Object System.Text.UTF8Encoding($true)))

        if ($Options.Drivers) {
            Set-WSStatus -Text "ISO 4/6: incluindo os drivers deste computador" -Percent 60
            $drv = Join-Path $work 'drivers'
            New-Item -Path $drv -ItemType Directory -Force | Out-Null
            & pnputil.exe /export-driver * "$drv" 2>&1 | Out-Null
            if (Get-ChildItem $drv -Filter *.inf -Recurse | Select-Object -First 1) {
                Add-WindowsDriver -Path $mount -Driver $drv -Recurse -ErrorAction SilentlyContinue | Out-Null
                Write-WSLog "Drivers adicionados $([char]0x00E0) imagem." -Level OK
            } else {
                Write-WSLog "Nenhum driver de terceiros para incluir." -Level WARN
            }
        }

        Set-WSStatus -Text "ISO 5/6: salvando a imagem (pode levar alguns minutos)" -Percent 70
        Dismount-WindowsImage -Path $mount -Save -ErrorAction Stop | Out-Null
        $mounted = $false

        # Drivers de disco e rede tambem no instalador (boot.wim), para o SSD aparecer
        if ($Options.Drivers) {
            $boot = Join-Path $iso 'sources\boot.wim'
            $critical = @(Get-WindowsDriver -Online -ErrorAction SilentlyContinue | Where-Object { $_.ClassName -in 'SCSIAdapter', 'HDC', 'Net' })
            if ($critical.Count -and (Test-Path $boot)) {
                Write-WSLog "Incluindo $($critical.Count) drivers de disco/rede no instalador"
                Mount-WindowsImage -ImagePath $boot -Index 2 -Path $mount -ErrorAction Stop | Out-Null
                $mounted = $true
                foreach ($d in $critical) { Add-WindowsDriver -Path $mount -Driver $d.OriginalFileName -ErrorAction SilentlyContinue | Out-Null }
                Dismount-WindowsImage -Path $mount -Save -ErrorAction Stop | Out-Null
                $mounted = $false
            }
        }

        # 6. Respostas automaticas e edicao
        Set-WSStatus -Text "ISO 6/6: criando respostas autom$([char]0x00E1)ticas da instala$([char]0x00E7)$([char]0x00E3)o" -Percent 85
        $arch = $Options.Arch
        $xml = New-WSAutounattend -Options $Options -Arch $arch -Language ([string]@($info.Languages)[0])
        [IO.File]::WriteAllText((Join-Path $iso 'autounattend.xml'), $xml, (New-Object System.Text.UTF8Encoding($false)))
        Remove-Item (Join-Path $iso 'sources\PID.txt') -Force -ErrorAction SilentlyContinue
        if ($info.EditionId) {
            Set-Content -Path (Join-Path $iso 'sources\ei.cfg') -Value "[EditionID]`r`n$($info.EditionId)`r`n[Channel]`r`nRetail`r`n[VL]`r`n0" -Encoding ASCII
        }
        Remove-Item $mount -Recurse -Force -ErrorAction SilentlyContinue
        Set-WSStatus -Percent 100
        $size = (Get-ChildItem $iso -Recurse -File | Measure-Object Length -Sum).Sum
        Write-WSLog ("Arquivos da instala$([char]0x00E7)$([char]0x00E3)o prontos em {0} ({1})" -f $iso, (Format-WSSize $size)) -Level OK
        return [pscustomobject]@{ Folder = $iso; Size = $size; Edition = $info.ImageName }
    } catch {
        if ($mounted) {
            Write-WSLog "Descartando a imagem montada..." -Level WARN
            Dismount-WindowsImage -Path $mount -Discard -ErrorAction SilentlyContinue | Out-Null
        }
        Dismount-WSIso -IsoPath $Options.IsoPath
        throw
    }
}

function Export-WSIsoFile {
    <#
    .SYNOPSIS
        Gera o arquivo .iso inicializavel (BIOS e UEFI) com o oscdimg.
    #>
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$Output)
    $oscdimg = Get-WSOscdimg
    Set-WSStatus -Text "Gerando o arquivo ISO" -Percent -1
    $etfs = Join-Path $Folder 'boot\etfsboot.com'
    $efi = Join-Path $Folder 'efi\microsoft\boot\efisys.bin'
    $bootData = if (Test-Path $etfs) { "2#p0,e,b`"$etfs`"#pEF,e,b`"$efi`"" } else { "1#pEF,e,b`"$efi`"" }
    $label = 'WINSPEED_' + (Get-Date -Format 'yyMMdd')
    $arguments = @('-m', '-o', '-u2', '-udfver102', "-bootdata:$bootData", "-l$label", "`"$Folder`"", "`"$Output`"")
    Write-WSLog "oscdimg $($arguments -join ' ')"
    $p = Invoke-WSProcess -FilePath $oscdimg -Arguments $arguments -IdleSeconds 0 -Label "O oscdimg"
    if ($p.ExitCode -ne 0) { throw "O oscdimg terminou com erro (c$([char]0x00F3)digo $($p.ExitCode))." }
    Write-WSLog ("ISO criada: {0} ({1})" -f $Output, (Format-WSSize (Get-Item $Output).Length)) -Level OK
    return $Output
}

function Set-WSUsbBootCode {
    <#
    .SYNOPSIS
        Grava o codigo de boot do BOOTMGR (BIOS Legacy) no pendrive MBR.
    #>
    param([string]$Folder, [string]$Drive)
    $ErrorActionPreference = 'Continue'
    $bs = @((Join-Path $Folder 'boot\bootsect.exe'), (Join-Path $env:WINDIR 'System32\bootsect.exe')) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $bs) { Write-WSLog "bootsect.exe n$([char]0x00E3)o encontrado: o boot BIOS Legacy usa o setor gravado pela formata$([char]0x00E7)$([char]0x00E3)o do Windows." -Level WARN; return $false }
    $out = & $bs /nt60 $Drive /force /mbr 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) { Write-WSLog "C$([char]0x00F3)digo de boot BIOS Legacy gravado no pendrive." -Level OK; return $true }
    Write-WSLog "bootsect retornou $LASTEXITCODE ($($out.Trim())). O pendrive continua iniciando em UEFI." -Level WARN
    return $false
}

function Write-WSIsoUsb {
    <#
    .SYNOPSIS
        Apaga o pendrive e copia o instalador.
        MBR (padrao): particao FAT32 ativa com codigo de boot, inicia em BIOS Legacy e em UEFI.
        GPT: so UEFI.
    #>
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][int]$DiskNumber, [ValidateSet('MBR', 'GPT')][string]$Scheme = 'MBR')
    $ErrorActionPreference = 'Continue'   # programas externos escrevem no stderr
    $disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
    if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem) { throw "Por seguran$([char]0x00E7)a, s$([char]0x00F3) pendrives/discos USB podem ser usados." }
    $total = (Get-ChildItem $Folder -Recurse -File | Measure-Object Length -Sum).Sum
    $room = [Math]::Min([int64]$disk.Size - 2MB, 32GB) - 300MB
    if ($total -gt $room) { throw ("Os arquivos ({0}) n$([char]0x00E3)o cabem no pendrive (FAT32, at$([char]0x00E9) {1}). Use um pendrive maior ou crie o arquivo ISO e grave com o Ventoy." -f (Format-WSSize $total), (Format-WSSize $room)) }
    Set-WSStatus -Text "Pendrive: apagando o disco $DiskNumber" -Percent 5
    Write-WSLog "Apagando o disco $DiskNumber ($($disk.FriendlyName)), esquema $Scheme"
    if ($disk.PartitionStyle -ne 'RAW') { Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop }
    Start-Sleep -Seconds 2
    Initialize-Disk -Number $DiskNumber -PartitionStyle $Scheme -ErrorAction Stop
    $sizeMax = [Math]::Min([int64]$disk.Size - 2MB, 32GB)
    if ($Scheme -eq 'MBR') {
        $part = New-Partition -DiskNumber $DiskNumber -Size $sizeMax -IsActive -AssignDriveLetter -ErrorAction Stop
    } else {
        $part = New-Partition -DiskNumber $DiskNumber -Size $sizeMax -AssignDriveLetter -ErrorAction Stop
    }
    Start-Sleep -Seconds 2
    $part | Format-Volume -FileSystem FAT32 -NewFileSystemLabel 'WINSPEED' -Force -Confirm:$false -ErrorAction Stop | Out-Null
    $letter = (Get-Partition -DiskNumber $DiskNumber -PartitionNumber $part.PartitionNumber).DriveLetter
    if (-not $letter) { throw "O pendrive n$([char]0x00E3)o recebeu uma letra de unidade." }
    $usb = "${letter}:"
    Set-WSStatus -Text "Pendrive: copiando arquivos (pode levar 15 minutos)" -Percent 20
    $wim = Join-Path $Folder 'sources\install.wim'
    if ((Get-Item $wim).Length -gt 4000MB) {
        Write-WSLog "install.wim maior que 4 GB: dividindo para caber no FAT32"
        New-Item -Path "$usb\sources" -ItemType Directory -Force | Out-Null
        Split-WindowsImage -ImagePath $wim -SplitImagePath "$usb\sources\install.swm" -FileSize 3800 -ErrorAction Stop | Out-Null
        Invoke-WSRobocopy -Source $Folder -Destination "$usb\" -Extra @('/XF', 'install.wim')
    } else {
        Invoke-WSRobocopy -Source $Folder -Destination "$usb\"
    }
    if ($Scheme -eq 'MBR') { [void](Set-WSUsbBootCode -Folder $Folder -Drive $usb) }
    Write-WSLog "Pendrive pronto ($usb). Para instalar, inicie o computador por ele (menu de boot: F8, F11, F12 ou Esc)." -Level OK
    return $usb
}

#endregion

#region Network.ps1
# ============================================================================
#  Otimizacao da placa de rede e do TCP/IP (com copia de seguranca e desfazer)
# ============================================================================

function Get-WSNetAdapters {
    <#
    .SYNOPSIS
        Placas de rede fisicas, com tipo, velocidade e estado.
    #>
    Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -ne 'Disabled' } | ForEach-Object {
        $wifi = ($_.NdisPhysicalMedium -eq 9) -or ($_.InterfaceDescription -match 'Wi-?Fi|Wireless|802\.11|WLAN')
        [pscustomobject]@{
            Name        = $_.Name
            Description = $_.InterfaceDescription
            Type        = if ($wifi) { 'Wi-Fi' } else { 'Cabo (Ethernet)' }
            Speed       = [string]$_.LinkSpeed
            Status      = if ($_.Status -eq 'Up') { 'Conectada' } else { 'Desconectada' }
            Guid        = [string]$_.InterfaceGuid
            Up          = ($_.Status -eq 'Up')
        }
    }
}

function Get-WSNetBackupPath { Join-Path $sync.dir 'rede-backup.json' }

function Get-WSNetAdapterTuning {
    # Propriedades avancadas da placa: palavra-chave do driver e valor desejado.
    # 'max' = maior valor permitido pelo driver (buffers).
    # (funcao, e nao variavel, para existir tambem nas tarefas em segundo plano)
    return [ordered]@{
    '*ReceiveBuffers'            = 'max'   # mais pacotes na fila: menos perdas em downloads rapidos
    '*TransmitBuffers'           = 'max'   # idem para upload
    '*RSS'                       = '1'     # distribui o trafego entre os nucleos da CPU
    '*LsoV2IPv4'                 = '1'     # a placa divide os envios grandes (upload)
    '*LsoV2IPv6'                 = '1'
    '*TCPChecksumOffloadIPv4'    = '3'     # placa calcula checksums (envio e recebimento)
    '*TCPChecksumOffloadIPv6'    = '3'
    '*UDPChecksumOffloadIPv4'    = '3'
    '*UDPChecksumOffloadIPv6'    = '3'
    '*IPChecksumOffloadIPv4'     = '3'
    '*EEE'                       = '0'     # Energy Efficient Ethernet: causa quedas de velocidade
    'AdvancedEEE'                = '0'
    'EEELinkAdvertisement'       = '0'
    'EnableGreenEthernet'        = '0'     # economia de energia (Realtek)
    'GigaLite'                   = '0'     # limita a 500 Mbps para economizar (Realtek)
    'PowerSavingMode'            = '0'
    'ULPMode'                    = '0'     # Ultra Low Power (Intel)
    '*SelectiveSuspend'          = '0'     # placas USB dormindo
    'MIMOPowerSaveMode'          = '3'     # Wi-Fi: sem economia de energia no MIMO
    'ThroughputBoosterEnabled'   = '1'     # Wi-Fi Intel: aumenta a vazao
    'uAPSDSupport'               = '0'     # Wi-Fi: economia de energia que aumenta a latencia
    }
}

function Get-WSNetTuningPlan {
    <#
    .SYNOPSIS
        Lista o que seria alterado em cada placa (valor atual -> novo), sem alterar nada.
    #>
    param([string[]]$Adapters)
    $plan = New-Object System.Collections.Generic.List[object]
    $WSNetAdapterTuning = Get-WSNetAdapterTuning
    foreach ($name in $Adapters) {
        $props = @(Get-NetAdapterAdvancedProperty -Name $name -AllProperties -ErrorAction SilentlyContinue)
        foreach ($kw in $WSNetAdapterTuning.Keys) {
            $p = $props | Where-Object { $_.RegistryKeyword -eq $kw } | Select-Object -First 1
            if (-not $p) { continue }
            $target = $WSNetAdapterTuning[$kw]
            if ($target -eq 'max') {
                if ($p.NumericParameterMaxValue) {
                    $target = [string]$p.NumericParameterMaxValue
                } elseif ($p.ValidRegistryValues) {
                    $target = [string](@($p.ValidRegistryValues | ForEach-Object { [int]$_ }) | Sort-Object | Select-Object -Last 1)
                } else { continue }
            } elseif ($p.ValidRegistryValues -and ($p.ValidRegistryValues -notcontains $target)) {
                continue
            }
            $current = [string](@($p.RegistryValue)[0])
            if ($current -eq $target) { continue }
            $plan.Add([pscustomobject]@{ Adapter = $name; Keyword = $kw; Display = $p.DisplayName; Current = $current; Target = $target })
        }
    }
    return $plan.ToArray()
}

function Get-WSRegValue {
    param([string]$Path, [string]$Name)
    try { return (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

function Optimize-WSNetwork {
    <#
    .SYNOPSIS
        Ajusta TCP/IP e as placas de rede para maxima velocidade de download e upload.
        Salva os valores originais em rede-backup.json para o Undo-WSNetwork.
    .PARAMETER LowLatency
        Tambem desativa o algoritmo de Nagle (respostas mais rapidas em jogos e chamadas).
    #>
    param([switch]$LowLatency)
    $ErrorActionPreference = 'Continue'
    $adapters = @(Get-WSNetAdapters)
    if ($adapters.Count -eq 0) { throw "Nenhuma placa de rede encontrada." }
    $backupPath = Get-WSNetBackupPath
    $backup = [ordered]@{ Date = (Get-Date).ToString('s'); Adapters = @(); Power = @(); Registry = @(); Global = @{} }
    $hadBackup = Test-Path $backupPath

    # 1. Copia de seguranca do estado atual
    Set-WSStatus -Text "Rede: salvando a configura$([char]0x00E7)$([char]0x00E3)o atual" -Percent 5
    try {
        $tcp = Get-NetTCPSetting -SettingName Internet -ErrorAction Stop
        $backup.Global.AutoTuning = [string]$tcp.AutoTuningLevelLocal
        $backup.Global.Heuristics = [string]$tcp.ScalingHeuristics
        $backup.Global.Congestion = [string]$tcp.CongestionProvider
    } catch { }
    try {
        $off = Get-NetOffloadGlobalSetting -ErrorAction Stop
        $backup.Global.RSS = [string]$off.ReceiveSideScaling
        $backup.Global.RSC = [string]$off.ReceiveSegmentCoalescing
    } catch { }
    $plan = @(Get-WSNetTuningPlan -Adapters @($adapters.Name))
    $backup.Adapters = @($plan | ForEach-Object { @{ Adapter = $_.Adapter; Keyword = $_.Keyword; Value = $_.Current } })
    foreach ($a in $adapters) {
        try {
            $pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction Stop
            $backup.Power += @{ Adapter = $a.Name; Allow = [string]$pm.AllowComputerToTurnOffDevice }
        } catch { }
    }
    $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    $regs = @(@{ Path = $mm; Name = 'NetworkThrottlingIndex'; Value = 0xffffffff }, @{ Path = $mm; Name = 'SystemResponsiveness'; Value = 10 })
    if ($LowLatency) {
        foreach ($a in $adapters) {
            $ip = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.Guid)"
            if (Test-Path $ip) {
                $regs += @{ Path = $ip; Name = 'TcpAckFrequency'; Value = 1 }
                $regs += @{ Path = $ip; Name = 'TCPNoDelay'; Value = 1 }
            }
        }
    }
    foreach ($r in $regs) { $backup.Registry += @{ Path = $r.Path; Name = $r.Name; Value = (Get-WSRegValue $r.Path $r.Name) } }
    if ($hadBackup) {
        Write-WSLog "J$([char]0x00E1) existe uma c$([char]0x00F3)pia da configura$([char]0x00E7)$([char]0x00E3)o original de rede; ela foi mantida para o Desfazer."
    } else {
        $backup | ConvertTo-Json -Depth 5 | Set-Content -Path $backupPath -Encoding UTF8
        Write-WSLog "Configura$([char]0x00E7)$([char]0x00E3)o original salva em $backupPath"
    }

    # 2. TCP/IP global
    Set-WSStatus -Text "Rede: ajustando o TCP/IP" -Percent 25
    $global = @(
        @{ D = "Ajuste autom$([char]0x00E1)tico da janela TCP (downloads r$([char]0x00E1)pidos)"; A = 'int tcp set global autotuninglevel=normal' },
        @{ D = "Sem limita$([char]0x00E7)$([char]0x00E3)o heur$([char]0x00ED)stica da janela TCP"; A = 'int tcp set heuristics disabled' },
        @{ D = "Receive Side Scaling (v$([char]0x00E1)rios n$([char]0x00FA)cleos)"; A = 'int tcp set global rss=enabled' },
        @{ D = "Receive Segment Coalescing (menos uso de CPU)"; A = 'int tcp set global rsc=enabled' },
        @{ D = "Controle de congestionamento CUBIC"; A = 'int tcp set supplemental template=internet congestionprovider=cubic' }
    )
    foreach ($g in $global) {
        $out = & netsh.exe ($g.A -split ' ') 2>&1
        if ($LASTEXITCODE -eq 0) { Write-WSLog "  OK: $($g.D)" -Level OK } else { Write-WSLog "  Ignorado: $($g.D) ($(([string]$out).Trim()))" -Level WARN }
    }
    foreach ($r in $regs) {
        try {
            if (-not (Test-Path $r.Path)) { New-Item -Path $r.Path -Force | Out-Null }
            Set-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -Type DWord -Force -ErrorAction Stop
        } catch { Write-WSLog "  N$([char]0x00E3)o foi poss$([char]0x00ED)vel gravar $($r.Name): $($_.Exception.Message)" -Level WARN }
    }
    Write-WSLog "  OK: sem limite de banda para multim$([char]0x00ED)dia (NetworkThrottlingIndex)" -Level OK
    if ($LowLatency) { Write-WSLog "  OK: algoritmo de Nagle desativado (menor lat$([char]0x00EA)ncia)" -Level OK }

    # 3. Placas de rede
    $i = 0
    foreach ($a in $adapters) {
        $i++
        Set-WSStatus -Text "Rede: ajustando $($a.Name) ($i de $($adapters.Count))" -Percent (40 + [int](50 * $i / $adapters.Count))
        Write-WSLog "Placa: $($a.Name) - $($a.Description)"
        foreach ($p in @($plan | Where-Object Adapter -eq $a.Name)) {
            try {
                Set-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword $p.Keyword -RegistryValue $p.Target -NoRestart -ErrorAction Stop
                Write-WSLog "  OK: $($p.Display): $($p.Current) -> $($p.Target)" -Level OK
            } catch { Write-WSLog "  Ignorado: $($p.Display) ($($_.Exception.Message))" -Level WARN }
        }
        try {
            Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction Stop
            Write-WSLog "  OK: o Windows n$([char]0x00E3)o desliga mais a placa para economizar energia" -Level OK
        } catch { }
    }

    # 4. Reinicia as placas para aplicar (a conexao cai por alguns segundos)
    Set-WSStatus -Text "Rede: reiniciando as placas (a internet cai por alguns segundos)" -Percent 92
    foreach ($a in $adapters) { Restart-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction SilentlyContinue }
    & ipconfig.exe /flushdns 2>&1 | Out-Null
    Set-WSStatus -Percent 100
    Write-WSLog ("Rede otimizada: {0} placa(s), {1} propriedade(s) alterada(s)." -f $adapters.Count, $plan.Count) -Level OK
    return [pscustomobject]@{ Adapters = $adapters.Count; Changes = $plan.Count }
}

function Undo-WSNetwork {
    <#
    .SYNOPSIS
        Volta a configuracao de rede salva antes da primeira otimizacao.
    #>
    $ErrorActionPreference = 'Continue'
    $path = Get-WSNetBackupPath
    if (-not (Test-Path $path)) { throw "N$([char]0x00E3)o h$([char]0x00E1) c$([char]0x00F3)pia da configura$([char]0x00E7)$([char]0x00E3)o de rede: a otimiza$([char]0x00E7)$([char]0x00E3)o n$([char]0x00E3)o foi aplicada por este computador." }
    $b = Get-Content $path -Raw | ConvertFrom-Json
    Set-WSStatus -Text "Rede: restaurando a configura$([char]0x00E7)$([char]0x00E3)o original" -Percent 20
    if ($b.Global.AutoTuning) { & netsh.exe int tcp set global "autotuninglevel=$($b.Global.AutoTuning.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.Heuristics) { & netsh.exe int tcp set heuristics ($b.Global.Heuristics.ToLower()) 2>&1 | Out-Null }
    if ($b.Global.RSS) { & netsh.exe int tcp set global "rss=$($b.Global.RSS.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.RSC) { & netsh.exe int tcp set global "rsc=$($b.Global.RSC.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.Congestion) { & netsh.exe int tcp set supplemental template=internet "congestionprovider=$($b.Global.Congestion.ToLower())" 2>&1 | Out-Null }
    foreach ($r in @($b.Registry)) {
        if ($null -eq $r.Value) { Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue }
        else { Set-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -Type DWord -Force -ErrorAction SilentlyContinue }
    }
    foreach ($p in @($b.Adapters)) {
        try { Set-NetAdapterAdvancedProperty -Name $p.Adapter -RegistryKeyword $p.Keyword -RegistryValue $p.Value -NoRestart -ErrorAction Stop }
        catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel restaurar $($p.Keyword) em $($p.Adapter)" -Level WARN }
    }
    foreach ($p in @($b.Power)) {
        if ($p.Allow -in 'Enabled', 'Disabled') { Set-NetAdapterPowerManagement -Name $p.Adapter -AllowComputerToTurnOffDevice $p.Allow -NoRestart -ErrorAction SilentlyContinue }
    }
    Set-WSStatus -Text "Rede: reiniciando as placas" -Percent 80
    foreach ($name in @($b.Adapters.Adapter + $b.Power.Adapter | Select-Object -Unique)) { if ($name) { Restart-NetAdapter -Name $name -Confirm:$false -ErrorAction SilentlyContinue } }
    Remove-Item $path -Force
    Set-WSStatus -Percent 100
    Write-WSLog "Configura$([char]0x00E7)$([char]0x00E3)o de rede original restaurada." -Level OK
}

# ---------------------------------------------------------------------------
#  Teste de velocidade da internet (servidores da Cloudflare)
# ---------------------------------------------------------------------------

function Initialize-WSSpeedType {
    if (([System.Management.Automation.PSTypeName]'WSNative.Speed').Type) { return }
    Add-Type -ReferencedAssemblies System -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Threading;
using System.Diagnostics;
namespace WSNative {
  public static class Speed {
    public static volatile string Phase = "";
    public static double Current, Ping, Jitter, Down, Up;
    public static string Error = "";
    static long bytes;
    const string Base = "https://speed.cloudflare.com/";
    static void Prepare() {
      ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
      ServicePointManager.DefaultConnectionLimit = 32;
      ServicePointManager.Expect100Continue = false;
    }
    public static void Reset() { Phase = ""; Current = 0; Ping = 0; Jitter = 0; Down = 0; Up = 0; Error = ""; }
    public static double MeasurePing(int count) {
      Prepare(); Phase = "ping";
      double[] t = new double[count]; int ok = 0;
      for (int i = 0; i <= count; i++) {
        try {
          var sw = Stopwatch.StartNew();
          var req = (HttpWebRequest)WebRequest.Create(Base + "__down?bytes=0&r=" + i);
          req.Timeout = 5000; req.KeepAlive = true;
          using (var resp = req.GetResponse()) { }
          sw.Stop();
          if (i > 0) { t[ok++] = sw.Elapsed.TotalMilliseconds; }   // a primeira abre a conexao
        } catch { }
      }
      if (ok == 0) { Error = "sem resposta do servidor"; return 0; }
      Array.Resize(ref t, ok); Array.Sort(t);
      Ping = t[ok / 2];
      double j = 0; for (int i = 1; i < ok; i++) j += Math.Abs(t[i] - t[i - 1]);
      Jitter = ok > 1 ? j / (ok - 1) : 0;
      return Ping;
    }
    static double Run(bool upload, int streams, int seconds) {
      Prepare(); bytes = 0; Current = 0;
      var stop = DateTime.UtcNow.AddSeconds(seconds);
      var threads = new Thread[streams];
      for (int s = 0; s < streams; s++) {
        threads[s] = new Thread(() => {
          var buf = new byte[65536];
          while (DateTime.UtcNow < stop) {
            try {
              if (!upload) {
                var req = (HttpWebRequest)WebRequest.Create(Base + "__down?bytes=50000000");
                req.Timeout = 15000; req.ReadWriteTimeout = 15000;
                using (var resp = req.GetResponse()) using (var st = resp.GetResponseStream()) {
                  int n;
                  while (DateTime.UtcNow < stop && (n = st.Read(buf, 0, buf.Length)) > 0) Interlocked.Add(ref bytes, n);
                }
              } else {
                var req = (HttpWebRequest)WebRequest.Create(Base + "__up");
                req.Method = "POST"; req.ContentType = "application/octet-stream";
                req.Timeout = 15000; req.ReadWriteTimeout = 15000;
                req.ContentLength = 25000000; req.AllowWriteStreamBuffering = false;
                using (var st = req.GetRequestStream()) {
                  long sent = 0;
                  while (sent < 25000000 && DateTime.UtcNow < stop) {
                    int n = (int)Math.Min(buf.Length, 25000000 - sent);
                    st.Write(buf, 0, n); sent += n; Interlocked.Add(ref bytes, n);
                  }
                  if (sent < 25000000) { req.Abort(); }
                }
                if (DateTime.UtcNow < stop) { try { using (var r = req.GetResponse()) { } } catch { } }
              }
            } catch { if (DateTime.UtcNow < stop) Thread.Sleep(200); }
          }
        });
        threads[s].IsBackground = true; threads[s].Start();
      }
      // Velocidade ao vivo (janela de 1 s) e media depois do arranque (1,5 s)
      var clock = Stopwatch.StartNew();
      long lastBytes = 0; double lastT = 0; long rampBytes = -1; double rampT = 0;
      var hist = new System.Collections.Generic.Queue<double[]>();
      while (DateTime.UtcNow < stop) {
        Thread.Sleep(200);
        double now = clock.Elapsed.TotalSeconds; long b = Interlocked.Read(ref bytes);
        hist.Enqueue(new double[] { now, b });
        while (hist.Count > 6) hist.Dequeue();
        var first = hist.Peek();
        if (now - first[0] > 0) Current = (b - first[1]) * 8 / (now - first[0]) / 1e6;
        if (rampBytes < 0 && now >= 1.5) { rampBytes = b; rampT = now; }
        lastBytes = b; lastT = now;
      }
      foreach (var t in threads) t.Join(3000);
      double result = (rampBytes >= 0 && lastT > rampT) ? (lastBytes - rampBytes) * 8 / (lastT - rampT) / 1e6 : (lastT > 0 ? lastBytes * 8 / lastT / 1e6 : 0);
      Current = result;
      return result;
    }
    public static double MeasureDownload(int streams, int seconds) { Phase = "download"; Down = Run(false, streams, seconds); return Down; }
    public static double MeasureUpload(int streams, int seconds) { Phase = "upload"; Up = Run(true, streams, seconds); return Up; }
  }
}
'@
}

function Invoke-WSCloudflareSpeedTest {
    <#
    .SYNOPSIS
        Mede ping, download e upload usando os servidores da Cloudflare (speed.cloudflare.com).
    #>
    param([int]$Seconds = 10, [int]$Streams = 8)
    Initialize-WSSpeedType
    [WSNative.Speed]::Reset()
    Write-WSLog "Teste de velocidade iniciado (servidores da Cloudflare)."
    [void][WSNative.Speed]::MeasurePing(10)
    if ([WSNative.Speed]::Error) { [WSNative.Speed]::Phase = 'fim'; throw "Sem conex$([char]0x00E3)o com o servidor de teste: $([WSNative.Speed]::Error)" }
    [void][WSNative.Speed]::MeasureDownload($Streams, $Seconds)
    [void][WSNative.Speed]::MeasureUpload($Streams, $Seconds)
    [WSNative.Speed]::Phase = 'fim'
    return [pscustomobject]@{
        Ping   = [Math]::Round([WSNative.Speed]::Ping)
        Jitter = [Math]::Round([WSNative.Speed]::Jitter, 1)
        Down   = [Math]::Round([WSNative.Speed]::Down, 1)
        Up     = [Math]::Round([WSNative.Speed]::Up, 1)
        Server = "Cloudflare (rede global, servidor mais pr$([char]0x00F3)ximo)"
        Isp    = ''
        Url    = ''
    }
}

# ---------------------------------------------------------------------------
#  Speedtest oficial da Ookla (o mesmo do speedtest.net), servidor mais proximo
# ---------------------------------------------------------------------------

function Get-WSSpeedtestCli {
    <#
    .SYNOPSIS
        Baixa (uma vez) o Speedtest CLI oficial da Ookla e confere a assinatura digital.
    #>
    $dir = Join-Path $sync.dir 'speedtest'
    $exe = Join-Path $dir 'speedtest.exe'
    if (Test-Path $exe) {
        $sig = Get-AuthenticodeSignature -FilePath $exe
        if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Ookla') { return $exe }
        $known = Join-Path $dir 'speedtest.sha256'
        if ((Test-Path $known) -and (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -eq (Get-Content $known -Raw).Trim()) { return $exe }
        Remove-Item $exe -Force -ErrorAction SilentlyContinue
    }
    New-Item -Path $dir -ItemType Directory -Force | Out-Null
    $zip = Join-Path $dir 'speedtest.zip'
    Write-WSLog "Baixando o Speedtest oficial da Ookla (1,5 MB)..."
    Save-WSDownload -Url 'https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-win64.zip' -Path $zip
    $zipHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
    Remove-Item $zip -Force -ErrorAction SilentlyContinue
    $sig = Get-AuthenticodeSignature -FilePath $exe
    $signed = ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Ookla')
    if (-not $signed -and $zipHash -notin (Get-WSSpeedtestHashes)) {
        Remove-Item $exe -Force -ErrorAction SilentlyContinue
        throw "O Speedtest baixado n$([char]0x00E3)o confere (assinatura: $($sig.Status) $($sig.SignerCertificate.Subject); SHA256 $zipHash). Download descartado."
    }
    $exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    Set-Content -Path (Join-Path $dir 'speedtest.sha256') -Value $exeHash -Encoding ASCII
    return $exe
}

function Get-WSSpeedtestHashes {
    # SHA256 do ookla-speedtest-1.2.0-win64.zip oficial (usado se o .exe vier sem assinatura digital)
    @('13E3D888B845D301A556419E31F14AB9BFF57E3F06089EF2FD3BDC9BA6841EFA')
}

function Invoke-WSSpeedtestProcess {
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Arguments, [scriptblock]$OnLine)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = "$Arguments --accept-license --accept-gdpr"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $lines = New-Object System.Collections.Generic.List[string]
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        $lines.Add($l)
        if ($OnLine) { & $OnLine $l }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Lines = [string[]]$lines; Err = $errTask.Result }
}

function Get-WSSpeedServers {
    <#
    .SYNOPSIS
        Servidores do Speedtest mais proximos (os mesmos que o speedtest.net oferece).
    #>
    $exe = Get-WSSpeedtestCli
    $r = Invoke-WSSpeedtestProcess -Exe $exe -Arguments '-L -f json'
    $j = ($r.Lines -join "`n") | ConvertFrom-Json
    return @($j.servers | ForEach-Object {
            $o = New-Object PSObject
            $o | Add-Member NoteProperty Id ([int]$_.id)
            $o | Add-Member NoteProperty Name ("{0} - {1}" -f $_.name, $_.location)
            $o
        })
}

function Invoke-WSOoklaSpeedTest {
    <#
    .SYNOPSIS
        Roda o Speedtest oficial (servidor automatico = melhor ping, ou -ServerId) e atualiza o velocimetro ao vivo.
    #>
    param([int]$ServerId = 0)
    Initialize-WSSpeedType
    [WSNative.Speed]::Reset()
    [WSNative.Speed]::Phase = 'ping'
    $exe = Get-WSSpeedtestCli
    Write-WSLog ("Teste de velocidade iniciado (Speedtest by Ookla, " + $(if ($ServerId) { "servidor $ServerId" } else { "servidor autom$([char]0x00E1)tico de menor ping" }) + ").")
    $args_ = '-f jsonl -p yes' + $(if ($ServerId) { " -s $ServerId" } else { '' })
    $script:WSOoklaResult = $null
    $r = Invoke-WSSpeedtestProcess -Exe $exe -Arguments $args_ -OnLine {
        param($l)
        try { $e = $l | ConvertFrom-Json } catch { return }
        switch ([string]$e.type) {
            'ping' { [WSNative.Speed]::Phase = 'ping'; if ($e.ping.latency) { [WSNative.Speed]::Ping = [double]$e.ping.latency } }
            'download' { [WSNative.Speed]::Phase = 'download'; [WSNative.Speed]::Current = [double]$e.download.bandwidth * 8 / 1e6 }
            'upload' { if ([WSNative.Speed]::Phase -ne 'upload') { [WSNative.Speed]::Down = [WSNative.Speed]::Current }; [WSNative.Speed]::Phase = 'upload'; [WSNative.Speed]::Current = [double]$e.upload.bandwidth * 8 / 1e6 }
            'result' { $script:WSOoklaResult = $e }
        }
    }
    [WSNative.Speed]::Phase = 'fim'
    $e = $script:WSOoklaResult
    if (-not $e) { throw ("O Speedtest n$([char]0x00E3)o terminou (c$([char]0x00F3)digo $($r.ExitCode)). " + ([string]$r.Err).Trim()) }
    return [pscustomobject]@{
        Ping   = [Math]::Round([double]$e.ping.latency)
        Jitter = [Math]::Round([double]$e.ping.jitter, 1)
        Down   = [Math]::Round([double]$e.download.bandwidth * 8 / 1e6, 1)
        Up     = [Math]::Round([double]$e.upload.bandwidth * 8 / 1e6, 1)
        Server = "{0} - {1}" -f $e.server.name, $e.server.location
        Isp    = [string]$e.isp
        Url    = [string]$e.result.url
    }
}

function Invoke-WSSpeedTest {
    <#
    .SYNOPSIS
        Teste de velocidade. Engine auto: Speedtest oficial (servidor mais proximo) e, se falhar, Cloudflare.
    #>
    param([ValidateSet('auto', 'ookla', 'cloudflare')][string]$Engine = 'auto', [int]$ServerId = 0, [int]$Seconds = 10)
    $r = $null
    if ($Engine -in 'auto', 'ookla') {
        try { $r = Invoke-WSOoklaSpeedTest -ServerId $ServerId }
        catch {
            if ($Engine -eq 'ookla') { throw }
            Write-WSLog "Speedtest indispon$([char]0x00ED)vel ($($_.Exception.Message)); usando a Cloudflare." -Level WARN
        }
    }
    if (-not $r) { $r = Invoke-WSCloudflareSpeedTest -Seconds $Seconds }
    Write-WSLog ("Velocidade: ping {0} ms (varia$([char]0x00E7)$([char]0x00E3)o {1} ms), download {2} Mbps, upload {3} Mbps. Servidor: {4}" -f $r.Ping, $r.Jitter, $r.Down, $r.Up, $r.Server) -Level OK
    return $r
}

#endregion

#region Power.ps1
# ============================================================================
#  Reiniciar / desligar e deteccao de reinicio pendente
# ============================================================================

function Get-WSPendingRenames {
    <#
    .SYNOPSIS
        Trocas de arquivo que o Windows so consegue fazer ao reiniciar (PendingFileRenameOperations),
        sem os falsos alarmes: exclusoes simples, arquivos temporarios e entradas que antivirus
        e outros programas recriam a cada inicializacao (as que ja existiam antes do ultimo reinicio).
    #>
    $raw = @()
    try { $raw = @((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop).PendingFileRenameOperations) } catch { return @() }
    $all = New-Object System.Collections.Generic.List[string]
    $real = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i + 1 -lt $raw.Count; $i += 2) {
        $src = "$($raw[$i])".Trim(); $dst = "$($raw[$i + 1])".Trim()
        if (-not $src) { continue }
        $all.Add($src)
        if (-not $dst) { continue }                                  # so apagar um arquivo: nao exige reinicio
        if ($src -match '\\(Temp|Tmp)\\|\\AppData\\Local\\Temp\\|\\SoftwareDistribution\\') { continue }
        $real.Add($src)
    }
    $bootTime = $null
    try { $bootTime = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime } catch { }
    $boot = if ($bootTime) { $bootTime.ToString('s') } else { '' }
    # Arquivo de origem que nao existe ou que ja existia antes do ultimo reinicio: entrada que sobreviveu
    # ao reinicio (o Windows ja tentou e o programa recriou), nao e pendencia de verdade
    $real = @($real | Where-Object {
            $path = $_ -replace '^\\\?\?\\', ''
            $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
            $item -and (-not $bootTime -or $item.LastWriteTime -ge $bootTime)
        })
    $prev = @()
    try {
        $file = Join-Path $sync.dir 'reinicio-pendente.json'
        $st = $null
        if (Test-Path $file) { $st = Get-Content $file -Raw | ConvertFrom-Json }
        if ($st -and $st.Boot -eq $boot) {
            $prev = @($st.Prev)
            $entries = @(@($st.Entries) + @($all) | Select-Object -Unique)
        } else {
            $prev = if ($st) { @($st.Entries) } else { @() }
            $entries = @($all)
        }
        New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
        [pscustomobject]@{ Boot = $boot; Entries = [string[]]$entries; Prev = [string[]]$prev } | ConvertTo-Json -Depth 3 | Set-Content -Path $file -Encoding UTF8
    } catch { }
    return @($real | Where-Object { $prev -notcontains $_ })
}

function Test-WSPendingReboot {
    <#
    .SYNOPSIS
        Verifica se o Windows esta aguardando um reinicio (atualizacoes, recursos,
        drivers ou arquivos que so podem ser trocados na inicializacao).
    #>
    $reasons = New-Object System.Collections.Generic.List[string]
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons.Add("Componentes do Windows") }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons.Add("Windows Update") }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending') { $reasons.Add("Pacotes do sistema") }
    if (@(Get-WSPendingRenames).Count -gt 0) { $reasons.Add("Arquivos em uso") }
    try {
        $active = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName' -ErrorAction Stop).ComputerName
        $next = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction Stop).ComputerName
        if ($active -and $next -and $active -ne $next) { $reasons.Add("Nome do computador") }
    } catch { }
    if ($sync -and $sync.RestartNeeded) { $reasons.Add("Altera$([char]0x00E7)$([char]0x00F5)es feitas pelo WINSPEED") }
    return [pscustomobject]@{ Pending = ($reasons.Count -gt 0); Reasons = @($reasons) }
}

function Restart-WSComputer {
    <#
    .SYNOPSIS
        Reinicia ou desliga o computador.
    .PARAMETER Mode
        Restart: reinicio normal. Firmware: reinicia direto na BIOS/UEFI.
        Advanced: abre as opcoes avancadas de inicializacao (modo de seguranca, reparo).
        Shutdown: desliga. Cancel: cancela um reinicio agendado.
    #>
    param(
        [ValidateSet('Restart', 'Firmware', 'Advanced', 'Shutdown', 'Cancel')][string]$Mode = 'Restart',
        [int]$Delay = 0
    )
    $arguments = switch ($Mode) {
        'Restart' { "/r /t $Delay" }
        'Firmware' { "/r /fw /t $Delay" }
        'Advanced' { "/r /o /t $Delay" }
        'Shutdown' { "/s /t $Delay" }
        'Cancel' { '/a' }
    }
    Write-WSLog "Executando: shutdown.exe $arguments"
    $p = Start-Process -FilePath "$env:SystemRoot\System32\shutdown.exe" -ArgumentList $arguments -WindowStyle Hidden -PassThru -Wait
    if ($p.ExitCode -ne 0) {
        $msg = switch ($Mode) {
            'Firmware' { "Este computador n$([char]0x00E3)o permite reiniciar direto na BIOS/UEFI pelo Windows (comum em BIOS antigas, no modo Legacy). Reinicie e pressione a tecla indicada pelo fabricante (Del, F2, F10 ou F12)." }
            'Cancel' { "N$([char]0x00E3)o havia rein$([char]0x00ED)cio agendado." }
            default { "O Windows recusou o comando (c$([char]0x00F3)digo $($p.ExitCode))." }
        }
        throw $msg
    }
}

#endregion

#region Process.ps1
# ============================================================================
#  Execucao com limite: programas externos, comandos do Windows e servicos
#  Nada aqui pode esperar para sempre: e o que deixava a aplicacao de ajustes
#  e a instalacao de apps presas.
# ============================================================================

function Get-WSProcessTable {
    # Uma consulta so, com limite: o WMI com defeito nao pode prender a tarefa
    return @(Get-CimInstance -Query 'SELECT ProcessId, ParentProcessId, Name, CreationDate, KernelModeTime, UserModeTime, ReadTransferCount, WriteTransferCount FROM Win32_Process' -OperationTimeoutSec 20 -ErrorAction SilentlyContinue)
}

function Get-WSProcessActivity {
    <#
    .SYNOPSIS
        Texto que muda enquanto os processos trabalham (processador, disco ou rede).
        Inclui os servicos que instalam em nome de outros programas (Windows Installer, Office, DISM).
    .PARAMETER Network
        Conta tambem a rede do PC inteiro (o WinGet baixa por um servico do Windows).
    .PARAMETER Only
        So os processos informados, sem os servicos.
    #>
    param($Table, [int[]]$Ids, [switch]$Network, [switch]$Only)
    $helpers = if ($Only) { @() } else { 'msiexec.exe', 'OfficeClickToRun.exe', 'TiWorker.exe', 'TrustedInstaller.exe', 'dismhost.exe' }
    $cpu = 0.0; $io = 0.0
    foreach ($p in $Table) {
        if ($Ids -notcontains [int]$p.ProcessId -and $helpers -notcontains $p.Name) { continue }
        $cpu += [double]$p.KernelModeTime + [double]$p.UserModeTime
        $io += [double]$p.ReadTransferCount + [double]$p.WriteTransferCount
    }
    # 1 s de processador, 1 MB de disco ou 5 MB de rede contam como trabalho
    return "{0}|{1}|{2}" -f [Math]::Floor($cpu / 10000000), [Math]::Floor($io / 1MB), $(if ($Network) { [Math]::Floor((Get-WSReceivedBytes) / 5MB) } else { 0 })
}

function Stop-WSProcessTree {
    param([Parameter(Mandatory)]$Process)
    foreach ($k in @(Get-WSChildProcesses -ParentId $Process.Id)) { Stop-Process -Id $k.ProcessId -Force -ErrorAction SilentlyContinue }
    Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
    [void]$Process.WaitForExit(10000)
}

function Wait-WSProcess {
    <#
    .SYNOPSIS
        Espera um programa terminar e devolve 'exited', 'stalled' (parado e encerrado) ou 'yielded'.
    .DESCRIPTION
        Espera so o programa. "Start-Process -Wait" espera tambem tudo o que ele deixou aberto
        (navegador, o app recem-instalado), e a tarefa nunca terminava.
    .PARAMETER IdleSeconds
        Tempo sem nenhum sinal de trabalho para encerrar o programa. 0 = nunca encerra.
    .PARAMETER AloneSeconds
        O mesmo, enquanto o programa nao abriu nenhum outro (ex.: WinGet sem instalador aberto).
    .PARAMETER OutputFile
        Arquivo que recebe a saida do programa: se ele cresce, o programa esta trabalhando.
    .PARAMETER Only
        Olha so o programa e o que ele abriu, sem os servicos do Windows nem a rede.
    .PARAMETER Yield
        Leitura em segundo plano: desiste quando uma tarefa do usuario comeca.
    .PARAMETER FollowUninstaller
        Muitos desinstaladores se copiam para a pasta temporaria e terminam na hora: espera a copia.
    #>
    param(
        [Parameter(Mandatory)]$Process,
        [int]$IdleSeconds = 900,
        [int]$AloneSeconds = $IdleSeconds,
        [string]$OutputFile,
        [string]$Label,
        [switch]$Yield,
        [switch]$Only,
        [switch]$FollowUninstaller
    )
    $started = Get-Date
    $lastChange = $started
    $nextCheck = $started
    $signature = ''
    $warned = $false
    $shortest = @($IdleSeconds, $AloneSeconds | Where-Object { $_ -gt 0 } | Sort-Object)[0]
    $interval = if ($shortest) { [Math]::Min(15.0, [Math]::Max(1.0, $shortest / 4)) } else { 15.0 }
    while (-not $Process.WaitForExit(1000)) {
        if ($Yield -and $sync.Busy) { Stop-WSProcessTree -Process $Process; return 'yielded' }
        $now = Get-Date
        if ($now -lt $nextCheck) { continue }
        $nextCheck = $now.AddSeconds($interval)
        $table = @(Get-WSProcessTable)
        $kids = @(Get-WSChildProcesses -ParentId $Process.Id -Table $table | Where-Object { $_.Name -ne 'conhost.exe' })
        $size = 0
        if ($OutputFile) { try { $size = (Get-Item -LiteralPath $OutputFile -ErrorAction Stop).Length } catch { } }
        $new = "{0}|{1}|{2}" -f $size, $kids.Count, (Get-WSProcessActivity -Table $table -Only:$Only -Network:(-not $Only -and $kids.Count -eq 0) -Ids (@([int]$Process.Id) + @($kids | ForEach-Object { [int]$_.ProcessId })))
        if ($new -ne $signature) { $signature = $new; $lastChange = $now; $warned = $false; continue }
        $idle = ($now - $lastChange).TotalSeconds
        # Sem a lista de processos nao da para saber se ha um instalador aberto: vale o limite maior
        $limit = if ($kids.Count -or $table.Count -eq 0) { $IdleSeconds } else { $AloneSeconds }
        if ($limit -gt 0 -and $idle -ge $limit) { Stop-WSProcessTree -Process $Process; return 'stalled' }
        if (-not $warned -and -not $Yield -and $idle -ge 180) {
            $warned = $true
            $names = @($kids | ForEach-Object Name | Select-Object -Unique) -join ', '
            Write-WSLog ("{0}: sem atividade h$([char]0x00E1) 3 minutos{1}. Veja se h$([char]0x00E1) uma janela dele esperando resposta ou clique em Cancelar." -f $(if ($Label) { $Label } else { "O programa" }), $(if ($names) { " ($names)" } else { '' })) -Level WARN
        }
    }
    if ($FollowUninstaller) {
        $quiet = 0; $signature = ''
        while ($quiet -lt 30) {
            $table = @(Get-WSProcessTable)
            $left = @($table | Where-Object { $_.CreationDate -ge $started.AddSeconds(-2) -and $_.Name -match '^(Au_|Bu_|Un_|_iu|_un|unins|uninst)' })
            if ($left.Count -eq 0) { break }
            $new = Get-WSProcessActivity -Only -Table $table -Ids @($left | ForEach-Object { [int]$_.ProcessId })
            if ($new -ne $signature) { $signature = $new; $quiet = 0 } else { $quiet += 2 }
            Start-Sleep -Seconds 2
        }
    }
    return 'exited'
}

function Invoke-WSProcess {
    <#
    .SYNOPSIS
        Abre um programa, espera ele terminar (com limite) e devolve o codigo de saida.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments,
        [string]$WorkingDirectory,
        [ValidateSet('Normal', 'Hidden')][string]$WindowStyle = 'Hidden',
        [int]$IdleSeconds = 900,
        [string]$Label,
        [switch]$Only,
        [switch]$Quiet,
        [switch]$FollowUninstaller
    )
    $start = @{ FilePath = $FilePath; PassThru = $true; WindowStyle = $WindowStyle; ErrorAction = 'Stop' }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    if ($WorkingDirectory) { $start.WorkingDirectory = $WorkingDirectory }
    $p = Start-Process @start
    # Sem guardar o Handle, o PowerShell 5.1 perde o codigo de saida
    [void]$p.Handle
    if (-not $Label) { $Label = [IO.Path]::GetFileName($FilePath) }
    $how = Wait-WSProcess -Process $p -IdleSeconds $IdleSeconds -Label $Label -Only:$Only -FollowUninstaller:$FollowUninstaller
    if ($how -eq 'stalled' -and -not $Quiet) { Write-WSLog "${Label}: ficou sem atividade e foi encerrado." -Level WARN }
    return New-Object PSObject -Property @{ ExitCode = $(if ($how -eq 'exited') { $p.ExitCode } else { $null }); Stalled = ($how -eq 'stalled') }
}

function Invoke-WSLimited {
    <#
    .SYNOPSIS
        Executa comandos do Windows que podem nunca responder (ponto de restauracao, servicos, AppX)
        com um limite de tempo. Passou do limite, da erro e a tarefa segue.
    .DESCRIPTION
        O bloco roda separado: nao enxerga as funcoes do WINSPEED nem as variaveis de quem chamou.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @(),
        [int]$TimeoutSeconds = 300,
        [string]$Label = "O comando"
    )
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $iss.ExecutionPolicy = 'Bypass'
    $ps = [PowerShell]::Create($iss)
    [void]$ps.AddScript($ScriptBlock.ToString())
    foreach ($a in $ArgumentList) { [void]$ps.AddArgument($a) }
    $handle = $ps.BeginInvoke()
    try {
        $end = (Get-Date).AddSeconds($TimeoutSeconds)
        # Em fatias curtas para o botao Cancelar funcionar
        while (-not $handle.AsyncWaitHandle.WaitOne(250)) {
            if ((Get-Date) -ge $end) { throw "$Label n$([char]0x00E3)o respondeu em $TimeoutSeconds segundos." }
        }
        try { $ps.EndInvoke($handle) }
        catch {
            $ex = $_.Exception; while ($ex.InnerException) { $ex = $ex.InnerException }
            throw $ex.Message
        }
    } finally {
        if ($handle.IsCompleted) { $ps.Dispose() } else { try { [void]$ps.BeginStop($null, $null) } catch { } }
    }
}

function Set-WSServiceState {
    <#
    .SYNOPSIS
        Inicia ou para servicos com limite de tempo. Stop-Service e Start-Service esperam para sempre
        por um servico preso em "Parando" (comum no Windows Update).
    #>
    param([Parameter(Mandatory)][string[]]$Name, [Parameter(Mandatory)][ValidateSet('Running', 'Stopped')][string]$State, [int]$TimeoutSeconds = 45)
    foreach ($n in $Name) {
        $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
        if (-not $svc -or [string]$svc.Status -eq $State) { continue }
        try {
            if ($State -eq 'Stopped') { Invoke-WSLimited -TimeoutSeconds $TimeoutSeconds -Label "O servi$([char]0x00E7)o $n" -ArgumentList $n -ScriptBlock { param($n) Stop-Service -Name $n -Force -WarningAction SilentlyContinue -ErrorAction Stop } }
            else { Invoke-WSLimited -TimeoutSeconds $TimeoutSeconds -Label "O servi$([char]0x00E7)o $n" -ArgumentList $n -ScriptBlock { param($n) Start-Service -Name $n -WarningAction SilentlyContinue -ErrorAction Stop } }
        } catch { Write-WSLog "Servi$([char]0x00E7)o ${n}: $($_.Exception.Message)" -Level WARN }
    }
}

#endregion

#region Scan.ps1
# ============================================================================
#  Escanear o PC (o que ja esta aplicado) e perfis do usuario
# ============================================================================

function Test-WSRegistryEntry {
    <#
    .SYNOPSIS
        $true se o valor do registro ja esta como o ajuste deixa.
    #>
    param($Reg)
    if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
        New-PSDrive -PSProvider Registry -Name HKU -Root HKEY_USERS | Out-Null
    }
    $current = $null
    if (Test-Path -LiteralPath $Reg.Path) {
        $p = Get-ItemProperty -LiteralPath $Reg.Path -ErrorAction SilentlyContinue
        if ($p -and $p.PSObject.Properties[$Reg.Name]) { $current = $p.($Reg.Name) }
    }
    if ([string]$Reg.Value -eq '<RemoveEntry>') { return ($null -eq $current) }
    if ($null -eq $current) { return $false }
    return ([string]$current -eq [string]$Reg.Value)
}

function Get-WSTweakState {
    <#
    .SYNOPSIS
        Estado de um ajuste no PC: aplicado, parcial, nao (nao aplicado) ou desconhecido
        (ajustes que so executam um script e nao deixam marca verificavel).
    #>
    param([Parameter(Mandatory)][string]$Key)
    $t = $sync.configs.tweaks.$Key
    if (-not $t) { return 'desconhecido' }
    $total = 0; $ok = 0
    foreach ($reg in @($t.registry)) {
        if (-not $reg -or -not $reg.Path -or -not $reg.Name) { continue }
        $total++
        try { if (Test-WSRegistryEntry -Reg $reg) { $ok++ } } catch { }
    }
    foreach ($svc in @($t.service)) {
        if (-not $svc -or -not $svc.Name) { continue }
        $s = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
        if (-not $s) { continue }
        $total++
        if ([string]$s.StartType -eq [string]$svc.StartupType) { $ok++ }
    }
    if ($total -eq 0) { return 'desconhecido' }
    if ($ok -eq $total) { return 'aplicado' }
    if ($ok -eq 0) { return 'nao' }
    return 'parcial'
}

function Get-WSAllTweakStates {
    $states = @{}
    foreach ($item in Get-WSItems $sync.configs.tweaks) {
        try { $states[$item.Key] = Get-WSTweakState -Key $item.Key } catch { $states[$item.Key] = 'desconhecido' }
    }
    return $states
}

function Get-WSFeatureStates {
    <#
    .SYNOPSIS
        $true para os recursos opcionais (features.json) que ja estao ativados.
    #>
    $enabled = @{}
    try {
        foreach ($f in (Get-WindowsOptionalFeature -Online -ErrorAction Stop)) {
            if ([string]$f.State -eq 'Enabled' -or [string]$f.State -eq '2') { $enabled[$f.FeatureName.ToLowerInvariant()] = $true }
        }
    } catch {
        $ErrorActionPreference = 'Continue'
        foreach ($line in (dism.exe /online /get-features /format:table /English 2>&1)) {
            if ([string]$line -match '^\s*(\S+)\s*\|\s*Enabled') { $enabled[$Matches[1].ToLowerInvariant()] = $true }
        }
    }
    $result = @{}
    foreach ($item in Get-WSItems $sync.configs.features) {
        $names = @($item.Value.feature | Where-Object { $_ })
        if ($names.Count -eq 0) { $result[$item.Key] = $null; continue }
        $on = @($names | Where-Object { $enabled.ContainsKey(([string]$_).ToLowerInvariant()) }).Count
        $result[$item.Key] = ($on -eq $names.Count)
    }
    return $result
}

function Invoke-WSPcScan {
    <#
    .SYNOPSIS
        Le o estado atual do PC em todas as areas do WINSPEED.
    .PARAMETER IncludeApps
        Tambem lista os programas instalados pelo WinGet (mais lento).
    #>
    param([switch]$IncludeApps)
    Set-WSStatus -Text "Escaneando ajustes" -Percent 10
    $tweaks = Get-WSAllTweakStates
    Set-WSStatus -Text "Escaneando personaliza$([char]0x00E7)$([char]0x00E3)o" -Percent 30
    $toggles = Get-WSAllToggleStates
    Set-WSStatus -Text "Escaneando apps nativos" -Percent 50
    $appx = Get-WSInstalledAppx
    Set-WSStatus -Text "Escaneando recursos do Windows" -Percent 65
    $features = Get-WSFeatureStates
    $apps = @()
    if ($IncludeApps) {
        Set-WSStatus -Text "Escaneando programas instalados" -Percent 80
        try { $apps = @(Get-WSInstalledApps) } catch { $apps = @() }
    }
    $applied = @($tweaks.Keys | Where-Object { $tweaks[$_] -eq 'aplicado' })
    $partial = @($tweaks.Keys | Where-Object { $tweaks[$_] -eq 'parcial' })
    $removed = @($appx.Keys | Where-Object { -not $appx[$_] })
    $featOn = @($features.Keys | Where-Object { $features[$_] })
    Write-WSLog ("Escaneamento: {0} ajuste(s) aplicado(s), {1} parcial(is), {2} app(s) nativo(s) removido(s), {3} recurso(s) ativo(s)" -f $applied.Count, $partial.Count, $removed.Count, $featOn.Count) -Level OK
    $r = New-Object PSObject
    $r | Add-Member NoteProperty ScanTweaks $tweaks
    $r | Add-Member NoteProperty ScanToggles $toggles
    $r | Add-Member NoteProperty ScanAppx $appx
    $r | Add-Member NoteProperty ScanFeatures $features
    $r | Add-Member NoteProperty ScanApps $apps
    $r | Add-Member NoteProperty Applied $applied
    $r | Add-Member NoteProperty Partial $partial
    $r | Add-Member NoteProperty Removed $removed
    $r | Add-Member NoteProperty FeaturesOn $featOn
    $r | Add-Member NoteProperty When ((Get-Date).ToString('dd/MM/yyyy HH:mm'))
    return $r
}

function ConvertTo-WSScanProfile {
    <#
    .SYNOPSIS
        Transforma o resultado do escaneamento em um perfil (mesmo formato do arquivo de ajustes).
    #>
    param([Parameter(Mandatory)]$Scan, [string]$Name, [string]$Theme)
    $p = [ordered]@{}
    $p.perfil = $Name
    $p.origem = 'escaneamento'
    $p.apps = @($Scan.ScanApps | Sort-Object)
    $p.tweaks = @($Scan.Applied | Where-Object { $_ -ne 'TweakRestorePoint' } | Sort-Object)
    $p.features = @($Scan.FeaturesOn | Sort-Object)
    $p.appx = @($Scan.Removed | Sort-Object)
    $tg = [ordered]@{}
    foreach ($k in ($Scan.ScanToggles.Keys | Sort-Object)) {
        $v = $Scan.ScanToggles[$k]
        if ($null -ne $v) { $tg[$k] = $v }
    }
    $p.toggles = $tg
    if ($Theme) { $p.tema = $Theme }
    $p.winspeed = $sync.version
    $p.salvoEm = (Get-Date).ToString('dd/MM/yyyy HH:mm')
    return $p
}

# ---------------------------------------------------------------- Perfis ----
function Get-WSProfileDir { Join-Path $sync.dir 'perfis' }

function Get-WSProfileFileName {
    param([string]$Name)
    $safe = ($Name -replace '[\\/:*?"<>|]', '_').Trim()
    if (-not $safe) { $safe = 'perfil' }
    return (Join-Path (Get-WSProfileDir) ($safe + '.json'))
}

function Save-WSProfile {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Data)
    New-Item -Path (Get-WSProfileDir) -ItemType Directory -Force | Out-Null
    $Data.perfil = $Name
    $file = Get-WSProfileFileName -Name $Name
    $Data | ConvertTo-Json -Depth 6 | Set-Content -Path $file -Encoding UTF8
    Write-WSLog "Perfil '$Name' salvo em $file" -Level OK
    return $file
}

function Get-WSProfiles {
    $dir = Get-WSProfileDir
    if (-not (Test-Path $dir)) { return @() }
    $list = foreach ($f in (Get-ChildItem -LiteralPath $dir -Filter *.json -File | Sort-Object LastWriteTime -Descending)) {
        $d = $null
        try { $d = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        $o = New-Object PSObject
        $o | Add-Member NoteProperty Name $(if ($d -and $d.perfil) { [string]$d.perfil } else { $f.BaseName })
        $o | Add-Member NoteProperty Path $f.FullName
        $o | Add-Member NoteProperty Origin $(if ($d -and $d.origem) { [string]$d.origem } else { 'selecao' })
        $o | Add-Member NoteProperty Saved $(if ($d -and $d.salvoEm) { [string]$d.salvoEm } else { $f.LastWriteTime.ToString('dd/MM/yyyy HH:mm') })
        $o | Add-Member NoteProperty Counts ("{0} ajustes, {1} apps nativos, {2} personaliza$([char]0x00E7)$([char]0x00F5)es, {3} programas" -f @($d.tweaks).Where({ $_ }).Count, @($d.appx).Where({ $_ }).Count, @($d.toggles.PSObject.Properties).Count, @($d.apps).Where({ $_ }).Count)
        $o
    }
    return @($list)
}

#endregion

#region Selection.ps1
# ============================================================================
#  Exportar / importar selecoes e execucao automatica (-Config -Run)
# ============================================================================

function Get-WSSelection {
    $selection = [ordered]@{ apps = @(); tweaks = @(); features = @(); appx = @(); toggles = [ordered]@{} }
    foreach ($group in 'apps', 'tweaks', 'features', 'appx') {
        $boxes = $sync.Controls[$group]
        if (-not $boxes) { continue }
        $selection[$group] = @($boxes.Keys | Where-Object { $boxes[$_].IsChecked } | Sort-Object)
    }
    if ($sync.Controls['toggles']) {
        foreach ($k in $sync.Controls['toggles'].Keys) {
            $c = $sync.Controls['toggles'][$k]
            if ($c -is [System.Windows.Controls.ComboBox]) { $selection.toggles[$k] = [string]$c.SelectedItem }
            elseif ($null -ne $c.IsChecked) { $selection.toggles[$k] = [bool]$c.IsChecked }
        }
    }
    return $selection
}

function Read-WSConfigFile {
    param([string]$Path)
    if ($Path -match '^https?://') {
        return (Invoke-RestMethod -Uri $Path -UseBasicParsing)
    }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Invoke-WSAutoRun {
    <#
    .SYNOPSIS
        Aplica um arquivo de configuracao sem abrir a interface.
        Exemplo: winspeed.ps1 -Config C:\meu-pc.json -Run
    #>
    param([string]$Path)
    $cfg = Read-WSConfigFile -Path $Path
    Write-WSLog "Execu$([char]0x00E7)$([char]0x00E3)o autom$([char]0x00E1)tica com $Path"
    if ($cfg.tweaks) { Invoke-WSTweaks -Keys $cfg.tweaks }
    if ($cfg.toggles) {
        foreach ($p in $cfg.toggles.PSObject.Properties) {
            $t = $sync.configs.toggles.($p.Name)
            if (-not $t) { continue }
            if ($t.type -eq 'combo') { Set-WSCombo -Key $p.Name -Option $p.Value }
            else { Invoke-WSTweak -Key $p.Name -Source toggles -Undo:(-not [bool]$p.Value) }
        }
    }
    if ($cfg.appx) { Remove-WSAppxList -Keys $cfg.appx }
    if ($cfg.features) { Install-WSFeatures -Keys $cfg.features }
    if ($cfg.apps) {
        $manager = if ($cfg.packageManager) { $cfg.packageManager } else { 'winget' }
        Invoke-WSApps -Keys $cfg.apps -Action install -Manager $manager | Out-Null
    }
    Write-WSLog "Execu$([char]0x00E7)$([char]0x00E3)o autom$([char]0x00E1)tica finalizada." -Level OK
}

# ---------------------------------------------------------------------------
#  Selecao do usuario salva automaticamente (minha-selecao.json)
# ---------------------------------------------------------------------------

$WSSelectionPageGroups = @{ Apps = 'apps'; Tweaks = 'tweaks'; Bloat = 'appx'; Repair = 'features' }

function Get-WSAutoSelectionPath { Join-Path $sync.dir 'minha-selecao.json' }

function Read-WSAutoSelection {
    $p = Get-WSAutoSelectionPath
    if (-not (Test-Path $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Get-WSMergedSelection {
    <#
    .SYNOPSIS
        Selecao atual das telas ja abertas; as que ainda nao foram abertas vem do arquivo salvo.
    #>
    $saved = Read-WSAutoSelection
    $sel = Get-WSSelection
    foreach ($g in 'apps', 'tweaks', 'features', 'appx') {
        if (-not $sync.Controls[$g] -and $saved -and $saved.PSObject.Properties[$g]) { $sel[$g] = @($saved.$g) }
    }
    if (-not $sync.TogglesLoaded) {
        if ($saved -and $saved.toggles) { $sel.toggles = $saved.toggles } else { $sel.Remove('toggles') }
    }
    $sel.packageManager = $sync.PackageManager
    if ($sync.Theme) { $sel.tema = $sync.Theme }
    $sel.winspeed = $sync.version
    $sel.salvoEm = (Get-Date).ToString('dd/MM/yyyy HH:mm')
    return $sel
}

function Save-WSAutoSelection {
    <#
    .SYNOPSIS
        Grava a selecao quando ela muda (chamado pelo relogio da interface).
    #>
    if (-not $sync.SelectionRestored) { return }
    $sig = (@('apps', 'tweaks', 'features', 'appx') | ForEach-Object {
            $b = $sync.Controls[$_]
            if ($b) { "$_=" + ((@($b.Keys | Where-Object { $b[$_].IsChecked } | Sort-Object)) -join ',') }
        }) -join '|'
    if ($sig -eq $sync.SelectionSignature) { return }
    $first = -not $sync.SelectionSignature
    $sync.SelectionSignature = $sig
    if ($first) { return }   # primeira leitura: nada mudou ainda
    try {
        New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
        Get-WSMergedSelection | ConvertTo-Json -Depth 5 | Set-Content -Path (Get-WSAutoSelectionPath) -Encoding UTF8
        if ($sync.UI.TweaksSavedInfo) { $sync.UI.TweaksSavedInfo.Text = "Sua sele$([char]0x00E7)$([char]0x00E3)o $([char]0x00E9) salva automaticamente (" + (Get-Date).ToString('HH:mm') + ")" }
    } catch { }
}

function Restore-WSPageSelection {
    <#
    .SYNOPSIS
        Ao abrir uma tela com caixas de selecao, marca o que o usuario tinha escolhido da ultima vez.
    #>
    param([string]$Name)
    $g = $WSSelectionPageGroups[$Name]
    if (-not $g) { return }
    $sync.SelectionRestored = $true
    $sync.SelectionSignature = $null
    $saved = Read-WSAutoSelection
    if (-not $saved -or -not $saved.PSObject.Properties[$g]) { return }
    $boxes = $sync.Controls[$g]
    if (-not $boxes) { return }
    $wanted = @($saved.$g)
    foreach ($k in $boxes.Keys) { $boxes[$k].IsChecked = ($wanted -contains $k) }
    if ($g -eq 'apps' -and (Get-Command Update-WSAppCount -ErrorAction SilentlyContinue)) { Update-WSAppCount }
    if ($g -eq 'tweaks' -and (Get-Command Update-WSTweakCount -ErrorAction SilentlyContinue)) { Update-WSTweakCount }
    Write-WSLog "Sele$([char]0x00E7)$([char]0x00E3)o anterior restaurada em ${Name}: $($wanted.Count) item(ns)."
}

function Get-WSScriptCopy {
    <#
    .SYNOPSIS
        Copia do winspeed.ps1 oficial (ultima release, SHA-256 conferido) para gravar na ISO.
    #>
    param([Parameter(Mandatory)][string]$Destination)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'WINSPEED' }
    $url = 'https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/winspeed.ps1'; $hash = $null
    try {
        $rel = Invoke-RestMethod 'https://api.github.com/repos/lucilowanderley/WINSPEED/releases/latest' -Headers $headers -TimeoutSec 30
        $a = $rel.assets | Where-Object { $_.name -eq 'winspeed.ps1' } | Select-Object -First 1
        $h = $rel.assets | Where-Object { $_.name -eq 'winspeed.ps1.sha256' } | Select-Object -First 1
        if ($a) { $url = $a.browser_download_url }
        if ($h) { $hash = (([string](Invoke-RestMethod $h.browser_download_url -Headers $headers)).Trim() -split '\s+')[0].ToUpper() }
    } catch { }
    Save-WSDownload -Url $url -Path $Destination
    if ($hash -and (Get-FileHash $Destination -Algorithm SHA256).Hash -ne $hash) {
        Remove-Item $Destination -Force
        throw "O winspeed.ps1 baixado n$([char]0x00E3)o confere com o SHA-256 oficial."
    }
}

#endregion

#region System.ps1
# ============================================================================
#  Sistema: recursos opcionais, reparos, Windows Update, energia, DNS
# ============================================================================

function Install-WSFeatures {
    param([string[]]$Keys)
    $sync.RestartNeeded = $true
    $keys = @($Keys | Where-Object { $_ })
    $i = 0
    foreach ($key in $keys) {
        $i++
        $feature = $sync.configs.features.$key
        Set-WSStatus -Text "Configurando $($feature.name) ($i de $($keys.Count))" -Percent ([int](($i - 1) / $keys.Count * 100))
        Write-WSLog "Configurando recurso: $($feature.name)"
        $failed = $false
        foreach ($name in @($feature.feature)) {
            if (-not $name) { continue }
            try {
                Enable-WindowsOptionalFeature -Online -FeatureName $name -All -NoRestart -ErrorAction Stop | Out-Null
                Write-WSLog "Recurso habilitado: $name" -Level OK
            } catch {
                $failed = $true
                Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel habilitar $name : $($_.Exception.Message)" -Level WARN
            }
        }
        if (-not $failed) {
            foreach ($s in @($feature.invokeScript)) { if ($s) { Invoke-WSScript -Script $s -Name $feature.name } }
        }
    }
    Write-WSLog "Reinicie o computador para concluir a instala$([char]0x00E7)$([char]0x00E3)o dos recursos." -Level WARN
}

function Invoke-WSSystemRepair {
    <#
    .SYNOPSIS
        Verifica o disco (chkdsk), repara a imagem do Windows (DISM) e os arquivos do sistema (SFC).
    #>
    $steps = @(
        @{ Label = 'Verificando o disco (chkdsk)'; Args = '/c chkdsk /scan /perf'; Ok = @(0, 1, 2) },
        @{ Label = 'Reparando a imagem do Windows (DISM)'; Args = '/c dism /online /cleanup-image /restorehealth'; Ok = @(0, 3010) },
        @{ Label = 'Verificando arquivos do sistema (SFC)'; Args = '/c sfc /scannow'; Ok = @(0) }
    )
    $n = 0
    foreach ($step in $steps) {
        $n++
        Set-WSStatus -Text "$($step.Label) - etapa $n de 3" -Percent ([int](($n - 1) / 3 * 100))
        Write-WSLog $step.Label
        $p = Invoke-WSProcess -FilePath cmd.exe -Arguments $step.Args -IdleSeconds 0 -Label $step.Label
        if ($step.Ok -contains $p.ExitCode) {
            Write-WSLog "$($step.Label): conclu$([char]0x00ED)do (c$([char]0x00F3)digo $($p.ExitCode))" -Level OK
        } else {
            Write-WSLog "$($step.Label): terminou com c$([char]0x00F3)digo $($p.ExitCode)" -Level WARN
        }
    }
    $sync.RestartNeeded = $true
    Write-WSLog "Reparo do sistema finalizado. Se algo foi corrigido, reinicie o computador." -Level OK
}

function Reset-WSWindowsUpdate {
    param([switch]$Aggressive)
    $sync.RestartNeeded = $true
    if ($Aggressive) { Invoke-WSSystemRepair }
    Set-WSStatus -Text "Parando servi$([char]0x00E7)os do Windows Update" -Percent 10
    Set-WSServiceState -Name 'BITS', 'wuauserv', 'appidsvc', 'cryptsvc' -State Stopped

    Set-WSStatus -Text "Limpando arquivos tempor$([char]0x00E1)rios do Windows Update" -Percent 25
    Remove-Item "$env:ALLUSERSPROFILE\Application Data\Microsoft\Network\Downloader\qmgr*.dat" -ErrorAction SilentlyContinue
    $stamp = Get-Date -Format 'yyyyMMddHHmmss'
    if ($Aggressive) {
        Rename-Item "$env:SystemRoot\SoftwareDistribution\DataStore" "DataStore.bak$stamp" -ErrorAction SilentlyContinue
        Rename-Item "$env:SystemRoot\System32\catroot2" "catroot2.bak$stamp" -ErrorAction SilentlyContinue
        $sd = 'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWLOCRRC;;;AU)(A;;CCLCSWRPWPDTLOCRRC;;;PU)'
        sc.exe sdset bits $sd | Out-Null
        sc.exe sdset wuauserv $sd | Out-Null
    }
    Rename-Item "$env:SystemRoot\SoftwareDistribution\Download" "Download.bak$stamp" -ErrorAction SilentlyContinue
    Remove-Item "$env:SystemRoot\WindowsUpdate.log" -ErrorAction SilentlyContinue

    Set-WSStatus -Text "Registrando novamente as DLLs do Windows Update" -Percent 45
    $dlls = 'atl.dll', 'urlmon.dll', 'mshtml.dll', 'shdocvw.dll', 'browseui.dll', 'jscript.dll', 'vbscript.dll', 'scrrun.dll', 'msxml.dll', 'msxml3.dll',
        'msxml6.dll', 'actxprxy.dll', 'softpub.dll', 'wintrust.dll', 'dssenh.dll', 'rsaenh.dll', 'gpkcsp.dll', 'sccbase.dll', 'slbcsp.dll', 'cryptdlg.dll',
        'oleaut32.dll', 'ole32.dll', 'shell32.dll', 'initpki.dll', 'wuapi.dll', 'wuaueng.dll', 'wuaueng1.dll', 'wucltui.dll', 'wups.dll', 'wups2.dll',
        'wuweb.dll', 'qmgr.dll', 'qmgrprxy.dll', 'wucltux.dll', 'muweb.dll', 'wuwebv.dll'
    foreach ($dll in $dlls) {
        $path = Join-Path "$env:SystemRoot\System32" $dll
        if (Test-Path $path) { [void](Invoke-WSProcess -FilePath regsvr32.exe -Arguments '/s', $path -IdleSeconds 60 -Only) }
    }

    Set-WSStatus -Text "Removendo configura$([char]0x00E7)$([char]0x00F5)es de WSUS e pol$([char]0x00ED)ticas antigas" -Percent 65
    foreach ($name in 'AccountDomainSid', 'PingID', 'SusClientId') {
        Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate' -Name $name -ErrorAction SilentlyContinue
    }
    Remove-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($name in 'BranchReadinessLevel', 'DeferFeatureUpdatesPeriodInDays', 'DeferQualityUpdatesPeriodInDays') {
        Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings' -Name $name -ErrorAction SilentlyContinue
    }

    Set-WSStatus -Text "Redefinindo o Winsock" -Percent 75
    netsh winsock reset | Out-Null
    Get-BitsTransfer -AllUsers -ErrorAction SilentlyContinue | Remove-BitsTransfer -ErrorAction SilentlyContinue

    Set-WSStatus -Text "Iniciando os servi$([char]0x00E7)os do Windows Update" -Percent 85
    Set-Service -Name BITS -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name wuauserv -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name appidsvc -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name cryptsvc -StartupType Automatic -ErrorAction SilentlyContinue
    Set-WSServiceState -Name 'BITS', 'wuauserv', 'appidsvc', 'cryptsvc' -State Running

    Set-WSStatus -Text "Procurando atualiza$([char]0x00E7)$([char]0x00F5)es" -Percent 95
    try { (New-Object -ComObject Microsoft.Update.AutoUpdate).DetectNow() } catch { }
    Start-Process -FilePath 'usoclient.exe' -ArgumentList 'StartInteractiveScan' -ErrorAction SilentlyContinue
    Write-WSLog "Windows Update redefinido. Reinicie o computador." -Level OK
}

function Set-WSUpdates {
    <#
    .SYNOPSIS
        Modo das atualizacoes: Default (padrao do Windows), Security (recomendado) ou Disable.
    #>
    param([ValidateSet('Default', 'Security', 'Disable')][string]$Mode)
    $sync.RestartNeeded = $true
    $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $au = "$wu\AU"
    $tasks = '\Microsoft\Windows\InstallService\*', '\Microsoft\Windows\UpdateOrchestrator\*', '\Microsoft\Windows\UpdateAssistant\*',
        '\Microsoft\Windows\WaaSMedic\*', '\Microsoft\Windows\WindowsUpdate\*', '\Microsoft\WindowsUpdate\*'

    if ($Mode -eq 'Disable') {
        Write-WSLog "Desativando o Windows Update..." -Level WARN
        Set-WSRegistry -Path $au -Name 'NoAutoUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path $au -Name 'AUOptions' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' -Name 'DODownloadMode' -Type DWord -Value 0
        foreach ($svc in 'BITS', 'wuauserv', 'UsoSvc') {
            Set-WSServiceState -Name $svc -State Stopped
            Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue
        }
        Remove-Item -Path "$env:windir\SoftwareDistribution\*" -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($t in $tasks) { Get-ScheduledTask -TaskPath $t -ErrorAction SilentlyContinue | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null }
        Write-WSLog "Windows Update desativado. Reinicie o computador." -Level WARN
        return
    }

    # Default e Security partem do estado padrao
    foreach ($entry in @(
            @{ Path = $au; Names = 'NoAutoUpdate', 'AUOptions', 'NoAutoRebootWithLoggedOnUsers', 'AUPowerManagement' },
            @{ Path = $wu; Names = 'ExcludeWUDriversInQualityUpdate', 'DeferFeatureUpdates', 'DeferFeatureUpdatesPeriodInDays', 'DeferQualityUpdates', 'DeferQualityUpdatesPeriodInDays', 'DisableWindowsUpdateAccess' },
            @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Names = 'BranchReadinessLevel', 'DeferFeatureUpdatesPeriodInDays', 'DeferQualityUpdatesPeriodInDays' },
            @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata'; Names = @('PreventDeviceMetadataFromNetwork') },
            @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching'; Names = 'DontPromptForWindowsUpdate', 'DontSearchWindowsUpdate', 'DriverUpdateWizardWuSearchEnabled' },
            @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config'; Names = @('DODownloadMode') })) {
        foreach ($name in $entry.Names) { Remove-ItemProperty -Path $entry.Path -Name $name -ErrorAction SilentlyContinue }
    }
    Set-Service -Name BITS -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name wuauserv -StartupType Manual -ErrorAction SilentlyContinue
    Set-Service -Name UsoSvc -StartupType Automatic -ErrorAction SilentlyContinue
    Set-WSServiceState -Name UsoSvc -State Running
    $medic = 'HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc'
    if ((Get-ItemProperty -Path $medic -Name Start -ErrorAction SilentlyContinue).Start -ne 3) {
        Set-ItemProperty -Path $medic -Name Start -Type DWord -Value 3 -ErrorAction SilentlyContinue
    }
    foreach ($t in $tasks) { Get-ScheduledTask -TaskPath $t -ErrorAction SilentlyContinue | Enable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null }

    if ($Mode -eq 'Security') {
        Write-WSLog "Aplicando configura$([char]0x00E7)$([char]0x00E3)o recomendada: seguran$([char]0x00E7)a em dia, recursos adiados."
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata' -Name 'PreventDeviceMetadataFromNetwork' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching' -Name 'DontPromptForWindowsUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching' -Name 'DontSearchWindowsUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching' -Name 'DriverUpdateWizardWuSearchEnabled' -Type DWord -Value 0
        Set-WSRegistry -Path $wu -Name 'ExcludeWUDriversInQualityUpdate' -Type DWord -Value 1
        Set-WSRegistry -Path $wu -Name 'DeferFeatureUpdates' -Type DWord -Value 1
        Set-WSRegistry -Path $wu -Name 'DeferFeatureUpdatesPeriodInDays' -Type DWord -Value 365
        Set-WSRegistry -Path $wu -Name 'DeferQualityUpdates' -Type DWord -Value 1
        Set-WSRegistry -Path $wu -Name 'DeferQualityUpdatesPeriodInDays' -Type DWord -Value 4
        Set-WSRegistry -Path $au -Name 'AUOptions' -Type DWord -Value 3
        Set-WSRegistry -Path $au -Name 'AUPowerManagement' -Type DWord -Value 0
        Write-WSLog "Pronto: drivers n$([char]0x00E3)o v$([char]0x00EA)m mais pelo Windows Update, atualiza$([char]0x00E7)$([char]0x00F5)es de recursos adiadas por 365 dias e de qualidade por 4 dias." -Level OK
    } else {
        Write-WSLog "Windows Update restaurado ao padr$([char]0x00E3)o. Reinicie o computador." -Level OK
    }
}

function Set-WSPowerPlan {
    param([ValidateSet('Ultimate', 'High', 'Balanced', 'Restore')][string]$Plan)
    switch ($Plan) {
        'Ultimate' {
            $output = powercfg /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61
            $guid = ($output | Select-String -Pattern '[A-Fa-f0-9-]{36}').Matches.Value | Select-Object -First 1
            if ($guid) {
                powercfg /changename $guid "Desempenho M$([char]0x00E1)ximo (WINSPEED)" | Out-Null
                powercfg /setactive $guid
                Write-WSLog "Plano Desempenho M$([char]0x00E1)ximo ativado." -Level OK
            } else { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel criar o plano Desempenho M$([char]0x00E1)ximo." -Level WARN }
        }
        'High' { powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c; Write-WSLog "Plano Alto desempenho ativado." -Level OK }
        'Balanced' { powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e; Write-WSLog "Plano Equilibrado ativado." -Level OK }
        'Restore' { powercfg /restoredefaultschemes; Write-WSLog "Planos de energia restaurados ao padr$([char]0x00E3)o." -Level OK }
    }
}

function Get-WSActivePowerPlan {
    $line = powercfg /getactivescheme
    if ($line -match '\((.+)\)') { return $Matches[1] }
    return ''
}

function Set-WSDNS {
    param([string]$Provider)
    $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
    if (-not $adapters) { Write-WSLog "Nenhuma placa de rede conectada." -Level WARN; return }
    foreach ($adapter in $adapters) {
        try {
            if ($Provider -eq 'DHCP') {
                Remove-WSSplitDns -Quiet
                Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ResetServerAddresses -ErrorAction Stop
                Write-WSLog "$($adapter.Name): DNS autom$([char]0x00E1)tico (DHCP)" -Level OK
                continue
            }
            $dns = $sync.configs.dns.$Provider
            $v4 = @(@($dns.Primary, $dns.Secondary) | Where-Object { $_ })
            $v6 = @(@($dns.Primary6, $dns.Secondary6) | Where-Object { $_ })
            if (Get-Command Add-DnsClientDohServerAddress -ErrorAction SilentlyContinue) {
                if ($dns.DohTemplate) {
                    foreach ($ip in ($v4 + $v6)) {
                        try {
                            if (Get-DnsClientDohServerAddress -ServerAddress $ip -ErrorAction SilentlyContinue) {
                                Set-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $dns.DohTemplate -AllowFallbackToUdp $true -AutoUpgrade $true -ErrorAction Stop | Out-Null
                            } else {
                                Add-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $dns.DohTemplate -AllowFallbackToUdp $true -AutoUpgrade $true -ErrorAction Stop | Out-Null
                            }
                        } catch { }
                    }
                }
            }
            Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses ($v4 + $v6) -ErrorAction Stop
            Write-WSLog "$($adapter.Name): DNS $($dns.name) ($($v4 -join ', '))" -Level OK
        } catch {
            Write-WSLog "$($adapter.Name): n$([char]0x00E3)o foi poss$([char]0x00ED)vel alterar o DNS: $($_.Exception.Message)" -Level WARN
        }
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

function Send-WSDnsQuery {
    <#
    .SYNOPSIS
        Envia uma consulta DNS (tipo A) direto por UDP e devolve o tempo em ms, ou $null se nao respondeu.
        Sem o cache e as novas tentativas do Windows, que distorciam a medicao.
    #>
    param([string]$Server, [string]$Name, [int]$TimeoutMs = 1500)
    $id = Get-Random -Minimum 1 -Maximum 65535
    $bytes = New-Object System.Collections.Generic.List[byte]
    $bytes.AddRange([byte[]]@([byte]($id -shr 8), [byte]($id -band 0xFF), 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
    foreach ($label in $Name.Split('.')) {
        $l = [Text.Encoding]::ASCII.GetBytes($label)
        $bytes.Add([byte]$l.Length); $bytes.AddRange($l)
    }
    $bytes.AddRange([byte[]]@(0x00, 0x00, 0x01, 0x00, 0x01))
    $packet = $bytes.ToArray()
    $udp = New-Object System.Net.Sockets.UdpClient
    try {
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $udp.Connect($Server, 53)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void]$udp.Send($packet, $packet.Length)
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $resp = $udp.Receive([ref]$remote)
            if ($resp.Length -ge 4 -and $resp[0] -eq [byte]($id -shr 8) -and $resp[1] -eq [byte]($id -band 0xFF)) {
                $sw.Stop()
                if (($resp[3] -band 0x0F) -ne 0) { return $null }   # erro do servidor
                return [Math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            }
        }
        return $null
    } catch { return $null } finally { $udp.Close() }
}

function Get-WSCurrentDns {
    <#
    .SYNOPSIS
        Servidores DNS (IPv4) que o Windows usa agora nas placas conectadas.
    #>
    try {
        $up = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object Status -eq 'Up' | ForEach-Object ifIndex)
        @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.InterfaceIndex -in $up } | ForEach-Object ServerAddresses | Where-Object { $_ } | Select-Object -Unique)
    } catch { @() }
}

function Test-WSDNSLatency {
    <#
    .SYNOPSIS
        Mede o tempo de resposta de cada DNS: 1 consulta de aquecimento e 6 medidas
        por UDP direto; usa a mediana. Inclui o DNS atual (provedor/roteador).
    #>
    $names = 'google.com', 'youtube.com', 'microsoft.com', 'wikipedia.org', 'whatsapp.net', 'globo.com'
    $targets = New-Object System.Collections.Generic.List[object]
    $known = @{}
    foreach ($item in Get-WSItems $sync.configs.dns) {
        $targets.Add([pscustomobject]@{ Key = $item.Key; Name = $item.Value.name; Server = $item.Value.Primary })
        $known[[string]$item.Value.Primary] = $item.Value.name
    }
    foreach ($ip in Get-WSCurrentDns) {
        if ($known.ContainsKey($ip)) { continue }
        $private = $ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.)'
        $label = if ($private) { "Atual: roteador / provedor ($ip)" } else { "Atual: DNS do provedor ($ip)" }
        $targets.Insert(0, [pscustomobject]@{ Key = 'DHCP'; Name = $label; Server = $ip })
    }
    $results = foreach ($t in $targets) {
        [void](Send-WSDnsQuery -Server $t.Server -Name 'example.com' -TimeoutMs 1500)   # aquecimento
        $times = @(foreach ($n in $names) { Send-WSDnsQuery -Server $t.Server -Name $n -TimeoutMs 1500 })
        $ok = @($times | Where-Object { $null -ne $_ } | Sort-Object)
        $ms = if ($ok.Count -ge 3) { [int][Math]::Round($ok[[int][Math]::Floor($ok.Count / 2)]) } else { 9999 }
        $lost = $names.Count - $ok.Count
        [pscustomobject]@{ Key = $t.Key; Name = $t.Name; Ms = $ms; Lost = $lost; Server = $t.Server }
    }
    return @($results | Sort-Object Ms)
}

function Set-WSNtpPool {
    Set-WSServiceState -Name w32time -State Running
    w32tm /config /update /manualpeerlist:"a.ntp.br,0x8 b.ntp.br,0x8 pool.ntp.org,0x8" /syncfromflags:MANUAL | Out-Null
    Set-WSServiceState -Name w32time -State Stopped
    Set-WSServiceState -Name w32time -State Running
    w32tm /resync | Out-Null
    Write-WSLog "Rel$([char]0x00F3)gio sincronizado com ntp.br e pool.ntp.org." -Level OK
}

function Reset-WSNetwork {
    netsh winsock reset | Out-Null
    netsh int ip reset | Out-Null
    ipconfig /flushdns | Out-Null
    $sync.RestartNeeded = $true
    Write-WSLog "Configura$([char]0x00E7)$([char]0x00F5)es de rede redefinidas. Reinicie o computador." -Level OK
}

function Enable-WSSSHServer {
    if ((Get-WindowsCapability -Name 'OpenSSH.Server*' -Online | Select-Object -First 1).State -ne 'Installed') {
        Write-WSLog "Instalando o servidor OpenSSH (pode demorar)..."
        Get-WindowsCapability -Name 'OpenSSH.Server*' -Online | Add-WindowsCapability -Online | Out-Null
    }
    Set-Service -Name sshd -StartupType Automatic
    Set-WSServiceState -Name sshd -State Running
    Set-Service -Name ssh-agent -StartupType Automatic -ErrorAction SilentlyContinue
    Set-WSServiceState -Name ssh-agent -State Running
    if (-not (Get-NetFirewallRule -Name 'sshd' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
    } else {
        Set-NetFirewallRule -Name 'sshd' -Enabled True
    }
    Write-WSLog "Servidor OpenSSH ativo na porta 22. Chaves de administrador: $env:ProgramData\ssh\administrators_authorized_keys" -Level OK
}

function Start-WSExternalTool {
    param([ValidateSet('OOSU', 'Autologon')][string]$Tool)
    $folder = Join-Path $sync.dir 'ferramentas'
    switch ($Tool) {
        'OOSU' {
            $file = Join-Path $folder 'OOSU10.exe'
            Save-WSFile -Uri 'https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe' -Destination $file -Label 'O&O ShutUp10++'
            Start-Process -FilePath $file
        }
        'Autologon' {
            $file = Join-Path $folder 'Autologon.exe'
            Save-WSFile -Uri 'https://live.sysinternals.com/Autologon.exe' -Destination $file -Label 'Autologon'
            Start-Process -FilePath $file -ArgumentList '/accepteula'
        }
    }
}

function Get-WSSystemInfo {
    $info = [ordered]@{}
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        $caption = $os.Caption -replace '^Microsoft\s+', ''
        if ([int]$os.BuildNumber -ge 22000) { $caption = $caption -replace 'Windows 10', 'Windows 11' }
        $info.OS = $caption
        $info.OSDetail = "Vers$([char]0x00E3)o $($cv.DisplayVersion) - build $($os.BuildNumber).$($cv.UBR)"
        $up = (Get-Date) - $os.LastBootUpTime
        $info.Uptime = if ($up.Days -gt 0) { "{0} d {1} h {2} min" -f $up.Days, $up.Hours, $up.Minutes } else { "{0} h {1} min" -f $up.Hours, $up.Minutes }
        $info.RamTotal = [double]$os.TotalVisibleMemorySize * 1KB
        $info.RamFree = [double]$os.FreePhysicalMemory * 1KB
    } catch { }
    try {
        $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
        $info.CPU = ($cpu.Name -replace '\s+', ' ').Trim()
        $info.CPUDetail = "$($cpu.NumberOfCores) n$([char]0x00FA)cleos / $($cpu.NumberOfLogicalProcessors) threads"
    } catch { }
    try {
        # Ignora adaptadores virtuais (monitor indireto "MS Idd", acesso remoto, espelhamento)
        $all = @(Get-CimInstance Win32_VideoController)
        $real = @($all | Where-Object { $_.Name -notmatch 'Basic|Remote|Virtual|Parsec|Meta|Idd|Indirect|Mirror|DisplayLink|Citrix|VNC|spacedesk|Splashtop|Duet|Sunshine|Hyper-V' })
        $gpu = $real | Sort-Object @{ Expression = { if ($_.Name -match 'NVIDIA|AMD|Radeon|Intel|Arc') { 0 } else { 1 } } }, @{ Expression = { -[double]$_.AdapterRAM } } | Select-Object -First 1
        if (-not $gpu) { $gpu = $all | Select-Object -First 1 }
        $info.GPU = $gpu.Name
        $info.GPUDetail = "Driver $($gpu.DriverVersion)"
    } catch { }
    try {
        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'"
        $info.DiskTotal = [double]$disk.Size
        $info.DiskFree = [double]$disk.FreeSpace
        $media = ''
        try {
            $number = (Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':') -ErrorAction Stop).DiskNumber
            $pd = Get-PhysicalDisk | Where-Object { $_.DeviceId -eq [string]$number } | Select-Object -First 1
            $media = [string]$pd.MediaType
            if ($pd.BusType -eq 'NVMe') { $media = 'SSD NVMe' }
        } catch { }
        $info.DiskType = $media
    } catch { }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem
        $info.Model = "$($cs.Manufacturer) $($cs.Model)".Trim()
        $info.IsLaptop = ($cs.PCSystemType -eq 2)
        $info.User = $env:USERNAME
        $info.Computer = $env:COMPUTERNAME
    } catch { }
    try { $info.PowerPlan = Get-WSActivePowerPlan } catch { }
    return [pscustomobject]$info
}

function New-WSReport {
    param([ValidateSet('Battery', 'System')][string]$Type)
    $folder = Join-Path $sync.dir 'relatorios'
    if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm'
    switch ($Type) {
        'Battery' {
            $file = Join-Path $folder "bateria_$stamp.html"
            powercfg /batteryreport /output "$file" | Out-Null
        }
        'System' {
            $file = Join-Path $folder "sistema_$stamp.txt"
            $lines = New-Object System.Collections.ArrayList
            $si = Get-WSSystemInfo
            [void]$lines.Add("Relat$([char]0x00F3)rio do sistema - WINSPEED $($sync.version) - $(Get-Date)")
            [void]$lines.Add(('=' * 60))
            foreach ($p in $si.PSObject.Properties) { [void]$lines.Add(("{0,-12}: {1}" -f $p.Name, $p.Value)) }
            [void]$lines.Add('')
            [void]$lines.Add('Programas instalados:')
            $paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
            Get-ItemProperty $paths -ErrorAction SilentlyContinue | Where-Object DisplayName | Sort-Object DisplayName -Unique |
                ForEach-Object { [void]$lines.Add(("  {0} {1}" -f $_.DisplayName, $_.DisplayVersion)) }
            [void]$lines.Add('')
            [void]$lines.Add('Drivers com problema:')
            Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -ne 0 } |
                ForEach-Object { [void]$lines.Add(("  {0} (c$([char]0x00F3)digo {1})" -f $_.Name, $_.ConfigManagerErrorCode)) }
            [IO.File]::WriteAllLines($file, $lines, [Text.Encoding]::UTF8)
        }
    }
    if (Test-Path $file) {
        Write-WSLog "Relat$([char]0x00F3)rio salvo em $file" -Level OK
        Start-Process $file
    } else {
        Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel gerar o relat$([char]0x00F3)rio (computadores sem bateria n$([char]0x00E3)o geram relat$([char]0x00F3)rio de bateria)." -Level WARN
    }
}

# ---------------------------------------------------------------------------
#  DNS publico + dominios internos do provedor (NRPT: regra por sufixo)
# ---------------------------------------------------------------------------

function Get-WSIspDnsInfo {
    <#
    .SYNOPSIS
        DNS entregues pelo provedor/roteador (DHCP) e sufixos de dominio da rede, mesmo que o DNS ja tenha sido trocado.
    #>
    $servers = New-Object System.Collections.Generic.List[string]
    $suffixes = New-Object System.Collections.Generic.List[string]
    foreach ($a in @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
        $key = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.InterfaceGuid)"
        $p = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        foreach ($ip in (([string]$p.DhcpNameServer) -split '[ ,]+')) { if ($ip -and -not $servers.Contains($ip)) { $servers.Add($ip) } }
        if ($p.DhcpDomain -and -not $suffixes.Contains([string]$p.DhcpDomain)) { $suffixes.Add([string]$p.DhcpDomain) }
        $c = Get-DnsClient -InterfaceIndex $a.ifIndex -ErrorAction SilentlyContinue
        if ($c.ConnectionSpecificSuffix -and -not $suffixes.Contains([string]$c.ConnectionSpecificSuffix)) { $suffixes.Add([string]$c.ConnectionSpecificSuffix) }
        if ($servers.Count -eq 0 -and -not $p.NameServer) {
            foreach ($ip in @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)) { if (-not $servers.Contains($ip)) { $servers.Add($ip) } }
        }
    }
    foreach ($s in @((Get-DnsClientGlobalSetting -ErrorAction SilentlyContinue).SuffixSearchList)) { if ($s -and -not $suffixes.Contains($s)) { $suffixes.Add($s) } }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty IspServers ([string[]]@($servers | Where-Object { $_ -and $_.Trim() }))
    $o | Add-Member NoteProperty Suffixes ([string[]]@($suffixes | Where-Object { $_ -notmatch '^(home|lan|local|localdomain|reddog\.microsoft\.com)$|cloudapp\.net$|internal\.cloudapp' }))
    $o | Add-Member NoteProperty Rules @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'WINSPEED' } | ForEach-Object { "$(@($_.Namespace) -join ',') -> $(@($_.NameServers) -join ',')" })
    return $o
}

function Set-WSSplitDns {
    <#
    .SYNOPSIS
        Usa um DNS publico (ex.: Cloudflare) para tudo e manda so os dominios internos informados
        para os DNS do provedor (regras NRPT). Primario/secundario nao resolve: o DNS publico
        responde "nao existe" para nomes internos e o Windows nao pergunta ao secundario.
    #>
    param([string]$Provider = 'Cloudflare', [Parameter(Mandatory)][string[]]$Suffixes, [Parameter(Mandatory)][string[]]$IspServers)
    Remove-WSSplitDns -Quiet
    Set-WSDNS -Provider $Provider
    foreach ($s in $Suffixes) {
        $ns = '.' + $s.Trim().TrimStart('.')
        if ($ns -eq '.') { continue }
        Add-DnsClientNrptRule -Namespace $ns -NameServers $IspServers -Comment 'WINSPEED' -ErrorAction Stop
        Write-WSLog "Dom$([char]0x00ED)nio interno $ns -> DNS do provedor ($($IspServers -join ', '))" -Level OK
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

function Remove-WSSplitDns {
    param([switch]$Quiet)
    $rules = @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'WINSPEED' })
    foreach ($r in $rules) { Remove-DnsClientNrptRule -Name $r.Name -Force -ErrorAction SilentlyContinue }
    if (-not $Quiet) { Write-WSLog "$($rules.Count) regra(s) de dom$([char]0x00ED)nio interno removida(s)." -Level OK }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

#endregion

#region Tweaks.ps1
# ============================================================================
#  Ajustes: registro, servicos, scripts e interruptores
# ============================================================================

function Set-WSRegistry {
    param($Name, $Path, $Type, $Value)
    try {
        if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
            New-PSDrive -PSProvider Registry -Name HKU -Root HKEY_USERS | Out-Null
        }
        if ($Value -eq '<RemoveEntry>') {
            if (-not (Test-Path $Path)) { return }
            $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
            if ($null -eq $item) { return }
            Write-WSLog "Removendo $Path\$Name"
            Remove-ItemProperty -Path $Path -Name $Name -Force -ErrorAction Stop | Out-Null
            return
        }
        if (-not (Test-Path $Path)) {
            New-Item -Path $Path -Force -ErrorAction Stop | Out-Null
        }
        Write-WSLog "Definindo $Path\$Name = $Value"
        Set-ItemProperty -Path $Path -Name $Name -Type $Type -Value $Value -Force -ErrorAction Stop | Out-Null
    } catch {
        Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel alterar $Path\$Name : $($_.Exception.Message)" -Level WARN
    }
}

function Set-WSService {
    param($Name, $StartupType)
    try {
        $service = Get-Service -Name $Name -ErrorAction Stop
        if ([string]$service.StartType -eq [string]$StartupType) { return }
        Write-WSLog "Servi$([char]0x00E7)o $Name -> $StartupType"
        if (($PSVersionTable.PSVersion.Major -lt 7) -and ($StartupType -eq 'AutomaticDelayedStart')) {
            sc.exe config $Name start= delayed-auto | Out-Null
        } else {
            $service | Set-Service -StartupType $StartupType -ErrorAction Stop
        }
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoServiceFoundForGivenName*') { return }
        Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel alterar o servi$([char]0x00E7)o $Name : $($_.Exception.Message)" -Level WARN
    }
}

function Invoke-WSScript {
    param([string]$Script, [string]$Name)
    try {
        $block = [scriptblock]::Create($Script)
        & $block
    } catch {
        Write-WSLog "Erro ao executar o script de '$Name': $($_.Exception.Message)" -Level WARN
    }
}

function Get-WSRamGB {
    <#
    .SYNOPSIS
        Memoria RAM instalada em GB (soma dos pentes; sem essa informacao, a memoria visivel).
    #>
    $bytes = (Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue | Measure-Object Capacity -Sum).Sum
    if (-not $bytes) { $bytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory }
    return [int][Math]::Round($bytes / 1GB)
}

function Test-WSNew {
    <#
    .SYNOPSIS
        $true se a opcao foi adicionada ao WINSPEED ha 30 dias ou menos (campo "novo", aaaa-MM-dd).
    #>
    param([string]$Date, [datetime]$Today = (Get-Date))
    if (-not $Date) { return $false }
    $added = [datetime]::ParseExact($Date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    return (($Today.Date - $added).TotalDays -le 30)
}

function Set-WSUiAnimation {
    <#
    .SYNOPSIS
        Liga ou desliga as animacoes do Windows (UserPreferencesMask), sem mexer nos outros efeitos visuais.
    #>
    param([Parameter(Mandatory)][bool]$Enabled)
    $path = 'HKCU:\Control Panel\Desktop'
    $mask = (Get-ItemProperty -Path $path -ErrorAction SilentlyContinue).UserPreferencesMask
    if ($mask.Count -lt 8) { $mask = 158, 30, 7, 128, 18, 0, 0, 0 }
    if ($Enabled) {
        $mask[0] = $mask[0] -bor 14     # menus, listas e rolagem
        $mask[1] = $mask[1] -bor 30     # esmaecer menus, selecao e dicas
        $mask[4] = $mask[4] -bor 2      # animacoes dentro das janelas
    } else {
        $mask[0] = $mask[0] -band 241
        $mask[1] = $mask[1] -band 225
        $mask[4] = $mask[4] -band 253
    }
    Set-ItemProperty -Path $path -Name UserPreferencesMask -Type Binary -Value ([byte[]]$mask)
}

function Set-WSDiskPower {
    <#
    .SYNOPSIS
        Desliga a economia de energia dos discos no plano atual (so na tomada). Guarda os valores
        anteriores para o -Undo.
    #>
    param([switch]$Undo)
    $ErrorActionPreference = 'Continue'   # powercfg escreve no stderr
    $store = 'HKCU:\Software\WINSPEED\DiskPower'
    if ($Undo) {
        if (-not (Test-Path $store)) { Write-WSLog "Energia dos discos: nada para desfazer."; return }
        $key = Get-Item -LiteralPath $store
        foreach ($name in @($key.GetValueNames())) {
            $scheme, $sub, $setting = $name -split '\|'
            powercfg.exe /setacvalueindex $scheme $sub $setting ($key.GetValue($name)) 2>&1 | Out-Null
        }
        Remove-Item -LiteralPath $store -Recurse -Force
    } else {
        if ("$(powercfg.exe /getactivescheme)" -notmatch '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}') {
            Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler o plano de energia atual." -Level WARN
            return
        }
        $scheme = $Matches[0]
        if (-not (Test-Path $store)) { New-Item -Path $store -Force | Out-Null }
        $disk = '0012ee47-9041-4b5d-9b77-535fba8b1442'
        $settings = @(
            @($disk, '6738e2c4-e8a5-4a42-b16a-e040e769756e'),   # desligar o disco apos (0 = nunca)
            @($disk, '0b2d69d7-a2a1-449c-9680-f91c70521c60'),   # energia da conexao SATA/AHCI (0 = ativa)
            @('501a4d13-42af-4429-9fd1-a8218c268e20', 'ee12f906-d277-404b-b6da-e5fa1a576df5')   # PCI Express (0 = desligado)
        )
        foreach ($s in $settings) {
            # /qh tambem mostra opcoes ocultas; os dois ultimos numeros sao tomada e bateria
            $values = @([regex]::Matches((powercfg.exe /qh $scheme $s[0] $s[1] 2>&1 | Out-String), ':\s*0x([0-9a-fA-F]{8})\s') | ForEach-Object { $_.Groups[1].Value })
            if ($values.Count -lt 2) { Write-WSLog "Energia dos discos: op$([char]0x00E7)$([char]0x00E3)o $($s[1]) n$([char]0x00E3)o existe neste PC."; continue }
            $name = "$scheme|$($s[0])|$($s[1])"
            if ($null -eq (Get-Item -LiteralPath $store).GetValue($name)) {
                New-ItemProperty -LiteralPath $store -Name $name -Value ([Convert]::ToInt64($values[-2], 16)) -PropertyType QWord -Force | Out-Null
            }
            powercfg.exe /setacvalueindex $scheme $s[0] $s[1] 0 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { Write-WSLog "O Windows recusou a op$([char]0x00E7)$([char]0x00E3)o de energia $($s[1])." -Level WARN }
        }
    }
    powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
}

function Invoke-WSTweak {
    <#
    .SYNOPSIS
        Aplica ou desfaz um ajuste (tweaks.json) ou interruptor (toggles.json).
    #>
    param(
        [Parameter(Mandatory)][string]$Key,
        [switch]$Undo,
        [ValidateSet('tweaks', 'toggles')][string]$Source = 'tweaks'
    )
    $tweak = $sync.configs.$Source.$Key
    if (-not $tweak) { Write-WSLog "Ajuste desconhecido: $Key" -Level WARN; return }
    if (-not $Undo -and $tweak.minRamGB -and (Get-WSRamGB) -lt [int]$tweak.minRamGB) {
        Write-WSLog "Pulado: $($tweak.name) (este PC tem menos de $($tweak.minRamGB) GB de RAM)" -Level WARN
        if ($null -ne $sync.SkippedTweaks) { [void]$sync.SkippedTweaks.Add([string]$tweak.name) }
        return
    }
    $action = if ($Undo) { 'Desfazendo' } else { 'Aplicando' }
    Write-WSLog "$action : $($tweak.name)"

    foreach ($svc in @($tweak.service)) {
        if (-not $svc) { continue }
        $target = if ($Undo) { $svc.OriginalType } else { $svc.StartupType }
        $expected = if ($Undo) { $svc.StartupType } else { $svc.OriginalType }
        # So altera servicos que ainda estao no valor esperado (respeita mudancas do usuario)
        $current = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
        if ($null -eq $current) { continue }
        if ([string]$current.StartType -ne [string]$expected -and [string]$current.StartType -ne [string]$target) { continue }
        Set-WSService -Name $svc.Name -StartupType $target
    }
    foreach ($reg in @($tweak.registry)) {
        if (-not $reg -or $reg.Values) { continue }
        $value = if ($Undo) { $reg.OriginalValue } else { $reg.Value }
        Set-WSRegistry -Name $reg.Name -Path $reg.Path -Type $reg.Type -Value $value
    }
    $scripts = if ($Undo) { $tweak.undoScript } else { $tweak.invokeScript }
    foreach ($s in @($scripts)) {
        if ($s) { Invoke-WSScript -Script $s -Name $tweak.name }
    }
    if (-not $Undo -and $tweak.appx) {
        foreach ($pkg in $tweak.appx) { Remove-WSAppx -Name $pkg }
        Remove-WSProvisionedAppx -PackageList $tweak.appx
    }
}

function Invoke-WSTweaks {
    <#
    .SYNOPSIS
        Aplica (ou desfaz) uma lista de ajustes mostrando o progresso.
    #>
    param([string[]]$Keys, [switch]$Undo)
    $keys = @($Keys | Where-Object { $_ })
    if ($keys | Where-Object { $_ -ne 'TweakRestorePoint' }) { $sync.RestartNeeded = $true }
    # O ponto de restauracao sempre vem primeiro
    if (-not $Undo -and $keys -contains 'TweakRestorePoint') {
        $keys = @('TweakRestorePoint') + @($keys | Where-Object { $_ -ne 'TweakRestorePoint' })
    }
    $sync.SkippedTweaks = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($key in $keys) {
        $i++
        $name = $sync.configs.tweaks.$key.name
        $verb = if ($Undo) { 'Desfazendo' } else { 'Aplicando' }
        Set-WSStatus -Text "$verb ajustes ($i de $($keys.Count)): $name" -Percent ([int](($i - 1) / [Math]::Max(1, $keys.Count) * 100))
        if ($Undo -and $key -eq 'TweakRestorePoint') { continue }
        Invoke-WSTweak -Key $key -Undo:$Undo
    }
    Set-WSStatus -Percent 100
}

function Get-WSToggleState {
    <#
    .SYNOPSIS
        Retorna $true se o interruptor estiver ligado de acordo com o registro.
    #>
    param([string]$Key)
    $toggle = $sync.configs.toggles.$Key
    if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
        New-PSDrive -PSProvider Registry -Name HKU -Root HKEY_USERS | Out-Null
    }
    foreach ($reg in @($toggle.registry)) {
        $state = $null
        if (Test-Path $reg.Path) {
            $state = (Get-ItemProperty -Path $reg.Path -ErrorAction SilentlyContinue).($reg.Name)
        }
        if ($null -eq $state) {
            switch ([string]$reg.DefaultState) {
                'true' { $state = $reg.Value }
                'false' { $state = $reg.OriginalValue }
            }
        }
        if ([string]$state -ne [string]$reg.Value) { return $false }
    }
    return $true
}

function Get-WSAllToggleStates {
    $states = @{}
    foreach ($item in Get-WSItems $sync.configs.toggles) {
        try {
            if ($item.Value.type -eq 'combo') {
                $states[$item.Key] = Get-WSComboState -Key $item.Key
            } else {
                $states[$item.Key] = Get-WSToggleState -Key $item.Key
            }
        } catch { $states[$item.Key] = $null }
    }
    return $states
}

function Get-WSComboState {
    param([string]$Key)
    $combo = $sync.configs.toggles.$Key
    foreach ($option in $combo.items) {
        $match = $true
        foreach ($reg in @($combo.registry)) {
            $expected = $reg.Values.$option
            $current = $null
            if (Test-Path $reg.Path) { $current = (Get-ItemProperty -Path $reg.Path -ErrorAction SilentlyContinue).($reg.Name) }
            if ($expected -eq '<RemoveEntry>') {
                if ($null -ne $current -and [string]$current -ne [string]$reg.DefaultValue) { $match = $false }
            } elseif ([string]$current -ne [string]$expected) { $match = $false }
        }
        if ($match) { return $option }
    }
    return $combo.items[0]
}

function Set-WSCombo {
    param([string]$Key, [string]$Option)
    $combo = $sync.configs.toggles.$Key
    Write-WSLog "$($combo.name): $Option"
    foreach ($reg in @($combo.registry)) {
        Set-WSRegistry -Name $reg.Name -Path $reg.Path -Type $reg.Type -Value $reg.Values.$Option
    }
}

function New-WSRestorePoint {
    param([string]$Description = 'WINSPEED')
    try {
        Write-WSLog "Criando ponto de restaura$([char]0x00E7)$([char]0x00E3)o..."
        $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        Set-ItemProperty -Path $key -Name 'SystemRestorePointCreationFrequency' -Type DWord -Value 0 -Force
        # A copia de sombra pode nunca responder (disco com defeito, servico VSS preso)
        Invoke-WSLimited -TimeoutSeconds 300 -Label "O ponto de restaura$([char]0x00E7)$([char]0x00E3)o" -ArgumentList $Description, "$env:SystemDrive\" -ScriptBlock {
            param($Description, $Drive)
            $ProgressPreference = 'SilentlyContinue'
            Enable-ComputerRestore -Drive $Drive -ErrorAction SilentlyContinue
            Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        } | Out-Null
        Write-WSLog "Ponto de restaura$([char]0x00E7)$([char]0x00E3)o criado." -Level OK
        return $true
    } catch {
        Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel criar o ponto de restaura$([char]0x00E7)$([char]0x00E3)o: $($_.Exception.Message)" -Level WARN
        return $false
    }
}

function Set-WSClassicContextMenu {
    param([switch]$Undo)
    $clsidPath = 'HKCU:\Software\Classes\CLSID'
    $legacyPath = "$clsidPath\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}"
    $workaroundPath = "$clsidPath\{51668040-5e31-4023-bbe3-149163bd80f1}"
    $markerName = 'WINSPEEDClassicContextMenu'
    if ($Undo) {
        Remove-Item -LiteralPath $legacyPath -Recurse -Force -ErrorAction SilentlyContinue
        $key = Get-Item -LiteralPath $workaroundPath -ErrorAction SilentlyContinue
        if ($key -and $key.GetValue($markerName) -eq 1) {
            Remove-Item -LiteralPath $workaroundPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    } else {
        New-Item -Path $legacyPath -Name InprocServer32 -Value '' -Force | Out-Null
        if (-not (Test-Path -LiteralPath $workaroundPath)) {
            New-Item -Path $workaroundPath -Force | Out-Null
            New-ItemProperty -LiteralPath $workaroundPath -Name $markerName -Value 1 -PropertyType DWord -Force | Out-Null
            New-Item -Path "$workaroundPath\InprocServer32" -Value '' -Force | Out-Null
        }
    }
    Invoke-WSExplorerUpdate -action restart
}

function Set-WSStoreSearch {
    <#
    .SYNOPSIS
        Bloqueia (ou libera) os catalogos de pesquisa da Microsoft Store usados pelo menu Iniciar.
        As permissoes originais sao salvas para que o ajuste possa ser desfeito.
    #>
    param([switch]$Undo)
    $storeData = "$env:LocalAppData\Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalState"
    if (-not (Test-Path -LiteralPath $storeData)) { return }
    $statePath = 'HKCU:\Software\WINSPEED\StoreSearch'
    $section = [System.Security.AccessControl.AccessControlSections]::Access
    $everyone = New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')

    if ($Undo) {
        if (-not (Test-Path $statePath)) { return }
        $stateKey = Get-Item -LiteralPath $statePath
        foreach ($name in @($stateKey.GetValueNames())) {
            $path = if ($name -eq '.') { $storeData } else { Join-Path $storeData $name }
            if (Test-Path -LiteralPath $path) {
                try {
                    $acl = Get-Acl -LiteralPath $path
                    $acl.SetSecurityDescriptorSddlForm($stateKey.GetValue($name), $section)
                    Set-Acl -LiteralPath $path -AclObject $acl
                } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel restaurar permiss$([char]0x00F5)es de $path" -Level WARN }
            }
            Remove-ItemProperty -LiteralPath $statePath -Name $name -ErrorAction SilentlyContinue
        }
        return
    }

    if (-not (Test-Path $statePath)) { New-Item -Path $statePath -Force | Out-Null }
    $targets = @('.') + @(Get-ChildItem -LiteralPath $storeData -File -Force -ErrorAction SilentlyContinue | Where-Object Name -like 'store*.db' | ForEach-Object Name)
    foreach ($name in $targets) {
        $path = if ($name -eq '.') { $storeData } else { Join-Path $storeData $name }
        try {
            $acl = Get-Acl -LiteralPath $path
            $original = $acl.GetSecurityDescriptorSddlForm($section)
            $existing = (Get-ItemProperty -LiteralPath $statePath -Name $name -ErrorAction SilentlyContinue).$name
            if (-not $existing) {
                New-ItemProperty -LiteralPath $statePath -Name $name -Value $original -PropertyType String -Force | Out-Null
            }
            $rights = if ($name -eq '.') { [System.Security.AccessControl.FileSystemRights]::WriteData } else { [System.Security.AccessControl.FileSystemRights]::FullControl }
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($everyone, $rights, 'Deny')))
            Set-Acl -LiteralPath $path -AclObject $acl
        } catch {
            Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel bloquear $path : $($_.Exception.Message)" -Level WARN
        }
    }
}

#endregion

#region Users.ps1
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
    if ($Name.Length -gt 20) { return "O nome pode ter no m$([char]0x00E1)ximo 20 caracteres." }
    if ($Name -match '["/\\\[\]:;|=,+*?<>@%]') { return "O nome n$([char]0x00E3)o pode ter estes s$([char]0x00ED)mbolos: `" / \ [ ] : ; | = , + * ? < > @ %" }
    if ($Name.Trim('. ') -eq '') { return "Nome inv$([char]0x00E1)lido." }
    if (Get-LocalUser -Name $Name -ErrorAction SilentlyContinue) { return "J$([char]0x00E1) existe um usu$([char]0x00E1)rio chamado '$Name'." }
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
        Write-WSLog "Usu$([char]0x00E1)rio '$Name' renomeado para '$NewName'." -Level OK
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
        throw "A senha n$([char]0x00E3)o atende $([char]0x00E0)s regras do Windows neste PC (tamanho m$([char]0x00ED)nimo, complexidade ou partes do nome do usu$([char]0x00E1)rio). Use uma senha mais longa, com letras, n$([char]0x00FA)meros e s$([char]0x00ED)mbolos, sem o nome do usu$([char]0x00E1)rio."
    }
    if (-not $Password) { Set-LocalUser -Name $Name -PasswordNeverExpires $true -ErrorAction SilentlyContinue }
    $group = if ($Admin) { 'S-1-5-32-544' } else { 'S-1-5-32-545' }
    Add-LocalGroupMember -SID $group -Member $Name -ErrorAction Stop
    Write-WSLog ("Usu$([char]0x00E1)rio '{0}' criado ({1}{2})." -f $Name, $(if ($Admin) { "administrador" } else { "padr$([char]0x00E3)o" }), $(if ($Password) { '' } else { ", sem senha" })) -Level OK
    return $true
}

function Set-WSLocalUserAdmin {
    param([Parameter(Mandatory)][string]$Name, [bool]$Admin)
    if ($Admin) { Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $Name -ErrorAction Stop; Write-WSLog "'$Name' agora $([char]0x00E9) administrador." -Level OK }
    else {
        $others = @(Get-WSLocalUsers | Where-Object { $_.Admin -and $_.Enabled -and $_.Name -ne $Name })
        if (-not $others.Count) { throw "'$Name' $([char]0x00E9) o $([char]0x00FA)nico administrador ativo. Crie outro administrador antes." }
        Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $Name -ErrorAction Stop
        Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $Name -ErrorAction SilentlyContinue
        Write-WSLog "'$Name' agora $([char]0x00E9) usu$([char]0x00E1)rio padr$([char]0x00E3)o." -Level OK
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
    if (-not $u) { throw "Usu$([char]0x00E1)rio '$Name' n$([char]0x00E3)o encontrado." }
    if ($u.Current) { throw "N$([char]0x00E3)o d$([char]0x00E1) para remover a conta que est$([char]0x00E1) em uso agora." }
    if ($u.Admin -and -not @($all | Where-Object { $_.Admin -and $_.Enabled -and $_.Name -ne $Name }).Count) { throw "'$Name' $([char]0x00E9) o $([char]0x00FA)nico administrador ativo." }
    Remove-LocalUser -Name $Name -ErrorAction Stop
    Write-WSLog "Usu$([char]0x00E1)rio '$Name' removido." -Level OK
    if ($DeleteProfile) {
        $prof = Get-CimInstance Win32_UserProfile -Filter "SID='$($u.Sid)'" -ErrorAction SilentlyContinue
        if ($prof -and -not $prof.Loaded) {
            $prof | Remove-CimInstance -ErrorAction Stop
            Write-WSLog "Pasta do usu$([char]0x00E1)rio apagada: $($prof.LocalPath)" -Level OK
        } elseif ($prof) { Write-WSLog "A pasta $($prof.LocalPath) est$([char]0x00E1) em uso; reinicie e apague depois." -Level WARN }
    }
    return $true
}

# ----------------------------------------------------- Atalho do WINSPEED ----
function Get-WSDesktopShortcutPath {
    return (Join-Path ([Environment]::GetFolderPath('Desktop')) 'WINSPEED.lnk')
}

function Save-WSAppIcon {
    <#
    .SYNOPSIS
        Desenha o logo do WINSPEED (quadrado azul/roxo com raio) e salva como .ico em %LOCALAPPDATA%\WINSPEED.
        ICO com imagens PNG dentro (16 a 256 px), aceito pelo Windows Vista em diante.
    #>
    $path = Join-Path $sync.dir 'winspeed-v2.ico'
    if (Test-Path $path) { return $path }
    Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase
    $pngs = New-Object System.Collections.ArrayList
    foreach ($size in 256, 48, 32, 16) {
        $dv = New-Object System.Windows.Media.DrawingVisual
        $dc = $dv.RenderOpen()
        $grad = New-Object System.Windows.Media.LinearGradientBrush(([System.Windows.Media.Color]::FromRgb(0x3B, 0x82, 0xF6)), ([System.Windows.Media.Color]::FromRgb(0x8B, 0x5C, 0xF6)), (New-Object System.Windows.Point(0, 0)), (New-Object System.Windows.Point(1, 1)))
        $r = $size * 0.22
        $dc.DrawRoundedRectangle($grad, $null, (New-Object System.Windows.Rect(0, 0, $size, $size)), $r, $r)
        $font = New-Object System.Windows.Media.FontFamily('Segoe Fluent Icons, Segoe MDL2 Assets')
        $tf = New-Object System.Windows.Media.Typeface($font, [System.Windows.FontStyles]::Normal, [System.Windows.FontWeights]::Normal, [System.Windows.FontStretches]::Normal)
        $ft = New-Object System.Windows.Media.FormattedText([string][char]0xE945, [Globalization.CultureInfo]::InvariantCulture, [System.Windows.FlowDirection]::LeftToRight, $tf, ($size * 0.6), [System.Windows.Media.Brushes]::White)
        $dc.DrawText($ft, (New-Object System.Windows.Point((($size - $ft.Width) / 2), (($size - $ft.Height) / 2))))
        $dc.Close()
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($size, $size, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($dv)
        if ($size -ge 256) {
            # 256 px: PNG dentro do ICO (padrao do Windows)
            $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
            $ms = New-Object IO.MemoryStream
            $enc.Save($ms)
            [void]$pngs.Add(@{ Size = $size; Data = $ms.ToArray() })
        } else {
            # Tamanhos pequenos: bitmap 32 bits classico (BGRA de baixo para cima + mascara AND)
            $stride = $size * 4
            $px = New-Object byte[] ($stride * $size)
            $bmp.CopyPixels($px, $stride, 0)
            $ms = New-Object IO.MemoryStream
            $w = New-Object IO.BinaryWriter($ms)
            $w.Write([uint32]40); $w.Write([int32]$size); $w.Write([int32]($size * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
            $w.Write([uint32]0); $w.Write([uint32]0); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
            for ($y = $size - 1; $y -ge 0; $y--) {
                for ($x = 0; $x -lt $size; $x++) {
                    $i = $y * $stride + $x * 4
                    $a = $px[$i + 3]
                    if ($a -gt 0 -and $a -lt 255) { for ($c = 0; $c -lt 3; $c++) { $px[$i + $c] = [byte][Math]::Min(255, [int]($px[$i + $c] * 255 / $a)) } }
                    $w.Write($px, $i, 4)
                }
            }
            $maskRow = [int]([Math]::Ceiling($size / 32.0) * 4)
            $w.Write((New-Object byte[] ($maskRow * $size)))
            $w.Flush()
            [void]$pngs.Add(@{ Size = $size; Data = $ms.ToArray() })
        }
    }
    $out = New-Object IO.MemoryStream
    $bw = New-Object IO.BinaryWriter($out)
    $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$pngs.Count)
    $offset = 6 + 16 * $pngs.Count
    foreach ($p in $pngs) {
        $d = if ($p.Size -ge 256) { 0 } else { $p.Size }
        $bw.Write([byte]$d); $bw.Write([byte]$d); $bw.Write([byte]0); $bw.Write([byte]0)
        $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]$p.Data.Length); $bw.Write([uint32]$offset)
        $offset += $p.Data.Length
    }
    foreach ($p in $pngs) { $bw.Write([byte[]]$p.Data) }
    $bw.Flush()
    New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null
    [IO.File]::WriteAllBytes($path, $out.ToArray())
    return $path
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
    $icon = $null
    try { $icon = Save-WSAppIcon } catch { Write-WSLog "$([char]0x00CD)cone do WINSPEED: $($_.Exception.Message)" -Level WARN }
    $s.IconLocation = if ($icon) { "$icon,0" } else { "$ps,0" }
    $s.Save()
    # Marca "Executar como administrador" (byte 0x15, bit 0x20 do .lnk)
    $bytes = [IO.File]::ReadAllBytes($lnk)
    $bytes[0x15] = $bytes[0x15] -bor 0x20
    [IO.File]::WriteAllBytes($lnk, $bytes)
    Write-WSLog "Atalho criado na $([char]0x00C1)rea de Trabalho: $lnk" -Level OK
    return $lnk
}

#endregion

#region WindowsUpgrade.ps1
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
    if ($t0 -lt 0 -or $t1 -lt 0) { throw "P$([char]0x00E1)gina da Microsoft mudou de formato" }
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
                $txt = switch ($r) { 'TPM' { "TPM 2.0 ausente ou desativado" } 'CpuFms' { "Processador fora da lista do Windows 11" } 'CpuModel' { "Processador fora da lista do Windows 11" } 'UefiSecureBoot' { "Inicializa$([char]0x00E7)$([char]0x00E3)o segura (Secure Boot) ou UEFI desligados" } 'Memory' { "Menos de 4 GB de RAM" } 'SystemDriveSize' { "Disco do sistema menor que 64 GB" } 'SSE42' { "Processador sem SSE4.2" } 'PopCnt' { "Processador sem POPCNT" } default { $r } }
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
    if ([string]$cv.EditionID -match 'LTSC|EnterpriseS|IoT') { $r.State = 'ltsc'; $r.Summary = "Edi$([char]0x00E7)$([char]0x00E3)o LTSC: s$([char]0x00F3) recebe atualiza$([char]0x00E7)$([char]0x00F5)es de seguran$([char]0x00E7)a, sem vers$([char]0x00F5)es novas."; return $r }
    try { $rel = @(Get-WSWindowsReleases -Product $r.Product) } catch { $r.Error = $_.Exception.Message; $r.State = 'error'; $r.Summary = "N$([char]0x00E3)o foi poss$([char]0x00ED)vel consultar a Microsoft agora."; return $r }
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
    if ($r.NewVersion -and $r.Ready) { $r.State = 'feature'; $r.Summary = "Nova vers$([char]0x00E3)o dispon$([char]0x00ED)vel: $($r.NewVersion)" + $(if ($r.NewVersionBuild) { " (build $($r.NewVersionBuild))" }) }
    elseif ($r.NewVersion) { $r.State = 'incompatible'; $r.Summary = "$($r.NewVersion) dispon$([char]0x00ED)vel, mas este PC n$([char]0x00E3)o atende: " + ($r.Issues -join '; ') }
    elseif ($r.NewRevision) { $r.State = 'cumulative'; $r.Summary = "Atualiza$([char]0x00E7)$([char]0x00E3)o dispon$([char]0x00ED)vel: build $($r.NewRevision)" }
    else { $r.State = 'current'; $r.Summary = "Atualizado: $([char]0x00FA)ltima build da $($r.Version) ($($r.Latest))" }
    if ($r.State -eq 'incompatible' -and $r.NewRevision) { $r.Summary += ". Atualiza$([char]0x00E7)$([char]0x00E3)o mensal dispon$([char]0x00ED)vel: build $($r.NewRevision)" }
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
    Set-WSStatus -Text "Procurando atualiza$([char]0x00E7)$([char]0x00F5)es do Windows" -Percent -1
    Write-WSLog "Procurando atualiza$([char]0x00E7)$([char]0x00F5)es do Windows..."
    $res = $searcher.Search("IsInstalled=0 and Type='Software' and IsHidden=0")
    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $res.Updates) {
        if ($u.BrowseOnly) { continue }
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        [void]$coll.Add($u); Write-WSLog "  $($u.Title)"
    }
    if ($coll.Count -eq 0) { Write-WSLog "Nenhuma atualiza$([char]0x00E7)$([char]0x00E3)o pendente no Windows Update." -Level OK; return [pscustomobject]@{ Installed = 0; Total = 0; Reboot = $false; Titles = @() } }
    Set-WSStatus -Text "Baixando $($coll.Count) atualiza$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es)" -Percent -1
    $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
    Set-WSStatus -Text "Instalando $($coll.Count) atualiza$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es)" -Percent -1
    $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
    $out = $inst.Install()
    $ok = 0; $titles = @()
    for ($i = 0; $i -lt $coll.Count; $i++) { if ($out.GetUpdateResult($i).ResultCode -in 2, 3) { $ok++; $titles += $coll.Item($i).Title } }
    if ($out.RebootRequired) { $sync.RestartNeeded = $true }
    Write-WSLog "$ok de $($coll.Count) atualiza$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es) instaladas." -Level OK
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
        Set-WSStatus -Text "Procurando a vers$([char]0x00E3)o $Version no Windows Update" -Percent -1
        Write-WSLog "Procurando a vers$([char]0x00E3)o $Version no Windows Update (caminho oficial, mais r$([char]0x00E1)pido)..."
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
        if ($coll.Count -eq 0) { Write-WSLog "O Windows Update ainda n$([char]0x00E3)o oferece a $Version para este PC." -Level WARN; return $result }
        $result.Found = $true
        Set-WSStatus -Text "Baixando a vers$([char]0x00E3)o $Version" -Percent -1
        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
        Set-WSStatus -Text "Instalando a vers$([char]0x00E3)o $Version" -Percent -1
        $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
        $out = $inst.Install()
        $result.Installed = ($out.ResultCode -in 2, 3)
        $result.Reboot = [bool]$out.RebootRequired
        if ($result.Reboot) { $sync.RestartNeeded = $true }
        if ($result.Installed) { Write-WSLog "Vers$([char]0x00E3)o $Version instalada pelo Windows Update. Reinicie para concluir." -Level OK }
        else { Write-WSLog "O Windows Update n$([char]0x00E3)o conseguiu instalar (c$([char]0x00F3)digo $($out.ResultCode))." -Level WARN }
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
    Write-WSLog "Instalando o app Verifica$([char]0x00E7)$([char]0x00E3)o de Integridade do PC (exigido pelo Assistente)..."
    Save-WSDownload -Url 'https://aka.ms/GetPCHealthCheckApp' -Path $msi
    $sig = Get-AuthenticodeSignature -FilePath $msi
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Remove-Item $msi -Force -ErrorAction SilentlyContinue
        throw "A assinatura do instalador da Verifica$([char]0x00E7)$([char]0x00E3)o de Integridade do PC n$([char]0x00E3)o confere."
    }
    $p = Invoke-WSProcess -FilePath msiexec.exe -Arguments @('/i', "`"$msi`"", '/qn', '/norestart') -Label "O instalador da Verifica$([char]0x00E7)$([char]0x00E3)o de Integridade"
    Remove-Item $msi -Force -ErrorAction SilentlyContinue
    if ($p.ExitCode -notin 0, 3010, 1638) { throw "A instala$([char]0x00E7)$([char]0x00E3)o da Verifica$([char]0x00E7)$([char]0x00E3)o de Integridade do PC falhou (c$([char]0x00F3)digo $($p.ExitCode))." }
    if (-not (Test-WSPcHealthCheck)) { Write-WSLog "O instalador terminou (c$([char]0x00F3)digo $($p.ExitCode)), mas o app n$([char]0x00E3)o aparece como instalado." -Level WARN }
    Write-WSLog "Verifica$([char]0x00E7)$([char]0x00E3)o de Integridade do PC instalada." -Level OK
    return $exe
}

function Start-WSWindowsUpgradeAssistant {
    <#
    .SYNOPSIS
        Baixa o Assistente de Instalacao do Windows 11 (oficial da Microsoft) e abre.
        Instala antes a Verificacao de Integridade do PC, que o Assistente exige.
    #>
    $ErrorActionPreference = 'Continue'
    [void](Install-WSPcHealthCheck)
    $file = Join-Path $sync.dir 'Windows11InstallationAssistant.exe'
    Write-WSLog "Baixando o Assistente de Instala$([char]0x00E7)$([char]0x00E3)o do Windows 11 (Microsoft)..."
    Save-WSDownload -Url 'https://go.microsoft.com/fwlink/?linkid=2171764' -Path $file
    $sig = Get-AuthenticodeSignature -FilePath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Remove-Item $file -Force -ErrorAction SilentlyContinue
        throw "A assinatura digital do assistente n$([char]0x00E3)o confere. Download descartado."
    }
    Get-Process Windows11InstallationAssistant -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath $file
    Write-WSLog "Assistente aberto. Siga as telas dele: a instala$([char]0x00E7)$([char]0x00E3)o mant$([char]0x00E9)m arquivos e programas e reinicia o PC algumas vezes." -Level OK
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
    } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler o hist$([char]0x00F3)rico de atualiza$([char]0x00E7)$([char]0x00F5)es da Microsoft: $($_.Exception.Message)" -Level WARN }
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
    Write-WSLog "Procurando atualiza$([char]0x00E7)$([char]0x00F5)es do Windows..."
    $list = @()
    foreach ($q in "IsInstalled=0 and Type='Software' and IsHidden=0", "IsInstalled=0 and Type='Software' and IsHidden=1") {
        $res = $searcher.Search($q)
        foreach ($u in $res.Updates) {
            $kb = if ($u.KBArticleIDs.Count) { 'KB' + $u.KBArticleIDs.Item(0) } else { '' }
            $cats = @(foreach ($c in $u.Categories) { [string]$c.Name }) -join ', '
            $title = [string]$u.Title
            $kind = if ($kbTypes[$kb] -eq 'OOB' -or $title -match 'out-of-band|fora de banda|OOB') { 'OOB' }
            elseif ($kbTypes[$kb] -eq 'Preview' -or $title -match "Preview|Visualiza|Pr$([char]0x00E9)via") { 'Preview' }
            elseif ($cats -match "Security|Seguran$([char]0x00E7)a|Critical|Cr$([char]0x00ED)tica" -or $title -match 'Cumulative|Cumulativa') { 'Security' }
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
    Write-WSLog ("Atualiza$([char]0x00E7)$([char]0x00F5)es encontradas: {0} pendente(s), {1} oculta(s)." -f @($list | Where-Object { -not $_.Hidden }).Count, @($list | Where-Object Hidden).Count) -Level OK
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
    Set-WSStatus -Text "Localizando as atualiza$([char]0x00E7)$([char]0x00F5)es escolhidas" -Percent -1
    $res = $searcher.Search("IsInstalled=0 and Type='Software'")
    $chosen = @(foreach ($u in $res.Updates) { if ($Ids -contains [string]$u.Identity.UpdateID) { $u } })
    if ($chosen.Count -eq 0) { Write-WSLog "Nenhuma das atualiza$([char]0x00E7)$([char]0x00F5)es escolhidas est$([char]0x00E1) mais dispon$([char]0x00ED)vel." -Level WARN; return [pscustomobject]@{ Installed = 0; Total = 0; Reboot = $false; Failed = @() } }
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
        if ($code -in 2, 3) { $ok++; Write-WSLog "Instalada: $($u.Title)" -Level OK } else { $failed += [string]$u.Title; Write-WSLog "Falhou (c$([char]0x00F3)digo $code): $($u.Title)" -Level WARN }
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
            catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel alterar $($u.Title): $($_.Exception.Message)" -Level WARN }
        }
    }
    return $n
}

#endregion

#region Controls.ps1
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

#endregion

#region Defender.ps1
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
    $header = New-WSSectionHeader -Title "Exclus$([char]0x00F5)es do Windows Defender" -Subtitle "Veja, adicione e remova o que o antiv$([char]0x00ED)rus do Windows deixa de verificar. O WINSPEED n$([char]0x00E3)o cria nenhuma exclus$([char]0x00E3)o sozinho." -Icon 0xEA18
    if (Test-WSNew '2026-12-26') { [void]$header.Children[0].Children.Add((New-WSBadge -Text "NOVO")) }
    [void]$Body.Children.Add($header)
    $card = New-WSCard
    $st = New-WSStack
    [void]$st.Children.Add((New-WSText -Text "O que estiver nesta lista n$([char]0x00E3)o $([char]0x00E9) verificado pelo Defender. Adicione s$([char]0x00F3) o que voc$([char]0x00EA) conhece e confia." -Size 12 -Brush WarningBrush -Wrap -Margin '0,0,0,10'))
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Ver exclus$([char]0x00F5)es" -Icon 0xE72C -Kind Primary -OnClick { Update-WSDefenderList }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar pasta" -Icon 0xE8B7 -OnClick {
                $v = Select-WSFolder -Description "Pasta que o Defender n$([char]0x00E3)o deve verificar"
                if ($v) { Start-WSAddExclusion -Kind Path -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar arquivo" -Icon 0xE8A5 -OnClick {
                $v = Select-WSOpenFile -Title "Arquivo que o Defender n$([char]0x00E3)o deve verificar"
                if ($v) { Start-WSAddExclusion -Kind Path -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar programa" -Icon 0xE7AC -ToolTip "Os arquivos que o programa abrir deixam de ser verificados. O pr$([char]0x00F3)prio programa continua sendo." -OnClick {
                $v = Select-WSOpenFile -Title "Programa cujos arquivos abertos n$([char]0x00E3)o devem ser verificados" -Filter "Programas (*.exe)|*.exe"
                if ($v) { Start-WSAddExclusion -Kind Process -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Adicionar tipo de arquivo" -Icon 0xE7C3 -OnClick {
                $v = Read-WSText -Title "Adicionar tipo de arquivo" -Message "Digite a extens$([char]0x00E3)o que o Defender n$([char]0x00E3)o deve verificar, como vhdx. Vale para todos os arquivos desse tipo, em qualquer pasta." -Action "Continuar"
                if ($v) { Start-WSAddExclusion -Kind Extension -Value $v }
            }))
    [void]$row.Children.Add((New-WSButton -Text "Abrir Seguran$([char]0x00E7)a do Windows" -Icon 0xE8A7 -OnClick { Start-Process 'windowsdefender:' }))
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
    [void]$list.Children.Add((New-WSText -Text "Lendo as exclus$([char]0x00F5)es..." -Size 12 -Brush SubTextBrush))
    $sync.DefenderError = $null
    Start-WSJob -Name "Exclus$([char]0x00F5)es do Defender" -Background -ScriptBlock {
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
        $why = if ($State) { $State.Message } else { "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler as exclus$([char]0x00F5)es. $($sync.DefenderError)" }
        if ($State -and $State.OtherAV) { $why = "Quem protege este PC $([char]0x00E9) o $($State.OtherAV), e o Windows Defender est$([char]0x00E1) desligado. As exclus$([char]0x00F5)es precisam ser feitas no $($State.OtherAV)." }
        [void]$list.Children.Add((New-WSText -Text $why -Size 12.5 -Brush WarningBrush -Wrap))
        return
    }
    if ($State.OtherAV) {
        [void]$list.Children.Add((New-WSText -Text "Quem protege este PC $([char]0x00E9) o $($State.OtherAV). As exclus$([char]0x00F5)es abaixo valem s$([char]0x00F3) para o Windows Defender; para o $($State.OtherAV), use as configura$([char]0x00E7)$([char]0x00F5)es dele." -Size 12.5 -Brush WarningBrush -Wrap -Margin '0,0,0,8'))
    } elseif (-not $State.Active) {
        [void]$list.Children.Add((New-WSText -Text "A prote$([char]0x00E7)$([char]0x00E3)o em tempo real do Defender est$([char]0x00E1) desligada neste PC." -Size 12.5 -Brush WarningBrush -Wrap -Margin '0,0,0,8'))
    }
    $items = @($State.Items)
    if (-not $items.Count) {
        [void]$list.Children.Add((New-WSText -Text "Nenhuma exclus$([char]0x00E3)o: o Defender verifica tudo." -Size 12.5 -Brush SuccessBrush -Wrap))
        return
    }
    $risky = @($items | Where-Object { $_.Risk }).Count
    if ($risky) {
        [void]$list.Children.Add((New-WSText -Text "$(if ($risky -eq 1) { "1 exclus$([char]0x00E3)o arriscada" } else { "$risky exclus$([char]0x00F5)es arriscadas" }). V$([char]0x00ED)rus tamb$([char]0x00E9)m criam exclus$([char]0x00F5)es para n$([char]0x00E3)o serem encontrados: se voc$([char]0x00EA) n$([char]0x00E3)o reconhece alguma, remova." -Size 12.5 -Brush DangerBrush -Wrap -Margin '0,0,0,8'))
    }
    foreach ($kind in 'Path', 'Process', 'Extension') {
        $group = @($items | Where-Object { $_.Kind -eq $kind })
        if (-not $group.Count) { continue }
        [void]$list.Children.Add((New-WSText -Text "$($WSExclusionLabels[$kind].Title) ($($group.Count))" -Size 13 -Weight SemiBold -Margin '0,8,0,6'))
        foreach ($item in $group) {
            $detail = @()
            if ($item.Risk) { $detail += "Arriscada: $($item.Risk)." }
            if ($item.Missing) { $detail += "N$([char]0x00E3)o existe mais neste PC." }
            if ($item.Policy) { $detail += "Definida por uma pol$([char]0x00ED)tica deste computador; n$([char]0x00E3)o d$([char]0x00E1) para remover por aqui." }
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
    } catch { Show-WSMessage -Message $_.Exception.Message -Title "Exclus$([char]0x00F5)es do Defender" -Icon Warning | Out-Null; return }
    $v = Format-WSExclusion -Kind $Kind -Value $Value
    $problem = Test-WSExclusionValue -Kind $Kind -Value $v
    if ($problem) { Show-WSMessage -Message $problem -Title "Exclus$([char]0x00F5)es do Defender" -Icon Warning | Out-Null; return }
    $what = switch ($Kind) { 'Path' { $v } 'Process' { "os arquivos abertos por $v" } default { "todos os arquivos .$v" } }
    $risk = Get-WSExclusionRisk -Kind $Kind -Value $v
    if ($risk) {
        $ok = Confirm-WSTyped -Title "Exclus$([char]0x00E3)o arriscada" -Message "O Defender deixaria de verificar $what.`n`nIsso $([char]0x00E9) arriscado: $risk. Se der, escolha algo mais espec$([char]0x00ED)fico." -Expected 'EXCLUIR' -Action "Adicionar mesmo assim"
    } else {
        $ok = Confirm-WSAction -Message "O Defender vai deixar de verificar $what.`n`nContinue s$([char]0x00F3) se voc$([char]0x00EA) confia nisso. Adicionar?" -Title "Exclus$([char]0x00F5)es do Defender"
    }
    if ($ok) { Start-WSExclusionJob -Action Add -Kind $Kind -Value $v }
}

function Start-WSRemoveExclusion {
    param($Item)
    if (-not (Confirm-WSAction -Message "Remover a exclus$([char]0x00E3)o de $($Item.Value)?`n`nO arquivo ou pasta n$([char]0x00E3)o $([char]0x00E9) apagado: o Defender s$([char]0x00F3) volta a verificar." -Title "Exclus$([char]0x00F5)es do Defender")) { return }
    Start-WSExclusionJob -Action Remove -Kind $Item.Kind -Value $Item.Value
}

function Start-WSExclusionJob {
    param([ValidateSet('Add', 'Remove')][string]$Action, [string]$Kind, [string]$Value)
    $sync.DefenderError = $null
    $name = if ($Action -eq 'Add') { "Adicionando exclus$([char]0x00E3)o do Defender" } else { "Removendo exclus$([char]0x00E3)o do Defender" }
    Start-WSJob -Name $name -Arguments @{ Acao = $Action; Tipo = $Kind; Valor = $Value } -ScriptBlock {
        param($Acao, $Tipo, $Valor)
        try {
            . ([scriptblock]::Create((Get-WSModuleText -Name defender)))
            if ($Acao -eq 'Add') { Add-WSDefenderExclusion -Kind $Tipo -Value $Valor } else { Remove-WSDefenderExclusion -Kind $Tipo -Value $Valor }
        } catch { $sync.DefenderError = $_.Exception.Message; throw }
    } -OnComplete {
        $err = $sync.DefenderError
        Update-WSDefenderList
        if ($err) { Show-WSMessage -Message "N$([char]0x00E3)o deu certo: $err" -Title "Exclus$([char]0x00F5)es do Defender" -Icon Warning | Out-Null }
    } | Out-Null
}

#endregion

#region PagesMain.ps1
# ============================================================================
#  Paginas: Inicio, Apps, Ajustes, Personalizar
# ============================================================================

# ---------------------------------------------------------------- Inicio ----
function New-WSStatCard {
    param([string]$Key, [int]$Icon, [string]$Label, [switch]$WithBar)
    $card = New-WSCard -Padding '16' -Margin '0,0,12,12'
    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)
    $iconBox = New-Object System.Windows.Controls.Border
    $iconBox.Width = 40; $iconBox.Height = 40; $iconBox.CornerRadius = 10; $iconBox.VerticalAlignment = 'Top'
    $iconBox.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'AccentSoftBrush')
    $ico = New-WSIcon -Code $Icon -Size 18 -Brush AccentBrush
    $ico.HorizontalAlignment = 'Center'
    $iconBox.Child = $ico
    [void]$grid.Children.Add($iconBox)
    $stack = New-WSStack -Margin '14,0,0,0'
    [void]$stack.Children.Add((New-WSText -Text $Label -Size 11.5 -Brush SubTextBrush))
    $value = New-WSText -Text "Carregando..." -Size 14.5 -Weight SemiBold -Wrap -Margin '0,2,0,0'
    $detail = New-WSText -Text "" -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'
    [void]$stack.Children.Add($value)
    [void]$stack.Children.Add($detail)
    $sync.Home["$Key.Value"] = $value
    $sync.Home["$Key.Detail"] = $detail
    $sync.Home["$Key.Stack"] = $stack
    if ($WithBar) {
        $bar = New-Object System.Windows.Controls.ProgressBar
        $bar.Margin = '0,8,0,0'; $bar.Height = 6; $bar.Maximum = 100
        [void]$stack.Children.Add($bar)
        $sync.Home["$Key.Bar"] = $bar
    }
    [System.Windows.Controls.Grid]::SetColumn($stack, 1)
    [void]$grid.Children.Add($stack)
    $card.Child = $grid
    return $card
}

function Build-WSHomePage {
    param($Page)
    $sync.Home = @{}
    $body = $Page.Body

    # Destaque com a otimizacao rapida
    $hero = New-Object System.Windows.Controls.Border
    $hero.CornerRadius = 16
    $hero.Padding = '30,26'
    $hero.Margin = '0,0,0,16'
    $hero.Background = $sync.Form.FindResource('LogoBrush')
    $hgrid = New-Object System.Windows.Controls.Grid
    $hc0 = New-Object System.Windows.Controls.ColumnDefinition; $hc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $hc1 = New-Object System.Windows.Controls.ColumnDefinition; $hc1.Width = [System.Windows.GridLength]::Auto
    [void]$hgrid.ColumnDefinitions.Add($hc0); [void]$hgrid.ColumnDefinitions.Add($hc1)
    $left = New-WSStack
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = "Deixe seu Windows mais r$([char]0x00E1)pido, limpo e privado"
    $t1.FontSize = 23; $t1.FontWeight = 'Bold'; $t1.Foreground = 'White'; $t1.TextWrapping = 'Wrap'
    $t1.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Display, Segoe UI')
    [void]$left.Children.Add($t1)
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = "A otimiza$([char]0x00E7)$([char]0x00E3)o r$([char]0x00E1)pida cria um ponto de restaura$([char]0x00E7)$([char]0x00E3)o, desativa a telemetria e os apps patrocinados, coloca servi$([char]0x00E7)os desnecess$([char]0x00E1)rios em modo manual e apaga arquivos tempor$([char]0x00E1)rios. Tudo pode ser desfeito."
    $t2.FontSize = 13; $t2.Foreground = 'White'; $t2.Opacity = 0.9; $t2.TextWrapping = 'Wrap'; $t2.MaxWidth = 640; $t2.Margin = '0,8,0,18'; $t2.HorizontalAlignment = 'Left'
    [void]$left.Children.Add($t2)
    $buttons = New-WSStack -Orientation Horizontal
    $quick = New-WSButton -Text "Otimiza$([char]0x00E7)$([char]0x00E3)o r$([char]0x00E1)pida" -Icon 0xE945 -OnClick { Invoke-WSQuickOptimize }
    $quick.Background = 'White'; $quick.Foreground = '#1E3A8A'; $quick.BorderBrush = 'White'; $quick.Padding = '20,10'
    $choose = New-WSButton -Text "Escolher ajustes" -Icon 0xE762 -OnClick { $sync.UI.NavTweaks.IsChecked = $true }
    $choose.Background = '#26FFFFFF'; $choose.Foreground = 'White'; $choose.BorderBrush = '#55FFFFFF'; $choose.Padding = '20,10'
    [void]$buttons.Children.Add($quick)
    [void]$buttons.Children.Add($choose)
    [void]$left.Children.Add($buttons)
    [void]$hgrid.Children.Add($left)
    $big = New-Object System.Windows.Controls.TextBlock
    $big.Text = [string][char]0xE945
    $big.FontFamily = $sync.Form.FindResource('IconFont')
    $big.FontSize = 110; $big.Foreground = 'White'; $big.Opacity = 0.22; $big.VerticalAlignment = 'Center'; $big.Margin = '20,0,10,0'
    [System.Windows.Controls.Grid]::SetColumn($big, 1)
    [void]$hgrid.Children.Add($big)
    $hero.Child = $hgrid
    [void]$body.Children.Add($hero)

    # Check-up de saude
    [void]$body.Children.Add((New-WSHealthSection))

    # Informacoes do sistema
    [void]$body.Children.Add((New-WSSectionHeader -Title "Seu computador" -Icon 0xE7F4))
    $grid = New-WSUniformGrid -Columns 3 -MinItemWidth 235
    [void]$grid.Children.Add((New-WSStatCard -Key OS -Icon 0xE7F8 -Label "Sistema operacional"))
    [void]$grid.Children.Add((New-WSStatCard -Key CPU -Icon 0xE950 -Label "Processador"))
    [void]$grid.Children.Add((New-WSStatCard -Key GPU -Icon 0xE7F4 -Label "Placa de v$([char]0x00ED)deo"))
    [void]$grid.Children.Add((New-WSStatCard -Key RAM -Icon 0xE964 -Label "Mem$([char]0x00F3)ria RAM" -WithBar))
    [void]$grid.Children.Add((New-WSStatCard -Key Disk -Icon 0xEDA2 -Label "Disco do sistema" -WithBar))
    [void]$grid.Children.Add((New-WSStatCard -Key PC -Icon 0xE977 -Label "Computador"))
    [void]$body.Children.Add($grid)

    # Acoes rapidas
    [void]$body.Children.Add((New-WSSectionHeader -Title "A$([char]0x00E7)$([char]0x00F5)es r$([char]0x00E1)pidas" -Icon 0xE945))
    $wrap = New-WSWrap
    [void]$wrap.Children.Add((New-WSActionTile -Title "Limpeza r$([char]0x00E1)pida" -Description "Apaga tempor$([char]0x00E1)rios, lixeira e cache do Windows Update" -Icon 0xEA99 -Width 300 -OnClick {
                $keys = @(Get-WSCleanupTargets | Where-Object Default | ForEach-Object Key)
                Start-WSJob -Name "Limpeza r$([char]0x00E1)pida" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSCleanup -Keys $Keys } -OnComplete {
                    $freed = @($args[0])[-1]
                    Show-WSMessage -Message ("Limpeza conclu$([char]0x00ED)da! {0} liberados." -f (Format-WSSize $freed)) -Title "Limpeza r$([char]0x00E1)pida" | Out-Null
                    Update-WSHomeInfoAsync
                } | Out-Null
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Atualizar todos os apps" -Description "Atualiza os programas instalados usando o WinGet" -Icon 0xE895 -Width 300 -OnClick {
                Start-WSJob -Name "Atualizando todos os aplicativos" -Arguments @{ Manager = $sync.PackageManager } -ScriptBlock { param($Manager) Update-WSAllApps -Manager $Manager } | Out-Null
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Criar ponto de restaura$([char]0x00E7)$([char]0x00E3)o" -Description "Uma c$([char]0x00F3)pia de seguran$([char]0x00E7)a das configura$([char]0x00E7)$([char]0x00F5)es do sistema" -Icon 0xE777 -Width 300 -OnClick {
                Start-WSJob -Name "Criando ponto de restaura$([char]0x00E7)$([char]0x00E3)o" -ScriptBlock { New-WSRestorePoint -Description 'WINSPEED - manual' } | Out-Null
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Reparar o sistema" -Description "Verifica disco e arquivos do Windows (chkdsk, DISM, SFC)" -Icon 0xE90F -Width 300 -OnClick {
                if (Confirm-WSAction -Message "O reparo pode levar de 10 a 30 minutos. Deseja come$([char]0x00E7)ar agora?" -Title "Reparar o sistema") {
                    Start-WSJob -Name "Reparando o sistema" -ScriptBlock { Invoke-WSSystemRepair } | Out-Null
                }
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Instalar apps essenciais" -Description "Navegador, compactador, player de v$([char]0x00ED)deo e mais" -Icon 0xE896 -Width 300 -OnClick {
                $sync.UI.NavApps.IsChecked = $true
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Relat$([char]0x00F3)rio do sistema" -Description "Hardware, programas instalados e drivers com problema" -Icon 0xE9F9 -Width 300 -OnClick {
                Start-WSJob -Name "Gerando relat$([char]0x00F3)rio do sistema" -ScriptBlock { New-WSReport -Type System } | Out-Null
            }))
    [void]$body.Children.Add($wrap)
    Update-WSHomeInfoAsync
    Update-WSWindowsUpgradeAsync
    Update-WSHealthAsync
}

# ------------------------------------------------------ Check-up de saude ----
function New-WSHealthSection {
    $outer = New-WSStack
    $head = New-Object System.Windows.Controls.Grid
    $hc0 = New-Object System.Windows.Controls.ColumnDefinition; $hc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $hc1 = New-Object System.Windows.Controls.ColumnDefinition; $hc1.Width = [System.Windows.GridLength]::Auto
    [void]$head.ColumnDefinitions.Add($hc0); [void]$head.ColumnDefinitions.Add($hc1)
    $sync.Health = @{}
    $sync.Health.Header = New-WSSectionHeader -Title "Check-up de sa$([char]0x00FA)de" -Subtitle "Verificando..." -Icon 0xE95E
    [void]$head.Children.Add($sync.Health.Header)
    $hb = New-WSStack -Orientation Horizontal -Margin '0,14,0,0'
    $hb.VerticalAlignment = 'Top'
    $sync.Health.FixAll = New-WSButton -Text "Resolver tudo" -Icon 0xE90F -Kind Primary -OnClick { Invoke-WSHealthFixAll }
    $sync.Health.FixAll.Visibility = 'Collapsed'
    [void]$hb.Children.Add($sync.Health.FixAll)
    [void]$hb.Children.Add((New-WSButton -Text "Verificar de novo" -Icon 0xE72C -Margin '0,0,0,8' -OnClick { Update-WSHealthAsync }))
    [System.Windows.Controls.Grid]::SetColumn($hb, 1)
    [void]$head.Children.Add($hb)
    [void]$outer.Children.Add($head)

    $layout = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$layout.ColumnDefinitions.Add($c0); [void]$layout.ColumnDefinitions.Add($c1)

    # Anel com a nota
    $ringCard = New-WSCard -Padding '22,18' -Margin '0,0,12,12'
    $ringCard.VerticalAlignment = 'Top'
    $ringStack = New-WSStack
    $ring = New-Object System.Windows.Controls.Grid
    $ring.Width = 150; $ring.Height = 150
    $track = New-Object System.Windows.Shapes.Ellipse
    $track.StrokeThickness = 12
    $track.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'BorderBrush')
    [void]$ring.Children.Add($track)
    $arc = New-Object System.Windows.Shapes.Ellipse
    $arc.StrokeThickness = 12
    $arc.StrokeDashCap = 'Round'
    $arc.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
    $arc.RenderTransform = New-Object System.Windows.Media.RotateTransform(-90)
    $arc.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'SuccessBrush')
    $arc.StrokeDashArray = New-Object System.Windows.Media.DoubleCollection
    [void]$arc.StrokeDashArray.Add(0); [void]$arc.StrokeDashArray.Add(1000)
    [void]$ring.Children.Add($arc)
    $center = New-WSStack
    $center.VerticalAlignment = 'Center'; $center.HorizontalAlignment = 'Center'
    $score = New-WSText -Text "--" -Size 38 -Weight Bold
    $score.HorizontalAlignment = 'Center'
    $label = New-WSText -Text "nota" -Size 11.5 -Brush SubTextBrush
    $label.HorizontalAlignment = 'Center'
    [void]$center.Children.Add($score); [void]$center.Children.Add($label)
    [void]$ring.Children.Add($center)
    [void]$ringStack.Children.Add($ring)
    $status = New-WSText -Text "Verificando..." -Size 15 -Weight SemiBold -Margin '0,12,0,0'
    $status.HorizontalAlignment = 'Center'
    [void]$ringStack.Children.Add($status)
    $ringCard.Child = $ringStack
    [void]$layout.Children.Add($ringCard)

    $list = New-WSUniformGrid -Columns 2 -MinItemWidth 300
    [System.Windows.Controls.Grid]::SetColumn($list, 1)
    [void]$layout.Children.Add($list)
    [void]$outer.Children.Add($layout)

    $sync.Health.Arc = $arc
    $sync.Health.Score = $score
    $sync.Health.Status = $status
    $sync.Health.List = $list
    return $outer
}

function Set-WSHealthRing {
    param([int]$Value)
    $arc = $sync.Health.Arc
    $len = [Math]::PI * (150 - 12) / 12   # circunferencia em unidades da espessura
    $dash = New-Object System.Windows.Media.DoubleCollection
    [void]$dash.Add([Math]::Max(0.01, $len * $Value / 100)); [void]$dash.Add(1000)
    $arc.StrokeDashArray = $dash
    $sync.Health.Score.Text = [string]$Value
}

function Update-WSHealthAsync {
    if (-not $sync.Health) { return }
    $sync.Health.Header.Children[1].Text = "Verificando..."
    Start-WSJob -Background -Name "Check-up de sa$([char]0x00FA)de" -ScriptBlock { Get-WSHealthCheck } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Score'] })[-1]
        if (-not $r) { return }
        $h = $sync.Health
        $h.Header.Children[1].Text = "$($r.Checks.Count) verifica$([char]0x00E7)$([char]0x00F5)es, $($r.Warnings) ponto(s) de aten$([char]0x00E7)$([char]0x00E3)o  -  feito $([char]0x00E0)s $($r.Time)"
        $brush = if ($r.Score -ge 80) { 'SuccessBrush' } elseif ($r.Score -ge 55) { 'WarningBrush' } else { 'DangerBrush' }
        $h.Arc.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, $brush)
        $h.Status.Text = if ($r.Score -ge 80) { "Sa$([char]0x00FA)de boa" } elseif ($r.Score -ge 55) { "Precisa de aten$([char]0x00E7)$([char]0x00E3)o" } else { "Precisa de cuidados" }
        $h.Status.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $brush)

        # Anima a nota de 0 ate o valor
        $h.Target = [int]$r.Score
        $h.Current = 0
        if ($h.Timer) { $h.Timer.Stop() }
        $h.Timer = New-Object System.Windows.Threading.DispatcherTimer
        $h.Timer.Interval = [TimeSpan]::FromMilliseconds(16)
        $h.Timer.Add_Tick({
                $hh = $sync.Health
                $hh.Current = [Math]::Min($hh.Target, $hh.Current + [Math]::Max(1, [int](($hh.Target - $hh.Current) / 8)))
                Set-WSHealthRing -Value $hh.Current
                if ($hh.Current -ge $hh.Target) { $hh.Timer.Stop() }
            })
        $h.Timer.Start()

        $sync.Health.Last = $r
        $autos = @($r.Checks | Where-Object { $_.State -ne 'ok' -and $_.Auto })
        $h.FixAll.Visibility = if ($autos.Count) { 'Visible' } else { 'Collapsed' }
        if ($autos.Count) { Set-WSButtonText -Button $h.FixAll -Text "Resolver tudo ($($autos.Count))" }
        $h.List.Children.Clear()
        foreach ($c in ($r.Checks | Sort-Object @{ Expression = { switch ($_.State) { 'bad' { 0 } 'warn' { 1 } default { 2 } } } })) {
            $dotBrush = switch ($c.State) { 'bad' { 'DangerBrush' } 'warn' { 'WarningBrush' } default { 'SuccessBrush' } }
            $card = New-WSCard -Padding '14,12' -Margin '0,0,10,10'
            $g = New-Object System.Windows.Controls.Grid
            foreach ($w in 'Auto', '*', 'Auto') {
                $cd = New-Object System.Windows.Controls.ColumnDefinition
                $cd.Width = if ($w -eq '*') { New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::Auto }
                [void]$g.ColumnDefinitions.Add($cd)
            }
            $ico = New-WSIcon -Code $c.Icon -Size 17 -Brush $dotBrush -Margin '0,2,12,0'
            $ico.VerticalAlignment = 'Top'
            [void]$g.Children.Add($ico)
            $t = New-WSStack
            [void]$t.Children.Add((New-WSText -Text $c.Title -Size 11.5 -Brush SubTextBrush))
            [void]$t.Children.Add((New-WSText -Text $c.Value -Size 14 -Weight SemiBold -Wrap -Margin '0,1,0,0'))
            [void]$t.Children.Add((New-WSText -Text $c.Detail -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'))
            [System.Windows.Controls.Grid]::SetColumn($t, 1)
            [void]$g.Children.Add($t)
            if ($c.State -ne 'ok' -and $c.Fix) {
                $b = New-WSButton -Text $c.FixText -Tag $c.Fix -Margin '0,8,0,0' -OnClick { Invoke-WSHealthFix -Fix ([string]$this.Tag) }
                $b.Padding = '10,5'; $b.FontWeight = 'Normal'; $b.HorizontalAlignment = 'Left'
                [void]$t.Children.Add($b)
            }
            $card.Child = $g
            [void]$h.List.Children.Add($card)
        }
    } | Out-Null
}

function Invoke-WSHealthFixAll {
    $r = $sync.Health.Last
    if (-not $r) { return }
    $autos = @($r.Checks | Where-Object { $_.State -ne 'ok' -and $_.Auto })
    if ($autos.Count -eq 0) { return }
    $lista = ($autos | ForEach-Object { "  - $($_.Title): $($_.Value)" }) -join "`n"
    $msg = "O WINSPEED vai resolver automaticamente:`n`n$lista`n`nProgramas na inicializa$([char]0x00E7)$([char]0x00E3)o e rein$([char]0x00ED)cio ficam por sua conta (os bot$([char]0x00F5)es continuam nos cart$([char]0x00F5)es). Continuar?"
    if (-not (Confirm-WSAction -Message $msg -Title "Resolver tudo")) { return }
    Start-WSJob -Name "Resolvendo os pontos de aten$([char]0x00E7)$([char]0x00E3)o" -Arguments @{ Fixes = [string[]]@($autos | ForEach-Object Auto) } -ScriptBlock { param($Fixes) Invoke-WSHealthAutoFix -Fixes $Fixes } -OnComplete {
        $res = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Done'] })[-1]
        $done = if ($res -and $res.Done.Count) { ($res.Done | ForEach-Object { "  - $_" }) -join "`n" } else { "  (nada p$([char]0x00F4)de ser resolvido automaticamente; veja o registro)" }
        Show-WSMessage -Message "Resolvido:`n`n$done" -Title "Resolver tudo" | Out-Null
        Update-WSHomeInfoAsync
    } | Out-Null
}

function Invoke-WSHealthFix {
    param([string]$Fix)
    switch ($Fix) {
        'Restart' { Show-WSRestartPanel }
        'Defender' { Start-Process 'windowsdefender:' }
        'Firewall' { Start-WSJob -Name "Ligando o firewall" -ScriptBlock { Invoke-WSHealthAutoFix -Fixes @('Firewall') } | Out-Null }
        default {
            $nav = $WSPages[$Fix].Nav
            if ($nav) { $sync.UI[$nav].IsChecked = $true }
        }
    }
}

function Update-WSHomeInfoAsync {
    Start-WSJob -Background -Name "Informa$([char]0x00E7)$([char]0x00F5)es do sistema" -ScriptBlock { Get-WSSystemInfo } -OnComplete {
        $info = @($args[0])[0]
        if (-not $info) { return }
        $h = $sync.Home
        $h['OS.Value'].Text = $info.OS
        $h['OS.Detail'].Text = $info.OSDetail
        $h['CPU.Value'].Text = $info.CPU
        $h['CPU.Value'].ToolTip = $info.CPU
        $h['CPU.Detail'].Text = $info.CPUDetail
        $h['GPU.Value'].Text = $info.GPU
        $h['GPU.Value'].ToolTip = $info.GPU
        $h['GPU.Detail'].Text = $info.GPUDetail
        if ($info.RamTotal) {
            $used = $info.RamTotal - $info.RamFree
            $h['RAM.Value'].Text = "{0} de {1}" -f (Format-WSSize $used), (Format-WSSize $info.RamTotal)
            $pct = [int]($used / $info.RamTotal * 100)
            $h['RAM.Detail'].Text = "$pct% utilizada"
            $h['RAM.Bar'].Value = $pct
        }
        if ($info.DiskTotal) {
            $h['Disk.Value'].Text = "{0} livres de {1}" -f (Format-WSSize $info.DiskFree), (Format-WSSize $info.DiskTotal)
            $pct = [int](($info.DiskTotal - $info.DiskFree) / $info.DiskTotal * 100)
            $type = if ($info.DiskType) { " - $($info.DiskType)" } else { '' }
            $h['Disk.Detail'].Text = "$env:SystemDrive $pct% ocupado$type"
            $h['Disk.Bar'].Value = $pct
        }
        $h['PC.Value'].Text = if ($info.Model) { $info.Model } else { $info.Computer }
        $h['PC.Value'].ToolTip = $h['PC.Value'].Text
        $h['PC.Detail'].Text = "Ligado h$([char]0x00E1) $($info.Uptime)"
        if ($info.PowerPlan) { $h['PC.Detail'].Text += " - energia: $($info.PowerPlan)" }
    } | Out-Null
}

function Update-WSWindowsUpgradeAsync {
    $st = $sync.Home['OS.Stack']
    if (-not $st) { return }
    if (-not $sync.Home['OS.Upgrade']) {
        $box = New-WSStack -Margin '0,8,0,0'
        [void]$st.Children.Add($box)
        $sync.Home['OS.Upgrade'] = $box
    }
    $box = $sync.Home['OS.Upgrade']
    $box.Children.Clear()
    [void]$box.Children.Add((New-WSText -Text "Procurando vers$([char]0x00E3)o mais nova..." -Size 11.5 -Brush SubTextBrush))
    Start-WSJob -Background -Name "Verificando vers$([char]0x00E3)o do Windows" -ScriptBlock { Get-WSWindowsUpgradeStatus } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['State'] })[-1]
        $box = $sync.Home['OS.Upgrade']
        $box.Children.Clear()
        if (-not $r) { return }
        $sync.WindowsUpgrade = $r
        $brush = switch ($r.State) { 'current' { 'SuccessBrush' } { $_ -in 'feature', 'cumulative' } { 'AccentBrush' } 'incompatible' { 'WarningBrush' } default { 'SubTextBrush' } }
        [void]$box.Children.Add((New-WSText -Text $r.Summary -Size 11.5 -Brush $brush -Wrap))
        if ($r.EndOfSupport -and $r.EndOfSupport -match '^\d{4}-\d{2}-\d{2}$') {
            [void]$box.Children.Add((New-WSText -Text ("Esta vers$([char]0x00E3)o recebe atualiza$([char]0x00E7)$([char]0x00F5)es at$([char]0x00E9) " + ([datetime]$r.EndOfSupport).ToString('dd/MM/yyyy')) -Size 11 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'))
        } elseif ($r.EndOfSupport -match 'End of') {
            [void]$box.Children.Add((New-WSText -Text "Esta vers$([char]0x00E3)o n$([char]0x00E3)o recebe mais atualiza$([char]0x00E7)$([char]0x00F5)es nas edi$([char]0x00E7)$([char]0x00F5)es Home e Pro." -Size 11 -Brush WarningBrush -Wrap -Margin '0,2,0,0'))
        }
        if ($r.State -in 'feature', 'cumulative' -or ($r.State -eq 'incompatible' -and $r.NewRevision)) {
            $txt = if ($r.State -eq 'feature') { "Atualizar para $($r.NewVersion)" } else { "Instalar atualiza$([char]0x00E7)$([char]0x00E3)o" }
            $b = New-WSButton -Text $txt -Icon 0xE896 -Kind Primary -Margin '0,6,0,0' -OnClick { Start-WSWindowsUpgrade }
            $b.Padding = '10,5'; $b.HorizontalAlignment = 'Left'
            [void]$box.Children.Add($b)
        }
    } | Out-Null
}

function Start-WSWindowsUpgrade {
    $r = $sync.WindowsUpgrade
    if (-not $r) { return }
    if ($r.State -eq 'feature') {
        $msg = "Atualizar o Windows $($r.Product) $($r.Version) para $($r.NewVersion).`n`nO WINSPEED tenta primeiro pelo Windows Update (mais r$([char]0x00E1)pido) e, se ainda n$([char]0x00E3)o estiver liberada para este PC, usa o Assistente de Instala$([char]0x00E7)$([char]0x00E3)o oficial da Microsoft. Os dois mant$([char]0x00EA)m seus arquivos, programas e configura$([char]0x00E7)$([char]0x00F5)es, leva de 30 minutos a 2 horas e reinicia o PC algumas vezes.`n`nAntes: crie um ponto de restaura$([char]0x00E7)$([char]0x00E3)o (A$([char]0x00E7)$([char]0x00F5)es r$([char]0x00E1)pidas) e deixe o notebook na tomada."
        if (-not $r.EnoughSpace) { $msg += "`n`nAten$([char]0x00E7)$([char]0x00E3)o: s$([char]0x00F3) h$([char]0x00E1) $($r.FreeGB) GB livres no $env:SystemDrive. A atualiza$([char]0x00E7)$([char]0x00E3)o precisa de uns 20 GB; fa$([char]0x00E7)a a Limpeza antes." }
        $checks = @(Test-WSUpgradeSafety)
        $blocks = @($checks | Where-Object Level -eq 'block')
        $warns = @($checks | Where-Object Level -eq 'warn')
        if ($checks.Count) { $msg += "`n`nVerifica$([char]0x00E7)$([char]0x00E3)o de seguran$([char]0x00E7)a:`n" + (($checks | ForEach-Object { $(switch ($_.Level) { 'block' { "[IMPEDE] " } 'warn' { "[ATEN$([char]0x00C7)$([char]0x00C3)O] " } default { "- " } }) + $_.Text }) -join "`n") }
        if ($blocks.Count) {
            Show-WSMessage -Message ($msg + "`n`nResolva os itens marcados com IMPEDE antes de atualizar.") -Title "Atualizar o Windows" -Icon Warning | Out-Null
            return
        }
        if ($warns | Where-Object { $_.Text -match 'Corrigir inicializa' }) {
            if (Confirm-WSAction -Message ($msg + "`n`nCorrigir a inicializa$([char]0x00E7)$([char]0x00E3)o agora (recomendado) antes de atualizar?") -Title "Atualizar o Windows") { Start-WSBootRepair; return }
        }
        if (-not (Confirm-WSAction -Message ($msg + "`n`nContinuar?") -Title "Atualizar o Windows")) { return }
        $isWin11 = ($r.Product -eq '11')
        Start-WSJob -Name "Atualizando o Windows para $($r.NewVersion)" -Arguments @{ V = [string]$r.NewVersion; W11 = $isWin11 } -ScriptBlock {
            param($V, $W11)
            New-WSRestorePoint -Description "Antes do upgrade do Windows (WINSPEED)"
            if ($W11 -and $V -match '^\d{2}H\d$') {
                $wu = Install-WSFeatureUpdateViaWU -Version $V
                if ($wu.Installed) { return "A vers$([char]0x00E3)o $V foi instalada pelo Windows Update. Reinicie o PC para concluir (bot$([char]0x00E3)o Reiniciar, embaixo)." }
            }
            [void](Start-WSWindowsUpgradeAssistant)
            return "O Windows Update ainda n$([char]0x00E3)o oferece a $V para este PC, ent$([char]0x00E3)o abri o Assistente de Instala$([char]0x00E7)$([char]0x00E3)o oficial. O app Verifica$([char]0x00E7)$([char]0x00E3)o de Integridade do PC j$([char]0x00E1) foi instalado, ent$([char]0x00E3)o ele n$([char]0x00E3)o vai mais ficar pedindo. Clique em Atualizar/Aceitar e instalar nele."
        } -OnComplete {
            $m = @($args[0] | Where-Object { $_ -is [string] })[-1]
            if ($m) { Show-WSMessage -Message $m -Title "Atualizar o Windows" | Out-Null }
        } | Out-Null
        return
    }
    # Atualizacao mensal: abre a lista para escolher o que instalar (corretivas primeiro)
    $sync.UI.NavUpdates.IsChecked = $true
    Update-WSPendingUpdateList
}

function Invoke-WSQuickOptimize {
    $preset = $sync.configs.presets.'Recomendado'
    $names = @($preset.tweaks | ForEach-Object { "  - " + $sync.configs.tweaks.$_.name }) -join "`n"
    $msg = "A otimiza$([char]0x00E7)$([char]0x00E3)o r$([char]0x00E1)pida vai aplicar:`n`n$names`n  - Limpeza de arquivos tempor$([char]0x00E1)rios`n`nDeseja continuar?"
    if (-not (Confirm-WSAction -Message $msg -Title "Otimiza$([char]0x00E7)$([char]0x00E3)o r$([char]0x00E1)pida")) { return }
    $cleanup = @(Get-WSCleanupTargets | Where-Object Default | ForEach-Object Key)
    Start-WSJob -Name "Otimiza$([char]0x00E7)$([char]0x00E3)o r$([char]0x00E1)pida" -Arguments @{ Tweaks = [string[]]$preset.tweaks; Cleanup = [string[]]$cleanup } -ScriptBlock {
        param($Tweaks, $Cleanup)
        Invoke-WSTweaks -Keys $Tweaks
        $freed = Invoke-WSCleanup -Keys $Cleanup
        return $freed
    } -OnComplete {
        if ($sync.LastJobCancelled) { return }
        $freed = @($args[0])[-1]
        Show-WSMessage -Message ("Otimiza$([char]0x00E7)$([char]0x00E3)o conclu$([char]0x00ED)da! {0} liberados.`n`nReinicie o computador para que todas as mudan$([char]0x00E7)as tenham efeito." -f (Format-WSSize $freed)) -Title "WINSPEED" | Out-Null
        Update-WSHomeInfoAsync
    } | Out-Null
}

# ------------------------------------------------------------------ Apps ----
function Update-WSAppCount {
    $n = @($sync.Controls['apps'].Values | Where-Object { $_.IsChecked }).Count
    Set-WSButtonText -Button $sync.UI.AppsInstallButton -Text "Instalar selecionados ($n)"
    Set-WSButtonText -Button $sync.UI.AppsUninstallButton -Text "Desinstalar ($n)"
}

function Get-WSChecked {
    param([string]$Group)
    $boxes = $sync.Controls[$Group]
    if (-not $boxes) { return @() }
    return @($boxes.Keys | Where-Object { $boxes[$_].IsChecked } | Sort-Object)
}

function Build-WSAppsPage {
    param($Page)
    $sync.AppCategory = ''
    $sync.OnlySelected = $false
    $categories = @("Navegadores", "Comunica$([char]0x00E7)$([char]0x00E3)o", "Utilit$([char]0x00E1)rios", "Multim$([char]0x00ED)dia", "Documentos e escrit$([char]0x00F3)rio", "Jogos", "Desenvolvimento", "Ferramentas Microsoft", "Ferramentas Pro", "Servidores e streaming", "Seguran$([char]0x00E7)a")
    $newCategories = @{ "Seguran$([char]0x00E7)a" = '2026-12-26' }
    foreach ($item in Get-WSItems $sync.configs.apps) { if ($categories -notcontains $item.Value.category) { $categories += $item.Value.category } }

    # Filtros por categoria
    $chips = New-WSWrap -Margin '0,0,0,4'
    $sync.AppChips = New-Object System.Collections.ArrayList
    foreach ($cat in @("Todas") + $categories) {
        $chip = New-Object System.Windows.Controls.Primitives.ToggleButton
        $chip.Style = $sync.Form.FindResource('Chip')
        $chip.Content = $cat
        if (Test-WSNew $newCategories[$cat]) {
            $label = New-WSStack -Orientation Horizontal
            $text = New-Object System.Windows.Controls.TextBlock   # sem cor propria: acompanha a do filtro
            $text.Text = $cat
            [void]$label.Children.Add($text)
            [void]$label.Children.Add((New-WSNewTag -Margin '8,0,0,0'))
            $chip.Content = $label
        }
        $chip.Tag = if ($cat -eq "Todas") { '' } else { $cat }
        $chip.IsChecked = ($cat -eq "Todas")
        $chip.Add_Click({
                foreach ($c in $sync.AppChips) { $c.IsChecked = $false }
                $this.IsChecked = $true
                $sync.AppCategory = [string]$this.Tag
                Update-WSFilter
            })
        [void]$sync.AppChips.Add($chip)
        [void]$chips.Children.Add($chip)
    }
    [void]$Page.Toolbar.Children.Add($chips)

    # Acoes
    $actions = New-WSWrap
    $sync.UI.AppsInstallButton = New-WSButton -Text "Instalar selecionados (0)" -Icon 0xE896 -Kind Primary -OnClick {
        $keys = Get-WSChecked -Group apps
        if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
        Start-WSJob -Name "Instalando $($keys.Count) aplicativo(s)" -Arguments @{ Keys = [string[]]$keys; Manager = $(if ($sync.PackageManager) { [string]$sync.PackageManager } else { 'winget' }) } -ScriptBlock {
            param($Keys, $Manager) Invoke-WSApps -Keys $Keys -Action install -Manager $Manager
        } -OnComplete {
            $r = @($args[0])[-1]
            if ($r) {
                $msg = "Instala$([char]0x00E7)$([char]0x00E3)o conclu$([char]0x00ED)da: $(@($r.Ok).Count) com sucesso."
                if (@($r.Failed).Count) { $msg += "`n`nN$([char]0x00E3)o foi poss$([char]0x00ED)vel instalar: " + (@($r.Failed) -join ', ') }
                Show-WSMessage -Message $msg -Title "Aplicativos" | Out-Null
            }
            Update-WSAppInventory
        } | Out-Null
    }
    $sync.UI.AppsUninstallButton = New-WSButton -Text "Desinstalar (0)" -Icon 0xE74D -Kind Danger -OnClick {
        $keys = Get-WSChecked -Group apps
        if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
        if (-not (Confirm-WSAction -Message "Desinstalar $($keys.Count) aplicativo(s) selecionado(s)?" -Title "Desinstalar")) { return }
        Start-WSJob -Name "Desinstalando $($keys.Count) aplicativo(s)" -Arguments @{ Keys = [string[]]$keys; Manager = $(if ($sync.PackageManager) { [string]$sync.PackageManager } else { 'winget' }) } -ScriptBlock {
            param($Keys, $Manager) Invoke-WSApps -Keys $Keys -Action uninstall -Manager $Manager
        } -OnComplete { Update-WSAppInventory } | Out-Null
    }
    [void]$actions.Children.Add($sync.UI.AppsInstallButton)
    [void]$actions.Children.Add($sync.UI.AppsUninstallButton)
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar todos os apps" -Icon 0xE895 -OnClick {
                Start-WSJob -Name "Atualizando todos os aplicativos" -Arguments @{ Manager = $sync.PackageManager } -ScriptBlock { param($Manager) Update-WSAllApps -Manager $Manager } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Detectar instalados" -Icon 0xE773 -ToolTip "Marca os apps do cat$([char]0x00E1)logo j$([char]0x00E1) instalados e lista todos os outros programas do PC" -OnClick { Update-WSAppInventory -ShowOthers }))
    $only = New-Object System.Windows.Controls.Primitives.ToggleButton
    $only.Style = $sync.Form.FindResource('Chip')
    $only.Content = "Mostrar s$([char]0x00F3) os selecionados"
    $only.Margin = '0,0,8,8'
    $only.Padding = '14,8'
    $only.Add_Click({ $sync.OnlySelected = [bool]$this.IsChecked; Update-WSFilter })
    [void]$actions.Children.Add($only)
    [void]$actions.Children.Add((New-WSButton -Text "Limpar sele$([char]0x00E7)$([char]0x00E3)o" -Icon 0xE894 -OnClick {
                foreach ($cb in $sync.Controls['apps'].Values) { $cb.IsChecked = $false }
                Update-WSAppCount
            }))
    [void]$Page.Toolbar.Children.Add($actions)

    # Lista de apps agrupada por categoria
    if (-not $sync.Markers) { $sync.Markers = @{} }
    $sync.Markers['apps'] = @{}
    $sync.AppGroups = @{}
    $groups = @{}
    foreach ($cat in $categories) {
        $section = New-WSStack -Margin '0,0,0,8'
        [void]$section.Children.Add((New-WSSectionHeader -Title $cat))
        $wrap = New-WSWrap
        [void]$section.Children.Add($wrap)
        $groups[$cat] = $wrap
        $sync.AppGroups[$cat] = $section
        [void]$Page.Body.Children.Add($section)
    }
    foreach ($item in Get-WSItems $sync.configs.apps) {
        $app = $item.Value
        $badge = if ($app.foss) { "Livre" } else { '' }
        $card = New-WSCheckRow -Group apps -Key $item.Key -Title $app.name -Description $app.description -Badge $badge -BadgeBrush SuccessBrush `
            -Width 292 -Page Apps -Category $app.category
        $card.Height = 86
        $cb = $sync.Controls['apps'][$item.Key]
        $desc = $cb.Content.Children[1]
        $desc.MaxHeight = 34
        $desc.TextTrimming = 'CharacterEllipsis'
        $cb.ToolTip = "$($app.description)`n$($app.link)`nWinGet: $($app.winget)"
        $cb.Add_Click({ Update-WSAppCount })
        # Selo "Instalado" e link do site
        $titleRow = $cb.Content.Children[0]
        $marker = New-WSBadge -Text "Instalado" -Brush AccentBrush
        $marker.Visibility = 'Collapsed'
        [void]$titleRow.Children.Add($marker)
        $sync.Markers['apps'][$item.Key] = $marker
        $link = New-Object System.Windows.Controls.Button
        $link.Style = $sync.Form.FindResource('LinkButton')
        $link.Content = New-WSIcon -Code 0xE8A7 -Size 12 -Brush SubTextBrush -Margin '8,0,0,0'
        $link.Tag = $app.link
        $link.ToolTip = "Abrir o site: $($app.link)"
        $link.Add_Click({ Start-Process $this.Tag })
        [void]$titleRow.Children.Add($link)
        $act = New-Object System.Windows.Controls.Button
        $act.Style = $sync.Form.FindResource('LinkButton')
        $act.Content = New-WSIcon -Code 0xE896 -Size 12 -Brush AccentBrush -Margin '8,0,0,0'
        $act.Tag = $item.Key
        $act.ToolTip = "Instalar s$([char]0x00F3) este app"
        $act.Add_Click({ Start-WSSingleApp -Key ([string]$this.Tag) })
        [void]$titleRow.Children.Add($act)
        if (-not $sync.AppActionButtons) { $sync.AppActionButtons = @{} }
        $sync.AppActionButtons[$item.Key] = $act
        $titleRow.Children[0].MaxWidth = 150
        $titleRow.Children[0].TextWrapping = 'NoWrap'
        $titleRow.Children[0].TextTrimming = 'CharacterEllipsis'
        if (Test-WSNew $app.novo) {
            # Na borda de cima do cartao, para nao tirar espaco do nome e dos botoes
            $tag = New-WSNewTag -Margin '0,-21,0,0'
            $tag.HorizontalAlignment = 'Right'
            $tag.VerticalAlignment = 'Top'
            $tag.IsHitTestVisible = $false
            $holder = New-Object System.Windows.Controls.Grid
            $card.Child = $null
            [void]$holder.Children.Add($cb)
            [void]$holder.Children.Add($tag)
            $card.Child = $holder
        }
        [void]$groups[$app.category].Children.Add($card)
    }
    # Todos os outros programas do PC (aparece depois de Detectar instalados)
    $sync.UI.OtherPrograms = New-WSStack -Margin '0,8,0,8'
    [void]$Page.Body.Children.Add($sync.UI.OtherPrograms)
    Update-WSAppInventory
}

function Set-WSAppInstalledState {
    param([string[]]$Installed)
    $sync.AppsInstalled = @($Installed)
    foreach ($k in $sync.Markers['apps'].Keys) {
        $on = $Installed -contains $k
        $sync.Markers['apps'][$k].Visibility = if ($on) { 'Visible' } else { 'Collapsed' }
        $b = $sync.AppActionButtons[$k]
        if ($b) {
            $b.Content = New-WSIcon -Code $(if ($on) { 0xE74D } else { 0xE896 }) -Size 12 -Brush $(if ($on) { 'DangerBrush' } else { 'AccentBrush' }) -Margin '8,0,0,0'
            $b.ToolTip = if ($on) { "Desinstalar s$([char]0x00F3) este app" } else { "Instalar s$([char]0x00F3) este app" }
        }
    }
}

function Update-WSAppInventory {
    param([switch]$ShowOthers)
    if ($ShowOthers) { $sync.ShowOtherPrograms = $true }
    # Com pouca memoria, o WinGet so entra na deteccao quando o usuario pede (Detectar instalados)
    $quick = (Test-WSLowMemory) -and -not $ShowOthers
    Start-WSJob -Background -Name "Detectando aplicativos instalados" -Arguments @{ Q = $quick } -ScriptBlock { param($Q) Get-WSAppInventory -Quick:$Q } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['CatalogInstalled'] })[-1]
        if (-not $r) { return }
        Set-WSAppInstalledState -Installed $r.CatalogInstalled
        Set-WSStatus -Text "$(@($r.CatalogInstalled).Count) app(s) do cat$([char]0x00E1)logo e $(@($r.OtherPrograms).Count) outro(s) programa(s) instalados." -Percent -2
        if ($sync.ShowOtherPrograms) { Show-WSOtherPrograms -Programs @($r.OtherPrograms) }
    } | Out-Null
}

function Show-WSOtherPrograms {
    param($Programs)
    $box = $sync.UI.OtherPrograms
    if (-not $box) { return }
    $box.Children.Clear()
    [void]$box.Children.Add((New-WSSectionHeader -Title "Outros programas instalados ($(@($Programs).Count))" -Subtitle "Programas do PC que n$([char]0x00E3)o fazem parte do cat$([char]0x00E1)logo do WINSPEED." -Icon 0xE71D))
    foreach ($p in @($Programs)) {
        $detail = (@($p.Version, $p.Publisher, $(if ($p.SizeMB) { "$($p.SizeMB) MB" })) | Where-Object { $_ }) -join '  |  '
        $btn = New-WSButton -Text "Desinstalar" -Icon 0xE74D -Tag $p -Margin '0' -OnClick {
            $pp = $this.Tag
            if (-not (Confirm-WSAction -Message "Desinstalar $($pp.Name)?`n`nO desinstalador do pr$([char]0x00F3)prio programa pode abrir uma janela." -Title "Desinstalar")) { return }
            Start-WSJob -Name "Desinstalando $($pp.Name)" -Arguments @{ N = $pp.Name; U = $pp.Uninstall; Q = $pp.QuietUninstall } -ScriptBlock { param($N, $U, $Q) Uninstall-WSProgram -Name $N -Uninstall $U -QuietUninstall $Q } -OnComplete { Update-WSAppInventory } | Out-Null
        }
        [void]$box.Children.Add((New-WSListRow -Icon 0xE7B8 -Title $p.Name -Detail $detail -Right $btn -Margin '0,0,0,6'))
    }
}

function Start-WSSingleApp {
    param([string]$Key)
    $app = $sync.configs.apps.$Key
    if (-not $app) { return }
    $installed = @($sync.AppsInstalled) -contains $Key
    $action = if ($installed) { 'uninstall' } else { 'install' }
    if ($installed -and -not (Confirm-WSAction -Message "Desinstalar $($app.name)?" -Title "Desinstalar")) { return }
    $verb = if ($installed) { "Desinstalando" } else { "Instalando" }
    Start-WSJob -Name "$verb $($app.name)" -Arguments @{ Keys = [string[]]@($Key); Action = $action; Manager = [string]$sync.PackageManager } -ScriptBlock {
        param($Keys, $Action, $Manager) if (-not $Manager) { $Manager = 'winget' }; Invoke-WSApps -Keys $Keys -Action $Action -Manager $Manager
    } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Ok'] })[-1]
        if ($r -and @($r.Failed).Count) { Show-WSMessage -Message ("N$([char]0x00E3)o foi poss$([char]0x00ED)vel concluir: " + (@($r.Failed) -join ', ') + ". Veja o registro.") -Title "Aplicativos" -Icon Warning | Out-Null }
        Update-WSAppInventory
    } | Out-Null
}

# --------------------------------------------------------------- Ajustes ----
function Update-WSTweakCount {
    $n = (Get-WSChecked -Group tweaks).Count
    Set-WSButtonText -Button $sync.UI.TweaksApplyButton -Text "Aplicar selecionados ($n)"
}

function Set-WSPreset {
    param([string]$Name)
    $preset = $sync.configs.presets.$Name
    foreach ($k in $sync.Controls['tweaks'].Keys) {
        $sync.Controls['tweaks'][$k].IsChecked = ($preset.tweaks -contains $k)
    }
    Update-WSTweakCount
    Set-WSStatus -Text "Perfil '$Name' selecionado. Revise e clique em Aplicar." -Percent -2
}

function Build-WSTweaksPage {
    param($Page)
    $presetRow = New-WSWrap
    $label = New-WSText -Text "Perfis prontos:" -Weight SemiBold -Margin '0,8,12,0'
    [void]$presetRow.Children.Add($label)
    foreach ($p in Get-WSItems $sync.configs.presets) {
        $b = New-WSButton -Text $p.Key -Tag $p.Key -ToolTip $p.Value.description -OnClick { Set-WSPreset -Name $this.Tag }
        [void]$presetRow.Children.Add($b)
    }
    [void]$presetRow.Children.Add((New-WSButton -Text "Limpar" -Icon 0xE894 -OnClick {
                foreach ($cb in $sync.Controls['tweaks'].Values) { $cb.IsChecked = $false }
                Update-WSTweakCount
            }))
    [void]$Page.Toolbar.Children.Add($presetRow)

    $actions = New-WSWrap
    $sync.UI.TweaksApplyButton = New-WSButton -Text "Aplicar selecionados (0)" -Icon 0xE73E -Kind Primary -OnClick {
        $keys = Get-WSChecked -Group tweaks
        if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um ajuste ou escolha um perfil pronto." | Out-Null; return }
        $advanced = @($keys | Where-Object { $sync.configs.tweaks.$_.category -eq 'avancado' } | ForEach-Object { "  - " + $sync.configs.tweaks.$_.name })
        if ($advanced.Count) {
            if (-not (Confirm-WSAction -Message ("Voc$([char]0x00EA) selecionou ajustes avan$([char]0x00E7)ados:`n`n" + ($advanced -join "`n") + "`n`nEles alteram ou removem componentes do Windows. Deseja continuar?") -Title "Ajustes avan$([char]0x00E7)ados")) { return }
        }
        if ($keys -notcontains 'TweakRestorePoint') {
            $answer = Show-WSMessage -Message "Recomendamos criar um ponto de restaura$([char]0x00E7)$([char]0x00E3)o antes. Deseja criar um agora?" -Title "Ponto de restaura$([char]0x00E7)$([char]0x00E3)o" -Buttons YesNo -Icon Question
            if ($answer -eq 'Yes') { $keys = @('TweakRestorePoint') + $keys }
        }
        Start-WSJob -Name "Aplicando $($keys.Count) ajuste(s)" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSTweaks -Keys $Keys } -OnComplete {
            if ($sync.LastJobCancelled) { return }
            $msg = "Ajustes aplicados! Alguns s$([char]0x00F3) ter$([char]0x00E3)o efeito depois de reiniciar o computador."
            if (@($sync.SkippedTweaks).Count) { $msg += "`n`nN$([char]0x00E3)o aplicados, porque este PC tem pouca mem$([char]0x00F3)ria RAM para eles:`n  - " + (@($sync.SkippedTweaks) -join "`n  - ") }
            Show-WSMessage -Message $msg -Title "Ajustes" | Out-Null
        } | Out-Null
    }
    [void]$actions.Children.Add($sync.UI.TweaksApplyButton)
    [void]$actions.Children.Add((New-WSButton -Text "Desfazer selecionados" -Icon 0xE7A7 -OnClick {
                $keys = @(Get-WSChecked -Group tweaks | Where-Object { $_ -ne 'TweakRestorePoint' })
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione os ajustes que deseja desfazer." | Out-Null; return }
                if (-not (Confirm-WSAction -Message "Restaurar o padr$([char]0x00E3)o do Windows para $($keys.Count) ajuste(s)?" -Title "Desfazer ajustes")) { return }
                Start-WSJob -Name "Desfazendo $($keys.Count) ajuste(s)" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSTweaks -Keys $Keys -Undo } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Escanear o PC" -Icon 0xE773 -ToolTip "Mostra o que j$([char]0x00E1) est$([char]0x00E1) aplicado neste PC em todas as telas" -OnClick { Start-WSPcScan }))
    [void]$actions.Children.Add((New-WSButton -Text "Marcar os j$([char]0x00E1) aplicados" -Icon 0xE73A -ToolTip "Marca na lista s$([char]0x00F3) os ajustes que este PC j$([char]0x00E1) tem" -OnClick {
                if (-not $sync.TweakStates) { Show-WSMessage -Message "Aguarde a verifica$([char]0x00E7)$([char]0x00E3)o dos ajustes terminar." | Out-Null; return }
                $n = Select-WSAppliedTweaks
                Write-WSLog "$n ajuste(s) j$([char]0x00E1) aplicados foram marcados." -Level OK
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Salvar meus ajustes" -Icon 0xE74E -ToolTip "Salva num arquivo .json os ajustes, apps, bloatware e personaliza$([char]0x00E7)$([char]0x00F5)es escolhidos. Serve para outro PC e para a ISO personalizada." -OnClick { Export-WSSelectionDialog }))
    [void]$actions.Children.Add((New-WSButton -Text "Importar ajustes" -Icon 0xE8E5 -ToolTip "Marca as op$([char]0x00E7)$([char]0x00F5)es de um arquivo .json salvo pelo WINSPEED" -OnClick {
                $f = Select-WSOpenFile -Filter "Configura$([char]0x00E7)$([char]0x00E3)o do WINSPEED (*.json)|*.json" -Title "Importar ajustes"
                if ($f) { Import-WSSelection -Path $f }
            }))
    [void]$Page.Toolbar.Children.Add($actions)
    $sync.UI.TweaksSavedInfo = New-WSText -Text "Sua sele$([char]0x00E7)$([char]0x00E3)o $([char]0x00E9) salva automaticamente e volta marcada na pr$([char]0x00F3)xima vez que voc$([char]0x00EA) abrir o WINSPEED." -Size 11.5 -Brush SubTextBrush -Margin '0,2,0,4'
    [void]$Page.Toolbar.Children.Add($sync.UI.TweaksSavedInfo)

    $sections = @(
        @{ Id = 'essencial'; Title = "Essenciais"; Sub = "Seguros para qualquer computador. Recomendados para todos."; Icon = 0xE73E; Brush = 'SuccessBrush' },
        @{ Id = 'privacidade'; Title = "Privacidade"; Sub = "Menos rastreamento, an$([char]0x00FA)ncios e coleta de dados."; Icon = 0xE72E; Brush = 'AccentBrush' },
        @{ Id = 'jogos'; Title = "Desempenho e jogos"; Sub = "Menos lat$([char]0x00EA)ncia e mais prioridade para jogos e programas pesados."; Icon = 0xE7FC; Brush = 'AccentBrush' },
        @{ Id = 'memoria'; Title = "Mem$([char]0x00F3)ria"; Sub = "Menos programas ocupando a RAM sem voc$([char]0x00EA) usar."; Icon = 0xE950; Brush = 'AccentBrush' },
        @{ Id = 'discos'; Title = "Discos (HD e SSD)"; Sub = "Menos leituras e grava$([char]0x00E7)$([char]0x00F5)es desnecess$([char]0x00E1)rias."; Icon = 0xEDA2; Brush = 'AccentBrush' },
        @{ Id = 'janelas'; Title = "Janelas e menus"; Sub = "Janelas, menus e Explorador abrindo mais r$([char]0x00E1)pido."; Icon = 0xE737; Brush = 'AccentBrush' },
        @{ Id = 'avancado'; Title = "Avan$([char]0x00E7)ados"; Sub = "Use com cuidado: alguns ajustes removem componentes do Windows. Leia a descri$([char]0x00E7)$([char]0x00E3)o de cada um."; Icon = 0xE7BA; Brush = 'WarningBrush' }
    )
    foreach ($s in $sections) {
        [void]$Page.Body.Children.Add((New-WSSectionHeader -Title $s.Title -Subtitle $s.Sub -Icon $s.Icon -Brush $s.Brush))
        $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
        foreach ($item in Get-WSItems $sync.configs.tweaks) {
            if ($item.Value.category -ne $s.Id) { continue }
            $badge = if (Test-WSNew $item.Value.novo) { 'NOVO' } else { '' }
            $row = New-WSCheckRow -Group tweaks -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Badge $badge -BadgeBrush AccentBrush -Page Tweaks
            $sync.Controls['tweaks'][$item.Key].Add_Click({ Update-WSTweakCount })
            [void]$grid.Children.Add($row)
        }
        [void]$Page.Body.Children.Add($grid)
    }
    $sync.Controls['tweaks']['TweakRestorePoint'].IsChecked = $true
    Update-WSTweakCount
    Add-WSRowMarkers -Group tweaks
    Update-WSTweakStatus
}

# ---------------------------------------------------------- Personalizar ----
function Build-WSCustomizePage {
    param($Page)
    $info = New-WSText -Text "As prefer$([char]0x00EA)ncias s$([char]0x00E3)o aplicadas na hora em que voc$([char]0x00EA) clica no interruptor. Algumas reiniciam o Explorador de Arquivos (a barra de tarefas pisca por um instante)." -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,0,0,8'
    [void]$Page.Toolbar.Children.Add($info)

    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    foreach ($item in Get-WSItems $sync.configs.toggles) {
        if ($item.Value.type -eq 'combo') { continue }
        $row = New-WSToggleRow -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Page Customize
        $sw = $sync.Controls['toggles'][$item.Key]
        $sw.Add_Click({
                $key = [string]$this.Tag
                $on = [bool]$this.IsChecked
                $name = $sync.configs.toggles.$key.name
                $started = Start-WSJob -Name "$name - $(if ($on) { 'ligando' } else { 'desligando' })" -Arguments @{ Key = $key; On = $on } -ScriptBlock {
                    param($Key, $On) Invoke-WSTweak -Key $Key -Source toggles -Undo:(-not $On)
                }
                if (-not $started) { $this.IsChecked = -not $on }
            })
        [void]$grid.Children.Add($row)
    }
    [void]$Page.Body.Children.Add($grid)

    # Opcoes com lista (ex.: Multiplane Overlay)
    foreach ($item in Get-WSItems $sync.configs.toggles) {
        if ($item.Value.type -ne 'combo') { continue }
        $card = New-WSCard -Padding '16,14' -Margin '0,0,10,10'
        $g = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
        [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1)
        $text = New-WSStack -Margin '0,0,14,0'
        [void]$text.Children.Add((New-WSText -Text $item.Value.name -Weight SemiBold))
        [void]$text.Children.Add((New-WSText -Text $item.Value.description -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0'))
        [void]$g.Children.Add($text)
        $combo = New-Object System.Windows.Controls.ComboBox
        $combo.Width = 240
        $combo.Tag = $item.Key
        $combo.IsEnabled = $false
        $combo.VerticalAlignment = 'Center'
        foreach ($opt in $item.Value.items) { [void]$combo.Items.Add($opt) }
        $combo.Add_SelectionChanged({
                if ($sync.SuppressCombo) { return }
                $key = [string]$this.Tag
                $option = [string]$this.SelectedItem
                Start-WSJob -Name "Multiplane Overlay: $option" -Arguments @{ Key = $key; Option = $option } -ScriptBlock { param($Key, $Option) Set-WSCombo -Key $Key -Option $Option } | Out-Null
            })
        [System.Windows.Controls.Grid]::SetColumn($combo, 1)
        [void]$g.Children.Add($combo)
        $card.Child = $g
        $sync.Controls['toggles'][$item.Key] = $combo
        Register-WSFilterItem -Page Customize -Container $card -Text "$($item.Value.name) $($item.Value.description)"
        [void]$Page.Body.Children.Add($card)
    }

    Update-WSToggleStates
}

function Update-WSToggleStates {
    if (-not $sync.Controls['toggles']) { return }
    Start-WSJob -Background -Name "Lendo prefer$([char]0x00EA)ncias" -ScriptBlock { Get-WSAllToggleStates } -OnComplete {
        $states = @($args[0])[0]
        if (-not $states) { return }
        $sync.SuppressCombo = $true
        foreach ($k in $sync.Controls['toggles'].Keys) {
            $c = $sync.Controls['toggles'][$k]
            if ($c -is [System.Windows.Controls.ComboBox]) {
                $c.SelectedItem = $states[$k]
            } else {
                $c.IsChecked = [bool]$states[$k]
            }
            $c.IsEnabled = $true
        }
        $sync.SuppressCombo = $false
        $sync.TogglesLoaded = $true
    } | Out-Null
}

#endregion

#region PagesSystem.ps1
# ============================================================================
#  Paginas: Bloatware, Limpeza, Inicializacao, Reparos, Atualizacoes,
#           Rede e energia, Configuracoes
# ============================================================================

# ------------------------------------------------------------- Bloatware ----
function Update-WSAppxStatus {
    Start-WSJob -Background -Name "Verificando apps instalados" -ScriptBlock { Get-WSInstalledAppx } -OnComplete {
        $state = @($args[0])[0]
        if (-not $state) { return }
        foreach ($k in $sync.Markers['appx'].Keys) {
            $m = $sync.Markers['appx'][$k]
            if ($state[$k]) {
                $m.Child.Text = "Instalado"
                $m.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'SuccessBrush')
                $m.Child.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SuccessBrush')
            } else {
                $m.Child.Text = "N$([char]0x00E3)o instalado"
                $m.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'SubTextBrush')
                $m.Child.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
            }
            $m.Visibility = 'Visible'
        }
    } | Out-Null
}

function Build-WSBloatPage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Remover selecionados" -Icon 0xE74D -Kind Primary -OnClick {
                $keys = Get-WSChecked -Group appx
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
                $names = @($keys | ForEach-Object { "  - " + $sync.configs.appx.items.$_.name }) -join "`n"
                if (-not (Confirm-WSAction -Message "Remover para todos os usu$([char]0x00E1)rios:`n`n$names`n`nVoc$([char]0x00EA) pode reinstalar depois pela Microsoft Store." -Title "Remover apps")) { return }
                Start-WSJob -Name "Removendo $($keys.Count) app(s) do Windows" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Remove-WSAppxList -Keys $Keys } -OnComplete { Update-WSAppxStatus } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Reinstalar selecionados" -Icon 0xE72C -OnClick {
                $keys = Get-WSChecked -Group appx
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um aplicativo." | Out-Null; return }
                Start-WSJob -Name "Reinstalando $($keys.Count) app(s)" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Install-WSAppxList -Keys $Keys } -OnComplete { Update-WSAppxStatus } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Selecionar recomendados" -Icon 0xE73A -OnClick {
                foreach ($k in $sync.Controls['appx'].Keys) { $sync.Controls['appx'][$k].IsChecked = ($sync.configs.appx.recommended -contains $k) }
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Limpar sele$([char]0x00E7)$([char]0x00E3)o" -Icon 0xE894 -OnClick {
                foreach ($cb in $sync.Controls['appx'].Values) { $cb.IsChecked = $false }
            }))
    [void]$Page.Toolbar.Children.Add($actions)

    if (-not $sync.Markers) { $sync.Markers = @{} }
    $sync.Markers['appx'] = @{}
    $byCategory = [ordered]@{}
    foreach ($item in Get-WSItems $sync.configs.appx.items) {
        $cat = $item.Value.category
        if (-not $byCategory.Contains($cat)) { $byCategory[$cat] = New-Object System.Collections.ArrayList }
        [void]$byCategory[$cat].Add($item)
    }
    foreach ($cat in $byCategory.Keys) {
        [void]$Page.Body.Children.Add((New-WSSectionHeader -Title $cat))
        $grid = New-WSUniformGrid -Columns 3 -MinItemWidth 270
        foreach ($item in $byCategory[$cat]) {
            $row = New-WSCheckRow -Group appx -Key $item.Key -Title $item.Value.name -Description $item.Value.description -Page Bloat
            $titleRow = $sync.Controls['appx'][$item.Key].Content.Children[0]
            $marker = New-WSBadge -Text "..." -Brush SubTextBrush
            $marker.Visibility = 'Collapsed'
            [void]$titleRow.Children.Add($marker)
            $sync.Markers['appx'][$item.Key] = $marker
            [void]$grid.Children.Add($row)
        }
        [void]$Page.Body.Children.Add($grid)
    }
    Update-WSAppxStatus
}

# --------------------------------------------------------------- Limpeza ----
function Update-WSCleanupTotal {
    $total = 0L
    foreach ($k in $sync.Controls['cleanup'].Keys) {
        if ($sync.Controls['cleanup'][$k].IsChecked -and $sync.CleanupSizes -and $sync.CleanupSizes[$k] -gt 0) { $total += $sync.CleanupSizes[$k] }
    }
    $sync.UI.CleanupTotal.Text = if ($sync.CleanupSizes) { "Espa$([char]0x00E7)o a liberar: " + (Format-WSSize $total) } else { "Clique em Analisar para calcular o espa$([char]0x00E7)o" }
}

function Set-WSCleanupSizes {
    param([hashtable]$Sizes)
    if (-not $sync.CleanupSizes) { $sync.CleanupSizes = @{} }
    foreach ($k in $Sizes.Keys) {
        $sync.CleanupSizes[$k] = $Sizes[$k]
        $v = $Sizes[$k]
        if ($sync.CleanupLabels[$k]) { $sync.CleanupLabels[$k].Text = if ($v -lt 0) { "tamanho vari$([char]0x00E1)vel" } else { Format-WSSize $v } }
    }
    Update-WSCleanupTotal
}

function Start-WSCleanupAnalysis {
    param([switch]$Quiet)
    if (-not $sync.CleanupLabels) { return }
    if (-not $Quiet) { foreach ($t in $sync.CleanupLabels.Values) { $t.Text = "calculando..." } }
    Start-WSJob -Background -Name "Analisando o disco" -ScriptBlock { Measure-WSCleanup } -OnComplete {
        $sizes = @($args[0])[0]
        if (-not $sizes) { return }
        Set-WSCleanupSizes -Sizes $sizes
        Set-WSStatus -Text "An$([char]0x00E1)lise conclu$([char]0x00ED)da." -Percent -2
    } | Out-Null
}

function Build-WSCleanupPage {
    param($Page)
    $bar = New-WSStack
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Limpar selecionados" -Icon 0xEA99 -Kind Primary -OnClick {
                $keys = @($sync.Controls['cleanup'].Keys | Where-Object { $sync.Controls['cleanup'][$_].IsChecked })
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um item." | Out-Null; return }
                if ($keys -contains 'WindowsOld') {
                    if (-not (Confirm-WSAction -Message "Apagar a pasta Windows.old impede voltar para a vers$([char]0x00E3)o anterior do Windows. Continuar?" -Title "Windows.old")) { return }
                }
                Start-WSJob -Name "Limpando o disco" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Invoke-WSCleanup -Keys $Keys -Detailed } -OnComplete {
                    $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['CleanupFreed'] })[-1]
                    if (-not $r) { Start-WSCleanupAnalysis; return }
                    # Mostra na hora o que sobrou em cada item e depois confere tudo de novo
                    Set-WSCleanupSizes -Sizes $r.Remaining
                    $left = 0L
                    foreach ($v in $r.Remaining.Values) { if ($v -gt 0) { $left += $v } }
                    $msg = "Limpeza conclu$([char]0x00ED)da! {0} liberados." -f (Format-WSSize $r.CleanupFreed)
                    if ($left -gt 1MB) { $msg += "`n`n{0} n$([char]0x00E3)o puderam ser apagados porque est$([char]0x00E3)o em uso pelo Windows ou por programas abertos. Feche os programas (ou reinicie) e limpe de novo." -f (Format-WSSize $left) }
                    Show-WSMessage -Message $msg -Title "Limpeza" | Out-Null
                    Start-WSCleanupAnalysis -Quiet
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Analisar novamente" -Icon 0xE72C -OnClick { Start-WSCleanupAnalysis }))
    [void]$actions.Children.Add((New-WSButton -Text "Limpeza de Disco do Windows" -Icon 0xEDA2 -ToolTip "Abre a ferramenta cleanmgr do Windows" -OnClick { Start-Process cleanmgr.exe }))
    [void]$bar.Children.Add($actions)
    $sync.UI.CleanupTotal = New-WSText -Text "" -Size 15 -Weight SemiBold -Brush AccentBrush -Margin '0,2,0,6'
    [void]$bar.Children.Add($sync.UI.CleanupTotal)
    [void]$Page.Toolbar.Children.Add($bar)

    $sync.Controls['cleanup'] = @{}
    $sync.CleanupLabels = @{}
    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    foreach ($t in Get-WSCleanupTargets) {
        $card = New-WSCard -Padding '14,12' -Margin '0,0,10,10'
        $g = New-Object System.Windows.Controls.Grid
        $gc0 = New-Object System.Windows.Controls.ColumnDefinition; $gc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
        $gc1 = New-Object System.Windows.Controls.ColumnDefinition; $gc1.Width = [System.Windows.GridLength]::Auto
        [void]$g.ColumnDefinitions.Add($gc0); [void]$g.ColumnDefinitions.Add($gc1)
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.IsChecked = $t.Default
        $cb.Tag = $t.Key
        $content = New-WSStack
        [void]$content.Children.Add((New-WSText -Text $t.Name -Weight SemiBold))
        [void]$content.Children.Add((New-WSText -Text $t.Description -Size 12 -Brush SubTextBrush -Wrap -Margin '0,3,0,0'))
        $cb.Content = $content
        $cb.Add_Click({ Update-WSCleanupTotal })
        [void]$g.Children.Add($cb)
        $size = New-WSText -Text "" -Size 12.5 -Weight SemiBold -Brush AccentBrush -Margin '10,0,0,0'
        $size.VerticalAlignment = 'Top'
        [System.Windows.Controls.Grid]::SetColumn($size, 1)
        [void]$g.Children.Add($size)
        $card.Child = $g
        $sync.Controls['cleanup'][$t.Key] = $cb
        $sync.CleanupLabels[$t.Key] = $size
        [void]$grid.Children.Add($card)
    }
    [void]$Page.Body.Children.Add($grid)
    Update-WSCleanupTotal
    Start-WSCleanupAnalysis
}

# --------------------------------------------------------- Inicializacao ----
function Update-WSStartupList {
    $sync.StartupList.Children.Clear()
    [void]$sync.StartupList.Children.Add((New-WSText -Text "Carregando..." -Brush SubTextBrush))
    Start-WSJob -Background -Name "Lendo programas de inicializa$([char]0x00E7)$([char]0x00E3)o" -ScriptBlock { Get-WSStartupItems } -OnComplete {
        $items = @($args[0])
        $sync.StartupList.Children.Clear()
        if ($items.Count -eq 0) {
            [void]$sync.StartupList.Children.Add((New-WSText -Text "Nenhum programa configurado para iniciar com o Windows." -Brush SubTextBrush))
            return
        }
        $enabled = @($items | Where-Object Enabled).Count
        $sync.UI.StartupSummary.Text = "$enabled de $($items.Count) programas abrem com o Windows"
        foreach ($it in $items) {
            $card = New-WSCard -Padding '16,12' -Margin '0,0,0,8'
            $g = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
            $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
            [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1); [void]$g.ColumnDefinitions.Add($c2)
            [void]$g.Children.Add((New-WSIcon -Code 0xE7E8 -Size 18 -Brush AccentBrush -Margin '0,0,14,0'))
            $text = New-WSStack
            $row = New-WSStack -Orientation Horizontal
            [void]$row.Children.Add((New-WSText -Text $it.Name -Weight SemiBold))
            [void]$row.Children.Add((New-WSBadge -Text $it.Location -Brush SubTextBrush))
            [void]$text.Children.Add($row)
            $cmd = New-WSText -Text $it.Command -Size 11.5 -Brush SubTextBrush -Trim -Margin '0,3,0,0'
            $cmd.ToolTip = $it.Command
            [void]$text.Children.Add($cmd)
            [System.Windows.Controls.Grid]::SetColumn($text, 1)
            [void]$g.Children.Add($text)
            $sw = New-Object System.Windows.Controls.CheckBox
            $sw.Style = $sync.Form.FindResource('ToggleSwitch')
            $sw.IsChecked = $it.Enabled
            $sw.Tag = $it
            $sw.VerticalAlignment = 'Center'
            $sw.Margin = '14,0,0,0'
            $sw.ToolTip = "Abrir com o Windows"
            $sw.Add_Click({
                    $item = $this.Tag
                    try {
                        Set-WSStartupItem -Approved $item.Approved -Value $item.Value -Enabled ([bool]$this.IsChecked) -Name $item.Name
                    } catch {
                        Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel alterar $($item.Name): $($_.Exception.Message)" -Level WARN
                        $this.IsChecked = -not $this.IsChecked
                    }
                })
            [System.Windows.Controls.Grid]::SetColumn($sw, 2)
            [void]$g.Children.Add($sw)
            $card.Child = $g
            [void]$sync.StartupList.Children.Add($card)
        }
    } | Out-Null
}

function Build-WSStartupPage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar lista" -Icon 0xE72C -OnClick { Update-WSStartupList }))
    [void]$actions.Children.Add((New-WSButton -Text "Gerenciador de Tarefas" -Icon 0xE9D9 -OnClick { Start-Process taskmgr.exe -ArgumentList '/0 /startup' }))
    [void]$actions.Children.Add((New-WSButton -Text "Pasta Inicializar" -Icon 0xE838 -OnClick { Start-Process explorer.exe -ArgumentList ([Environment]::GetFolderPath('Startup')) }))
    [void]$actions.Children.Add((New-WSButton -Text "Instalar Autoruns (avan$([char]0x00E7)ado)" -Icon 0xE896 -ToolTip "Ferramenta da Microsoft que mostra tudo que inicia com o Windows" -OnClick {
                Start-WSJob -Name "Instalando Autoruns" -ScriptBlock { Invoke-WSApps -Keys @('autoruns') -Action install } | Out-Null
            }))
    [void]$Page.Toolbar.Children.Add($actions)
    $sync.UI.StartupSummary = New-WSText -Text "" -Size 14 -Weight SemiBold -Brush AccentBrush -Margin '0,4,0,2'
    [void]$Page.Toolbar.Children.Add($sync.UI.StartupSummary)
    [void]$Page.Toolbar.Children.Add((New-WSText -Text "Desativar um item n$([char]0x00E3)o desinstala o programa: ele s$([char]0x00F3) deixa de abrir junto com o Windows, exatamente como no Gerenciador de Tarefas. Menos programas na inicializa$([char]0x00E7)$([char]0x00E3)o = Windows ligando mais r$([char]0x00E1)pido." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,6'))
    $sync.StartupList = New-WSStack
    [void]$Page.Body.Children.Add($sync.StartupList)
    Update-WSStartupList
}

# --------------------------------------------------------------- Reparos ----
function Build-WSRepairPage {
    param($Page)
    $body = $Page.Body
    [void]$body.Children.Add((New-WSSectionHeader -Title "Reparos do sistema" -Subtitle "Corrigem problemas comuns do Windows. A maioria pede para reiniciar no final." -Icon 0xE90F))
    $wrap = New-WSWrap
    $tiles = @(
        @{ T = "Verificar e reparar o sistema"; D = "chkdsk + DISM + SFC (10 a 30 minutos)"; I = 0xE90F; A = 'SystemRepair' },
        @{ T = "Reparar o Windows Update"; D = "Limpa o cache e reinicia os servi$([char]0x00E7)os"; I = 0xE895; A = 'WUReset' },
        @{ T = "Reparo completo do Windows Update"; D = "Inclui DISM, SFC e redefine permiss$([char]0x00F5)es"; I = 0xE895; A = 'WUResetFull' },
        @{ T = "Redefinir a rede"; D = "Winsock, TCP/IP e cache DNS"; I = 0xE968; A = 'NetReset' },
        @{ T = "Reinstalar o WinGet"; D = "Corrige o instalador de aplicativos"; I = 0xE896; A = 'Winget' },
        @{ T = "Sincronizar o rel$([char]0x00F3)gio"; D = "Usa os servidores do NTP.br"; I = 0xE823; A = 'Ntp' },
        @{ T = "Criar ponto de restaura$([char]0x00E7)$([char]0x00E3)o"; D = "C$([char]0x00F3)pia de seguran$([char]0x00E7)a das configura$([char]0x00E7)$([char]0x00F5)es"; I = 0xE777; A = 'Restore' },
        @{ T = "Restaurar o sistema"; D = "Volta para um ponto de restaura$([char]0x00E7)$([char]0x00E3)o"; I = 0xE7A7; A = 'Rstrui' },
        @{ T = "Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o"; D = "Grava o boot no disco do Windows (erros 0xc00000e9 / 0xc000000e)"; I = 0xE7E8; A = 'BootFix' },
        @{ T = "Ativar servidor SSH"; D = "Acesso remoto seguro pelo OpenSSH"; I = 0xE756; A = 'SSH' },
        @{ T = "Login autom$([char]0x00E1)tico"; D = "Autologon da Sysinternals"; I = 0xE77B; A = 'Autologon' },
        @{ T = "O&O ShutUp10++"; D = "Ajustes finos de privacidade"; I = 0xE72E; A = 'OOSU' },
        @{ T = "Relat$([char]0x00F3)rio da bateria"; D = "Sa$([char]0x00FA)de e capacidade da bateria (notebooks)"; I = 0xE83F; A = 'Battery' }
    )
    foreach ($t in $tiles) {
        [void]$wrap.Children.Add((New-WSActionTile -Title $t.T -Description $t.D -Icon $t.I -Tag $t.A -Width 300 -OnClick { Invoke-WSRepairAction -Action ([string]$this.Tag) }))
    }
    [void]$body.Children.Add($wrap)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Recursos opcionais do Windows" -Subtitle "Componentes extras que o Windows n$([char]0x00E3)o instala por padr$([char]0x00E3)o." -Icon 0xE71D))
    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    foreach ($item in Get-WSItems $sync.configs.features) {
        [void]$grid.Children.Add((New-WSCheckRow -Group features -Key $item.Key -Title $item.Value.name -Description $item.Value.description))
    }
    [void]$body.Children.Add($grid)
    Add-WSRowMarkers -Group features
    Update-WSFeatureStatus
    [void]$body.Children.Add((New-WSButton -Text "Instalar recursos selecionados" -Icon 0xE896 -Kind Primary -Margin '0,4,0,8' -OnClick {
                $keys = Get-WSChecked -Group features
                if ($keys.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um recurso." | Out-Null; return }
                Start-WSJob -Name "Instalando recursos do Windows" -Arguments @{ Keys = [string[]]$keys } -ScriptBlock { param($Keys) Install-WSFeatures -Keys $Keys } -OnComplete {
                    if ($sync.LastJobCancelled) { return }
                    Show-WSMessage -Message "Recursos configurados. Reinicie o computador para concluir." -Title "Recursos" | Out-Null
                } | Out-Null
            }))
    $body.Children[$body.Children.Count - 1].HorizontalAlignment = 'Left'

    [void]$body.Children.Add((New-WSSectionHeader -Title "Pain$([char]0x00E9)is cl$([char]0x00E1)ssicos" -Subtitle "Atalhos para as configura$([char]0x00E7)$([char]0x00F5)es antigas do Windows." -Icon 0xE713))
    $panels = New-WSWrap
    foreach ($item in Get-WSItems $sync.configs.panels) {
        $code = [int][char]([string]$item.Value.icon)[0]
        [void]$panels.Children.Add((New-WSButton -Text $item.Value.name -Icon $code -Tag $item.Value.command -OnClick {
                    $cmd = [string]$this.Tag
                    try {
                        if ($cmd -like 'Start-Process*') { & ([scriptblock]::Create($cmd)) } else { Start-Process $cmd }
                    } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel abrir: $cmd" -Level WARN }
                }))
    }
    [void]$body.Children.Add($panels)
}

function Start-WSBootRepair {
    $lay = $null
    try { $lay = Get-WSBootLayout } catch { }
    $where = if ($lay) { "Windows no disco $($lay.WindowsDisk) ($($lay.WindowsDiskName)); inicializa$([char]0x00E7)$([char]0x00E3)o atual no disco $($lay.BootDisk) ($($lay.BootDiskName)); modo " + $(if ($lay.Uefi) { 'UEFI' } else { 'Legacy' }) + "." } else { '' }
    if (-not (Confirm-WSAction -Message "Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o grava os arquivos de boot no pr$([char]0x00F3)prio disco do Windows (bcdboot), para o PC ligar mesmo que outro disco falhe ou seja removido. Resolve os erros 0xc00000e9 e 0xc000000e causados por boot em outro disco.`n`n$where`n`nContinuar?" -Title "Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o")) { return }
    Start-WSJob -Name "Corrigindo a inicializa$([char]0x00E7)$([char]0x00E3)o" -ScriptBlock { New-WSRestorePoint -Description "Antes de corrigir a inicializa$([char]0x00E7)$([char]0x00E3)o (WINSPEED)"; Repair-WSBoot } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['BootFixed'] })[-1]
        if (-not $r) { return }
        if ($r.NeedShrink) {
            if (Confirm-WSAction -Message (($r.Steps -join "`n") + "`n`nO WINSPEED pode encolher o $env:SystemDrive em 500 MB e criar a parti$([char]0x00E7)$([char]0x00E3)o EFI. Seus arquivos n$([char]0x00E3)o s$([char]0x00E3)o apagados. Continuar?") -Title "Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o") {
                Start-WSJob -Name "Criando a parti$([char]0x00E7)$([char]0x00E3)o de inicializa$([char]0x00E7)$([char]0x00E3)o" -ScriptBlock { Repair-WSBoot -AllowShrink } -OnComplete {
                    $r2 = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['BootFixed'] })[-1]
                    if ($r2) { Show-WSMessage -Message (($r2.Steps | ForEach-Object { "- $_" }) -join "`n") -Title "Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o" | Out-Null }
                } | Out-Null
            }
            return
        }
        Show-WSMessage -Message (($r.Steps | ForEach-Object { "- $_" }) -join "`n") -Title "Corrigir inicializa$([char]0x00E7)$([char]0x00E3)o" -Icon $(if ($r.BootFixed) { 'Information' } else { 'Warning' }) | Out-Null
    } | Out-Null
}

function Invoke-WSRepairAction {
    param([string]$Action)
    switch ($Action) {
        'BootFix' { Start-WSBootRepair }
        'SystemRepair' {
            if (Confirm-WSAction -Message "O reparo pode levar de 10 a 30 minutos. Deseja come$([char]0x00E7)ar agora?" -Title "Reparar o sistema") {
                Start-WSJob -Name "Reparando o sistema" -ScriptBlock { Invoke-WSSystemRepair } | Out-Null
            }
        }
        'WUReset' { Start-WSJob -Name "Reparando o Windows Update" -ScriptBlock { Reset-WSWindowsUpdate } | Out-Null }
        'WUResetFull' {
            if (Confirm-WSAction -Message "O reparo completo inclui DISM e SFC e pode levar mais de 30 minutos. Continuar?" -Title "Reparo completo") {
                Start-WSJob -Name "Reparo completo do Windows Update" -ScriptBlock { Reset-WSWindowsUpdate -Aggressive } | Out-Null
            }
        }
        'NetReset' {
            if (Confirm-WSAction -Message "A rede ser$([char]0x00E1) redefinida e ser$([char]0x00E1) necess$([char]0x00E1)rio reiniciar o computador. Continuar?" -Title "Redefinir a rede") {
                Start-WSJob -Name "Redefinindo a rede" -ScriptBlock { Reset-WSNetwork } | Out-Null
            }
        }
        'Winget' { Start-WSJob -Name "Reinstalando o WinGet" -ScriptBlock { Install-WSWinget -Force } | Out-Null }
        'Ntp' { Start-WSJob -Name "Sincronizando o rel$([char]0x00F3)gio" -ScriptBlock { Set-WSNtpPool } | Out-Null }
        'Restore' { Start-WSJob -Name "Criando ponto de restaura$([char]0x00E7)$([char]0x00E3)o" -ScriptBlock { New-WSRestorePoint -Description 'WINSPEED - manual' } | Out-Null }
        'Rstrui' { Start-Process rstrui.exe }
        'SSH' { Start-WSJob -Name "Ativando o servidor SSH" -ScriptBlock { Enable-WSSSHServer } | Out-Null }
        'Autologon' { Start-WSJob -Name "Abrindo o Autologon" -ScriptBlock { Start-WSExternalTool -Tool Autologon } | Out-Null }
        'OOSU' { Start-WSJob -Name "Abrindo o O&O ShutUp10++" -ScriptBlock { Start-WSExternalTool -Tool OOSU } | Out-Null }
        'Battery' { Start-WSJob -Name "Gerando relat$([char]0x00F3)rio da bateria" -ScriptBlock { New-WSReport -Type Battery } | Out-Null }
    }
}

# ---------------------------------------------------------- Atualizacoes ----
function New-WSChoiceCard {
    param([string]$Title, [string]$Badge, [string]$BadgeBrush = 'AccentBrush', [string]$Text, [int]$Icon, [string]$IconBrush = 'AccentBrush', $Button)
    $card = New-WSCard -Padding '20' -Margin '0,0,12,12'
    $s = New-WSStack
    $head = New-WSWrap
    [void]$head.Children.Add((New-WSIcon -Code $Icon -Size 22 -Brush $IconBrush -Margin '0,0,12,4'))
    [void]$head.Children.Add((New-WSText -Text $Title -Size 16 -Weight SemiBold -Margin '0,0,0,4'))
    if ($Badge) { [void]$head.Children.Add((New-WSBadge -Text $Badge -Brush $BadgeBrush)) }
    [void]$s.Children.Add($head)
    [void]$s.Children.Add((New-WSText -Text $Text -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,12,0,16'))
    $Button.HorizontalAlignment = 'Left'
    [void]$s.Children.Add($Button)
    $card.Child = $s
    return $card
}

function Build-WSUpdatesPage {
    param($Page)
    $body = $Page.Body
    $grid = New-WSUniformGrid -Columns 3 -MinItemWidth 230
    $b1 = New-WSButton -Text "Usar o padr$([char]0x00E3)o" -Icon 0xE777 -OnClick {
        Start-WSJob -Name "Restaurando o Windows Update" -ScriptBlock { Set-WSUpdates -Mode Default } | Out-Null
    }
    $b2 = New-WSButton -Text "Aplicar recomendado" -Icon 0xE73E -Kind Primary -OnClick {
        Start-WSJob -Name "Configurando o Windows Update" -ScriptBlock { Set-WSUpdates -Mode Security } | Out-Null
    }
    $b3 = New-WSButton -Text "Desativar" -Icon 0xE711 -Kind Danger -OnClick {
        $msg = "Desativar o Windows Update interrompe as corre$([char]0x00E7)$([char]0x00F5)es de seguran$([char]0x00E7)a e deixa o computador vulner$([char]0x00E1)vel. Os arquivos de atualiza$([char]0x00E7)$([char]0x00E3)o baixados tamb$([char]0x00E9)m ser$([char]0x00E3)o apagados.`n`nTem certeza?"
        if ((Show-WSMessage -Message $msg -Title "Desativar o Windows Update" -Buttons YesNo -Icon Warning) -eq 'Yes') {
            Start-WSJob -Name "Desativando o Windows Update" -ScriptBlock { Set-WSUpdates -Mode Disable } | Out-Null
        }
    }
    [void]$grid.Children.Add((New-WSChoiceCard -Title "Padr$([char]0x00E3)o" -Icon 0xE895 -Button $b1 -Text "Restaura todas as configura$([char]0x00E7)$([char]0x00F5)es originais do Windows Update: atualiza$([char]0x00E7)$([char]0x00F5)es, drivers e recursos chegam assim que a Microsoft libera."))
    [void]$grid.Children.Add((New-WSChoiceCard -Title "Recomendado" -Badge "Melhor escolha" -BadgeBrush SuccessBrush -Icon 0xE72E -IconBrush SuccessBrush -Button $b2 -Text "Corre$([char]0x00E7)$([char]0x00F5)es de seguran$([char]0x00E7)a continuam chegando (com 4 dias de espera). Atualiza$([char]0x00E7)$([char]0x00F5)es grandes de recursos ficam adiadas por 1 ano e o Windows Update deixa de trocar seus drivers."))
    [void]$grid.Children.Add((New-WSChoiceCard -Title "Desativado" -Badge "N$([char]0x00E3)o recomendado" -BadgeBrush DangerBrush -Icon 0xE7BA -IconBrush DangerBrush -Button $b3 -Text "Desliga completamente o Windows Update. Use apenas em situa$([char]0x00E7)$([char]0x00F5)es espec$([char]0x00ED)ficas, como m$([char]0x00E1)quinas offline. Seu PC deixa de receber corre$([char]0x00E7)$([char]0x00F5)es de seguran$([char]0x00E7)a."))
    [void]$body.Children.Add($grid)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Atualiza$([char]0x00E7)$([char]0x00F5)es pendentes" -Subtitle "Escolha o que instalar. Corretivas fora de banda (OOB), que a Microsoft solta para consertar problemas de atualiza$([char]0x00E7)$([char]0x00F5)es anteriores, v$([char]0x00EA)m primeiro e s$([char]0x00E3)o instaladas antes das outras. Ocultar bloqueia a atualiza$([char]0x00E7)$([char]0x00E3)o: o Windows n$([char]0x00E3)o instala sozinho." -Icon 0xE895))
    $ub = New-WSWrap
    [void]$ub.Children.Add((New-WSButton -Text "Procurar atualiza$([char]0x00E7)$([char]0x00F5)es" -Icon 0xE72C -OnClick { Update-WSPendingUpdateList }))
    $sync.UI.UpdInstall = New-WSButton -Text "Instalar selecionadas" -Icon 0xE896 -Kind Primary -OnClick { Start-WSInstallSelectedUpdates }
    $sync.UI.UpdHide = New-WSButton -Text "Ocultar (bloquear) selecionadas" -Icon 0xE8F8 -OnClick { Start-WSHideUpdates -Hidden $true }
    $sync.UI.UpdShow = New-WSButton -Text "Liberar ocultas selecionadas" -Icon 0xE7B3 -OnClick { Start-WSHideUpdates -Hidden $false }
    foreach ($b in $sync.UI.UpdInstall, $sync.UI.UpdHide, $sync.UI.UpdShow) { $b.Visibility = 'Collapsed'; [void]$ub.Children.Add($b) }
    [void]$body.Children.Add($ub)
    $sync.UI.UpdList = New-WSStack -Margin '0,4,0,0'
    [void]$sync.UI.UpdList.Children.Add((New-WSListRow -Icon 0xE895 -Title "Ainda n$([char]0x00E3)o verificado" -Detail "Clique em Procurar atualiza$([char]0x00E7)$([char]0x00F5)es. Leva de 1 a 3 minutos."))
    [void]$body.Children.Add($sync.UI.UpdList)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Ferramentas" -Icon 0xE90F))
    $wrap = New-WSWrap
    [void]$wrap.Children.Add((New-WSActionTile -Title "Abrir o Windows Update" -Description "Verificar atualiza$([char]0x00E7)$([char]0x00F5)es agora" -Icon 0xE895 -Width 300 -OnClick { Start-Process 'ms-settings:windowsupdate' }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Hist$([char]0x00F3)rico de atualiza$([char]0x00E7)$([char]0x00F5)es" -Description "Ver e desinstalar atualiza$([char]0x00E7)$([char]0x00F5)es" -Icon 0xE81C -Width 300 -OnClick { Start-Process 'ms-settings:windowsupdate-history' }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Reparar o Windows Update" -Description "Quando as atualiza$([char]0x00E7)$([char]0x00F5)es falham ou travam" -Icon 0xE90F -Width 300 -OnClick { Invoke-WSRepairAction -Action WUReset }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Atualizar todos os apps" -Description "Atualiza programas com o WinGet" -Icon 0xE896 -Width 300 -OnClick {
                Start-WSJob -Name "Atualizando todos os aplicativos" -Arguments @{ Manager = $sync.PackageManager } -ScriptBlock { param($Manager) Update-WSAllApps -Manager $Manager } | Out-Null
            }))
    [void]$body.Children.Add($wrap)
}

function Update-WSPendingUpdateList {
    $h = $sync.UI.UpdList
    $h.Children.Clear()
    [void]$h.Children.Add((New-WSListRow -Icon 0xE895 -Title "Procurando no Windows Update..." -Detail "Isso costuma levar de 1 a 3 minutos."))
    foreach ($b in $sync.UI.UpdInstall, $sync.UI.UpdHide, $sync.UI.UpdShow) { $b.Visibility = 'Collapsed' }
    Start-WSJob -Background -Name "Procurando atualiza$([char]0x00E7)$([char]0x00F5)es do Windows" -ScriptBlock { @(Get-WSPendingUpdates) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Kind'] })
        $h = $sync.UI.UpdList
        $h.Children.Clear()
        $sync.Controls['winupd'] = @{}
        $sync.WinUpdList = $list
        if ($list.Count -eq 0) {
            [void]$h.Children.Add((New-WSListRow -Icon 0xE73E -IconBrush SuccessBrush -Title "Nenhuma atualiza$([char]0x00E7)$([char]0x00E3)o pendente" -Detail "O Windows est$([char]0x00E1) em dia com o que a Microsoft liberou para este PC."))
            return
        }
        foreach ($u in $list) {
            $badge = switch ($u.Kind) { 'OOB' { "Corretiva (fora de banda)" } 'Security' { "Seguran$([char]0x00E7)a / cumulativa" } 'Preview' { "Pr$([char]0x00E9)via opcional" } 'Definition' { "Antiv$([char]0x00ED)rus" } default { "Outra" } }
            $bb = switch ($u.Kind) { 'OOB' { 'SuccessBrush' } 'Security' { 'AccentBrush' } 'Preview' { 'WarningBrush' } default { 'SubTextBrush' } }
            if ($u.Hidden) { $badge = "Oculta (bloqueada)"; $bb = 'DangerBrush' }
            $desc = @($u.KB, $u.Date, $(if ($u.SizeMB) { "$($u.SizeMB) MB" }), $(if ($u.Reboot) { "pede rein$([char]0x00ED)cio" }), $(if ($u.Kind -eq 'OOB') { "conserta problemas de atualiza$([char]0x00E7)$([char]0x00F5)es anteriores: instale primeiro" }), $(if ($u.Kind -eq 'Preview') { "vers$([char]0x00E3)o de teste do pr$([char]0x00F3)ximo m$([char]0x00EA)s: s$([char]0x00F3) instale se precisar de uma corre$([char]0x00E7)$([char]0x00E3)o dela" })) | Where-Object { $_ }
            $row = New-WSCheckRow -Group winupd -Key $u.Id -Title $u.Title -Description ($desc -join '  |  ') -Badge $badge -BadgeBrush $bb -Margin '0,0,0,8'
            $sync.Controls['winupd'][$u.Id].IsChecked = (-not $u.Hidden) -and $u.Kind -in 'OOB', 'Security', 'Definition'
            [void]$h.Children.Add($row)
        }
        foreach ($b in $sync.UI.UpdInstall, $sync.UI.UpdHide) { $b.Visibility = 'Visible' }
        if (@($list | Where-Object Hidden).Count) { $sync.UI.UpdShow.Visibility = 'Visible' }
    } | Out-Null
}

function Get-WSCheckedUpdates {
    param([bool]$Hidden)
    @($sync.WinUpdList | Where-Object { $_.Hidden -eq $Hidden -and $sync.Controls['winupd'][$_.Id].IsChecked })
}

function Start-WSInstallSelectedUpdates {
    $sel = @(Get-WSCheckedUpdates -Hidden $false) + @(Get-WSCheckedUpdates -Hidden $true)
    if ($sel.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos uma atualiza$([char]0x00E7)$([char]0x00E3)o." | Out-Null; return }
    $names = ($sel | Sort-Object Priority | ForEach-Object { "  - $($_.KB) $($_.Title)" }) -join "`n"
    if (-not (Confirm-WSAction -Message "Instalar, nesta ordem (corretivas primeiro):`n`n$names`n`nUm ponto de restaura$([char]0x00E7)$([char]0x00E3)o $([char]0x00E9) criado antes. Continuar?" -Title "Instalar atualiza$([char]0x00E7)$([char]0x00F5)es")) { return }
    Start-WSJob -Name "Instalando $($sel.Count) atualiza$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es) do Windows" -Arguments @{ Ids = [string[]]@($sel | ForEach-Object Id) } -ScriptBlock {
        param($Ids)
        New-WSRestorePoint -Description 'WINSPEED - antes de atualizar o Windows'
        Install-WSSelectedUpdates -Ids $Ids
    } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Failed'] })[-1]
        if ($r) {
            $msg = "$($r.Installed) de $($r.Total) atualiza$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es) instaladas."
            if ($r.Failed.Count) { $msg += "`n`nFalharam:`n" + (($r.Failed | ForEach-Object { "  - $_" }) -join "`n") + "`n`nUse Reparar o Windows Update e tente de novo." }
            if ($r.Reboot) { $msg += "`n`nReinicie o computador para concluir." }
            Show-WSMessage -Message $msg -Title "Instalar atualiza$([char]0x00E7)$([char]0x00F5)es" | Out-Null
        }
        Update-WSPendingUpdateList
    } | Out-Null
}

function Start-WSHideUpdates {
    param([bool]$Hidden)
    $sel = @(Get-WSCheckedUpdates -Hidden (-not $Hidden))
    if ($sel.Count -eq 0) { Show-WSMessage -Message $(if ($Hidden) { "Selecione as atualiza$([char]0x00E7)$([char]0x00F5)es que quer bloquear." } else { "Selecione as atualiza$([char]0x00E7)$([char]0x00F5)es ocultas que quer liberar." }) | Out-Null; return }
    if ($Hidden -and @($sel | Where-Object { $_.Kind -in 'OOB', 'Security' }).Count) {
        if (-not (Confirm-WSAction -Message "Voc$([char]0x00EA) est$([char]0x00E1) bloqueando atualiza$([char]0x00E7)$([char]0x00F5)es de seguran$([char]0x00E7)a ou corretivas. Fa$([char]0x00E7)a isso s$([char]0x00F3) se uma delas estiver causando problema, e libere quando a Microsoft publicar a corre$([char]0x00E7)$([char]0x00E3)o.`n`nContinuar?" -Title "Ocultar atualiza$([char]0x00E7)$([char]0x00F5)es")) { return }
    }
    Start-WSJob -Name $(if ($Hidden) { "Bloqueando atualiza$([char]0x00E7)$([char]0x00F5)es" } else { "Liberando atualiza$([char]0x00E7)$([char]0x00F5)es" }) -Arguments @{ Ids = [string[]]@($sel | ForEach-Object Id); H = $Hidden } -ScriptBlock { param($Ids, $H) Set-WSUpdateHidden -Ids $Ids -Hidden $H } -OnComplete { Update-WSPendingUpdateList } | Out-Null
}

# ------------------------------------------------- Teste de velocidade ----
function ConvertTo-WSGaugeFraction {
    # Escala igual a do teste do Windows: 0, 1, 5, 10, 50, 100, 500, 1000 Mbps em distancias iguais
    param([double]$Mbps)
    $ticks = 0, 1, 5, 10, 50, 100, 500, 1000
    if ($Mbps -le 0) { return 0 }
    if ($Mbps -ge 1000) { return 1 }
    for ($i = 1; $i -lt $ticks.Count; $i++) {
        if ($Mbps -le $ticks[$i]) {
            $a = $ticks[$i - 1]; $b = $ticks[$i]
            $f = if ($a -eq 0) { $Mbps / $b } else { [Math]::Log($Mbps / $a) / [Math]::Log($b / $a) }
            return (($i - 1) + $f) / ($ticks.Count - 1)
        }
    }
    return 1
}

function Get-WSGaugePoint {
    param([double]$Fraction, [double]$Radius, [double]$Cx = 150, [double]$Cy = 140)
    $a = [Math]::PI * (1 - $Fraction)
    return New-Object System.Windows.Point(($Cx + $Radius * [Math]::Cos($a)), ($Cy - $Radius * [Math]::Sin($a)))
}

function Set-WSGaugeValue {
    param([double]$Mbps)
    $f = [Math]::Max(0.001, (ConvertTo-WSGaugeFraction -Mbps $Mbps))
    $fig = New-Object System.Windows.Media.PathFigure
    $fig.StartPoint = Get-WSGaugePoint -Fraction 0 -Radius 118
    $seg = New-Object System.Windows.Media.ArcSegment((Get-WSGaugePoint -Fraction $f -Radius 118), (New-Object System.Windows.Size(118, 118)), 0, $false, [System.Windows.Media.SweepDirection]::Clockwise, $true)
    [void]$fig.Segments.Add($seg)
    $geo = New-Object System.Windows.Media.PathGeometry
    [void]$geo.Figures.Add($fig)
    $sync.UI.SpeedArc.Data = $geo
}

function New-WSSpeedTestPanel {
    $panel = New-Object System.Windows.Controls.Border
    $panel.CornerRadius = 12; $panel.Padding = '16,12'; $panel.Width = 340; $panel.VerticalAlignment = 'Top'
    $panel.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'InputBrush')
    $st = New-WSStack
    [void]$st.Children.Add((New-WSText -Text "Teste de velocidade da internet" -Weight SemiBold))
    $cv = New-Object System.Windows.Controls.Canvas
    $cv.Width = 300; $cv.Height = 165; $cv.Margin = '0,6,0,0'; $cv.HorizontalAlignment = 'Center'
    # Arco de fundo
    $bg = New-Object System.Windows.Shapes.Path
    $bg.StrokeThickness = 16; $bg.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'AccentSoftBrush')
    $fig = New-Object System.Windows.Media.PathFigure; $fig.StartPoint = Get-WSGaugePoint -Fraction 0 -Radius 118
    [void]$fig.Segments.Add((New-Object System.Windows.Media.ArcSegment((Get-WSGaugePoint -Fraction 1 -Radius 118), (New-Object System.Windows.Size(118, 118)), 0, $false, [System.Windows.Media.SweepDirection]::Clockwise, $true)))
    $g = New-Object System.Windows.Media.PathGeometry; [void]$g.Figures.Add($fig); $bg.Data = $g
    [void]$cv.Children.Add($bg)
    $sync.UI.SpeedArc = New-Object System.Windows.Shapes.Path
    $sync.UI.SpeedArc.StrokeThickness = 16; $sync.UI.SpeedArc.StrokeStartLineCap = 'Round'; $sync.UI.SpeedArc.StrokeEndLineCap = 'Round'
    $sync.UI.SpeedArc.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'AccentBrush')
    [void]$cv.Children.Add($sync.UI.SpeedArc)
    # Marcas da escala
    $ticks = 0, 1, 5, 10, 50, 100, 500, 1000
    for ($i = 0; $i -lt $ticks.Count; $i++) {
        $pt = Get-WSGaugePoint -Fraction ($i / ($ticks.Count - 1)) -Radius 92
        $t = New-WSText -Text ("{0:N0}" -f $ticks[$i]) -Size 10.5 -Brush SubTextBrush
        $t.Width = 40; $t.TextAlignment = 'Center'
        [System.Windows.Controls.Canvas]::SetLeft($t, $pt.X - 20); [System.Windows.Controls.Canvas]::SetTop($t, $pt.Y - 8)
        [void]$cv.Children.Add($t)
    }
    # Centro: valor ao vivo e botao
    $center = New-WSStack
    $center.Width = 150
    $sync.UI.SpeedValue = New-WSText -Text "" -Size 24 -Weight Bold
    $sync.UI.SpeedValue.TextAlignment = 'Center'; $sync.UI.SpeedValue.HorizontalAlignment = 'Center'
    $sync.UI.SpeedPhase = New-WSText -Text "" -Size 11 -Brush SubTextBrush
    $sync.UI.SpeedPhase.HorizontalAlignment = 'Center'
    $sync.UI.SpeedStart = New-WSButton -Text "Iniciar" -Kind Primary -Margin '0,4,0,0' -OnClick { Start-WSSpeedTest }
    $sync.UI.SpeedStart.HorizontalAlignment = 'Center'
    [void]$center.Children.Add($sync.UI.SpeedValue)
    [void]$center.Children.Add($sync.UI.SpeedPhase)
    [void]$center.Children.Add($sync.UI.SpeedStart)
    [System.Windows.Controls.Canvas]::SetLeft($center, 75); [System.Windows.Controls.Canvas]::SetTop($center, 78)
    [void]$cv.Children.Add($center)
    [void]$st.Children.Add($cv)
    # Resultados
    $res = New-WSUniformGrid -Columns 3 -MinItemWidth 90
    foreach ($k in @(@('Ping', "Ping"), @('Down', "Baixar"), @('Up', "Carregar"))) {
        $c = New-WSStack -Margin '0,4,0,0'
        [void]$c.Children.Add((New-WSText -Text $k[1] -Size 11.5 -Brush SubTextBrush))
        $v = New-WSText -Text "--" -Size 15 -Weight SemiBold
        [void]$c.Children.Add($v)
        $sync.UI["Speed$($k[0])"] = $v
        [void]$res.Children.Add($c)
    }
    [void]$st.Children.Add($res)
    # Escolha do servidor
    $srow = New-WSStack -Orientation Horizontal -Margin '0,8,0,0'
    [void]$srow.Children.Add((New-WSText -Text "Servidor:" -Size 11.5 -Brush SubTextBrush -Margin '0,4,8,0'))
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Width = 210; $cb.FontSize = 11.5
    foreach ($t in @("Autom$([char]0x00E1)tico (menor ping, Speedtest)", "Cloudflare")) { [void]$cb.Items.Add($t) }
    $cb.SelectedIndex = 0
    $sync.UI.SpeedServer = $cb
    $sync.SpeedServers = @()
    $cb.Add_DropDownOpened({ if (-not $sync.SpeedServersLoaded -and -not $sync.SpeedServersLoading -and (Test-WSSpeedConsent)) { Update-WSSpeedServerList } })
    [void]$srow.Children.Add($cb)
    [void]$st.Children.Add($srow)
    $sync.UI.SpeedNote = New-WSText -Text "Usa o Speedtest oficial (Ookla), o mesmo do speedtest.net, no servidor de menor ping. Gasta cerca de 100 a 500 MB." -Size 10.5 -Brush SubTextBrush -Wrap -Margin '0,6,0,0'
    [void]$st.Children.Add($sync.UI.SpeedNote)
    $panel.Child = $st
    Set-WSGaugeValue -Mbps 0
    return $panel
}

function Test-WSSpeedConsent {
    $f = Join-Path $sync.dir 'speedtest\licenca-aceita.txt'
    if (Test-Path $f) { return $true }
    $ok = Confirm-WSAction -Message "O teste usa o Speedtest CLI oficial da Ookla (o mesmo do site speedtest.net), que escolhe o servidor mais pr$([char]0x00F3)ximo e d$([char]0x00E1) resultados iguais aos do site.`n`nEle $([char]0x00E9) gratuito para uso pessoal e n$([char]0x00E3)o comercial, de acordo com a licen$([char]0x00E7)a e a pol$([char]0x00ED)tica de privacidade da Ookla (speedtest.net/about/eula e speedtest.net/about/privacy). O resultado do teste $([char]0x00E9) enviado para a Ookla.`n`nAceitar e usar o Speedtest? (Se n$([char]0x00E3)o, o teste usa os servidores da Cloudflare.)" -Title "Teste de velocidade"
    if ($ok) {
        New-Item -Path (Split-Path $f) -ItemType Directory -Force | Out-Null
        Set-Content -Path $f -Value (Get-Date).ToString('dd/MM/yyyy HH:mm') -Encoding UTF8
    } else { $sync.UI.SpeedServer.SelectedIndex = 1 }
    return $ok
}

function Update-WSSpeedServerList {
    $sync.SpeedServersLoading = $true
    Start-WSJob -Background -Name "Listando servidores do Speedtest" -ScriptBlock { Get-WSSpeedServers } -OnComplete {
        $sync.SpeedServersLoading = $false
        $list = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Id'] })
        if (-not $list.Count) { return }
        $sync.SpeedServersLoaded = $true
        $sync.SpeedServers = $list
        $cb = $sync.UI.SpeedServer
        $sel = $cb.SelectedIndex
        while ($cb.Items.Count -gt 2) { $cb.Items.RemoveAt(2) }
        foreach ($s in $list) { [void]$cb.Items.Add($s.Name) }
        $cb.SelectedIndex = [Math]::Max(0, $sel)
    } | Out-Null
}

function Start-WSSpeedTest {
    if ($sync.SpeedRunning) { return }
    $idx = $sync.UI.SpeedServer.SelectedIndex
    $engine = 'auto'; $server = 0
    if ($idx -eq 1) { $engine = 'cloudflare' }
    elseif ($idx -ge 2) { $server = [int]$sync.SpeedServers[$idx - 2].Id; $engine = 'ookla' }
    if ($engine -ne 'cloudflare' -and -not (Test-WSSpeedConsent)) { $engine = 'cloudflare' }
    $sync.SpeedRunning = $true
    $sync.UI.SpeedStart.Visibility = 'Collapsed'
    foreach ($k in 'Ping', 'Down', 'Up') { $sync.UI["Speed$k"].Text = "--" }
    $sync.UI.SpeedPhase.Text = "conectando..."
    Start-WSJob -Background -Name "Teste de velocidade" -Arguments @{ E = $engine; S = $server } -ScriptBlock { param($E, $S) Invoke-WSSpeedTest -Engine $E -ServerId $S } -OnComplete {
        $sync.SpeedRunning = $false
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Down'] })[-1]
        $sync.UI.SpeedStart.Visibility = 'Visible'
        Set-WSButtonText -Button $sync.UI.SpeedStart -Text "Testar de novo"
        if (-not $r) { $sync.UI.SpeedPhase.Text = "falhou: sem conex$([char]0x00E3)o"; $sync.UI.SpeedValue.Text = ""; Set-WSGaugeValue -Mbps 0; return }
        $sync.UI.SpeedPing.Text = "$($r.Ping) ms"
        $sync.UI.SpeedDown.Text = "$($r.Down) Mbps"
        $sync.UI.SpeedUp.Text = "$($r.Up) Mbps"
        $sync.UI.SpeedValue.Text = "$($r.Down)"
        $sync.UI.SpeedPhase.Text = "Mbps (download)"
        $sync.UI.SpeedNote.Text = "Servidor: $($r.Server)" + $(if ($r.Isp) { "  |  Provedor: $($r.Isp)" } else { '' }) + "  |  Varia$([char]0x00E7)$([char]0x00E3)o do ping (jitter): $($r.Jitter) ms"
        $sync.SpeedResultUrl = $r.Url
        Set-WSGaugeValue -Mbps $r.Down
    } | Out-Null
}

function Update-WSSpeedGauge {
    # Chamado pelo relogio da interface enquanto o teste roda
    if (-not $sync.SpeedRunning) { return }
    if (-not ([System.Management.Automation.PSTypeName]'WSNative.Speed').Type) { return }
    $phase = [WSNative.Speed]::Phase
    switch ($phase) {
        'ping' { $sync.UI.SpeedPhase.Text = "medindo o ping..."; $sync.UI.SpeedValue.Text = "" }
        'download' {
            $v = [WSNative.Speed]::Current
            $sync.UI.SpeedPing.Text = "$([Math]::Round([WSNative.Speed]::Ping)) ms"
            $sync.UI.SpeedValue.Text = "{0:N1}" -f $v; $sync.UI.SpeedPhase.Text = "Mbps (baixando)"; Set-WSGaugeValue -Mbps $v
        }
        'upload' {
            $v = [WSNative.Speed]::Current
            $sync.UI.SpeedDown.Text = "{0:N1} Mbps" -f [WSNative.Speed]::Down
            $sync.UI.SpeedValue.Text = "{0:N1}" -f $v; $sync.UI.SpeedPhase.Text = "Mbps (enviando)"; Set-WSGaugeValue -Mbps $v
        }
    }
}

# --------------------------------------------------------- Rede e energia ----
function Update-WSNetAdapterList {
    Start-WSJob -Background -Name "Lendo as placas de rede" -ScriptBlock { @(Get-WSNetAdapters); Test-Path (Get-WSNetBackupPath) } -OnComplete {
        $all = @($args[0])
        $optimized = [bool]($all | Where-Object { $_ -is [bool] } | Select-Object -Last 1)
        $list = @($all | Where-Object { $_ -and $_.PSObject.Properties['Type'] })
        $h = $sync.UI.NetAdapters
        $h.Children.Clear()
        if ($list.Count -eq 0) { [void]$h.Children.Add((New-WSText -Text "Nenhuma placa de rede f$([char]0x00ED)sica encontrada." -Brush SubTextBrush)); return }
        foreach ($a in $list) {
            $row = New-WSWrap -Margin '0,0,0,6'
            $icon = if ($a.Type -eq 'Wi-Fi') { 0xE701 } else { 0xE839 }
            [void]$row.Children.Add((New-WSIcon -Code $icon -Size 16 -Brush $(if ($a.Up) { 'AccentBrush' } else { 'SubTextBrush' }) -Margin '0,0,10,0'))
            [void]$row.Children.Add((New-WSText -Text "$($a.Name)" -Weight SemiBold -Margin '0,0,8,0'))
            [void]$row.Children.Add((New-WSText -Text "$($a.Description)  |  $($a.Type)  |  $($a.Status)$(if ($a.Up) { "  |  $($a.Speed)" })" -Size 12 -Brush SubTextBrush))
            [void]$h.Children.Add($row)
        }
        if ($optimized) {
            $b = New-WSBadge -Text "Otimizada pelo WINSPEED" -Brush SuccessBrush
            $b.HorizontalAlignment = 'Left'; $b.Margin = '0,4,0,0'
            [void]$h.Children.Add($b)
        }
    } | Out-Null
}

function Build-WSNetworkPage {
    param($Page)
    $body = $Page.Body
    [void]$body.Children.Add((New-WSSectionHeader -Title "Servidor DNS" -Subtitle "Um DNS mais r$([char]0x00E1)pido acelera a abertura de sites. Alguns tamb$([char]0x00E9)m bloqueiam an$([char]0x00FA)ncios e sites maliciosos. Quando o Windows permite, o DNS criptografado (DoH) $([char]0x00E9) ativado." -Icon 0xE774))
    $card = New-WSCard
    $s = New-WSStack
    $row = New-WSWrap
    $combo = New-Object System.Windows.Controls.ComboBox
    $combo.Width = 320
    $combo.Margin = '0,0,10,8'
    $sync.DnsKeys = New-Object System.Collections.ArrayList
    [void]$combo.Items.Add("Autom$([char]0x00E1)tico (do provedor de internet)")
    [void]$sync.DnsKeys.Add('DHCP')
    foreach ($item in Get-WSItems $sync.configs.dns) {
        [void]$combo.Items.Add("$($item.Value.name) - $($item.Value.Primary)")
        [void]$sync.DnsKeys.Add($item.Key)
    }
    $combo.SelectedIndex = 0
    $sync.UI.DnsCombo = $combo
    [void]$row.Children.Add($combo)
    [void]$row.Children.Add((New-WSButton -Text "Aplicar DNS" -Icon 0xE73E -Kind Primary -OnClick {
                $key = $sync.DnsKeys[$sync.UI.DnsCombo.SelectedIndex]
                Start-WSJob -Name "Alterando o DNS" -Arguments @{ Provider = $key } -ScriptBlock { param($Provider) Set-WSDNS -Provider $Provider } | Out-Null
            }))
    [void]$row.Children.Add((New-WSButton -Text "Cloudflare + dom$([char]0x00ED)nios internos" -Icon 0xE968 -ToolTip "Cloudflare para a internet e os DNS do provedor s$([char]0x00F3) para os dom$([char]0x00ED)nios internos (intranet)" -OnClick { Start-WSSplitDns }))
    [void]$row.Children.Add((New-WSButton -Text "Testar velocidade dos DNS" -Icon 0xEC4A -OnClick {
                $sync.DnsResults.Children.Clear()
                [void]$sync.DnsResults.Children.Add((New-WSText -Text "Testando..." -Brush SubTextBrush))
                Start-WSJob -Name "Testando servidores DNS" -ScriptBlock { Test-WSDNSLatency } -OnComplete {
                    $res = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Ms'] })
                    $sync.DnsResults.Children.Clear()
                    $cur = $res | Where-Object Key -eq 'DHCP' | Sort-Object Ms | Select-Object -First 1
                    $best = $res | Select-Object -First 1
                    if ($cur -and $best -and $best.Key -ne 'DHCP' -and $best.Ms -lt 9999) {
                        $diff = if ($cur.Ms -ge 9999) { "o seu DNS atual n$([char]0x00E3)o respondeu" } else { "{0} ms mais r$([char]0x00E1)pido que o seu DNS atual ({1} ms)" -f ($cur.Ms - $best.Ms), $cur.Ms }
                        [void]$sync.DnsResults.Children.Add((New-WSText -Text "$($best.Name): $diff." -Weight SemiBold -Brush SuccessBrush -Wrap -Margin '0,0,0,8'))
                    } elseif ($best -and $best.Key -eq 'DHCP') {
                        [void]$sync.DnsResults.Children.Add((New-WSText -Text "O seu DNS atual j$([char]0x00E1) $([char]0x00E9) o mais r$([char]0x00E1)pido daqui. Trocar s$([char]0x00F3) vale pela privacidade ou pelo bloqueio de sites maliciosos." -Weight SemiBold -Brush SuccessBrush -Wrap -Margin '0,0,0,8'))
                    }
                    [void]$sync.DnsResults.Children.Add((New-WSText -Text "Mediana de 6 consultas por servidor, direto por UDP (sem cache do Windows)." -Size 11.5 -Brush SubTextBrush -Margin '0,0,0,6'))
                    $first = $true
                    foreach ($r in $res) {
                        $line = New-WSStack -Orientation Horizontal -Margin '0,2'
                        $ms = if ($r.Ms -ge 9999) { "sem resposta" } else { "$($r.Ms) ms" + $(if ($r.Lost) { "  ($($r.Lost) sem resposta)" }) }
                        $t = New-WSText -Text $r.Name -Weight $(if ($first -or $r.Key -eq 'DHCP') { 'SemiBold' } else { 'Normal' })
                        $t.Width = 330
                        [void]$line.Children.Add($t)
                        [void]$line.Children.Add((New-WSText -Text $ms -Brush $(if ($first) { 'SuccessBrush' } else { 'SubTextBrush' }) -Weight SemiBold))
                        if ($first -and $r.Ms -lt 9999) {
                            [void]$line.Children.Add((New-WSBadge -Text "Mais r$([char]0x00E1)pido" -Brush SuccessBrush))
                            $idx = $sync.DnsKeys.IndexOf($r.Key)
                            if ($idx -ge 0) { $sync.UI.DnsCombo.SelectedIndex = $idx }
                        }
                        if ($r.Key -eq 'DHCP') { [void]$line.Children.Add((New-WSBadge -Text "Em uso" -Brush AccentBrush)) }
                        [void]$sync.DnsResults.Children.Add($line)
                        $first = $false
                    }
                } | Out-Null
            }))
    [void]$s.Children.Add($row)
    $sync.DnsResults = New-WSStack -Margin '0,6,0,0'
    [void]$s.Children.Add($sync.DnsResults)
    $card.Child = $s
    [void]$body.Children.Add($card)

    # Placa de rede
    [void]$body.Children.Add((New-WSSectionHeader -Title "Otimizar a placa de rede" -Subtitle "Ajusta o TCP/IP e as op$([char]0x00E7)$([char]0x00F5)es avan$([char]0x00E7)adas do driver da placa (buffers, offload, economia de energia) para o m$([char]0x00E1)ximo de velocidade em navega$([char]0x00E7)$([char]0x00E3)o, download e upload. A configura$([char]0x00E7)$([char]0x00E3)o original $([char]0x00E9) salva e pode ser restaurada." -Icon 0xE839))
    $nc = New-WSCard
    $ns = New-WSStack
    $sync.UI.NetAdapters = New-WSStack -Margin '0,0,0,10'
    [void]$sync.UI.NetAdapters.Children.Add((New-WSText -Text "Lendo as placas de rede..." -Brush SubTextBrush))
    [void]$ns.Children.Add($sync.UI.NetAdapters)
    $sync.UI.NetLowLatency = New-Object System.Windows.Controls.CheckBox
    $ll = New-WSStack
    [void]$ll.Children.Add((New-WSText -Text "Priorizar baixa lat$([char]0x00EA)ncia (jogos e chamadas de v$([char]0x00ED)deo)" -Weight SemiBold))
    [void]$ll.Children.Add((New-WSText -Text "Desativa o algoritmo de Nagle: o ping fica mais est$([char]0x00E1)vel, com um pouco mais de pacotes na rede." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'))
    $sync.UI.NetLowLatency.Content = $ll
    $sync.UI.NetLowLatency.Margin = '0,0,0,12'
    [void]$ns.Children.Add($sync.UI.NetLowLatency)
    $nb = New-WSWrap
    [void]$nb.Children.Add((New-WSButton -Text "Otimizar placa de rede" -Icon 0xE945 -Kind Primary -OnClick {
                $msg = "O WINSPEED vai ajustar o TCP/IP e as placas de rede para desempenho m$([char]0x00E1)ximo.`n`nA internet cai por alguns segundos enquanto as placas reiniciam. A configura$([char]0x00E7)$([char]0x00E3)o atual $([char]0x00E9) salva e pode ser restaurada com Desfazer.`n`nContinuar?"
                if (-not (Confirm-WSAction -Message $msg -Title "Otimizar placa de rede")) { return }
                Start-WSJob -Name "Otimizando a placa de rede" -Arguments @{ Low = [bool]$sync.UI.NetLowLatency.IsChecked } -ScriptBlock { param($Low) Optimize-WSNetwork -LowLatency:$Low } -OnComplete {
                    $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Changes'] })[-1]
                    if ($r) { Show-WSMessage -Message "Rede otimizada: $($r.Adapters) placa(s) e $($r.Changes) op$([char]0x00E7)$([char]0x00E3)o($([char]0x00F5)es) do driver ajustadas, al$([char]0x00E9)m do TCP/IP.`n`nOs detalhes est$([char]0x00E3)o em Mostrar registro. Se notar algum problema, use Desfazer." -Title "Placa de rede" | Out-Null }
                    Update-WSNetAdapterList
                } | Out-Null
            }))
    [void]$nb.Children.Add((New-WSButton -Text "Ver o que ser$([char]0x00E1) alterado" -Icon 0xE7B3 -OnClick {
                Start-WSJob -Background -Name "Analisando as placas de rede" -ScriptBlock { $a = @(Get-WSNetAdapters); @(Get-WSNetTuningPlan -Adapters @($a.Name)) } -OnComplete {
                    $plan = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Keyword'] })
                    if ($plan.Count -eq 0) { Write-WSLog "As op$([char]0x00E7)$([char]0x00F5)es do driver das placas j$([char]0x00E1) est$([char]0x00E3)o otimizadas (o TCP/IP ainda pode ser ajustado)." -Level OK }
                    foreach ($p in $plan) { Write-WSLog ("{0}: {1} = {2} -> {3}" -f $p.Adapter, $p.Display, $p.Current, $p.Target) }
                    if ($sync.UI.LogPanel.Visibility -ne 'Visible') { Switch-WSLogPanel }
                } | Out-Null
            }))
    [void]$nb.Children.Add((New-WSButton -Text "Desfazer" -Icon 0xE7A7 -OnClick {
                if (-not (Confirm-WSAction -Message "Restaurar a configura$([char]0x00E7)$([char]0x00E3)o de rede de antes da otimiza$([char]0x00E7)$([char]0x00E3)o? A internet cai por alguns segundos." -Title "Desfazer")) { return }
                Start-WSJob -Name "Restaurando a configura$([char]0x00E7)$([char]0x00E3)o de rede" -ScriptBlock { Undo-WSNetwork } -OnComplete { Update-WSNetAdapterList } | Out-Null
            }))
    [void]$ns.Children.Add($nb)
    # Placa de rede a esquerda, teste de velocidade a direita
    $ng = New-Object System.Windows.Controls.Grid
    $gc0 = New-Object System.Windows.Controls.ColumnDefinition; $gc0.Width = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    $gc1 = New-Object System.Windows.Controls.ColumnDefinition; $gc1.Width = [System.Windows.GridLength]::Auto
    [void]$ng.ColumnDefinitions.Add($gc0); [void]$ng.ColumnDefinitions.Add($gc1)
    [void]$ng.Children.Add($ns)
    $speed = New-WSSpeedTestPanel
    $speed.Margin = '20,0,0,0'
    [System.Windows.Controls.Grid]::SetColumn($speed, 1)
    [void]$ng.Children.Add($speed)
    $nc.Child = $ng
    [void]$body.Children.Add($nc)
    Update-WSNetAdapterList

    [void]$body.Children.Add((New-WSSectionHeader -Title "Ferramentas de rede" -Icon 0xE968))
    $wrap = New-WSWrap
    [void]$wrap.Children.Add((New-WSActionTile -Title "Limpar cache DNS" -Description "Resolve sites que n$([char]0x00E3)o abrem ap$([char]0x00F3)s mudan$([char]0x00E7)as" -Icon 0xE72C -Width 300 -OnClick {
                Clear-DnsClientCache -ErrorAction SilentlyContinue; ipconfig /flushdns | Out-Null
                Write-WSLog "Cache DNS limpo." -Level OK
                Set-WSStatus -Text "Cache DNS limpo." -Percent -2
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Redefinir a rede" -Description "Winsock, TCP/IP e DNS" -Icon 0xE968 -Width 300 -OnClick { Invoke-WSRepairAction -Action NetReset }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Ver configura$([char]0x00E7)$([char]0x00E3)o de IP" -Description "Mostra o resultado no registro" -Icon 0xE9D9 -Width 300 -OnClick {
                $out = ipconfig /all
                foreach ($l in $out) { if ($l.Trim()) { Write-WSLog $l } }
                if ($sync.UI.LogPanel.Visibility -ne 'Visible') { Switch-WSLogPanel }
            }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Teste de velocidade" -Description "Abre o Speedtest no navegador" -Icon 0xEC4A -Width 300 -OnClick { Start-Process 'https://www.speedtest.net/pt' }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Conex$([char]0x00F5)es de rede" -Description "Painel de adaptadores de rede" -Icon 0xE839 -Width 300 -OnClick { Start-Process ncpa.cpl }))
    [void]$wrap.Children.Add((New-WSActionTile -Title "Sincronizar o rel$([char]0x00F3)gio" -Description "Servidores NTP.br" -Icon 0xE823 -Width 300 -OnClick { Invoke-WSRepairAction -Action Ntp }))
    [void]$body.Children.Add($wrap)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Plano de energia" -Subtitle "Planos de alto desempenho aumentam o consumo. Em notebooks na bateria, prefira o Equilibrado." -Icon 0xE83F))
    $sync.UI.PowerPlanText = New-WSText -Text "" -Brush AccentBrush -Weight SemiBold -Margin '0,0,0,10'
    [void]$body.Children.Add($sync.UI.PowerPlanText)
    $pw = New-WSWrap
    foreach ($p in @(
            @{ T = "Desempenho M$([char]0x00E1)ximo"; D = "Plano Ultimate Performance: zero economia de energia"; P = 'Ultimate'; I = 0xE945 },
            @{ T = "Alto desempenho"; D = "Prioriza velocidade"; P = 'High'; I = 0xEC4A },
            @{ T = "Equilibrado"; D = "Padr$([char]0x00E3)o do Windows, ideal para notebooks"; P = 'Balanced'; I = 0xE83F },
            @{ T = "Restaurar planos padr$([char]0x00E3)o"; D = "Remove planos personalizados"; P = 'Restore'; I = 0xE777 })) {
        [void]$pw.Children.Add((New-WSActionTile -Title $p.T -Description $p.D -Icon $p.I -Tag $p.P -Width 300 -OnClick {
                    $plan = [string]$this.Tag
                    if ($plan -eq 'Ultimate' -and (Test-WSLaptop)) {
                        if (-not (Confirm-WSAction -Message "Este computador parece ser um notebook. O plano Desempenho M$([char]0x00E1)ximo reduz bastante a dura$([char]0x00E7)$([char]0x00E3)o da bateria. Continuar?" -Title "Plano de energia")) { return }
                    }
                    Start-WSJob -Name "Alterando plano de energia" -Arguments @{ Plan = $plan } -ScriptBlock { param($Plan) Set-WSPowerPlan -Plan $Plan; Get-WSActivePowerPlan } -OnComplete {
                        $sync.UI.PowerPlanText.Text = "Plano atual: " + (@($args[0])[-1])
                    } | Out-Null
                }))
    }
    [void]$body.Children.Add($pw)
    $sync.UI.PowerPlanText.Text = "Plano atual: " + (Get-WSActivePowerPlan)
}

# --------------------------------------------------------- Configuracoes ----
function Initialize-WSAllPages {
    foreach ($name in 'Apps', 'Tweaks', 'Customize', 'Bloat', 'Repair') { Initialize-WSPage -Name $name }
}

function Export-WSSelectionDialog {
    Initialize-WSAllPages
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Filter = "Configura$([char]0x00E7)$([char]0x00E3)o do WINSPEED (*.json)|*.json"
    $dialog.FileName = "winspeed-$env:COMPUTERNAME.json"
    if (-not $dialog.ShowDialog($sync.Form)) { return }
    $sel = Get-WSMergedSelection
    $sel | ConvertTo-Json -Depth 5 | Set-Content -Path $dialog.FileName -Encoding UTF8
    Write-WSLog "Sele$([char]0x00E7)$([char]0x00E3)o exportada para $($dialog.FileName)" -Level OK
    Show-WSMessage -Message "Sele$([char]0x00E7)$([char]0x00E3)o salva em:`n$($dialog.FileName)`n`nUse 'Importar' em outro computador para repetir as mesmas escolhas." -Title "Exportar" | Out-Null
}

function Import-WSSelection {
    param([string]$Path)
    Initialize-WSAllPages
    $cfg = Read-WSConfigFile -Path $Path
    $count = 0
    foreach ($group in 'apps', 'tweaks', 'features', 'appx') {
        $boxes = $sync.Controls[$group]
        if (-not $boxes) { continue }
        $wanted = @($cfg.$group)
        foreach ($k in $boxes.Keys) {
            $boxes[$k].IsChecked = ($wanted -contains $k)
            if ($wanted -contains $k) { $count++ }
        }
    }
    if ($cfg.packageManager) { $sync.PackageManager = $cfg.packageManager }
    if ($cfg.tema -in 'Dark', 'Light' -and $cfg.tema -ne $sync.Theme) { Set-WSTheme -Theme $cfg.tema; Save-WSSettings }
    Update-WSAppCount
    Update-WSTweakCount
    Write-WSLog "Sele$([char]0x00E7)$([char]0x00E3)o importada de $Path ($count itens marcados)." -Level OK
    if ($cfg.toggles -and @($cfg.toggles.PSObject.Properties).Count -gt 0) {
        if (Confirm-WSAction -Message "O arquivo tamb$([char]0x00E9)m tem prefer$([char]0x00EA)ncias de personaliza$([char]0x00E7)$([char]0x00E3)o. Aplic$([char]0x00E1)-las agora?" -Title "Importar") {
            Start-WSJob -Name "Aplicando prefer$([char]0x00EA)ncias importadas" -Arguments @{ Toggles = $cfg.toggles } -ScriptBlock {
                param($Toggles)
                foreach ($p in $Toggles.PSObject.Properties) {
                    $t = $sync.configs.toggles.($p.Name)
                    if (-not $t) { continue }
                    if ($t.type -eq 'combo') { Set-WSCombo -Key $p.Name -Option $p.Value } else { Invoke-WSTweak -Key $p.Name -Source toggles -Undo:(-not [bool]$p.Value) }
                }
            } | Out-Null
        }
    }
    Show-WSMessage -Message "Sele$([char]0x00E7)$([char]0x00E3)o importada: $count itens marcados nas abas Apps, Ajustes, Bloatware e Recursos. Revise e clique em aplicar/instalar em cada aba." -Title "Importar" | Out-Null
}

function Build-WSSettingsPage {
    param($Page)
    $body = $Page.Body

    [void]$body.Children.Add((New-WSSectionHeader -Title "Apar$([char]0x00EA)ncia" -Icon 0xE790))
    $card = New-WSCard
    $row = New-WSWrap
    foreach ($t in @(@{ N = "Escuro"; V = 'Dark' }, @{ N = "Claro"; V = 'Light' })) {
        [void]$row.Children.Add((New-WSButton -Text $t.N -Tag $t.V -Icon $(if ($t.V -eq 'Dark') { 0xE708 } else { 0xE706 }) -OnClick { Set-WSTheme -Theme ([string]$this.Tag); Save-WSSettings }))
    }
    $card.Child = $row
    [void]$body.Children.Add($card)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Gerenciador de pacotes" -Subtitle "O WinGet j$([char]0x00E1) vem no Windows 10 e 11 e $([char]0x00E9) o recomendado. O Chocolatey $([char]0x00E9) instalado automaticamente se voc$([char]0x00EA) escolh$([char]0x00EA)-lo; apps sem pacote no Chocolatey usam o WinGet." -Icon 0xE7B8))
    $card2 = New-WSCard
    $pm = New-WSWrap
    $sync.PmChips = New-Object System.Collections.ArrayList
    foreach ($m in @(@{ N = "WinGet (recomendado)"; V = 'winget' }, @{ N = "Chocolatey"; V = 'choco' })) {
        $chip = New-Object System.Windows.Controls.Primitives.ToggleButton
        $chip.Style = $sync.Form.FindResource('Chip')
        $chip.Content = $m.N
        $chip.Tag = $m.V
        $chip.Padding = '16,8'
        $chip.IsChecked = ($sync.PackageManager -eq $m.V)
        $chip.Add_Click({
                foreach ($c in $sync.PmChips) { $c.IsChecked = $false }
                $this.IsChecked = $true
                $sync.PackageManager = [string]$this.Tag
                Save-WSSettings
                Write-WSLog "Gerenciador de pacotes: $($sync.PackageManager)"
            })
        [void]$sync.PmChips.Add($chip)
        [void]$pm.Children.Add($chip)
    }
    $card2.Child = $pm
    [void]$body.Children.Add($card2)

    New-WSShortcutSection -Body $body
    New-WSUsersSection -Body $body
    New-WSProfilesSection -Body $body

    [void]$body.Children.Add((New-WSSectionHeader -Title "Backup das sele$([char]0x00E7)$([char]0x00F5)es" -Subtitle "Salve os apps, ajustes e prefer$([char]0x00EA)ncias escolhidos em um arquivo e repita tudo em outro computador (ou ap$([char]0x00F3)s formatar)." -Icon 0xE8C8))
    $card3 = New-WSCard
    $s3 = New-WSStack
    $r3 = New-WSWrap
    [void]$r3.Children.Add((New-WSButton -Text "Exportar sele$([char]0x00E7)$([char]0x00E3)o" -Icon 0xE74E -Kind Primary -OnClick { Export-WSSelectionDialog }))
    [void]$r3.Children.Add((New-WSButton -Text "Importar sele$([char]0x00E7)$([char]0x00E3)o" -Icon 0xE8E5 -OnClick {
                $dialog = New-Object Microsoft.Win32.OpenFileDialog
                $dialog.Filter = "Configura$([char]0x00E7)$([char]0x00E3)o do WINSPEED (*.json)|*.json"
                if ($dialog.ShowDialog($sync.Form)) { Import-WSSelection -Path $dialog.FileName }
            }))
    [void]$s3.Children.Add($r3)
    [void]$s3.Children.Add((New-WSText -Text "Automa$([char]0x00E7)$([char]0x00E3)o: para aplicar um arquivo sem abrir a interface, execute no PowerShell como administrador:" -Size 12 -Brush SubTextBrush -Wrap -Margin '0,6,0,6'))
    $cmd = New-Object System.Windows.Controls.TextBox
    $cmd.IsReadOnly = $true
    $cmd.FontFamily = 'Cascadia Mono, Consolas'
    $cmd.FontSize = 12
    $cmd.Text = "& ([ScriptBlock]::Create((irm $WSUrl))) -Config C:\caminho\winspeed.json -Run"
    [void]$s3.Children.Add($cmd)
    $card3.Child = $s3
    [void]$body.Children.Add($card3)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Registros" -Icon 0xE9D9))
    $card4 = New-WSCard
    $r4 = New-WSWrap
    [void]$r4.Children.Add((New-WSButton -Text "Abrir pasta de logs" -Icon 0xE838 -OnClick { Start-Process explorer.exe -ArgumentList $sync.logDir }))
    [void]$r4.Children.Add((New-WSButton -Text "Abrir pasta do WINSPEED" -Icon 0xE838 -OnClick { Start-Process explorer.exe -ArgumentList $sync.dir }))
    [void]$r4.Children.Add((New-WSButton -Text "Mostrar/ocultar registro" -Icon 0xE9D9 -OnClick { Switch-WSLogPanel }))
    $card4.Child = $r4
    [void]$body.Children.Add($card4)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Sobre" -Icon 0xE946))
    $card5 = New-WSCard
    $s5 = New-WSStack
    [void]$s5.Children.Add((New-WSText -Text "WINSPEED $($sync.version)" -Size 16 -Weight SemiBold))
    [void]$s5.Children.Add((New-WSText -Text "Otimizador do Windows 10 e 11 em portugu$([char]0x00EA)s do Brasil: instala apps em lote, aplica ajustes de desempenho e privacidade, remove bloatware, limpa o disco, controla a inicializa$([char]0x00E7)$([char]0x00E3)o, o Windows Update, o DNS e muito mais." -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,4,0,8'))
    [void]$s5.Children.Add((New-WSText -Text "Inspirado no WinUtil, de Chris Titus Tech (licen$([char]0x00E7)a MIT), de onde v$([char]0x00EA)m parte do cat$([char]0x00E1)logo de aplicativos e dos ajustes." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,10'))
    $r5 = New-WSWrap
    [void]$r5.Children.Add((New-WSButton -Text "P$([char]0x00E1)gina no GitHub" -Icon 0xE8A7 -OnClick { Start-Process 'https://github.com/lucilowanderley/WINSPEED' }))
    [void]$r5.Children.Add((New-WSButton -Text "Projeto WinUtil" -Icon 0xE8A7 -OnClick { Start-Process 'https://github.com/ChrisTitusTech/winutil' }))
    [void]$s5.Children.Add($r5)
    $card5.Child = $s5
    [void]$body.Children.Add($card5)
}


function Start-WSSplitDns {
    Start-WSJob -Background -Name "Lendo os DNS do provedor" -ScriptBlock { Get-WSIspDnsInfo } -OnComplete {
        $i = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['IspServers'] })[-1]
        if (-not $i) { return }
        if (@($i.IspServers).Count -eq 0) { Show-WSMessage -Message "N$([char]0x00E3)o encontrei os DNS entregues pelo provedor/roteador (a conex$([char]0x00E3)o parece estar com IP fixo). Volte o DNS para Autom$([char]0x00E1)tico, conecte de novo e tente outra vez." -Title "Dom$([char]0x00ED)nios internos" -Icon Warning | Out-Null; return }
        $cur = if (@($i.Rules).Count) { "`n`nRegras atuais: " + (@($i.Rules) -join '; ') } else { '' }
        $msg = "A internet passa a usar o DNS da Cloudflare, e s$([char]0x00F3) os dom$([char]0x00ED)nios internos abaixo continuam indo para o DNS do provedor ($(@($i.IspServers) -join ', ')).`n`nPrim$([char]0x00E1)rio Cloudflare + secund$([char]0x00E1)rio do provedor n$([char]0x00E3)o funciona: a Cloudflare responde que o nome interno n$([char]0x00E3)o existe e o Windows n$([char]0x00E3)o pergunta ao secund$([char]0x00E1)rio. Por isso o WINSPEED cria uma regra por dom$([char]0x00ED)nio.`n`nDigite os dom$([char]0x00ED)nios internos separados por v$([char]0x00ED)rgula (ex.: intranet.provedor.com.br, empresa.local). Para desfazer, deixe em branco.$cur"
        $memo = Join-Path $sync.dir 'dns-dominios-internos.txt'
        $def = @($i.Suffixes)
        if (Test-Path $memo) { $def = @((Get-Content $memo -Raw -Encoding UTF8) -split '[,; \r\n]+' | Where-Object { $_ }) + $def }
        $def = @($def | Select-Object -Unique)
        $txt = Read-WSText -Title "Cloudflare + dom$([char]0x00ED)nios internos" -Message $msg -Default ($def -join ', ') -Action "Aplicar"
        if ($null -eq $txt) { return }
        $suf = @($txt -split '[,; ]+' | Where-Object { $_ })
        try { New-Item -Path $sync.dir -ItemType Directory -Force | Out-Null; Set-Content -Path $memo -Value ($suf -join ', ') -Encoding UTF8 } catch { }
        if ($suf.Count -eq 0) {
            Start-WSJob -Name "Removendo regras de dom$([char]0x00ED)nio interno" -ScriptBlock { Remove-WSSplitDns } | Out-Null
            return
        }
        Start-WSJob -Name "Aplicando Cloudflare + dom$([char]0x00ED)nios internos" -Arguments @{ S = [string[]]$suf; I = [string[]]$i.IspServers } -ScriptBlock { param($S, $I) Set-WSSplitDns -Provider Cloudflare -Suffixes $S -IspServers $I } -OnComplete {
            Show-WSMessage -Message "Pronto. A internet usa a Cloudflare e os dom$([char]0x00ED)nios internos usam o DNS do provedor. Para desfazer, abra de novo e deixe a lista em branco, ou escolha Autom$([char]0x00E1)tico e clique em Aplicar DNS." -Title "Dom$([char]0x00ED)nios internos" | Out-Null
        } | Out-Null
    } | Out-Null
}

#endregion

#region PagesTools.ps1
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
            [void]$h.Children.Add((New-WSListRow -Icon 0xE73E -IconBrush SuccessBrush -Title "Nenhum problema encontrado" -Detail "Todos os dispositivos est$([char]0x00E3)o funcionando e com driver instalado."))
            $sync.UI.DriverSummary.Text = "Todos os dispositivos est$([char]0x00E3)o funcionando"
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
            $web = New-WSButton -Text "Pesquisar" -Icon 0xE721 -Tag $d -Margin '0' -ToolTip "Pesquisa o aparelho na internet pelo c$([char]0x00F3)digo de identifica$([char]0x00E7)$([char]0x00E3)o" -OnClick {
                $q = [uri]::EscapeDataString("$($this.Tag.Identity.SearchText) driver")
                Start-Process "https://www.bing.com/search?q=$q"
            }
            $web.Padding = '10,5'; $web.FontWeight = 'Normal'
            [void]$buttons.Children.Add($web)
            $ign = New-WSButton -Text "Ignorar" -Icon 0xE7BA -Tag $d -Margin '0,6,0,0' -ToolTip "Remove o aviso deste dispositivo e para de mostr$([char]0x00E1)-lo aqui" -OnClick { Start-WSIgnoreDevice -Device $this.Tag }
            $ign.Padding = '10,5'; $ign.FontWeight = 'Normal'
            [void]$buttons.Children.Add($ign)
            $row = New-WSListRow -Icon 0xE7BA -IconBrush $brush -Title $title -Detail $d.Message -Badge $cls -Right $buttons
            $text = $row.Child.Children[1]
            if ($d.Identity.Summary) { [void]$text.Children.Add((New-WSText -Text ("Identificado: " + $d.Identity.Summary) -Size 11.5 -Wrap -Margin '0,4,0,0')) }
            [void]$text.Children.Add((New-WSText -Text ("Solu$([char]0x00E7)$([char]0x00E3)o: " + $d.Advice) -Size 11.5 -Brush AccentBrush -Wrap -Margin '0,4,0,0'))
            $row.ToolTip = $d.DeviceId
            [void]$h.Children.Add($row)
        }
    } | Out-Null
}

function Start-WSIgnoreDevice {
    param($Device)
    $extra = if ($Device.SoftwareComponent) { "`n`nEste item n$([char]0x00E3)o $([char]0x00E9) uma pe$([char]0x00E7)a do PC: $([char]0x00E9) um componente de software que o Windows Update tenta instalar. Se o PC n$([char]0x00E3)o for compat$([char]0x00ED)vel, ele fica com c$([char]0x00F3)digo 28 sem causar nenhum problema." } else { '' }
    if (-not (Confirm-WSAction -Message "Ignorar $($Device.Name)?`n`nO WINSPEED remove o dispositivo do Gerenciador de Dispositivos e para de avisar sobre ele. Se o Windows o recriar, ele continua oculto aqui. D$([char]0x00E1) para desfazer em Drivers > Mostrar ignorados.$extra" -Title "Ignorar dispositivo")) { return }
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
            $head = if ($r.Fixed) { "Pronto! O dispositivo voltou a funcionar." } else { "N$([char]0x00E3)o consegui resolver sozinho." }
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
            'updated' { Show-WSMessage -Message "$($r.Name) atualizado para a vers$([char]0x00E3)o $($r.Version) ($($r.Source)).`n`nSe o Windows pedir, reinicie o computador." -Title "Atualizar driver" | Out-Null }
            'current' { Show-WSMessage -Message "$($r.Name) j$([char]0x00E1) est$([char]0x00E1) na vers$([char]0x00E3)o mais nova publicada pelo fabricante ($($r.Source)).`n`nA data antiga do driver $([char]0x00E9) normal quando o fabricante n$([char]0x00E3)o lan$([char]0x00E7)a vers$([char]0x00F5)es novas." -Title "Atualizar driver" | Out-Null }
            'kept' { Show-WSMessage -Message "Baixei a vers$([char]0x00E3)o $($r.Version) de $($r.Name), mas o Windows manteve a atual porque ela $([char]0x00E9) a mais adequada para este aparelho." -Title "Atualizar driver" | Out-Null }
            default {
                $msg = "N$([char]0x00E3)o encontrei vers$([char]0x00E3)o nova de $($r.Name) nas fontes autom$([char]0x00E1)ticas.`n`nQuer procurar tamb$([char]0x00E9)m no Windows Update?"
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
            $detail = "$($d.Provider)  |  vers$([char]0x00E3)o $($d.Version)" + $(if ($d.Date) { "  |  $($d.Date)" } else { "" })
            $upd = New-WSButton -Text "Atualizar" -Icon 0xE895 -Tag $d -Margin '0' -ToolTip "Baixa e instala a vers$([char]0x00E3)o mais nova direto do fabricante (NVIDIA ou Cat$([char]0x00E1)logo do Microsoft Update)" -OnClick { Update-WSSingleDriver -Driver $this.Tag }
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
                $msg = "O Windows Update n$([char]0x00E3)o tem vers$([char]0x00E3)o mais nova para:`n$n (vers$([char]0x00E3)o $($focus.Version))`n`nQuer abrir o site do fabricante para baixar o driver mais recente?"
                if ((Show-WSMessage -Message $msg -Title "Atualizar driver" -Buttons YesNo -Icon Question) -eq 'Yes') { Start-Process $url }
            }
        }
        if ($list.Count -eq 0) {
            [void]$h.Children.Add((New-WSListRow -Icon 0xE73E -IconBrush SuccessBrush -Title "Nenhuma atualiza$([char]0x00E7)$([char]0x00E3)o de driver dispon$([char]0x00ED)vel" -Detail "O Windows Update n$([char]0x00E3)o tem drivers mais novos para este computador. Para placas de v$([char]0x00ED)deo, use tamb$([char]0x00E9)m a ferramenta do fabricante abaixo."))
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
            Show-WSMessage -Message "Encontrei vers$([char]0x00E3)o nova para $($focus.Name). Ela j$([char]0x00E1) est$([char]0x00E1) marcada: clique em Instalar drivers selecionados." -Title "Atualizar driver" | Out-Null
        }
    } | Out-Null
}

function Start-WSUpdateAllDrivers {
    $msg = "O WINSPEED vai atualizar todos os drivers deste computador:`n`n- pelo Windows Update;`n- direto do fabricante: NVIDIA pelo site oficial e os demais pelo Cat$([char]0x00E1)logo do Microsoft Update (onde Intel, Realtek, AMD e outros publicam os drivers).`n`nUm ponto de restaura$([char]0x00E7)$([char]0x00E3)o $([char]0x00E9) criado antes. Pode levar v$([char]0x00E1)rios minutos e pedir para reiniciar. Continuar?"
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
        $msg += "`nDireto do fabricante: " + $(if ($upd.Count) { "$($upd.Count) atualizado(s):`n" + (($upd | ForEach-Object { "  - $($_.Name) -> $($_.Version)" }) -join "`n") } else { "todos j$([char]0x00E1) est$([char]0x00E3)o na vers$([char]0x00E3)o mais nova publicada." })
        if ($fail.Count) { $msg += "`n`nN$([char]0x00E3)o consegui atualizar: " + (($fail | ForEach-Object Name) -join ', ') + ". Veja o registro para detalhes." }
        if ($r.Reboot -or $upd.Count) { $msg += "`n`nReinicie o computador para concluir (bot$([char]0x00E3)o Reiniciar, no canto inferior direito)." }
        Show-WSMessage -Message $msg -Title "Atualizar todos os drivers" | Out-Null
        Update-WSDriverProblems
        Update-WSInstalledDrivers
    } | Out-Null
}

function Build-WSDriversPage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar todos" -Icon 0xE896 -Kind Primary -ToolTip "Procura e instala de uma vez todos os drivers novos do Windows Update" -OnClick { Start-WSUpdateAllDrivers }))
    [void]$actions.Children.Add((New-WSButton -Text "Procurar atualiza$([char]0x00E7)$([char]0x00F5)es" -Icon 0xE895 -OnClick { Start-WSDriverSearch -Focus $null }))
    [void]$actions.Children.Add((New-WSButton -Text "Verificar de novo" -Icon 0xE72C -ToolTip "Procura altera$([char]0x00E7)$([char]0x00F5)es de hardware e atualiza as listas" -OnClick {
                Start-WSJob -Background -Name "Verificando hardware" -ScriptBlock { Update-WSDeviceScan } -OnComplete {
                    Update-WSDriverProblems
                    Update-WSInstalledDrivers
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Fazer backup" -Icon 0xE78C -ToolTip "Salva uma c$([char]0x00F3)pia dos drivers para reinstalar depois de formatar" -OnClick {
                $start = [Environment]::GetFolderPath('MyDocuments')
                $folder = Select-WSFolder -Description "Escolha onde salvar o backup dos drivers (uma subpasta ser$([char]0x00E1) criada)" -Start $start
                if (-not $folder) { return }
                $dest = Join-Path $folder ("Drivers_{0}_{1}" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd'))
                Start-WSJob -Name "Fazendo backup dos drivers" -Arguments @{ Destination = $dest } -ScriptBlock { param($Destination) Backup-WSDrivers -Destination $Destination } -OnComplete {
                    $r = @($args[0])[-1]
                    if ($r -and $r.Count) {
                        Show-WSMessage -Message "$($r.Count) drivers salvos em:`n$($r.Path)`n`nDepois de formatar, use Restaurar backup e escolha essa pasta." -Title "Backup dos drivers" | Out-Null
                    }
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Backup completo" -Icon 0xE78C -ToolTip "Drivers + dados da BIOS + chave do Windows + inicializa$([char]0x00E7)$([char]0x00E3)o" -OnClick { Start-WSFullBackup }))
    [void]$actions.Children.Add((New-WSButton -Text "Restaurar backup" -Icon 0xE777 -OnClick {
                $folder = Select-WSFolder -Description "Escolha a pasta do backup dos drivers" -Start ([Environment]::GetFolderPath('MyDocuments'))
                if (-not $folder) { return }
                if (-not (Confirm-WSAction -Message "Instalar todos os drivers encontrados em:`n$folder ?" -Title "Restaurar drivers")) { return }
                Start-WSJob -Name "Restaurando drivers" -Arguments @{ Path = $folder } -ScriptBlock { param($Path) Restore-WSDrivers -Path $Path } -OnComplete {
                    Update-WSDriverProblems
                } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Gerenciador de Dispositivos" -Icon 0xE7F8 -OnClick { Start-Process devmgmt.msc }))
    [void]$actions.Children.Add((New-WSButton -Text "Mostrar ignorados" -Icon 0xE7B3 -ToolTip "Volta a mostrar os dispositivos que voc$([char]0x00EA) mandou ignorar" -OnClick {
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

    [void]$body.Children.Add((New-WSSectionHeader -Title "Atualiza$([char]0x00E7)$([char]0x00F5)es de drivers" -Subtitle "Drivers mais novos publicados pelos fabricantes no Windows Update (os mesmos de Configura$([char]0x00E7)$([char]0x00F5)es > Windows Update > Atualiza$([char]0x00E7)$([char]0x00F5)es opcionais)." -Icon 0xE895))
    $sync.UI.DriverUpdates = New-WSStack
    [void]$sync.UI.DriverUpdates.Children.Add((New-WSListRow -Icon 0xE895 -IconBrush SubTextBrush -Title "Ainda n$([char]0x00E3)o verificado" -Detail "Clique em Procurar atualiza$([char]0x00E7)$([char]0x00F5)es para ver se h$([char]0x00E1) drivers novos."))
    [void]$body.Children.Add($sync.UI.DriverUpdates)
    $sync.UI.DriverInstallButton = New-WSButton -Text "Instalar drivers selecionados" -Icon 0xE896 -Kind Primary -Margin '0,4,0,8' -OnClick {
        $ids = @($sync.Controls['drivers'].Keys | Where-Object { $sync.Controls['drivers'][$_].IsChecked })
        if ($ids.Count -eq 0) { Show-WSMessage -Message "Selecione ao menos um driver." | Out-Null; return }
        Start-WSJob -Name "Instalando drivers" -Arguments @{ Ids = [string[]]$ids } -ScriptBlock { param($Ids) Install-WSDriverUpdates -Ids $Ids } -OnComplete {
            $r = @($args[0])[-1]
            if ($r) {
                $msg = "$($r.Installed) de $($r.Total) driver(s) instalados."
                if ($r.Reboot) { $msg += "`n`nReinicie o computador para concluir (bot$([char]0x00E3)o Reiniciar, no canto inferior direito)." }
                Show-WSMessage -Message $msg -Title "Drivers" | Out-Null
            }
            Start-WSDriverSearch -Focus $null
            Update-WSDriverProblems
        } | Out-Null
    }
    $sync.UI.DriverInstallButton.HorizontalAlignment = 'Left'
    $sync.UI.DriverInstallButton.Visibility = 'Collapsed'
    [void]$body.Children.Add($sync.UI.DriverInstallButton)

    [void]$body.Children.Add((New-WSSectionHeader -Title "BIOS / UEFI" -Subtitle "Vers$([char]0x00E3)o da BIOS da placa-m$([char]0x00E3)e, procura de atualiza$([char]0x00E7)$([char]0x00E3)o e backup completo (drivers + dados da BIOS) para reinstalar depois de formatar." -Icon 0xE977))
    $bc = New-WSCard
    $bs = New-WSStack
    $sync.UI.BiosText = New-WSText -Text "Lendo a BIOS..." -Size 13 -Weight SemiBold -Wrap
    [void]$bs.Children.Add($sync.UI.BiosText)
    $sync.UI.BiosNote = New-WSText -Text "" -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,10'
    [void]$bs.Children.Add($sync.UI.BiosNote)
    $br = New-WSWrap
    [void]$br.Children.Add((New-WSButton -Text "Procurar atualiza$([char]0x00E7)$([char]0x00E3)o da BIOS" -Icon 0xE895 -Kind Primary -OnClick { Start-WSBiosCheck }))
    [void]$br.Children.Add((New-WSButton -Text "Site do fabricante" -Icon 0xE774 -OnClick {
                if ($sync.BiosSupportUrl) { Start-Process $sync.BiosSupportUrl } else { Start-WSBiosCheck }
            }))
    [void]$br.Children.Add((New-WSButton -Text "Backup completo (drivers + BIOS)" -Icon 0xE78C -ToolTip "Todos os drivers, dados da BIOS e da placa, chave do Windows gravada na placa, configura$([char]0x00E7)$([char]0x00E3)o de inicializa$([char]0x00E7)$([char]0x00E3)o e lista de dispositivos" -OnClick { Start-WSFullBackup }))
    [void]$bs.Children.Add($br)
    $bc.Child = $bs
    [void]$body.Children.Add($bc)
    Update-WSBiosInfo

    [void]$body.Children.Add((New-WSSectionHeader -Title "Ferramentas dos fabricantes" -Subtitle "Para placa de v$([char]0x00ED)deo, o driver do fabricante costuma ser mais novo que o do Windows Update." -Icon 0xE7F4))
    $wrap = New-WSWrap
    foreach ($t in @(
            @{ T = "NVIDIA App"; D = "Drivers GeForce e RTX (site oficial)"; U = 'https://www.nvidia.com/pt-br/software/nvidia-app/' },
            @{ T = "AMD Software: Adrenalin"; D = "Drivers Radeon e Ryzen (site oficial)"; U = 'https://www.amd.com/pt/support/download/drivers.html' },
            @{ T = "Intel Driver & Support Assistant"; D = "Mant$([char]0x00E9)m drivers Intel (v$([char]0x00ED)deo, Wi-Fi, chipset) em dia"; K = 'inteldsa' },
            @{ T = "Snappy Driver Installer"; D = "Pacote de drivers offline, $([char]0x00FA)til sem internet"; K = 'sdio' },
            @{ T = "Display Driver Uninstaller"; D = "Remove completamente o driver de v$([char]0x00ED)deo antes de reinstalar"; K = 'ddu' })) {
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

    [void]$body.Children.Add((New-WSSectionHeader -Title "Drivers instalados" -Subtitle "Drivers de fabricantes neste computador. Clique em Atualizar para procurar uma vers$([char]0x00E3)o nova no Windows Update ou no site do fabricante." -Icon 0xE772))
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
    $tg = if ($sync.UI.IsoTogglesOn.IsChecked) { "$($sync.Controls['isotoggles'].Count) personaliza$([char]0x00E7)$([char]0x00F5)es" } else { "sem personaliza$([char]0x00E7)$([char]0x00F5)es" }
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
    [void]$h.Children.Add((New-WSText -Text "Primeiro login: ajustes, personaliza$([char]0x00E7)$([char]0x00F5)es e apps" -Size 14 -Weight SemiBold -Margin '0,4,16,8'))
    $imp = New-WSButton -Text "Importar meu perfil" -Icon 0xE8E5 -Kind Primary -Margin '0,0,8,8' -OnClick { Select-WSIsoProfile }
    [void]$h.Children.Add($imp)
    $cur = New-WSButton -Text "Usar minha sele$([char]0x00E7)$([char]0x00E3)o atual" -Icon 0xE73A -Margin '0,0,8,8' -OnClick { $sync.IsoProfileName = $null; Import-WSIsoSelection -Data (Get-WSMergedSelection) }
    $cur.Padding = '12,6'; $cur.FontWeight = 'Normal'
    [void]$h.Children.Add($cur)
    [void]$st.Children.Add($h)
    $sync.UI.IsoSelInfo = New-WSText -Text "" -Size 12 -Brush AccentBrush -Wrap -Margin '0,0,0,6'
    [void]$st.Children.Add($sync.UI.IsoSelInfo)
    [void]$st.Children.Add((New-WSText -Text "Aplicado no primeiro login do Windows instalado pela ISO. Os apps precisam de internet. Clique em cada grupo para ver e mudar." -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,0,0,6'))
    $tw = @(Get-WSItems $sync.configs.tweaks | Where-Object { $_.Key -ne 'TweakRestorePoint' } | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Name = $_.Value.name; Tip = $_.Value.description } })
    [void]$st.Children.Add((New-WSIsoGroup -Title "Ajustes" -Group isotweaks -Items $tw))
    $sync.UI.IsoTogglesOn = New-Object System.Windows.Controls.CheckBox
    $sync.UI.IsoTogglesOn.Content = "Aplicar as personaliza$([char]0x00E7)$([char]0x00F5)es abaixo (marcado = ligado, desmarcado = desligado)"
    $sync.UI.IsoTogglesOn.Margin = '0,6,0,0'
    $sync.UI.IsoTogglesOn.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
    $sync.UI.IsoTogglesOn.Add_Click({ Update-WSIsoSelectionInfo })
    [void]$st.Children.Add($sync.UI.IsoTogglesOn)
    $tg = @(Get-WSItems $sync.configs.toggles | Where-Object { $_.Value.type -ne 'combo' } | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Name = $_.Value.name; Tip = $_.Value.description } })
    [void]$st.Children.Add((New-WSIsoGroup -Title "Personaliza$([char]0x00E7)$([char]0x00F5)es" -Group isotoggles -Items $tg))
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
    $pick = Select-WSListItem -Title "Importar meu perfil" -Message "Escolha o perfil que vai preencher a ISO (bloatware, ajustes, personaliza$([char]0x00E7)$([char]0x00F5)es e apps). Perfis s$([char]0x00E3)o criados em Configura$([char]0x00E7)$([char]0x00F5)es > Escanear o PC e perfis." -Items $items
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
            Show-WSMessage -Message "O nome de usu$([char]0x00E1)rio n$([char]0x00E3)o pode ter mais de 20 caracteres nem usar estes s$([char]0x00ED)mbolos: `" / \ [ ] : ; | = , + * ? < > @ %" -Title "Nome de usu$([char]0x00E1)rio" -Icon Warning | Out-Null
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
    $sync.UI.IsoAppxTitle.Text = "Apps que ser$([char]0x00E3)o removidos ($n de $($boxes.Count))"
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
        $msg = "TODOS os arquivos do pendrive ser$([char]0x00E3)o APAGADOS:`n`nDisco $($disk.Number): $($disk.Name) ($($disk.SizeGB) GB)`n`nTem certeza?"
        if ((Show-WSMessage -Message $msg -Title "Apagar o pendrive" -Buttons YesNo -Icon Warning) -ne 'Yes') { return }
        $args_.Disk = [int]$disk.Number
    }
    if ($sync.IsoBuilt -and (Test-Path (Join-Path $sync.IsoBuilt 'sources\install.wim'))) {
        $answer = Show-WSMessage -Message "Os arquivos da instala$([char]0x00E7)$([char]0x00E3)o j$([char]0x00E1) foram preparados antes. Usar os mesmos arquivos (mais r$([char]0x00E1)pido)?`n`nEscolha N$([char]0x00E3)o se voc$([char]0x00EA) mudou as op$([char]0x00E7)$([char]0x00F5)es." -Title "ISO personalizada" -Buttons YesNo -Icon Question
        if ($answer -eq 'Yes') { $args_.Reuse = $sync.IsoBuilt }
    }
    Start-WSJob -Name "Criando a instala$([char]0x00E7)$([char]0x00E3)o personalizada do Windows" -Arguments $args_ -ScriptBlock {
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
            $sync.UI.IsoPath.Text = "A ISO original foi desmontada. Escolha de novo para criar outra vers$([char]0x00E3)o."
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
    [void]$h.Children.Add((New-WSText -Text "Clonar meu Windows para uma nova instala$([char]0x00E7)$([char]0x00E3)o" -Size 15 -Weight SemiBold))
    [void]$st.Children.Add($h)
    [void]$st.Children.Add((New-WSText -Text "Cria um instalador que coloca ESTE Windows, com seus programas, configura$([char]0x00E7)$([char]0x00F5)es, usu$([char]0x00E1)rios e arquivos do disco do sistema, em outro disco ou outro PC. A captura vem de uma c$([char]0x00F3)pia congelada do disco, ent$([char]0x00E3)o nada muda neste computador. Usa a ISO da etapa 1 s$([char]0x00F3) para iniciar." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,0,0,8'))
    [void]$st.Children.Add((New-WSText -Text "Limites: s$([char]0x00F3) o disco do sistema entra (D:, E: n$([char]0x00E3)o). Em outro PC a ativa$([char]0x00E7)$([char]0x00E3)o pode pedir chave ou conta Microsoft. Computador no dom$([char]0x00ED)nio da empresa precisa ser religado ao dom$([char]0x00ED)nio. Hardware muito diferente pode exigir drivers novos." -Size 11.5 -Brush WarningBrush -Wrap -Margin '0,0,0,8'))
    $sync.Controls['isoclone'] = @{}
    $opts = New-WSWrap
    foreach ($o in @(
            @{ K = 'PortableStorage'; T = "Preparar para outra placa-m$([char]0x00E3)e (liga os drivers gen$([char]0x00E9)ricos de disco AHCI/NVMe)"; V = $true },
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
        if ($e.Domain) { $extra += "PC est$([char]0x00E1) em dom$([char]0x00ED)nio" }
        if ($e.BitLocker -eq 'On') { $extra += "BitLocker ligado: o clone sai sem criptografia" }
        $sync.UI.CloneEstimate.Text = ("{0} (build {1}). Dados no disco do sistema: {2}. Clone estimado: {3}. Espa$([char]0x00E7)o livre necess$([char]0x00E1)rio na pasta de trabalho: {4}. {5}" -f $e.Name, $e.Build, (Format-WSSize $e.Used), (Format-WSSize $e.Wim), (Format-WSSize $e.Need), ($extra -join '. ')).Trim()
    } | Out-Null
}

function Start-WSCloneBuild {
    param([ValidateSet('Iso', 'Usb')][string]$Target)
    if (-not $sync.IsoInfo) { Show-WSMessage -Message "Escolha primeiro a ISO oficial do Windows (etapa 1). Ela $([char]0x00E9) usada s$([char]0x00F3) para iniciar o instalador; a vers$([char]0x00E3)o dela deve ser a mesma ou mais nova que a deste PC." -Title "Clonar meu Windows" -Icon Warning | Out-Null; return }
    $work = $sync.UI.IsoWorkDir.Text.Trim()
    if (-not $work) { Show-WSMessage -Message "Informe a pasta de trabalho (etapa 3). De prefer$([char]0x00EA)ncia em outro disco, n$([char]0x00E3)o no C:." -Icon Warning | Out-Null; return }
    $args_ = @{ Drive = $sync.IsoInfo.Drive; IsoPath = $sync.IsoInfo.IsoPath; WorkDir = (Join-Path $work 'clone'); Output = $null; Disk = -1; Scheme = (Get-WSIsoUsbScheme)
        PortableStorage = [bool]$sync.Controls['isoclone']['PortableStorage'].IsChecked; Bypass = [bool]$sync.Controls['isoclone']['Bypass'].IsChecked }
    if ($Target -eq 'Iso') {
        $out = Select-WSSaveFile -Filter "Imagem ISO (*.iso)|*.iso" -Title "Salvar o clone do Windows" -FileName ("Clone_{0}_{1}.iso" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd'))
        if (-not $out) { return }
        if ($out.Substring(0, 2) -ieq $env:SystemDrive) {
            if ((Show-WSMessage -Message "Salvar o clone no pr$([char]0x00F3)prio disco do sistema deixa o processo mais lento e ocupa muito espa$([char]0x00E7)o. Continuar mesmo assim?" -Title "Clonar meu Windows" -Buttons YesNo -Icon Question) -ne 'Yes') { return }
        }
        $args_.Output = $out
    } else {
        $idx = $sync.UI.IsoUsb.SelectedIndex
        if (-not $sync.IsoUsbDisks -or $idx -lt 0 -or $idx -ge @($sync.IsoUsbDisks).Count) {
            Show-WSMessage -Message "Conecte um pendrive (ou HD externo USB) grande o bastante e clique em Atualizar na etapa 3." -Title "Pendrive" -Icon Warning | Out-Null; return
        }
        $disk = @($sync.IsoUsbDisks)[$idx]
        $msg = "TODOS os arquivos do disco USB ser$([char]0x00E3)o APAGADOS:`n`nDisco $($disk.Number): $($disk.Name) ($($disk.SizeGB) GB)`n`nTem certeza?"
        if ((Show-WSMessage -Message $msg -Title "Apagar o pendrive" -Buttons YesNo -Icon Warning) -ne 'Yes') { return }
        $args_.Disk = [int]$disk.Number
    }
    try { $args_.Modulo = Get-WSModuleText -Name clone } catch { Show-WSMessage -Message $_.Exception.Message -Title "Clonar meu Windows" -Icon Warning | Out-Null; return }
    $msg = "O WINSPEED vai copiar o Windows deste PC para um instalador. Leva de 30 a 90 minutos e o PC pode ficar lento. Feche programas abertos para o clone sair consistente.`n`nNada $([char]0x00E9) apagado deste computador.`n`nCome$([char]0x00E7)ar?"
    if ((Show-WSMessage -Message $msg -Title "Clonar meu Windows" -Buttons YesNo -Icon Question) -ne 'Yes') { return }
    Start-WSJob -Name "Clonando o Windows para uma nova instala$([char]0x00E7)$([char]0x00E3)o" -Arguments $args_ -ScriptBlock {
        param($Drive, $IsoPath, $WorkDir, $Output, $Disk, $Scheme, $PortableStorage, $Bypass, $Modulo)
        . ([scriptblock]::Create($Modulo))
        $r = New-WSCloneIso -Drive $Drive -IsoPath $IsoPath -WorkDir $WorkDir -PortableStorage:$PortableStorage -Bypass:$Bypass
        $sync.IsoInfo = $null
        if ($Output) { $f = Export-WSIsoFile -Folder $r.Folder -Output $Output; return "Clone pronto:`n$f`n`nPara instalar em outro disco ou PC, inicie por ele e escolha o disco de destino. Se o instalador recusar a imagem, use RESTAURAR-CLONE.cmd (instru$([char]0x00E7)$([char]0x00F5)es no LEIA-ME-WINSPEED.txt)." }
        if ($Disk -ge 0) { $usb = Write-WSIsoUsb -Folder $r.Folder -DiskNumber $Disk -Scheme $Scheme; return "Pendrive com o clone pronto ($usb).`n`nInicie o PC de destino por ele e escolha o disco. Se o instalador recusar a imagem, aperte Shift+F10 e rode $usb\RESTAURAR-CLONE.cmd." }
    } -OnComplete {
        $m = @($args[0] | Where-Object { $_ -is [string] })[-1]
        if (-not $sync.IsoInfo) {
            $sync.UI.IsoPath.Text = "A ISO original foi desmontada. Escolha de novo para criar outra vers$([char]0x00E3)o."
            $sync.UI.IsoEdition.Items.Clear()
        }
        if ($m) { Show-WSMessage -Message $m -Title "Clonar meu Windows" | Out-Null }
    } | Out-Null
}

function Build-WSIsoPage {
    param($Page)
    $body = $Page.Body
    [void]$body.Children.Add((New-WSText -Text "Monte um instalador do Windows 10/11 sem bloatware, sem exig$([char]0x00EA)ncia de TPM e com conta local. Nada muda neste computador: o resultado $([char]0x00E9) um arquivo ISO ou um pendrive para instalar onde quiser. A escolha do disco durante a instala$([char]0x00E7)$([char]0x00E3)o continua manual, por seguran$([char]0x00E7)a." -Size 12.5 -Brush SubTextBrush -Wrap -Margin '0,0,0,14'))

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
                    if (-not $info) { $sync.UI.IsoPath.Text = "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler a ISO. Veja o registro para detalhes."; return }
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
                    if (-not $info.Win11) { Write-WSLog "A ISO n$([char]0x00E3)o parece ser do Windows 11. As op$([char]0x00E7)$([char]0x00F5)es de requisitos s$([char]0x00F3) se aplicam ao Windows 11." -Level WARN }
                } | Out-Null
            }))
    $dl = New-WSButton -Text "Baixar a ISO no site da Microsoft" -Icon 0xE896 -OnClick { Start-Process 'https://www.microsoft.com/pt-br/software-download/windows11' }
    [void]$row.Children.Add($dl)
    [void]$s1.Content.Children.Add($row)
    $sync.UI.IsoPath = New-WSText -Text "Nenhuma ISO escolhida." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,2,0,0'
    [void]$s1.Content.Children.Add($sync.UI.IsoPath)
    $edRow = New-WSStack -Margin '0,10,0,0'
    [void]$edRow.Children.Add((New-WSText -Text "Edi$([char]0x00E7)$([char]0x00E3)o que ser$([char]0x00E1) instalada" -Weight SemiBold -Margin '0,0,0,6'))
    $sync.UI.IsoEdition = New-Object System.Windows.Controls.ComboBox
    $sync.UI.IsoEdition.MaxWidth = 520
    $sync.UI.IsoEdition.HorizontalAlignment = 'Left'
    $sync.UI.IsoEdition.MinWidth = 360
    [void]$edRow.Children.Add($sync.UI.IsoEdition)
    [void]$edRow.Children.Add((New-WSText -Text "S$([char]0x00F3) essa edi$([char]0x00E7)$([char]0x00E3)o fica no instalador, o que deixa o arquivo bem menor. Com licen$([char]0x00E7)a digital (j$([char]0x00E1) ativada antes), a mesma edi$([char]0x00E7)$([char]0x00E3)o ativa sozinha." -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,6,0,0'))
    $edRow.Visibility = 'Collapsed'
    $sync.UI.IsoEditionRow = $edRow
    [void]$s1.Content.Children.Add($edRow)
    [void]$body.Children.Add($s1.Card)

    # 2. Opcoes
    $s2 = New-WSStepCard -Number 2 -Title "Personalize o Windows" -Subtitle "Tudo $([char]0x00E9) aplicado na pr$([char]0x00F3)pria imagem, antes da instala$([char]0x00E7)$([char]0x00E3)o."
    $grid = New-WSUniformGrid -Columns 2 -MinItemWidth 330
    $sync.Controls['iso'] = @{}
    foreach ($o in @(
            @{ K = 'Bypass'; T = "Instalar em qualquer PC"; D = "Sem exigir TPM 2.0, Secure Boot, processador da lista e 4 GB de RAM (Windows 11)."; On = $true; B = "Popular" },
            @{ K = 'LocalAccount'; T = "Conta local, sem conta Microsoft"; D = "Cria o usu$([char]0x00E1)rio abaixo e pula as telas de login online."; On = $true },
            @{ K = 'RemoveBloat'; T = "Remover bloatware"; D = "Voc$([char]0x00EA) escolhe abaixo quais apps saem: Clipchamp, Not$([char]0x00ED)cias, Clima, Solitaire, Copilot, Xbox e outros."; On = $true },
            @{ K = 'Privacy'; T = "Privacidade e sem an$([char]0x00FA)ncios"; D = "Telemetria m$([char]0x00ED)nima, sem Copilot, sem sugest$([char]0x00F5)es no Iniciar e sem apps instalados sozinhos."; On = $true },
            @{ K = 'Brazil'; T = "Padr$([char]0x00E3)o brasileiro"; D = "Teclado ABNT2, hor$([char]0x00E1)rio de Bras$([char]0x00ED)lia e formatos de data e moeda do Brasil."; On = $true },
            @{ K = 'NoBitLocker'; T = "Sem criptografia autom$([char]0x00E1)tica do disco"; D = "Evita perder arquivos se a chave de recupera$([char]0x00E7)$([char]0x00E3)o do BitLocker for esquecida."; On = $true },
            @{ K = 'ShowExtensions'; T = "Mostrar extens$([char]0x00F5)es de arquivo"; D = "Exibe .exe, .pdf, .docx e evita cair em arquivos falsos."; On = $true },
            @{ K = 'RemoveOneDrive'; T = "Sem OneDrive"; D = "O OneDrive n$([char]0x00E3)o $([char]0x00E9) instalado para os usu$([char]0x00E1)rios."; On = $false },
            @{ K = 'TaskbarLeft'; T = "Menu Iniciar $([char]0x00E0) esquerda"; D = "Barra de tarefas alinhada como no Windows 10."; On = $false },
            @{ K = 'ClassicMenu'; T = "Menu de contexto cl$([char]0x00E1)ssico"; D = "Bot$([char]0x00E3)o direito completo, sem o `"Mostrar mais op$([char]0x00E7)$([char]0x00F5)es`"."; On = $false },
            @{ K = 'Shortcut'; T = "Atalho do WINSPEED na $([char]0x00E1)rea de trabalho"; D = "Depois da instala$([char]0x00E7)$([char]0x00E3)o, o WINSPEED fica a um clique para otimizar o PC novo."; On = $true },
            @{ K = 'MySelection'; T = "Aplicar meus ajustes do WINSPEED"; D = "No primeiro login, aplica a sua sele$([char]0x00E7)$([char]0x00E3)o salva (ajustes, personaliza$([char]0x00E7)$([char]0x00F5)es, bloatware e apps; os apps precisam de internet)."; On = $false; B = "Novo" },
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
    $sync.UI.IsoAppxTitle = New-WSText -Text "Apps que ser$([char]0x00E3)o removidos" -Size 14 -Weight SemiBold -Margin '0,4,16,8'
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
    [void]$u.Children.Add((New-WSText -Text "Nome do usu$([char]0x00E1)rio" -Weight SemiBold -Margin '0,0,0,6'))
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
    [void]$s2.Content.Children.Add((New-WSText -Text "A senha fica gravada no arquivo de instala$([char]0x00E7)$([char]0x00E3)o: use uma senha provis$([char]0x00F3)ria e troque depois. Deixe em branco para entrar sem senha." -Size 11.5 -Brush SubTextBrush -Wrap))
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
    [void]$ic.Children.Add((New-WSText -Text "Para usar no Ventoy, Rufus, m$([char]0x00E1)quina virtual ou guardar para depois." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,12'))
    $b = New-WSButton -Text "Criar arquivo ISO" -Icon 0xEDA2 -Kind Primary -Margin '0' -OnClick { Start-WSIsoBuild -Target Iso }
    $b.HorizontalAlignment = 'Left'
    [void]$ic.Children.Add($b)
    $isoCard.Child = $ic
    [void]$out.Children.Add($isoCard)
    $usbCard = New-WSCard -Padding '16' -Margin '0,6,10,0'
    $uc = New-WSStack
    [void]$uc.Children.Add((New-WSText -Text "Pendrive de instala$([char]0x00E7)$([char]0x00E3)o" -Size 14 -Weight SemiBold))
    [void]$uc.Children.Add((New-WSText -Text "M$([char]0x00ED)nimo de 8 GB. Todo o conte$([char]0x00FA)do do pendrive ser$([char]0x00E1) apagado." -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,10'))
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
    [void]$sync.UI.IsoUsbScheme.Items.Add("GPT: s$([char]0x00F3) UEFI")
    $sync.UI.IsoUsbScheme.SelectedIndex = 0
    $sync.UI.IsoUsbScheme.ToolTip = "MBR funciona nos dois modos de inicializa$([char]0x00E7)$([char]0x00E3)o. O Windows instalado usa MBR se o PC iniciar em Legacy e GPT se iniciar em UEFI."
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
    $txt = if ($state -eq 'aplicado') { "Chrome e Edge: economia de mem$([char]0x00F3)ria LIGADA (m$([char]0x00E1)xima, sem segundo plano)." } else { "Chrome e Edge: d$([char]0x00E1) para economizar mem$([char]0x00F3)ria suspendendo guias paradas e impedindo que fiquem rodando depois de fechados." }
    [void]$st.Children.Add((New-WSText -Text $txt -Size 12 -Brush $(if ($state -eq 'aplicado') { 'SuccessBrush' } else { 'SubTextBrush' }) -Wrap -Margin '0,0,0,8'))
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Economizar mem$([char]0x00F3)ria no Chrome/Edge" -Icon 0xE945 -Kind Primary -ToolTip $sync.configs.tweaks.TweakBrowserMemory.description -OnClick { Start-WSBrowserMemory }))
    [void]$row.Children.Add((New-WSButton -Text "Desfazer" -Icon 0xE7A7 -OnClick { Start-WSBrowserMemory -Undo }))
    [void]$st.Children.Add($row)
    return $st
}

function Start-WSBrowserMemory {
    param([switch]$Undo)
    $name = if ($Undo) { "Desfazendo a economia de mem$([char]0x00F3)ria do Chrome/Edge" } else { "Economizando mem$([char]0x00F3)ria no Chrome/Edge" }
    Start-WSJob -Name $name -Arguments @{ U = [bool]$Undo } -ScriptBlock { param($U) Invoke-WSTweak -Key TweakBrowserMemory -Undo:$U } -OnComplete {
        Show-WSMessage -Message "Pronto. Feche e abra o Chrome e o Edge para valer.`n`nNas configura$([char]0x00E7)$([char]0x00F5)es deles vai aparecer 'Gerenciado pela organiza$([char]0x00E7)$([char]0x00E3)o': $([char]0x00E9) a pol$([char]0x00ED)tica do WINSPEED. Para tirar, use Desfazer." -Title "Chrome e Edge" | Out-Null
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
    $label = switch ($Disk.State) { 'bad' { "Problema" } 'warn' { "Aten$([char]0x00E7)$([char]0x00E3)o" } default { "Saud$([char]0x00E1)vel" } }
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
        [void]$lr.Children.Add((New-WSText -Text "Vida $([char]0x00FA)til restante" -Size 12.5 -Brush SubTextBrush -Margin '0,0,10,0'))
        [void]$lr.Children.Add((New-WSText -Text "$($Disk.Life)%" -Size 12.5 -Weight SemiBold))
        [void]$s.Children.Add($lr)
        $bar = New-Object System.Windows.Controls.ProgressBar
        $bar.Maximum = 100; $bar.Value = $Disk.Life; $bar.Margin = '0,4,0,10'
        $bar.SetResourceReference([System.Windows.Controls.ProgressBar]::ForegroundProperty, $brush)
        [void]$s.Children.Add($bar)
    }
    $data = [ordered]@{}
    if ($Disk.Temp) { $data["Temperatura"] = "$($Disk.Temp) $([char]0x00B0)C" + $(if ($Disk.TempMax) { " (m$([char]0x00E1)xima registrada: $($Disk.TempMax) $([char]0x00B0)C)" }) }
    if ($Disk.Hours) { $data["Tempo ligado"] = "{0:N0} horas (~{1:N1} anos)" -f $Disk.Hours, ($Disk.Hours / 8760) }
    if ($Disk.Cycles) { $data["Liga$([char]0x00E7)$([char]0x00F5)es"] = "{0:N0}" -f $Disk.Cycles }
    $data["Erros n$([char]0x00E3)o corrigidos"] = [string]$Disk.Errors
    $data["Estado no Windows (geral)"] = switch ($Disk.Health) { 'Healthy' { "Saud$([char]0x00E1)vel" } 'Warning' { "Alerta" } 'Unhealthy' { "Com falha" } default { "Desconhecido" } }
    if ($Disk.Firmware) { $data["Firmware"] = $Disk.Firmware }
    if (-not $Disk.Temp -and $null -eq $Disk.Life) { $data["SMART detalhado"] = "Este disco n$([char]0x00E3)o informa temperatura e desgaste ao Windows" }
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
        $note = "O contador de erros $([char]0x00E9) gravado pelo pr$([char]0x00F3)prio disco e nunca volta a zero, mesmo depois de corrigir."
        if ($Disk.Trend) { $note += " Neste PC: $($Disk.Trend)." } else { $note += " O WINSPEED passa a acompanhar e avisa se ele subir." }
        [void]$s.Children.Add((New-WSText -Text $note -Size 11.5 -Brush SubTextBrush -Wrap -Margin '0,8,0,0'))
    }
    if ($Disk.State -ne 'ok' -or @($Disk.Diagnosis).Count -gt 1) {
        $warn = if (@($Disk.Diagnosis).Count) { "Diagn$([char]0x00F3)stico:`n" + ((@($Disk.Diagnosis) | ForEach-Object { "- $_" }) -join "`n") } else { "Fa$([char]0x00E7)a backup dos arquivos deste disco." }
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
        [void]$s.Children.Add((New-WSText -Text ("Sem letra de unidade: " + $(if ($Disk.MountNote) { $Disk.MountNote } else { "o Windows n$([char]0x00E3)o montou nenhuma parti$([char]0x00E7)$([char]0x00E3)o deste disco." }) + " Use Dar letra $([char]0x00E0) unidade para o Windows montar as parti$([char]0x00E7)$([char]0x00F5)es.") -Size 12 -Brush WarningBrush -Wrap -Margin '0,10,0,0'))
        [void]$acts.Children.Add((& $mk "Dar letra $([char]0x00E0) unidade" 0xE710 'Mount' "Coloca o disco online e d$([char]0x00E1) letra $([char]0x00E0)s parti$([char]0x00E7)$([char]0x00F5)es de dados" 'Primary'))
    }
    if ($risk) { [void]$acts.Children.Add((& $mk "Copiar arquivos (backup)" 0xE8C8 'Backup' "Copia os arquivos deste disco para outro disco, pulando o que n$([char]0x00E3)o der para ler" 'Primary')) }
    [void]$acts.Children.Add((& $mk "Verificar erros" 0xE9D9 'Scan' "chkdsk /scan: s$([char]0x00F3) leitura, r$([char]0x00E1)pido e sem desmontar" 'Secondary'))
    [void]$acts.Children.Add((& $mk "Corrigir erros" 0xE90F 'Fix' "chkdsk /f: corrige o sistema de arquivos" 'Secondary'))
    [void]$acts.Children.Add((& $mk "Varredura de setores" 0xE721 'Surface' "chkdsk /r: procura setores ruins e recupera os dados leg$([char]0x00ED)veis (demora horas em HDs grandes)" 'Secondary'))
    [void]$acts.Children.Add((& $mk $(if ($Disk.Media -match 'SSD') { "Otimizar (TRIM)" } else { "Desfragmentar" }) 0xE945 'Optimize' "Otimiza$([char]0x00E7)$([char]0x00E3)o do Windows: TRIM no SSD, desfragmenta$([char]0x00E7)$([char]0x00E3)o no HD" 'Secondary'))
    if (-not $risk) { [void]$acts.Children.Add((& $mk "Copiar arquivos (backup)" 0xE8C8 'Backup' "Copia os arquivos deste disco para outro disco" 'Secondary')) }
    if ($Disk.Pending -gt 0 -and -not $Disk.IsSystem) { [void]$acts.Children.Add((& $mk "Reescrever o disco inteiro" 0xE777 'Rewrite' "Grava zeros no disco todo para ele consertar ou trocar os setores pendentes. APAGA TUDO: fa$([char]0x00E7)a o backup antes" 'Danger')) }
    [void]$acts.Children.Add((& $mk "Clonar disco inteiro" 0xE8C8 'Clone' "Copia o disco todo, setor por setor (parti$([char]0x00E7)$([char]0x00F5)es, Windows e arquivos), para outro disco do mesmo tamanho ou maior" $(if ($risk) { 'Primary' } else { 'Secondary' })))
    [void]$s.Children.Add($acts)
    $card.Child = $s
    return $card
}

function Start-WSDiskAction {
    param($Disk, [string]$Mode)
    $vols = (@($Disk.Volumes) -join ', ')
    $name = "$($Disk.Name) ($vols)"
    if (@($Disk.Volumes).Count -eq 0 -and $Mode -ne 'Mount') {
        if (-not (Confirm-WSAction -Message "Este disco est$([char]0x00E1) sem letra de unidade, ent$([char]0x00E3)o o Windows n$([char]0x00E3)o consegue verific$([char]0x00E1)-lo nem copiar os arquivos.`n`nQuer que o WINSPEED d$([char]0x00EA) uma letra $([char]0x00E0)s parti$([char]0x00E7)$([char]0x00F5)es agora? Depois $([char]0x00E9) s$([char]0x00F3) clicar de novo." -Title $Disk.Name)) { return }
        $Mode = 'Mount'
    }
    switch ($Mode) {
        'Mount' {
            Start-WSJob -Name "Montando $($Disk.Name)" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Mount-WSDisk -Number $N } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Letters'] })[-1]
                if ($r) { Show-WSMessage -Message (($r.Results | ForEach-Object { "- $_" }) -join "`n") -Title "Dar letra $([char]0x00E0) unidade" | Out-Null }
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
                $msg = "Varredura de setores em $name (chkdsk /r). Ela l$([char]0x00EA) o disco inteiro, isola os setores ruins e move os dados que ainda d$([char]0x00E1) para ler.`n`nEm HDs grandes leva horas ($($Disk.SizeGB) GB). Fa$([char]0x00E7)a backup antes se puder."
            }
            if ($sys) { $msg += "`n`n$env:SystemDrive $([char]0x00E9) a parti$([char]0x00E7)$([char]0x00E3)o do Windows: ela ser$([char]0x00E1) corrigida no pr$([char]0x00F3)ximo rein$([char]0x00ED)cio, antes de o Windows abrir." }
            if (@($Disk.Volumes | Where-Object { $_ -ne $env:SystemDrive }).Count) { $msg += "`n`nAs outras parti$([char]0x00E7)$([char]0x00F5)es s$([char]0x00E3)o corrigidas agora. Feche os arquivos abertos desse disco: ele fica indispon$([char]0x00ED)vel durante a corre$([char]0x00E7)$([char]0x00E3)o." }
            $msg += "`n`nContinuar?"
            if (-not (Confirm-WSAction -Message $msg -Title $(if ($Mode -eq 'Fix') { "Corrigir erros" } else { "Varredura de setores" }))) { return }
            Start-WSJob -Name "chkdsk em $name" -Arguments @{ N = $Disk.Number; M = $Mode } -ScriptBlock { param($N, $M) Invoke-WSDiskCheck -Number $N -Mode $M } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Results'] })[-1]
                if (-not $r) { return }
                $msg = ($r.Results | ForEach-Object { "- $_" }) -join "`n"
                if ($r.Reboot) { $msg += "`n`nReinicie quando puder (bot$([char]0x00E3)o Reiniciar, no canto inferior direito)." }
                Show-WSMessage -Message $msg -Title "Corre$([char]0x00E7)$([char]0x00E3)o do disco" | Out-Null
            } | Out-Null
        }
        'Optimize' {
            Start-WSJob -Name "Otimizando $name" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Optimize-WSDisk -Number $N } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Results'] })[-1]
                if ($r) { Show-WSMessage -Message (($r.Results | ForEach-Object { "- $_" }) -join "`n") -Title "Otimizar disco" | Out-Null }
            } | Out-Null
        }
        'Rewrite' {
            $msg1 = "Reescrever o disco inteiro grava zeros em todo o $($Disk.Name) ($($Disk.SizeGB) GB). Ao regravar, o disco conserta os setores pendentes ou os troca por reservas.`n`nISSO APAGA TODOS OS ARQUIVOS das unidades $vols. N$([char]0x00E3)o d$([char]0x00E1) para desfazer.`n`nVoc$([char]0x00EA) j$([char]0x00E1) copiou os arquivos importantes deste disco para outro lugar?"
            $ans = Show-WSMessage -Message $msg1 -Title "Reescrever o disco" -Buttons YesNo -Icon Warning
            if ($ans -ne 'Yes') {
                if (Confirm-WSAction -Message "Fa$([char]0x00E7)a o backup primeiro. Quer abrir a c$([char]0x00F3)pia de arquivos agora?" -Title "Reescrever o disco") { Start-WSDiskAction -Disk $Disk -Mode Backup }
                return
            }
            $word = if (@($Disk.Volumes).Count) { (@($Disk.Volumes)[0]).TrimEnd(':') + ':' } else { 'APAGAR' }
            $ok = Confirm-WSTyped -Title "Reescrever o disco" -Expected $word -Message "$([char]0x00DA)ltima confirma$([char]0x00E7)$([char]0x00E3)o. Tudo em $vols ($($Disk.Name)) ser$([char]0x00E1) apagado e o disco ser$([char]0x00E1) reescrito por inteiro. Em um HD de $($Disk.SizeGB) GB isso leva cerca de $([Math]::Max(1, [Math]::Round($Disk.SizeGB / 100 * 0.25, 1))) h. N$([char]0x00E3)o desligue o PC durante." -Action "Apagar e reescrever"
            if (-not $ok) { return }
            Start-WSJob -Name "Reescrevendo $name" -Arguments @{ N = $Disk.Number } -ScriptBlock { param($N) Reset-WSDiskFull -Number $N } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['ResetOk'] })[-1]
                if (-not $r) { return }
                if ($r.ResetOk) {
                    $sm = if ($null -ne $r.PendingAfter) { "`n`nSetores pendentes: $($r.PendingBefore) antes, $($r.PendingAfter) agora (realocados: $($r.ReallocAfter))." } else { '' }
                    $bad = if ($r.BadMB -gt 0) { "`n`nAten$([char]0x00E7)$([char]0x00E3)o: $($r.BadMB) MB n$([char]0x00E3)o aceitaram grava$([char]0x00E7)$([char]0x00E3)o. O disco est$([char]0x00E1) com defeito f$([char]0x00ED)sico: n$([char]0x00E3)o guarde nada importante nele." } else { '' }
                    Show-WSMessage -Message "Disco reescrito em $($r.Minutes) min e pronto para uso na unidade $($r.Letter):.$sm$bad`n`nAgora copie seus arquivos de volta." -Title "Reescrever o disco" | Out-Null
                } else { Show-WSMessage -Message "A reescrita n$([char]0x00E3)o terminou: $($r.ResetError)" -Title "Reescrever o disco" -Icon Error | Out-Null }
                Update-WSHardwarePage
            } | Out-Null
        }
        'Clone' {
            $targets = @(Get-WSCloneTargets -Source $Disk.Number)
            $ok = @($targets | Where-Object { -not $_.Blocked })
            if ($ok.Count -eq 0) {
                $why = if ($targets.Count) { "`n`n" + (($targets | ForEach-Object { "- Disco $($_.Number) $($_.Name) ($($_.SizeGB) GB): $($_.Blocked)" }) -join "`n") } else { '' }
                Show-WSMessage -Message "N$([char]0x00E3)o h$([char]0x00E1) outro disco que possa receber o clone. Conecte um disco do mesmo tamanho ou maior que $($Disk.SizeGB) GB (interno ou externo USB).$why" -Title "Clonar disco" -Icon Warning | Out-Null
                return
            }
            $items = @($targets | ForEach-Object { "Disco $($_.Number): $($_.Name)  |  $($_.SizeGB) GB" + $(if ($_.Letters) { "  |  $($_.Letters)" } else { '' }) + $(if ($_.Blocked) { "  (n$([char]0x00E3)o pode: $($_.Blocked))" } else { '' }) })
            $pick = Select-WSListItem -Title "Clonar $($Disk.Name)" -Message "Escolha o disco que vai RECEBER a c$([char]0x00F3)pia. Tudo o que estiver nele ser$([char]0x00E1) apagado." -Items $items
            if ($null -eq $pick) { return }
            $t = $targets[$pick]
            if ($t.Blocked) { Show-WSMessage -Message "Esse disco n$([char]0x00E3)o pode receber o clone: $($t.Blocked)." -Title "Clonar disco" -Icon Warning | Out-Null; return }
            $extra = if ($Disk.IsSystem) { "`n`nA origem $([char]0x00E9) o disco do Windows em uso: feche todos os programas antes. No primeiro in$([char]0x00ED)cio pelo disco novo o Windows pode rodar uma verifica$([char]0x00E7)$([char]0x00E3)o r$([char]0x00E1)pida." } else { "`n`nDurante a c$([char]0x00F3)pia o disco de origem fica indispon$([char]0x00ED)vel ($vols)." }
            if (-not (Confirm-WSAction -Message "TODOS OS DADOS do disco $($t.Number) ($($t.Name), $($t.SizeGB) GB$(if ($t.Letters) { ", unidades $($t.Letters)" })) ser$([char]0x00E3)o APAGADOS e substitu$([char]0x00ED)dos pela c$([char]0x00F3)pia de:`n$($Disk.Name) ($($Disk.SizeGB) GB).$extra`n`nContinuar?" -Title "Clonar disco")) { return }
            if (-not (Confirm-WSAction -Message "$([char]0x00DA)ltima confirma$([char]0x00E7)$([char]0x00E3)o: apagar o disco $($t.Number) ($($t.Name)) e clonar agora?" -Title "Clonar disco")) { return }
            Start-WSJob -Name "Clonando $name para o disco $($t.Number)" -Arguments @{ S = $Disk.Number; T = $t.Number } -ScriptBlock { param($S, $T) Invoke-WSDiskClone -Source $S -Target $T } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['CloneOk'] })[-1]
                if (-not $r) { return }
                if ($r.CloneOk) {
                    $bad = if ($r.BadMB -gt 0) { "`n`nAten$([char]0x00E7)$([char]0x00E3)o: $($r.BadMB) MB n$([char]0x00E3)o puderam ser lidos na origem (setores com defeito) e foram gravados como zeros. Rode Corrigir erros no disco novo." } else { "`n`nNenhum setor ileg$([char]0x00ED)vel." }
                    Show-WSMessage -Message "Clone conclu$([char]0x00ED)do em $($r.Minutes) min.$bad`n`nO disco novo ficou desligado no Windows para n$([char]0x00E3)o conflitar com o original (os dois t$([char]0x00EA)m a mesma identifica$([char]0x00E7)$([char]0x00E3)o). Para usar: desligue o PC, troque o disco antigo pelo novo (ou desconecte o antigo) e ligue. Se o disco novo for maior, aumente a parti$([char]0x00E7)$([char]0x00E3)o em Gerenciamento de disco." -Title "Clonar disco" | Out-Null
                } else {
                    Show-WSMessage -Message "O clone n$([char]0x00E3)o terminou: $($r.CloneError)" -Title "Clonar disco" -Icon Error | Out-Null
                }
            } | Out-Null
        }
        'Backup' {
            $what = if ($Disk.IsSystem) { "a pasta Usu$([char]0x00E1)rios (documentos, fotos, $([char]0x00E1)rea de trabalho) e as outras parti$([char]0x00E7)$([char]0x00F5)es" } else { "todas as parti$([char]0x00E7)$([char]0x00F5)es ($vols)" }
            Show-WSMessage -Message "Escolha uma pasta em OUTRO disco (um HD externo, pendrive ou outro SSD) para receber a c$([char]0x00F3)pia de $what." -Title "Copiar arquivos" | Out-Null
            $dest = Select-WSFolder -Description "Pasta de destino do backup (em outro disco)"
            if (-not $dest) { return }
            Start-WSJob -Name "Copiando arquivos de $name" -Arguments @{ N = $Disk.Number; D = $dest } -ScriptBlock { param($N, $D) Backup-WSDiskFiles -Number $N -Destination $D } -OnComplete {
                $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Copied'] })[-1]
                if ($r) { Show-WSMessage -Message ("C$([char]0x00F3)pia conclu$([char]0x00ED)da:`n`n" + (($r.Copied | ForEach-Object { "- $_" }) -join "`n")) -Title "Copiar arquivos" | Out-Null }
            } | Out-Null
        }
    }
}

function Update-WSHardwarePage {
    $sync.UI.HwDisks.Children.Clear()
    [void]$sync.UI.HwDisks.Children.Add((New-WSText -Text "Lendo os discos..." -Brush SubTextBrush))
    $sync.UI.HwInfo.Children.Clear()
    [void]$sync.UI.HwInfo.Children.Add((New-WSText -Text "Lendo o hardware..." -Brush SubTextBrush))
    Start-WSJob -Background -Name "Lendo a sa$([char]0x00FA)de dos discos" -ScriptBlock { @(Get-WSDiskHealth) } -OnComplete {
        $list = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Media'] })
        $h = $sync.UI.HwDisks
        $h.Children.Clear()
        if ($list.Count -eq 0) { [void]$h.Children.Add((New-WSText -Text "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler os discos." -Brush SubTextBrush)); return }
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
        if (-not $hw) { [void]$h.Children.Add((New-WSText -Text "N$([char]0x00E3)o foi poss$([char]0x00ED)vel ler o hardware." -Brush SubTextBrush)); return }
        $g = New-WSUniformGrid -Columns 2 -MinItemWidth 380
        if ($hw.CPU) { [void]$g.Children.Add((New-WSKeyValueCard -Title "Processador" -Icon 0xE950 -Data $hw.CPU)) }
        if ($hw.RAM) {
            $ram = [ordered]@{}
            foreach ($k in $hw.RAM.Keys) { $ram[$k] = $hw.RAM[$k] }
            $i = 1
            foreach ($m in @($hw.RAMModules)) { $ram["Pente $i"] = (@($m.Size, $m.Speed, $m.Maker, $m.Part, $(if ($m.Slot) { "($($m.Slot))" })) | Where-Object { $_ }) -join '  '; $i++ }
            [void]$g.Children.Add((New-WSKeyValueCard -Title "Mem$([char]0x00F3)ria RAM" -Icon 0xE964 -Data $ram))
            if (@($hw.MemTop).Count) {
                $top = [ordered]@{}
                $i = 1
                foreach ($m in @($hw.MemTop)) { $top["$i. $($m.Name)"] = Format-WSSize $m.Bytes; $i++ }
                $memCard = New-WSKeyValueCard -Title "Quem est$([char]0x00E1) usando a mem$([char]0x00F3)ria (maior para menor)" -Icon 0xE964 -Data $top
                [void]$memCard.Child.Children.Add((New-WSBrowserMemoryRow))
                [void]$g.Children.Add($memCard)
            }
        }
        if ($hw.Board) { [void]$g.Children.Add((New-WSKeyValueCard -Title "Placa-m$([char]0x00E3)e e BIOS" -Icon 0xE977 -Data $hw.Board)) }
        foreach ($v in @($hw.GPU)) {
            if (-not $v) { continue }
            [void]$g.Children.Add((New-WSKeyValueCard -Title "Placa de v$([char]0x00ED)deo" -Icon 0xE7F4 -Data ([ordered]@{ "Modelo" = $v.Name; "Mem$([char]0x00F3)ria de v$([char]0x00ED)deo" = $v.VRAM; "Driver" = (@($v.Driver, $v.Date) | Where-Object { $_ }) -join '  de  '; "Tela" = $v.Mode })))
        }
        if ($hw.Battery) { [void]$g.Children.Add((New-WSKeyValueCard -Title "Bateria" -Icon 0xE83F -Data $hw.Battery)) }
        [void]$h.Children.Add($g)
        $sync.UI.MemTestResult.Text = if ($mt) { "$([char]0x00DA)ltimo teste: $($mt.Date) - " + $(if ($mt.Ok) { "nenhum erro encontrado" } else { "FORAM ENCONTRADOS ERROS. A mem$([char]0x00F3)ria pode estar com defeito." }) } else { "Nenhum teste de mem$([char]0x00F3)ria feito neste computador ainda." }
        if ($mt -and -not $mt.Ok) { $sync.UI.MemTestResult.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'DangerBrush') }
    } | Out-Null
}

function Build-WSHardwarePage {
    param($Page)
    $actions = New-WSWrap
    [void]$actions.Children.Add((New-WSButton -Text "Atualizar" -Icon 0xE72C -OnClick { Update-WSHardwarePage }))
    [void]$actions.Children.Add((New-WSButton -Text "Relat$([char]0x00F3)rio completo" -Icon 0xE9F9 -ToolTip "Gera um relat$([char]0x00F3)rio do sistema em HTML" -OnClick {
                Start-WSJob -Name "Gerando relat$([char]0x00F3)rio do sistema" -ScriptBlock { New-WSReport -Type System } | Out-Null
            }))
    [void]$actions.Children.Add((New-WSButton -Text "Informa$([char]0x00E7)$([char]0x00F5)es do sistema" -Icon 0xE946 -OnClick { Start-Process msinfo32.exe }))
    [void]$Page.Toolbar.Children.Add($actions)
    $body = $Page.Body

    [void]$body.Children.Add((New-WSSectionHeader -Title "Sa$([char]0x00FA)de dos discos" -Subtitle "Dados SMART informados pelo pr$([char]0x00F3)prio disco: estado, temperatura, vida $([char]0x00FA)til (SSD), horas ligado e erros." -Icon 0xEDA2))
    $sync.UI.HwDisks = New-WSStack
    [void]$body.Children.Add($sync.UI.HwDisks)
    $dw = New-WSWrap
    [void]$dw.Children.Add((New-WSButton -Text "Verificar erros no disco $env:SystemDrive" -Icon 0xE9D9 -ToolTip "chkdsk /scan: s$([char]0x00F3) leitura, n$([char]0x00E3)o precisa reiniciar" -OnClick {
                Start-WSJob -Name "Verificando o disco $env:SystemDrive" -ScriptBlock { Start-WSDiskScan } -OnComplete {
                    $ok = @($args[0])[-1]
                    $msg = if ($ok) { "Nenhum problema encontrado no disco $env:SystemDrive." } else { "Foram encontrados problemas. Veja os detalhes em Mostrar registro e use Recursos e reparos > Verificar e reparar o sistema." }
                    Show-WSMessage -Message $msg -Title "Verifica$([char]0x00E7)$([char]0x00E3)o do disco" | Out-Null
                } | Out-Null
            }))
    [void]$body.Children.Add($dw)

    [void]$body.Children.Add((New-WSSectionHeader -Title "Teste de mem$([char]0x00F3)ria" -Subtitle "O Diagn$([char]0x00F3)stico de Mem$([char]0x00F3)ria do Windows testa a RAM antes de o Windows carregar. Leva de 10 a 30 minutos e o resultado aparece aqui depois." -Icon 0xE964))
    $mc = New-WSCard
    $ms = New-WSStack
    $sync.UI.MemTestResult = New-WSText -Text "Verificando o $([char]0x00FA)ltimo resultado..." -Weight SemiBold -Wrap -Margin '0,0,0,12'
    [void]$ms.Children.Add($sync.UI.MemTestResult)
    $mb = New-WSWrap
    [void]$mb.Children.Add((New-WSButton -Text "Reiniciar e testar agora" -Icon 0xE777 -Kind Primary -OnClick {
                if (-not (Confirm-WSAction -Message "Salve seus arquivos. O computador vai reiniciar e testar a mem$([char]0x00F3)ria (10 a 30 minutos). Continuar?" -Title "Teste de mem$([char]0x00F3)ria")) { return }
                Start-WSJob -Name "Agendando o teste de mem$([char]0x00F3)ria" -ScriptBlock { Start-WSMemoryTest -RestartNow } | Out-Null
            }))
    [void]$mb.Children.Add((New-WSButton -Text "Testar no pr$([char]0x00F3)ximo rein$([char]0x00ED)cio" -Icon 0xE823 -OnClick {
                Start-WSJob -Name "Agendando o teste de mem$([char]0x00F3)ria" -ScriptBlock { Start-WSMemoryTest } -OnComplete {
                    if (@($args[0])[-1] -eq 'scheduled') { Show-WSMessage -Message "Pronto! O teste roda automaticamente na pr$([char]0x00F3)xima vez que o computador reiniciar." -Title "Teste de mem$([char]0x00F3)ria" | Out-Null }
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
        $age = if ($b.AgeYears -ge 3) { "BIOS com $($b.AgeYears) anos: vale conferir se h$([char]0x00E1) vers$([char]0x00E3)o nova (corre$([char]0x00E7)$([char]0x00F5)es de seguran$([char]0x00E7)a, compatibilidade com mem$([char]0x00F3)rias e processadores)." } elseif ($b.AgeYears) { "BIOS com $($b.AgeYears) ano(s)." } else { '' }
        $sync.UI.BiosNote.Text = ("Modo de inicializa$([char]0x00E7)$([char]0x00E3)o: " + $(if ($b.Firmware -eq 'UEFI') { 'UEFI' } else { 'Legacy (BIOS antiga)' }) + ". " + $age).Trim()
    } | Out-Null
}

function Start-WSBiosCheck {
    Start-WSJob -Name "Procurando atualiza$([char]0x00E7)$([char]0x00E3)o da BIOS" -ScriptBlock { Find-WSBiosUpdate } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['SupportUrl'] })[-1]
        if (-not $r) { return }
        $sync.BiosSupportUrl = $r.SupportUrl
        $b = $r.BiosInfo
        $msg = "Placa: $($b.Board)`nBIOS atual: $($b.Version)" + $(if ($b.Date) { " de $($b.Date)" } else { '' }) + "`n`n"
        if ($r.CatalogDriver) {
            $msg += "O Windows Update tem uma BIOS/UEFI mais nova: $($r.CatalogDriver.Title) (vers$([char]0x00E3)o $($r.CatalogDriver.Version)). Ela $([char]0x00E9) instalada pelo Windows Update no pr$([char]0x00F3)ximo rein$([char]0x00ED)cio (v$([char]0x00E1) em Atualiza$([char]0x00E7)$([char]0x00F5)es > Procurar).`n`n"
        } else {
            $msg += "$($r.Note)`n`n"
        }
        $msg += "Compare a vers$([char]0x00E3)o acima com a mais nova no site oficial. Para atualizar use $($r.Tool).`n`nCuidados: n$([char]0x00E3)o desligue o PC durante a atualiza$([char]0x00E7)$([char]0x00E3)o, use nobreak se tiver, e n$([char]0x00E3)o atualize em notebook sem o carregador.`n`nAbrir a p$([char]0x00E1)gina oficial do fabricante agora?"
        if (Confirm-WSAction -Message $msg -Title "Atualiza$([char]0x00E7)$([char]0x00E3)o da BIOS") { Start-Process $r.SupportUrl }
    } | Out-Null
}

function Start-WSFullBackup {
    $start = [Environment]::GetFolderPath('MyDocuments')
    $folder = Select-WSFolder -Description "Escolha onde salvar o backup completo (de prefer$([char]0x00EA)ncia um pendrive ou outro disco)" -Start $start
    if (-not $folder) { return }
    $dest = Join-Path $folder ("Backup_{0}_{1}" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd'))
    Start-WSJob -Name "Fazendo backup completo" -Arguments @{ Destination = $dest } -ScriptBlock { param($Destination) Backup-WSFullSystem -Destination $Destination } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['FullPath'] })[-1]
        if ($r) {
            $k = if ($r.HasKey) { "`n- a chave do Windows gravada na placa" } else { '' }
            Show-WSMessage -Message "Backup salvo em:`n$($r.FullPath)`n`n- $($r.DriverCount) drivers (pasta Drivers)`n- dados da BIOS e da placa-m$([char]0x00E3)e$k`n- configura$([char]0x00E7)$([char]0x00E3)o de inicializa$([char]0x00E7)$([char]0x00E3)o (BCD)`n- lista de todos os dispositivos`n`nO arquivo do chip da BIOS n$([char]0x00E3)o pode ser lido com seguran$([char]0x00E7)a pelo Windows; se precisar, o site do fabricante tem a BIOS original. Veja LEIA-ME.txt." -Title "Backup completo" | Out-Null
        }
    } | Out-Null
}

#endregion

#region Profiles.ps1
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
            'aplicado' { Set-WSMarker $sync.Markers['tweaks'][$k] "J$([char]0x00E1) aplicado" 'SuccessBrush' }
            'parcial' { Set-WSMarker $sync.Markers['tweaks'][$k] "Parcial" 'WarningBrush' }
            'nao' { Set-WSMarker $sync.Markers['tweaks'][$k] "N$([char]0x00E3)o aplicado" 'SubTextBrush' }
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
        else { Set-WSMarker $sync.Markers['features'][$k] "N$([char]0x00E3)o instalado" 'SubTextBrush' }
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
        if (-not $scan) { Show-WSMessage -Message "N$([char]0x00E3)o foi poss$([char]0x00ED)vel escanear o PC. Veja o registro para detalhes." -Title "Escanear o PC" -Icon Warning | Out-Null; return }
        $sync.LastScan = $scan
        $sync.TweakStates = $scan.ScanTweaks
        $sync.FeatureStates = $scan.ScanFeatures
        Set-WSTweakMarkers -States $scan.ScanTweaks
        Set-WSFeatureMarkers -States $scan.ScanFeatures
        Update-WSAppxStatus
        if ($sync.Controls['toggles']) { Update-WSToggleStates }
        $msg = "Resultado do escaneamento ($($scan.When)):`n`n" +
        "  - Ajustes j$([char]0x00E1) aplicados: $(@($scan.Applied).Count) de $(@($scan.ScanTweaks.Keys).Count)`n" +
        "  - Ajustes parciais: $(@($scan.Partial).Count)`n" +
        "  - Apps nativos j$([char]0x00E1) removidos: $(@($scan.Removed).Count) de $(@($scan.ScanAppx.Keys).Count)`n" +
        "  - Recursos do Windows ativados: $(@($scan.FeaturesOn).Count)`n"
        if (@($scan.ScanApps).Count) { $msg += "  - Programas do cat$([char]0x00E1)logo instalados: $(@($scan.ScanApps).Count)`n" }
        if ($sync.UI.ScanSummary) { $sync.UI.ScanSummary.Text = ($msg -replace "`n`n", "`n").Trim() }
        if ($sync.ScanSaveAs) {
            $p = ConvertTo-WSScanProfile -Scan $scan -Name $sync.ScanSaveAs -Theme $sync.Theme
            $file = Save-WSProfile -Name $sync.ScanSaveAs -Data $p
            Update-WSProfileList
            Show-WSMessage -Message ($msg + "`nPerfil '$($sync.ScanSaveAs)' salvo com o estado deste PC, as personaliza$([char]0x00E7)$([char]0x00F5)es e o tema do WINSPEED:`n$file`n`nCarregue o perfil em outro PC (ou na ISO personalizada) para repetir tudo.") -Title "Escanear o PC" | Out-Null
        } else {
            $msg += "`nOs selos 'J$([char]0x00E1) aplicado', 'Instalado' e 'Ativado' aparecem em cada tela.`n`nMarcar na tela Ajustes s$([char]0x00F3) o que j$([char]0x00E1) est$([char]0x00E1) aplicado neste PC?"
            if (Confirm-WSAction -Message $msg -Title "Escanear o PC") {
                $n = Select-WSAppliedTweaks
                Write-WSLog "$n ajuste(s) j$([char]0x00E1) aplicados foram marcados na tela Ajustes." -Level OK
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
    Show-WSMessage -Message "Perfil '$name' salvo com a sua sele$([char]0x00E7)$([char]0x00E3)o de apps, ajustes, bloatware, recursos, personaliza$([char]0x00E7)$([char]0x00F5)es e o tema:`n$file" -Title "Perfis" | Out-Null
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
                    $f = [string]$this.Tag
                    $sync.UI.NavIso.IsChecked = $true
                    Initialize-WSPage -Name Iso
                    Import-WSIsoProfile -Path $f
                }))
        [void]$btns.Children.Add((New-WSButton -Text "Excluir" -Icon 0xE74D -Tag $p.Path -Margin '0' -OnClick {
                    $f = [string]$this.Tag
                    if (Confirm-WSAction -Message "Excluir o perfil $([IO.Path]::GetFileNameWithoutExtension($f))?" -Title "Perfis") {
                        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
                        Update-WSProfileList
                    }
                }))
        $badge = if ($p.Origin -eq 'escaneamento') { "Escaneado do PC" } else { "Minha sele$([char]0x00E7)$([char]0x00E3)o" }
        [void]$list.Children.Add((New-WSListRow -Icon 0xE77B -Title $p.Name -Detail "Salvo em $($p.Saved): $($p.Counts)" -Badge $badge -BadgeBrush $(if ($p.Origin -eq 'escaneamento') { 'AccentBrush' } else { 'SuccessBrush' }) -Right $btns))
    }
}

function New-WSProfilesSection {
    <#
    .SYNOPSIS
        Secao "Escanear o PC e perfis" da tela Configuracoes.
    #>
    param($Body)
    [void]$Body.Children.Add((New-WSSectionHeader -Title "Escanear o PC e perfis" -Subtitle "Descubra o que j$([char]0x00E1) est$([char]0x00E1) configurado neste PC (ajustes, apps nativos, recursos, personaliza$([char]0x00E7)$([char]0x00E3)o) e salve como perfil, junto com o tema do WINSPEED. Carregue o perfil depois, em outro PC ou na ISO personalizada." -Icon 0xE773))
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
    [void]$r.Children.Add((New-WSButton -Text "Escanear o PC e salvar perfil" -Icon 0xE773 -Kind Primary -ToolTip "L$([char]0x00EA) o que j$([char]0x00E1) est$([char]0x00E1) aplicado no PC e grava como perfil" -OnClick {
                $apps = Confirm-WSAction -Message "Incluir tamb$([char]0x00E9)m os programas instalados (pelo WinGet)? Isso deixa o escaneamento um pouco mais lento." -Title "Escanear o PC"
                Start-WSPcScan -SaveAs (Get-WSProfileNameInput) -IncludeApps:$apps
            }))
    [void]$r.Children.Add((New-WSButton -Text "S$([char]0x00F3) escanear" -Icon 0xE773 -OnClick { Start-WSPcScan }))
    [void]$r.Children.Add((New-WSButton -Text "Salvar minha sele$([char]0x00E7)$([char]0x00E3)o como perfil" -Icon 0xE74E -OnClick { Save-WSSelectionProfile }))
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

#endregion

#region Security.ps1
# ============================================================================
#  Tela Seguranca: analise do svchost.exe (as exclusoes do Defender ficam em Defender.ps1)
# ============================================================================

function Build-WSSecurityPage {
    param($Page)
    $body = $Page.Body
    $head = New-WSSectionHeader -Title "An$([char]0x00E1)lise do svchost" -Icon 0xEA18 -Subtitle "O svchost.exe $([char]0x00E9) o programa do Windows que roda os servi$([char]0x00E7)os, por isso $([char]0x00E9) normal ter dezenas abertos. Malwares costumam imitar o nome dele ou se esconder dentro dele."
    if (Test-WSNew $WSPages.Security.Novo) { [void]$head.Children[0].Children.Add((New-WSBadge -Text 'NOVO')) }
    [void]$body.Children.Add($head)
    $card = New-WSStack
    [void]$card.Children.Add((New-WSText -Wrap -Size 12.5 -Text "A an$([char]0x00E1)lise confere: pasta e assinatura de cada svchost aberto, quem o abriu, nomes parecidos (scvhost, svch0st...), a DLL de cada servi$([char]0x00E7)o e as DLLs carregadas agora. Ela s$([char]0x00F3) l$([char]0x00EA): n$([char]0x00E3)o encerra, n$([char]0x00E3)o apaga e n$([char]0x00E3)o envia nada."))
    $actions = New-WSWrap -Margin '0,14,0,0'
    $sync.UI.SvcHostRun = New-WSButton -Text "Analisar o svchost" -Icon 0xE721 -Kind Primary -OnClick { Start-WSSvcHostAnalysis }
    [void]$actions.Children.Add($sync.UI.SvcHostRun)
    $sync.UI.SvcHostCopy = New-WSButton -Text "Copiar relat$([char]0x00F3)rio" -Icon 0xE8C8 -OnClick {
        try { [System.Windows.Clipboard]::SetText((Get-WSSvcHostReport -Result $sync.SvcHostResult)); Set-WSStatus -Text "Relat$([char]0x00F3)rio copiado" -Percent -2 }
        catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel copiar o relat$([char]0x00F3)rio: $($_.Exception.Message)" -Level WARN }
    }
    $sync.UI.SvcHostCopy.Visibility = 'Collapsed'
    [void]$actions.Children.Add($sync.UI.SvcHostCopy)
    [void]$actions.Children.Add((New-WSButton -Text "Seguran$([char]0x00E7)a do Windows" -Icon 0xE72E -ToolTip "Abre o antiv$([char]0x00ED)rus do Windows para fazer uma verifica$([char]0x00E7)$([char]0x00E3)o completa" -OnClick { Start-Process 'windowsdefender:' }))
    [void]$card.Children.Add($actions)
    [void]$body.Children.Add((New-WSCard -Child $card))
    $sync.UI.SvcHostResults = New-WSStack
    [void]$body.Children.Add($sync.UI.SvcHostResults)
    [void]$body.Children.Add((New-WSText -Size 12 -Brush SubTextBrush -Wrap -Margin '0,4,0,0' -Text "Esta an$([char]0x00E1)lise aponta sinais suspeitos e n$([char]0x00E3)o substitui o antiv$([char]0x00ED)rus."))
    New-WSDefenderSection -Body $body
}

function Start-WSSvcHostAnalysis {
    try { $mod = Get-WSModuleText -Name svchost } catch { Show-WSMessage -Message $_.Exception.Message -Title "An$([char]0x00E1)lise do svchost" -Icon Warning | Out-Null; return }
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
    $detail = "$($Result.Processes) processos, $($Result.Services) servi$([char]0x00E7)os e $($Result.Files) arquivos conferidos em $($Result.Time)."
    if ($Result.Protected) { $detail += " $($Result.Protected) svchost s$([char]0x00E3)o protegidos pelo Windows: deles foi conferido o que o Windows deixa ver, sem a lista de DLLs carregadas." }
    if ($Result.State -ne 'ok') { $detail += "`nN$([char]0x00E3)o apague nem encerre por conta pr$([char]0x00F3)pria: pesquise o arquivo no VirusTotal e fa$([char]0x00E7)a uma verifica$([char]0x00E7)$([char]0x00E3)o completa com o seu antiv$([char]0x00ED)rus." }
    [void]$list.Children.Add((New-WSListRow -Icon $icon -IconBrush $brush -Title $title -Detail $detail))

    $sections = @(
        @{ State = 'bad'; Badge = "SUSPEITO"; Icon = 0xE7BA; Brush = 'DangerBrush' },
        @{ State = 'warn'; Badge = "CONFERIR"; Icon = 0xE7BA; Brush = 'WarningBrush' },
        @{ State = 'info'; Badge = "INFORMA$([char]0x00C7)$([char]0x00C3)O"; Icon = 0xE946; Brush = 'SubTextBrush' }
    )
    foreach ($s in $sections) {
        foreach ($it in @($Result.Items | Where-Object State -eq $s.State)) {
            $right = $null
            if ($it.Sha256) {
                $right = New-WSStack -Orientation Horizontal
                [void]$right.Children.Add((New-WSButton -Text "Abrir pasta" -Icon 0xE838 -Margin '0,0,8,0' -Tag $it.Path -OnClick { Start-Process explorer.exe -ArgumentList "/select,`"$($this.Tag)`"" }))
                [void]$right.Children.Add((New-WSButton -Text "VirusTotal" -Icon 0xE721 -Margin '0' -Tag $it.Sha256 -ToolTip "Pesquisa a identifica$([char]0x00E7)$([char]0x00E3)o (SHA-256) no site. O arquivo n$([char]0x00E3)o $([char]0x00E9) enviado." -OnClick { Start-Process "https://www.virustotal.com/gui/file/$($this.Tag)" }))
            }
            $text = if ($it.Path) { "$($it.Detail)`n$($it.Path)" } else { $it.Detail }
            [void]$list.Children.Add((New-WSListRow -Icon $s.Icon -IconBrush $s.Brush -Title $it.Title -Detail $text -Badge $s.Badge -BadgeBrush $s.Brush -Right $right))
        }
    }
}

function Get-WSSvcHostReport {
    param($Result)
    $lines = @("WINSPEED - An$([char]0x00E1)lise do svchost em $($Result.Time)",
        "$($Result.Processes) processos, $($Result.Services) servi$([char]0x00E7)os, $($Result.Files) arquivos. Suspeitos: $($Result.Bad). Para conferir: $($Result.Warn).", '')
    foreach ($it in $Result.Items) {
        $lines += "[$($it.State)] $($it.Title): $($it.Detail)"
        if ($it.Path) { $lines += "    $($it.Path)" }
        if ($it.Sha256) { $lines += "    SHA-256: $($it.Sha256)" }
    }
    return $lines -join "`r`n"
}

#endregion

#region Users.ps1
# ============================================================================
#  Configuracoes: atalho na Area de Trabalho e usuarios do Windows
# ============================================================================

function New-WSShortcutSection {
    param($Body)
    [void]$Body.Children.Add((New-WSSectionHeader -Title "Atalho na $([char]0x00C1)rea de Trabalho" -Subtitle "Abre o WINSPEED com dois cliques, sempre na vers$([char]0x00E3)o mais nova (como administrador)." -Icon 0xE8A7))
    $card = New-WSCard
    $st = New-WSStack
    $has = Test-Path (Get-WSDesktopShortcutPath)
    $sync.UI.ShortcutInfo = New-WSText -Text $(if ($has) { "O atalho WINSPEED j$([char]0x00E1) est$([char]0x00E1) na $([char]0x00C1)rea de Trabalho." } else { "Ainda n$([char]0x00E3)o h$([char]0x00E1) atalho na $([char]0x00C1)rea de Trabalho." }) -Size 12 -Brush $(if ($has) { 'SuccessBrush' } else { 'SubTextBrush' }) -Margin '0,0,0,8'
    [void]$st.Children.Add($sync.UI.ShortcutInfo)
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text $(if ($has) { "Recriar atalho" } else { "Criar atalho na $([char]0x00C1)rea de Trabalho" }) -Icon 0xE8A7 -Kind Primary -OnClick {
                try {
                    $l = New-WSDesktopShortcut
                    $sync.UI.ShortcutInfo.Text = "Atalho criado: $l"
                    $sync.UI.ShortcutInfo.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SuccessBrush')
                } catch { Show-WSMessage -Message "N$([char]0x00E3)o foi poss$([char]0x00ED)vel criar o atalho: $($_.Exception.Message)" -Icon Warning | Out-Null }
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
    [void]$Body.Children.Add((New-WSSectionHeader -Title "Usu$([char]0x00E1)rios do Windows" -Subtitle "Renomeie, adicione ou remova contas deste computador. A conta em uso e o $([char]0x00FA)ltimo administrador ficam protegidos." -Icon 0xE716))
    $card = New-WSCard
    $st = New-WSStack
    $row = New-WSWrap
    [void]$row.Children.Add((New-WSButton -Text "Adicionar usu$([char]0x00E1)rio" -Icon 0xE8FA -Kind Primary -OnClick { Show-WSNewUserDialog }))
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
    $users = @(try { Get-WSLocalUsers } catch { Write-WSLog "Usu$([char]0x00E1)rios: $($_.Exception.Message)" -Level WARN })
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
        $tags = @($(if ($u.Admin) { "Administrador" } else { "Padr$([char]0x00E3)o" }))
        if ($u.Microsoft) { $tags += "conta Microsoft" }
        if ($u.Current) { $tags += "em uso agora" }
        if (-not $u.Enabled) { $tags += "desativada" }
        if ($u.LastLogon) { $tags += "$([char]0x00FA)ltimo acesso $($u.LastLogon)" }
        if ($u.ProfilePath) { $tags += $u.ProfilePath }
        [void]$info.Children.Add((New-WSText -Text ($tags -join "  $([char]0x00B7)  ") -Size 11.5 -Brush SubTextBrush -Wrap))
        [System.Windows.Controls.Grid]::SetColumn($info, 0)
        [void]$g.Children.Add($info)
        $btns = New-WSStack -Orientation Horizontal
        $btns.VerticalAlignment = 'Center'
        [void]$btns.Children.Add((New-WSButton -Text "Renomear" -Icon 0xE8AC -Tag $u -Margin '0,0,6,0' -OnClick { Start-WSRenameUser -User $this.Tag }))
        $adm = New-WSButton -Text $(if ($u.Admin) { "Tornar padr$([char]0x00E3)o" } else { "Tornar administrador" }) -Icon 0xE7EF -Tag $u -Margin '0,0,6,0' -OnClick { Start-WSToggleAdmin -User $this.Tag }
        $adm.IsEnabled = -not $u.Current
        [void]$btns.Children.Add($adm)
        $rm = New-WSButton -Text "Remover" -Icon 0xE74D -Kind Danger -Tag $u -Margin '0' -OnClick { Start-WSRemoveUser -User $this.Tag }
        $rm.IsEnabled = -not $u.Current -and -not $u.BuiltIn
        if ($u.Current) { $rm.ToolTip = "N$([char]0x00E3)o d$([char]0x00E1) para remover a conta em uso" }
        [void]$btns.Children.Add($rm)
        [System.Windows.Controls.Grid]::SetColumn($btns, 1)
        [void]$g.Children.Add($btns)
        $b.Child = $g
        [void]$list.Children.Add($b)
    }
}

function Start-WSRenameUser {
    param($User)
    $new = Read-WSText -Title "Renomear usu$([char]0x00E1)rio" -Message "Novo nome de login de '$($User.Name)' (at$([char]0x00E9) 20 caracteres). A pasta $($User.ProfilePath) continua com o nome antigo; isso $([char]0x00E9) normal e n$([char]0x00E3)o atrapalha.$(if ($User.Microsoft) { "`n`nEsta $([char]0x00E9) uma conta Microsoft: o nome mostrado na tela de entrada vem da conta Microsoft (account.microsoft.com)." })" -Default $User.Name -Action "Continuar"
    if ($null -eq $new) { return }
    $new = $new.Trim()
    $full = Read-WSText -Title "Renomear usu$([char]0x00E1)rio" -Message "Nome completo exibido na tela de entrada (pode ter espa$([char]0x00E7)os e acentos). Deixe igual ao login se preferir." -Default $(if ($User.FullName) { $User.FullName } else { $new }) -Action "Renomear"
    if ($null -eq $full) { return }
    try {
        [void](Rename-WSLocalUser -Name $User.Name -NewName $new -FullName $full.Trim())
        Show-WSMessage -Message "Pronto. O novo nome aparece na tela de entrada depois de sair da conta ou reiniciar." -Title "Renomear usu$([char]0x00E1)rio" | Out-Null
    } catch { Show-WSMessage -Message "N$([char]0x00E3)o foi poss$([char]0x00ED)vel renomear: $($_.Exception.Message)" -Title "Renomear usu$([char]0x00E1)rio" -Icon Warning | Out-Null }
    Update-WSUserList
}

function Start-WSToggleAdmin {
    param($User)
    $to = -not $User.Admin
    $msg = if ($to) { "Dar permiss$([char]0x00E3)o de administrador para '$($User.Name)'? Administradores podem instalar programas e mudar qualquer configura$([char]0x00E7)$([char]0x00E3)o." } else { "Tornar '$($User.Name)' um usu$([char]0x00E1)rio padr$([char]0x00E3)o (sem permiss$([char]0x00E3)o de administrador)?" }
    if (-not (Confirm-WSAction -Message $msg -Title "Tipo de conta")) { return }
    try { [void](Set-WSLocalUserAdmin -Name $User.Name -Admin $to) } catch { Show-WSMessage -Message $_.Exception.Message -Title "Tipo de conta" -Icon Warning | Out-Null }
    Update-WSUserList
}

function Start-WSRemoveUser {
    param($User)
    $keep = Show-WSMessage -Message "Remover a conta '$($User.Name)'.`n`nApagar tamb$([char]0x00E9)m a pasta do usu$([char]0x00E1)rio ($($User.ProfilePath)) com documentos, $([char]0x00E1)rea de trabalho, downloads e fotos?`n`nSim = apaga a conta E os arquivos`nN$([char]0x00E3)o = apaga s$([char]0x00F3) a conta e mant$([char]0x00E9)m a pasta`nCancelar = n$([char]0x00E3)o faz nada" -Title "Remover usu$([char]0x00E1)rio" -Buttons YesNoCancel -Icon Warning
    if ($keep -eq 'Cancel' -or $keep -eq 'None') { return }
    $del = ($keep -eq 'Yes')
    $what = if ($del) { "a conta e TODOS os arquivos da pasta $($User.ProfilePath)" } else { "a conta (a pasta $($User.ProfilePath) fica)" }
    if (-not (Confirm-WSTyped -Title "Remover usu$([char]0x00E1)rio" -Message "Isso apaga $what. N$([char]0x00E3)o d$([char]0x00E1) para desfazer.`n`nDigite o nome do usu$([char]0x00E1)rio para confirmar:" -Expected $User.Name -Action "Remover")) { return }
    Start-WSJob -Name "Removendo o usu$([char]0x00E1)rio $($User.Name)" -Arguments @{ N = $User.Name; D = $del } -ScriptBlock { param($N, $D) Remove-WSLocalUser -Name $N -DeleteProfile:$D } -OnComplete { Update-WSUserList } | Out-Null
}

function Show-WSNewUserDialog {
    $w = New-Object System.Windows.Window
    $w.Title = "Adicionar usu$([char]0x00E1)rio"; $w.Owner = $sync.Form; $w.WindowStartupLocation = 'CenterOwner'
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
    $name = New-Object System.Windows.Controls.TextBox; & $mk "Nome de login (at$([char]0x00E9) 20 caracteres, sem espa$([char]0x00E7)os de prefer$([char]0x00EA)ncia)" $name
    $full = New-Object System.Windows.Controls.TextBox; & $mk "Nome completo (opcional, aparece na tela de entrada)" $full
    $pw1 = New-Object System.Windows.Controls.PasswordBox; & $mk "Senha (deixe em branco para entrar sem senha)" $pw1
    $pw2 = New-Object System.Windows.Controls.PasswordBox; & $mk "Repita a senha" $pw2
    $adm = New-Object System.Windows.Controls.CheckBox
    $adm.Content = "Administrador (pode instalar programas e mudar configura$([char]0x00E7)$([char]0x00F5)es)"; $adm.Margin = '0,0,0,14'
    $adm.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
    [void]$s.Children.Add($adm)
    $err = New-WSText -Text "" -Size 12 -Brush DangerBrush -Wrap -Margin '0,0,0,8'
    [void]$s.Children.Add($err)
    $row = New-WSStack -Orientation Horizontal
    $row.HorizontalAlignment = 'Right'
    $script:WSNewUser = $null
    [void]$row.Children.Add((New-WSButton -Text "Criar usu$([char]0x00E1)rio" -Kind Primary -Tag @{ W = $w; N = $name; F = $full; P1 = $pw1; P2 = $pw2; A = $adm; E = $err } -OnClick {
                $t = $this.Tag
                $n = $t.N.Text.Trim()
                $e = Test-WSUserName $n
                if (-not $e -and $t.P1.Password -ne $t.P2.Password) { $e = "As senhas n$([char]0x00E3)o s$([char]0x00E3)o iguais." }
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
        Show-WSMessage -Message "Usu$([char]0x00E1)rio '$($u.Name)' criado. Ele aparece na tela de entrada; a pasta dele $([char]0x00E9) criada no primeiro acesso." -Title "Adicionar usu$([char]0x00E1)rio" | Out-Null
    } catch { Show-WSMessage -Message "N$([char]0x00E3)o foi poss$([char]0x00ED)vel criar: $($_.Exception.Message)" -Title "Adicionar usu$([char]0x00E1)rio" -Icon Warning | Out-Null }
    Update-WSUserList
}

#endregion

#region Window.ps1
# ============================================================================
#  Janela principal: navegacao, pesquisa, registro e temporizador
# ============================================================================

$WSPages = [ordered]@{
    Home      = @{ Nav = 'NavHome'; Title = "In$([char]0x00ED)cio"; Subtitle = "Vis$([char]0x00E3)o geral do seu PC e otimiza$([char]0x00E7)$([char]0x00F5)es com um clique"; Build = 'Build-WSHomePage'; Search = $false }
    Apps      = @{ Nav = 'NavApps'; Title = "Instalar apps"; Subtitle = "Mais de 330 programas instalados em lote"; Build = 'Build-WSAppsPage'; Search = $true }
    Tweaks    = @{ Nav = 'NavTweaks'; Title = "Ajustes"; Subtitle = "Desempenho, privacidade e jogos (tudo revers$([char]0x00ED)vel)"; Build = 'Build-WSTweaksPage'; Search = $true }
    Customize = @{ Nav = 'NavCustomize'; Title = "Personalizar"; Subtitle = "Prefer$([char]0x00EA)ncias do Windows aplicadas na hora"; Build = 'Build-WSCustomizePage'; Search = $true }
    Bloat     = @{ Nav = 'NavBloat'; Title = "Remover bloatware"; Subtitle = "Apps que v$([char]0x00EA)m com o Windows e que voc$([char]0x00EA) dispensa"; Build = 'Build-WSBloatPage'; Search = $true }
    Cleanup   = @{ Nav = 'NavCleanup'; Title = "Limpeza"; Subtitle = "Libere espa$([char]0x00E7)o apagando arquivos desnecess$([char]0x00E1)rios"; Build = 'Build-WSCleanupPage'; Search = $false }
    Startup   = @{ Nav = 'NavStartup'; Title = "Inicializa$([char]0x00E7)$([char]0x00E3)o"; Subtitle = "Escolha quais programas abrem junto com o Windows"; Build = 'Build-WSStartupPage'; Search = $false }
    Security  = @{ Nav = 'NavSecurity'; Title = "Seguran$([char]0x00E7)a"; Subtitle = "Procura sinais de malware no svchost e administra as exclus$([char]0x00F5)es do Windows Defender"; Build = 'Build-WSSecurityPage'; Search = $false; Novo = '2026-12-26' }
    Repair    = @{ Nav = 'NavRepair'; Title = "Recursos e reparos"; Subtitle = "Reparos do sistema, recursos opcionais e pain$([char]0x00E9)is cl$([char]0x00E1)ssicos"; Build = 'Build-WSRepairPage'; Search = $false }
    Updates   = @{ Nav = 'NavUpdates'; Title = "Atualiza$([char]0x00E7)$([char]0x00F5)es"; Subtitle = "Controle como o Windows Update funciona"; Build = 'Build-WSUpdatesPage'; Search = $false }
    Drivers   = @{ Nav = 'NavDrivers'; Title = "Drivers"; Subtitle = "Encontre dispositivos com problema, atualize e fa$([char]0x00E7)a backup dos drivers"; Build = 'Build-WSDriversPage'; Search = $false }
    Hardware  = @{ Nav = 'NavHardware'; Title = "Hardware"; Subtitle = "Sa$([char]0x00FA)de dos discos, processador, mem$([char]0x00F3)ria, placa-m$([char]0x00E3)e, v$([char]0x00ED)deo e teste de mem$([char]0x00F3)ria"; Build = 'Build-WSHardwarePage'; Search = $false }
    Network   = @{ Nav = 'NavNetwork'; Title = "Rede e energia"; Subtitle = "DNS, ferramentas de rede e planos de energia"; Build = 'Build-WSNetworkPage'; Search = $false }
    Iso       = @{ Nav = 'NavIso'; Title = "ISO personalizada"; Subtitle = "Crie uma instala$([char]0x00E7)$([char]0x00E3)o do Windows mais leve, sem bloatware e sem exig$([char]0x00EA)ncias"; Build = 'Build-WSIsoPage'; Search = $false }
    Settings  = @{ Nav = 'NavSettings'; Title = "Configura$([char]0x00E7)$([char]0x00F5)es"; Subtitle = "Prefer$([char]0x00EA)ncias do WINSPEED, atalho, usu$([char]0x00E1)rios do Windows, perfis e backup"; Build = 'Build-WSSettingsPage'; Search = $false }
}

# Como cada tela atualiza o que mostra depois que uma acao muda o PC
$WSPageRefresh = @{
    Cleanup   = { Start-WSCleanupAnalysis }
    Startup   = { Update-WSStartupList }
    Bloat     = { Update-WSAppxStatus }
    Apps      = { Update-WSAppInventory }
    Tweaks    = { Update-WSTweakStatus }
    Repair    = { Update-WSFeatureStatus }
    Customize = { Update-WSToggleStates }
    Drivers   = { Update-WSDriverProblems; Update-WSInstalledDrivers }
    Hardware  = { Update-WSHardwarePage }
    Network   = { Update-WSNetAdapterList }
}

function Set-WSPagesStale {
    <#
    .SYNOPSIS
        Marca as telas ja abertas como desatualizadas depois de uma acao.
        A tela atual so e marcada se a acao nao atualizou a tela sozinha.
    #>
    param([bool]$CurrentHandled)
    if (-not $sync.StalePages) { $sync.StalePages = @{} }
    foreach ($n in @($sync.Pages.Keys)) {
        if (-not $WSPageRefresh.ContainsKey($n)) { continue }
        if ($n -eq $sync.CurrentPage -and $CurrentHandled) { continue }
        $sync.StalePages[$n] = $true
    }
}

function Update-WSStalePage {
    param([string]$Name)
    if (-not $sync.StalePages -or -not $sync.StalePages[$Name]) { return }
    $sync.StalePages.Remove($Name)
    try { & $WSPageRefresh[$Name] } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel atualizar a tela ${Name}: $($_.Exception.Message)" -Level WARN }
}

function Initialize-WSPage {
    <#
    .SYNOPSIS
        Cria a pagina na primeira vez em que ela e necessaria.
    #>
    param([string]$Name)
    if ($sync.Pages[$Name]) { return $sync.Pages[$Name] }
    $root = New-Object System.Windows.Controls.Grid
    $r0 = New-Object System.Windows.Controls.RowDefinition; $r0.Height = [System.Windows.GridLength]::Auto
    $r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = (New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star))
    [void]$root.RowDefinitions.Add($r0); [void]$root.RowDefinitions.Add($r1)
    $toolbar = New-WSStack -Margin '0,0,12,6'
    [void]$root.Children.Add($toolbar)
    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = 'Auto'
    $scroll.HorizontalScrollBarVisibility = 'Disabled'
    $scroll.Padding = '0,0,12,16'
    $body = New-WSStack
    $scroll.Content = $body
    [System.Windows.Controls.Grid]::SetRow($scroll, 1)
    [void]$root.Children.Add($scroll)
    $root.Visibility = 'Collapsed'
    [void]$sync.UI.PageHost.Children.Add($root)
    $page = @{ Root = $root; Toolbar = $toolbar; Body = $body; Scroll = $scroll }
    $sync.Pages[$Name] = $page
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $WSPages[$Name].Build $page
    } catch {
        Write-WSLog "Erro ao montar a p$([char]0x00E1)gina ${Name}: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" -Level ERROR
    }
    Write-WSLog ("P$([char]0x00E1)gina {0} carregada em {1} ms" -f $Name, $sw.ElapsedMilliseconds)
    try { Restore-WSPageSelection -Name $Name } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel restaurar a sele$([char]0x00E7)$([char]0x00E3)o: $($_.Exception.Message)" -Level WARN }
    return $page
}

function Show-WSPage {
    param([string]$Name)
    $info = $WSPages[$Name]
    $sync.UI.Form.Cursor = [System.Windows.Input.Cursors]::Wait
    $page = Initialize-WSPage -Name $Name
    $sync.UI.Form.Cursor = $null
    foreach ($p in $sync.Pages.Values) { $p.Root.Visibility = 'Collapsed' }
    $page.Root.Visibility = 'Visible'
    $sync.CurrentPage = $Name
    $sync.UI.PageTitle.Text = $info.Title
    $sync.UI.PageSubtitle.Text = $info.Subtitle
    $sync.UI.SearchHost.Visibility = if ($info.Search) { 'Visible' } else { 'Collapsed' }
    if ($sync.UI.SearchBox.Text) { $sync.UI.SearchBox.Text = '' } else { Update-WSFilter }
    $page.Scroll.ScrollToTop()
    if ($Name -eq 'Home' -and $sync.HealthStale) { $sync.HealthStale = $false; Update-WSHealthAsync }
    Update-WSStalePage -Name $Name
}

function Update-WSFilter {
    $page = $sync.CurrentPage
    $query = Remove-WSDiacritics $sync.UI.SearchBox.Text
    $sync.UI.SearchPlaceholder.Visibility = if ($sync.UI.SearchBox.Text) { 'Collapsed' } else { 'Visible' }
    if (-not $sync.Filter -or -not $sync.Filter[$page]) { return }
    $visibleByCategory = @{}
    foreach ($e in $sync.Filter[$page]) {
        $show = (-not $query) -or $e.Text.Contains($query)
        if ($page -eq 'Apps') {
            if ($sync.AppCategory -and $e.Category -ne $sync.AppCategory) { $show = $false }
            if ($sync.OnlySelected -and -not $e.CheckBox.IsChecked) { $show = $false }
            if ($show) { $visibleByCategory[$e.Category] = $true }
        }
        $e.Container.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
    }
    if ($page -eq 'Apps' -and $sync.AppGroups) {
        foreach ($cat in $sync.AppGroups.Keys) {
            $sync.AppGroups[$cat].Visibility = if ($visibleByCategory[$cat]) { 'Visible' } else { 'Collapsed' }
        }
    }
}

function Switch-WSLogPanel {
    if ($sync.UI.LogPanel.Visibility -eq 'Visible') {
        $sync.UI.LogPanel.Visibility = 'Collapsed'
        $sync.UI.LogButtonText.Text = "Mostrar registro"
    } else {
        $sync.UI.LogPanel.Visibility = 'Visible'
        $sync.UI.LogButtonText.Text = "Ocultar registro"
        $sync.UI.LogBox.ScrollToEnd()
    }
}

function Update-WSUi {
    # Registro de atividades
    # Registro colorido como no terminal: OK verde, WARN amarelo, ERROR vermelho
    $line = $null
    $n = 0
    $box = $sync.UI.LogBox
    $doc = $box.Document
    while ($n -lt 300 -and $sync.LogQueue.TryDequeue([ref]$line)) {
        $n++
        [void]$sync.LogText.AppendLine($line)
        $p = New-Object System.Windows.Documents.Paragraph
        $p.Margin = '0'
        $run = New-Object System.Windows.Documents.Run($line)
        $brush = if ($line -match '^\[[\d:]+\] (OK|WARN|ERROR)') { switch ($Matches[1]) { 'OK' { 'SuccessBrush' } 'WARN' { 'WarningBrush' } 'ERROR' { 'DangerBrush' } } } else { $null }
        if ($brush) { $run.SetResourceReference([System.Windows.Documents.TextElement]::ForegroundProperty, $brush) }
        [void]$p.Inlines.Add($run)
        [void]$doc.Blocks.Add($p)
    }
    if ($n -gt 0) {
        while ($doc.Blocks.Count -gt 2000) { [void]$doc.Blocks.Remove($doc.Blocks.FirstBlock) }
        if ($sync.LogText.Length -gt 300000) { [void]$sync.LogText.Remove(0, $sync.LogText.Length - 200000) }
        $box.ScrollToEnd()
    }
    Update-WSStatusBar
    Update-WSJobs
    $cv = if ($sync.Busy -and -not $sync.Cancelling) { 'Visible' } else { 'Collapsed' }
    if ($sync.UI.BtnCancelJob -and $sync.UI.BtnCancelJob.Visibility -ne $cv) { $sync.UI.BtnCancelJob.Visibility = $cv }
    Update-WSRestartIndicator
    if ($sync.HealthStale -and $sync.CurrentPage -eq 'Home' -and -not $sync.Busy) { $sync.HealthStale = $false; Update-WSHealthAsync }
    if ($sync.StalePages -and $sync.StalePages.Count -gt 0 -and -not $sync.Busy) { Update-WSStalePage -Name $sync.CurrentPage }
    if ($sync.SpeedRunning) { Update-WSSpeedGauge }
    # Salva a selecao do usuario quando ela muda (no maximo a cada 2 segundos)
    if (-not $sync.LastSelSave -or ((Get-Date) - $sync.LastSelSave).TotalSeconds -ge 2) { $sync.LastSelSave = Get-Date; Save-WSAutoSelection }
}

function Update-WSStatusBar {
    $st = $sync.Status
    $text = [string]$st.Text
    if ($sync.Busy -and $sync.BusySince) {
        # O tempo correndo mostra que a tarefa esta viva, mesmo num passo demorado
        $elapsed = (Get-Date) - $sync.BusySince
        $text = "{0} - {1}:{2:00}" -f $text, [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds
    }
    if ($sync.UI.StatusText.Text -ne $text) { $sync.UI.StatusText.Text = $text }
    $bar = $sync.UI.StatusProgress
    if ($st.Percent -eq -2 -or ($st.State -ne 'busy' -and -not $sync.Busy)) {
        $bar.Visibility = 'Collapsed'
    } else {
        $bar.Visibility = 'Visible'
        if ($st.Percent -lt 0) { $bar.IsIndeterminate = $true } else { $bar.IsIndeterminate = $false; $bar.Value = $st.Percent }
    }
    $dot = switch ($st.State) { 'busy' { 'WarningBrush' } 'error' { 'DangerBrush' } default { 'SuccessBrush' } }
    if ($sync.LastDot -ne $dot) {
        $sync.UI.StatusDot.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, $dot)
        $sync.LastDot = $dot
    }
}

# ---------------------------------------------------- Reiniciar/desligar ----
function Update-WSRestartIndicator {
    $pending = [bool]$sync.RestartNeeded -or [bool]$sync.OsRestartPending
    if ($sync.RestartShown -eq $pending) { return }
    $sync.RestartShown = $pending
    if ($pending) {
        $sync.UI.RestartDot.Visibility = 'Visible'
        $sync.UI.RestartButtonText.Text = "Reiniciar (pendente)"
        $sync.UI.BtnRestart.ToolTip = "Algumas altera$([char]0x00E7)$([char]0x00F5)es s$([char]0x00F3) ter$([char]0x00E3)o efeito depois de reiniciar o computador"
    } else {
        $sync.UI.RestartDot.Visibility = 'Collapsed'
        $sync.UI.RestartButtonText.Text = "Reiniciar"
        $sync.UI.BtnRestart.ToolTip = "Reiniciar, abrir a BIOS/UEFI ou desligar o computador"
    }
}

function Start-WSPendingRebootCheck {
    Start-WSJob -Background -Name "Verificando rein$([char]0x00ED)cio pendente" -ScriptBlock { Test-WSPendingReboot } -OnComplete {
        $r = @($args[0] | Where-Object { $_ -and $_.PSObject.Properties['Pending'] })[0]
        if (-not $r) { return }
        # So o que o Windows informa; "Alteracoes feitas pelo WINSPEED" vem de $sync.RestartNeeded
        $os = @($r.Reasons | Where-Object { $_ -notlike "Altera*WINSPEED" })
        $sync.OsRestartPending = $os.Count -gt 0
        $sync.RestartReasons = $os
    } | Out-Null
}

function Show-WSRestartPanel {
    $info = "Salve seus arquivos abertos antes de continuar."
    if ($sync.RestartNeeded -or $sync.OsRestartPending) {
        $why = if ($sync.RestartReasons) { " (" + ((@($sync.RestartReasons) | Select-Object -Unique) -join ', ') + ")" } else { "" }
        $info = "O Windows est$([char]0x00E1) aguardando um rein$([char]0x00ED)cio para concluir altera$([char]0x00E7)$([char]0x00F5)es$why. " + $info
    }
    $sync.UI.RestartInfo.Text = $info
    $opts = $sync.UI.RestartOptions
    if ($opts.Children.Count -eq 0) {
        foreach ($o in @(
                @{ T = "Reiniciar agora"; D = "Fecha os programas e reinicia o Windows"; I = 0xE777; M = 'Restart'; K = 'Primary' },
                @{ T = "Reiniciar na BIOS/UEFI"; D = "Abre a configura$([char]0x00E7)$([char]0x00E3)o da placa-m$([char]0x00E3)e (boot, virtualiza$([char]0x00E7)$([char]0x00E3)o, XMP)"; I = 0xE950; M = 'Firmware'; K = 'Secondary' },
                @{ T = "Op$([char]0x00E7)$([char]0x00F5)es avan$([char]0x00E7)adas de inicializa$([char]0x00E7)$([char]0x00E3)o"; D = "Modo de seguran$([char]0x00E7)a, reparo de inicializa$([char]0x00E7)$([char]0x00E3)o e restaura$([char]0x00E7)$([char]0x00E3)o"; I = 0xE90F; M = 'Advanced'; K = 'Secondary' },
                @{ T = "Desligar"; D = "Desliga o computador"; I = 0xE7E8; M = 'Shutdown'; K = 'Secondary' })) {
            $tile = New-WSActionTile -Title $o.T -Description $o.D -Icon $o.I -Tag $o.M -Width 410 -Kind $o.K -OnClick { Invoke-WSRestartChoice -Mode ([string]$this.Tag) }
            $tile.Margin = '0,0,0,8'
            [void]$opts.Children.Add($tile)
        }
    }
    $sync.UI.RestartOverlay.Visibility = 'Visible'
}

function Hide-WSRestartPanel { $sync.UI.RestartOverlay.Visibility = 'Collapsed' }

function Invoke-WSRestartChoice {
    param([string]$Mode)
    if ($sync.Busy) {
        $answer = Show-WSMessage -Message "Uma tarefa ainda est$([char]0x00E1) em andamento e pode ficar incompleta. Continuar mesmo assim?" -Title "Tarefa em andamento" -Buttons YesNo -Icon Warning
        if ($answer -ne 'Yes') { return }
    }
    $label = switch ($Mode) { 'Restart' { "reiniciar" } 'Firmware' { "reiniciar na BIOS/UEFI" } 'Advanced' { "reiniciar nas op$([char]0x00E7)$([char]0x00F5)es avan$([char]0x00E7)adas" } 'Shutdown' { "desligar" } }
    if (-not (Confirm-WSAction -Message "Os programas abertos ser$([char]0x00E3)o fechados e o computador vai $label agora. Continuar?" -Title "Confirmar")) { return }
    try {
        Write-WSLog "Usu$([char]0x00E1)rio escolheu: $label" -Level OK
        Restart-WSComputer -Mode $Mode
        Hide-WSRestartPanel
        Set-WSStatus -Text "O computador vai $label em instantes..." -Percent -2
    } catch {
        Write-WSLog $_.Exception.Message -Level WARN
        Show-WSMessage -Message $_.Exception.Message -Title "N$([char]0x00E3)o foi poss$([char]0x00ED)vel $label" -Icon Warning | Out-Null
    }
}

function Get-WSWindowFit {
    <#
    .SYNOPSIS
        Calcula tamanho, minimos e escala da janela para caber na area util do monitor (tela sem a barra de tarefas).
    .DESCRIPTION
        O layout precisa de pelo menos 1040 x 560. Em telas menores que isso o conteudo e reduzido por igual,
        para nenhum botao ficar cortado.
    #>
    param([double]$AreaWidth, [double]$AreaHeight)
    # 1.0, 1280.0 e 820.0 com casa decimal: com inteiro o PowerShell 5.1 arredonda o resultado
    $scale = [Math]::Min(1.0, [Math]::Min($AreaWidth / 1040, $AreaHeight / 560))
    $scale = [Math]::Max(0.6, $scale)
    return [pscustomobject]@{
        Width     = [Math]::Min(1280.0, $AreaWidth)
        Height    = [Math]::Min(820.0, $AreaHeight)
        MinWidth  = [Math]::Min(1040 * $scale, $AreaWidth)
        MinHeight = [Math]::Min(660.0, $AreaHeight)
        Scale     = $scale
    }
}

function Get-WSScreenArea {
    <#
    .SYNOPSIS
        Area util, nas unidades do WPF, do monitor onde a janela esta (ou onde vai abrir: o do cursor do mouse).
    #>
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $handle = (New-Object System.Windows.Interop.WindowInteropHelper($sync.Form)).Handle
        $screen = if ($handle -ne [IntPtr]::Zero) { [System.Windows.Forms.Screen]::FromHandle($handle) } else { [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position) }
        # Pixels para unidades do WPF: depende da escala do Windows (125%, 150%...)
        $f = [System.Windows.SystemParameters]::PrimaryScreenWidth / [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
        $a = $screen.WorkingArea
        if ($a.Width -gt 0 -and $a.Height -gt 0) { return New-Object System.Windows.Rect(($a.X * $f), ($a.Y * $f), ($a.Width * $f), ($a.Height * $f)) }
    } catch { }
    return [System.Windows.SystemParameters]::WorkArea
}

function Set-WSWindowFit {
    <#
    .SYNOPSIS
        Ajusta a janela ao monitor. Com a janela ja aberta, so encolhe e reposiciona se ela passar da tela.
    #>
    param($Area = (Get-WSScreenArea))
    $w = $sync.Form
    $fit = Get-WSWindowFit -AreaWidth $Area.Width -AreaHeight $Area.Height
    $w.MinWidth = $fit.MinWidth
    $w.MinHeight = $fit.MinHeight
    if (-not $w.IsLoaded) {
        $w.Width = $fit.Width
        $w.Height = $fit.Height
    } elseif ($w.WindowState -eq 'Normal') {
        if ($w.Width -gt $Area.Width) { $w.Width = $Area.Width }
        if ($w.Height -gt $Area.Height) { $w.Height = $Area.Height }
        $w.Left = [Math]::Max($Area.Left, [Math]::Min($w.Left, $Area.Right - $w.Width))
        $w.Top = [Math]::Max($Area.Top, [Math]::Min($w.Top, $Area.Bottom - $w.Height))
    }
    $sync.UI.RootBorder.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($fit.Scale, $fit.Scale)
    # O modo Display so e nitido sem escala
    $mode = if ($fit.Scale -lt 1) { 'Ideal' } else { 'Display' }
    [System.Windows.Media.TextOptions]::SetTextFormattingMode($w, $mode)
    [System.Windows.Shell.WindowChrome]::GetWindowChrome($w).CaptionHeight = 56 * $fit.Scale
    $sync.WorkArea = [System.Windows.SystemParameters]::WorkArea
}

function Initialize-WSWindow {
    [xml]$xml = $inputXML
    $reader = New-Object System.Xml.XmlNodeReader $xml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    $sync.Form = $window
    $sync.UI.Form = $window
    $sync.Pages = @{}
    foreach ($node in $xml.SelectNodes('//*')) {
        $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        if ($name) { $sync.UI[$name] = $window.FindName($name) }
    }

    $settings = Get-WSSettings
    $sync.PackageManager = $settings.packageManager
    Set-WSTheme -Theme $settings.theme
    $sync.UI.VersionLabel.Text = "Vers$([char]0x00E3)o $($sync.version)"
    $window.Title = "WINSPEED $($sync.version)"

    # Botoes da janela
    $sync.UI.BtnMinimize.Add_Click({ $sync.Form.WindowState = 'Minimized' })
    $sync.UI.BtnMaximize.Add_Click({
            $sync.Form.WindowState = if ($sync.Form.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
        })
    $sync.UI.BtnClose.Add_Click({ $sync.Form.Close() })
    $window.Add_StateChanged({
            if ($sync.Form.WindowState -eq 'Maximized') {
                $sync.UI.RootBorder.Margin = '7'
                $sync.UI.MaximizeIcon.Text = [string][char]0xE923
            } else {
                $sync.UI.RootBorder.Margin = '0'
                $sync.UI.MaximizeIcon.Text = [string][char]0xE922
            }
        })
    $window.Add_Closing({
            if ($sync.Busy) {
                $answer = Show-WSMessage -Message "Uma tarefa ainda est$([char]0x00E1) em andamento. Fechar agora pode deix$([char]0x00E1)-la incompleta. Fechar mesmo assim?" -Title "Fechar o WINSPEED" -Buttons YesNo -Icon Warning
                if ($answer -ne 'Yes') { $_.Cancel = $true }
            }
        })

    Set-WSWindowFit

    # Tema
    $sync.UI.ThemeSwitch.Add_Click({
            $theme = if ($sync.UI.ThemeSwitch.IsChecked) { 'Dark' } else { 'Light' }
            Set-WSTheme -Theme $theme
            Save-WSSettings
        })

    # Navegacao
    foreach ($name in $WSPages.Keys) {
        $nav = $sync.UI[$WSPages[$name].Nav]
        if (Test-WSNew $WSPages[$name].Novo) {
            # Sem cor propria: o texto acompanha a cor do botao do menu
            $label = New-Object System.Windows.Controls.TextBlock
            $label.Text = $WSPages[$name].Title
            $row = New-WSStack -Orientation Horizontal
            [void]$row.Children.Add($label)
            [void]$row.Children.Add((New-WSBadge -Text 'NOVO'))
            $nav.Content = $row
        }
        $nav.Add_Checked({
                foreach ($k in $WSPages.Keys) {
                    if ($WSPages[$k].Nav -eq $this.Name) { Show-WSPage -Name $k; break }
                }
            })
    }

    # Pesquisa
    $sync.UI.SearchBox.Add_TextChanged({ Update-WSFilter })

    # Grades que se adaptam a largura da janela
    $sync.UI.PageHost.Add_SizeChanged({ Update-WSResponsive })

    # Registro
    $sync.UI.BtnToggleLog.Add_Click({ Switch-WSLogPanel })
    $sync.UI.BtnCancelJob.Add_Click({ Stop-WSCurrentJob })

    # Reiniciar / desligar
    $sync.UI.BtnRestart.Add_Click({ Show-WSRestartPanel })
    $sync.UI.BtnRestartClose.Add_Click({ Hide-WSRestartPanel })
    $sync.UI.RestartOverlay.Add_MouseLeftButtonDown({
            if ($_.OriginalSource -eq $sync.UI.RestartOverlay) { Hide-WSRestartPanel }
        })

    # Temporizador da interface
    $sync.Timer = New-Object System.Windows.Threading.DispatcherTimer
    $sync.Timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $sync.Timer.Add_Tick({
            # Resolucao, escala ou barra de tarefas mudou com a janela aberta
            try {
                if ($sync.WorkArea -ne [System.Windows.SystemParameters]::WorkArea) { Set-WSWindowFit }
                Update-WSUi
            } catch {
                $e = $_.Exception.Message
                if ($sync.LastTimerError -ne $e) { $sync.LastTimerError = $e; Write-WSLog "Erro no temporizador: $e" -Level ERROR }
            }
        })

    # Atalhos de teclado: Ctrl+F pesquisa, F5 recarrega informacoes
    $window.Add_KeyDown({
            if ($_.Key -eq 'Escape' -and $sync.UI.RestartOverlay.Visibility -eq 'Visible') { Hide-WSRestartPanel; return }
            if ($_.Key -eq 'F' -and ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control)) {
                if ($sync.UI.SearchHost.Visibility -eq 'Visible') { [void]$sync.UI.SearchBox.Focus() }
            }
        })

    return $window
}

#endregion

$sync.configs.apps = @'
{
  "dotnet10": {
    "name": ".NET Desktop Runtime 10",
    "category": "Ferramentas Microsoft",
    "description": "Runtime do .NET 10 para aplicativos de desktop.",
    "winget": "Microsoft.DotNet.DesktopRuntime.10",
    "choco": "dotnet-10.0-runtime",
    "link": "https://dotnet.microsoft.com/download/dotnet/10.0",
    "foss": true
  },
  "dotnet6": {
    "name": ".NET Desktop Runtime 6",
    "category": "Ferramentas Microsoft",
    "description": "Runtime do .NET 6 para aplicativos de desktop.",
    "winget": "Microsoft.DotNet.DesktopRuntime.6",
    "choco": "dotnet-6.0-runtime",
    "link": "https://dotnet.microsoft.com/download/dotnet/6.0",
    "foss": true
  },
  "dotnet8": {
    "name": ".NET Desktop Runtime 8",
    "category": "Ferramentas Microsoft",
    "description": "Runtime do .NET 8 para aplicativos de desktop.",
    "winget": "Microsoft.DotNet.DesktopRuntime.8",
    "choco": "dotnet-8.0-runtime",
    "link": "https://dotnet.microsoft.com/download/dotnet/8.0",
    "foss": true
  },
  "dotnet9": {
    "name": ".NET Desktop Runtime 9",
    "category": "Ferramentas Microsoft",
    "description": "Runtime do .NET 9 para aplicativos de desktop.",
    "winget": "Microsoft.DotNet.DesktopRuntime.9",
    "choco": "dotnet-9.0-runtime",
    "link": "https://dotnet.microsoft.com/download/dotnet/9.0",
    "foss": true
  },
  "7zip": {
    "name": "7-Zip",
    "category": "Utilit\u00e1rios",
    "description": "Compactador de arquivos gratuito e de c\u00f3digo aberto (7z, zip, rar).",
    "winget": "7zip.7zip",
    "choco": "7zip",
    "link": "https://www.7-zip.org/",
    "foss": true
  },
  "abdownloadmanager": {
    "name": "AB Download Manager",
    "category": "Utilit\u00e1rios",
    "description": "Gerenciador de downloads de c\u00f3digo aberto com acelera\u00e7\u00e3o e agendamento.",
    "winget": "amir1376.ABDownloadManager",
    "choco": "ab-download-manager",
    "link": "https://abdownloadmanager.com/",
    "foss": true
  },
  "adobe": {
    "name": "Adobe Acrobat Reader",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Leitor de PDF gratuito da Adobe.",
    "winget": "Adobe.Acrobat.Reader.64-bit",
    "choco": "adobereader",
    "link": "https://www.adobe.com/acrobat/pdf-reader.html",
    "foss": false
  },
  "adobecc": {
    "name": "Adobe Creative Cloud",
    "category": "Multim\u00eddia",
    "description": "Instalador dos apps da Adobe (Photoshop, Premiere etc.).",
    "winget": "Adobe.CreativeCloud",
    "choco": "adobe-creative-cloud",
    "link": "https://www.adobe.com/br/creativecloud.html",
    "foss": false
  },
  "advancedip": {
    "name": "Advanced IP Scanner",
    "category": "Ferramentas Pro",
    "description": "Escaneia a rede local e lista os dispositivos conectados.",
    "winget": "Famatech.AdvancedIPScanner",
    "choco": "advanced-ip-scanner",
    "link": "https://www.advanced-ip-scanner.com/",
    "foss": false
  },
  "aimp": {
    "name": "AIMP (Music Player)",
    "category": "Multim\u00eddia",
    "description": "Player de m\u00fasicas leve e completo.",
    "winget": "AIMP.AIMP",
    "choco": "aimp",
    "link": "https://www.aimp.ru/",
    "foss": false
  },
  "java21": {
    "name": "Amazon Corretto 21 (LTS)",
    "category": "Desenvolvimento",
    "description": "Java 21 LTS (OpenJDK Amazon Corretto).",
    "winget": "Amazon.Corretto.21.JDK",
    "choco": "corretto21jdk",
    "link": "https://aws.amazon.com/corretto",
    "foss": true
  },
  "java25": {
    "name": "Amazon Corretto 25 (LTS)",
    "category": "Desenvolvimento",
    "description": "Java 25 LTS (OpenJDK Amazon Corretto).",
    "winget": "Amazon.Corretto.25.JDK",
    "choco": "corretto25jdk",
    "link": "https://aws.amazon.com/corretto",
    "foss": true
  },
  "java8": {
    "name": "Amazon Corretto 8 (LTS)",
    "category": "Desenvolvimento",
    "description": "Java 8 (OpenJDK Amazon Corretto).",
    "winget": "Amazon.Corretto.8.JDK",
    "choco": "corretto8jdk",
    "link": "https://aws.amazon.com/corretto",
    "foss": true
  },
  "angryipscanner": {
    "name": "Angry IP Scanner",
    "category": "Ferramentas Pro",
    "description": "Escaneador de IPs e portas r\u00e1pido e de c\u00f3digo aberto.",
    "winget": "angryziber.AngryIPScanner",
    "choco": "angryip",
    "link": "https://angryip.org/",
    "foss": true
  },
  "anydesk": {
    "name": "AnyDesk",
    "category": "Utilit\u00e1rios",
    "description": "Acesso remoto r\u00e1pido a outros computadores.",
    "winget": "AnyDesk.AnyDesk",
    "choco": "anydesk",
    "link": "https://anydesk.com/",
    "foss": false
  },
  "arc": {
    "name": "Arc",
    "category": "Navegadores",
    "description": "Navegador moderno com organiza\u00e7\u00e3o por espa\u00e7os.",
    "winget": "TheBrowserCompany.Arc",
    "choco": "na",
    "link": "https://arc.net/",
    "foss": false
  },
  "audacity": {
    "name": "Audacity",
    "category": "Multim\u00eddia",
    "description": "Editor e gravador de \u00e1udio gratuito.",
    "winget": "Audacity.Audacity",
    "choco": "audacity",
    "link": "https://www.audacityteam.org/",
    "foss": true
  },
  "autohotkey": {
    "name": "AutoHotkey",
    "category": "Utilit\u00e1rios",
    "description": "Linguagem de automa\u00e7\u00e3o para atalhos e macros.",
    "winget": "AutoHotkey.AutoHotkey",
    "choco": "autohotkey",
    "link": "https://www.autohotkey.com/",
    "foss": true
  },
  "autoruns": {
    "name": "Autoruns",
    "category": "Ferramentas Microsoft",
    "description": "Mostra tudo que inicia com o Windows (Sysinternals).",
    "winget": "Microsoft.Sysinternals.Autoruns",
    "choco": "autoruns",
    "link": "https://learn.microsoft.com/en-us/sysinternals/downloads/autoruns",
    "foss": false
  },
  "battlenet": {
    "name": "Battle.net",
    "category": "Jogos",
    "description": "Launcher dos jogos da Blizzard.",
    "winget": "Blizzard.BattleNet",
    "choco": "na",
    "link": "https://battle.net",
    "foss": false
  },
  "betterbird": {
    "name": "Betterbird",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Vers\u00e3o melhorada do Thunderbird.",
    "winget": "Betterbird.Betterbird",
    "choco": "betterbird",
    "link": "https://www.betterbird.eu/",
    "foss": true
  },
  "blender": {
    "name": "Blender (3D Graphics)",
    "category": "Multim\u00eddia",
    "description": "Modelagem, anima\u00e7\u00e3o e renderiza\u00e7\u00e3o 3D.",
    "winget": "BlenderFoundation.Blender",
    "choco": "blender",
    "link": "https://www.blender.org/",
    "foss": true
  },
  "etcher": {
    "name": "balenaEtcher",
    "category": "Utilit\u00e1rios",
    "description": "Grava imagens em pendrives e cart\u00f5es SD.",
    "winget": "Balena.Etcher",
    "choco": "etcher",
    "link": "https://etcher.balena.io/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "bleachbit": {
    "name": "BleachBit",
    "category": "Utilit\u00e1rios",
    "description": "Limpa arquivos tempor\u00e1rios e rastros de uso.",
    "winget": "BleachBit.BleachBit",
    "choco": "bleachbit",
    "link": "https://www.bleachbit.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "blurautoclicker": {
    "name": "BlurAutoClicker",
    "category": "Utilit\u00e1rios",
    "description": "Auto clicker simples e preciso.",
    "winget": "Blur009.BlurAutoClicker",
    "choco": "na",
    "link": "https://autoclicker.blur009.com/",
    "foss": true
  },
  "brave": {
    "name": "Brave",
    "category": "Navegadores",
    "description": "Navegador focado em privacidade com bloqueio de an\u00fancios.",
    "winget": "Brave.Brave",
    "choco": "brave",
    "link": "https://www.brave.com",
    "foss": true
  },
  "androidstudio": {
    "name": "Android Studio",
    "category": "Desenvolvimento",
    "description": "Ambiente oficial para criar apps Android.",
    "winget": "Google.AndroidStudio",
    "choco": "androidstudio",
    "link": "https://developer.android.com/studio",
    "foss": false,
    "novo": "2026-12-26"
  },
  "arduinoide": {
    "name": "Arduino IDE",
    "category": "Desenvolvimento",
    "description": "Programa placas Arduino e compat\u00edveis.",
    "winget": "ArduinoSA.IDE.stable",
    "choco": "arduino",
    "link": "https://www.arduino.cc/en/software",
    "foss": true,
    "novo": "2026-12-26"
  },
  "bruno": {
    "name": "Bruno",
    "category": "Desenvolvimento",
    "description": "Cliente de APIs de c\u00f3digo aberto, alternativa ao Postman.",
    "winget": "Bruno.Bruno",
    "choco": "bruno",
    "link": "https://www.usebruno.com/",
    "foss": true
  },
  "bulkcrapuninstaller": {
    "name": "Bulk Crap Uninstaller",
    "category": "Utilit\u00e1rios",
    "description": "Desinstala v\u00e1rios programas de uma vez, removendo sobras.",
    "winget": "Klocman.BulkCrapUninstaller",
    "choco": "bulk-crap-uninstaller",
    "link": "https://www.bcuninstaller.com/",
    "foss": true
  },
  "calibre": {
    "name": "Calibre",
    "category": "Multim\u00eddia",
    "description": "Gerencia e converte e-books.",
    "winget": "calibre.calibre",
    "choco": "calibre",
    "link": "https://calibre-ebook.com/",
    "foss": true
  },
  "canva": {
    "name": "Canva",
    "category": "Multim\u00eddia",
    "description": "Design gr\u00e1fico f\u00e1cil para redes sociais e apresenta\u00e7\u00f5es.",
    "winget": "Canva.Canva",
    "choco": "na",
    "link": "https://www.canva.com/pt_br/",
    "foss": false
  },
  "capcut": {
    "name": "CapCut",
    "category": "Multim\u00eddia",
    "description": "Editor de v\u00eddeo f\u00e1cil com efeitos e legendas autom\u00e1ticas.",
    "winget": "ByteDance.CapCut",
    "choco": "na",
    "link": "https://www.capcut.com/",
    "foss": false
  },
  "cemu": {
    "name": "Cemu",
    "category": "Jogos",
    "description": "Emulador de Wii U.",
    "winget": "Cemu.Cemu",
    "choco": "cemu",
    "link": "https://cemu.info/",
    "foss": true
  },
  "chatgpt": {
    "name": "ChatGPT Desktop",
    "category": "Desenvolvimento",
    "description": "Aplicativo do ChatGPT para Windows.",
    "winget": "msstore:9NT1R1C2HH7J",
    "choco": "na",
    "link": "https://openai.com/chatgpt/download/",
    "foss": false
  },
  "chatterino": {
    "name": "Chatterino",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Cliente de chat para a Twitch.",
    "winget": "ChatterinoTeam.Chatterino",
    "choco": "chatterino",
    "link": "https://www.chatterino.com/",
    "foss": true
  },
  "chrome": {
    "name": "Chrome",
    "category": "Navegadores",
    "description": "Navegador do Google.",
    "winget": "Google.Chrome",
    "choco": "googlechrome",
    "link": "https://www.google.com/chrome/",
    "foss": false
  },
  "chromium": {
    "name": "Chromium",
    "category": "Navegadores",
    "description": "Vers\u00e3o de c\u00f3digo aberto do Chrome.",
    "winget": "Hibbiki.Chromium",
    "choco": "chromium",
    "link": "https://www.chromium.org/",
    "foss": true
  },
  "cinebenchr23": {
    "name": "Cinebench R23",
    "category": "Ferramentas Pro",
    "description": "Teste de desempenho de CPU.",
    "winget": "Maxon.CinebenchR23",
    "choco": "na",
    "link": "https://www.maxon.net/en/cinebench",
    "foss": false
  },
  "claude-code": {
    "name": "Claude Code",
    "category": "Desenvolvimento",
    "description": "Assistente de programa\u00e7\u00e3o com IA no terminal (Anthropic).",
    "winget": "Anthropic.ClaudeCode",
    "choco": "claude-code",
    "link": "https://code.claude.com/",
    "foss": false
  },
  "claude": {
    "name": "Claude Desktop",
    "category": "Desenvolvimento",
    "description": "Aplicativo do Claude (Anthropic) para Windows.",
    "winget": "Anthropic.Claude",
    "choco": "claude",
    "link": "https://claude.ai/download",
    "foss": false
  },
  "CloudflareWARP": {
    "name": "Cloudflare WARP",
    "category": "Utilit\u00e1rios",
    "description": "VPN gratuita e DNS 1.1.1.1 da Cloudflare.",
    "winget": "Cloudflare.Warp",
    "choco": "warp",
    "link": "https://one.one.one.one",
    "foss": false
  },
  "cmake": {
    "name": "CMake",
    "category": "Desenvolvimento",
    "description": "Sistema de build multiplataforma para C/C++.",
    "winget": "Kitware.CMake",
    "choco": "cmake",
    "link": "https://cmake.org/",
    "foss": true
  },
  "codex": {
    "name": "Codex",
    "category": "Desenvolvimento",
    "description": "Agente de programa\u00e7\u00e3o da OpenAI.",
    "winget": "OpenAI.Codex",
    "choco": "codex",
    "link": "https://developers.openai.com/codex/cli",
    "foss": true
  },
  "cpuz": {
    "name": "CPU-Z",
    "category": "Ferramentas Pro",
    "description": "Informa\u00e7\u00f5es detalhadas do processador, placa-m\u00e3e e mem\u00f3ria.",
    "winget": "CPUID.CPU-Z",
    "choco": "cpu-z",
    "link": "https://www.cpuid.com/softwares/cpu-z.html",
    "foss": false
  },
  "crystaldiskinfo": {
    "name": "Crystal Disk Info",
    "category": "Utilit\u00e1rios",
    "description": "Monitora a sa\u00fade e a temperatura de HDs e SSDs.",
    "winget": "CrystalDewWorld.CrystalDiskInfo",
    "choco": "crystaldiskinfo",
    "link": "https://crystalmark.info/en/software/crystaldiskinfo/",
    "foss": true
  },
  "crystaldiskmark": {
    "name": "Crystal Disk Mark",
    "category": "Utilit\u00e1rios",
    "description": "Testa a velocidade de leitura e grava\u00e7\u00e3o de discos.",
    "winget": "CrystalDewWorld.CrystalDiskMark",
    "choco": "crystaldiskmark",
    "link": "https://crystalmark.info/en/software/crystaldiskmark/",
    "foss": true
  },
  "Overwolf": {
    "name": "CurseForge",
    "category": "Jogos",
    "description": "Gerenciador de mods (CurseForge).",
    "winget": "Overwolf.CurseForge",
    "choco": "na",
    "link": "https://www.overwolf.com/app/overwolf-curseforge",
    "foss": false
  },
  "cursor": {
    "name": "Cursor",
    "category": "Desenvolvimento",
    "description": "Editor de c\u00f3digo com IA baseado no VS Code.",
    "winget": "Anysphere.Cursor",
    "choco": "cursoride",
    "link": "https://cursor.com/",
    "foss": false
  },
  "darktable": {
    "name": "darktable",
    "category": "Multim\u00eddia",
    "description": "Revela\u00e7\u00e3o e edi\u00e7\u00e3o de fotos RAW.",
    "winget": "darktable.darktable",
    "choco": "darktable",
    "link": "https://www.darktable.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "deezer": {
    "name": "Deezer",
    "category": "Multim\u00eddia",
    "description": "Streaming de m\u00fasicas.",
    "winget": "Deezer.Deezer",
    "choco": "na",
    "link": "https://www.deezer.com/br/",
    "foss": false
  },
  "czkawka": {
    "name": "Czkawka",
    "category": "Utilit\u00e1rios",
    "description": "Encontra arquivos duplicados e pastas vazias.",
    "winget": "qarmin.czkawka.gui",
    "choco": "na",
    "link": "https://github.com/qarmin/czkawka",
    "foss": true,
    "novo": "2026-12-26"
  },
  "deskflow": {
    "name": "Deskflow",
    "category": "Utilit\u00e1rios",
    "description": "Compartilha mouse e teclado entre computadores.",
    "winget": "Deskflow.Deskflow",
    "choco": "deskflow",
    "link": "https://github.com/deskflow/deskflow",
    "foss": true
  },
  "directx": {
    "name": "DirectX (Runtime legado)",
    "category": "Ferramentas Microsoft",
    "description": "Bibliotecas DirectX 9/10/11 exigidas por jogos antigos.",
    "winget": "Microsoft.DirectX",
    "choco": "directx",
    "link": "https://www.microsoft.com/pt-br/download/details.aspx?id=35",
    "foss": false
  },
  "discord": {
    "name": "Discord",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Chat de voz, v\u00eddeo e texto para comunidades e jogos.",
    "winget": "Discord.Discord",
    "choco": "discord",
    "link": "https://discord.com/",
    "foss": false
  },
  "dismtools": {
    "name": "DISMTools",
    "category": "Ferramentas Microsoft",
    "description": "Interface gr\u00e1fica para o DISM e imagens do Windows.",
    "winget": "CodingWondersSoftware.DISMTools.Stable",
    "choco": "dismtools",
    "link": "https://github.com/CodingWonders/DISMTools",
    "foss": true
  },
  "ddu": {
    "name": "Display Driver Uninstaller",
    "category": "Ferramentas Pro",
    "description": "Remove completamente drivers de v\u00eddeo antigos.",
    "winget": "Wagnardsoft.DisplayDriverUninstaller",
    "choco": "ddu",
    "link": "https://www.wagnardsoft.com/display-driver-uninstaller-DDU-",
    "foss": true
  },
  "sqlitebrowser": {
    "name": "DB Browser for SQLite",
    "category": "Desenvolvimento",
    "description": "Abre e edita bancos SQLite.",
    "winget": "DBBrowserForSQLite.DBBrowserForSQLite",
    "choco": "sqlitebrowser",
    "link": "https://sqlitebrowser.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "dbeaver": {
    "name": "DBeaver Community",
    "category": "Desenvolvimento",
    "description": "Gerencia v\u00e1rios tipos de banco de dados.",
    "winget": "DBeaver.DBeaver.Community",
    "choco": "dbeaver",
    "link": "https://dbeaver.io/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "dockerdesktop": {
    "name": "Docker Desktop",
    "category": "Desenvolvimento",
    "description": "Containers Docker no Windows.",
    "winget": "Docker.DockerDesktop",
    "choco": "docker-desktop",
    "link": "https://www.docker.com/products/docker-desktop/",
    "foss": false
  },
  "dorion": {
    "name": "Dorion",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Cliente leve e alternativo do Discord.",
    "winget": "SpikeHD.Dorion",
    "choco": "dorion",
    "link": "https://spikehd.dev/projects/dorion/",
    "foss": true
  },
  "ditto": {
    "name": "Ditto",
    "category": "Utilit\u00e1rios",
    "description": "Hist\u00f3rico da \u00e1rea de transfer\u00eancia.",
    "winget": "Ditto.Ditto",
    "choco": "ditto",
    "link": "https://sabrogden.github.io/Ditto/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "dropbox": {
    "name": "Dropbox",
    "category": "Utilit\u00e1rios",
    "description": "Armazenamento e sincroniza\u00e7\u00e3o de arquivos na nuvem.",
    "winget": "Dropbox.Dropbox",
    "choco": "dropbox",
    "link": "https://www.dropbox.com/desktop",
    "foss": false
  },
  "duckduckgo": {
    "name": "DuckDuckGo",
    "category": "Navegadores",
    "description": "Navegador do DuckDuckGo focado em privacidade.",
    "winget": "DuckDuckGo.DesktopBrowser",
    "choco": "na",
    "link": "https://duckduckgo.com/windows",
    "foss": false
  },
  "eaapp": {
    "name": "EA App",
    "category": "Jogos",
    "description": "Launcher dos jogos da Electronic Arts.",
    "winget": "ElectronicArts.EADesktop",
    "choco": "ea-app",
    "link": "https://www.ea.com/ea-app",
    "foss": false
  },
  "digikam": {
    "name": "digiKam",
    "category": "Multim\u00eddia",
    "description": "Organiza e edita grandes cole\u00e7\u00f5es de fotos.",
    "winget": "KDE.digiKam",
    "choco": "digikam",
    "link": "https://www.digikam.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "eartrumpet": {
    "name": "EarTrumpet (Audio)",
    "category": "Multim\u00eddia",
    "description": "Controle de volume por aplicativo na bandeja.",
    "winget": "File-New-Project.EarTrumpet",
    "choco": "eartrumpet",
    "link": "https://eartrumpet.app/",
    "foss": true
  },
  "edge": {
    "name": "Edge",
    "category": "Navegadores",
    "description": "Navegador da Microsoft.",
    "winget": "Microsoft.Edge",
    "choco": "microsoft-edge",
    "link": "https://www.microsoft.com/edge",
    "foss": false
  },
  "matrix": {
    "name": "Element",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Cliente do protocolo Matrix (Element).",
    "winget": "Element.Element",
    "choco": "element-desktop",
    "link": "https://element.io/",
    "foss": true
  },
  "es-de": {
    "name": "EmulationStation Desktop Edition",
    "category": "Jogos",
    "description": "Interface unificada para emuladores e jogos retr\u00f4.",
    "winget": "ES-DE.EmulationStation-DE",
    "choco": "na",
    "link": "https://es-de.org/",
    "foss": true
  },
  "epicgames": {
    "name": "Epic Games Launcher",
    "category": "Jogos",
    "description": "Launcher da Epic Games Store.",
    "winget": "EpicGames.EpicGamesLauncher",
    "choco": "epicgameslauncher",
    "link": "https://www.epicgames.com/store/en-US/",
    "foss": false
  },
  "duplicati": {
    "name": "Duplicati",
    "category": "Utilit\u00e1rios",
    "description": "Backup criptografado para nuvem ou disco.",
    "winget": "Duplicati.Duplicati",
    "choco": "duplicati",
    "link": "https://www.duplicati.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "everything": {
    "name": "Everything",
    "category": "Utilit\u00e1rios",
    "description": "Busca de arquivos instant\u00e2nea.",
    "winget": "voidtools.Everything",
    "choco": "everything",
    "link": "https://www.voidtools.com/",
    "foss": false
  },
  "explorerpatcher": {
    "name": "ExplorerPatcher",
    "category": "Utilit\u00e1rios",
    "description": "Restaura a barra de tarefas e o menu Iniciar do Windows 10 no Windows 11.",
    "winget": "valinet.ExplorerPatcher",
    "choco": "explorerpatcher",
    "link": "https://github.com/valinet/ExplorerPatcher",
    "foss": true
  },
  "flux": {
    "name": "F.lux",
    "category": "Utilit\u00e1rios",
    "description": "Ajusta a cor da tela conforme o hor\u00e1rio para descansar a vista.",
    "winget": "flux.flux",
    "choco": "f.lux",
    "link": "https://justgetflux.com/",
    "foss": false
  },
  "fnm": {
    "name": "Fast Node Manager",
    "category": "Desenvolvimento",
    "description": "Gerenciador r\u00e1pido de vers\u00f5es do Node.js.",
    "winget": "Schniz.fnm",
    "choco": "fnm",
    "link": "https://github.com/Schniz/fnm",
    "foss": true
  },
  "fileconverter": {
    "name": "File Converter",
    "category": "Multim\u00eddia",
    "description": "Converte arquivos pelo menu do bot\u00e3o direito.",
    "winget": "AdrienAllard.FileConverter",
    "choco": "file-converter",
    "link": "https://file-converter.io/",
    "foss": true
  },
  "files": {
    "name": "Files",
    "category": "Utilit\u00e1rios",
    "description": "Explorador de arquivos moderno com abas.",
    "winget": "FilesCommunity.Files",
    "choco": "files",
    "link": "https://files.community",
    "foss": true
  },
  "firefox": {
    "name": "Firefox",
    "category": "Navegadores",
    "description": "Navegador da Mozilla.",
    "winget": "Mozilla.Firefox",
    "choco": "firefox",
    "link": "https://www.mozilla.org/en-US/firefox/new/",
    "foss": true
  },
  "firefoxptbr": {
    "name": "Firefox (Portugu\u00eas do Brasil)",
    "category": "Navegadores",
    "description": "Firefox j\u00e1 em portugu\u00eas do Brasil.",
    "winget": "Mozilla.Firefox.pt-BR",
    "choco": "firefox",
    "link": "https://www.mozilla.org/pt-BR/firefox/",
    "foss": true
  },
  "firefoxesr": {
    "name": "Firefox ESR",
    "category": "Navegadores",
    "description": "Firefox com suporte estendido, ideal para empresas.",
    "winget": "Mozilla.Firefox.ESR",
    "choco": "FirefoxESR",
    "link": "https://www.mozilla.org/en-US/firefox/enterprise/",
    "foss": true
  },
  "floorp": {
    "name": "Floorp",
    "category": "Navegadores",
    "description": "Navegador baseado no Firefox, muito personaliz\u00e1vel.",
    "winget": "Ablaze.Floorp",
    "choco": "floorp",
    "link": "https://floorp.app/",
    "foss": true
  },
  "flameshot": {
    "name": "Flameshot",
    "category": "Multim\u00eddia",
    "description": "Captura de tela com anota\u00e7\u00f5es.",
    "winget": "Flameshot.Flameshot",
    "choco": "na",
    "link": "https://flameshot.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "foobar": {
    "name": "foobar2000 (Music Player)",
    "category": "Multim\u00eddia",
    "description": "Player de m\u00fasicas leve e altamente personaliz\u00e1vel.",
    "winget": "PeterPawlowski.foobar2000",
    "choco": "foobar2000",
    "link": "https://www.foobar2000.org/",
    "foss": false
  },
  "anki": {
    "name": "Anki",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Cart\u00f5es de memoriza\u00e7\u00e3o para estudar.",
    "winget": "Anki.Anki",
    "choco": "anki",
    "link": "https://apps.ankiweb.net/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "drawio": {
    "name": "draw.io",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Fluxogramas e diagramas sem internet.",
    "winget": "JGraph.Draw",
    "choco": "drawio",
    "link": "https://www.drawio.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "foxpdfreader": {
    "name": "Foxit PDF Reader",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Leitor de PDF leve.",
    "winget": "Foxit.FoxitReader",
    "choco": "foxitreader",
    "link": "https://www.foxit.com/pdf-reader/",
    "foss": false
  },
  "flowlauncher": {
    "name": "Flow Launcher",
    "category": "Utilit\u00e1rios",
    "description": "Busca r\u00e1pida de programas, arquivos e web.",
    "winget": "Flow-Launcher.Flow-Launcher",
    "choco": "flow-launcher",
    "link": "https://www.flowlauncher.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "fdm": {
    "name": "Free Download Manager",
    "category": "Utilit\u00e1rios",
    "description": "Gerenciador de downloads gratuito com acelera\u00e7\u00e3o.",
    "winget": "SoftDeluxe.FreeDownloadManager",
    "choco": "freedownloadmanager",
    "link": "https://www.freedownloadmanager.org/",
    "foss": false
  },
  "geforcenow": {
    "name": "GeForce NOW",
    "category": "Jogos",
    "description": "Jogos na nuvem da NVIDIA.",
    "winget": "Nvidia.GeForceNow",
    "choco": "nvidia-geforce-now",
    "link": "https://www.nvidia.com/en-us/geforce-now/",
    "foss": false
  },
  "freecad": {
    "name": "FreeCAD",
    "category": "Multim\u00eddia",
    "description": "Modelagem 3D para projetos e pe\u00e7as.",
    "winget": "FreeCAD.FreeCAD",
    "choco": "freecad",
    "link": "https://www.freecad.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "fxsound": {
    "name": "FxSound",
    "category": "Multim\u00eddia",
    "description": "Equalizador que melhora o som do PC.",
    "winget": "FxSound.FxSound",
    "choco": "fxsound",
    "link": "https://www.fxsound.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "gimp": {
    "name": "GIMP (Image Editor)",
    "category": "Multim\u00eddia",
    "description": "Editor de imagens gratuito e de c\u00f3digo aberto.",
    "winget": "GIMP.GIMP.3",
    "choco": "gimp",
    "link": "https://www.gimp.org/",
    "foss": true
  },
  "git": {
    "name": "Git",
    "category": "Desenvolvimento",
    "description": "Controle de vers\u00e3o distribu\u00eddo.",
    "winget": "Git.Git",
    "choco": "git",
    "link": "https://git-scm.com/",
    "foss": true
  },
  "gitextensions": {
    "name": "Git Extensions",
    "category": "Desenvolvimento",
    "description": "Interface gr\u00e1fica para o Git.",
    "winget": "GitExtensionsTeam.GitExtensions",
    "choco": "gitextensions",
    "link": "https://gitextensions.github.io/",
    "foss": true
  },
  "githubcli": {
    "name": "GitHub CLI",
    "category": "Desenvolvimento",
    "description": "GitHub na linha de comando.",
    "winget": "GitHub.cli",
    "choco": "gh",
    "link": "https://cli.github.com/",
    "foss": true
  },
  "githubdesktop": {
    "name": "GitHub Desktop",
    "category": "Desenvolvimento",
    "description": "Aplicativo do GitHub para gerenciar reposit\u00f3rios.",
    "winget": "GitHub.GitHubDesktop",
    "choco": "git;github-desktop",
    "link": "https://desktop.github.com/",
    "foss": true
  },
  "glazewm": {
    "name": "GlazeWM",
    "category": "Utilit\u00e1rios",
    "description": "Gerenciador de janelas lado a lado (tiling).",
    "winget": "glzr-io.glazewm",
    "choco": "glazewm",
    "link": "https://github.com/glzr-io/glazewm",
    "foss": true
  },
  "golang": {
    "name": "Go",
    "category": "Desenvolvimento",
    "description": "Linguagem de programa\u00e7\u00e3o Go.",
    "winget": "GoLang.Go",
    "choco": "golang",
    "link": "https://go.dev/",
    "foss": true
  },
  "gog": {
    "name": "GOG Galaxy",
    "category": "Jogos",
    "description": "Launcher da GOG que unifica suas bibliotecas de jogos.",
    "winget": "GOG.Galaxy",
    "choco": "goggalaxy",
    "link": "https://www.gog.com/galaxy",
    "foss": false
  },
  "googledrive": {
    "name": "Google Drive",
    "category": "Utilit\u00e1rios",
    "description": "Sincroniza\u00e7\u00e3o de arquivos com o Google Drive.",
    "winget": "Google.GoogleDrive",
    "choco": "googledrive",
    "link": "https://www.google.com/drive/",
    "foss": false
  },
  "fancontrol": {
    "name": "FanControl",
    "category": "Ferramentas Pro",
    "description": "Controla a velocidade das ventoinhas.",
    "winget": "Rem0o.FanControl",
    "choco": "fancontrol",
    "link": "https://getfancontrol.com/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "furmark": {
    "name": "FurMark 2",
    "category": "Ferramentas Pro",
    "description": "Teste de estresse da placa de v\u00eddeo.",
    "winget": "Geeks3D.FurMark.2",
    "choco": "na",
    "link": "https://geeks3d.com/furmark/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "gpuz": {
    "name": "GPU-Z",
    "category": "Ferramentas Pro",
    "description": "Informa\u00e7\u00f5es detalhadas da placa de v\u00eddeo.",
    "winget": "TechPowerUp.GPU-Z",
    "choco": "gpu-z",
    "link": "https://www.techpowerup.com/gpuz/",
    "foss": false
  },
  "greenshot": {
    "name": "Greenshot",
    "category": "Multim\u00eddia",
    "description": "Capturas de tela r\u00e1pidas com anota\u00e7\u00f5es.",
    "winget": "Greenshot.Greenshot",
    "choco": "greenshot",
    "link": "https://getgreenshot.org/",
    "foss": true
  },
  "gsudo": {
    "name": "gsudo",
    "category": "Ferramentas Pro",
    "description": "Comando sudo para o Windows.",
    "winget": "gerardog.gsudo",
    "choco": "gsudo",
    "link": "https://github.com/gerardog/gsudo",
    "foss": true
  },
  "handbrake": {
    "name": "HandBrake",
    "category": "Multim\u00eddia",
    "description": "Converte e compacta v\u00eddeos.",
    "winget": "HandBrake.HandBrake",
    "choco": "handbrake",
    "link": "https://handbrake.fr/",
    "foss": true
  },
  "helium": {
    "name": "Helium",
    "category": "Navegadores",
    "description": "Navegador leve baseado no Chromium focado em privacidade.",
    "winget": "ImputNet.Helium",
    "choco": "helium",
    "link": "https://helium.computer",
    "foss": true
  },
  "heroiclauncher": {
    "name": "Heroic Games Launcher",
    "category": "Jogos",
    "description": "Launcher alternativo para Epic, GOG e Amazon Games.",
    "winget": "HeroicGamesLauncher.HeroicGamesLauncher",
    "choco": "heroic-games-launcher",
    "link": "https://heroicgameslauncher.com/",
    "foss": true
  },
  "godot": {
    "name": "Godot Engine",
    "category": "Desenvolvimento",
    "description": "Cria\u00e7\u00e3o de jogos 2D e 3D.",
    "winget": "GodotEngine.GodotEngine",
    "choco": "godot",
    "link": "https://godotengine.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "heidisql": {
    "name": "HeidiSQL",
    "category": "Desenvolvimento",
    "description": "Cliente leve para MySQL, MariaDB e outros.",
    "winget": "HeidiSQL.HeidiSQL",
    "choco": "heidisql",
    "link": "https://www.heidisql.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "hugo": {
    "name": "Hugo",
    "category": "Desenvolvimento",
    "description": "Gerador de sites est\u00e1ticos.",
    "winget": "Hugo.Hugo.Extended",
    "choco": "hugo-extended",
    "link": "https://gohugo.io",
    "foss": true
  },
  "hwinfo": {
    "name": "HWiNFO",
    "category": "Ferramentas Pro",
    "description": "Monitoramento completo de hardware e sensores.",
    "winget": "REALiX.HWiNFO",
    "choco": "hwinfo",
    "link": "https://www.hwinfo.com/",
    "foss": false
  },
  "hwmonitor": {
    "name": "HWMonitor",
    "category": "Ferramentas Pro",
    "description": "Monitora temperaturas, tens\u00f5es e ventoinhas.",
    "winget": "CPUID.HWMonitor",
    "choco": "hwmonitor",
    "link": "https://www.cpuid.com/softwares/hwmonitor.html",
    "foss": false
  },
  "xeheditor": {
    "name": "HxD Hex Editor",
    "category": "Utilit\u00e1rios",
    "description": "Editor hexadecimal (HxD).",
    "winget": "MHNexus.HxD",
    "choco": "HxD",
    "link": "https://mh-nexus.de/en/hxd/",
    "foss": false
  },
  "imageglass": {
    "name": "ImageGlass (Image Viewer)",
    "category": "Multim\u00eddia",
    "description": "Visualizador de imagens r\u00e1pido e leve.",
    "winget": "DuongDieuPhap.ImageGlass",
    "choco": "imageglass",
    "link": "https://imageglass.org/",
    "foss": true
  },
  "imhex": {
    "name": "ImHex",
    "category": "Ferramentas Pro",
    "description": "Editor hexadecimal para engenharia reversa.",
    "winget": "WerWolv.ImHex",
    "choco": "imhex",
    "link": "https://imhex.werwolv.net/",
    "foss": true
  },
  "internetdownloadmanager": {
    "name": "Internet Download Manager",
    "category": "Utilit\u00e1rios",
    "description": "Gerenciador de downloads com acelera\u00e7\u00e3o (pago).",
    "winget": "Tonec.InternetDownloadManager",
    "choco": "internet-download-manager",
    "link": "https://www.internetdownloadmanager.com/",
    "foss": false
  },
  "inkscape": {
    "name": "Inkscape",
    "category": "Multim\u00eddia",
    "description": "Desenho vetorial, alternativa ao Illustrator.",
    "winget": "Inkscape.Inkscape",
    "choco": "inkscape",
    "link": "https://inkscape.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "irfanview": {
    "name": "IrfanView",
    "category": "Multim\u00eddia",
    "description": "Visualizador e editor de imagens r\u00e1pido.",
    "winget": "IrfanSkiljan.IrfanView",
    "choco": "irfanview",
    "link": "https://irfanview.com/",
    "foss": false
  },
  "itch": {
    "name": "Itch.io",
    "category": "Jogos",
    "description": "Loja e launcher de jogos independentes.",
    "winget": "ItchIo.Itch",
    "choco": "itch",
    "link": "https://itch.io/",
    "foss": true
  },
  "itunes": {
    "name": "iTunes",
    "category": "Multim\u00eddia",
    "description": "Player de m\u00eddia e gerenciador de dispositivos Apple.",
    "winget": "Apple.iTunes",
    "choco": "itunes",
    "link": "https://www.apple.com/itunes/",
    "foss": false
  },
  "javaruntime": {
    "name": "Java (Oracle JRE 8)",
    "category": "Ferramentas Microsoft",
    "description": "Java cl\u00e1ssico exigido por bancos, governo e sistemas antigos.",
    "winget": "Oracle.JavaRuntimeEnvironment",
    "choco": "javaruntime",
    "link": "https://www.java.com/pt-BR/",
    "foss": false
  },
  "jellyfinmediaplayer": {
    "name": "Jellyfin Media Player",
    "category": "Servidores e streaming",
    "description": "Player para servidores Jellyfin.",
    "winget": "Jellyfin.JellyfinMediaPlayer",
    "choco": "jellyfin-media-player",
    "link": "https://jellyfin.org/",
    "foss": true
  },
  "jellyfinserver": {
    "name": "Jellyfin Server",
    "category": "Servidores e streaming",
    "description": "Servidor de m\u00eddia pr\u00f3prio e gratuito.",
    "winget": "Jellyfin.Server",
    "choco": "jellyfin",
    "link": "https://jellyfin.org/",
    "foss": true
  },
  "jetbrains": {
    "name": "Jetbrains Toolbox",
    "category": "Desenvolvimento",
    "description": "Gerencia as IDEs da JetBrains.",
    "winget": "JetBrains.Toolbox",
    "choco": "jetbrainstoolbox",
    "link": "https://www.jetbrains.com/toolbox/",
    "foss": false
  },
  "gnucash": {
    "name": "GnuCash",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Controle de finan\u00e7as pessoais e de empresas.",
    "winget": "GnuCash.GnuCash",
    "choco": "gnucash",
    "link": "https://www.gnucash.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "joplin": {
    "name": "Joplin",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Anota\u00e7\u00f5es em Markdown com sincroniza\u00e7\u00e3o.",
    "winget": "Joplin.Joplin",
    "choco": "joplin",
    "link": "https://joplinapp.org/",
    "foss": true
  },
  "jpegview": {
    "name": "JPEG View",
    "category": "Utilit\u00e1rios",
    "description": "Visualizador de imagens minimalista.",
    "winget": "sylikc.JPEGView",
    "choco": "jpegview",
    "link": "https://github.com/sylikc/jpegview",
    "foss": true
  },
  "klite": {
    "name": "K-Lite Codec Standard",
    "category": "Multim\u00eddia",
    "description": "Pacote de codecs de \u00e1udio e v\u00eddeo.",
    "winget": "CodecGuide.K-LiteCodecPack.Standard",
    "choco": "k-litecodecpack-standard",
    "link": "https://www.codecguide.com/",
    "foss": false
  },
  "kdenlive": {
    "name": "Kdenlive",
    "category": "Multim\u00eddia",
    "description": "Editor de v\u00eddeo de c\u00f3digo aberto.",
    "winget": "KDE.Kdenlive",
    "choco": "kdenlive",
    "link": "https://kdenlive.org/",
    "foss": true
  },
  "kodi": {
    "name": "Kodi Media Center",
    "category": "Servidores e streaming",
    "description": "Central de m\u00eddia para TV e PC.",
    "winget": "XBMCFoundation.Kodi",
    "choco": "kodi",
    "link": "https://kodi.tv/",
    "foss": true
  },
  "krita": {
    "name": "Krita (Image Editor)",
    "category": "Multim\u00eddia",
    "description": "Pintura digital e ilustra\u00e7\u00e3o.",
    "winget": "KDE.Krita",
    "choco": "krita",
    "link": "https://krita.org/en/features/",
    "foss": true
  },
  "lazygit": {
    "name": "Lazygit",
    "category": "Desenvolvimento",
    "description": "Interface de terminal para o Git.",
    "winget": "JesseDuffield.lazygit",
    "choco": "lazygit",
    "link": "https://github.com/jesseduffield/lazygit/",
    "foss": true
  },
  "lol": {
    "name": "League of Legends (BR)",
    "category": "Jogos",
    "description": "League of Legends com o servidor brasileiro.",
    "winget": "RiotGames.LeagueOfLegends.BR",
    "choco": "na",
    "link": "https://www.leagueoflegends.com/pt-br/",
    "foss": false
  },
  "libreoffice": {
    "name": "LibreOffice",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Pacote de escrit\u00f3rio gratuito compat\u00edvel com o Office.",
    "winget": "TheDocumentFoundation.LibreOffice",
    "choco": "libreoffice-fresh",
    "link": "https://www.libreoffice.org/",
    "foss": true
  },
  "librewolf": {
    "name": "LibreWolf",
    "category": "Navegadores",
    "description": "Firefox focado em privacidade.",
    "winget": "LibreWolf.LibreWolf",
    "choco": "librewolf",
    "link": "https://librewolf.net/",
    "foss": true
  },
  "lmstudio": {
    "name": "LM Studio",
    "category": "Desenvolvimento",
    "description": "Baixa e conversa com modelos de IA locais.",
    "winget": "ElementLabs.LMStudio",
    "choco": "na",
    "link": "https://lmstudio.ai/",
    "foss": false
  },
  "localsend": {
    "name": "LocalSend",
    "category": "Servidores e streaming",
    "description": "Compartilha arquivos na rede local, como um AirDrop.",
    "winget": "LocalSend.LocalSend",
    "choco": "localsend.install",
    "link": "https://localsend.org/",
    "foss": true
  },
  "librehardwaremonitor": {
    "name": "LibreHardwareMonitor",
    "category": "Utilit\u00e1rios",
    "description": "Temperaturas, tens\u00f5es e rota\u00e7\u00e3o das ventoinhas.",
    "winget": "LibreHardwareMonitor.LibreHardwareMonitor",
    "choco": "librehardwaremonitor",
    "link": "https://github.com/LibreHardwareMonitor/LibreHardwareMonitor",
    "foss": true,
    "novo": "2026-12-26"
  },
  "lghub": {
    "name": "Logitech G HUB",
    "category": "Utilit\u00e1rios",
    "description": "Configura mouses, teclados e headsets gamer da Logitech.",
    "winget": "Logitech.GHUB",
    "choco": "lghub",
    "link": "https://www.logitechg.com/pt-br/innovation/g-hub.html",
    "foss": false
  },
  "Lua": {
    "name": "Lua",
    "category": "Desenvolvimento",
    "description": "Linguagem de programa\u00e7\u00e3o Lua.",
    "winget": "rjpcomputing.luaforwindows",
    "choco": "lua",
    "link": "https://github.com/rjpcomputing/luaforwindows",
    "foss": true
  },
  "mpchc": {
    "name": "Media Player Classic - Home Cinema",
    "category": "Multim\u00eddia",
    "description": "Player de v\u00eddeo leve e cl\u00e1ssico.",
    "winget": "clsid2.mpc-hc",
    "choco": "mpc-hc-clsid2",
    "link": "https://mpc-hc.org/",
    "foss": true
  },
  "logseq": {
    "name": "Logseq",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Anota\u00e7\u00f5es e tarefas guardadas no pr\u00f3prio PC.",
    "winget": "Logseq.Logseq",
    "choco": "na",
    "link": "https://logseq.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "office": {
    "name": "Microsoft 365 (Office)",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Word, Excel, PowerPoint e Outlook (requer licen\u00e7a).",
    "winget": "Microsoft.Office",
    "choco": "na",
    "link": "https://www.microsoft.com/pt-br/microsoft-365",
    "foss": false
  },
  "minitoolpartitionwizard": {
    "name": "MiniTool Partition Wizard",
    "category": "Utilit\u00e1rios",
    "description": "Gerencia parti\u00e7\u00f5es de disco.",
    "winget": "MiniTool.PartitionWizard.Free",
    "choco": "partitionwizard",
    "link": "https://www.partitionwizard.com/",
    "foss": false
  },
  "modrinth": {
    "name": "Modrinth App",
    "category": "Jogos",
    "description": "Launcher e gerenciador de mods de Minecraft.",
    "winget": "Modrinth.ModrinthApp",
    "choco": "modrinth-app",
    "link": "https://modrinth.com/app",
    "foss": true
  },
  "moonlight": {
    "name": "Moonlight/GameStream Client",
    "category": "Servidores e streaming",
    "description": "Cliente de streaming de jogos (GameStream/Sunshine).",
    "winget": "MoonlightGameStreamingProject.Moonlight",
    "choco": "moonlight-qt",
    "link": "https://moonlight-stream.org/",
    "foss": true
  },
  "mediainfo": {
    "name": "MediaInfo",
    "category": "Multim\u00eddia",
    "description": "Detalhes t\u00e9cnicos de v\u00eddeos e \u00e1udios.",
    "winget": "MediaArea.MediaInfo.GUI",
    "choco": "mediainfo",
    "link": "https://mediaarea.net/MediaInfo",
    "foss": true,
    "novo": "2026-12-26"
  },
  "mkvtoolnix": {
    "name": "MKVToolNix",
    "category": "Multim\u00eddia",
    "description": "Cria e edita arquivos MKV sem recodificar.",
    "winget": "MoritzBunkus.MKVToolNix",
    "choco": "mkvtoolnix",
    "link": "https://mkvtoolnix.download/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "mp3tag": {
    "name": "Mp3tag",
    "category": "Multim\u00eddia",
    "description": "Edita as etiquetas e capas das m\u00fasicas.",
    "winget": "FlorianHeidenreich.Mp3tag",
    "choco": "mp3tag",
    "link": "https://www.mp3tag.de/en/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "mpc-qt": {
    "name": "mpc-qt",
    "category": "Multim\u00eddia",
    "description": "Player de v\u00eddeo inspirado no MPC-HC.",
    "winget": "mpc-qt.mpc-qt",
    "choco": "mpc-qt",
    "link": "https://mpc-qt.github.io",
    "foss": true
  },
  "mpv": {
    "name": "mpv",
    "category": "Multim\u00eddia",
    "description": "Player de v\u00eddeo minimalista e poderoso.",
    "winget": "shinchiro.mpv",
    "choco": "na",
    "link": "https://mpv.io/",
    "foss": true
  },
  "msedgeredirect": {
    "name": "MSEdgeRedirect",
    "category": "Utilit\u00e1rios",
    "description": "Redireciona links for\u00e7ados do Edge para seu navegador padr\u00e3o.",
    "winget": "rcmaehl.MSEdgeRedirect",
    "choco": "msedgeredirect",
    "link": "https://github.com/rcmaehl/MSEdgeRedirect",
    "foss": true
  },
  "latencymon": {
    "name": "LatencyMon",
    "category": "Ferramentas Pro",
    "description": "Descobre drivers que causam travadas no \u00e1udio.",
    "winget": "Resplendence.LatencyMon",
    "choco": "latencymon",
    "link": "https://www.resplendence.com/latencymon",
    "foss": false,
    "novo": "2026-12-26"
  },
  "mobaxterm": {
    "name": "MobaXterm",
    "category": "Ferramentas Pro",
    "description": "Terminal com SSH, SFTP e \u00e1rea remota.",
    "winget": "Mobatek.MobaXterm",
    "choco": "mobaxterm",
    "link": "https://mobaxterm.mobatek.net/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "msiafterburner": {
    "name": "MSI Afterburner",
    "category": "Ferramentas Pro",
    "description": "Overclock e monitoramento da placa de v\u00eddeo.",
    "winget": "Guru3D.Afterburner",
    "choco": "msiafterburner",
    "link": "https://www.msi.com/Landing/afterburner",
    "foss": false
  },
  "mullvadbrowser": {
    "name": "Mullvad Browser",
    "category": "Navegadores",
    "description": "Navegador da Mullvad focado em privacidade.",
    "winget": "MullvadVPN.MullvadBrowser",
    "choco": "na",
    "link": "https://mullvad.net/browser",
    "foss": true
  },
  "mullvadvpn": {
    "name": "Mullvad VPN",
    "category": "Ferramentas Pro",
    "description": "VPN focada em privacidade.",
    "winget": "MullvadVPN.MullvadVPN",
    "choco": "mullvad-app",
    "link": "https://mullvad.net/",
    "foss": true
  },
  "nanazip": {
    "name": "NanaZip",
    "category": "Utilit\u00e1rios",
    "description": "Fork moderno do 7-Zip integrado ao Windows 11.",
    "winget": "M2Team.NanaZip",
    "choco": "nanazip",
    "link": "https://nanazip.org",
    "foss": true
  },
  "naps2": {
    "name": "NAPS2 (Scanner)",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Digitaliza documentos em PDF.",
    "winget": "Cyanfish.NAPS2",
    "choco": "naps2",
    "link": "https://www.naps2.com/",
    "foss": true
  },
  "neovim": {
    "name": "Neovim",
    "category": "Desenvolvimento",
    "description": "Editor de texto baseado no Vim.",
    "winget": "Neovim.Neovim",
    "choco": "neovim",
    "link": "https://neovim.io/",
    "foss": true
  },
  "netbird": {
    "name": "NetBird",
    "category": "Servidores e streaming",
    "description": "VPN mesh baseada em WireGuard.",
    "winget": "Netbird.Netbird",
    "choco": "netbird",
    "link": "https://netbird.io/",
    "foss": true
  },
  "nextclouddesktop": {
    "name": "Nextcloud Desktop",
    "category": "Servidores e streaming",
    "description": "Sincroniza\u00e7\u00e3o com servidor Nextcloud.",
    "winget": "Nextcloud.NextcloudDesktop",
    "choco": "nextcloud-client",
    "link": "https://nextcloud.com/install/#install-clients",
    "foss": true
  },
  "nilesoftShell": {
    "name": "Nilesoft Shell",
    "category": "Utilit\u00e1rios",
    "description": "Personaliza o menu de contexto do Explorador.",
    "winget": "Nilesoft.Shell",
    "choco": "nilesoft-shell",
    "link": "https://nilesoft.org/",
    "foss": true
  },
  "nmap": {
    "name": "Nmap",
    "category": "Ferramentas Pro",
    "description": "Escaneador de redes e portas.",
    "winget": "Insecure.Nmap",
    "choco": "nmap",
    "link": "https://nmap.org/",
    "foss": true
  },
  "nodejs": {
    "name": "NodeJS",
    "category": "Desenvolvimento",
    "description": "Node.js (vers\u00e3o atual).",
    "winget": "OpenJS.NodeJS",
    "choco": "nodejs",
    "link": "https://nodejs.org/",
    "foss": true
  },
  "nodejslts": {
    "name": "NodeJS LTS",
    "category": "Desenvolvimento",
    "description": "Node.js (vers\u00e3o LTS).",
    "winget": "OpenJS.NodeJS.LTS",
    "choco": "nodejs-lts",
    "link": "https://nodejs.org/",
    "foss": true
  },
  "musescore": {
    "name": "MuseScore Studio",
    "category": "Multim\u00eddia",
    "description": "Escreve e toca partituras.",
    "winget": "Musescore.Musescore",
    "choco": "musescore",
    "link": "https://musescore.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "nomacs": {
    "name": "nomacs",
    "category": "Multim\u00eddia",
    "description": "Visualizador de imagens de c\u00f3digo aberto.",
    "winget": "nomacs.nomacs",
    "choco": "nomacs",
    "link": "https://nomacs.org/",
    "foss": true
  },
  "notepadplus": {
    "name": "Notepad++",
    "category": "Desenvolvimento",
    "description": "Editor de texto e c\u00f3digo leve.",
    "winget": "Notepad++.Notepad++",
    "choco": "notepadplusplus",
    "link": "https://notepad-plus-plus.org/",
    "foss": true
  },
  "notion": {
    "name": "Notion",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Notas, documentos e projetos em um s\u00f3 lugar.",
    "winget": "Notion.Notion",
    "choco": "notion",
    "link": "https://www.notion.so/",
    "foss": false
  },
  "ntlite": {
    "name": "NTLite",
    "category": "Ferramentas Microsoft",
    "description": "Personaliza e enxuga imagens de instala\u00e7\u00e3o do Windows.",
    "winget": "Nlitesoft.NTLite",
    "choco": "ntlite-free",
    "link": "https://ntlite.com",
    "foss": false
  },
  "nuget": {
    "name": "NuGet",
    "category": "Ferramentas Microsoft",
    "description": "Gerenciador de pacotes do .NET.",
    "winget": "Microsoft.NuGet",
    "choco": "nuget.commandline",
    "link": "https://www.nuget.org/",
    "foss": true
  },
  "nvclean": {
    "name": "NVCleanstall",
    "category": "Utilit\u00e1rios",
    "description": "Instala drivers NVIDIA sem componentes desnecess\u00e1rios.",
    "winget": "TechPowerUp.NVCleanstall",
    "choco": "na",
    "link": "https://www.techpowerup.com/nvcleanstall/",
    "foss": false
  },
  "obs": {
    "name": "OBS Studio",
    "category": "Multim\u00eddia",
    "description": "Grava\u00e7\u00e3o de tela e transmiss\u00f5es ao vivo.",
    "winget": "OBSProject.OBSStudio",
    "choco": "obs-studio",
    "link": "https://obsproject.com/",
    "foss": true
  },
  "obsidian": {
    "name": "Obsidian",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Anota\u00e7\u00f5es em Markdown com liga\u00e7\u00f5es entre notas.",
    "winget": "Obsidian.Obsidian",
    "choco": "obsidian",
    "link": "https://obsidian.md/",
    "foss": false
  },
  "OFGB": {
    "name": "OFGB (Oh Frick Go Back)",
    "category": "Utilit\u00e1rios",
    "description": "Remove an\u00fancios do Windows 11 com um clique.",
    "winget": "xM4ddy.OFGB",
    "choco": "ofgb",
    "link": "https://github.com/xM4ddy/OFGB",
    "foss": true
  },
  "posh": {
    "name": "Oh My Posh (Prompt)",
    "category": "Desenvolvimento",
    "description": "Personaliza o prompt do terminal.",
    "winget": "JanDeDobbeleer.OhMyPosh",
    "choco": "oh-my-posh",
    "link": "https://ohmyposh.dev/",
    "foss": true
  },
  "okular": {
    "name": "Okular",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Leitor de PDF e documentos do KDE.",
    "winget": "KDE.Okular",
    "choco": "okular",
    "link": "https://okular.kde.org/",
    "foss": true
  },
  "ollama": {
    "name": "Ollama",
    "category": "Desenvolvimento",
    "description": "Roda modelos de IA localmente no seu PC.",
    "winget": "Ollama.Ollama",
    "choco": "ollama",
    "link": "https://ollama.com/",
    "foss": true
  },
  "onedrive": {
    "name": "OneDrive",
    "category": "Ferramentas Microsoft",
    "description": "Armazenamento na nuvem da Microsoft.",
    "winget": "Microsoft.OneDrive",
    "choco": "onedrive",
    "link": "https://onedrive.live.com/",
    "foss": false
  },
  "onlyoffice": {
    "name": "ONLYOFFICE Desktop",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Pacote de escrit\u00f3rio compat\u00edvel com o Office.",
    "winget": "ONLYOFFICE.DesktopEditors",
    "choco": "onlyoffice",
    "link": "https://www.onlyoffice.com/desktop.aspx",
    "foss": true
  },
  "OPAutoClicker": {
    "name": "OPAutoClicker",
    "category": "Utilit\u00e1rios",
    "description": "Auto clicker simples.",
    "winget": "OPAutoClicker.OPAutoClicker",
    "choco": "autoclicker",
    "link": "https://www.opautoclicker.com",
    "foss": false
  },
  "opencode": {
    "name": "OpenCode",
    "category": "Desenvolvimento",
    "description": "Agente de programa\u00e7\u00e3o com IA de c\u00f3digo aberto no terminal.",
    "winget": "Anomaly.OpenCode",
    "choco": "opencode",
    "link": "https://opencode.ai/",
    "foss": true
  },
  "openrgb": {
    "name": "OpenRGB",
    "category": "Utilit\u00e1rios",
    "description": "Controla a ilumina\u00e7\u00e3o RGB de v\u00e1rios fabricantes.",
    "winget": "OpenRGB.OpenRGB",
    "choco": "openrgb",
    "link": "https://openrgb.org/",
    "foss": true
  },
  "occt": {
    "name": "OCCT",
    "category": "Ferramentas Pro",
    "description": "Teste de estabilidade (gr\u00e1tis para uso pessoal).",
    "winget": "OCBase.OCCT.Personal",
    "choco": "occt",
    "link": "https://www.ocbase.com/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "OpenVPN": {
    "name": "OpenVPN Connect",
    "category": "Ferramentas Pro",
    "description": "Cliente oficial do OpenVPN.",
    "winget": "OpenVPNTechnologies.OpenVPNConnect",
    "choco": "openvpn-connect",
    "link": "https://openvpn.net/",
    "foss": false
  },
  "opera": {
    "name": "Opera",
    "category": "Navegadores",
    "description": "Navegador com VPN gratuita e bloqueador de an\u00fancios.",
    "winget": "Opera.Opera",
    "choco": "opera",
    "link": "https://www.opera.com/pt-br",
    "foss": false
  },
  "operagx": {
    "name": "Opera GX",
    "category": "Navegadores",
    "description": "Navegador feito para gamers, com limites de CPU e RAM.",
    "winget": "Opera.OperaGX",
    "choco": "opera-gx",
    "link": "https://www.opera.com/pt-br/gx",
    "foss": false
  },
  "OVirtualBox": {
    "name": "Oracle VirtualBox",
    "category": "Utilit\u00e1rios",
    "description": "M\u00e1quinas virtuais gratuitas.",
    "winget": "Oracle.VirtualBox",
    "choco": "virtualbox",
    "link": "https://www.virtualbox.org/",
    "foss": true
  },
  "openshot": {
    "name": "OpenShot",
    "category": "Multim\u00eddia",
    "description": "Editor de v\u00eddeo f\u00e1cil para iniciantes.",
    "winget": "OpenShot.OpenShot",
    "choco": "openshot",
    "link": "https://www.openshot.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "Paintdotnet": {
    "name": "Paint.NET",
    "category": "Multim\u00eddia",
    "description": "Editor de imagens simples e poderoso.",
    "winget": "dotPDN.PaintDotNet",
    "choco": "paint.net",
    "link": "https://www.getpaint.net/",
    "foss": false
  },
  "parsec": {
    "name": "Parsec",
    "category": "Utilit\u00e1rios",
    "description": "Acesso remoto e jogos com baixa lat\u00eancia.",
    "winget": "Parsec.Parsec",
    "choco": "parsec",
    "link": "https://parsec.app/",
    "foss": false
  },
  "pdf-xchange": {
    "name": "PDF-XChange Editor",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Editor e leitor de PDF.",
    "winget": "TrackerSoftware.PDF-XChangeEditor",
    "choco": "pdfxchangeeditor",
    "link": "https://www.pdf-xchange.com/",
    "foss": false
  },
  "pdf24creator": {
    "name": "PDF24 Creator",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Cria, junta e edita PDFs gratuitamente.",
    "winget": "geeksoftwareGmbH.PDF24Creator",
    "choco": "pdf24",
    "link": "https://tools.pdf24.org/en/creator",
    "foss": false
  },
  "pdfgear": {
    "name": "PDFgear",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Editor de PDF gratuito com IA.",
    "winget": "PDFgear.PDFgear",
    "choco": "pdfgear",
    "link": "https://www.pdfgear.com/",
    "foss": false
  },
  "pdfsam": {
    "name": "PDFsam Basic",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Divide e junta arquivos PDF.",
    "winget": "PDFsam.PDFsam",
    "choco": "pdfsam",
    "link": "https://pdfsam.org/",
    "foss": true
  },
  "peazip": {
    "name": "PeaZip",
    "category": "Utilit\u00e1rios",
    "description": "Compactador de arquivos de c\u00f3digo aberto.",
    "winget": "Giorgiotani.Peazip",
    "choco": "peazip",
    "link": "https://peazip.github.io/",
    "foss": true
  },
  "pcsx2": {
    "name": "PCSX2",
    "category": "Jogos",
    "description": "Emulador de PlayStation 2.",
    "winget": "PCSX2Team.PCSX2",
    "choco": "pcsx2",
    "link": "https://pcsx2.net/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "playnite": {
    "name": "Playnite",
    "category": "Jogos",
    "description": "Re\u00fane todas as suas bibliotecas de jogos.",
    "winget": "Playnite.Playnite",
    "choco": "playnite",
    "link": "https://playnite.link/",
    "foss": true
  },
  "plexdesktop": {
    "name": "Plex Desktop",
    "category": "Servidores e streaming",
    "description": "Player do Plex para Windows.",
    "winget": "Plex.Plex",
    "choco": "plex",
    "link": "https://www.plex.tv",
    "foss": false
  },
  "plex": {
    "name": "Plex Media Server",
    "category": "Servidores e streaming",
    "description": "Servidor de m\u00eddia Plex.",
    "winget": "Plex.PlexMediaServer",
    "choco": "plexmediaserver",
    "link": "https://www.plex.tv/your-media/",
    "foss": false
  },
  "pnpm": {
    "name": "pnpm",
    "category": "Desenvolvimento",
    "description": "Gerenciador de pacotes r\u00e1pido para Node.js.",
    "winget": "pnpm.pnpm",
    "choco": "na",
    "link": "https://pnpm.io/",
    "foss": true
  },
  "policyplus": {
    "name": "Policy Plus",
    "category": "Utilit\u00e1rios",
    "description": "Editor de Pol\u00edtica de Grupo para todas as edi\u00e7\u00f5es do Windows.",
    "winget": "Fleex255.PolicyPlus",
    "choco": "na",
    "link": "https://github.com/Fleex255/PolicyPlus",
    "foss": true
  },
  "podmandesktop": {
    "name": "Podman Desktop",
    "category": "Desenvolvimento",
    "description": "Cont\u00eaineres, alternativa ao Docker Desktop.",
    "winget": "RedHat.Podman-Desktop",
    "choco": "podman-desktop",
    "link": "https://podman-desktop.io/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "postman": {
    "name": "Postman",
    "category": "Desenvolvimento",
    "description": "Testes e desenvolvimento de APIs.",
    "winget": "Postman.Postman",
    "choco": "postman",
    "link": "https://www.postman.com/downloads/",
    "foss": false
  },
  "powershell": {
    "name": "PowerShell",
    "category": "Ferramentas Microsoft",
    "description": "PowerShell 7 (vers\u00e3o mais recente).",
    "winget": "Microsoft.PowerShell",
    "choco": "powershell-core",
    "link": "https://github.com/PowerShell/PowerShell",
    "foss": true
  },
  "powertoys": {
    "name": "PowerToys",
    "category": "Ferramentas Microsoft",
    "description": "Utilit\u00e1rios extras da Microsoft para o Windows.",
    "winget": "Microsoft.PowerToys",
    "choco": "powertoys",
    "link": "https://github.com/microsoft/PowerToys",
    "foss": true
  },
  "ppsspp": {
    "name": "PPSSPP",
    "category": "Jogos",
    "description": "Emulador de PSP.",
    "winget": "PPSSPPTeam.PPSSPP",
    "choco": "ppsspp",
    "link": "https://www.ppsspp.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "prismlauncher": {
    "name": "Prism Launcher",
    "category": "Jogos",
    "description": "Launcher de Minecraft com v\u00e1rias inst\u00e2ncias.",
    "winget": "PrismLauncher.PrismLauncher",
    "choco": "prismlauncher",
    "link": "https://prismlauncher.org/",
    "foss": true
  },
  "processexplorer": {
    "name": "Process Explorer",
    "category": "Ferramentas Microsoft",
    "description": "Gerenciador de tarefas avan\u00e7ado (Sysinternals).",
    "winget": "Microsoft.Sysinternals.ProcessExplorer",
    "choco": "procexp",
    "link": "https://learn.microsoft.com/sysinternals/downloads/process-explorer",
    "foss": false
  },
  "processlasso": {
    "name": "Process Lasso",
    "category": "Utilit\u00e1rios",
    "description": "Otimiza prioridades e afinidade de processos.",
    "winget": "BitSum.ProcessLasso",
    "choco": "plasso",
    "link": "https://bitsum.com/",
    "foss": false
  },
  "processmonitor": {
    "name": "Process Monitor",
    "category": "Ferramentas Microsoft",
    "description": "Monitora arquivos, registro e processos em tempo real (Sysinternals).",
    "winget": "Microsoft.Sysinternals.ProcessMonitor",
    "choco": "procmon",
    "link": "https://docs.microsoft.com/en-us/sysinternals/downloads/procmon",
    "foss": false
  },
  "protondrive": {
    "name": "Proton Drive",
    "category": "Utilit\u00e1rios",
    "description": "Armazenamento em nuvem criptografado da Proton.",
    "winget": "Proton.ProtonDrive",
    "choco": "protondrive",
    "link": "https://proton.me/drive",
    "foss": true
  },
  "ferdium": {
    "name": "Ferdium",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Re\u00fane WhatsApp, Slack e outros em uma janela.",
    "winget": "Ferdium.Ferdium",
    "choco": "ferdium",
    "link": "https://ferdium.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "jitsi": {
    "name": "Jitsi Meet",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Videochamadas sem precisar criar conta.",
    "winget": "Jitsi.Meet",
    "choco": "jitsi-meet-electron",
    "link": "https://jitsi.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "mumble": {
    "name": "Mumble",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Conversa por voz de baixa lat\u00eancia.",
    "winget": "Mumble.Mumble.Client",
    "choco": "mumble",
    "link": "https://www.mumble.info/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "protonmail": {
    "name": "Proton Mail",
    "category": "Comunica\u00e7\u00e3o",
    "description": "E-mail criptografado da Proton.",
    "winget": "Proton.ProtonMail",
    "choco": "protonmail",
    "link": "https://proton.me/mail",
    "foss": true
  },
  "protonvpn": {
    "name": "Proton VPN",
    "category": "Ferramentas Pro",
    "description": "VPN da Proton com plano gratuito.",
    "winget": "Proton.ProtonVPN",
    "choco": "protonvpn",
    "link": "https://protonvpn.com/",
    "foss": true
  },
  "pstools": {
    "name": "PsTools",
    "category": "Ferramentas Microsoft",
    "description": "Ferramentas de linha de comando da Sysinternals.",
    "winget": "Microsoft.Sysinternals.PsTools",
    "choco": "pstools",
    "link": "https://learn.microsoft.com/en-us/sysinternals/downloads/pstools",
    "foss": false
  },
  "putty": {
    "name": "PuTTY",
    "category": "Ferramentas Pro",
    "description": "Cliente SSH e Telnet.",
    "winget": "PuTTY.PuTTY",
    "choco": "putty",
    "link": "https://www.chiark.greenend.org.uk/~sgtatham/putty/",
    "foss": true
  },
  "python3": {
    "name": "Python3",
    "category": "Desenvolvimento",
    "description": "Linguagem de programa\u00e7\u00e3o Python 3.",
    "winget": "Python.Python.3.14",
    "choco": "python",
    "link": "https://www.python.org/",
    "foss": true
  },
  "qbittorrent": {
    "name": "qBittorrent",
    "category": "Utilit\u00e1rios",
    "description": "Cliente BitTorrent de c\u00f3digo aberto sem an\u00fancios.",
    "winget": "qBittorrent.qBittorrent",
    "choco": "qbittorrent",
    "link": "https://www.qbittorrent.org/",
    "foss": true
  },
  "qownnotes": {
    "name": "QOwnNotes",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Anota\u00e7\u00f5es em Markdown com integra\u00e7\u00e3o Nextcloud.",
    "winget": "pbek.QOwnNotes",
    "choco": "qownnotes",
    "link": "https://www.qownnotes.org/",
    "foss": true
  },
  "qtox": {
    "name": "QTox",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Mensageiro criptografado peer-to-peer.",
    "winget": "Tox.qTox",
    "choco": "qtox",
    "link": "https://qtox.github.io/",
    "foss": true
  },
  "rdcman": {
    "name": "RDCMan",
    "category": "Ferramentas Microsoft",
    "description": "Gerencia v\u00e1rias conex\u00f5es de \u00c1rea de Trabalho Remota (Sysinternals).",
    "winget": "Microsoft.Sysinternals.RDCMan",
    "choco": "rdcman",
    "link": "https://learn.microsoft.com/en-us/sysinternals/downloads/rdcman",
    "foss": false
  },
  "quickshare": {
    "name": "Quick Share",
    "category": "Utilit\u00e1rios",
    "description": "Troca arquivos com celulares Android.",
    "winget": "Google.QuickShare",
    "choco": "na",
    "link": "https://www.android.com/better-together/quick-share-app/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "quicklook": {
    "name": "QuickLook",
    "category": "Utilit\u00e1rios",
    "description": "Pr\u00e9via de arquivos com a barra de espa\u00e7o.",
    "winget": "QL-Win.QuickLook",
    "choco": "na",
    "link": "https://github.com/QL-Win/QuickLook",
    "foss": true,
    "novo": "2026-12-26"
  },
  "rainmeter": {
    "name": "Rainmeter",
    "category": "Utilit\u00e1rios",
    "description": "Widgets e temas para a \u00e1rea de trabalho.",
    "winget": "Rainmeter.Rainmeter",
    "choco": "rainmeter",
    "link": "https://www.rainmeter.net/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "recuva": {
    "name": "Recuva",
    "category": "Utilit\u00e1rios",
    "description": "Recupera arquivos apagados por engano.",
    "winget": "Piriform.Recuva",
    "choco": "recuva",
    "link": "https://www.ccleaner.com/recuva",
    "foss": false,
    "novo": "2026-12-26"
  },
  "revo": {
    "name": "Revo Uninstaller",
    "category": "Utilit\u00e1rios",
    "description": "Desinstala programas e limpa sobras.",
    "winget": "RevoUninstaller.RevoUninstaller",
    "choco": "revo-uninstaller",
    "link": "https://www.revouninstaller.com/",
    "foss": false
  },
  "retroarch": {
    "name": "RetroArch",
    "category": "Jogos",
    "description": "Re\u00fane emuladores de consoles antigos.",
    "winget": "Libretro.RetroArch",
    "choco": "retroarch",
    "link": "https://www.retroarch.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "roblox": {
    "name": "Roblox",
    "category": "Jogos",
    "description": "Plataforma de jogos Roblox.",
    "winget": "Roblox.Roblox",
    "choco": "na",
    "link": "https://www.roblox.com/",
    "foss": false
  },
  "Ruby": {
    "name": "Ruby",
    "category": "Desenvolvimento",
    "description": "Linguagem de programa\u00e7\u00e3o Ruby.",
    "winget": "RubyInstallerTeam.Ruby.4.0",
    "choco": "ruby",
    "link": "https://rubyinstaller.org/",
    "foss": true
  },
  "rufus": {
    "name": "Rufus Imager",
    "category": "Ferramentas Pro",
    "description": "Cria pendrives de instala\u00e7\u00e3o do Windows e Linux.",
    "winget": "Rufus.Rufus",
    "choco": "rufus",
    "link": "https://rufus.ie/",
    "foss": true
  },
  "rustlang": {
    "name": "Rust",
    "category": "Desenvolvimento",
    "description": "Linguagem de programa\u00e7\u00e3o Rust.",
    "winget": "Rustlang.Rust.MSVC",
    "choco": "rust",
    "link": "https://www.rust-lang.org/",
    "foss": true
  },
  "rawtherapee": {
    "name": "RawTherapee",
    "category": "Multim\u00eddia",
    "description": "Processa fotos RAW com controle fino.",
    "winget": "RawTherapee.RawTherapee",
    "choco": "na",
    "link": "https://www.rawtherapee.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "screentogif": {
    "name": "ScreenToGif",
    "category": "Multim\u00eddia",
    "description": "Grava a tela e salva como GIF ou v\u00eddeo.",
    "winget": "NickeManarin.ScreenToGif",
    "choco": "screentogif",
    "link": "https://www.screentogif.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "sharex": {
    "name": "ShareX (Screenshots)",
    "category": "Multim\u00eddia",
    "description": "Capturas e grava\u00e7\u00f5es de tela avan\u00e7adas.",
    "winget": "ShareX.ShareX",
    "choco": "sharex",
    "link": "https://getsharex.com/",
    "foss": true
  },
  "session": {
    "name": "Session",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Mensagens privadas sem n\u00famero de telefone.",
    "winget": "Session.Session",
    "choco": "session",
    "link": "https://getsession.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "signal": {
    "name": "Signal",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Mensageiro criptografado e privado.",
    "winget": "OpenWhisperSystems.Signal",
    "choco": "signal",
    "link": "https://signal.org/",
    "foss": true
  },
  "signalrgb": {
    "name": "SignalRGB",
    "category": "Utilit\u00e1rios",
    "description": "Controla e sincroniza a ilumina\u00e7\u00e3o RGB.",
    "winget": "WhirlwindFX.SignalRgb",
    "choco": "na",
    "link": "https://www.signalrgb.com/",
    "foss": false
  },
  "scribus": {
    "name": "Scribus",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Diagrama\u00e7\u00e3o de revistas, folhetos e cartazes.",
    "winget": "Scribus.Scribus",
    "choco": "scribus",
    "link": "https://www.scribus.net/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "simplenote": {
    "name": "Simplenote",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Notas simples e sincronizadas.",
    "winget": "Automattic.Simplenote",
    "choco": "simplenote",
    "link": "https://simplenote.com/",
    "foss": true
  },
  "slack": {
    "name": "Slack",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Comunica\u00e7\u00e3o para equipes.",
    "winget": "SlackTechnologies.Slack",
    "choco": "slack",
    "link": "https://slack.com/",
    "foss": false
  },
  "inteldsa": {
    "name": "Intel Driver & Support Assistant",
    "category": "Utilit\u00e1rios",
    "description": "Encontra e instala drivers Intel atualizados (v\u00eddeo, Wi-Fi, Bluetooth, chipset).",
    "winget": "Intel.IntelDriverAndSupportAssistant",
    "choco": "intel-dsa",
    "link": "https://www.intel.com.br/content/www/br/pt/support/detect.html",
    "foss": false
  },
  "sdio": {
    "name": "Snappy Driver Installer Origin",
    "category": "Utilit\u00e1rios",
    "description": "Instala e atualiza drivers offline.",
    "winget": "GlennDelahoy.SnappyDriverInstallerOrigin",
    "choco": "sdio",
    "link": "https://www.glenn.delahoy.com/snappy-driver-installer-origin/",
    "foss": true
  },
  "speedtest": {
    "name": "Speedtest by Ookla",
    "category": "Utilit\u00e1rios",
    "description": "Testa a velocidade da sua internet.",
    "winget": "Ookla.Speedtest.Desktop",
    "choco": "na",
    "link": "https://www.speedtest.net/apps/windows",
    "foss": false
  },
  "shotcut": {
    "name": "Shotcut",
    "category": "Multim\u00eddia",
    "description": "Editor de v\u00eddeo completo e gratuito.",
    "winget": "Meltytech.Shotcut",
    "choco": "shotcut",
    "link": "https://shotcut.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "spotify": {
    "name": "Spotify",
    "category": "Multim\u00eddia",
    "description": "Streaming de m\u00fasicas e podcasts.",
    "winget": "Spotify.Spotify",
    "choco": "spotify",
    "link": "https://www.spotify.com/br-pt/",
    "foss": false
  },
  "starship": {
    "name": "Starship (Shell Prompt)",
    "category": "Desenvolvimento",
    "description": "Prompt de terminal r\u00e1pido e personaliz\u00e1vel.",
    "winget": "Starship.Starship",
    "choco": "starship",
    "link": "https://starship.rs/",
    "foss": true
  },
  "startallback": {
    "name": "StartAllBack",
    "category": "Utilit\u00e1rios",
    "description": "Restaura o menu Iniciar e a barra de tarefas cl\u00e1ssicos (pago).",
    "winget": "StartIsBack.StartAllBack",
    "choco": "StartAllBack",
    "link": "https://www.startallback.com/",
    "foss": false
  },
  "scummvm": {
    "name": "ScummVM",
    "category": "Jogos",
    "description": "Roda jogos cl\u00e1ssicos de aventura.",
    "winget": "ScummVM.ScummVM",
    "choco": "scummvm",
    "link": "https://www.scummvm.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "steam": {
    "name": "Steam",
    "category": "Jogos",
    "description": "Loja e launcher de jogos da Valve.",
    "winget": "Valve.Steam",
    "choco": "steam-client",
    "link": "https://store.steampowered.com/about/",
    "foss": false
  },
  "stremio": {
    "name": "Stremio",
    "category": "Multim\u00eddia",
    "description": "Central de filmes e s\u00e9ries com complementos.",
    "winget": "Stremio.Stremio",
    "choco": "na",
    "link": "https://www.stremio.com/",
    "foss": false
  },
  "sublimetext": {
    "name": "Sublime Text",
    "category": "Desenvolvimento",
    "description": "Editor de c\u00f3digo r\u00e1pido.",
    "winget": "SublimeHQ.SublimeText.4",
    "choco": "sublimetext4",
    "link": "https://www.sublimetext.com/",
    "foss": false
  },
  "sumatra": {
    "name": "Sumatra PDF",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Leitor de PDF e e-books ultraleve.",
    "winget": "SumatraPDF.SumatraPDF",
    "choco": "sumatrapdf",
    "link": "https://www.sumatrapdfreader.org/free-pdf-reader.html",
    "foss": true
  },
  "sunshine": {
    "name": "Sunshine/GameStream Server",
    "category": "Servidores e streaming",
    "description": "Servidor de streaming de jogos para o Moonlight.",
    "winget": "LizardByte.Sunshine",
    "choco": "sunshine",
    "link": "https://app.lizardbyte.dev/Sunshine/",
    "foss": true
  },
  "syncthing": {
    "name": "Syncthing (CLI / Web UI)",
    "category": "Servidores e streaming",
    "description": "Sincroniza\u00e7\u00e3o de arquivos entre dispositivos, sem nuvem.",
    "winget": "Syncthing.Syncthing",
    "choco": "syncthing",
    "link": "https://syncthing.net/",
    "foss": true
  },
  "synctrayzor": {
    "name": "SyncTrayzor",
    "category": "Servidores e streaming",
    "description": "Interface de bandeja para o Syncthing.",
    "winget": "GermanCoding.SyncTrayzor",
    "choco": "synctrayzor",
    "link": "https://github.com/GermanCoding/SyncTrayzor",
    "foss": true
  },
  "systeminformer": {
    "name": "System Informer",
    "category": "Ferramentas Pro",
    "description": "Monitor de sistema e processos avan\u00e7ado.",
    "winget": "WinsiderSS.SystemInformer",
    "choco": "systeminformer",
    "link": "https://systeminformer.com/",
    "foss": true
  },
  "tailscale": {
    "name": "Tailscale",
    "category": "Ferramentas Pro",
    "description": "VPN mesh f\u00e1cil baseada em WireGuard.",
    "winget": "Tailscale.Tailscale",
    "choco": "tailscale",
    "link": "https://tailscale.com/",
    "foss": false
  },
  "tcpview": {
    "name": "TCPView",
    "category": "Ferramentas Microsoft",
    "description": "Mostra todas as conex\u00f5es de rede ativas (Sysinternals).",
    "winget": "Microsoft.Sysinternals.TCPView",
    "choco": "tcpview",
    "link": "https://docs.microsoft.com/en-us/sysinternals/downloads/tcpview",
    "foss": false
  },
  "teams": {
    "name": "Teams",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Chat e reuni\u00f5es da Microsoft.",
    "winget": "Microsoft.Teams",
    "choco": "microsoft-teams",
    "link": "https://www.microsoft.com/en-us/microsoft-teams/group-chat-software",
    "foss": false
  },
  "teamspeak3": {
    "name": "TeamSpeak 3",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Chat de voz para jogos.",
    "winget": "TeamSpeakSystems.TeamSpeakClient",
    "choco": "teamspeak",
    "link": "https://www.teamspeak.com/",
    "foss": false
  },
  "teamspeak6": {
    "name": "TeamSpeak 6",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Nova vers\u00e3o do TeamSpeak (beta).",
    "winget": "TeamSpeakSystems.TeamSpeakClient.Beta.6",
    "choco": "na",
    "link": "https://www.teamspeak.com/",
    "foss": false
  },
  "teamviewer": {
    "name": "TeamViewer",
    "category": "Utilit\u00e1rios",
    "description": "Acesso e suporte remoto.",
    "winget": "TeamViewer.TeamViewer",
    "choco": "teamviewer",
    "link": "https://www.teamviewer.com/",
    "foss": false
  },
  "telegram": {
    "name": "Telegram",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Mensageiro r\u00e1pido e na nuvem.",
    "winget": "Telegram.TelegramDesktop",
    "choco": "telegram",
    "link": "https://telegram.org/",
    "foss": true
  },
  "thunderbird": {
    "name": "Thunderbird",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Cliente de e-mail da Mozilla.",
    "winget": "Mozilla.Thunderbird",
    "choco": "thunderbird",
    "link": "https://www.thunderbird.net/",
    "foss": true
  },
  "teracopy": {
    "name": "TeraCopy",
    "category": "Utilit\u00e1rios",
    "description": "Copia arquivos com verifica\u00e7\u00e3o e retomada.",
    "winget": "CodeSector.TeraCopy",
    "choco": "teracopy",
    "link": "https://codesector.com/teracopy",
    "foss": false,
    "novo": "2026-12-26"
  },
  "tightvnc": {
    "name": "TightVNC",
    "category": "Utilit\u00e1rios",
    "description": "Acesso remoto via VNC.",
    "winget": "GlavSoft.TightVNC",
    "choco": "TightVNC",
    "link": "https://www.tightvnc.com/",
    "foss": true
  },
  "tor": {
    "name": "Tor Browser",
    "category": "Navegadores",
    "description": "Navega\u00e7\u00e3o an\u00f4nima pela rede Tor.",
    "winget": "TorProject.TorBrowser",
    "choco": "tor-browser",
    "link": "https://www.torproject.org/",
    "foss": true
  },
  "totalcommander": {
    "name": "Total Commander",
    "category": "Utilit\u00e1rios",
    "description": "Gerenciador de arquivos com dois pain\u00e9is.",
    "winget": "Ghisler.TotalCommander",
    "choco": "TotalCommander",
    "link": "https://www.ghisler.com/",
    "foss": false
  },
  "ttaskbar": {
    "name": "TranslucentTB",
    "category": "Utilit\u00e1rios",
    "description": "Deixa a barra de tarefas transparente.",
    "winget": "CharlesMilette.TranslucentTB",
    "choco": "translucenttb",
    "link": "https://translucenttb.github.io",
    "foss": true
  },
  "transmission": {
    "name": "Transmission",
    "category": "Utilit\u00e1rios",
    "description": "Cliente de torrent leve e simples.",
    "winget": "Transmission.Transmission",
    "choco": "transmission",
    "link": "https://transmissionbt.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "treesize": {
    "name": "TreeSize Free",
    "category": "Utilit\u00e1rios",
    "description": "Mostra o que ocupa espa\u00e7o no disco.",
    "winget": "JAMSoftware.TreeSize.Free",
    "choco": "treesizefree",
    "link": "https://www.jam-software.com/treesize_free/",
    "foss": false
  },
  "ubisoft": {
    "name": "Ubisoft Connect",
    "category": "Jogos",
    "description": "Launcher dos jogos da Ubisoft.",
    "winget": "Ubisoft.Connect",
    "choco": "ubisoft-connect",
    "link": "https://ubisoftconnect.com/",
    "foss": false
  },
  "ungoogled": {
    "name": "Ungoogled Chromium",
    "category": "Navegadores",
    "description": "Chromium sem integra\u00e7\u00e3o com o Google.",
    "winget": "eloston.ungoogled-chromium",
    "choco": "ungoogled-chromium",
    "link": "https://github.com/Eloston/ungoogled-chromium",
    "foss": true
  },
  "twinkletray": {
    "name": "Twinkle Tray",
    "category": "Utilit\u00e1rios",
    "description": "Ajusta o brilho de v\u00e1rios monitores na bandeja.",
    "winget": "xanderfrangos.twinkletray",
    "choco": "twinkle-tray",
    "link": "https://twinkletray.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "wingetui": {
    "name": "UniGetUI",
    "category": "Utilit\u00e1rios",
    "description": "Interface gr\u00e1fica para WinGet, Chocolatey e Scoop.",
    "winget": "Devolutions.UniGetUI",
    "choco": "wingetui",
    "link": "https://devolutions.net/unigetui/",
    "foss": true
  },
  "unity": {
    "name": "Unity Game Engine",
    "category": "Desenvolvimento",
    "description": "Motor de jogos Unity (Unity Hub).",
    "winget": "Unity.UnityHub",
    "choco": "unity-hub",
    "link": "https://unity.com/",
    "foss": false
  },
  "uv": {
    "name": "uv",
    "category": "Desenvolvimento",
    "description": "Gerenciador de pacotes e projetos Python extremamente r\u00e1pido.",
    "winget": "astral-sh.uv",
    "choco": "uv",
    "link": "https://docs.astral.sh/uv/getting-started/installation/",
    "foss": true
  },
  "vagrant": {
    "name": "Vagrant",
    "category": "Desenvolvimento",
    "description": "Automatiza ambientes de desenvolvimento virtuais.",
    "winget": "Hashicorp.Vagrant",
    "choco": "vagrant",
    "link": "https://developer.hashicorp.com/vagrant",
    "foss": false
  },
  "valorant": {
    "name": "Valorant (BR)",
    "category": "Jogos",
    "description": "Valorant com o servidor brasileiro.",
    "winget": "RiotGames.Valorant.BR",
    "choco": "na",
    "link": "https://playvalorant.com/pt-br/",
    "foss": false
  },
  "testdisk": {
    "name": "TestDisk e PhotoRec",
    "category": "Ferramentas Pro",
    "description": "Recupera parti\u00e7\u00f5es e arquivos perdidos.",
    "winget": "CGSecurity.TestDisk",
    "choco": "testdisk-photorec",
    "link": "https://www.cgsecurity.org/wiki/TestDisk",
    "foss": true,
    "novo": "2026-12-26"
  },
  "ventoy": {
    "name": "Ventoy",
    "category": "Ferramentas Pro",
    "description": "Pendrive com v\u00e1rias ISOs inicializ\u00e1veis.",
    "winget": "Ventoy.Ventoy",
    "choco": "ventoy",
    "link": "https://www.ventoy.net/",
    "foss": true
  },
  "vesktop": {
    "name": "Vesktop",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Cliente do Discord com Vencord.",
    "winget": "Vencord.Vesktop",
    "choco": "na",
    "link": "https://vesktop.dev",
    "foss": true
  },
  "viber": {
    "name": "Viber",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Mensagens e chamadas gratuitas.",
    "winget": "Rakuten.Viber",
    "choco": "viber",
    "link": "https://www.viber.com/",
    "foss": false
  },
  "vrdesktopstreamer": {
    "name": "Virtual Desktop Streamer",
    "category": "Jogos",
    "description": "Streaming do PC para \u00f3culos de realidade virtual.",
    "winget": "VirtualDesktop.Streamer",
    "choco": "na",
    "link": "https://www.vrdesktop.net/",
    "foss": false
  },
  "vc2015_32": {
    "name": "Visual C++ 2015-2022 32-bit",
    "category": "Ferramentas Microsoft",
    "description": "Bibliotecas Visual C++ 2015-2022 (32 bits), exigidas por muitos jogos.",
    "winget": "Microsoft.VCRedist.2015+.x86",
    "choco": "vcredist2015",
    "link": "https://support.microsoft.com/en-us/help/2977003/the-latest-supported-visual-c-downloads",
    "foss": false
  },
  "vc2015_64": {
    "name": "Visual C++ 2015-2022 64-bit",
    "category": "Ferramentas Microsoft",
    "description": "Bibliotecas Visual C++ 2015-2022 (64 bits), exigidas por muitos jogos.",
    "winget": "Microsoft.VCRedist.2015+.x64",
    "choco": "vcredist2015",
    "link": "https://support.microsoft.com/en-us/help/2977003/the-latest-supported-visual-c-downloads",
    "foss": false
  },
  "visualstudio2022": {
    "name": "Visual Studio 2022",
    "category": "Desenvolvimento",
    "description": "IDE da Microsoft (Community 2022).",
    "winget": "Microsoft.VisualStudio.2022.Community",
    "choco": "visualstudio2022community",
    "link": "https://visualstudio.microsoft.com/",
    "foss": false
  },
  "visualstudio2026": {
    "name": "Visual Studio 2026",
    "category": "Desenvolvimento",
    "description": "IDE da Microsoft (Community 2026).",
    "winget": "Microsoft.VisualStudio.Community",
    "choco": "visualstudio2026community",
    "link": "https://visualstudio.microsoft.com/",
    "foss": false
  },
  "vivaldi": {
    "name": "Vivaldi",
    "category": "Navegadores",
    "description": "Navegador altamente personaliz\u00e1vel.",
    "winget": "Vivaldi.Vivaldi",
    "choco": "vivaldi",
    "link": "https://vivaldi.com/",
    "foss": false
  },
  "upscayl": {
    "name": "Upscayl",
    "category": "Multim\u00eddia",
    "description": "Aumenta a resolu\u00e7\u00e3o de imagens com IA local.",
    "winget": "Upscayl.Upscayl",
    "choco": "upscayl",
    "link": "https://upscayl.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "vlc": {
    "name": "VLC (Video Player)",
    "category": "Multim\u00eddia",
    "description": "Player que abre praticamente qualquer v\u00eddeo.",
    "winget": "VideoLAN.VLC",
    "choco": "vlc",
    "link": "https://www.videolan.org/vlc/",
    "foss": true
  },
  "vscode": {
    "name": "VS Code",
    "category": "Desenvolvimento",
    "description": "Editor de c\u00f3digo da Microsoft.",
    "winget": "Microsoft.VisualStudioCode",
    "choco": "vscode",
    "link": "https://code.visualstudio.com/",
    "foss": true
  },
  "vscodium": {
    "name": "VS Codium",
    "category": "Desenvolvimento",
    "description": "VS Code sem telemetria.",
    "winget": "VSCodium.VSCodium",
    "choco": "vscodium",
    "link": "https://vscodium.com/",
    "foss": true
  },
  "waterfox": {
    "name": "Waterfox",
    "category": "Navegadores",
    "description": "Navegador baseado no Firefox focado em privacidade.",
    "winget": "Waterfox.Waterfox",
    "choco": "waterfox",
    "link": "https://www.waterfox.net/",
    "foss": true
  },
  "whatsapp": {
    "name": "WhatsApp Desktop",
    "category": "Comunica\u00e7\u00e3o",
    "description": "WhatsApp para Windows.",
    "winget": "msstore:9NKSQGP7F2NH",
    "choco": "na",
    "link": "https://www.whatsapp.com/download",
    "foss": false
  },
  "windirstat": {
    "name": "WinDirStat",
    "category": "Utilit\u00e1rios",
    "description": "Mostra visualmente o uso do disco.",
    "winget": "WinDirStat.WinDirStat",
    "choco": "windirstat",
    "link": "https://windirstat.net/",
    "foss": true
  },
  "terminal": {
    "name": "Windows Terminal",
    "category": "Ferramentas Microsoft",
    "description": "Terminal moderno com abas da Microsoft.",
    "winget": "Microsoft.WindowsTerminal",
    "choco": "microsoft-windows-terminal",
    "link": "https://aka.ms/terminal",
    "foss": true
  },
  "winmerge": {
    "name": "WinMerge",
    "category": "Desenvolvimento",
    "description": "Compara e mescla arquivos e pastas.",
    "winget": "WinMerge.WinMerge",
    "choco": "winmerge",
    "link": "https://winmerge.org/",
    "foss": true
  },
  "winrar": {
    "name": "WinRAR",
    "category": "Utilit\u00e1rios",
    "description": "Compactador de arquivos RAR e ZIP.",
    "winget": "RARLab.WinRAR",
    "choco": "winrar",
    "link": "https://www.win-rar.com/",
    "foss": false
  },
  "whocrashed": {
    "name": "WhoCrashed",
    "category": "Ferramentas Pro",
    "description": "Explica a causa das telas azuis.",
    "winget": "Resplendence.WhoCrashed",
    "choco": "whocrashed",
    "link": "https://www.resplendence.com/whocrashed",
    "foss": false,
    "novo": "2026-12-26"
  },
  "winbox": {
    "name": "WinBox",
    "category": "Ferramentas Pro",
    "description": "Administra roteadores MikroTik.",
    "winget": "Mikrotik.Winbox",
    "choco": "winbox",
    "link": "https://mikrotik.com/download",
    "foss": false,
    "novo": "2026-12-26"
  },
  "winscp": {
    "name": "WinSCP",
    "category": "Ferramentas Pro",
    "description": "Cliente SFTP, FTP e SCP.",
    "winget": "WinSCP.WinSCP",
    "choco": "winscp",
    "link": "https://winscp.net/",
    "foss": true
  },
  "wireguard": {
    "name": "WireGuard",
    "category": "Ferramentas Pro",
    "description": "VPN moderna e r\u00e1pida.",
    "winget": "WireGuard.WireGuard",
    "choco": "wireguard",
    "link": "https://www.wireguard.com/",
    "foss": true
  },
  "wireshark": {
    "name": "Wireshark",
    "category": "Ferramentas Pro",
    "description": "Analisador de tr\u00e1fego de rede.",
    "winget": "WiresharkFoundation.Wireshark",
    "choco": "wireshark",
    "link": "https://www.wireshark.org/",
    "foss": true
  },
  "zerotier": {
    "name": "ZeroTier One",
    "category": "Ferramentas Pro",
    "description": "Rede virtual privada entre os seus aparelhos.",
    "winget": "ZeroTier.ZeroTierOne",
    "choco": "zerotier-one",
    "link": "https://www.zerotier.com/",
    "foss": false,
    "novo": "2026-12-26"
  },
  "WiseProgramUninstaller": {
    "name": "Wise Program Uninstaller (WiseCleaner)",
    "category": "Utilit\u00e1rios",
    "description": "Desinstalador de programas da WiseCleaner.",
    "winget": "WiseCleaner.WiseProgramUninstaller",
    "choco": "na",
    "link": "https://www.wisecleaner.com/wise-program-uninstaller.html",
    "foss": false
  },
  "wiztree": {
    "name": "WizTree",
    "category": "Utilit\u00e1rios",
    "description": "Analisador de espa\u00e7o em disco muito r\u00e1pido.",
    "winget": "AntibodySoftware.WizTree",
    "choco": "wiztree",
    "link": "https://wiztreefree.com/",
    "foss": false
  },
  "xournal": {
    "name": "Xournal++",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Anota\u00e7\u00f5es \u00e0 m\u00e3o e em PDFs.",
    "winget": "Xournal++.Xournal++",
    "choco": "xournalplusplus",
    "link": "https://xournalpp.github.io/",
    "foss": true
  },
  "yarn": {
    "name": "Yarn",
    "category": "Desenvolvimento",
    "description": "Gerenciador de pacotes para Node.js.",
    "winget": "Yarn.Yarn",
    "choco": "yarn",
    "link": "https://yarnpkg.com/",
    "foss": true
  },
  "Zed": {
    "name": "Zed",
    "category": "Desenvolvimento",
    "description": "Editor de c\u00f3digo de alto desempenho.",
    "winget": "ZedIndustries.Zed",
    "choco": "zed",
    "link": "https://zed.dev/",
    "foss": true
  },
  "ZenBrowser": {
    "name": "Zen Browser",
    "category": "Navegadores",
    "description": "Navegador baseado no Firefox com visual moderno.",
    "winget": "Zen-Team.Zen-Browser",
    "choco": "na",
    "link": "https://zen-browser.app/",
    "foss": true
  },
  "zoom": {
    "name": "Zoom",
    "category": "Comunica\u00e7\u00e3o",
    "description": "Videoconfer\u00eancias.",
    "winget": "Zoom.Zoom",
    "choco": "zoom",
    "link": "https://zoom.us/",
    "foss": false
  },
  "zotero": {
    "name": "Zotero",
    "category": "Documentos e escrit\u00f3rio",
    "description": "Organiza refer\u00eancias e cita\u00e7\u00f5es acad\u00eamicas.",
    "winget": "DigitalScholar.Zotero",
    "choco": "zotero",
    "link": "https://www.zotero.org/",
    "foss": true
  },
  "1password": {
    "name": "1Password",
    "category": "Seguran\u00e7a",
    "description": "Gerenciador de senhas seguro.",
    "winget": "AgileBits.1Password",
    "choco": "1password",
    "link": "https://1password.com/",
    "foss": false
  },
  "adwcleaner": {
    "name": "AdwCleaner",
    "category": "Seguran\u00e7a",
    "description": "Remove adwares, barras e programas indesejados.",
    "winget": "Malwarebytes.AdwCleaner",
    "choco": "adwcleaner",
    "link": "https://www.malwarebytes.com/adwcleaner",
    "foss": false,
    "novo": "2026-12-26"
  },
  "bitwarden": {
    "name": "Bitwarden",
    "category": "Seguran\u00e7a",
    "description": "Gerenciador de senhas de c\u00f3digo aberto.",
    "winget": "Bitwarden.Bitwarden",
    "choco": "bitwarden",
    "link": "https://bitwarden.com/",
    "foss": true
  },
  "cryptomator": {
    "name": "Cryptomator",
    "category": "Seguran\u00e7a",
    "description": "Criptografa arquivos guardados na nuvem.",
    "winget": "Cryptomator.Cryptomator",
    "choco": "cryptomator",
    "link": "https://cryptomator.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "enteauth": {
    "name": "Ente Auth",
    "category": "Seguran\u00e7a",
    "description": "Autenticador 2FA de c\u00f3digo aberto com backup criptografado.",
    "winget": "ente-io.auth-desktop",
    "choco": "ente-auth",
    "link": "https://ente.io/auth/",
    "foss": true
  },
  "eraser": {
    "name": "Eraser",
    "category": "Seguran\u00e7a",
    "description": "Apaga arquivos sem chance de recupera\u00e7\u00e3o.",
    "winget": "Eraser.Eraser",
    "choco": "eraser",
    "link": "https://eraser.heidi.ie/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "gpg4win": {
    "name": "Gpg4win",
    "category": "Seguran\u00e7a",
    "description": "Criptografia e assinatura de e-mails e arquivos.",
    "winget": "GnuPG.Gpg4win",
    "choco": "gpg4win",
    "link": "https://www.gpg4win.org/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "keepass": {
    "name": "KeePass",
    "category": "Seguran\u00e7a",
    "description": "Cofre de senhas cl\u00e1ssico, guardado s\u00f3 no PC.",
    "winget": "DominikReichl.KeePass",
    "choco": "keepass",
    "link": "https://keepass.info/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "keepassxc": {
    "name": "KeePassXC",
    "category": "Seguran\u00e7a",
    "description": "Gerenciador de senhas offline de c\u00f3digo aberto.",
    "winget": "KeePassXCTeam.KeePassXC",
    "choco": "keepassxc",
    "link": "https://keepassxc.org/",
    "foss": true
  },
  "malwarebytes": {
    "name": "Malwarebytes",
    "category": "Seguran\u00e7a",
    "description": "Remove malwares, adwares e ransomwares.",
    "winget": "Malwarebytes.Malwarebytes",
    "choco": "malwarebytes",
    "link": "https://www.malwarebytes.com/",
    "foss": false
  },
  "shutup10": {
    "name": "O&O ShutUp10++",
    "category": "Seguran\u00e7a",
    "description": "Desliga telemetria e coleta de dados do Windows.",
    "winget": "OO-Software.ShutUp10",
    "choco": "shutup10",
    "link": "https://www.oo-software.com/en/shutup10",
    "foss": false,
    "novo": "2026-12-26"
  },
  "openhashtab": {
    "name": "OpenHashTab",
    "category": "Seguran\u00e7a",
    "description": "Confere o hash de arquivos baixados.",
    "winget": "namazso.OpenHashTab",
    "choco": "openhashtab",
    "link": "https://github.com/namazso/OpenHashTab",
    "foss": true,
    "novo": "2026-12-26"
  },
  "portmaster": {
    "name": "Portmaster",
    "category": "Seguran\u00e7a",
    "description": "Firewall que mostra e bloqueia conex\u00f5es por programa.",
    "winget": "Safing.Portmaster",
    "choco": "portmaster",
    "link": "https://safing.io/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "protonauth": {
    "name": "Proton Authenticator",
    "category": "Seguran\u00e7a",
    "description": "Autenticador 2FA da Proton.",
    "winget": "Proton.ProtonAuthenticator",
    "choco": "protonauth",
    "link": "https://proton.me/authenticator",
    "foss": true
  },
  "protonpass": {
    "name": "Proton Pass",
    "category": "Seguran\u00e7a",
    "description": "Gerenciador de senhas da Proton.",
    "winget": "Proton.ProtonPass",
    "choco": "protonpass",
    "link": "https://proton.me/pass",
    "foss": true
  },
  "sandboxieplus": {
    "name": "Sandboxie-Plus",
    "category": "Seguran\u00e7a",
    "description": "Abre programas suspeitos isolados do sistema.",
    "winget": "Sandboxie.Plus",
    "choco": "sandboxie-plus",
    "link": "https://sandboxie-plus.com/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "simplewall": {
    "name": "Simplewall",
    "category": "Seguran\u00e7a",
    "description": "Firewall simples para controlar o acesso \u00e0 internet.",
    "winget": "Henry++.simplewall",
    "choco": "simplewall",
    "link": "https://github.com/henrypp/simplewall",
    "foss": true
  },
  "veracrypt": {
    "name": "VeraCrypt",
    "category": "Seguran\u00e7a",
    "description": "Criptografa discos, parti\u00e7\u00f5es e pendrives.",
    "winget": "IDRIX.VeraCrypt",
    "choco": "veracrypt",
    "link": "https://veracrypt.io/",
    "foss": true,
    "novo": "2026-12-26"
  },
  "windowsfirewallcontrol": {
    "name": "Windows Firewall Control",
    "category": "Seguran\u00e7a",
    "description": "Controle simples do Firewall do Windows.",
    "winget": "BiniSoft.WindowsFirewallControl",
    "choco": "windowsfirewallcontrol",
    "link": "https://www.binisoft.org/wfc",
    "foss": false,
    "novo": "2026-12-26"
  },
  "yubicoauth": {
    "name": "Yubico Authenticator",
    "category": "Seguran\u00e7a",
    "description": "C\u00f3digos de dois fatores com chave YubiKey.",
    "winget": "Yubico.Authenticator",
    "choco": "yubico-authenticator",
    "link": "https://www.yubico.com/products/yubico-authenticator/",
    "foss": true,
    "novo": "2026-12-26"
  }
}
'@ | ConvertFrom-Json

$sync.configs.appx = @'
{
  "items": {
    "AppxMicrosoft_WindowsFeedbackHub": {
      "name": "Hub de Coment\u00e1rios",
      "description": "Envia relat\u00f3rios de erro e sugest\u00f5es para a Microsoft.",
      "category": "Apps Microsoft",
      "packageId": "Microsoft.WindowsFeedbackHub",
      "storeId": "9NBLGGH4R32N"
    },
    "AppxMicrosoft_GetHelp": {
      "name": "Obter Ajuda",
      "description": "Guias de solu\u00e7\u00e3o de problemas e suporte da Microsoft.",
      "category": "Apps Microsoft",
      "packageId": "Microsoft.GetHelp",
      "storeId": "9PKDZBMV1H3T"
    },
    "AppxMicrosoft_OutlookForWindows": {
      "name": "Outlook (novo)",
      "description": "Novo app de e-mail e calend\u00e1rio.",
      "category": "Apps Microsoft",
      "packageId": "Microsoft.OutlookForWindows",
      "storeId": "9NRX63209R7B"
    },
    "AppxMSTeams": {
      "name": "Microsoft Teams",
      "description": "Chat, videochamadas e colabora\u00e7\u00e3o.",
      "category": "Apps Microsoft",
      "packageId": "MSTeams",
      "storeId": "XP8BT8DW290MPQ"
    },
    "AppxClipchamp_Clipchamp": {
      "name": "Clipchamp",
      "description": "Editor de v\u00eddeo online da Microsoft.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Clipchamp.Clipchamp",
      "storeId": "9P1J8S7CCWWT"
    },
    "AppxMicrosoft_MicrosoftOfficeHub": {
      "name": "Microsoft 365 (Office)",
      "description": "Atalho para os apps e arquivos do Microsoft 365.",
      "category": "Apps Microsoft",
      "packageId": "Microsoft.MicrosoftOfficeHub",
      "storeId": "9WZDNCRD29V9"
    },
    "AppxMicrosoft_ZuneMusic": {
      "name": "Media Player",
      "description": "Player de m\u00fasicas e v\u00eddeos locais.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.ZuneMusic",
      "storeId": "9WZDNCRFJ3PT"
    },
    "AppxMicrosoft_BingSearch": {
      "name": "Pesquisa Bing",
      "description": "Integra\u00e7\u00e3o da pesquisa Bing ao Windows.",
      "category": "Bing e servi\u00e7os web",
      "packageId": "Microsoft.BingSearch",
      "storeId": "9NZBF4GT040C"
    },
    "AppxMicrosoftCorporationII_QuickAssist": {
      "name": "Assist\u00eancia R\u00e1pida",
      "description": "Suporte remoto e compartilhamento de tela.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "MicrosoftCorporationII.QuickAssist",
      "storeId": "9P7BP5VNWKX5"
    },
    "AppxMicrosoft_WindowsDevHome": {
      "name": "Dev Home",
      "description": "Painel para desenvolvedores.",
      "category": "Ferramentas de desenvolvedor",
      "packageId": "Microsoft.Windows.DevHome",
      "storeId": "9N8MHTPHNGVV"
    },
    "AppxMicrosoft_WindowsCrossDevice": {
      "name": "Dispositivos m\u00f3veis",
      "description": "Conectividade em segundo plano com o celular pareado.",
      "category": "Ecossistema Microsoft",
      "packageId": "MicrosoftWindows.CrossDevice",
      "storeId": "9NTXGKQ8P7N0"
    },
    "AppxMicrosoft_Todos": {
      "name": "Microsoft To Do",
      "description": "Listas de tarefas sincronizadas.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.Todos",
      "storeId": "9NBLGGH5R558"
    },
    "AppxMicrosoft_PowerAutomateDesktop": {
      "name": "Power Automate",
      "description": "Automa\u00e7\u00e3o de tarefas repetitivas.",
      "category": "Ferramentas de desenvolvedor",
      "packageId": "Microsoft.PowerAutomateDesktop",
      "storeId": "9NFTCH6J7FHV"
    },
    "AppxMicrosoft_YourPhone": {
      "name": "Vincular ao Celular",
      "description": "Sincroniza mensagens, notifica\u00e7\u00f5es e fotos do celular.",
      "category": "Ecossistema Microsoft",
      "packageId": "Microsoft.YourPhone",
      "storeId": "9NMPJ99VJBWV"
    },
    "AppxMicrosoft_MicrosoftStickyNotes": {
      "name": "Notas Autoadesivas",
      "description": "Notas r\u00e1pidas na \u00e1rea de trabalho.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.MicrosoftStickyNotes",
      "storeId": "9NBLGGH4QGHW"
    },
    "AppxMicrosoft_WindowsSoundRecorder": {
      "name": "Gravador de Som",
      "description": "Grava \u00e1udio do microfone.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.WindowsSoundRecorder",
      "storeId": "9WZDNCRFHWKN"
    },
    "AppxMicrosoft_WindowsAlarms": {
      "name": "Rel\u00f3gio",
      "description": "Alarmes, timer, cron\u00f4metro e sess\u00f5es de foco.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.WindowsAlarms",
      "storeId": "9WZDNCRFJ3PR"
    },
    "AppxMicrosoft_Paint": {
      "name": "Paint",
      "description": "Desenho e edi\u00e7\u00e3o b\u00e1sica de imagens.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.Paint",
      "storeId": "9PCFS5B6T72H"
    },
    "AppxMicrosoft_WindowsNotepad": {
      "name": "Bloco de Notas",
      "description": "Editor de texto simples.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.WindowsNotepad",
      "storeId": "9MSMLRH6LZF3"
    },
    "AppxMicrosoft_ScreenSketch": {
      "name": "Ferramenta de Captura",
      "description": "Captura e grava a tela.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.ScreenSketch",
      "storeId": "9MZ95KL8MR0L"
    },
    "AppxMicrosoft_Copilot": {
      "name": "Copilot",
      "description": "Assistente de IA da Microsoft.",
      "category": "Bing e servi\u00e7os web",
      "packageId": "Microsoft.Copilot",
      "storeId": "9NHT9RB2F4HD"
    },
    "AppxMicrosoft_WindowsCalculator": {
      "name": "Calculadora",
      "description": "Calculadora padr\u00e3o, cient\u00edfica e conversor.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.WindowsCalculator",
      "storeId": "9WZDNCRFHVN5"
    },
    "AppxMicrosoft_WindowsCamera": {
      "name": "C\u00e2mera",
      "description": "Fotos e v\u00eddeos com a webcam.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.WindowsCamera",
      "storeId": "9WZDNCRFJBBG"
    },
    "AppxMicrosoft_WindowsPhotos": {
      "name": "Fotos",
      "description": "Visualizador e editor b\u00e1sico de imagens.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.Windows.Photos",
      "storeId": "9WZDNCRFJBH4"
    },
    "AppxMicrosoft_BingNews": {
      "name": "Not\u00edcias",
      "description": "Manchetes e not\u00edcias personalizadas.",
      "category": "Bing e servi\u00e7os web",
      "packageId": "Microsoft.BingNews",
      "storeId": "9WZDNCRFHVFW"
    },
    "AppxMicrosoft_BingWeather": {
      "name": "Clima",
      "description": "Previs\u00e3o do tempo e radar.",
      "category": "Bing e servi\u00e7os web",
      "packageId": "Microsoft.BingWeather",
      "storeId": "9WZDNCRFJ3Q2"
    },
    "AppxMicrosoft_GamingApp": {
      "name": "App Xbox",
      "description": "Biblioteca de jogos e Game Pass.",
      "category": "Xbox e jogos",
      "packageId": "Microsoft.GamingApp",
      "storeId": "9MV0B5HZVK9Z"
    },
    "AppxMicrosoft_XboxGamingOverlay": {
      "name": "Xbox Game Bar",
      "description": "Sobreposi\u00e7\u00e3o de jogos (Win+G) com grava\u00e7\u00e3o e widgets.",
      "category": "Xbox e jogos",
      "packageId": "Microsoft.XboxGamingOverlay",
      "storeId": "9NZKPSTSNW4P"
    },
    "AppxMicrosoft_XboxIdentityProvider": {
      "name": "Xbox Identity Provider",
      "description": "Login da conta Xbox em jogos.",
      "category": "Xbox e jogos",
      "packageId": "Microsoft.XboxIdentityProvider",
      "storeId": "9WZDNCRD1HKW"
    },
    "AppxMicrosoft_XboxSpeechToTextOverlay": {
      "name": "Xbox Fala para Texto",
      "description": "Legendas e transcri\u00e7\u00e3o de voz em jogos.",
      "category": "Xbox e jogos",
      "packageId": "Microsoft.XboxSpeechToTextOverlay",
      "storeId": ""
    },
    "AppxMicrosoft_Xbox_TCUI": {
      "name": "Xbox TCUI",
      "description": "Interface de conta Xbox usada por jogos.",
      "category": "Xbox e jogos",
      "packageId": "Microsoft.Xbox.TCUI",
      "storeId": ""
    },
    "AppxMicrosoft_StartExperiencesApp": {
      "name": "Start Experiences (Widgets)",
      "description": "Alimenta o painel de Widgets.",
      "category": "Bing e servi\u00e7os web",
      "packageId": "Microsoft.StartExperiencesApp",
      "storeId": "9PC1H9VN18CM"
    },
    "AppxMicrosoft_MicrosoftSolitaireCollection": {
      "name": "Paci\u00eancia (Solitaire)",
      "description": "Cole\u00e7\u00e3o de jogos de cartas.",
      "category": "Xbox e jogos",
      "packageId": "Microsoft.MicrosoftSolitaireCollection",
      "storeId": ""
    },
    "AppxMicrosoft_ZuneVideo": {
      "name": "Filmes e TV",
      "description": "Player e loja de v\u00eddeos.",
      "category": "Utilit\u00e1rios e produtividade",
      "packageId": "Microsoft.ZuneVideo",
      "storeId": "9WZDNCRFJ3P2"
    }
  },
  "recommended": [
    "AppxMicrosoft_WindowsFeedbackHub",
    "AppxMicrosoft_GetHelp",
    "AppxMicrosoft_MicrosoftOfficeHub",
    "AppxMicrosoft_WindowsCalculator",
    "AppxClipchamp_Clipchamp",
    "AppxMicrosoft_WindowsAlarms",
    "AppxMicrosoftCorporationII_QuickAssist",
    "AppxMicrosoft_WindowsSoundRecorder",
    "AppxMicrosoft_MicrosoftStickyNotes",
    "AppxMicrosoft_Todos",
    "AppxMicrosoft_MicrosoftSolitaireCollection",
    "AppxMicrosoft_PowerAutomateDesktop",
    "AppxMicrosoft_WindowsDevHome",
    "AppxMicrosoft_BingWeather",
    "AppxMicrosoft_StartExperiencesApp",
    "AppxMicrosoft_BingNews",
    "AppxMicrosoft_Copilot",
    "AppxMicrosoft_BingSearch"
  ]
}
'@ | ConvertFrom-Json

$sync.configs.dns = @'
{
  "Google": {
    "BenchmarkEligible": true,
    "Primary": "8.8.8.8",
    "Secondary": "8.8.4.4",
    "Primary6": "2001:4860:4860::8888",
    "Secondary6": "2001:4860:4860::8844",
    "DohTemplate": "https://dns.google/dns-query",
    "name": "Google"
  },
  "Cloudflare": {
    "BenchmarkEligible": true,
    "Primary": "1.1.1.1",
    "Secondary": "1.0.0.1",
    "Primary6": "2606:4700:4700::1111",
    "Secondary6": "2606:4700:4700::1001",
    "DohTemplate": "https://cloudflare-dns.com/dns-query",
    "name": "Cloudflare"
  },
  "Cloudflare_Malware": {
    "Primary": "1.1.1.2",
    "Secondary": "1.0.0.2",
    "Primary6": "2606:4700:4700::1112",
    "Secondary6": "2606:4700:4700::1002",
    "DohTemplate": "https://security.cloudflare-dns.com/dns-query",
    "name": "Cloudflare (bloqueia malware)"
  },
  "Cloudflare_Malware_Adult": {
    "Primary": "1.1.1.3",
    "Secondary": "1.0.0.3",
    "Primary6": "2606:4700:4700::1113",
    "Secondary6": "2606:4700:4700::1003",
    "DohTemplate": "https://family.cloudflare-dns.com/dns-query",
    "name": "Cloudflare (malware + adulto)"
  },
  "Open_DNS": {
    "Primary": "208.67.222.222",
    "Secondary": "208.67.220.220",
    "Primary6": "2620:119:35::35",
    "Secondary6": "2620:119:53::53",
    "DohTemplate": "https://doh.opendns.com/dns-query",
    "name": "OpenDNS"
  },
  "Quad9": {
    "Primary": "9.9.9.9",
    "Secondary": "149.112.112.112",
    "Primary6": "2620:fe::fe",
    "Secondary6": "2620:fe::9",
    "DohTemplate": "https://dns.quad9.net/dns-query",
    "name": "Quad9 (bloqueia malware)"
  },
  "AdGuard_Ads_Trackers": {
    "Primary": "94.140.14.14",
    "Secondary": "94.140.15.15",
    "Primary6": "2a10:50c0::ad1:ff",
    "Secondary6": "2a10:50c0::ad2:ff",
    "DohTemplate": "https://dns.adguard-dns.com/dns-query",
    "name": "AdGuard (bloqueia an\u00fancios)"
  },
  "AdGuard_Ads_Trackers_Malware_Adult": {
    "Primary": "94.140.14.15",
    "Secondary": "94.140.15.16",
    "Primary6": "2a10:50c0::bad1:ff",
    "Secondary6": "2a10:50c0::bad2:ff",
    "DohTemplate": "https://family.adguard-dns.com/dns-query",
    "name": "AdGuard Fam\u00edlia"
  }
}
'@ | ConvertFrom-Json

$sync.configs.features = @'
{
  "FeatureDotNet": {
    "name": ".NET Framework 2, 3 e 4",
    "description": "Necess\u00e1rio para muitos programas e jogos antigos.",
    "feature": [
      "NetFx4-AdvSrvs",
      "NetFx3"
    ]
  },
  "FeatureHyperV": {
    "name": "Hyper-V",
    "description": "Virtualiza\u00e7\u00e3o da Microsoft para criar e gerenciar m\u00e1quinas virtuais.",
    "feature": [
      "Microsoft-Hyper-V-All"
    ]
  },
  "FeatureLegacyMedia": {
    "name": "Componentes de m\u00eddia legados",
    "description": "Windows Media Player, DirectPlay e componentes de jogos antigos.",
    "feature": [
      "WindowsMediaPlayer",
      "MediaPlayback",
      "DirectPlay",
      "LegacyComponents"
    ]
  },
  "FeatureWSL": {
    "name": "Subsistema do Windows para Linux (WSL)",
    "description": "Roda programas Linux direto no Windows, sem m\u00e1quina virtual separada.",
    "feature": [
      "VirtualMachinePlatform",
      "Microsoft-Windows-Subsystem-Linux"
    ]
  },
  "FeatureNFS": {
    "name": "Cliente NFS",
    "description": "Acesso a pastas compartilhadas via Network File System.",
    "feature": [
      "ServicesForNFS-ClientOnly",
      "ClientForNFS-Infrastructure",
      "NFS-Administration"
    ],
    "invokeScript": [
      "nfsadmin client stop",
      "Set-ItemProperty -Path 'HKLM:\\SOFTWARE\\Microsoft\\ClientForNFS\\CurrentVersion\\Default' -Name 'AnonymousUID' -Type DWord -Value 0",
      "Set-ItemProperty -Path 'HKLM:\\SOFTWARE\\Microsoft\\ClientForNFS\\CurrentVersion\\Default' -Name 'AnonymousGID' -Type DWord -Value 0",
      "nfsadmin client start",
      "nfsadmin client localhost config fileaccess=755 SecFlavors=+sys -krb5 -krb5i"
    ]
  },
  "FeatureRegBackup": {
    "name": "Backup di\u00e1rio do Registro",
    "description": "Reativa o backup autom\u00e1tico do Registro todos os dias \u00e0s 00:30.",
    "invokeScript": [
      "New-ItemProperty -Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Configuration Manager' -Name 'EnablePeriodicBackup' -Type DWord -Value 1 -Force\nNew-ItemProperty -Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Configuration Manager' -Name 'BackupCount' -Type DWord -Value 2 -Force\n$action = New-ScheduledTaskAction -Execute 'schtasks' -Argument '/run /i /tn \"\\Microsoft\\Windows\\Registry\\RegIdleBackup\"'\n$trigger = New-ScheduledTaskTrigger -Daily -At 00:30\nRegister-ScheduledTask -Action $action -Trigger $trigger -TaskName 'AutoRegBackup' -Description 'Create System Registry Backups' -User 'System'"
    ]
  },
  "FeatureEnableLegacyRecovery": {
    "name": "Ativar recupera\u00e7\u00e3o F8 cl\u00e1ssica",
    "description": "Ativa o menu de op\u00e7\u00f5es avan\u00e7adas de inicializa\u00e7\u00e3o com a tecla F8.",
    "invokeScript": [
      "bcdedit /set bootmenupolicy legacy"
    ]
  },
  "FeatureDisableLegacyRecovery": {
    "name": "Desativar recupera\u00e7\u00e3o F8 cl\u00e1ssica",
    "description": "Volta ao menu de inicializa\u00e7\u00e3o padr\u00e3o do Windows.",
    "invokeScript": [
      "bcdedit /set bootmenupolicy standard"
    ]
  },
  "FeatureSandbox": {
    "name": "\u00c1rea Restrita do Windows (Sandbox)",
    "description": "Uma m\u00e1quina virtual leve e descart\u00e1vel para testar programas com seguran\u00e7a. Requer Windows Pro ou superior.",
    "feature": [
      "Containers-DisposableClientVM"
    ]
  }
}
'@ | ConvertFrom-Json

$sync.configs.panels = @'
{
  "PanelControl": {
    "name": "Painel de Controle",
    "command": "control",
    "icon": "\ue713"
  },
  "PanelComputer": {
    "name": "Gerenciamento do Computador",
    "command": "compmgmt.msc",
    "icon": "\ue7f4"
  },
  "PanelNetwork": {
    "name": "Conex\u00f5es de Rede",
    "command": "ncpa.cpl",
    "icon": "\ue968"
  },
  "PanelPower": {
    "name": "Op\u00e7\u00f5es de Energia",
    "command": "powercfg.cpl",
    "icon": "\ue83f"
  },
  "PanelPrinter": {
    "name": "Impressoras",
    "command": "Start-Process 'shell:::{A8A91A66-3A7D-4424-8D24-04E180695C7A}'",
    "icon": "\ue749"
  },
  "PanelPrograms": {
    "name": "Programas e Recursos",
    "command": "appwiz.cpl",
    "icon": "\ue71d"
  },
  "PanelRegion": {
    "name": "Regi\u00e3o",
    "command": "intl.cpl",
    "icon": "\ue909"
  },
  "PanelSecurity": {
    "name": "Seguran\u00e7a e Manuten\u00e7\u00e3o",
    "command": "wscui.cpl",
    "icon": "\ue72e"
  },
  "PanelSound": {
    "name": "Som",
    "command": "mmsys.cpl",
    "icon": "\ue767"
  },
  "PanelSystem": {
    "name": "Propriedades do Sistema",
    "command": "sysdm.cpl",
    "icon": "\ue770"
  },
  "PanelTimedate": {
    "name": "Data e Hora",
    "command": "timedate.cpl",
    "icon": "\ue823"
  },
  "PanelFirewall": {
    "name": "Firewall do Windows",
    "command": "firewall.cpl",
    "icon": "\ue785"
  },
  "PanelRestore": {
    "name": "Restaura\u00e7\u00e3o do Sistema",
    "command": "rstrui.exe",
    "icon": "\ue777"
  },
  "PanelMouse": {
    "name": "Mouse",
    "command": "main.cpl",
    "icon": "\ue962"
  }
}
'@ | ConvertFrom-Json

$sync.configs.presets = @'
{
  "Recomendado": {
    "description": "Ajustes seguros para qualquer PC.",
    "tweaks": [
      "TweakActivity",
      "TweakConsumerFeatures",
      "TweakDisableExplorerAutoDiscovery",
      "TweakWPBT",
      "TweakLocation",
      "TweakServices",
      "TweakTelemetry",
      "TweakDeliveryOptimization",
      "TweakDiskCleanup",
      "TweakDeleteTempFiles",
      "TweakEndTaskOnTaskbar",
      "TweakRestorePoint",
      "TweakTips",
      "TweakAdvertisingID"
    ]
  },
  "M\u00ednimo": {
    "description": "S\u00f3 o essencial: telemetria, servi\u00e7os e apps patrocinados.",
    "tweaks": [
      "TweakConsumerFeatures",
      "TweakWPBT",
      "TweakServices",
      "TweakTelemetry"
    ]
  },
  "Jogos": {
    "description": "Recomendado + ajustes de desempenho para jogos.",
    "tweaks": [
      "TweakActivity",
      "TweakConsumerFeatures",
      "TweakDisableExplorerAutoDiscovery",
      "TweakWPBT",
      "TweakLocation",
      "TweakServices",
      "TweakTelemetry",
      "TweakDeliveryOptimization",
      "TweakDiskCleanup",
      "TweakDeleteTempFiles",
      "TweakEndTaskOnTaskbar",
      "TweakRestorePoint",
      "TweakGameDVR",
      "TweakFSO",
      "TweakGamePriority",
      "TweakMenuDelay",
      "TweakStartupDelay"
    ]
  },
  "Privacidade": {
    "description": "Recomendado + todos os ajustes de privacidade.",
    "tweaks": [
      "TweakActivity",
      "TweakConsumerFeatures",
      "TweakDisableExplorerAutoDiscovery",
      "TweakWPBT",
      "TweakLocation",
      "TweakServices",
      "TweakTelemetry",
      "TweakDeliveryOptimization",
      "TweakDiskCleanup",
      "TweakDeleteTempFiles",
      "TweakEndTaskOnTaskbar",
      "TweakRestorePoint",
      "TweakAdvertisingID",
      "TweakTailored",
      "TweakFeedback",
      "TweakTips",
      "TweakLockScreenAds",
      "TweakInking",
      "TweakCopilot",
      "TweakRecall",
      "TweakErrorReporting"
    ]
  },
  "Avan\u00e7ado": {
    "description": "Para quem sabe o que est\u00e1 fazendo: remove OneDrive, IA, Widgets e mais.",
    "tweaks": [
      "TweakRestorePoint",
      "TweakActivity",
      "TweakConsumerFeatures",
      "TweakDisableExplorerAutoDiscovery",
      "TweakWPBT",
      "TweakLocation",
      "TweakServices",
      "TweakTelemetry",
      "TweakDeliveryOptimization",
      "TweakDeleteTempFiles",
      "TweakEndTaskOnTaskbar",
      "TweakDisableStoreSearch",
      "TweakRevertStartMenu",
      "TweakWidget",
      "TweakRemoveOneDrive",
      "TweakWindowsAI",
      "TweakRightClickMenu"
    ]
  }
}
'@ | ConvertFrom-Json

$sync.configs.toggles = @'
{
  "ToggleMouseAcceleration": {
    "name": "Acelera\u00e7\u00e3o do mouse",
    "description": "Faz o cursor se mover conforme a velocidade do movimento f\u00edsico do mouse. Muitos jogadores preferem desligar.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Mouse",
        "Name": "MouseSpeed",
        "Value": "1",
        "Type": "String",
        "OriginalValue": "0",
        "DefaultState": "true"
      },
      {
        "Path": "HKCU:\\Control Panel\\Mouse",
        "Name": "MouseThreshold1",
        "Value": "6",
        "Type": "String",
        "OriginalValue": "0",
        "DefaultState": "true"
      },
      {
        "Path": "HKCU:\\Control Panel\\Mouse",
        "Name": "MouseThreshold2",
        "Value": "10",
        "Type": "String",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleWindowSnapping": {
    "name": "Ajuste de janelas (Snap)",
    "description": "Encaixa janelas nas bordas da tela ao arrast\u00e1-las.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Desktop",
        "Name": "WindowArrangementActive",
        "Value": "1",
        "Type": "String",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleScrollbars": {
    "name": "Barras de rolagem sempre vis\u00edveis",
    "description": "Ligado: barras de rolagem sempre aparecem. Desligado: o Windows as oculta quando n\u00e3o est\u00e3o em uso.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Accessibility",
        "Name": "DynamicScrollbars",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleTaskView": {
    "name": "Bot\u00e3o Vis\u00e3o de Tarefas",
    "description": "Mostra ou oculta o bot\u00e3o Vis\u00e3o de Tarefas na barra de tarefas.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "ShowTaskViewButton",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleLongPaths": {
    "name": "Caminhos longos",
    "description": "Permite caminhos de arquivo com mais de 260 caracteres.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem",
        "Name": "LongPathsEnabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleLoginBlur": {
    "name": "Desfoque na tela de login",
    "description": "Aplica o efeito acr\u00edlico desfocado no fundo da tela de login.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\System",
        "Name": "DisableAcrylicBackgroundOnLogon",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleTransparency": {
    "name": "Efeitos de transpar\u00eancia",
    "description": "Aplica transpar\u00eancia na barra de tarefas, menu Iniciar e janelas. Desligar economiza um pouco de GPU.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        "Name": "EnableTransparency",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleExplorerThisPC": {
    "name": "Explorador abre em Este Computador",
    "description": "Abre o Explorador de Arquivos em Este Computador em vez da p\u00e1gina In\u00edcio.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "LaunchTo",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleVerboseLogon": {
    "name": "Mensagens detalhadas ao iniciar",
    "description": "Mostra mensagens detalhadas durante a inicializa\u00e7\u00e3o e o desligamento.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System",
        "Name": "VerboseStatus",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleGameMode": {
    "name": "Modo de Jogo",
    "description": "Faz o Windows priorizar recursos para jogos.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\GameBar",
        "Name": "AllowAutoGameMode",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\GameBar",
        "Name": "AutoGameModeEnabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleHiddenFiles": {
    "name": "Mostrar arquivos ocultos",
    "description": "Exibe arquivos e pastas ocultos no Explorador.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "Hidden",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "false"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ]
  },
  "ToggleShowExt": {
    "name": "Mostrar extens\u00f5es de arquivos",
    "description": "Exibe as extens\u00f5es (.exe, .png, .pdf) no Explorador de Arquivos.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "HideFileExt",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "false"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ]
  },
  "ComboMPO": {
    "name": "Multiplane Overlay (MPO)",
    "description": "Combina camadas de imagem na tela. Desativar pode resolver tremula\u00e7\u00e3o e travamentos em algumas placas de v\u00eddeo. Aplicado na hora.",
    "type": "combo",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\Dwm",
        "Name": "OverlayTestMode",
        "Type": "DWord",
        "DefaultValue": "0",
        "Values": {
          "Ativado": "<RemoveEntry>",
          "Desativado (compatibilidade)": "5",
          "Totalmente desativado": "5"
        }
      },
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\GraphicsDrivers",
        "Name": "DisableOverlays",
        "Type": "DWord",
        "DefaultValue": "0",
        "Values": {
          "Ativado": "<RemoveEntry>",
          "Desativado (compatibilidade)": "<RemoveEntry>",
          "Totalmente desativado": "1"
        }
      }
    ],
    "items": [
      "Ativado",
      "Desativado (compatibilidade)",
      "Totalmente desativado"
    ],
    "itemDescriptions": {
      "Ativado": "Comportamento padr\u00e3o do Windows.",
      "Desativado (compatibilidade)": "Desativa o MPO pelo m\u00e9todo menos agressivo (OverlayTestMode=5).",
      "Totalmente desativado": "Desativa o MPO pelo m\u00e9todo mais agressivo (OverlayTestMode=5 e DisableOverlays=1)."
    }
  },
  "ToggleNewOutlook": {
    "name": "Novo Outlook",
    "description": "Usa a nova vers\u00e3o do aplicativo Outlook.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\SOFTWARE\\Microsoft\\Office\\16.0\\Outlook\\Preferences",
        "Name": "UseNewOutlook",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Office\\16.0\\Outlook\\Options\\General",
        "Name": "HideNewOutlookToggle",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "true"
      },
      {
        "Path": "HKCU:\\Software\\Policies\\Microsoft\\Office\\16.0\\Outlook\\Options\\General",
        "Name": "DoNewOutlookAutoMigration",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "false"
      },
      {
        "Path": "HKCU:\\Software\\Policies\\Microsoft\\Office\\16.0\\Outlook\\Preferences",
        "Name": "NewOutlookMigrationUserSetting",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleNumLock": {
    "name": "Num Lock ao ligar o PC",
    "description": "Liga o Num Lock automaticamente ao iniciar o Windows.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKU:\\.Default\\Control Panel\\Keyboard",
        "Name": "InitialKeyboardIndicators",
        "Value": "2",
        "Type": "String",
        "OriginalValue": "0",
        "DefaultState": "false"
      },
      {
        "Path": "HKCU:\\Control Panel\\Keyboard",
        "Name": "InitialKeyboardIndicators",
        "Value": "2",
        "Type": "String",
        "OriginalValue": "0",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleBingSearch": {
    "name": "Pesquisa Bing no menu Iniciar",
    "description": "Mostra resultados da web (Bing) na pesquisa do Windows.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Search",
        "Name": "BingSearchEnabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleBatteryPercentage": {
    "name": "Porcentagem da bateria",
    "description": "Mostra a porcentagem num\u00e9rica ao lado do \u00edcone da bateria.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "IsBatteryPercentageEnabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleDisableLockscreen": {
    "name": "Pular a tela de bloqueio",
    "description": "Vai direto para a tela de login ao ligar ou acordar o PC.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\Personalization",
        "Name": "NoLockScreen",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "ToggleHideSettingsHome": {
    "name": "P\u00e1gina In\u00edcio das Configura\u00e7\u00f5es",
    "description": "Mostra a p\u00e1gina In\u00edcio no app Configura\u00e7\u00f5es.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer",
        "Name": "SettingsPageVisibility",
        "Value": "show:home",
        "Type": "String",
        "OriginalValue": "hide:home",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleStartMenuRecommendations": {
    "name": "Recomenda\u00e7\u00f5es no menu Iniciar",
    "description": "Mostra a se\u00e7\u00e3o Recomendados no menu Iniciar. Desligar tamb\u00e9m desativa o Windows Spotlight na tela de bloqueio.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\PolicyManager\\current\\device\\Start",
        "Name": "HideRecommendedSection",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "true"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\PolicyManager\\current\\device\\Education",
        "Name": "IsEducationEnvironment",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "true"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\Explorer",
        "Name": "HideRecommendedSection",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "true"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ]
  },
  "ToggleStandbyFix": {
    "name": "Rede durante o modo de espera moderno",
    "description": "Mant\u00e9m a rede conectada durante o modo de espera S0 em notebooks modernos.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\SOFTWARE\\Policies\\Microsoft\\Power\\PowerSettings\\f15576e8-98b7-4186-b944-eafa664402d9",
        "Name": "ACSettingIndex",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleClockSeconds": {
    "name": "Segundos no rel\u00f3gio",
    "description": "Mostra os segundos no rel\u00f3gio da barra de tarefas.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "ShowSecondsInSystemClock",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "0",
        "DefaultState": "false"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ]
  },
  "ToggleS3Sleep": {
    "name": "Suspens\u00e3o S3",
    "description": "Alterna entre o Modern Standby e a suspens\u00e3o S3 cl\u00e1ssica, que corta a energia da CPU.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Power",
        "Name": "PlatformAoAcOverride",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleStickyKeys": {
    "name": "Teclas de Ader\u00eancia",
    "description": "Ativa as Teclas de Ader\u00eancia ao apertar Shift cinco vezes.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Accessibility\\StickyKeys",
        "Name": "Flags",
        "Value": "506",
        "Type": "DWord",
        "OriginalValue": "58",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleDetailedBSoD": {
    "name": "Tela azul detalhada",
    "description": "Mostra mais informa\u00e7\u00f5es t\u00e9cnicas quando ocorre uma tela azul (BSoD).",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\CrashControl",
        "Name": "DisplayParameters",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "false"
      },
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\CrashControl",
        "Name": "DisableEmoticon",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "false"
      }
    ]
  },
  "ToggleDarkMode": {
    "name": "Tema escuro do Windows",
    "description": "Usa o modo escuro no sistema e nos aplicativos.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        "Name": "AppsUseLightTheme",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "false"
      },
      {
        "Path": "HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        "Name": "SystemUsesLightTheme",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1",
        "DefaultState": "false"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate"
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate"
    ]
  },
  "ToggleThisPCDesktop": {
    "name": "\u00cdcone Este Computador na \u00e1rea de trabalho",
    "description": "Mostra o \u00edcone Este Computador na \u00e1rea de trabalho.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\HideDesktopIcons\\NewStartPanel",
        "Name": "{20D04FE0-3AEA-1069-A2D8-08002B30309D}",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1",
        "DefaultState": "false"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate"
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate"
    ]
  },
  "ToggleTaskbarSearch": {
    "name": "\u00cdcone de pesquisa na barra de tarefas",
    "description": "Mostra ou oculta o bot\u00e3o de pesquisa na barra de tarefas.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Search",
        "Name": "SearchboxTaskbarMode",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ]
  },
  "ToggleTaskbarAlignment": {
    "name": "\u00cdcones centralizados na barra de tarefas",
    "description": "Ligado: \u00edcones no centro. Desligado: \u00edcones \u00e0 esquerda, como no Windows 10.",
    "type": "toggle",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "TaskbarAl",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0",
        "DefaultState": "true"
      }
    ],
    "invokeScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ],
    "undoScript": [
      "Invoke-WSExplorerUpdate -action \"restart\""
    ]
  }
}
'@ | ConvertFrom-Json

$sync.configs.tweaks = @'
{
  "TweakRestorePoint": {
    "name": "Criar ponto de restaura\u00e7\u00e3o",
    "description": "Cria um ponto de restaura\u00e7\u00e3o do sistema antes de aplicar as altera\u00e7\u00f5es, para voc\u00ea poder voltar atr\u00e1s se algo der errado.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\SystemRestore",
        "Name": "SystemRestorePointCreationFrequency",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1440"
      }
    ],
    "invokeScript": [
      "[void](New-WSRestorePoint -Description \"Ponto de restauracao criado pelo WINSPEED\")"
    ]
  },
  "TweakDeleteTempFiles": {
    "name": "Apagar arquivos tempor\u00e1rios",
    "description": "Esvazia as pastas TEMP do usu\u00e1rio e do Windows.",
    "category": "essencial",
    "invokeScript": [
      "# A temp folder always holds files something has open, including this run's own, and\n# the job layer counts a logged error as a failed step. Preserve PowerShell 7's\n# Windows PowerShell compatibility proxy modules (remoteIpMoProxy_*) so subsequent\n# tweaks calling Get-AppxPackage continue to work in the same session.\n$TempDirs = @($Env:Temp)\nif (-not [string]::IsNullOrWhiteSpace($Env:SystemRoot)) {\n    $TempDirs += Join-Path $Env:SystemRoot 'Temp'\n}\nforeach ($TempDir in $TempDirs) {\n    if (-not [string]::IsNullOrWhiteSpace($TempDir) -and (Test-Path -LiteralPath $TempDir -PathType Container -ErrorAction SilentlyContinue)) {\n        Get-ChildItem -LiteralPath $TempDir -Force -ErrorAction SilentlyContinue |\n            Where-Object Name -notlike 'remoteIpMoProxy_*' |\n            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue\n    }\n}"
    ]
  },
  "TweakPreventDeviceMetadataFromNetwork": {
    "name": "Bloquear apps de dispositivos",
    "description": "Impede a instala\u00e7\u00e3o autom\u00e1tica de apps e propagandas ao conectar dispositivos, como monitores e perif\u00e9ricos.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\Device Metadata",
        "Name": "PreventDeviceMetadataFromNetwork",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakDeliveryOptimization": {
    "name": "Desativar Otimiza\u00e7\u00e3o de Entrega",
    "description": "Impede que o Windows use sua internet para enviar atualiza\u00e7\u00f5es a outros PCs da rede ou da internet.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\DeliveryOptimization",
        "Name": "DODownloadMode",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakWPBT": {
    "name": "Desativar WPBT",
    "description": "Impede que o fabricante do PC execute ou instale programas automaticamente na inicializa\u00e7\u00e3o (tabela WPBT da BIOS).",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager",
        "Name": "DisableWpbtExecution",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakConsumerFeatures": {
    "name": "Desativar apps patrocinados",
    "description": "Impede a instala\u00e7\u00e3o autom\u00e1tica de apps promovidos (jogos, redes sociais) e reduz sugest\u00f5es da Store.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\CloudContent",
        "Name": "DisableWindowsConsumerFeatures",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakDisableExplorerAutoDiscovery": {
    "name": "Desativar detec\u00e7\u00e3o autom\u00e1tica de pastas",
    "description": "Impede o Explorador de adivinhar o tipo de cada pasta, deixando a navega\u00e7\u00e3o mais r\u00e1pida. Desativa o agrupamento autom\u00e1tico.",
    "category": "essencial",
    "invokeScript": [
      "# Previously detected folders\n$bags = \"HKCU:\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\Bags\"\n\n# Folder types lookup table\n$bagMRU = \"HKCU:\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\BagMRU\"\n\n# Save current folder views so undo can put them back\n$backup = \"$Env:LocalAppData\\WINSPEED\\FolderViews\"\n$hasBackup = Test-Path -LiteralPath \"$backup\\Saved\"\nif (!$hasBackup -and ((Test-Path -LiteralPath \"$backup\\Bags.reg\") -or (Test-Path -LiteralPath \"$backup\\BagMRU.reg\"))) {\n  Write-Warning \"The folder view backup in $backup is incomplete, leaving folder views untouched\"\n  return\n}\nif (!$hasBackup) {\n  New-Item -Path $backup -ItemType Directory -Force -ErrorAction Stop | Out-Null\n  $saved = $true\n  if (Test-Path $bags) {\n    reg export \"HKCU\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\Bags\" \"$backup\\Bags.reg\" /y | Out-Null\n    $saved = $LASTEXITCODE -eq 0\n  }\n  if ($saved -and (Test-Path $bagMRU)) {\n    reg export \"HKCU\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\BagMRU\" \"$backup\\BagMRU.reg\" /y | Out-Null\n    $saved = $LASTEXITCODE -eq 0\n  }\n  if (!$saved) {\n    Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue\n    Write-Warning \"Could not back up folder views, leaving them untouched\"\n    return\n  }\n  # Also record an originally empty view database, and keep the first snapshot for retries\n  Set-Content -LiteralPath \"$backup\\Saved\" -Value 'Original folder views saved' -ErrorAction Stop\n  Write-Host \"Saved folder views to $backup\"\n}\n\n# Flush Explorer view database. Explorer creates these keys only after a folder\n# view has been saved, so skip them when missing or already removed\nif (Test-Path $bags) {\n  Remove-Item -Path $bags -Recurse -Force\n  Write-Host \"Removed $bags\"\n}\n\nif (Test-Path $bagMRU) {\n  Remove-Item -Path $bagMRU -Recurse -Force\n  Write-Host \"Removed $bagMRU\"\n}\n\n# Every folder\n$allFolders = \"HKCU:\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\Bags\\AllFolders\\Shell\"\n\nif (!(Test-Path $allFolders)) {\n  New-Item -Path $allFolders -Force\n  Write-Host \"Created $allFolders\"\n}\n\n# Generic view\nNew-ItemProperty -Path $allFolders -Name \"FolderType\" -Value \"NotSpecified\" -PropertyType String -Force\nWrite-Host \"Set FolderType to NotSpecified\"\n\nWrite-Host Please sign out and back in, or restart your computer to apply the changes!"
    ],
    "undoScript": [
      "# Previously detected folders\n$bags = \"HKCU:\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\Bags\"\n\n# Folder types lookup table\n$bagMRU = \"HKCU:\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\BagMRU\"\n\n# Read the saved folder views once and check them before removing anything.\n# The checked copy is what gets imported, so the file can't be swapped in between\n$backup = \"$Env:LocalAppData\\WINSPEED\\FolderViews\"\nif (!(Test-Path -LiteralPath \"$backup\\Saved\") -and ((Test-Path -LiteralPath \"$backup\\Bags.reg\") -or (Test-Path -LiteralPath \"$backup\\BagMRU.reg\"))) {\n  Write-Warning \"The folder view backup in $backup is incomplete, leaving folder views untouched\"\n  return\n}\n$allowedKey = '^\\[HKEY_CURRENT_USER\\\\Software\\\\Classes\\\\Local Settings\\\\Software\\\\Microsoft\\\\Windows\\\\Shell\\\\(?:Bags|BagMRU)(?:\\\\[^\\]]*)?\\]\\s*$'\n$saved = @()\nforeach ($f in \"$backup\\Bags.reg\", \"$backup\\BagMRU.reg\") {\n  if (Test-Path -LiteralPath $f) {\n    $text = Get-Content -LiteralPath $f -Raw -ErrorAction Stop\n    if ($text -split \"`r?`n\" | Where-Object { $_.TrimStart().StartsWith(\"[\") -and $_.TrimStart() -notmatch $allowedKey }) {\n      Write-Warning \"Backup in $backup has unexpected keys, leaving folder views untouched\"\n      return\n    }\n    $saved += $text\n  }\n}\n\n# Flush Explorer view database. Explorer creates these keys only after a folder\n# view has been saved, so skip them when missing or already removed\nif (Test-Path $bags) {\n  Remove-Item -Path $bags -Recurse -Force\n  Write-Host \"Removed $bags\"\n}\n\nif (Test-Path $bagMRU) {\n  Remove-Item -Path $bagMRU -Recurse -Force\n  Write-Host \"Removed $bagMRU\"\n}\n\n# Put back the folder views saved when the tweak was applied\nif ($saved.Count -gt 0) {\n  $restored = $true\n  foreach ($text in $saved) {\n    # Only the admin that creates a file in Windows\\Temp can change it\n    $tmp = \"$Env:SystemRoot\\Temp\\WINSPEED-$([guid]::NewGuid()).reg\"\n    Set-Content -LiteralPath $tmp -Value $text -Encoding Unicode -ErrorAction Stop\n    reg import $tmp 2>&1 | Out-Null\n    $restored = $restored -and $LASTEXITCODE -eq 0\n    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue\n  }\n  if ($restored) {\n    Write-Host \"Restored folder views from $backup\"\n  } else {\n    Write-Warning \"Could not fully restore folder views, the backup is still in $backup\"\n  }\n} else {\n  Write-Host \"No saved folder views found, Explorer will use default views\"\n}\n\nWrite-Host Please sign out and back in, or restart your computer to apply the changes!"
    ]
  },
  "TweakActivity": {
    "name": "Desativar hist\u00f3rico de atividades",
    "description": "Impede que o Windows publique ou envie suas atividades para a Microsoft, mantendo o hist\u00f3rico da \u00e1rea de transfer\u00eancia.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\System",
        "Name": "EnableActivityFeed",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\System",
        "Name": "PublishUserActivities",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\System",
        "Name": "UploadUserActivities",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakLocation": {
    "name": "Desativar rastreamento de localiza\u00e7\u00e3o",
    "description": "Desliga o servi\u00e7o e as permiss\u00f5es de localiza\u00e7\u00e3o do Windows.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\location",
        "Name": "Value",
        "Value": "Deny",
        "Type": "String",
        "OriginalValue": "Allow"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Sensor\\Overrides\\{BFA794E4-F964-4FDB-90F6-51056BFE4B44}",
        "Name": "SensorPermissionState",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKLM:\\SYSTEM\\Maps",
        "Name": "AutoUpdateEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ],
    "service": [
      {
        "Name": "lfsvc",
        "StartupType": "Disabled",
        "OriginalType": "Manual"
      }
    ]
  },
  "TweakDisableStoreSearch": {
    "name": "Desativar resultados da Microsoft Store na pesquisa",
    "description": "Bloqueia os cat\u00e1logos de pesquisa da Store no menu Iniciar. Pode afetar outras fun\u00e7\u00f5es da Store. Desfazer restaura as permiss\u00f5es salvas pelo WINSPEED.",
    "category": "essencial",
    "invokeScript": [
      "Set-WSStoreSearch"
    ],
    "undoScript": [
      "Set-WSStoreSearch -Undo"
    ]
  },
  "TweakTelemetry": {
    "name": "Desativar telemetria",
    "description": "Desativa a coleta e o envio de dados de diagn\u00f3stico para a Microsoft.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\AdvertisingInfo",
        "Name": "Enabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Privacy",
        "Name": "TailoredExperiencesWithDiagnosticDataEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Speech_OneCore\\Settings\\OnlineSpeechPrivacy",
        "Name": "HasAccepted",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Input\\TIPC",
        "Name": "Enabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\InputPersonalization",
        "Name": "RestrictImplicitInkCollection",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\InputPersonalization",
        "Name": "RestrictImplicitTextCollection",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\InputPersonalization\\TrainedDataStore",
        "Name": "HarvestContacts",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Personalization\\Settings",
        "Name": "AcceptedPrivacyPolicy",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\DataCollection",
        "Name": "AllowTelemetry",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "Start_TrackProgs",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\System",
        "Name": "PublishUserActivities",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Siuf\\Rules",
        "Name": "NumberOfSIUFInPeriod",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Siuf\\Rules",
        "Name": "PeriodInNanoSeconds",
        "Value": "<RemoveEntry>",
        "Type": "QWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ],
    "service": [
      {
        "Name": "diagtrack",
        "StartupType": "Disabled",
        "OriginalType": "Automatic"
      },
      {
        "Name": "WerSvc",
        "StartupType": "Disabled",
        "OriginalType": "Manual"
      }
    ],
    "invokeScript": [
      "# Disable Defender Auto Sample Submission\ntry {\n    Set-MpPreference -SubmitSamplesConsent 2 -ErrorAction Stop\n} catch {\n    # Skip Defender error 0x800106ba when its service is unavailable; other errors must fail.\n    if ($_.Exception.Message -notmatch '\\b0x800106ba\\b' -and $_.Exception.HResult -ne 0x800106BA) {\n        throw\n    }\n    Write-Warning 'Defender sample submission preference could not be changed; Defender may be unavailable or disabled.'\n    Write-WSLog -Level 'WARN' -Component 'Script' -Message 'Defender sample submission preference could not be changed; Defender may be unavailable or disabled.'\n}\n\n# Disable PowerShell 7 telemetry\n[Environment]::SetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', '1', 'Machine')"
    ],
    "undoScript": [
      "# Enable Defender Auto Sample Submission\ntry {\n    Set-MpPreference -SubmitSamplesConsent 1 -ErrorAction Stop\n} catch {\n    # Skip Defender error 0x800106ba when its service is unavailable; other errors must fail.\n    if ($_.Exception.Message -notmatch '\\b0x800106ba\\b' -and $_.Exception.HResult -ne 0x800106BA) {\n        throw\n    }\n    Write-Warning 'Defender sample submission preference could not be restored; Defender may be unavailable or disabled.'\n    Write-WSLog -Level 'WARN' -Component 'Script' -Message 'Defender sample submission preference could not be restored; Defender may be unavailable or disabled.'\n}\n\n# Enable PowerShell 7 telemetry\n[Environment]::SetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', '', 'Machine')"
    ]
  },
  "TweakDiskCleanup": {
    "name": "Executar Limpeza de Disco",
    "description": "Executa a Limpeza de Disco no C: e remove arquivos de atualiza\u00e7\u00f5es antigas. Pode demorar.",
    "category": "essencial",
    "invokeScript": [
      "# O cleanmgr termina com uma janela que espera um clique: parado, ele e fechado\n[void](Invoke-WSProcess -FilePath cleanmgr.exe -Arguments '/d', $Env:SystemDrive, '/VERYLOWDISK' -WindowStyle Normal -IdleSeconds 60 -Only -Quiet -Label 'Limpeza de Disco')\n[void](Invoke-WSProcess -FilePath dism.exe -Arguments '/online', '/Cleanup-Image', '/StartComponentCleanup', '/ResetBase' -IdleSeconds 0 -Label 'DISM')"
    ]
  },
  "TweakEndTaskOnTaskbar": {
    "name": "Finalizar tarefa com bot\u00e3o direito",
    "description": "Adiciona a op\u00e7\u00e3o 'Finalizar tarefa' ao clicar com o bot\u00e3o direito em um app na barra de tarefas.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced\\TaskbarDeveloperSettings",
        "Name": "TaskbarEndTask",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakPowerMenu": {
    "name": "Menu de energia s\u00f3 com Bloquear, Desligar e Reiniciar",
    "description": "Tira Suspender e Hibernar do bot\u00e3o de energia do menu Iniciar. A suspens\u00e3o autom\u00e1tica e o bot\u00e3o f\u00edsico do PC continuam funcionando.",
    "category": "essencial",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FlyoutMenuSettings",
        "Name": "ShowSleepOption",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FlyoutMenuSettings",
        "Name": "ShowHibernateOption",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FlyoutMenuSettings",
        "Name": "ShowLockOption",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ],
    "invokeScript": [
      "Get-Process -Name StartMenuExperienceHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue\nInvoke-WSExplorerUpdate -action \"restart\""
    ],
    "undoScript": [
      "Get-Process -Name StartMenuExperienceHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue\nInvoke-WSExplorerUpdate -action \"restart\""
    ]
  },
  "TweakWidget": {
    "name": "Remover Widgets",
    "description": "Remove o painel de Widgets (not\u00edcias e clima) da barra de tarefas.",
    "category": "essencial",
    "invokeScript": [
      "# Sometimes if you dont stop the Widgets process the removal may fail\n\nGet-Process *Widget* | Stop-Process -Force -ErrorAction SilentlyContinue\nRemove-WSAppx -Name Microsoft.WidgetsPlatformRuntime\nRemove-WSAppx -Name MicrosoftWindows.Client.WebExperience\n\nInvoke-WSExplorerUpdate -action \"restart\"\nWrite-Host \"Removed widgets\""
    ]
  },
  "TweakServices": {
    "name": "Servi\u00e7os em modo Manual",
    "description": "Coloca dezenas de servi\u00e7os que n\u00e3o precisam iniciar com o Windows em modo Manual. Eles continuam funcionando quando forem necess\u00e1rios.",
    "category": "essencial",
    "service": [
      {
        "Name": "CscService",
        "StartupType": "Disabled",
        "OriginalType": "Manual"
      },
      {
        "Name": "DiagTrack",
        "StartupType": "Disabled",
        "OriginalType": "Automatic"
      },
      {
        "Name": "MapsBroker",
        "StartupType": "Manual",
        "OriginalType": "Automatic"
      },
      {
        "Name": "StorSvc",
        "StartupType": "Manual",
        "OriginalType": "Automatic"
      },
      {
        "Name": "SharedAccess",
        "StartupType": "Disabled",
        "OriginalType": "Automatic"
      }
    ]
  },
  "TweakCopilot": {
    "name": "Desativar Copilot (sem remover)",
    "description": "Desliga o Copilot e esconde o bot\u00e3o, sem desinstalar nada. Para remover toda a IA, use o ajuste avan\u00e7ado.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Policies\\Microsoft\\Windows\\WindowsCopilot",
        "Name": "TurnOffWindowsCopilot",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\WindowsCopilot",
        "Name": "TurnOffWindowsCopilot",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "ShowCopilotButton",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakBrowserAI": {
    "name": "Remover a IA dos navegadores",
    "description": "Desliga a IA embutida no Chrome (bot\u00e3o Pe\u00e7a ao Gemini, Modo IA, modelo local de v\u00e1rios GB), Edge (Copilot), Firefox (inclui a tradu\u00e7\u00e3o de p\u00e1ginas, que usa IA) e Brave (Leo). Aplicado por pol\u00edtica: aparece 'Gerenciado pela organiza\u00e7\u00e3o' no navegador. Feche e abra o navegador para valer. No Edge conectado a uma conta Microsoft pessoal, a Microsoft ignora parte dessas pol\u00edticas e o bot\u00e3o do Copilot pode continuar. O Opera n\u00e3o tem pol\u00edtica para isso: desligue em opera://settings/ai.",
    "category": "privacidade",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "GeminiSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "GeminiActOnWebSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "GeminiSparkSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "GeminiChromeFileUploadSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "AIModeSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "SearchContentSharingSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "SmartTabSharingSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "ThirdPartyAiChatSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "ChromeSuggestionsSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "GenAILocalFoundationalModelSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "HelpMeWriteSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "HelpMeReadSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "HistorySearchSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "TabCompareSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "CreateThemesSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "FindsSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "TryOnYouSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "VoiceTypingSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "AutofillGenAiSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "AutofillPredictionSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "AutomatedPasswordChangeSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "DevToolsGenAiSettings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "Microsoft365CopilotChatIconEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "CopilotPageContext",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "EdgeEntraCopilotPageContext",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "CopilotNewTabPageEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "NewTabPageBingChatEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "CopilotAddressBarSuggestionsEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "AllowBrowsingWithCopilot",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "CopilotCoworkToolActionsEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "ComposeInlineEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "EdgeHistoryAISearchEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "AIGenThemesEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "RemixAvailability",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "BlueprintGWAAvailability",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "BuiltInAIAPIsEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "GenAILocalFoundationalModelSettings",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\AIControls\\Default",
        "Name": "Value",
        "Value": "blocked",
        "Type": "String",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\AIControls\\Default",
        "Name": "Locked",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\GenerativeAI",
        "Name": "Enabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\GenerativeAI",
        "Name": "Chatbot",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\GenerativeAI",
        "Name": "LinkPreviews",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\GenerativeAI",
        "Name": "TabGroups",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Mozilla\\Firefox\\GenerativeAI",
        "Name": "Locked",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveAIChatEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakAdvertisingID": {
    "name": "Desativar ID de publicidade",
    "description": "Impede que apps usem um identificador para mostrar an\u00fancios personalizados.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\AdvertisingInfo",
        "Name": "Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\AdvertisingInfo",
        "Name": "DisabledByGroupPolicy",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakRecall": {
    "name": "Desativar Recall (capturas de tela da IA)",
    "description": "Impede que o Windows tire capturas peri\u00f3dicas da tela para o recurso Recall.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\WindowsAI",
        "Name": "DisableAIDataAnalysis",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Policies\\Microsoft\\Windows\\WindowsAI",
        "Name": "DisableAIDataAnalysis",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakErrorReporting": {
    "name": "Desativar Relat\u00f3rio de Erros do Windows",
    "description": "N\u00e3o envia relat\u00f3rios de travamentos de programas para a Microsoft.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\Windows Error Reporting",
        "Name": "Disabled",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakLockScreenAds": {
    "name": "Desativar an\u00fancios na tela de bloqueio",
    "description": "Remove curiosidades, dicas e propagandas da tela de bloqueio.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "RotatingLockScreenOverlayEnabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SubscribedContent-338387Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakInking": {
    "name": "Desativar coleta de escrita e digita\u00e7\u00e3o",
    "description": "Impede o envio do que voc\u00ea digita e escreve \u00e0 m\u00e3o para melhorar o reconhecimento da Microsoft.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\InputPersonalization",
        "Name": "RestrictImplicitInkCollection",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "0"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\InputPersonalization",
        "Name": "RestrictImplicitTextCollection",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "0"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\InputPersonalization\\TrainedDataStore",
        "Name": "HarvestContacts",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Personalization\\Settings",
        "Name": "AcceptedPrivacyPolicy",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakTips": {
    "name": "Desativar dicas, sugest\u00f5es e an\u00fancios do Windows",
    "description": "Remove sugest\u00f5es nas Configura\u00e7\u00f5es, dicas do sistema e a tela 'Vamos concluir a configura\u00e7\u00e3o do seu dispositivo'.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SubscribedContent-338388Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SubscribedContent-338389Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SubscribedContent-353694Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SubscribedContent-353696Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SystemPaneSuggestionsEnabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager",
        "Name": "SoftLandingEnabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\UserProfileEngagement",
        "Name": "ScoobeSystemSettingEnabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakTailored": {
    "name": "Desativar experi\u00eancias personalizadas",
    "description": "Impede a Microsoft de usar seus dados de diagn\u00f3stico para dicas e an\u00fancios personalizados.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Privacy",
        "Name": "TailoredExperiencesWithDiagnosticDataEnabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakFeedback": {
    "name": "Desativar pedidos de feedback",
    "description": "O Windows deixa de pedir sua opini\u00e3o em notifica\u00e7\u00f5es.",
    "category": "privacidade",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Siuf\\Rules",
        "Name": "NumberOfSIUFInPeriod",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\DataCollection",
        "Name": "DoNotShowFeedbackNotifications",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakHAGS": {
    "name": "Ativar agendamento de GPU acelerado por hardware",
    "description": "Deixa a placa de v\u00eddeo gerenciar a pr\u00f3pria mem\u00f3ria, reduzindo lat\u00eancia. Requer GPU e driver compat\u00edveis. Reinicie ap\u00f3s aplicar.",
    "category": "jogos",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\GraphicsDrivers",
        "Name": "HwSchMode",
        "Type": "DWord",
        "Value": "2",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakGameDVR": {
    "name": "Desativar Game DVR (grava\u00e7\u00e3o em segundo plano)",
    "description": "Desliga a grava\u00e7\u00e3o autom\u00e1tica de jogos do Xbox Game Bar, que consome CPU e GPU.",
    "category": "jogos",
    "registry": [
      {
        "Path": "HKCU:\\System\\GameConfigStore",
        "Name": "GameDVR_Enabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\GameDVR",
        "Name": "AppCaptureEnabled",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "1"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\GameDVR",
        "Name": "AllowGameDVR",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakPowerThrottling": {
    "name": "Desativar Power Throttling",
    "description": "Impede o Windows de limitar a CPU de programas em segundo plano. N\u00e3o recomendado para notebooks na bateria.",
    "category": "jogos",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Power\\PowerThrottling",
        "Name": "PowerThrottlingOff",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakFSO": {
    "name": "Desativar otimiza\u00e7\u00f5es de tela cheia",
    "description": "Usa a tela cheia exclusiva nos jogos, o que pode reduzir o input lag em alguns t\u00edtulos.",
    "category": "jogos",
    "registry": [
      {
        "Path": "HKCU:\\System\\GameConfigStore",
        "Name": "GameDVR_FSEBehaviorMode",
        "Type": "DWord",
        "Value": "2",
        "OriginalValue": "0"
      },
      {
        "Path": "HKCU:\\System\\GameConfigStore",
        "Name": "GameDVR_HonorUserFSEBehaviorMode",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "0"
      },
      {
        "Path": "HKCU:\\System\\GameConfigStore",
        "Name": "GameDVR_FSEBehavior",
        "Type": "DWord",
        "Value": "2",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\System\\GameConfigStore",
        "Name": "GameDVR_DXGIHonorFSEWindowsCompatible",
        "Type": "DWord",
        "Value": "1",
        "OriginalValue": "0"
      }
    ]
  },
  "TweakMenuDelay": {
    "name": "Menus e janelas mais r\u00e1pidos",
    "description": "Reduz o atraso de abertura dos menus e o tempo de espera para fechar apps travados.",
    "category": "janelas",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Desktop",
        "Name": "MenuShowDelay",
        "Type": "String",
        "Value": "50",
        "OriginalValue": "400"
      },
      {
        "Path": "HKCU:\\Control Panel\\Desktop",
        "Name": "HungAppTimeout",
        "Type": "String",
        "Value": "2000",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Control Panel\\Desktop",
        "Name": "WaitToKillAppTimeout",
        "Type": "String",
        "Value": "2000",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakGamePriority": {
    "name": "Prioridade multim\u00eddia para jogos",
    "description": "Reserva menos CPU para tarefas de fundo e d\u00e1 prioridade alta de CPU e GPU para jogos.",
    "category": "jogos",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Multimedia\\SystemProfile",
        "Name": "SystemResponsiveness",
        "Type": "DWord",
        "Value": "10",
        "OriginalValue": "20"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Multimedia\\SystemProfile",
        "Name": "NetworkThrottlingIndex",
        "Type": "DWord",
        "Value": "4294967295",
        "OriginalValue": "10"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Multimedia\\SystemProfile\\Tasks\\Games",
        "Name": "GPU Priority",
        "Type": "DWord",
        "Value": "8",
        "OriginalValue": "8"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Multimedia\\SystemProfile\\Tasks\\Games",
        "Name": "Priority",
        "Type": "DWord",
        "Value": "6",
        "OriginalValue": "2"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Multimedia\\SystemProfile\\Tasks\\Games",
        "Name": "Scheduling Category",
        "Type": "String",
        "Value": "High",
        "OriginalValue": "Medium"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Multimedia\\SystemProfile\\Tasks\\Games",
        "Name": "SFIO Priority",
        "Type": "String",
        "Value": "High",
        "OriginalValue": "Normal"
      }
    ]
  },
  "TweakStartupDelay": {
    "name": "Remover atraso dos apps de inicializa\u00e7\u00e3o",
    "description": "Faz os programas de inicializa\u00e7\u00e3o abrirem logo ap\u00f3s o login, sem a espera padr\u00e3o do Windows.",
    "category": "jogos",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Serialize",
        "Name": "StartupDelayInMSec",
        "Type": "DWord",
        "Value": "0",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakMemStoreApps": {
    "name": "Bloquear apps da Store em segundo plano",
    "description": "Libera mem\u00f3ria fechando os apps da Microsoft Store que ficam rodando sem janela, para todos os usu\u00e1rios. Alarmes, e-mail e outros apps da Store podem parar de avisar quando est\u00e3o fechados.",
    "category": "memoria",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\AppPrivacy",
        "Name": "LetAppsRunInBackground",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakMemWidgets": {
    "name": "Desligar os Widgets (sem remover)",
    "description": "Impede o painel de Widgets de rodar, o que libera a mem\u00f3ria usada por ele. Nada \u00e9 desinstalado.",
    "category": "memoria",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Dsh",
        "Name": "AllowNewsAndInterests",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakMemRestartApps": {
    "name": "N\u00e3o reabrir apps depois de reiniciar",
    "description": "Impede o Windows de abrir de novo, no login, os apps que estavam abertos antes de reiniciar.",
    "category": "memoria",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon",
        "Name": "RestartApps",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakMemKernel": {
    "name": "Manter o n\u00facleo do Windows na mem\u00f3ria RAM",
    "description": "Evita que partes do n\u00facleo e dos drivers v\u00e3o para o arquivo de pagina\u00e7\u00e3o no disco. O ganho \u00e9 pequeno. S\u00f3 \u00e9 aplicado em PCs com 16 GB de RAM ou mais, porque com pouca mem\u00f3ria piora o desempenho. Vale depois de reiniciar.",
    "category": "memoria",
    "novo": "2026-12-26",
    "minRamGB": 16,
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Memory Management",
        "Name": "DisablePagingExecutive",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ]
  },
  "TweakDiskLastAccess": {
    "name": "N\u00e3o gravar a data do \u00faltimo acesso (HD e SSD)",
    "description": "O Windows deixa de gravar no disco a data em que cada arquivo foi aberto, o que reduz grava\u00e7\u00f5es. Vale depois de reiniciar.",
    "category": "discos",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem",
        "Name": "NtfsDisableLastAccessUpdate",
        "Value": "2147483649",
        "Type": "DWord",
        "OriginalValue": "2147483650"
      }
    ]
  },
  "TweakDisk8dot3": {
    "name": "N\u00e3o criar nomes curtos de arquivos (HD e SSD)",
    "description": "Deixa de criar o nome antigo no formato 8.3 (ARQUIV~1.TXT) fora do disco do sistema, o que acelera pastas com muitos arquivos. S\u00f3 vale para arquivos novos. Programas muito antigos podem precisar desses nomes. Vale depois de reiniciar.",
    "category": "discos",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem",
        "Name": "NtfsDisable8dot3NameCreation",
        "Value": "3",
        "Type": "DWord",
        "OriginalValue": "2"
      }
    ]
  },
  "TweakDiskNtfsMemory": {
    "name": "Mais mem\u00f3ria para o sistema de arquivos (HD e SSD)",
    "description": "Reserva mais mem\u00f3ria RAM para o NTFS. Ajuda quem abre e fecha muitos arquivos ao mesmo tempo. S\u00f3 \u00e9 aplicado em PCs com 8 GB de RAM ou mais. Vale depois de reiniciar.",
    "category": "discos",
    "novo": "2026-12-26",
    "minRamGB": 8,
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem",
        "Name": "NtfsMemoryUsage",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ]
  },
  "TweakDiskDefaults": {
    "name": "Garantir TRIM (SSD) e pr\u00e9-carregamento (HD)",
    "description": "Religa o TRIM, que mant\u00e9m o SSD r\u00e1pido, e o SysMain com o Prefetch, que aceleram a abertura de programas, principalmente no HD. J\u00e1 \u00e9 o padr\u00e3o do Windows: serve para corrigir PCs em que outro otimizador desligou isso. Desfazer mant\u00e9m tudo ligado.",
    "category": "discos",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem",
        "Name": "DisableDeleteNotification",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ],
    "service": [
      {
        "Name": "SysMain",
        "StartupType": "Automatic",
        "OriginalType": "Automatic"
      }
    ],
    "invokeScript": [
      "Set-WSRegistry -Name EnablePrefetcher -Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Memory Management\\PrefetchParameters' -Type DWord -Value 3\n# Ao iniciar, o SysMain pode trocar ou apagar o EnablePrefetcher: por isso ele nao entra na conferencia\nSet-WSService -Name SysMain -StartupType Automatic\nSet-WSServiceState -Name SysMain -State Running"
    ]
  },
  "TweakDiskPower": {
    "name": "Discos sempre prontos na tomada (HD e SSD)",
    "description": "Impede o HD de parar de girar e desliga a economia de energia da conex\u00e3o dos discos (SATA e PCI Express), evitando a travada ao acessar um disco parado. Vale para o plano de energia atual e s\u00f3 com o PC na tomada. Gasta um pouco mais de energia.",
    "category": "discos",
    "novo": "2026-12-26",
    "invokeScript": [
      "Set-WSDiskPower"
    ],
    "undoScript": [
      "Set-WSDiskPower -Undo"
    ]
  },
  "TweakDiskShortcutSearch": {
    "name": "N\u00e3o vasculhar o disco por atalhos quebrados",
    "description": "Quando o destino de um atalho n\u00e3o existe mais, o Windows avisa na hora em vez de procurar o arquivo no disco inteiro. Faz mais diferen\u00e7a no HD.",
    "category": "discos",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer",
        "Name": "NoResolveSearch",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakDiskFolderTip": {
    "name": "N\u00e3o calcular o tamanho da pasta ao passar o mouse",
    "description": "O Explorador deixa de ler o conte\u00fado da pasta s\u00f3 para mostrar o tamanho na dica. Faz mais diferen\u00e7a no HD.",
    "category": "discos",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "FolderContentsInfoTip",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakWindowAnimations": {
    "name": "Abrir janelas e menus sem anima\u00e7\u00e3o",
    "description": "Desliga s\u00f3 as anima\u00e7\u00f5es de janelas, menus, dicas e barra de tarefas, para tudo aparecer na hora. Mant\u00e9m sombras, miniaturas e transpar\u00eancia. Vale depois de sair da conta e entrar de novo.",
    "category": "janelas",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Desktop\\WindowMetrics",
        "Name": "MinAnimate",
        "Value": "0",
        "Type": "String",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "TaskbarAnimations",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ],
    "invokeScript": [
      "Set-WSUiAnimation -Enabled $false"
    ],
    "undoScript": [
      "Set-WSUiAnimation -Enabled $true"
    ]
  },
  "TweakMouseHover": {
    "name": "Dicas e submenus mais r\u00e1pidos ao passar o mouse",
    "description": "Reduz de 400 para 100 mil\u00e9simos de segundo a espera at\u00e9 o Windows reagir ao mouse parado sobre um item. Vale depois de sair da conta e entrar de novo.",
    "category": "janelas",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Mouse",
        "Name": "MouseHoverTime",
        "Value": "100",
        "Type": "String",
        "OriginalValue": "400"
      }
    ]
  },
  "TweakExplorerHome": {
    "name": "Explorador sem recentes e arquivos da nuvem",
    "description": "A p\u00e1gina In\u00edcio do Explorador deixa de carregar arquivos recentes, pastas frequentes e arquivos do Office.com, e abre mais r\u00e1pido. As pastas fixadas continuam l\u00e1.",
    "category": "janelas",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer",
        "Name": "ShowRecent",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer",
        "Name": "ShowFrequent",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer",
        "Name": "ShowCloudFilesInQuickAccess",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakExplorerPreload": {
    "name": "Pr\u00e9-carregar o Explorador de Arquivos",
    "description": "Deixa o Explorador pronto em segundo plano para a janela abrir mais r\u00e1pido, usando um pouco mais de mem\u00f3ria. S\u00f3 \u00e9 aplicado em PCs com 8 GB de RAM ou mais. Funciona nas vers\u00f5es recentes do Windows 11 (25H2 em diante); nas outras n\u00e3o muda nada.",
    "category": "janelas",
    "novo": "2026-12-26",
    "minRamGB": 8,
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "ShouldPrelaunchFileExplorer",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakStartLocalSearch": {
    "name": "Pesquisa do menu Iniciar s\u00f3 no PC",
    "description": "O menu Iniciar deixa de buscar sugest\u00f5es na internet, e os resultados do PC aparecem mais r\u00e1pido. Tem prioridade sobre a op\u00e7\u00e3o Pesquisa Bing da tela Personalizar.",
    "category": "janelas",
    "novo": "2026-12-26",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Policies\\Microsoft\\Windows\\Explorer",
        "Name": "DisableSearchBoxSuggestions",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakLogiBlock": {
    "name": "Bloquear assistente de download da Logitech",
    "description": "Bloqueia o Logi Download Assistant que o Windows Update reinstala junto com drivers Logitech.",
    "category": "avancado",
    "invokeScript": [
      "Stop-Process -Name \"logi_download_assistant\" -Force -ErrorAction SilentlyContinue\n\n$ProgramFiles64 = if ($Env:ProgramW6432) { $Env:ProgramW6432 } else { $Env:ProgramFiles }\n$LogiPath = \"$ProgramFiles64\\LogiDownloadAssistant\"\n\nif (Test-Path $LogiPath) {\n  Remove-Item $LogiPath\\* -Recurse -Force\n} else {\n  New-Item -Path $LogiPath -ItemType Directory\n}\n\nicacls $LogiPath /deny \"*S-1-1-0:(W)\"\nif ($LASTEXITCODE -ne 0) { throw \"icacls failed to deny write access on $LogiPath (exit code $LASTEXITCODE)\" }"
    ],
    "undoScript": [
      "$ProgramFiles64 = if ($Env:ProgramW6432) { $Env:ProgramW6432 } else { $Env:ProgramFiles }\n$LogiPath = \"$ProgramFiles64\\LogiDownloadAssistant\"\n\nif (Test-Path $LogiPath) {\n  icacls $LogiPath /remove:d \"*S-1-1-0\"\n  if ($LASTEXITCODE -ne 0) { throw \"icacls failed to remove the write-deny rule on $LogiPath (exit code $LASTEXITCODE)\" }\n}"
    ]
  },
  "TweakRazerBlock": {
    "name": "Bloquear instala\u00e7\u00e3o autom\u00e1tica da Razer",
    "description": "Bloqueia a instala\u00e7\u00e3o autom\u00e1tica de software da Razer. O hardware funciona normalmente sem ele.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\DriverSearching",
        "Name": "SearchOrderConfig",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Device Installer",
        "Name": "DisableCoInstallers",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ],
    "invokeScript": [
      "$RazerPath = \"$Env:SystemRoot\\Installer\\Razer\"\n\nif (Test-Path $RazerPath) {\n  Remove-Item $RazerPath\\* -Recurse -Force\n} else {\n  New-Item -Path $RazerPath -ItemType Directory\n}\n\nicacls $RazerPath /deny \"*S-1-1-0:(W)\""
    ],
    "undoScript": [
      "icacls \"$Env:SystemRoot\\Installer\\Razer\" /remove:d *S-1-1-0"
    ]
  },
  "TweakBlockAdobeNet": {
    "name": "Bloquear servidores da Adobe",
    "description": "Bloqueia, via arquivo hosts, conex\u00f5es com servidores de ativa\u00e7\u00e3o e telemetria da Adobe. Cr\u00e9dito: Ruddernation-Designs.",
    "category": "avancado",
    "invokeScript": [
      "$hostsUrl = Invoke-RestMethod -Uri https://github.com/Ruddernation-Designs/Adobe-URL-Block-List/raw/refs/heads/master/hosts -TimeoutSec 30\nAdd-Content -Path \"$Env:SystemRoot\\System32\\drivers\\etc\\hosts\" -Value $hostsUrl\n\nipconfig /flushdns\nWrite-Host 'Added Adobe url block list from host file'"
    ],
    "undoScript": [
      "Set-Content \"$Env:SystemRoot\\System32\\drivers\\etc\\hosts\" (\n    (Get-Content \"$Env:SystemRoot\\System32\\drivers\\etc\\hosts\") -join \"`n\" -replace '(?s)#New Ver.*', ''\n)\n\nipconfig /flushdns\nWrite-Host 'Removed Adobe url block list from host file'"
    ]
  },
  "TweakDisableBitLocker": {
    "name": "Desativar BitLocker",
    "description": "Desativa a criptografia BitLocker da unidade do sistema. Guarde sua chave de recupera\u00e7\u00e3o antes.",
    "category": "avancado",
    "invokeScript": [
      "$bitLockerVolume = Get-BitLockerVolume -MountPoint $Env:SystemDrive -ErrorAction Stop\n\nif ($bitLockerVolume.VolumeStatus -eq 'FullyDecrypted') {\n    Write-Host \"BitLocker is already disabled on $($Env:SystemDrive).\"\n} else {\n    Disable-BitLocker -MountPoint $Env:SystemDrive -ErrorAction Stop\n}"
    ],
    "undoScript": [
      "Enable-BitLocker -MountPoint $Env:SystemDrive"
    ]
  },
  "TweakDisableIPv6": {
    "name": "Desativar IPv6",
    "description": "Desativa o IPv6 em todas as placas de rede.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\Tcpip6\\Parameters",
        "Name": "DisabledComponents",
        "Value": "255",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ],
    "invokeScript": [
      "Disable-NetAdapterBinding -Name * -ComponentID ms_tcpip6"
    ],
    "undoScript": [
      "Enable-NetAdapterBinding -Name * -ComponentID ms_tcpip6"
    ]
  },
  "TweakStorage": {
    "name": "Desativar Sensor de Armazenamento",
    "description": "Impede que o Windows apague arquivos tempor\u00e1rios e da lixeira automaticamente.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\StorageSense\\Parameters\\StoragePolicy",
        "Name": "01",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakTeredo": {
    "name": "Desativar Teredo",
    "description": "Desativa o t\u00fanel Teredo (IPv6), que pode aumentar a lat\u00eancia. Alguns jogos podem precisar dele.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\Tcpip6\\Parameters",
        "Name": "DisabledComponents",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ],
    "invokeScript": [
      "netsh interface teredo set state disabled"
    ],
    "undoScript": [
      "netsh interface teredo set state default"
    ]
  },
  "TweakDisableBGapps": {
    "name": "Desativar apps em segundo plano",
    "description": "Impede que apps da Microsoft Store rodem em segundo plano.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\BackgroundAccessApplications",
        "Name": "GlobalUserDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ]
  },
  "TweakReservedStorage": {
    "name": "Desativar armazenamento reservado",
    "description": "Libera de 7 a 10 GB reservados para atualiza\u00e7\u00f5es. Recomendado s\u00f3 para discos pequenos; reative antes de grandes atualiza\u00e7\u00f5es.",
    "category": "avancado",
    "invokeScript": [
      "DISM /Online /Set-ReservedStorageState /State:Disabled"
    ],
    "undoScript": [
      "DISM /Online /Set-ReservedStorageState /State:Enabled"
    ]
  },
  "TweakDisableWarningForUnsignedRdp": {
    "name": "Desativar aviso de arquivos RDP n\u00e3o assinados",
    "description": "Remove os avisos exibidos ao abrir arquivos de \u00c1rea de Trabalho Remota (.rdp) n\u00e3o assinados.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows NT\\Terminal Services\\Client",
        "Name": "RedirectionWarningDialogVersion",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\SOFTWARE\\Microsoft\\Terminal Server Client",
        "Name": "RdpLaunchConsentAccepted",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakSvcHostSplitting": {
    "name": "Desativar divis\u00e3o do svchost.exe",
    "description": "Agrupa os servi\u00e7os em menos processos svchost.exe, reduzindo o uso de mem\u00f3ria. Indicado para PCs com 12 GB de RAM ou menos. Pode interferir nos servi\u00e7os do Xbox. Reinicie ap\u00f3s aplicar.",
    "category": "avancado",
    "invokeScript": [
      "# A threshold above the physical memory disables svchost service splitting\n$Memory = (Get-CimInstance Win32_PhysicalMemory | Measure-Object Capacity -Sum).Sum / 1KB\nSet-ItemProperty -Path \"HKLM:\\SYSTEM\\CurrentControlSet\\Control\" -Name SvcHostSplitThresholdInKB -Value $Memory -Type DWord"
    ],
    "undoScript": [
      "# Windows client default (0x380000): splitting back on\nSet-ItemProperty -Path \"HKLM:\\SYSTEM\\CurrentControlSet\\Control\" -Name SvcHostSplitThresholdInKB -Value 3670016 -Type DWord -Force"
    ]
  },
  "TweakWindowsAI": {
    "name": "Desativar e remover IA do Windows",
    "description": "Remove e desativa Copilot, Recall e demais recursos e pacotes de IA do Windows.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer",
        "Name": "SettingsPageVisibility",
        "Value": "hide:aicomponents",
        "Type": "String",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\WindowsNotepad",
        "Name": "DisableAIFeatures",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ],
    "invokeScript": [
      "$Appx = (Get-AppxPackage MicrosoftWindows.Client.CoreAI).PackageFullName\n$Sid = (Get-LocalUser $Env:UserName).Sid.Value\n\nNew-Item \"HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Appx\\AppxAllUserStore\\EndOfLife\\$Sid\\$Appx\" -Force\n\nRemove-WSAppx -Name Copilot\nif (Test-WSWinget) {\n    [void](Invoke-WSPackageTool -FilePath winget.exe -Arguments 'uninstall', '--name', 'Copilot', '--exact', '--silent', '--force', '--accept-source-agreements', '--disable-interactivity')\n}\nRemove-WSAppx -Name Microsoft.MicrosoftOfficeHub\n\nif ($Appx) {\n    Remove-WSAppx -Name MicrosoftWindows.Client.CoreAI\n}\n\n# WSAIFabricSvc only exists on some Windows 11 builds; without the guard a\n# missing service aborts the rest of this script block and Recall stays enabled\nif (Get-Service -Name WSAIFabricSvc -ErrorAction SilentlyContinue) {\n    Set-Service -Name WSAIFabricSvc -StartupType Disabled\n}\n# Store/MSIX PowerShell 7 can hang or fail COM activation in DISM.\n$RecallCommand = {\n    Disable-WindowsOptionalFeature -FeatureName Recall -Online -NoRestart -ErrorAction Stop | Out-Null\n}\n$RecallOutput = powershell.exe -NoProfile -NonInteractive -Command $RecallCommand 2>&1\nif ($LASTEXITCODE -ne 0) {\n    throw \"Failed to disable Recall (exit code $LASTEXITCODE): $(($RecallOutput | Out-String).Trim())\"\n}\n$RecallOutput | ForEach-Object { Write-Host $_ }\n\nWrite-Host \"Windows AI Disabled\""
    ]
  },
  "TweakHiber": {
    "name": "Desativar hiberna\u00e7\u00e3o",
    "description": "Desliga a hiberna\u00e7\u00e3o e libera v\u00e1rios GB do arquivo hiberfil.sys. Recomendado para desktops; em notebooks avalie antes.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\System\\CurrentControlSet\\Control\\Session Manager\\Power",
        "Name": "HibernateEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FlyoutMenuSettings",
        "Name": "ShowHibernateOption",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ],
    "invokeScript": [
      "powercfg.exe /hibernate off"
    ],
    "undoScript": [
      "powercfg.exe /hibernate on"
    ]
  },
  "TweakDisableSearchIndexing": {
    "name": "Desativar indexa\u00e7\u00e3o da pesquisa",
    "description": "Para o servi\u00e7o Windows Search e reduz o uso de disco, \u00fatil em HDs mec\u00e2nicos. A pesquisa de arquivos fica bem mais lenta.",
    "category": "avancado",
    "service": [
      {
        "Name": "WSearch",
        "StartupType": "Disabled",
        "OriginalType": "Automatic"
      }
    ],
    "invokeScript": [
      "$search = Get-Service -Name WSearch -ErrorAction SilentlyContinue\n      if ($search -and $search.StartType -eq 'Disabled' -and $search.Status -ne 'Stopped') {\n        Set-WSServiceState -Name WSearch -State Stopped\n      }"
    ],
    "undoScript": [
      "$search = Get-Service -Name WSearch -ErrorAction SilentlyContinue\n      if ($search -and $search.StartType -eq 'Automatic' -and $search.Status -ne 'Running') {\n        Set-WSServiceState -Name WSearch -State Running\n      }"
    ]
  },
  "TweakDisableNotifications": {
    "name": "Desativar notifica\u00e7\u00f5es e calend\u00e1rio",
    "description": "Desativa todas as notifica\u00e7\u00f5es da bandeja do sistema, incluindo o calend\u00e1rio.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Policies\\Microsoft\\Windows\\Explorer",
        "Name": "DisableNotificationCenter",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\PushNotifications",
        "Name": "ToastEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ]
  },
  "TweakDisplay": {
    "name": "Efeitos visuais para melhor desempenho",
    "description": "Desliga anima\u00e7\u00f5es e efeitos visuais para deixar o sistema mais leve, mantendo fontes suavizadas.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKCU:\\Control Panel\\Desktop",
        "Name": "DragFullWindows",
        "Value": "0",
        "Type": "String",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Control Panel\\Desktop",
        "Name": "MenuShowDelay",
        "Value": "50",
        "Type": "String",
        "OriginalValue": "400"
      },
      {
        "Path": "HKCU:\\Control Panel\\Desktop\\WindowMetrics",
        "Name": "MinAnimate",
        "Value": "0",
        "Type": "String",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Control Panel\\Keyboard",
        "Name": "KeyboardDelay",
        "Value": "0",
        "Type": "String",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "ListviewAlphaSelect",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "ListviewShadow",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "TaskbarAnimations",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\VisualEffects",
        "Name": "VisualFXSetting",
        "Value": "3",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\DWM",
        "Name": "EnableAeroPeek",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "TaskbarMn",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "1"
      }
    ],
    "invokeScript": [
      "Set-ItemProperty -Path \"HKCU:\\Control Panel\\Desktop\" -Name \"UserPreferencesMask\" -Type Binary -Value ([byte[]](144,18,3,128,16,0,0,0))"
    ],
    "undoScript": [
      "Remove-ItemProperty -Path \"HKCU:\\Control Panel\\Desktop\" -Name \"UserPreferencesMask\""
    ]
  },
  "TweakEdgeDebloat": {
    "name": "Limpar o Microsoft Edge",
    "description": "Desativa telemetria, pop-ups, compras e outras distra\u00e7\u00f5es do Edge.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\EdgeUpdate",
        "Name": "CreateDesktopShortcutDefault",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "PersonalizationReportingEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge\\ExtensionInstallBlocklist",
        "Name": "1",
        "Value": "ofefcgjbeghpigppfmkologfjadafddi",
        "Type": "String",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "ShowRecommendationsEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "HideFirstRunExperience",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "UserFeedbackAllowed",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "ConfigureDoNotTrack",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "AlternateErrorPagesEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "EdgeCollectionsEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "EdgeShoppingAssistantEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "MicrosoftEdgeInsiderPromotionEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "ShowMicrosoftRewards",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "WebWidgetAllowed",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "DiagnosticData",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "EdgeAssetDeliveryServiceEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "WalletDonationEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "DefaultBrowserSettingsCampaignEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakBrowserMemory": {
    "name": "Chrome e Edge: economizar mem\u00f3ria",
    "description": "Liga a Economia de mem\u00f3ria do Chrome no modo m\u00e1ximo e as guias em suspens\u00e3o do Edge (5 minutos), e impede que os dois continuem rodando em segundo plano depois de fechados. Aplicado por pol\u00edtica: aparece 'Gerenciado pela organiza\u00e7\u00e3o' nas configura\u00e7\u00f5es do navegador. Reabra o navegador para valer.",
    "category": "essencial",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "HighEfficiencyModeEnabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "MemorySaverModeSavings",
        "Value": "2",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Google\\Chrome",
        "Name": "BackgroundModeEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "SleepingTabsEnabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "SleepingTabsTimeout",
        "Value": "300",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "BackgroundModeEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Edge",
        "Name": "StartupBoostEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakBraveDebloat": {
    "name": "Limpar o navegador Brave",
    "description": "Desativa Brave Rewards, Leo IA, carteira cripto e VPN do Brave.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveRewardsDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveWalletDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveVPNDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveAIChatEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveStatsPingEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveNewsDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveTalkDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "TorDisabled",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "BraveP3AEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "UrlKeyedAnonymizedDataCollectionEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "SafeBrowsingExtendedReportingEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKLM:\\SOFTWARE\\Policies\\BraveSoftware\\Brave",
        "Name": "MetricsReportingEnabled",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakRevertStartMenu": {
    "name": "Menu Iniciar no layout anterior",
    "description": "Restaura o layout antigo do Menu Iniciar (anterior ao novo layout do 25H2). N\u00e3o funciona em vers\u00f5es mais novas do Windows.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\ControlSet001\\Control\\FeatureManagement\\Overrides\\8\\3036241548",
        "Name": "EnabledState",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakRightClickMenu": {
    "name": "Menu de contexto cl\u00e1ssico",
    "description": "Restaura o menu do bot\u00e3o direito completo (estilo Windows 10) no Explorador de Arquivos.",
    "category": "avancado",
    "invokeScript": [
      "Set-WSClassicContextMenu"
    ],
    "undoScript": [
      "Set-WSClassicContextMenu -Undo"
    ]
  },
  "TweakIPv46": {
    "name": "Preferir IPv4 ao IPv6",
    "description": "D\u00e1 prefer\u00eancia ao IPv4, o que pode reduzir lat\u00eancia em redes onde o IPv6 n\u00e3o est\u00e1 configurado.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\Tcpip6\\Parameters",
        "Name": "DisabledComponents",
        "Value": "32",
        "Type": "DWord",
        "OriginalValue": "0"
      }
    ]
  },
  "TweakUTC": {
    "name": "Rel\u00f3gio em UTC (dual boot)",
    "description": "Faz o Windows tratar o rel\u00f3gio da BIOS como UTC. Essencial para quem usa Windows e Linux no mesmo PC.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\TimeZoneInformation",
        "Name": "RealTimeIsUniversal",
        "Value": "1",
        "Type": "QWord",
        "OriginalValue": "0"
      }
    ]
  },
  "TweakRemoveHomeAndGallery": {
    "name": "Remover In\u00edcio e Galeria do Explorador",
    "description": "Remove as se\u00e7\u00f5es In\u00edcio e Galeria do Explorador de Arquivos e abre em Este Computador.",
    "category": "avancado",
    "registry": [
      {
        "Path": "HKCU:\\Software\\Classes\\CLSID\\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}",
        "Name": "System.IsPinnedToNameSpaceTree",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Classes\\CLSID\\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}",
        "Name": "System.IsPinnedToNameSpaceTree",
        "Value": "0",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      },
      {
        "Path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced",
        "Name": "LaunchTo",
        "Value": "1",
        "Type": "DWord",
        "OriginalValue": "<RemoveEntry>"
      }
    ]
  },
  "TweakRemoveEdge": {
    "name": "Remover o Microsoft Edge",
    "description": "Desinstala o Edge usando o desinstalador oficial. Alguns recursos do Windows que dependem do Edge podem deixar de funcionar.",
    "category": "avancado",
    "invokeScript": [
      "$EdgeAppDir = \"$Env:ProgramFiles (x86)\\Microsoft\\Edge\\Application\"\n$Path = $null\nif (Test-Path -LiteralPath $EdgeAppDir -ErrorAction Stop) {\n    $InstallerPattern = Join-Path $EdgeAppDir \"*\\Installer\\setup.exe\"\n    if (Test-Path -Path $InstallerPattern -ErrorAction Stop) {\n        $Path = Resolve-Path -Path $InstallerPattern -ErrorAction Stop | Select-Object -Last 1\n    }\n}\n\nif ($Path) {\n    New-Item -Path \"$Env:SystemRoot\\SystemApps\\Microsoft.MicrosoftEdge_8wekyb3d8bbwe\\MicrosoftEdge.exe\" -Force\n    [void](Invoke-WSProcess -FilePath $Path -Arguments '--uninstall', '--system-level', '--force-uninstall', '--delete-profile' -IdleSeconds 300 -Label 'Microsoft Edge')\n    Write-Host \"Microsoft Edge was removed\"\n} else {\n    Write-Host \"Microsoft Edge is not installed\"\n}"
    ],
    "undoScript": [
      "Write-Host \"Installing Microsoft Edge...\"\nif (Install-WSWinget) { [void](Invoke-WSWingetPackage -Action install -Id Microsoft.Edge) }"
    ]
  },
  "TweakRemoveOneDrive": {
    "name": "Remover o OneDrive",
    "description": "Desinstala o OneDrive protegendo seus arquivos locais durante o processo.",
    "category": "avancado",
    "invokeScript": [
      "$OneDriveSetupPath = $null\n$OneDriveStagingDir = $null\nif (-not [string]::IsNullOrWhiteSpace($Env:SystemRoot)) {\n    $OneDriveSetupPath = @(\n        (Join-Path $Env:SystemRoot \"System32\\OneDriveSetup.exe\"),\n        (Join-Path $Env:SystemRoot \"SysWOW64\\OneDriveSetup.exe\")\n    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1\n}\n\ntry {\n    if (-not $OneDriveSetupPath -and -not [string]::IsNullOrWhiteSpace($Env:SystemRoot) -and -not [string]::IsNullOrWhiteSpace($Env:LocalAppData)) {\n        $PerUserOneDriveRoot = Join-Path $Env:LocalAppData \"Microsoft\\OneDrive\"\n        if (Test-Path -LiteralPath $PerUserOneDriveRoot -PathType Container) {\n            $PerUserCandidates = @(Get-ChildItem -LiteralPath $PerUserOneDriveRoot -Directory -ErrorAction SilentlyContinue |\n                Where-Object { $v = $null; [version]::TryParse($_.Name, [ref]$v) } |\n                Sort-Object { [version]$_.Name } -Descending |\n                ForEach-Object { Join-Path $_.FullName \"OneDriveSetup.exe\" } |\n                Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })\n\n            if ($PerUserCandidates.Count -gt 0) {\n                $OneDriveStagingDir = Join-Path $Env:SystemRoot (\"Temp\\WINSPEED_OneDriveSetup_\" + [guid]::NewGuid().ToString('N'))\n                [System.IO.Directory]::CreateDirectory($OneDriveStagingDir) | Out-Null\n                $StagingAcl = [System.Security.AccessControl.DirectorySecurity]::new()\n                $StagingAcl.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)', [System.Security.AccessControl.AccessControlSections]::Access)\n                Set-Acl -LiteralPath $OneDriveStagingDir -AclObject $StagingAcl -ErrorAction Stop\n\n                $StagedSetupPath = Join-Path $OneDriveStagingDir \"OneDriveSetup.exe\"\n                foreach ($Candidate in $PerUserCandidates) {\n                    try {\n                        Copy-Item -LiteralPath $Candidate -Destination $StagedSetupPath -Force -ErrorAction Stop\n                        $sig = Get-AuthenticodeSignature -LiteralPath $StagedSetupPath -ErrorAction SilentlyContinue\n                        if ($sig -and $sig.Status -eq 'Valid' -and $sig.SignerCertificate -and $sig.SignerCertificate.Subject -match '(^|,\\s*)CN=Microsoft Corporation(,|$)') {\n                            $OneDriveSetupPath = $StagedSetupPath\n                            break\n                        }\n                    } catch {\n                        Write-Warning \"Skipping OneDrive uninstaller candidate '$Candidate': $($_.Exception.Message)\"\n                    }\n                    if (Test-Path -LiteralPath $StagedSetupPath -PathType Leaf) {\n                        try {\n                            [System.IO.File]::SetAttributes($StagedSetupPath, [System.IO.FileAttributes]::Normal)\n                            [System.IO.File]::Delete($StagedSetupPath)\n                        } catch { }\n                    }\n                }\n            }\n        }\n    }\n\n    if ($OneDriveSetupPath) {\n        $OneDrivePath = $Env:OneDrive\n        $OneDriveFolderExists = -not [string]::IsNullOrWhiteSpace($OneDrivePath) -and (Test-Path -LiteralPath $OneDrivePath -PathType Container -ErrorAction Stop)\n\n        if ($OneDriveFolderExists) {\n            $OneDriveAcl = Get-Acl -LiteralPath $OneDrivePath -ErrorAction Stop\n        } else {\n            Write-Host \"OneDrive folder is already absent; skipping folder permissions and cleanup.\"\n        }\n\n        try {\n            if ($OneDriveFolderExists) {\n                # Protect user files while the uninstaller runs.\n                icacls $OneDrivePath /deny \"*S-1-5-32-544:(D,DC)\"\n                if ($LASTEXITCODE -ne 0) { throw \"Unable to protect the OneDrive folder (icacls exit code $LASTEXITCODE).\" }\n            }\n\n            Write-Host \"Uninstalling OneDrive...\"\n            [void](Invoke-WSProcess -FilePath $OneDriveSetupPath -Arguments '/uninstall' -IdleSeconds 300 -Label 'OneDrive')\n\n            # Some of OneDrive files use explorer, and OneDrive uses FileCoAuth\n            Write-Host \"Removing leftover OneDrive Files...\"\n\n            Get-Process -ErrorAction Stop | Where-Object ProcessName -eq 'FileCoAuth' -ErrorAction Stop | Stop-Process -Force -ErrorAction Stop\n            Get-Process -ErrorAction Stop | Where-Object ProcessName -eq 'Explorer' -ErrorAction Stop | Stop-Process -Force -ErrorAction Stop\n\n            $OneDriveLeftovers = @(\"$Env:LocalAppData\\Microsoft\\OneDrive\", \"$Env:ProgramData\\Microsoft OneDrive\")\n            foreach ($LeftoverPath in $OneDriveLeftovers) {\n                if (Test-Path -LiteralPath $LeftoverPath -ErrorAction Stop) {\n                    Remove-Item -LiteralPath $LeftoverPath -Recurse -Force -ErrorAction Stop\n                }\n            }\n        } finally {\n            if ($OneDriveFolderExists) {\n                # Restore access even when uninstall or leftover cleanup fails.\n                Set-Acl -LiteralPath $OneDrivePath -AclObject $OneDriveAcl -ErrorAction Stop\n            }\n        }\n\n        if ($OneDriveFolderExists -and -not (Get-ChildItem -LiteralPath $OneDrivePath -Force -ErrorAction Stop)) {\n            # Refuse to delete if files appeared after the emptiness check.\n            [System.IO.Directory]::Delete($OneDrivePath, $false)\n            [Environment]::SetEnvironmentVariable('OneDrive', $null, 'User')\n        }\n    } else {\n        Write-Host \"OneDriveSetup.exe not found; skipping uninstaller and leftover cleanup.\"\n    }\n} finally {\n    if ($OneDriveStagingDir -and (Test-Path -LiteralPath $OneDriveStagingDir -PathType Container)) {\n        try {\n            foreach ($StagedEntry in [System.IO.Directory]::EnumerateFiles($OneDriveStagingDir, '*', [System.IO.SearchOption]::AllDirectories)) {\n                [System.IO.File]::SetAttributes($StagedEntry, [System.IO.FileAttributes]::Normal)\n            }\n            [System.IO.Directory]::Delete($OneDriveStagingDir, $true)\n        } catch {\n            Write-Warning \"Unable to remove temporary OneDrive staging directory '$OneDriveStagingDir': $($_.Exception.Message)\"\n        }\n    }\n}\n\n# OneSyncSvc is a per-user template; Get-Service only exposes user instances.\n# Skip the operation if this Windows installation has no template.\nif (Test-Path -LiteralPath 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\OneSyncSvc') {\n    Set-Service -Name OneSyncSvc -StartupType Disabled\n}"
    ],
    "undoScript": [
      "Write-Host \"Installing OneDrive\"\nif (Install-WSWinget) { [void](Invoke-WSWingetPackage -Action install -Id Microsoft.OneDrive) }\n\n# Enable OneSyncSvc when the per-user service template exists\nif (Test-Path -LiteralPath 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\OneSyncSvc') {\n    Set-Service -Name OneSyncSvc -StartupType Automatic\n}"
    ]
  }
}
'@ | ConvertFrom-Json

$inputXML = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="MainWindow"
        Title="WINSPEED"
        Width="1280" Height="820" MinWidth="1040" MinHeight="660"
        WindowStartupLocation="CenterScreen"
        Background="{DynamicResource BgBrush}"
        Foreground="{DynamicResource TextBrush}"
        FontFamily="Segoe UI Variable Text, Segoe UI"
        FontSize="13"
        UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display"
        WindowStyle="SingleBorderWindow" ResizeMode="CanResize">

    <!-- SingleBorderWindow, e n&#xE3;o None: com None a janela maximizada cobre a barra de tarefas. O WindowChrome esconde a moldura. -->
    <WindowChrome.WindowChrome>
        <WindowChrome CaptionHeight="56" ResizeBorderThickness="6" CornerRadius="0" GlassFrameThickness="0" UseAeroCaptionButtons="False"/>
    </WindowChrome.WindowChrome>

    <Window.Resources>
        <!-- ===== Paleta (substitu&#xED;da em tempo real pela troca de tema) ===== -->
        <SolidColorBrush x:Key="BgBrush" Color="#0E1016"/>
        <SolidColorBrush x:Key="SidebarBrush" Color="#13161F"/>
        <SolidColorBrush x:Key="CardBrush" Color="#191D28"/>
        <SolidColorBrush x:Key="CardHoverBrush" Color="#212634"/>
        <SolidColorBrush x:Key="InputBrush" Color="#11141C"/>
        <SolidColorBrush x:Key="BorderBrush" Color="#272D3B"/>
        <SolidColorBrush x:Key="TextBrush" Color="#ECEEF4"/>
        <SolidColorBrush x:Key="SubTextBrush" Color="#9099AD"/>
        <SolidColorBrush x:Key="AccentBrush" Color="#3B82F6"/>
        <SolidColorBrush x:Key="AccentHoverBrush" Color="#5B97F8"/>
        <SolidColorBrush x:Key="AccentSoftBrush" Color="#1A3B82F6"/>
        <SolidColorBrush x:Key="AccentTextBrush" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="SuccessBrush" Color="#22C55E"/>
        <SolidColorBrush x:Key="WarningBrush" Color="#F59E0B"/>
        <SolidColorBrush x:Key="DangerBrush" Color="#EF4444"/>
        <SolidColorBrush x:Key="SelectedBrush" Color="#202638"/>
        <LinearGradientBrush x:Key="LogoBrush" StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#3B82F6" Offset="0"/>
            <GradientStop Color="#8B5CF6" Offset="1"/>
        </LinearGradientBrush>
        <FontFamily x:Key="IconFont">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>

        <!-- ===== Texto ===== -->
        <Style x:Key="SubText" TargetType="TextBlock">
            <Setter Property="Foreground" Value="{DynamicResource SubTextBrush}"/>
            <Setter Property="TextWrapping" Value="Wrap"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>
        <Style x:Key="SectionTitle" TargetType="TextBlock">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="FontSize" Value="16"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Margin" Value="0,18,0,10"/>
        </Style>
        <Style x:Key="Icon" TargetType="TextBlock">
            <Setter Property="FontFamily" Value="{StaticResource IconFont}"/>
            <Setter Property="VerticalAlignment" Value="Center"/>
            <Setter Property="HorizontalAlignment" Value="Center"/>
        </Style>

        <!-- ===== Cart&#xE3;o ===== -->
        <Style x:Key="Card" TargetType="Border">
            <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="12"/>
            <Setter Property="Padding" Value="18"/>
        </Style>

        <!-- ===== ToolTip ===== -->
        <Style TargetType="ToolTip">
            <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="MaxWidth" Value="380"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ToolTip">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8" Padding="10,7">
                            <ContentPresenter>
                                <ContentPresenter.Resources>
                                    <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style>
                                </ContentPresenter.Resources>
                            </ContentPresenter>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== Bot&#xF5;es ===== -->
        <Style x:Key="BaseButton" TargetType="Button">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="16,9"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.85"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="SecondaryButton" TargetType="Button" BasedOn="{StaticResource BaseButton}"/>
        <Style x:Key="PrimaryButton" TargetType="Button" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Background" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="Foreground" Value="{DynamicResource AccentTextBrush}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource AccentHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.85"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="DangerButton" TargetType="Button" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Foreground" Value="{DynamicResource DangerBrush}"/>
        </Style>
        <Style x:Key="GhostButton" TargetType="Button">
            <Setter Property="Foreground" Value="{DynamicResource SubTextBrush}"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Width" Value="46"/>
            <Setter Property="Height" Value="34"/>
            <Setter Property="WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardHoverBrush}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="CloseButton" TargetType="Button" BasedOn="{StaticResource GhostButton}">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="Transparent" CornerRadius="6">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#E81123"/>
                                <Setter Property="Foreground" Value="White"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="LinkButton" TargetType="Button">
            <Setter Property="Foreground" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <ContentPresenter x:Name="Cp"/>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Cp" Property="Opacity" Value="0.75"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== Navega&#xE7;&#xE3;o lateral ===== -->
        <Style x:Key="NavButton" TargetType="RadioButton">
            <Setter Property="Foreground" Value="{DynamicResource SubTextBrush}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Margin" Value="0,1"/>
            <Setter Property="GroupName" Value="Nav"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="RadioButton">
                        <Border x:Name="Bd" Background="Transparent" CornerRadius="8" Height="40">
                            <Grid>
                                <Border x:Name="Indicator" Width="3" Height="18" CornerRadius="2" HorizontalAlignment="Left"
                                        Background="{DynamicResource AccentBrush}" Visibility="Collapsed"/>
                                <StackPanel Orientation="Horizontal" Margin="14,0,0,0" VerticalAlignment="Center">
                                    <TextBlock x:Name="Ico" Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}" FontFamily="{StaticResource IconFont}" FontSize="16"
                                               Width="20" VerticalAlignment="Center"/>
                                    <ContentPresenter Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Grid>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardBrush}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource SelectedBrush}"/>
                                <Setter TargetName="Indicator" Property="Visibility" Value="Visible"/>
                                <Setter TargetName="Ico" Property="Foreground" Value="{DynamicResource AccentBrush}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
                                <Setter Property="FontWeight" Value="SemiBold"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="NavHeader" TargetType="TextBlock">
            <Setter Property="Foreground" Value="{DynamicResource SubTextBrush}"/>
            <Setter Property="FontSize" Value="10.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Margin" Value="14,16,0,6"/>
            <Setter Property="Opacity" Value="0.8"/>
        </Style>

        <!-- ===== Chips (filtros) ===== -->
        <Style x:Key="Chip" TargetType="ToggleButton">
            <Setter Property="Foreground" Value="{DynamicResource SubTextBrush}"/>
            <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Margin" Value="0,0,8,8"/>
            <Setter Property="Padding" Value="14,6"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ToggleButton">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1"
                                CornerRadius="16" Padding="{TemplateBinding Padding}">
                            <ContentPresenter VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource AccentBrush}"/>
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                                <Setter Property="Foreground" Value="{DynamicResource AccentTextBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== CheckBox ===== -->
        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="VerticalContentAlignment" Value="Top"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Grid Background="Transparent">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Border x:Name="Box" Width="20" Height="20" CornerRadius="5" BorderThickness="1.5"
                                    BorderBrush="{DynamicResource SubTextBrush}" Background="Transparent" VerticalAlignment="Top" Margin="0,1,0,0">
                                <TextBlock x:Name="Mark" Text="&#xE73E;" FontFamily="{StaticResource IconFont}" FontSize="12"
                                           Foreground="{DynamicResource AccentTextBrush}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
                            </Border>
                            <ContentPresenter Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Box" Property="Background" Value="{DynamicResource AccentBrush}"/>
                                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                                <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== Interruptor (toggle switch) ===== -->
        <Style x:Key="ToggleSwitch" TargetType="CheckBox">
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Border x:Name="Track" Width="44" Height="22" CornerRadius="11" BorderThickness="1.5"
                                BorderBrush="{DynamicResource SubTextBrush}" Background="Transparent">
                            <Ellipse x:Name="Thumb" Width="12" Height="12" Fill="{DynamicResource SubTextBrush}"
                                     HorizontalAlignment="Left" Margin="4,0,0,0"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Track" Property="Background" Value="{DynamicResource AccentBrush}"/>
                                <Setter TargetName="Track" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                                <Setter TargetName="Thumb" Property="Fill" Value="White"/>
                                <Setter TargetName="Thumb" Property="Width" Value="14"/>
                                <Setter TargetName="Thumb" Property="Height" Value="14"/>
                                <Setter TargetName="Thumb" Property="HorizontalAlignment" Value="Right"/>
                                <Setter TargetName="Thumb" Property="Margin" Value="0,0,3,0"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Track" Property="Opacity" Value="0.85"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Track" Property="Opacity" Value="0.4"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== Caixa de texto ===== -->
        <Style TargetType="TextBox">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="Background" Value="{DynamicResource InputBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="CaretBrush" Value="{DynamicResource TextBrush}"/>
            <Setter Property="SelectionBrush" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="Padding" Value="10,7"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="PasswordBox">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="Background" Value="{DynamicResource InputBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="CaretBrush" Value="{DynamicResource TextBrush}"/>
            <Setter Property="SelectionBrush" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="Padding" Value="10,7"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="PasswordBox">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== ComboBox ===== -->
        <Style x:Key="ComboToggle" TargetType="ToggleButton">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ToggleButton">
                        <Border x:Name="Bd" Background="{DynamicResource InputBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1" CornerRadius="8">
                            <TextBlock Text="&#xE70D;" FontFamily="{StaticResource IconFont}" FontSize="10" Foreground="{DynamicResource SubTextBrush}"
                                       HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ComboBox">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="MinHeight" Value="36"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBox">
                        <Grid>
                            <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                                          IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
                            <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" IsHitTestVisible="False"
                                              Margin="12,0,32,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                            <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
                                <Border Background="{DynamicResource CardBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1" CornerRadius="8"
                                        MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}" MaxHeight="320" Margin="0,4,0,0" Padding="4">
                                    <ScrollViewer><ItemsPresenter/></ScrollViewer>
                                </Border>
                            </Popup>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ComboBoxItem">
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBoxItem">
                        <Border x:Name="Bd" Background="Transparent" CornerRadius="6" Padding="10,7">
                            <ContentPresenter/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsHighlighted" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource AccentSoftBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ===== Barra de rolagem fina ===== -->
        <Style x:Key="ThumbStyle" TargetType="Thumb">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Thumb">
                        <Border x:Name="T" Background="{DynamicResource BorderBrush}" CornerRadius="4"/>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="T" Property="Background" Value="{DynamicResource SubTextBrush}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="8"/>
            <Setter Property="MinWidth" Value="8"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Track x:Name="PART_Track" IsDirectionReversed="True">
                            <Track.Thumb><Thumb Style="{StaticResource ThumbStyle}" Margin="1,2"/></Track.Thumb>
                        </Track>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Width" Value="Auto"/>
                    <Setter Property="Height" Value="8"/>
                    <Setter Property="MinHeight" Value="8"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Track x:Name="PART_Track" IsDirectionReversed="False">
                                    <Track.Thumb><Thumb Style="{StaticResource ThumbStyle}" Margin="2,1"/></Track.Thumb>
                                </Track>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
            </Style.Triggers>
        </Style>

        <!-- ===== Barra de progresso ===== -->
        <Style TargetType="ProgressBar">
            <Setter Property="Foreground" Value="{DynamicResource AccentBrush}"/>
            <Setter Property="Background" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Height" Value="6"/>
        </Style>
    </Window.Resources>

    <Border x:Name="RootBorder" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1">
        <Grid>
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="244"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- ================= Barra lateral ================= -->
            <Border Grid.Column="0" Background="{DynamicResource SidebarBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="0,0,1,0">
                <DockPanel>
                    <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="22,18,16,8">
                        <Border Width="38" Height="38" CornerRadius="11" Background="{StaticResource LogoBrush}">
                            <TextBlock Text="&#xE945;" Style="{StaticResource Icon}" FontSize="20" Foreground="White"/>
                        </Border>
                        <StackPanel Margin="12,0,0,0" VerticalAlignment="Center">
                            <TextBlock Text="WINSPEED" FontSize="18" FontWeight="Bold" Foreground="{DynamicResource TextBrush}"/>
                            <TextBlock Text="Otimizador do Windows" FontSize="11" Foreground="{DynamicResource SubTextBrush}"/>
                        </StackPanel>
                    </StackPanel>

                    <StackPanel DockPanel.Dock="Bottom" Margin="14,6,14,14">
                        <Border Background="{DynamicResource CardBrush}" CornerRadius="10" Padding="12,10" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1">
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <StackPanel>
                                    <TextBlock x:Name="ThemeLabel" Text="Tema escuro" FontWeight="SemiBold" FontSize="12"/>
                                    <TextBlock x:Name="VersionLabel" Text="vers&#xE3;o" Style="{StaticResource SubText}" FontSize="11"/>
                                </StackPanel>
                                <CheckBox x:Name="ThemeSwitch" Grid.Column="1" Style="{StaticResource ToggleSwitch}" IsChecked="True" VerticalAlignment="Center"
                                          ToolTip="Alternar entre tema escuro e claro"/>
                            </Grid>
                        </Border>
                    </StackPanel>

                    <ScrollViewer VerticalScrollBarVisibility="Auto">
                        <StackPanel x:Name="NavPanel" Margin="12,0,12,0">
                            <TextBlock Text="VIS&#xC3;O GERAL" Style="{StaticResource NavHeader}"/>
                            <RadioButton x:Name="NavHome" Content="In&#xED;cio" Tag="&#xE80F;" Style="{StaticResource NavButton}" IsChecked="True"/>
                            <TextBlock Text="OTIMIZAR" Style="{StaticResource NavHeader}"/>
                            <RadioButton x:Name="NavApps" Content="Instalar apps" Tag="&#xE896;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavTweaks" Content="Ajustes" Tag="&#xE945;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavCustomize" Content="Personalizar" Tag="&#xE771;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavBloat" Content="Remover bloatware" Tag="&#xE74D;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavCleanup" Content="Limpeza" Tag="&#xEA99;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavStartup" Content="Inicializa&#xE7;&#xE3;o" Tag="&#xE7E8;" Style="{StaticResource NavButton}"/>
                            <TextBlock Text="SISTEMA" Style="{StaticResource NavHeader}"/>
                            <RadioButton x:Name="NavSecurity" Content="Seguran&#xE7;a" Tag="&#xEA18;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavRepair" Content="Recursos e reparos" Tag="&#xE90F;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavUpdates" Content="Atualiza&#xE7;&#xF5;es" Tag="&#xE895;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavDrivers" Content="Drivers" Tag="&#xE772;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavHardware" Content="Hardware" Tag="&#xE950;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavNetwork" Content="Rede e energia" Tag="&#xE968;" Style="{StaticResource NavButton}"/>
                            <TextBlock Text="FERRAMENTAS" Style="{StaticResource NavHeader}"/>
                            <RadioButton x:Name="NavIso" Content="ISO personalizada" Tag="&#xEDA2;" Style="{StaticResource NavButton}"/>
                            <RadioButton x:Name="NavSettings" Content="Configura&#xE7;&#xF5;es" Tag="&#xE713;" Style="{StaticResource NavButton}"/>
                        </StackPanel>
                    </ScrollViewer>
                </DockPanel>
            </Border>

            <!-- ================= &#xC1;rea principal ================= -->
            <Grid Grid.Column="1">
                <Grid.RowDefinitions>
                    <RowDefinition Height="76"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <!-- Cabe&#xE7;alho -->
                <Grid Grid.Row="0" Margin="32,0,8,0">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel VerticalAlignment="Center" Margin="0,8,0,0">
                        <TextBlock x:Name="PageTitle" Text="In&#xED;cio" FontSize="24" FontWeight="SemiBold" FontFamily="Segoe UI Variable Display, Segoe UI"/>
                        <TextBlock x:Name="PageSubtitle" Text="" Style="{StaticResource SubText}" FontSize="12.5" Margin="0,2,0,0"/>
                    </StackPanel>
                    <Grid x:Name="SearchHost" Grid.Column="1" Width="300" VerticalAlignment="Center" Margin="0,8,16,0"
                          WindowChrome.IsHitTestVisibleInChrome="True" Visibility="Collapsed">
                        <TextBox x:Name="SearchBox" Padding="34,8,10,8"/>
                        <TextBlock Text="&#xE721;" Style="{StaticResource Icon}" HorizontalAlignment="Left" Margin="12,0,0,0"
                                   Foreground="{DynamicResource SubTextBrush}" IsHitTestVisible="False"/>
                        <TextBlock x:Name="SearchPlaceholder" Text="Pesquisar..." Foreground="{DynamicResource SubTextBrush}"
                                   VerticalAlignment="Center" Margin="36,0,0,0" IsHitTestVisible="False"/>
                    </Grid>
                    <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top" Margin="0,8,0,0">
                        <Button x:Name="BtnMinimize" Style="{StaticResource GhostButton}" ToolTip="Minimizar">
                            <TextBlock Text="&#xE921;" Style="{StaticResource Icon}" FontSize="10"/>
                        </Button>
                        <Button x:Name="BtnMaximize" Style="{StaticResource GhostButton}" ToolTip="Maximizar">
                            <TextBlock x:Name="MaximizeIcon" Text="&#xE922;" Style="{StaticResource Icon}" FontSize="10"/>
                        </Button>
                        <Button x:Name="BtnClose" Style="{StaticResource CloseButton}" ToolTip="Fechar">
                            <TextBlock Text="&#xE8BB;" Style="{StaticResource Icon}" FontSize="10"/>
                        </Button>
                    </StackPanel>
                </Grid>

                <!-- P&#xE1;ginas (criadas pelo c&#xF3;digo) -->
                <Grid x:Name="PageHost" Grid.Row="1" Margin="32,4,20,0"/>

                <!-- Registro de atividades -->
                <Border x:Name="LogPanel" Grid.Row="2" Height="190" Visibility="Collapsed" Margin="32,8,32,0"
                        Background="{DynamicResource InputBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1" CornerRadius="10">
                    <RichTextBox x:Name="LogBox" IsReadOnly="True" BorderThickness="0" Background="Transparent" Padding="6,4"
                             FontFamily="Cascadia Mono, Consolas" FontSize="11.5" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                             Foreground="{DynamicResource TextBrush}" IsDocumentEnabled="False">
                        <FlowDocument PageWidth="4000" PagePadding="0"/>
                    </RichTextBox>
                </Border>

                <!-- Barra de status -->
                <Border Grid.Row="3" Height="50" Margin="32,10,32,12" Background="{DynamicResource CardBrush}" CornerRadius="10"
                        BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1">
                    <Grid Margin="16,0,8,0">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <Ellipse x:Name="StatusDot" Width="9" Height="9" Fill="{DynamicResource SuccessBrush}" VerticalAlignment="Center"/>
                        <TextBlock x:Name="StatusText" Grid.Column="1" Text="Pronto" Margin="12,0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                        <ProgressBar x:Name="StatusProgress" Grid.Column="2" Width="220" VerticalAlignment="Center" Margin="0,0,12,0" Visibility="Collapsed"/>
                        <Button x:Name="BtnCancelJob" Grid.Column="3" Style="{StaticResource BaseButton}" Padding="12,5" FontWeight="Normal" VerticalAlignment="Center"
                                Margin="0,0,8,0" Visibility="Collapsed" ToolTip="Cancela a tarefa em andamento e fecha o programa que travou (instalador/desinstalador)">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE711;" Style="{StaticResource Icon}" FontSize="13" Foreground="{DynamicResource DangerBrush}"/>
                                <TextBlock Text="Cancelar" Margin="8,0,0,0"/>
                            </StackPanel>
                        </Button>
                        <Button x:Name="BtnRestart" Grid.Column="4" Style="{StaticResource BaseButton}" Padding="12,5" FontWeight="Normal" VerticalAlignment="Center"
                                Margin="0,0,8,0" ToolTip="Reiniciar, abrir a BIOS/UEFI ou desligar o computador">
                            <StackPanel Orientation="Horizontal">
                                <Grid>
                                    <TextBlock Text="&#xE7E8;" Style="{StaticResource Icon}" FontSize="13"/>
                                    <Ellipse x:Name="RestartDot" Width="7" Height="7" Fill="{DynamicResource WarningBrush}" HorizontalAlignment="Right"
                                             VerticalAlignment="Top" Margin="0,-3,-4,0" Visibility="Collapsed"/>
                                </Grid>
                                <TextBlock x:Name="RestartButtonText" Text="Reiniciar" Margin="8,0,0,0"/>
                            </StackPanel>
                        </Button>
                        <Button x:Name="BtnToggleLog" Grid.Column="5" Style="{StaticResource BaseButton}" Padding="12,5" FontWeight="Normal" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE9D9;" Style="{StaticResource Icon}" FontSize="13"/>
                                <TextBlock x:Name="LogButtonText" Text="Mostrar registro" Margin="8,0,0,0"/>
                            </StackPanel>
                        </Button>
                    </Grid>
                </Border>
            </Grid>

            <!-- ================= Reiniciar / desligar ================= -->
            <Grid x:Name="RestartOverlay" Grid.ColumnSpan="2" Visibility="Collapsed" Background="#99000000">
                <Border Background="{DynamicResource BgBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1" CornerRadius="14"
                        Padding="24,20,24,14" HorizontalAlignment="Center" VerticalAlignment="Center" Width="460">
                    <StackPanel>
                        <Grid>
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="&#xE7E8;" Style="{StaticResource Icon}" FontSize="18" Foreground="{DynamicResource AccentBrush}"/>
                                <TextBlock Text="Reiniciar ou desligar" FontSize="18" FontWeight="SemiBold" Margin="12,0,0,0"/>
                            </StackPanel>
                            <Button x:Name="BtnRestartClose" Style="{StaticResource GhostButton}" HorizontalAlignment="Right" ToolTip="Fechar (Esc)">
                                <TextBlock Text="&#xE8BB;" Style="{StaticResource Icon}" FontSize="10"/>
                            </Button>
                        </Grid>
                        <TextBlock x:Name="RestartInfo" Style="{StaticResource SubText}" TextWrapping="Wrap" FontSize="12.5" Margin="0,10,0,16"/>
                        <StackPanel x:Name="RestartOptions"/>
                    </StackPanel>
                </Border>
            </Grid>
        </Grid>
    </Border>
</Window>
'@

# ============================================================================
#  Ponto de entrada
# ============================================================================

if ($Run) {
    if (-not $Config) {
        Write-Host "Use -Run junto com -Config <arquivo.json>." -ForegroundColor Red
        return
    }
    Invoke-WSAutoRun -Path $Config
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

Write-WSLog "WINSPEED $($sync.version) iniciado. PowerShell $($PSVersionTable.PSVersion)."
Write-WSLog "Log salvo em $($sync.logFile)"

Initialize-WSRunspacePool
$window = Initialize-WSWindow

$window.Add_ContentRendered({
        if ($Config) {
            try { Import-WSSelection -Path $Config } catch { Write-WSLog "N$([char]0x00E3)o foi poss$([char]0x00ED)vel importar $Config : $($_.Exception.Message)" -Level ERROR }
        }
    })

Show-WSPage -Name 'Home'
# O terminal fica minimizado em segundo plano (o registro aparece na propria janela)
if (-not $env:WS_TESTE) {
    try {
        if (-not ([System.Management.Automation.PSTypeName]'WSNative.Console').Type) {
            Add-Type -Namespace WSNative -Name Console -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);'
        }
        $hwnd = [WSNative.Console]::GetConsoleWindow()
        if ($hwnd -ne [IntPtr]::Zero) { [void][WSNative.Console]::ShowWindow($hwnd, 6) }
    } catch { }
}
Start-WSPendingRebootCheck
Start-WSConsoleWriter
$sync.Timer.Start()
[void]$window.ShowDialog()

# Encerramento
$sync.Timer.Stop()
# Sem esperar: uma tarefa presa num comando do Windows deixava o terminal aberto para sempre
foreach ($job in @($sync.Jobs)) { try { [void]$job.PowerShell.BeginStop($null, $null) } catch { } }
$end = (Get-Date).AddSeconds(3)
while (@($sync.Jobs | Where-Object { -not $_.Handle.IsCompleted }).Count -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 100 }
foreach ($pool in $sync.RunspacePool, $sync.JobPool) { try { [void]$pool.BeginClose($null, $null) } catch { } }
$sync.ConsoleQueue = $null
Write-Host "WINSPEED encerrado. At$([char]0x00E9) logo!" -ForegroundColor Cyan
