<#
    Modulo "Exclusoes do Windows Defender" do WINSPEED.
    Fica fora do winspeed.ps1 e so e baixado quando a pessoa abre essa funcao.
    So mostra, adiciona ou remove o que a pessoa escolher na tela: o WINSPEED nunca
    cria exclusoes sozinho.
#>

$WSExclusionKinds = @{
    Path      = @{ Property = 'ExclusionPath'; Policy = 'Paths' }
    Extension = @{ Property = 'ExclusionExtension'; Policy = 'Extensions' }
    Process   = @{ Property = 'ExclusionProcess'; Policy = 'Processes' }
}

function Format-WSExclusion {
    <#
    .SYNOPSIS
        Padroniza o valor: extensao sem ponto e em minusculas; caminho sem aspas nem barra no fim.
    #>
    param([Parameter(Mandatory)][string]$Kind, [string]$Value)
    $v = "$Value".Trim().Trim('"').Trim()
    if ($Kind -eq 'Extension') { return ($v -replace '^\*?\.', '').ToLowerInvariant() }
    $v = $v.Replace('/', '\')
    if ($v.Length -gt 3) { $v = $v.TrimEnd('\') }
    if ($v -match '^[A-Za-z]:$') { $v += '\' }
    return $v
}

function Test-WSExclusionValue {
    <#
    .SYNOPSIS
        Devolve o motivo pelo qual o valor (ja padronizado) nao e valido, ou $null se estiver certo.
    #>
    param([Parameter(Mandatory)][string]$Kind, [string]$Value)
    if (-not $Value) { return "Informe o que deve ser ignorado." }
    if ($Kind -eq 'Extension') {
        if ($Value -notmatch '^[\w\-*?]+(\.[\w\-*?]+)*$') { return "Digite só a extensão, como iso ou vhdx." }
        return $null
    }
    if ($Value -match '["<>|]') { return "O caminho tem símbolos que o Windows não aceita." }
    if ($Kind -eq 'Path' -and $Value -notmatch '^([A-Za-z]:\\|\\\\[^\\]+\\|%[^%]+%)') { return "Use o caminho completo, como D:\Jogos." }
    return $null
}

function Get-WSExclusionRisk {
    <#
    .SYNOPSIS
        Devolve por que a exclusao e arriscada (pasta ampla demais, tipo de arquivo usado por virus...) ou $null.
    #>
    param([Parameter(Mandatory)][string]$Kind, [string]$Value)
    $v = (Format-WSExclusion -Kind $Kind -Value ([Environment]::ExpandEnvironmentVariables("$Value"))).ToLowerInvariant()
    if ($Kind -eq 'Extension') {
        if ($v -match '[*?]') { return "vale para muitos tipos de arquivo ao mesmo tempo" }
        $programs = 'exe', 'dll', 'sys', 'com', 'scr', 'cpl', 'bat', 'cmd', 'ps1', 'psm1', 'vbs', 'vbe', 'js', 'jse', 'wsf', 'hta', 'msi', 'msix', 'appx', 'jar', 'lnk', 'reg', 'py'
        if ($programs -contains $v) { return "arquivos .$v podem executar código, e é nesse tipo de arquivo que os vírus costumam vir" }
        $carriers = 'zip', 'rar', '7z', 'cab', 'iso', 'img', 'doc', 'docm', 'xls', 'xlsm', 'ppt', 'pptm', 'pdf', 'one'
        if ($carriers -contains $v) { return "arquivos .$v são muito usados para esconder vírus em downloads e e-mails" }
        return $null
    }
    $windir = "$env:WINDIR".ToLowerInvariant()
    if ($Kind -eq 'Process') {
        $leaf = ($v -split '\\')[-1]
        if ($leaf -match '^[*?.]+(exe)?$') { return "vale para qualquer programa" }
        $common = 'powershell', 'powershell_ise', 'pwsh', 'cmd', 'wscript', 'cscript', 'mshta', 'rundll32', 'regsvr32', 'svchost', 'explorer', 'msiexec', 'wmic', 'conhost', 'python', 'pythonw', 'java', 'javaw', 'node', 'chrome', 'msedge', 'firefox', 'brave', 'opera', 'winword', 'excel', 'powerpnt', 'outlook'
        if ($common -contains ($leaf -replace '\.exe$', '')) { return "vírus costumam agir por meio do $leaf, e tudo o que ele abrir deixaria de ser verificado" }
        if ($v.StartsWith("$windir\")) { return "é um programa do próprio Windows" }
        return $null
    }
    if ($v -match '^[*?]' -or $v -match '^[a-z]:\\?$' -or $v -match '^[a-z]:\\[^\\]*[*?][^\\]*$') { return "deixa a unidade inteira sem verificação" }
    if ($v -eq $windir -or $v.StartsWith("$windir\")) { return "faz parte da pasta do Windows" }
    if ($v -match '\\\*\.(exe|dll|sys|scr|bat|cmd|ps1|vbs|js|msi|\*)$') { return "deixa programas dessa pasta sem verificação" }
    $wide = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:PUBLIC) | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() }
    $base = $v -replace '\\\*$', ''
    if ($wide -contains $base) { return "é uma pasta ampla demais, com muitos programas dentro" }
    if ($base -match '^[a-z]:\\users(\\[^\\]+)?$') { return "inclui todos os arquivos do usuário" }
    if ($base -match '^[a-z]:\\users\\[^\\]+\\(downloads|desktop|documents|onedrive)$') { return "é onde chegam os arquivos baixados e recebidos" }
    if ($base -match '^[a-z]:\\users\\[^\\]+\\appdata(\\(local|locallow|roaming))?$' -or $base -match '\\appdata\\local\\temp(\\.*)?$' -or $base -match '^[a-z]:\\(temp|tmp)$') { return "é um dos lugares onde os vírus mais se instalam" }
    return $null
}

function Get-WSDefenderExclusions {
    <#
    .SYNOPSIS
        Situacao do Defender e lista das exclusoes atuais (pastas, arquivos, extensoes e programas).
    .OUTPUTS
        Objeto com Available, Active, OtherAV, Message e Items (Kind, Value, Risk, Policy, Missing).
    #>
    $r = [pscustomobject]@{ Available = $false; Active = $false; OtherAV = ''; Message = ''; Items = @() }
    try {
        $av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop |
                Where-Object { $_.displayName -notmatch 'Defender' -and (([int]$_.productState -band 0x1000) -ne 0) })
        $r.OtherAV = (@($av | ForEach-Object { $_.displayName } | Select-Object -Unique) -join ', ')
    } catch { }   # o Windows Server nao tem a Central de Seguranca
    try {
        $st = Get-MpComputerStatus -ErrorAction Stop
        $r.Active = [bool]($st.AntivirusEnabled -and $st.RealTimeProtectionEnabled)
    } catch { }
    try { $pref = Get-MpPreference -ErrorAction Stop }
    catch {
        $r.Message = "O Windows Defender não respondeu ($($_.Exception.Message.Trim()))."
        return $r
    }
    $items = New-Object System.Collections.ArrayList
    foreach ($kind in 'Path', 'Process', 'Extension') {
        $map = $WSExclusionKinds[$kind]
        $policy = @()
        $key = Get-Item -LiteralPath "HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Exclusions\$($map.Policy)" -ErrorAction SilentlyContinue
        if ($key) { $policy = @($key.GetValueNames()) }
        foreach ($value in @($pref.($map.Property) | Where-Object { $_ } | Sort-Object)) {
            if ($value -like 'N/A:*') {
                $r.Message = "Uma política deste computador não deixa ver as exclusões."
                return $r
            }
            $missing = $false
            if ($kind -eq 'Path' -and $value -notmatch '[*?]') {
                $missing = -not (Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($value)) -ErrorAction SilentlyContinue)
            }
            [void]$items.Add([pscustomobject]@{
                    Kind    = $kind
                    Value   = [string]$value
                    Risk    = Get-WSExclusionRisk -Kind $kind -Value $value
                    Policy  = [bool]($policy -contains $value)
                    Missing = $missing
                })
        }
    }
    $r.Available = $true
    $r.Items = $items.ToArray()
    return $r
}

function Find-WSExclusion {
    # Valor exatamente como o Defender guardou, ou $null
    param([string]$Kind, [string]$Value)
    $wanted = Format-WSExclusion -Kind $Kind -Value $Value
    $current = @((Get-MpPreference -ErrorAction Stop).($WSExclusionKinds[$Kind].Property) | Where-Object { $_ })
    return ($current | Where-Object { (Format-WSExclusion -Kind $Kind -Value $_) -eq $wanted } | Select-Object -First 1)
}

function Add-WSDefenderExclusion {
    param([Parameter(Mandatory)][ValidateSet('Path', 'Extension', 'Process')][string]$Kind, [Parameter(Mandatory)][string]$Value)
    $v = Format-WSExclusion -Kind $Kind -Value $Value
    $problem = Test-WSExclusionValue -Kind $Kind -Value $v
    if ($problem) { throw $problem }
    if (Find-WSExclusion -Kind $Kind -Value $v) { Write-WSLog "Já estava nas exclusões do Defender: $v"; return }
    $p = @{ $WSExclusionKinds[$Kind].Property = $v; ErrorAction = 'Stop' }
    Add-MpPreference @p
    # O Defender pode recusar em silencio (politica da empresa), por isso a conferencia
    if (-not (Find-WSExclusion -Kind $Kind -Value $v)) { throw "O Windows não aceitou a exclusão. Uma política deste computador pode estar bloqueando a mudança." }
    Write-WSLog "Exclusão do Defender adicionada: $v" -Level OK
}

function Remove-WSDefenderExclusion {
    param([Parameter(Mandatory)][ValidateSet('Path', 'Extension', 'Process')][string]$Kind, [Parameter(Mandatory)][string]$Value)
    $stored = Find-WSExclusion -Kind $Kind -Value $Value
    if (-not $stored) { Write-WSLog "Não estava mais nas exclusões do Defender: $Value"; return }
    $p = @{ $WSExclusionKinds[$Kind].Property = $stored; ErrorAction = 'Stop' }
    Remove-MpPreference @p
    if (Find-WSExclusion -Kind $Kind -Value $Value) { throw "O Windows não removeu a exclusão. Ela pode ter sido definida por uma política deste computador." }
    Write-WSLog "Exclusão do Defender removida: $stored" -Level OK
}
