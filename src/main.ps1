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
Start-WSPendingRebootCheck
$sync.Timer.Start()
[void]$window.ShowDialog()

# Encerramento
$sync.Timer.Stop()
foreach ($job in @($sync.Jobs)) { try { $job.PowerShell.Stop(); $job.PowerShell.Dispose() } catch { } }
try { $sync.RunspacePool.Close(); $sync.RunspacePool.Dispose() } catch { }
Write-Host "WINSPEED encerrado. Até logo!" -ForegroundColor Cyan
