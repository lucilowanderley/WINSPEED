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
            try { Import-WSSelection -Path $Config } catch { Write-WSLog "Não foi possível importar $Config : $($_.Exception.Message)" -Level ERROR }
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
Write-Host "WINSPEED encerrado. Até logo!" -ForegroundColor Cyan
