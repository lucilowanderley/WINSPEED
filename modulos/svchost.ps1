# ============================================================================
#  WINSPEED - Analise do svchost.exe (somente leitura: nao encerra nem apaga nada)
# ============================================================================

function Get-WSFileTrust {
    <#
    .SYNOPSIS
        Assinatura digital de um arquivo. State: microsoft, signed (outro fabricante), unsigned,
        tampered (alterado depois de assinado), untrusted (certificado nao confiavel) ou missing.
    #>
    param([string]$Path, [hashtable]$Cache = @{})
    $key = $Path.ToLowerInvariant()
    if ($Cache.ContainsKey($key)) { return $Cache[$key] }
    $state = 'missing'; $signer = ''
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $sig = $null
        try { $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop } catch { }
        $subject = if ($sig -and $sig.SignerCertificate) { [string]$sig.SignerCertificate.Subject } else { '' }
        if ($subject -match 'CN="([^"]+)"|CN=([^,]+)') { $signer = "$($Matches[1])$($Matches[2])" }
        $state = switch ([string]$sig.Status) {
            # "Hardware Compatibility" e a assinatura que a Microsoft da a drivers de outros fabricantes
            'Valid' { if ($subject -match 'O=Microsoft Corporation' -and $subject -notmatch 'Hardware Compatibility') { 'microsoft' } else { 'signed' } }
            'HashMismatch' { 'tampered' }
            'NotSigned' { 'unsigned' }
            default { 'untrusted' }
        }
    }
    $Cache[$key] = [pscustomobject]@{ Path = $Path; State = $state; Signer = $signer }
    return $Cache[$key]
}

function Test-WSUserFolder {
    <#
    .SYNOPSIS
        $true para pastas onde qualquer programa consegue gravar (lugar comum de malware).
    #>
    param([string]$Path)
    return $Path -match '\\(Temp|Tmp|AppData|PerfLogs|\$Recycle\.Bin)\\|\\Users\\|\\ProgramData\\(?!Microsoft\\)'
}

function Get-WSNameDistance {
    <#
    .SYNOPSIS
        Quantas letras trocadas, a mais, a menos ou invertidas separam dois nomes.
    #>
    param([string]$A, [string]$B)
    $A = $A.ToLowerInvariant(); $B = $B.ToLowerInvariant()
    $d = New-Object 'int[,]' ($A.Length + 1), ($B.Length + 1)
    for ($i = 0; $i -le $A.Length; $i++) { $d[$i, 0] = $i }
    for ($j = 0; $j -le $B.Length; $j++) { $d[0, $j] = $j }
    for ($i = 1; $i -le $A.Length; $i++) {
        for ($j = 1; $j -le $B.Length; $j++) {
            # O PowerShell 5.1 nao aceita $d[$x, $y] dentro de [Math]::Min(...)
            $i1 = $i - 1; $j1 = $j - 1
            $del = $d[$i1, $j]; $ins = $d[$i, $j1]; $v = $d[$i1, $j1]
            if ($A[$i1] -ne $B[$j1]) { $v = 1 + (@($del, $ins, $v) | Measure-Object -Minimum).Minimum }
            if ($i -gt 1 -and $j -gt 1 -and $A[$i1] -eq $B[$j - 2] -and $A[$i - 2] -eq $B[$j1]) {
                $i2 = $i - 2; $j2 = $j - 2
                $swap = $d[$i2, $j2] + 1
                if ($swap -lt $v) { $v = $swap }
            }
            $d[$i, $j] = $v
        }
    }
    return $d[$A.Length, $B.Length]
}

function Test-WSSvcHostLookalike {
    <#
    .SYNOPSIS
        $true para nomes que imitam o svchost.exe (scvhost, svch0st, svhost, svchost32...).
    #>
    param([string]$FileName)
    $base = ($FileName -replace '\.exe$', '').Trim()
    if ($FileName -eq 'svchost.exe' -or -not $base) { return $false }
    if ($base -like 'svchost*') { return $true }
    if ([Math]::Abs($base.Length - 7) -gt 1) { return $false }
    return (Get-WSNameDistance $base 'svchost') -le 1
}

