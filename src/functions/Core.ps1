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
            Show-WSMessage -Message "Já existe uma tarefa em andamento. Aguarde ela terminar para começar outra." -Title "Tarefa em andamento" -Icon Information | Out-Null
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
                Write-WSLog "Cancelado: $($job.Name). O Windows ainda pode estar terminando o último passo em segundo plano." -Level WARN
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
                Set-WSStatus -Text "Concluído com erros: $($job.Name). Veja o registro." -Percent -2
                Write-WSLog "Concluído com erros: $($job.Name) em $elapsed s" -Level WARN
            } else {
                $sync.Status.State = 'idle'
                Set-WSStatus -Text "Concluído: $($job.Name) ($elapsed s)" -Percent -2
                Write-WSLog "Concluído: $($job.Name) em $elapsed s" -Level OK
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
            if ($try -ge $Attempts) { throw "Não foi possível baixar ${Label}: $reason" }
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
        } catch { throw "Não foi possível baixar o módulo '$Name' ($url). Se o antivírus bloqueou, adicione o endereço como confiável. Detalhe: $($_.Exception.Message)" }
    }
    if ($text -notmatch 'WINSPEED') { throw "O módulo '$Name' baixado não é válido (o antivírus ou a rede devolveu outra página)." }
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
        $msg = "Cancelar '$($job.Name)'?" + $(if ($names) { "`n`nVão ser fechados: $names" } else { '' }) + "`n`nSe for uma instalação ou desinstalação, o programa pode ficar pela metade; rode de novo depois."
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
