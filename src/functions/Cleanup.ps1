# ============================================================================
#  Limpeza de disco e gerenciador de inicializacao
# ============================================================================

function Get-WSCleanupTargets {
    $la = $env:LOCALAPPDATA
    $win = $env:windir
    return @(
        [pscustomobject]@{ Key = 'TempUser'; Name = "Temporários do usuário"; Description = "Arquivos da pasta TEMP da sua conta."; Default = $true; Paths = @("$env:TEMP\*") },
        [pscustomobject]@{ Key = 'TempWindows'; Name = "Temporários do Windows"; Description = "Arquivos da pasta Windows\Temp."; Default = $true; Paths = @("$win\Temp\*") },
        [pscustomobject]@{ Key = 'RecycleBin'; Name = "Lixeira"; Description = "Esvazia a lixeira de todas as unidades."; Default = $true; Paths = @(); Special = 'RecycleBin' },
        [pscustomobject]@{ Key = 'WUCache'; Name = "Downloads do Windows Update"; Description = "Atualizações já instaladas que ficaram no cache."; Default = $true; Paths = @("$win\SoftwareDistribution\Download\*"); Special = 'WUCache' },
        [pscustomobject]@{ Key = 'DeliveryOpt'; Name = "Cache da Otimização de Entrega"; Description = "Arquivos de atualização compartilhados com outros PCs."; Default = $true; Paths = @("$win\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache\*"); Special = 'DeliveryOpt' },
        [pscustomobject]@{ Key = 'Thumbnails'; Name = "Cache de miniaturas"; Description = "Miniaturas de imagens e vídeos. São recriadas automaticamente."; Default = $true; Paths = @("$la\Microsoft\Windows\Explorer\thumbcache_*.db", "$la\Microsoft\Windows\Explorer\iconcache_*.db") },
        [pscustomobject]@{ Key = 'ErrorReports'; Name = "Relatórios de erro"; Description = "Relatórios de travamentos do Windows."; Default = $true; Paths = @("$env:ProgramData\Microsoft\Windows\WER\ReportArchive\*", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue\*", "$la\CrashDumps\*") },
        [pscustomobject]@{ Key = 'Dumps'; Name = "Despejos de memória"; Description = "Arquivos de tela azul (MEMORY.DMP e minidumps)."; Default = $false; Paths = @("$win\MEMORY.DMP", "$win\Minidump\*", "$win\LiveKernelReports\*.dmp") },
        [pscustomobject]@{ Key = 'Logs'; Name = "Logs do sistema"; Description = "Logs antigos do CBS, DISM e da instalação do Windows."; Default = $false; Paths = @("$win\Logs\CBS\*.log", "$win\Logs\CBS\*.cab", "$win\Logs\DISM\*.log", "$win\Panther\*.log") },
        [pscustomobject]@{ Key = 'Prefetch'; Name = "Prefetch"; Description = "Cache de inicialização de programas. O Windows recria; o primeiro uso fica um pouco mais lento."; Default = $false; Paths = @("$win\Prefetch\*") },
        [pscustomobject]@{ Key = 'ShaderCache'; Name = "Cache de shaders (DirectX, NVIDIA, AMD)"; Description = "Útil se jogos apresentam travadinhas após atualizar o driver. É recriado ao jogar."; Default = $false; Paths = @("$la\D3DSCache\*", "$la\NVIDIA\DXCache\*", "$la\NVIDIA\GLCache\*", "$la\AMD\DxCache\*", "$la\AMD\GLCache\*", "$la\AMD\DxcCache\*") },
        [pscustomobject]@{ Key = 'Chrome'; Name = "Cache do Google Chrome"; Description = "Não apaga senhas, histórico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\Google\Chrome\User Data\*\Cache\Cache_Data\*", "$la\Google\Chrome\User Data\*\Code Cache\*", "$la\Google\Chrome\User Data\*\GPUCache\*") },
        [pscustomobject]@{ Key = 'Edge'; Name = "Cache do Microsoft Edge"; Description = "Não apaga senhas, histórico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\Microsoft\Edge\User Data\*\Cache\Cache_Data\*", "$la\Microsoft\Edge\User Data\*\Code Cache\*", "$la\Microsoft\Edge\User Data\*\GPUCache\*") },
        [pscustomobject]@{ Key = 'Brave'; Name = "Cache do Brave"; Description = "Não apaga senhas, histórico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\BraveSoftware\Brave-Browser\User Data\*\Cache\Cache_Data\*", "$la\BraveSoftware\Brave-Browser\User Data\*\Code Cache\*") },
        [pscustomobject]@{ Key = 'Firefox'; Name = "Cache do Firefox"; Description = "Não apaga senhas, histórico nem favoritos. Feche o navegador antes."; Default = $false; Paths = @("$la\Mozilla\Firefox\Profiles\*\cache2\*") },
        [pscustomobject]@{ Key = 'Discord'; Name = "Cache do Discord"; Description = "Imagens e arquivos em cache do Discord."; Default = $false; Paths = @("$env:APPDATA\discord\Cache\Cache_Data\*", "$env:APPDATA\discord\Code Cache\*", "$env:APPDATA\discord\GPUCache\*") },
        [pscustomobject]@{ Key = 'WinSxS'; Name = "Limpeza de componentes do Windows (WinSxS)"; Description = "Remove versões antigas de componentes com o DISM. Demora alguns minutos e o tamanho não é estimado."; Default = $false; Paths = @(); Special = 'WinSxS' },
        [pscustomobject]@{ Key = 'WindowsOld'; Name = "Instalação anterior do Windows (Windows.old)"; Description = "Libera muito espaço, mas impede voltar para a versão anterior do Windows."; Default = $false; Paths = @("$env:SystemDrive\Windows.old"); Special = 'WindowsOld' }
    )
}

