<#
    WINSPEED - Otimizador do Windows em Portugues do Brasil
    Versao: #{versao}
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

$WSVersion = '#{versao}'
$WSUrl = 'https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/winspeed.ps1'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# Elevacao: o WINSPEED precisa rodar como administrador
# ---------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "O WINSPEED precisa de permissões de administrador. Reabrindo como administrador..." -ForegroundColor Yellow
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
        Write-Host "Não foi possível obter permissão de administrador: $($_.Exception.Message)" -ForegroundColor Red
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
Write-Host "  Otimizador do Windows em português - versão $WSVersion" -ForegroundColor Gray
Write-Host "  Não feche esta janela: ela mostra o andamento das tarefas." -ForegroundColor DarkGray
Write-Host ''
