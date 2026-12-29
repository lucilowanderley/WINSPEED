<#
    Modulo "Clonar meu Windows" do WINSPEED.
    Fica fora do winspeed.ps1 e so e baixado quando a funcao e usada
    (copia de sombra, captura DISM e script de restauracao).
#>
# ------------------------------------------------- Clonar este Windows ----
function Get-WSCloneCaptureConfig {
    <#
    .SYNOPSIS
        Lista de exclusao do DISM (WimScript.ini): arquivos temporarios e de paginacao.
    #>
    @'
[ExclusionList]
\$ntfs.log
\hiberfil.sys
\pagefile.sys
\swapfile.sys
\DumpStack.log
\DumpStack.log.tmp
\System Volume Information
\RECYCLER
\$Recycle.Bin
\Windows\CSC
\Windows\Temp\*
\Windows\SoftwareDistribution\Download\*
\Windows\Memory.dmp
\Windows\Minidump\*
\ProgramData\Microsoft\Windows Defender\Scans\*
\Users\*\AppData\Local\Temp\*
\Users\*\AppData\Local\Microsoft\Windows\INetCache\*
\WINSPEED-Clone\*

[CompressionExclusionList]
*.mp3
*.zip
*.cab
*.7z
*.rar
*.mp4
*.jpg
\WINDOWS\inf\*.pnf
'@
}