function Test-WSSvcHostPath {
    param([string]$Path)
    return $Path -in "$env:SystemRoot\System32\svchost.exe", "$env:SystemRoot\SysWOW64\svchost.exe"
}

function Get-WSServiceDll {
    <#
    .SYNOPSIS
        DLL que o svchost carrega para um servico (vazio se o servico nao declara).
    #>
    param([string]$Name)
    $root = 'HKLM:\SYSTEM\CurrentControlSet\Services'
    $names = @($Name)
    # Servicos por usuario (Nome_1a2b3) usam a DLL do servico modelo (Nome)
    if ($Name -match '^(.+)_[0-9a-fA-F]{4,}$') { $names += $Matches[1] }
    foreach ($n in $names) {
        foreach ($k in "$root\$n\Parameters", "$root\$n") {
            $item = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
            $dll = if ($item) { [string]$item.GetValue('ServiceDll') } else { '' }
            if (-not $dll) { continue }
            $dll = [Environment]::ExpandEnvironmentVariables($dll).Trim().Trim('"') -replace '^\\\?\?\\', '' -replace '^\\SystemRoot\\', "$env:SystemRoot\"
            if ($dll -notmatch '^([A-Za-z]:|\\)\\') { $dll = "$env:SystemRoot\System32\$dll" }
            return $dll
        }
    }
    return ''
}

function Get-WSDllVerdict {
    <#
    .SYNOPSIS
        Transforma a assinatura de uma DLL em nivel (ok, info, warn, bad) e explicacao.
    #>
    param($Trust)
    $user = Test-WSUserFolder $Trust.Path
    switch ($Trust.State) {
        'microsoft' { return @{ State = 'ok'; Why = '' } }
        'signed' {
            if ($user) { return @{ State = 'warn'; Why = "Assinada por $($Trust.Signer), mas fica em uma pasta onde qualquer programa pode gravar." } }
            return @{ State = 'info'; Why = "N$([char]0x00E3)o $([char]0x00E9) da Microsoft. Assinatura v$([char]0x00E1)lida de $($Trust.Signer). Normal se voc$([char]0x00EA) usa um programa ou antiv$([char]0x00ED)rus desse fabricante." }
        }
        'unsigned' {
            if ($user) { return @{ State = 'bad'; Why = "Sem assinatura digital e em uma pasta onde qualquer programa pode gravar." } }
            if ($Trust.Path -like "$env:SystemRoot\assembly\NativeImages_*") { return @{ State = 'info'; Why = "C$([char]0x00F3)pia compilada do .NET, que o pr$([char]0x00F3)prio Windows gera sem assinatura." } }
            return @{ State = 'warn'; Why = "Sem assinatura digital. As DLLs do Windows s$([char]0x00E3)o sempre assinadas." }
        }
        'tampered' { return @{ State = 'bad'; Why = "O arquivo foi alterado depois de assinado." } }
        'untrusted' { return @{ State = 'warn'; Why = "O Windows n$([char]0x00E3)o confia na assinatura deste arquivo." } }
        default { return @{ State = 'info'; Why = "O arquivo n$([char]0x00E3)o existe mais. Costuma ser sobra de um programa desinstalado." } }
    }
}

