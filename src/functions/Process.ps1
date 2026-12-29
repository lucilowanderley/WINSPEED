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
            Write-WSLog ("{0}: sem atividade há 3 minutos{1}. Veja se há uma janela dele esperando resposta ou clique em Cancelar." -f $(if ($Label) { $Label } else { "O programa" }), $(if ($names) { " ($names)" } else { '' })) -Level WARN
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
            if ((Get-Date) -ge $end) { throw "$Label não respondeu em $TimeoutSeconds segundos." }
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
            if ($State -eq 'Stopped') { Invoke-WSLimited -TimeoutSeconds $TimeoutSeconds -Label "O serviço $n" -ArgumentList $n -ScriptBlock { param($n) Stop-Service -Name $n -Force -WarningAction SilentlyContinue -ErrorAction Stop } }
            else { Invoke-WSLimited -TimeoutSeconds $TimeoutSeconds -Label "O serviço $n" -ArgumentList $n -ScriptBlock { param($n) Start-Service -Name $n -WarningAction SilentlyContinue -ErrorAction Stop } }
        } catch { Write-WSLog "Serviço ${n}: $($_.Exception.Message)" -Level WARN }
    }
}
