<#
.SYNOPSIS
    Teste da analise do svchost no Windows (usado no GitHub Actions), sem abrir a interface.
    Analisa o Windows limpo e depois com imitacoes inofensivas (copias do ping e uma DLL vazia).
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$failures = New-Object System.Collections.Generic.List[string]
function Write-WSLog { param($Message, $Level) }
function Set-WSStatus { param($Text, $Percent) }
. (Join-Path $root 'modulos\svchost.ps1')

function Show-Result($Result, $Watch) {
    Write-Host "== $($Result.State): $($Result.Processes) processos, $($Result.Services) servicos, $($Result.Files) arquivos, $($Result.Protected) protegidos, $([int]$Watch.Elapsed.TotalSeconds) s"
    foreach ($i in $Result.Items) { Write-Host "[$($i.State)] $($i.Title) | $($i.Detail) | $($i.Path)" }
}

# Regras
foreach ($n in 'scvhost.exe', 'svch0st.exe', 'svhost.exe', 'svchosts.exe', 'svchost32.exe', 'svchost.exe.exe') { if (-not (Test-WSSvcHostLookalike $n)) { $failures.Add("Imitador nao reconhecido: $n") } }
foreach ($n in 'svchost.exe', 'sihost.exe', 'dashost.exe', 'conhost.exe', 'taskhostw.exe', 'services.exe') { if (Test-WSSvcHostLookalike $n) { $failures.Add("Nome legitimo acusado: $n") } }
$real = "$env:SystemRoot\System32\svchost.exe"
foreach ($c in @(
        @('ok', 'services.exe', "$real -k netsvcs -p", 'microsoft'), @('ok', 'services.exe', '', 'microsoft'), @('ok', 'MsMpEng.exe', $real, 'microsoft'),
        @('bad', 'services.exe', $real, 'microsoft'), @('warn', 'explorer.exe', "$real -k netsvcs", 'microsoft'), @('warn', '', "$real -k netsvcs", 'microsoft'),
        @('warn', 'services.exe', "$real -k grupofalso", 'microsoft'), @('bad', 'services.exe', "$real -k netsvcs", 'unsigned'))) {
    $r = Test-WSSvcHostProcess -Path $real -ParentName $c[1] -CommandLine $c[2] -Trust $c[3] -Groups @('netsvcs')
    if ($r.State -ne $c[0]) { $failures.Add("Test-WSSvcHostProcess: esperava $($c[0]), veio $($r.State) ($($c -join ' | '))") }
}

# Windows limpo: nada pode ser acusado
$w = [Diagnostics.Stopwatch]::StartNew()
$sv = Get-WSSvcHostAnalysis
Show-Result $sv $w
if ($sv.Processes -lt 10 -or $sv.Services -lt 50 -or $sv.Files -lt 100) { $failures.Add("Leu pouco: $($sv.Processes)/$($sv.Services)/$($sv.Files)") }
if ($sv.State -ne 'ok') { $failures.Add("Acusou um Windows limpo: $($sv.Bad) suspeitos, $($sv.Warn) para conferir") }

# Imitacoes
$fk = Join-Path $env:TEMP 'ws_svchost'
New-Item $fk -ItemType Directory -Force | Out-Null
$kids = @()
try {
    foreach ($n in 'svchost.exe', 'scvhost.exe') {
        Copy-Item "$env:SystemRoot\System32\PING.EXE" "$fk\$n" -Force
        $kids += Start-Process "$fk\$n" -ArgumentList '-n 300 127.0.0.1' -WindowStyle Hidden -PassThru
    }
    Add-Type -TypeDefinition 'public class WSTesteSvc { }' -OutputAssembly "$fk\ws_teste.dll"
    New-Service -Name WSTesteSvc -BinaryPathName "$real -k netsvcs" -StartupType Manual | Out-Null
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Services\WSTesteSvc\Parameters'
    New-Item $key -Force | Out-Null
    Set-ItemProperty $key -Name ServiceDll -Type ExpandString -Value "$fk\ws_teste.dll"
    $w.Restart()
    $sv = Get-WSSvcHostAnalysis
    Show-Result $sv $w
    foreach ($e in @(@('svchost.exe', 'bad'), @('scvhost.exe', 'warn'), @('ws_teste.dll', 'bad'))) {
        if (-not @($sv.Items | Where-Object { $_.Path -like "*\ws_svchost\$($e[0])" -and $_.State -eq $e[1] -and $_.Sha256 }).Count) { $failures.Add("Nao acusou $($e[0]) como $($e[1])") }
    }
    if ($sv.Bad + $sv.Warn -ne 3) { $failures.Add("Esperava 3 itens, veio $($sv.Bad + $sv.Warn)") }
} finally {
    $kids | Stop-Process -Force -ErrorAction SilentlyContinue
    & sc.exe delete WSTesteSvc | Out-Null
    Start-Sleep 1
    Remove-Item $fk -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) {
    $failures | ForEach-Object { Write-Host "FALHA: $_" -ForegroundColor Red }
    throw "$($failures.Count) falha(s)."
}
Write-Host 'Analise do svchost: OK' -ForegroundColor Green