function Test-WSSvcHostProcess {
    <#
    .SYNOPSIS
        Compara um processo svchost.exe com o comportamento normal. Devolve State e Reasons.
        Campos vazios (processo protegido) nao contam como suspeita.
    #>
    param([string]$Path, [string]$ParentName, [string]$CommandLine, [string]$Trust, [string[]]$Groups = @())
    $bad = @(); $warn = @()
    $isDefender = $ParentName -eq 'MsMpEng.exe'   # o Defender abre svchost.exe por conta propria
    if ($Path) {
        if (-not (Test-WSSvcHostPath $Path)) { $bad += "Est$([char]0x00E1) fora da pasta do Windows. O verdadeiro s$([char]0x00F3) roda de System32 ou SysWOW64." }
        elseif ($Trust -ne 'microsoft') { $bad += "O arquivo n$([char]0x00E3)o tem a assinatura da Microsoft." }
    }
    if (-not $isDefender) {
        if (-not $ParentName) { $warn += "O programa que abriu este processo j$([char]0x00E1) foi fechado. O normal $([char]0x00E9) ele ser aberto pelo services.exe, que nunca fecha." }
        elseif ($ParentName -ne 'services.exe') { $warn += "Foi aberto por $ParentName. O normal $([char]0x00E9) ser aberto pelo services.exe." }
        if ($CommandLine) {
            if ($CommandLine -notmatch '\s-k\s+"?([^\s"]+)') { $bad += "Est$([char]0x00E1) rodando sem o grupo de servi$([char]0x00E7)os (-k), como faz um malware escondido dentro do svchost." }
            elseif ($Groups.Count -and $Groups -notcontains $Matches[1]) { $warn += "O grupo de servi$([char]0x00E7)os '$($Matches[1])' n$([char]0x00E3)o est$([char]0x00E1) registrado no Windows." }
        }
    }
    $state = if ($bad.Count) { 'bad' } elseif ($warn.Count) { 'warn' } else { 'ok' }
    return [pscustomobject]@{ State = $state; Reasons = [string[]]@($bad + $warn) }
}

