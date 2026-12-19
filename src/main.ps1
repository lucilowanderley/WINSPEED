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
$sync.Timer.Start()
[void]$window.ShowDialog()

# Encerramento
$sync.Timer.Stop()
foreach ($job in @($sync.Jobs)) { try { $job.PowerShell.Stop(); $job.PowerShell.Dispose() } catch { } }
try { $sync.RunspacePool.Close(); $sync.RunspacePool.Dispose() } catch { }
Write-Host "WINSPEED encerrado. Até logo!" -ForegroundColor Cyan
