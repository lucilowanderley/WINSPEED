<#
.SYNOPSIS
    Gera o arquivo unico winspeed.ps1 a partir de src/, config/ e xaml/.

.DESCRIPTION
    O resultado e 100% ASCII: assim ele funciona tanto com "irm | iex" quanto
    executado como arquivo no Windows PowerShell 5.1, sem problemas de acentuacao.
      - Textos acentuados em strings com aspas duplas viram $([char]0x00E3)
      - JSON recebe escapes \u00e3 e o XAML recebe entidades &#xE3;
      - Comentarios perdem os acentos

.PARAMETER Version
    Versao a gravar no script (padrao: data no formato aa.MM.dd).

.PARAMETER Run
    Executa o winspeed.ps1 depois de compilar (somente no Windows).
#>
param(
    [string]$Version = (Get-Date -Format 'yy.MM.dd'),
    [switch]$Run
)

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

function Remove-Accents([string]$Text) {
    $normalized = $Text.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $normalized.ToCharArray()) {
        $cat = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($c)
        if ($cat -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        if ([int]$c -gt 127) { [void]$sb.Append('?') } else { [void]$sb.Append($c) }
    }
    return $sb.ToString()
}

function Test-NestedLiteral($Token, [string]$File) {
    if ($Token -is [System.Management.Automation.Language.StringExpandableToken] -and $Token.NestedTokens) {
        foreach ($n in $Token.NestedTokens) {
            if ($n.Kind -in 'StringLiteral', 'HereStringLiteral' -and $n.Text -match '[^\x00-\x7F]') {
                throw "${File}:$($n.Extent.StartLineNumber): texto acentuado entre aspas simples dentro de `$( ). Use aspas duplas."
            }
            Test-NestedLiteral $n $File
        }
    }
}

function ConvertTo-AsciiScript([string]$Code, [string]$File) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count) {
        $msg = ($errors | ForEach-Object { "${File}:$($_.Extent.StartLineNumber): $($_.Message)" }) -join "`n"
        throw "Erros de sintaxe:`n$msg"
    }
    $sb = New-Object System.Text.StringBuilder
    $last = 0
    foreach ($t in $tokens) {
        $text = $t.Extent.Text
        if ($text -notmatch '[^\x00-\x7F]') { continue }
        switch ($t.Kind) {
            { $_ -in 'StringExpandable', 'HereStringExpandable' } {
                Test-NestedLiteral $t $File
                $new = [regex]::Replace($text, '[^\x00-\x7F]', { param($m) '$([char]0x{0:X4})' -f [int][char]$m.Value })
            }
            'Comment' { $new = Remove-Accents $text }
            default {
                throw "${File}:$($t.Extent.StartLineNumber): caractere nao ASCII fora de string com aspas duplas ($($t.Kind)): $text"
            }
        }
        [void]$sb.Append($Code.Substring($last, $t.Extent.StartOffset - $last))
        [void]$sb.Append($new)
        $last = $t.Extent.EndOffset
    }
    [void]$sb.Append($Code.Substring($last))
    return $sb.ToString()
}

function ConvertTo-AsciiJson([string]$Json) {
    return [regex]::Replace($Json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

function ConvertTo-AsciiXml([string]$Xml) {
    return [regex]::Replace($Xml, '[^\x00-\x7F]', { param($m) '&#x{0:X};' -f [int][char]$m.Value })
}

function Read-Utf8([string]$Path) { return [IO.File]::ReadAllText((Resolve-Path $Path), [Text.Encoding]::UTF8) }

$nl = "`r`n"
$parts = New-Object System.Collections.Generic.List[string]

# 1. Inicio (parametros, elevacao, estado compartilhado)
$start = (Read-Utf8 'src/start.ps1').Replace('#{versao}', $Version)
$parts.Add((ConvertTo-AsciiScript $start 'src/start.ps1'))

# 2. Funcoes e interface
foreach ($file in @(Get-ChildItem 'src/functions', 'src/ui' -Filter *.ps1 -File | Sort-Object { $_.Directory.Name -eq 'ui' }, Name)) {
    $rel = Resolve-Path -Relative $file.FullName
    $parts.Add("#region $($file.Name)$nl" + (ConvertTo-AsciiScript (Read-Utf8 $file.FullName) $rel) + "$nl#endregion")
}

# 3. Configuracoes JSON
foreach ($file in @(Get-ChildItem 'config' -Filter *.json -File | Sort-Object Name)) {
    $json = Read-Utf8 $file.FullName
    $null = $json | ConvertFrom-Json   # valida
    $json = ConvertTo-AsciiJson $json.Trim()
    if ($json -match "(?m)^'@") { throw "$($file.Name) contem a sequencia '@ no inicio de uma linha." }
    $parts.Add("`$sync.configs.$($file.BaseName) = @'$nl$json$nl'@ | ConvertFrom-Json")
}

# 4. Interface (XAML)
$xaml = ConvertTo-AsciiXml (Read-Utf8 'xaml/MainWindow.xaml').Trim()
[xml]$null = $xaml   # valida
$parts.Add("`$inputXML = @'$nl$xaml$nl'@")

# 5. Ponto de entrada
$parts.Add((ConvertTo-AsciiScript (Read-Utf8 'src/main.ps1') 'src/main.ps1'))

$script = ($parts -join "$nl$nl") -replace "(?<!`r)`n", "`r`n"

# Verificacoes finais
if ($script -match '[^\x00-\x7F]') { throw 'O script gerado contem caracteres nao ASCII.' }
$tokens = $null; $errors = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($script, [ref]$tokens, [ref]$errors)
if ($errors -and $errors.Count) { throw "O script gerado tem erros de sintaxe: $($errors[0].Message) (linha $($errors[0].Extent.StartLineNumber))" }

[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'winspeed.ps1'), $script, (New-Object System.Text.ASCIIEncoding))
$size = [Math]::Round((Get-Item 'winspeed.ps1').Length / 1KB)
Write-Host "winspeed.ps1 gerado (versao $Version, $size KB)." -ForegroundColor Green

# 6. Modulos opcionais (baixados so quando usados; ficam fora do winspeed.ps1)
New-Item -Path (Join-Path $PSScriptRoot 'modulos') -ItemType Directory -Force | Out-Null
foreach ($file in @(Get-ChildItem 'src/modules' -Filter *.ps1 -File)) {
    $m = (ConvertTo-AsciiScript (Read-Utf8 $file.FullName) "src/modules/$($file.Name)") -replace "(?<!`r)`n", "`r`n"
    if ($m -match '[^\x00-\x7F]') { throw "Modulo $($file.Name) com caracteres nao ASCII." }
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot "modulos\$($file.Name)"), $m, (New-Object System.Text.ASCIIEncoding))
    Write-Host "modulos/$($file.Name) gerado." -ForegroundColor Green
}

if ($Run) { & (Join-Path $PSScriptRoot 'winspeed.ps1') }