function Get-WSSvcHostAnalysis {
    <#
    .SYNOPSIS
        Examina os svchost.exe abertos, os imitadores, os servicos que usam o svchost e as DLLs carregadas.
    #>
    $ErrorActionPreference = 'Continue'
    $cache = @{}
    $items = New-Object System.Collections.Generic.List[object]
    function Add-Item([string]$State, [string]$Title, [string]$Detail, [string]$Path, [string]$Trust) {
        $items.Add([pscustomobject]@{ State = $State; Title = $Title; Detail = $Detail; Path = $Path; Trust = $Trust; Sha256 = '' })
    }

    Set-WSStatus -Text "Analisando o svchost: processos" -Percent 2
    $procs = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, ExecutablePath, CommandLine -ErrorAction Stop)
    $byId = @{}; foreach ($p in $procs) { $byId[[int]$p.ProcessId] = $p }
    $services = @(Get-CimInstance Win32_Service -ErrorAction Stop)
    $byPid = @{}; $byName = @{}
    foreach ($s in $services) {
        $byName[$s.Name] = $s
        if ($s.ProcessId) { $byPid[[int]$s.ProcessId] = @($byPid[[int]$s.ProcessId] | Where-Object { $_ }) + $s.Name }
    }
    $groups = @(foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Svchost', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Svchost') {
            $key = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
            if ($key) { $key.GetValueNames(); $key.GetSubKeyNames() }
        })

    # 1. Processos com o nome svchost.exe e imitadores
    $hosts = @($procs | Where-Object { $_.Name -eq 'svchost.exe' })
    $idle = @()
    foreach ($p in $hosts) {
        $parent = $byId[[int]$p.ParentProcessId]
        $trust = if ($p.ExecutablePath) { (Get-WSFileTrust -Path $p.ExecutablePath -Cache $cache).State } else { '' }
        $r = Test-WSSvcHostProcess -Path $p.ExecutablePath -ParentName "$($parent.Name)" -CommandLine $p.CommandLine -Trust $trust -Groups $groups
        if ($r.State -ne 'ok') { Add-Item $r.State "svchost.exe (processo $($p.ProcessId))" ($r.Reasons -join ' ') $p.ExecutablePath $trust }
        elseif ($parent.Name -eq 'services.exe' -and -not $byPid[[int]$p.ProcessId]) { $idle += $p }
    }
    foreach ($p in @($procs | Where-Object { Test-WSSvcHostLookalike $_.Name })) {
        $t = if ($p.ExecutablePath) { Get-WSFileTrust -Path $p.ExecutablePath -Cache $cache } else { $null }
        $signed = $t -and $t.State -in 'microsoft', 'signed'
        $why = "O nome imita o svchost.exe do Windows, truque comum de malware." + $(if ($signed) { " O arquivo $([char]0x00E9) assinado por $($t.Signer)." } else { " O arquivo n$([char]0x00E3)o tem assinatura confi$([char]0x00E1)vel." })
        Add-Item $(if ($signed) { 'warn' } else { 'bad' }) "$($p.Name) (processo $($p.ProcessId))" $why $p.ExecutablePath "$($t.State)"
    }

    # 2. Servicos: le o Registro, que tambem mostra os que se escondem da lista de servicos
    $svcKeys = @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue)
    $dlls = @{}   # dll -> nomes dos servicos
    $svcCount = 0; $i = 0
    foreach ($k in $svcKeys) {
        $i++
        if ($i % 25 -eq 0) { Set-WSStatus -Text "Analisando o svchost: servi$([char]0x00E7)os" -Percent (5 + [int]($i / $svcKeys.Count * 15)) }
        $image = [Environment]::ExpandEnvironmentVariables([string]$k.GetValue('ImagePath'))
        if ($image -notmatch '^\s*"?(.+?\.exe)("|\s|$)') { continue }
        $exe = $Matches[1] -replace '^\\\?\?\\', '' -replace '^\\?SystemRoot\\', "$env:SystemRoot\"
        if ($exe -match '^system32\\') { $exe = "$env:SystemRoot\$exe" }
        $leaf = ($exe -split '\\')[-1]
        $name = $k.PSChildName
        $label = if ($byName[$name].DisplayName) { "$($byName[$name].DisplayName) ($name)" } else { $name }
        if (($leaf -eq 'svchost.exe' -and -not (Test-WSSvcHostPath $exe)) -or (Test-WSSvcHostLookalike $leaf)) {
            Add-Item 'bad' "Servi$([char]0x00E7)o: $label" "O servi$([char]0x00E7)o abre um svchost falso: $exe" $exe (Get-WSFileTrust -Path $exe -Cache $cache).State
            continue
        }
        if ($leaf -ne 'svchost.exe') { continue }
        $svcCount++
        $dll = Get-WSServiceDll -Name $name
        if ($dll) { $dlls[$dll.ToLowerInvariant()] = @{ Path = $dll; Services = @($dlls[$dll.ToLowerInvariant()].Services | Where-Object { $_ }) + $label } }
    }

    # 3. DLLs carregadas agora dentro de cada svchost
    $loaded = @{}   # dll -> numeros dos processos
    $protected = 0; $i = 0
    foreach ($p in $hosts) {
        $i++
        Set-WSStatus -Text "Analisando o svchost: DLLs carregadas" -Percent (20 + [int]($i / $hosts.Count * 15))
        $mods = @()
        try { $mods = @((Get-Process -Id $p.ProcessId -ErrorAction Stop).Modules | ForEach-Object FileName | Where-Object { $_ }) } catch { }
        if (-not $mods.Count) { if (Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue) { $protected++ }; continue }
        foreach ($m in $mods) {
            $mk = $m.ToLowerInvariant()
            if (-not $loaded[$mk]) { $loaded[$mk] = @{ Path = $m; Pids = @() } }
            $loaded[$mk].Pids += [int]$p.ProcessId
        }
    }

    # 4. Assinatura de cada DLL
    $all = @(@($dlls.Keys) + @($loaded.Keys) | Select-Object -Unique)
    $found = New-Object System.Collections.Generic.List[object]
    $unsigned = 0; $i = 0
    foreach ($key in $all) {
        $i++
        if ($i % 10 -eq 0) { Set-WSStatus -Text "Analisando o svchost: assinaturas ($i de $($all.Count))" -Percent (35 + [int]($i / $all.Count * 60)) }
        if ($loaded[$key] -and $loaded[$key].Path -match '\\svchost\.exe$') { continue }
        $file = if ($dlls[$key]) { $dlls[$key].Path } else { $loaded[$key].Path }
        $trust = Get-WSFileTrust -Path $file -Cache $cache
        if ($trust.State -in 'unsigned', 'untrusted') { $unsigned++ }
        $v = Get-WSDllVerdict -Trust $trust
        if ($v.State -eq 'ok') { continue }
        $where = @()
        if ($dlls[$key]) { $where += "Servi$([char]0x00E7)o: " + ($dlls[$key].Services -join ', ') + "." }
        if ($loaded[$key]) {
            $names = @($loaded[$key].Pids | ForEach-Object { $byPid[$_] } | Where-Object { $_ } | Select-Object -Unique)
            $where += "Carregada em $($loaded[$key].Pids.Count) svchost" + $(if ($names.Count) { ' (' + (($names | Select-Object -First 4) -join ', ') + $(if ($names.Count -gt 4) { '...' }) + ')' }) + '.'
        }
        $found.Add(@{ State = $v.State; Title = ($file -split '\\')[-1]; Detail = "$($v.Why) $($where -join ' ')"; Path = $file; Trust = $trust.State })
    }
    # Muitas DLLs "sem assinatura" de uma vez: o catalogo de assinaturas do Windows nao respondeu
    $signaturesOk = -not ($unsigned -gt 20 -and $unsigned -gt $all.Count * 0.2)
    if (-not $signaturesOk) {
        Add-Item 'warn' "Assinaturas n$([char]0x00E3)o conferidas" "O Windows n$([char]0x00E3)o conseguiu confirmar a assinatura de $unsigned arquivos de uma vez. O prov$([char]0x00E1)vel $([char]0x00E9) o servi$([char]0x00E7)o Servi$([char]0x00E7)os de Criptografia parado ou o cat$([char]0x00E1)logo do Windows danificado. Use Recursos e reparos > Verificar e reparar o sistema e analise de novo." '' ''
    }
    foreach ($f in $found) {
        if (-not $signaturesOk -and $f.State -eq 'warn' -and $f.Trust -in 'unsigned', 'untrusted') { continue }
        Add-Item $f.State $f.Title $f.Detail $f.Path $f.Trust
    }

    # 5. svchost sem servico: confere de novo, porque um servico pode estar abrindo ou fechando
    if ($idle.Count) {
        Start-Sleep -Seconds 2
        $busy = @(Get-CimInstance Win32_Service -Property ProcessId -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.ProcessId })
        foreach ($p in $idle) {
            if ([int]$p.ProcessId -in $busy -or -not (Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue)) { continue }
            Add-Item 'warn' "svchost.exe (processo $($p.ProcessId))" "Est$([char]0x00E1) aberto sem nenhum servi$([char]0x00E7)o vis$([char]0x00ED)vel dentro dele. Linha de comando: $($p.CommandLine)" $p.ExecutablePath 'microsoft'
        }
    }

    Set-WSStatus -Text "Analisando o svchost: finalizando" -Percent 97
    foreach ($it in $items) {
        if ($it.Path -and (Test-Path -LiteralPath $it.Path -PathType Leaf)) {
            try { $it.Sha256 = (Get-FileHash -LiteralPath $it.Path -Algorithm SHA256 -ErrorAction Stop).Hash } catch { }
        }
    }
    $order = @{ bad = 0; warn = 1; info = 2 }
    $sorted = @($items | Sort-Object { $order[$_.State] }, Title)
    $bad = @($sorted | Where-Object State -eq 'bad').Count
    $warn = @($sorted | Where-Object State -eq 'warn').Count
    Write-WSLog "svchost: $($hosts.Count) processos, $svcCount servi$([char]0x00E7)os e $($all.Count) arquivos conferidos. Suspeitos: $bad; para conferir: $warn; de outros fabricantes ou sobras: $($sorted.Count - $bad - $warn)." -Level $(if ($bad -or $warn) { 'WARN' } else { 'OK' })
    foreach ($it in $sorted) { if ($it.State -ne 'info') { Write-WSLog "  [$($it.State)] $($it.Title): $($it.Detail) $($it.Path)" -Level WARN } }
    return [pscustomobject]@{
        SvcHostAnalysis = $true; State = $(if ($bad) { 'bad' } elseif ($warn) { 'warn' } else { 'ok' })
        Processes = $hosts.Count; Services = $svcCount; Files = $all.Count; Protected = $protected
        Bad = $bad; Warn = $warn; Items = $sorted; Time = (Get-Date).ToString('dd/MM/yyyy HH:mm')
    }
}
