# WINSPEED - abrir com 1 comando, conferindo a integridade do download
#
#   irm "https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/index.ps1" | iex
#
# Baixa o winspeed.ps1 da release mais nova do GitHub oficial, confere o SHA-256
# publicado junto e abre como administrador. Na segunda vez reaproveita o arquivo
# ja baixado se ele ainda for o da versao mais nova.
# Opcoes (antes do comando):  $env:WS_SIMULAR=1  (so mostra o que faria)
#                             $env:WS_CONFIG='C:\caminho\selecao.json'  (abre ja com uma selecao)
& {
    $Simular = [bool]$env:WS_SIMULAR
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $Repo = 'lucilowanderley/WINSPEED'
    $Nome = 'winspeed.ps1'
    $Pasta = Join-Path $env:LOCALAPPDATA 'WINSPEED\download'
    $Arq = Join-Path $Pasta $Nome
    $Agente = @{ 'User-Agent' = 'WINSPEED-iniciador' }

    function Linha($t, $c = 'Gray') { Write-Host $t -ForegroundColor $c }
    Write-Host ''
    Linha '  WINSPEED' Cyan
    Linha '  Otimizador do Windows em portugues' Cyan
    Write-Host ''

    try {
        if ([Environment]::OSVersion.Version.Major -lt 10) {
            Linha '  O WINSPEED funciona no Windows 10 e 11.' Yellow; return
        }

        Linha '  Procurando a versao mais nova...'
        $url = $null; $hashEsperado = $null; $versao = 'main'
        try {
            $rel = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" -Headers $Agente
            $versao = $rel.tag_name
            $ativo = $rel.assets | Where-Object { $_.name -eq $Nome } | Select-Object -First 1
            $ativoHash = $rel.assets | Where-Object { $_.name -eq "$Nome.sha256" } | Select-Object -First 1
            if ($ativo) { $url = $ativo.browser_download_url }
            if ($ativoHash) {
                $texto = [string](Invoke-RestMethod $ativoHash.browser_download_url -Headers $Agente)
                $hashEsperado = ($texto.Trim() -split '\s+')[0].ToUpper()
            }
        } catch {
            Linha '  Nao consegui consultar as releases. Usando a versao do branch main.' Yellow
        }
        if (-not $url) { $url = "https://raw.githubusercontent.com/$Repo/main/$Nome" }
        Linha "  Versao $versao" Green

        if ($Simular) {
            Linha "  [simulacao] baixaria $url para $Arq" Yellow
            Linha "  [simulacao] SHA-256 esperado: $hashEsperado" Yellow
            return
        }

        New-Item -ItemType Directory -Force $Pasta | Out-Null
        $precisa = $true
        if ((Test-Path $Arq) -and $hashEsperado) {
            $precisa = ((Get-FileHash $Arq -Algorithm SHA256).Hash -ne $hashEsperado)
            if (-not $precisa) { Linha '  Ja esta baixado e atualizado.' Green }
        }
        if ($precisa) {
            Linha '  Baixando...'
            $tmp = "$Arq.baixando"
            try { Start-BitsTransfer -Source $url -Destination $tmp -DisplayName 'WINSPEED' -Description "Baixando $versao" -ErrorAction Stop }
            catch { (New-Object Net.WebClient).DownloadFile($url, $tmp) }
            if ($hashEsperado) {
                $h = (Get-FileHash $tmp -Algorithm SHA256).Hash
                if ($h -ne $hashEsperado) {
                    Remove-Item $tmp -Force
                    throw 'o arquivo baixado nao confere com o oficial (SHA-256 diferente). Nada foi aberto.'
                }
                Linha '  Arquivo conferido com o SHA-256 oficial.' Green
            } else {
                Linha '  Esta versao nao tem SHA-256 publicado; o arquivo nao foi conferido.' Yellow
            }
            Move-Item $tmp $Arq -Force
        }

        $argumentos = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Arq`"")
        if ($env:WS_CONFIG) { $argumentos += @('-Config', "`"$env:WS_CONFIG`"") }
        Linha '  Abrindo o WINSPEED... (clique em "Sim" no aviso do Windows)' Cyan
        try { Start-Process -FilePath 'powershell.exe' -ArgumentList $argumentos -Verb RunAs -WindowStyle Minimized -ErrorAction Stop }
        catch { Linha '  O Windows nao deu permissao de administrador (clicou em Nao?). Rode o comando de novo e clique em Sim.' Yellow; return }
        Write-Host ''
    } catch {
        Linha "  Nao deu certo: $($_.Exception.Message)" Red
        Linha "  Alternativa: irm `"https://raw.githubusercontent.com/$Repo/main/$Nome`" | iex" Yellow
    }
}
