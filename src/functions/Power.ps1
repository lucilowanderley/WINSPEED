# ============================================================================
#  Reiniciar / desligar e deteccao de reinicio pendente
# ============================================================================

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
    try {
        $pending = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop).PendingFileRenameOperations
        if ($pending) { $reasons.Add("Arquivos em uso") }
    } catch { }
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
