# ============================================================================
#  Inicializacao do Windows: onde esta o boot, verificacao antes do upgrade
#  e "Corrigir inicializacao" (bcdboot no proprio disco do Windows)
# ============================================================================

function Get-WSEfiGuid { '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }

function Get-WSBootLayout {
    <#
    .SYNOPSIS
        Em qual disco esta o Windows e em qual esta a particao de inicializacao.
    #>
    $winPart = Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction Stop
    $winDisk = Get-Disk -Number $winPart.DiskNumber
    $uefi = ($env:firmware_type -eq 'UEFI')
    $all = @(Get-Partition -ErrorAction SilentlyContinue)
    $boot = if ($uefi) { @($all | Where-Object { $_.GptType -eq (Get-WSEfiGuid) }) } else { @($all | Where-Object { $_.IsActive }) }
    # A particao que o Windows usou para iniciar (IsSystem) tem prioridade
    $sys = @($all | Where-Object { $_.IsSystem }) | Select-Object -First 1
    if (-not $sys) { $sys = $boot | Select-Object -First 1 }
    $o = New-Object PSObject
    $o | Add-Member NoteProperty Uefi $uefi
    $o | Add-Member NoteProperty WindowsDisk ([int]$winPart.DiskNumber)
    $o | Add-Member NoteProperty WindowsDiskName ([string]$winDisk.FriendlyName).Trim()
    $o | Add-Member NoteProperty PartitionStyle ([string]$winDisk.PartitionStyle)
    $o | Add-Member NoteProperty BootDisk $(if ($sys) { [int]$sys.DiskNumber } else { -1 })
    $o | Add-Member NoteProperty BootDiskName $(if ($sys) { ([string](Get-Disk -Number $sys.DiskNumber).FriendlyName).Trim() } else { '' })
    $o | Add-Member NoteProperty BootOnWindowsDisk ($sys -and $sys.DiskNumber -eq $winPart.DiskNumber)
    $o | Add-Member NoteProperty LocalBootPartition (@($boot | Where-Object { $_.DiskNumber -eq $winPart.DiskNumber }) | Select-Object -First 1)
    return $o
}

function Test-WSUpgradeSafety {
    <#
    .SYNOPSIS
        Confere riscos antes de atualizar a versao do Windows. Itens com Level block impedem o upgrade.
    #>
    $items = New-Object System.Collections.Generic.List[object]
    $add = { param($l, $t) $items.Add([pscustomobject]@{ Level = $l; Text = $t }) }
    $lay = $null
    try { $lay = Get-WSBootLayout } catch { & $add 'warn' "Não foi possível ler as partições de inicialização." }
    $disks = @()
    try { $disks = @(Get-WSDiskHealth) } catch { }
    if ($lay) {
        if (-not $lay.BootOnWindowsDisk -and $lay.BootDisk -ge 0) {
            $bd = $disks | Where-Object { $_.Number -eq $lay.BootDisk } | Select-Object -First 1
            $lvl = if ($bd -and $bd.State -eq 'bad') { 'block' } else { 'warn' }
            & $add $lvl "A inicialização do Windows está no disco $($lay.BootDisk) ($($lay.BootDiskName)), não no disco do Windows ($($lay.WindowsDiskName)). Se esse disco falhar ou for desligado, o PC não inicia (erros 0xc00000e9 / 0xc000000e). Use 'Corrigir inicialização' antes do upgrade." + $(if ($lvl -eq 'block') { " Esse disco está com problema." } else { '' })
        }
    }
    $winDisk = if ($lay) { $disks | Where-Object { $_.Number -eq $lay.WindowsDisk } | Select-Object -First 1 } else { $null }
    if ($winDisk -and $winDisk.State -eq 'bad') { & $add 'block' "O disco do Windows ($($winDisk.Name)) está com problema: $($winDisk.Reasons). Copie seus arquivos e troque o disco antes de atualizar." }
    foreach ($d in $disks) {
        if ($lay -and $d.Number -eq $lay.WindowsDisk) { continue }
        if ($d.Bus -eq 'USB') { & $add 'warn' "Desconecte o disco USB $($d.Name) ($(@($d.Volumes) -join ' ')) durante a atualização: o instalador pode gravar a inicialização nele." }
        elseif ($d.State -eq 'bad') { & $add 'warn' "O disco $($d.Name) ($(@($d.Volumes) -join ' ')) está com problema. Se possível, desconecte-o durante a atualização." }
    }
    $free = (Get-PSDrive $env:SystemDrive[0] -ErrorAction SilentlyContinue).Free
    if ($free -and $free -lt 20GB) { & $add 'block' ("Só há {0:N1} GB livres no {1}. A atualização precisa de uns 20 GB: faça a Limpeza antes." -f ($free / 1GB), $env:SystemDrive) }
    try { if (Test-WSPendingReboot) { & $add 'warn' "Há um reinício pendente. Reinicie o PC antes de começar o upgrade." } } catch { }
    & $add 'info' "Um ponto de restauração será criado antes de abrir o instalador."
    return $items.ToArray()
}

function Repair-WSBoot {
    <#
    .SYNOPSIS
        Cria/recria os arquivos de inicializacao no proprio disco do Windows (bcdboot),
        para o PC iniciar mesmo sem os outros discos.
    .PARAMETER AllowShrink
        Em UEFI sem particao EFI no disco do Windows: encolhe o C: em 500 MB para criar uma.
    #>
    param([switch]$AllowShrink)
    $ErrorActionPreference = 'Continue'
    $lay = Get-WSBootLayout
    $win = Join-Path $env:SystemDrive 'Windows'
    $steps = New-Object System.Collections.Generic.List[string]
    $ok = $false
    if ($lay.Uefi) {
        $efi = $lay.LocalBootPartition
        if (-not $efi) {
            if (-not $AllowShrink) {
                return [pscustomobject]@{ BootFixed = $false; NeedShrink = $true; Steps = [string[]]@("O disco do Windows não tem partição EFI própria. É preciso encolher o $env:SystemDrive em 500 MB para criar uma.") }
            }
            Set-WSStatus -Text "Criando a partição de inicialização" -Percent 30
            $cp = Get-Partition -DriveLetter $env:SystemDrive[0]
            Resize-Partition -DiskNumber $cp.DiskNumber -PartitionNumber $cp.PartitionNumber -Size ($cp.Size - 500MB) -ErrorAction Stop
            $efi = New-Partition -DiskNumber $cp.DiskNumber -Size 300MB -GptType (Get-WSEfiGuid) -ErrorAction Stop
            & format.com "$($efi.AccessPaths[0])" /FS:FAT32 /Q /Y 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) {
                $tmpL = (Get-WSFreeLetter)
                Add-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${tmpL}:\"
                & format.com "${tmpL}:" /FS:FAT32 /Q /Y 2>&1 | Out-Null
                Remove-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${tmpL}:\" -ErrorAction SilentlyContinue
            }
            $steps.Add("Partição EFI de 300 MB criada no disco do Windows.")
        }
        $letter = Get-WSFreeLetter
        Add-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${letter}:\" -ErrorAction Stop
        try {
            Set-WSStatus -Text "Gravando a inicialização (bcdboot)" -Percent 70
            $out = & bcdboot.exe $win /s "${letter}:" /f UEFI 2>&1
            $ok = ($LASTEXITCODE -eq 0)
            foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
        } finally { Remove-PartitionAccessPath -DiskNumber $efi.DiskNumber -PartitionNumber $efi.PartitionNumber -AccessPath "${letter}:\" -ErrorAction SilentlyContinue }
        if ($ok) { $steps.Add("Arquivos de inicialização UEFI gravados no disco do Windows ($($lay.WindowsDiskName)).") }
    } else {
        # Legacy/MBR: usa a particao ativa do disco do Windows ou o proprio C:
        $target = $lay.LocalBootPartition
        if (-not $target) { $target = Get-Partition -DriveLetter $env:SystemDrive[0] }
        $letter = if ($target.DriveLetter -and [string]$target.DriveLetter -ne "`0") { [string]$target.DriveLetter } else { $null }
        $added = $false
        if (-not $letter) {
            $letter = Get-WSFreeLetter
            Add-PartitionAccessPath -DiskNumber $target.DiskNumber -PartitionNumber $target.PartitionNumber -AccessPath "${letter}:\" -ErrorAction Stop
            $added = $true
        }
        try {
            Set-WSStatus -Text "Gravando a inicialização (bcdboot)" -Percent 60
            $out = & bcdboot.exe $win /s "${letter}:" /f BIOS 2>&1
            $ok = ($LASTEXITCODE -eq 0)
            foreach ($l in $out) { if ("$l".Trim()) { Write-WSLog "  $l" } }
            if ($ok -and $lay.PartitionStyle -match 'MBR|1') {
                Set-Partition -DiskNumber $target.DiskNumber -PartitionNumber $target.PartitionNumber -IsActive $true -ErrorAction SilentlyContinue
                & bootsect.exe /nt60 "${letter}:" /mbr 2>&1 | Out-Null
            }
        } finally { if ($added) { Remove-PartitionAccessPath -DiskNumber $target.DiskNumber -PartitionNumber $target.PartitionNumber -AccessPath "${letter}:\" -ErrorAction SilentlyContinue } }
        if ($ok) { $steps.Add("Arquivos de inicialização gravados na partição $($target.PartitionNumber) do disco do Windows, marcada como ativa.") }
    }
    if ($ok) {
        if (-not $lay.BootOnWindowsDisk) { $steps.Add("Na próxima vez que entrar na BIOS, coloque o disco $($lay.WindowsDiskName) em primeiro na ordem de inicialização. Assim o PC liga mesmo sem os outros discos.") }
        Write-WSLog "Inicialização corrigida no disco do Windows." -Level OK
    } else {
        $steps.Add("O bcdboot não conseguiu gravar a inicialização. Veja o registro.")
        Write-WSLog "Falha ao corrigir a inicialização." -Level ERROR
    }
    return [pscustomobject]@{ BootFixed = $ok; NeedShrink = $false; Steps = [string[]]$steps }
}

function Get-WSFreeLetter {
    $used = @((Get-PSDrive -PSProvider FileSystem).Name)
    foreach ($c in [char[]]'STUVWXYZRQPONMLKJ') { if ($used -notcontains [string]$c) { return [string]$c } }
    throw "Nenhuma letra de unidade livre."
}