function Get-WSPathSize {
    param([string[]]$Paths)
    $total = 0L
    foreach ($p in $Paths) {
        if (-not $p) { continue }
        try {
            $items = Get-Item -Path $p -Force -ErrorAction SilentlyContinue
            foreach ($item in $items) {
                if ($item.PSIsContainer) {
                    $sum = (Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                    if ($sum) { $total += $sum }
                } else {
                    $total += $item.Length
                }
            }
        } catch { }
    }
    return $total
}

function Get-WSRecycleBinDrives {
    # Unidades locais prontas (ignora rede, CD e unidades sem midia)
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        if ($d.DriveType -in 'Fixed', 'Removable' -and $d.IsReady) { $d.RootDirectory.FullName }
    }
}

function Get-WSRecycleBinSize {
    param([switch]$PerDrive)
    $total = 0L
    $per = [ordered]@{}
    foreach ($root in (Get-WSRecycleBinDrives)) {
        $bin = Join-Path $root '$Recycle.Bin'
        if (-not (Test-Path -LiteralPath $bin)) { continue }
        $sum = (Get-ChildItem -LiteralPath $bin -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | Measure-Object -Property Length -Sum).Sum
        if ($sum) { $total += $sum; $per[$root.TrimEnd('\')] = [int64]$sum }
    }
    if ($PerDrive) { return $per }
    return $total
}

function Clear-WSRecycleBin {
    <#
    .SYNOPSIS
        Esvazia a lixeira de todas as unidades e de todas as contas.
        1) API do Windows (SHEmptyRecycleBin); 2) apaga o que sobrou com rd/del usando
        caminhos \\?\ (aceitam mais de 260 caracteres, comuns em pastas como node_modules)
        depois de tirar os atributos somente leitura/sistema.
    #>
    $ErrorActionPreference = 'Continue'
    try {
        if (-not ([System.Management.Automation.PSTypeName]'WSNative.RecycleBin').Type) {
            Add-Type -Namespace WSNative -Name RecycleBin -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SHEmptyRecycleBin(IntPtr hwnd, string pszRootPath, uint dwFlags);'
        }
        # 1 = sem confirmacao, 2 = sem barra de progresso, 4 = sem som
        $hr = [WSNative.RecycleBin]::SHEmptyRecycleBin([IntPtr]::Zero, $null, 7)
        if ($hr -ne 0 -and $hr -ne -2147418113) { Write-WSLog ("API da lixeira devolveu 0x{0:X8}" -f $hr) }
    } catch {
        Write-WSLog "API da lixeira falhou: $($_.Exception.Message)" -Level WARN
    }
    $failed = New-Object System.Collections.Generic.List[string]
    foreach ($root in (Get-WSRecycleBinDrives)) {
        $bin = Join-Path $root '$Recycle.Bin'
        if (-not (Test-Path -LiteralPath $bin)) { continue }
        foreach ($sid in (Get-ChildItem -LiteralPath $bin -Force -Directory -ErrorAction SilentlyContinue)) {
            foreach ($item in (Get-ChildItem -LiteralPath $sid.FullName -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) {
                $long = '\\?\' + $item.FullName
                if ($item.PSIsContainer) {
                    & cmd.exe /c "attrib -r -s -h `"$($item.FullName)\*`" /s /d >nul 2>&1 & rd /s /q `"$long`"" 2>&1 | Out-Null
                } else {
                    & cmd.exe /c "attrib -r -s -h `"$($item.FullName)`" >nul 2>&1 & del /f /a /q `"$long`"" 2>&1 | Out-Null
                }
                if (Test-Path -LiteralPath $item.FullName) {
                    try { Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop } catch { }
                }
                if (Test-Path -LiteralPath $item.FullName) { $failed.Add($item.FullName) }
            }
        }
    }
    if ($failed.Count -gt 0) {
        Write-WSLog "Lixeira: $($failed.Count) item(ns) não puderam ser apagados (em uso, sem permissão ou disco com erro). Exemplos:" -Level WARN
        foreach ($f in ($failed | Select-Object -First 5)) { Write-WSLog "  $f" -Level WARN }
    }
    $left = Get-WSRecycleBinSize -PerDrive
    foreach ($k in $left.Keys) { Write-WSLog ("Lixeira em {0}: ainda {1}" -f $k, (Format-WSSize $left[$k])) -Level WARN }
}

function Measure-WSCleanup {
    $result = @{}
    $targets = Get-WSCleanupTargets
    $i = 0
    foreach ($t in $targets) {
        $i++
        Set-WSStatus -Text "Analisando: $($t.Name)" -Percent ([int]($i / $targets.Count * 100))
        if ($t.Special -eq 'RecycleBin') { $result[$t.Key] = Get-WSRecycleBinSize }
        elseif ($t.Special -eq 'WinSxS') { $result[$t.Key] = -1 }
        else { $result[$t.Key] = Get-WSPathSize -Paths $t.Paths }
    }
    return $result
}

function Invoke-WSCleanup {
    <#
    .SYNOPSIS
        Limpa os itens escolhidos. Devolve o total liberado ou, com -Detailed,
        um objeto com o total e o tamanho que sobrou em cada item.
    #>
    param([string[]]$Keys, [switch]$Detailed)
    $targets = Get-WSCleanupTargets | Where-Object { $Keys -contains $_.Key }
    $freed = 0L
    $remaining = @{}
    $i = 0
    foreach ($t in $targets) {
        $i++
        Set-WSStatus -Text "Limpando: $($t.Name) ($i de $(@($targets).Count))" -Percent ([int](($i - 1) / [Math]::Max(1, @($targets).Count) * 100))
        Write-WSLog "Limpando: $($t.Name)"
        $before = if ($t.Special -eq 'RecycleBin') { Get-WSRecycleBinSize } elseif ($t.Special -eq 'WinSxS') { 0 } else { Get-WSPathSize -Paths $t.Paths }
        switch ($t.Special) {
            'RecycleBin' { Clear-WSRecycleBin }
            'WUCache' {
                Set-WSServiceState -Name wuauserv, bits -State Stopped
                foreach ($p in $t.Paths) { Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue }
                Set-WSServiceState -Name wuauserv, bits -State Running
            }
            'DeliveryOpt' {
                if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) { Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue }
                foreach ($p in $t.Paths) { Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue }
            }
            'WinSxS' {
                [void](Invoke-WSProcess -FilePath dism.exe -Arguments '/Online', '/Cleanup-Image', '/StartComponentCleanup' -IdleSeconds 0 -Label "A limpeza de componentes (DISM)")
            }
            'WindowsOld' {
                $path = "$env:SystemDrive\Windows.old"
                if (Test-Path $path) {
                    # A resposta do /D muda com o idioma do Windows (S em portugues, Y em ingles)
                    foreach ($yes in 'S', 'Y') { takeown.exe /F $path /R /A /D $yes 2>&1 | Out-Null; if ($LASTEXITCODE -eq 0) { break } }
                    icacls.exe $path /grant '*S-1-5-32-544:F' /T /C /Q 2>&1 | Out-Null
                    Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            default {
                # Preserva os modulos de compatibilidade do PowerShell 7 (remoteIpMoProxy_*) usados pelo Appx
                foreach ($p in $t.Paths) {
                    Get-Item -Path $p -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'remoteIpMoProxy_*' } |
                        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
        $after = if ($t.Special -eq 'RecycleBin') { Get-WSRecycleBinSize } elseif ($t.Special -eq 'WinSxS') { 0 } else { Get-WSPathSize -Paths $t.Paths }
        $diff = [Math]::Max(0.0, [double]$before - [double]$after)   # com 0 inteiro, mais de 2 GB dava erro
        $freed += $diff
        $remaining[$t.Key] = if ($t.Special -eq 'WinSxS') { -1 } else { $after }
        if ($after -gt 1MB) { Write-WSLog ("{0}: {1} ficaram (arquivos em uso ou sem permissão)" -f $t.Name, (Format-WSSize $after)) -Level WARN }
        Write-WSLog ("{0}: {1} liberados" -f $t.Name, (Format-WSSize $diff)) -Level OK
    }
    Write-WSLog ("Limpeza concluída: {0} liberados no total." -f (Format-WSSize $freed)) -Level OK
    if ($Detailed) {
        $r = New-Object PSObject
        $r | Add-Member -NotePropertyName CleanupFreed -NotePropertyValue $freed
        $r | Add-Member -NotePropertyName Remaining -NotePropertyValue $remaining
        return $r
    }
    return $freed
}

# ---------------------------------------------------------------------------
#  Programas de inicializacao
# ---------------------------------------------------------------------------

function Get-WSStartupSources {
    $approvedHKCU = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $approvedHKLM = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    return @(
        @{ Type = 'Registry'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = "$approvedHKCU\Run"; Label = "Usuário atual" },
        @{ Type = 'Registry'; Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = "$approvedHKLM\Run"; Label = "Todos os usuários" },
        @{ Type = 'Registry'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = "$approvedHKLM\Run32"; Label = "Todos os usuários (32 bits)" },
        @{ Type = 'Folder'; Path = [Environment]::GetFolderPath('Startup'); Approved = "$approvedHKCU\StartupFolder"; Label = "Pasta Inicializar (usuário)" },
        @{ Type = 'Folder'; Path = [Environment]::GetFolderPath('CommonStartup'); Approved = "$approvedHKLM\StartupFolder"; Label = "Pasta Inicializar (todos)" }
    )
}

function Get-WSStartupItems {
    $items = New-Object System.Collections.ArrayList
    foreach ($src in Get-WSStartupSources) {
        $entries = @()
        if ($src.Type -eq 'Registry') {
            if (-not (Test-Path $src.Path)) { continue }
            $key = Get-Item -Path $src.Path
            foreach ($name in $key.GetValueNames()) {
                if (-not $name) { continue }
                $entries += [pscustomobject]@{ Name = $name; Command = [string]$key.GetValue($name) }
            }
        } else {
            if (-not $src.Path -or -not (Test-Path -LiteralPath $src.Path)) { continue }
            foreach ($f in Get-ChildItem -LiteralPath $src.Path -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' }) {
                $entries += [pscustomobject]@{ Name = $f.Name; Command = $f.FullName }
            }
        }
        foreach ($e in $entries) {
            $enabled = $true
            $bytes = (Get-ItemProperty -Path $src.Approved -Name $e.Name -ErrorAction SilentlyContinue).($e.Name)
            if ($bytes -is [byte[]] -and $bytes.Length -gt 0) { $enabled = (($bytes[0] -band 1) -eq 0) }
            $display = if ($src.Type -eq 'Folder') { [IO.Path]::GetFileNameWithoutExtension($e.Name) } else { $e.Name }
            [void]$items.Add([pscustomobject]@{
                    Name     = $display
                    Value    = $e.Name
                    Command  = $e.Command
                    Location = $src.Label
                    Approved = $src.Approved
                    Enabled  = $enabled
                })
        }
    }
    return @($items | Sort-Object Name)
}

function Set-WSStartupItem {
    param([string]$Approved, [string]$Value, [bool]$Enabled, [string]$Name)
    if (-not (Test-Path $Approved)) { New-Item -Path $Approved -Force | Out-Null }
    if ($Enabled) {
        $data = [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    } else {
        $data = [byte[]](@(3, 0, 0, 0) + [BitConverter]::GetBytes([DateTime]::Now.ToFileTime()))
    }
    Set-ItemProperty -Path $Approved -Name $Value -Value $data -Type Binary -Force
    $state = if ($Enabled) { 'ativado' } else { 'desativado' }
    Write-WSLog "Inicialização: $Name $state." -Level OK
}