function Get-WSCloneEstimate {
    <#
    .SYNOPSIS
        Estima o tamanho da imagem do Windows atual (usado em C: menos arquivos excluidos).
    #>
    $sys = $env:SystemDrive
    $vol = Get-Volume -DriveLetter $sys.Substring(0, 1) -ErrorAction SilentlyContinue
    $used = if ($vol) { [int64]($vol.Size - $vol.SizeRemaining) } else { 0 }
    $skip = 0
    foreach ($f in 'pagefile.sys', 'hiberfil.sys', 'swapfile.sys') {
        $i = Get-Item -LiteralPath "$sys\$f" -Force -ErrorAction SilentlyContinue
        if ($i) { $skip += $i.Length }
    }
    $data = [Math]::Max([int64]0, [int64]($used - $skip))
    $edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue)
    $domain = $false
    try { $domain = [bool](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch {}
    $bl = $null
    try { $bl = (Get-BitLockerVolume -MountPoint $sys -ErrorAction Stop).ProtectionStatus } catch {}
    [pscustomobject]@{
        Used      = $data
        Wim       = [int64]($data * 0.55)
        Need      = [int64]($data * 0.55 * 2 + 2GB)
        EditionId = [string]$edition.EditionID
        Name      = [string]$edition.ProductName
        Build     = [string]$edition.CurrentBuild
        Domain    = $domain
        BitLocker = [string]$bl
    }
}

function Enable-WSGenericStorageBoot {
    <#
    .SYNOPSIS
        Liga na inicializacao os drivers genericos de disco da Microsoft (AHCI, NVMe, IDE, RAID Intel),
        para o clone iniciar em outra placa-mae sem tela azul INACCESSIBLE_BOOT_DEVICE.
        Sao drivers do proprio Windows; sem o hardware, eles simplesmente nao carregam.
    #>
    $changed = @()
    foreach ($svc in 'storahci', 'stornvme', 'msahci', 'pciide', 'intelide', 'iaStorV', 'iaStorAVC') {
        $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc"
        if (-not (Test-Path $k)) { continue }
        $start = (Get-ItemProperty $k -ErrorAction SilentlyContinue).Start
        if ($null -ne $start -and $start -ne 0) {
            Set-ItemProperty -Path $k -Name Start -Value 0 -Type DWord -ErrorAction SilentlyContinue
            $sub = "$k\StartOverride"
            if (Test-Path $sub) { Remove-Item $sub -Recurse -Force -ErrorAction SilentlyContinue }
            $changed += $svc
        }
    }
    if ($changed.Count) { Write-WSLog ("Drivers gen$([char]0x00E9)ricos de disco ligados na inicializa$([char]0x00E7)$([char]0x00E3)o: {0}" -f ($changed -join ', ')) -Level OK }
    return $changed
}

function New-WSShadowCopy {
    <#
    .SYNOPSIS
        Cria uma copia de sombra (VSS) do disco do sistema e devolve Id e caminho de acesso.
    #>
    param([string]$Volume = "$env:SystemDrive\", [Parameter(Mandatory)][string]$Link)
    $r = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{ Volume = $Volume; Context = 'ClientAccessible' } -ErrorAction Stop
    if ($r.ReturnValue -ne 0) { throw "N$([char]0x00E3)o foi poss$([char]0x00ED)vel criar a c$([char]0x00F3)pia de sombra do disco (c$([char]0x00F3)digo $($r.ReturnValue)). Verifique se o servi$([char]0x00E7)o C$([char]0x00F3)pias de Sombra de Volume est$([char]0x00E1) ativo." }
    $sc = Get-CimInstance Win32_ShadowCopy | Where-Object { $_.ID -eq $r.ShadowID }
    if (Test-Path $Link) { cmd /d /c "rmdir `"$Link`"" 2>&1 | Out-Null }
    cmd /d /c "mklink /d `"$Link`" `"$($sc.DeviceObject)\`"" 2>&1 | Out-Null
    if (-not (Test-Path $Link)) { throw "N$([char]0x00E3)o foi poss$([char]0x00ED)vel abrir a c$([char]0x00F3)pia de sombra." }
    return [pscustomobject]@{ Id = $r.ShadowID; Device = $sc.DeviceObject; Path = $Link }
}

function Remove-WSShadowCopy {
    param($Shadow)
    if (-not $Shadow) { return }
    if ($Shadow.Path -and (Test-Path $Shadow.Path)) { cmd /d /c "rmdir `"$($Shadow.Path)`"" 2>&1 | Out-Null }
    Get-CimInstance Win32_ShadowCopy | Where-Object { $_.ID -eq $Shadow.Id } | Remove-CimInstance -ErrorAction SilentlyContinue
}

function Get-WSCloneRestoreCmd {
    <#
    .SYNOPSIS
        Script de restauracao manual (roda no prompt do instalador, Shift+F10). Detecta BIOS/UEFI.
    #>
    @'
@echo off
setlocal enabledelayedexpansion
title WINSPEED - restaurar clone do Windows
set SRC=
for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%L:\RESTAURAR-CLONE.cmd set "SRC=%%L:"
if "%SRC%"=="" ( echo Midia do WINSPEED nao encontrada. & pause & exit /b 1 )
set IMG=%SRC%\sources\install.wim
set SWM=
if not exist "%IMG%" set "IMG=%SRC%\sources\install.swm"
if not exist "%SRC%\sources\install.wim" set "SWM=/SWMFile:%SRC%\sources\install*.swm"
wpeutil UpdateBootInfo >nul 2>&1
set FW=1
for /f "tokens=3" %%A in ('reg query HKLM\System\CurrentControlSet\Control /v PEFirmwareType 2^>nul ^| find "PEFirmwareType"') do set FW=%%A
if "%FW%"=="0x2" ( set MODO=UEFI-GPT ) else ( set MODO=BIOS-MBR )
echo.
echo Clone em %IMG%   Modo de inicio detectado: %MODO%
echo.
echo list disk > %TEMP%\ws-l.txt
diskpart /s %TEMP%\ws-l.txt
echo.
set /p N=Numero do disco que vai RECEBER o Windows (sera APAGADO): 
if "%N%"=="" exit /b 1
set /p OK=Digite APAGAR para apagar o disco %N% e continuar: 
if /i not "%OK%"=="APAGAR" ( echo Cancelado. & pause & exit /b 1 )
if "%MODO%"=="UEFI-GPT" (
  ( echo select disk %N%& echo clean& echo convert gpt& echo create partition efi size=300& echo format quick fs=fat32 label=System& echo assign letter=S& echo create partition msr size=16& echo create partition primary& echo format quick fs=ntfs label=Windows& echo assign letter=W ) > %TEMP%\ws-d.txt
) else (
  ( echo select disk %N%& echo clean& echo convert mbr& echo create partition primary size=500& echo format quick fs=ntfs label=System& echo active& echo assign letter=S& echo create partition primary& echo format quick fs=ntfs label=Windows& echo assign letter=W ) > %TEMP%\ws-d.txt
)
diskpart /s %TEMP%\ws-d.txt || ( echo Erro no diskpart. & pause & exit /b 1 )
dism /Apply-Image /ImageFile:%IMG% %SWM% /Index:1 /ApplyDir:W:\ || ( echo Erro ao aplicar a imagem. & pause & exit /b 1 )
if "%MODO%"=="UEFI-GPT" ( bcdboot W:\Windows /s S: /f UEFI ) else ( bcdboot W:\Windows /s S: /f BIOS & bootsect /nt60 S: /mbr >nul 2>&1 )
echo.
echo Pronto. Retire o pendrive e reinicie (digite: wpeutil reboot).
pause
'@
}

function New-WSCloneIso {
    <#
    .SYNOPSIS
        Captura o Windows deste computador (programas, configuracoes, usuarios e arquivos do C:)
        para um install.wim e monta os arquivos de um instalador usando a ISO oficial so para o boot.
        O sistema atual nao e alterado (a captura vem de uma copia de sombra), exceto os drivers
        genericos de disco quando -PortableStorage for usado.
    #>
    param(
        [Parameter(Mandatory)][string]$Drive,
        [Parameter(Mandatory)][string]$WorkDir,
        [string]$IsoPath,
        [switch]$PortableStorage,
        [switch]$Bypass
    )
    $ErrorActionPreference = 'Continue'
    $est = Get-WSCloneEstimate
    $root = [IO.Path]::GetPathRoot($WorkDir)
    $free = (Get-PSDrive -Name $root.Substring(0, 1)).Free
    if ($free -lt $est.Need) { throw ("Espa$([char]0x00E7)o livre insuficiente em {0}: a c$([char]0x00F3)pia precisa de cerca de {1} (h$([char]0x00E1) {2}). Use outro disco como pasta de trabalho." -f $root, (Format-WSSize $est.Need), (Format-WSSize $free)) }
    $iso = Join-Path $WorkDir 'iso'
    $link = Join-Path $env:SystemDrive 'WINSPEED-Clone\sombra'
    $shadow = $null
    try {
        if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force -ErrorAction Stop }
        New-Item -Path $iso -ItemType Directory -Force | Out-Null
        New-Item -Path (Split-Path $link) -ItemType Directory -Force | Out-Null

        Set-WSStatus -Text "Clone 1/4: copiando os arquivos de boot da ISO" -Percent 5
        Invoke-WSRobocopy -Source "$Drive\" -Destination $iso -Extra @('/XF', 'install.wim', 'install.esd', 'install.swm', 'ei.cfg', 'pid.txt')
        & attrib.exe -r "$iso\*" /s /d 2>&1 | Out-Null
        if ($IsoPath) { Dismount-WSIso -IsoPath $IsoPath }

        if ($PortableStorage) { [void](Enable-WSGenericStorageBoot) }

        Set-WSStatus -Text "Clone 2/4: congelando uma c$([char]0x00F3)pia do disco $env:SystemDrive" -Percent 12
        $shadow = New-WSShadowCopy -Link $link
        Write-WSLog "C$([char]0x00F3)pia de sombra criada: $($shadow.Device)"

        Set-WSStatus -Text ("Clone 3/4: capturando o Windows (cerca de {0}, pode levar de 30 a 90 minutos)" -f (Format-WSSize $est.Used)) -Percent 20
        $cfg = Join-Path $WorkDir 'WimScript.ini'
        [IO.File]::WriteAllText($cfg, (Get-WSCloneCaptureConfig), (New-Object System.Text.UnicodeEncoding($false, $true)))
        $wim = Join-Path $iso 'sources\install.wim'
        $name = "Meu Windows ($env:COMPUTERNAME) " + (Get-Date -Format 'yyyy-MM-dd')
        $flags = if ($est.EditionId) { $est.EditionId } else { 'Professional' }
        $dargs = @('/Capture-Image', "/ImageFile:`"$wim`"", "/CaptureDir:`"$($shadow.Path)`"", "/Name:`"$name`"", "/Description:`"Clone do Windows criado pelo WINSPEED`"", "/Compress:max", "/ConfigFile:`"$cfg`"", "/Flags:$flags", '/CheckIntegrity')
        Write-WSLog "dism $($dargs -join ' ')"
        $p = Invoke-WSProcess -FilePath dism.exe -Arguments $dargs -IdleSeconds 0 -Label "O DISM"
        if ($p.ExitCode -ne 0) { throw "O DISM n$([char]0x00E3)o conseguiu capturar o Windows (c$([char]0x00F3)digo $($p.ExitCode)). Veja C:\Windows\Logs\DISM\dism.log." }
        Remove-WSShadowCopy -Shadow $shadow; $shadow = $null

        Set-WSStatus -Text "Clone 4/4: preparando o instalador" -Percent 90
        if ($Bypass) {
            $xml = New-WSAutounattend -Options @{ Bypass = $true } -Arch 'amd64'
            [IO.File]::WriteAllText((Join-Path $iso 'autounattend.xml'), $xml, (New-Object System.Text.UTF8Encoding($false)))
        } else { Remove-Item (Join-Path $iso 'autounattend.xml') -Force -ErrorAction SilentlyContinue }
        [IO.File]::WriteAllText((Join-Path $iso 'RESTAURAR-CLONE.cmd'), (Get-WSCloneRestoreCmd), [Text.Encoding]::ASCII)
        Set-Content -Path (Join-Path $iso 'LEIA-ME-WINSPEED.txt') -Encoding UTF8 -Value @(
            "Clone do Windows de $env:COMPUTERNAME criado em $(Get-Date -Format 'dd/MM/yyyy HH:mm')"
            "Edi$([char]0x00E7)$([char]0x00E3)o: $($est.Name) (build $($est.Build))"
            ""
            "Na instala$([char]0x00E7)$([char]0x00E3)o, escolha o disco de destino. Depois da c$([char]0x00F3)pia o Windows inicia j$([char]0x00E1) com seus"
            "programas, usu$([char]0x00E1)rios e arquivos do disco C:. Outros discos (D:, E:...) n$([char]0x00E3)o fazem parte do clone."
            "Em outro computador, a ativa$([char]0x00E7)$([char]0x00E3)o pode pedir a chave ou a conta Microsoft."
            ""
            "Se o instalador recusar a imagem: na primeira tela aperte Shift+F10 e digite"
            "  D:\RESTAURAR-CLONE.cmd   (troque D: pela letra do pendrive ou do DVD)"
            "O script lista os discos, pede confirma$([char]0x00E7)$([char]0x00E3)o digitada e aplica o clone (BIOS Legacy ou UEFI)."
        )
        Set-WSStatus -Percent 100
        $size = (Get-Item $wim).Length
        Write-WSLog ("Clone capturado: {0}" -f (Format-WSSize $size)) -Level OK
        return [pscustomobject]@{ Folder = $iso; Size = $size; Edition = $name }
    } finally {
        Remove-WSShadowCopy -Shadow $shadow
        # nunca -Recurse aqui: no PS 5.1 isso seguiria o link e entraria na copia de sombra
        if (Test-Path $link) { cmd /d /c "rmdir `"$link`"" 2>&1 | Out-Null }
        Remove-Item (Split-Path $link) -Force -ErrorAction SilentlyContinue
    }
}
