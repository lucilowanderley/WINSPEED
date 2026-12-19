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
    if ($sync -and $sync.RestartNeeded) { $reasons.Add("Alterações feitas pelo WINSPEED") }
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
            'Firmware' { "Este computador não permite reiniciar direto na BIOS/UEFI pelo Windows (comum em BIOS antigas, no modo Legacy). Reinicie e pressione a tecla indicada pelo fabricante (Del, F2, F10 ou F12)." }
            'Cancel' { "Não havia reinício agendado." }
            default { "O Windows recusou o comando (código $($p.ExitCode))." }
        }
        throw $msg
    }
}
