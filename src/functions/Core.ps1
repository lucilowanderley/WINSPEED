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
    Write-Host $line -ForegroundColor $color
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
    $sync.RunspacePool = [RunspaceFactory]::CreateRunspacePool(1, [Math]::Max(2, [Environment]::ProcessorCount), $iss, $Host)
    $sync.RunspacePool.Open()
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
        $sync.Status.State = 'busy'
        Set-WSStatus -Text "$Name..." -Percent -1
        Write-WSLog "Iniciando: $Name"
    }
    $ps = [PowerShell]::Create()
    $ps.RunspacePool = $sync.RunspacePool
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
        if (-not $job.Handle.IsCompleted) { continue }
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
        if ($job.OnComplete) {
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
        Start-Sleep -Milliseconds 800
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId })) {
            Start-Process explorer.exe
        }
    }
}

function Save-WSFile {
    <#
    .SYNOPSIS
        Baixa um arquivo mostrando o progresso na barra de status.
    #>
    param([string]$Uri, [string]$Destination, [string]$Label = 'arquivo')
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $folder = Split-Path $Destination -Parent
    if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
    $request = [Net.HttpWebRequest]::Create($Uri)
    $request.UserAgent = 'WINSPEED'
    $response = $request.GetResponse()
    $total = $response.ContentLength
    $stream = $response.GetResponseStream()
    $file = [IO.File]::Create($Destination)
    try {
        $buffer = New-Object byte[] 81920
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
    } finally {
        $file.Close()
        $stream.Close()
        $response.Close()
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
            $wc = New-Object System.Net.WebClient
            $wc.Encoding = [Text.Encoding]::UTF8
            $text = $wc.DownloadString($url)
        } catch { throw "Não foi possível baixar o módulo '$Name' ($url). Se o antivírus bloqueou, adicione o endereço como confiável. Detalhe: $($_.Exception.Message)" }
    }
    if ($text -notmatch 'WINSPEED') { throw "O módulo '$Name' baixado não é válido (o antivírus ou a rede devolveu outra página)." }
    $sync.Modules[$Name] = $text
    return $text
}


function Get-WSChildProcesses {
    <#
    .SYNOPSIS
        Todos os processos abertos a partir do WINSPEED (filhos, netos...), do mais novo ao mais antigo.
    #>
    param([int]$ParentId = $PID)
    $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate -ErrorAction SilentlyContinue)
    $found = New-Object System.Collections.ArrayList
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($ParentId)
    while ($queue.Count) {
        $p = $queue.Dequeue()
        foreach ($c in @($all | Where-Object { $_.ParentProcessId -eq $p -and $_.ProcessId -ne $p })) {
            # o pai precisa ser mais velho que o filho (o Windows reaproveita numeros de processo)
            if ($c.ProcessId -in @($found | ForEach-Object ProcessId)) { continue }
            [void]$found.Add($c); $queue.Enqueue([int]$c.ProcessId)
        }
    }
    return @($found | Sort-Object CreationDate -Descending)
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
    $kids = @(Get-WSChildProcesses | Where-Object { $_.Name -notin 'conhost.exe' })
    $names = (@($kids | ForEach-Object Name | Select-Object -Unique) -join ', ')
    if (-not $Force) {
        $msg = "Cancelar '$($job.Name)'?" + $(if ($names) { "`n`nVão ser fechados: $names" } else { '' }) + "`n`nSe for uma instalação ou desinstalação, o programa pode ficar pela metade; rode de novo depois."
        if ((Show-WSMessage -Message $msg -Title "Cancelar tarefa" -Buttons YesNo -Icon Warning) -ne 'Yes') { return }
    }
    $sync.Cancelling = $true
    $job | Add-Member -NotePropertyName Cancelled -NotePropertyValue $true -Force
    Write-WSLog "Cancelando '$($job.Name)'..." -Level WARN
    foreach ($k in $kids) {
        try { Stop-Process -Id $k.ProcessId -Force -ErrorAction Stop; Write-WSLog "  fechado: $($k.Name) ($($k.ProcessId))" -Level WARN } catch { }
    }
    try { [void]$job.PowerShell.BeginStop($null, $null) } catch { }
    $sync.Cancelling = $false
}
