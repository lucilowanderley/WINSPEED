# ============================================================================
#  Otimizacao da placa de rede e do TCP/IP (com copia de seguranca e desfazer)
# ============================================================================

function Get-WSNetAdapters {
    <#
    .SYNOPSIS
        Placas de rede fisicas, com tipo, velocidade e estado.
    #>
    Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -ne 'Disabled' } | ForEach-Object {
        $wifi = ($_.NdisPhysicalMedium -eq 9) -or ($_.InterfaceDescription -match 'Wi-?Fi|Wireless|802\.11|WLAN')
        [pscustomobject]@{
            Name        = $_.Name
            Description = $_.InterfaceDescription
            Type        = if ($wifi) { 'Wi-Fi' } else { 'Cabo (Ethernet)' }
            Speed       = [string]$_.LinkSpeed
            Status      = if ($_.Status -eq 'Up') { 'Conectada' } else { 'Desconectada' }
            Guid        = [string]$_.InterfaceGuid
            Up          = ($_.Status -eq 'Up')
        }
    }
}

function Get-WSNetBackupPath { Join-Path $sync.dir 'rede-backup.json' }

function Get-WSNetAdapterTuning {
    # Propriedades avancadas da placa: palavra-chave do driver e valor desejado.
    # 'max' = maior valor permitido pelo driver (buffers).
    # (funcao, e nao variavel, para existir tambem nas tarefas em segundo plano)
    return [ordered]@{
    '*ReceiveBuffers'            = 'max'   # mais pacotes na fila: menos perdas em downloads rapidos
    '*TransmitBuffers'           = 'max'   # idem para upload
    '*RSS'                       = '1'     # distribui o trafego entre os nucleos da CPU
    '*LsoV2IPv4'                 = '1'     # a placa divide os envios grandes (upload)
    '*LsoV2IPv6'                 = '1'
    '*TCPChecksumOffloadIPv4'    = '3'     # placa calcula checksums (envio e recebimento)
    '*TCPChecksumOffloadIPv6'    = '3'
    '*UDPChecksumOffloadIPv4'    = '3'
    '*UDPChecksumOffloadIPv6'    = '3'
    '*IPChecksumOffloadIPv4'     = '3'
    '*EEE'                       = '0'     # Energy Efficient Ethernet: causa quedas de velocidade
    'AdvancedEEE'                = '0'
    'EEELinkAdvertisement'       = '0'
    'EnableGreenEthernet'        = '0'     # economia de energia (Realtek)
    'GigaLite'                   = '0'     # limita a 500 Mbps para economizar (Realtek)
    'PowerSavingMode'            = '0'
    'ULPMode'                    = '0'     # Ultra Low Power (Intel)
    '*SelectiveSuspend'          = '0'     # placas USB dormindo
    'MIMOPowerSaveMode'          = '3'     # Wi-Fi: sem economia de energia no MIMO
    'ThroughputBoosterEnabled'   = '1'     # Wi-Fi Intel: aumenta a vazao
    'uAPSDSupport'               = '0'     # Wi-Fi: economia de energia que aumenta a latencia
    }
}

function Get-WSNetTuningPlan {
    <#
    .SYNOPSIS
        Lista o que seria alterado em cada placa (valor atual -> novo), sem alterar nada.
    #>
    param([string[]]$Adapters)
    $plan = New-Object System.Collections.Generic.List[object]
    $WSNetAdapterTuning = Get-WSNetAdapterTuning
    foreach ($name in $Adapters) {
        $props = @(Get-NetAdapterAdvancedProperty -Name $name -AllProperties -ErrorAction SilentlyContinue)
        foreach ($kw in $WSNetAdapterTuning.Keys) {
            $p = $props | Where-Object { $_.RegistryKeyword -eq $kw } | Select-Object -First 1
            if (-not $p) { continue }
            $target = $WSNetAdapterTuning[$kw]
            if ($target -eq 'max') {
                if ($p.NumericParameterMaxValue) {
                    $target = [string]$p.NumericParameterMaxValue
                } elseif ($p.ValidRegistryValues) {
                    $target = [string](@($p.ValidRegistryValues | ForEach-Object { [int]$_ }) | Sort-Object | Select-Object -Last 1)
                } else { continue }
            } elseif ($p.ValidRegistryValues -and ($p.ValidRegistryValues -notcontains $target)) {
                continue
            }
            $current = [string](@($p.RegistryValue)[0])
            if ($current -eq $target) { continue }
            $plan.Add([pscustomobject]@{ Adapter = $name; Keyword = $kw; Display = $p.DisplayName; Current = $current; Target = $target })
        }
    }
    return $plan.ToArray()
}

function Get-WSRegValue {
    param([string]$Path, [string]$Name)
    try { return (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

function Optimize-WSNetwork {
    <#
    .SYNOPSIS
        Ajusta TCP/IP e as placas de rede para maxima velocidade de download e upload.
        Salva os valores originais em rede-backup.json para o Undo-WSNetwork.
    .PARAMETER LowLatency
        Tambem desativa o algoritmo de Nagle (respostas mais rapidas em jogos e chamadas).
    #>
    param([switch]$LowLatency)
    $ErrorActionPreference = 'Continue'
    $adapters = @(Get-WSNetAdapters)
    if ($adapters.Count -eq 0) { throw "Nenhuma placa de rede encontrada." }
    $backupPath = Get-WSNetBackupPath
    $backup = [ordered]@{ Date = (Get-Date).ToString('s'); Adapters = @(); Power = @(); Registry = @(); Global = @{} }
    $hadBackup = Test-Path $backupPath

    # 1. Copia de seguranca do estado atual
    Set-WSStatus -Text "Rede: salvando a configuração atual" -Percent 5
    try {
        $tcp = Get-NetTCPSetting -SettingName Internet -ErrorAction Stop
        $backup.Global.AutoTuning = [string]$tcp.AutoTuningLevelLocal
        $backup.Global.Heuristics = [string]$tcp.ScalingHeuristics
        $backup.Global.Congestion = [string]$tcp.CongestionProvider
    } catch { }
    try {
        $off = Get-NetOffloadGlobalSetting -ErrorAction Stop
        $backup.Global.RSS = [string]$off.ReceiveSideScaling
        $backup.Global.RSC = [string]$off.ReceiveSegmentCoalescing
    } catch { }
    $plan = @(Get-WSNetTuningPlan -Adapters @($adapters.Name))
    $backup.Adapters = @($plan | ForEach-Object { @{ Adapter = $_.Adapter; Keyword = $_.Keyword; Value = $_.Current } })
    foreach ($a in $adapters) {
        try {
            $pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction Stop
            $backup.Power += @{ Adapter = $a.Name; Allow = [string]$pm.AllowComputerToTurnOffDevice }
        } catch { }
    }
    $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    $regs = @(@{ Path = $mm; Name = 'NetworkThrottlingIndex'; Value = 0xffffffff }, @{ Path = $mm; Name = 'SystemResponsiveness'; Value = 10 })
    if ($LowLatency) {
        foreach ($a in $adapters) {
            $ip = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($a.Guid)"
            if (Test-Path $ip) {
                $regs += @{ Path = $ip; Name = 'TcpAckFrequency'; Value = 1 }
                $regs += @{ Path = $ip; Name = 'TCPNoDelay'; Value = 1 }
            }
        }
    }
    foreach ($r in $regs) { $backup.Registry += @{ Path = $r.Path; Name = $r.Name; Value = (Get-WSRegValue $r.Path $r.Name) } }
    if ($hadBackup) {
        Write-WSLog "Já existe uma cópia da configuração original de rede; ela foi mantida para o Desfazer."
    } else {
        $backup | ConvertTo-Json -Depth 5 | Set-Content -Path $backupPath -Encoding UTF8
        Write-WSLog "Configuração original salva em $backupPath"
    }

    # 2. TCP/IP global
    Set-WSStatus -Text "Rede: ajustando o TCP/IP" -Percent 25
    $global = @(
        @{ D = "Ajuste automático da janela TCP (downloads rápidos)"; A = 'int tcp set global autotuninglevel=normal' },
        @{ D = "Sem limitação heurística da janela TCP"; A = 'int tcp set heuristics disabled' },
        @{ D = "Receive Side Scaling (vários núcleos)"; A = 'int tcp set global rss=enabled' },
        @{ D = "Receive Segment Coalescing (menos uso de CPU)"; A = 'int tcp set global rsc=enabled' },
        @{ D = "Controle de congestionamento CUBIC"; A = 'int tcp set supplemental template=internet congestionprovider=cubic' }
    )
    foreach ($g in $global) {
        $out = & netsh.exe ($g.A -split ' ') 2>&1
        if ($LASTEXITCODE -eq 0) { Write-WSLog "  OK: $($g.D)" -Level OK } else { Write-WSLog "  Ignorado: $($g.D) ($(([string]$out).Trim()))" -Level WARN }
    }
    foreach ($r in $regs) {
        try {
            if (-not (Test-Path $r.Path)) { New-Item -Path $r.Path -Force | Out-Null }
            Set-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -Type DWord -Force -ErrorAction Stop
        } catch { Write-WSLog "  Não foi possível gravar $($r.Name): $($_.Exception.Message)" -Level WARN }
    }
    Write-WSLog "  OK: sem limite de banda para multimídia (NetworkThrottlingIndex)" -Level OK
    if ($LowLatency) { Write-WSLog "  OK: algoritmo de Nagle desativado (menor latência)" -Level OK }

    # 3. Placas de rede
    $i = 0
    foreach ($a in $adapters) {
        $i++
        Set-WSStatus -Text "Rede: ajustando $($a.Name) ($i de $($adapters.Count))" -Percent (40 + [int](50 * $i / $adapters.Count))
        Write-WSLog "Placa: $($a.Name) - $($a.Description)"
        foreach ($p in @($plan | Where-Object Adapter -eq $a.Name)) {
            try {
                Set-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword $p.Keyword -RegistryValue $p.Target -NoRestart -ErrorAction Stop
                Write-WSLog "  OK: $($p.Display): $($p.Current) -> $($p.Target)" -Level OK
            } catch { Write-WSLog "  Ignorado: $($p.Display) ($($_.Exception.Message))" -Level WARN }
        }
        try {
            Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction Stop
            Write-WSLog "  OK: o Windows não desliga mais a placa para economizar energia" -Level OK
        } catch { }
    }

    # 4. Reinicia as placas para aplicar (a conexao cai por alguns segundos)
    Set-WSStatus -Text "Rede: reiniciando as placas (a internet cai por alguns segundos)" -Percent 92
    foreach ($a in $adapters) { Restart-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction SilentlyContinue }
    & ipconfig.exe /flushdns 2>&1 | Out-Null
    Set-WSStatus -Percent 100
    Write-WSLog ("Rede otimizada: {0} placa(s), {1} propriedade(s) alterada(s)." -f $adapters.Count, $plan.Count) -Level OK
    return [pscustomobject]@{ Adapters = $adapters.Count; Changes = $plan.Count }
}

function Undo-WSNetwork {
    <#
    .SYNOPSIS
        Volta a configuracao de rede salva antes da primeira otimizacao.
    #>
    $ErrorActionPreference = 'Continue'
    $path = Get-WSNetBackupPath
    if (-not (Test-Path $path)) { throw "Não há cópia da configuração de rede: a otimização não foi aplicada por este computador." }
    $b = Get-Content $path -Raw | ConvertFrom-Json
    Set-WSStatus -Text "Rede: restaurando a configuração original" -Percent 20
    if ($b.Global.AutoTuning) { & netsh.exe int tcp set global "autotuninglevel=$($b.Global.AutoTuning.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.Heuristics) { & netsh.exe int tcp set heuristics ($b.Global.Heuristics.ToLower()) 2>&1 | Out-Null }
    if ($b.Global.RSS) { & netsh.exe int tcp set global "rss=$($b.Global.RSS.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.RSC) { & netsh.exe int tcp set global "rsc=$($b.Global.RSC.ToLower())" 2>&1 | Out-Null }
    if ($b.Global.Congestion) { & netsh.exe int tcp set supplemental template=internet "congestionprovider=$($b.Global.Congestion.ToLower())" 2>&1 | Out-Null }
    foreach ($r in @($b.Registry)) {
        if ($null -eq $r.Value) { Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue }
        else { Set-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -Type DWord -Force -ErrorAction SilentlyContinue }
    }
    foreach ($p in @($b.Adapters)) {
        try { Set-NetAdapterAdvancedProperty -Name $p.Adapter -RegistryKeyword $p.Keyword -RegistryValue $p.Value -NoRestart -ErrorAction Stop }
        catch { Write-WSLog "Não foi possível restaurar $($p.Keyword) em $($p.Adapter)" -Level WARN }
    }
    foreach ($p in @($b.Power)) {
        if ($p.Allow -in 'Enabled', 'Disabled') { Set-NetAdapterPowerManagement -Name $p.Adapter -AllowComputerToTurnOffDevice $p.Allow -NoRestart -ErrorAction SilentlyContinue }
    }
    Set-WSStatus -Text "Rede: reiniciando as placas" -Percent 80
    foreach ($name in @($b.Adapters.Adapter + $b.Power.Adapter | Select-Object -Unique)) { if ($name) { Restart-NetAdapter -Name $name -Confirm:$false -ErrorAction SilentlyContinue } }
    Remove-Item $path -Force
    Set-WSStatus -Percent 100
    Write-WSLog "Configuração de rede original restaurada." -Level OK
}

# ---------------------------------------------------------------------------
#  Teste de velocidade da internet (servidores da Cloudflare)
# ---------------------------------------------------------------------------

function Initialize-WSSpeedType {
    if (([System.Management.Automation.PSTypeName]'WSNative.Speed').Type) { return }
    Add-Type -ReferencedAssemblies System -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Threading;
using System.Diagnostics;
namespace WSNative {
  public static class Speed {
    public static volatile string Phase = "";
    public static double Current, Ping, Jitter, Down, Up;
    public static string Error = "";
    static long bytes;
    const string Base = "https://speed.cloudflare.com/";
    static void Prepare() {
      ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
      ServicePointManager.DefaultConnectionLimit = 32;
      ServicePointManager.Expect100Continue = false;
    }
    public static void Reset() { Phase = ""; Current = 0; Ping = 0; Jitter = 0; Down = 0; Up = 0; Error = ""; }
    public static double MeasurePing(int count) {
      Prepare(); Phase = "ping";
      double[] t = new double[count]; int ok = 0;
      for (int i = 0; i <= count; i++) {
        try {
          var sw = Stopwatch.StartNew();
          var req = (HttpWebRequest)WebRequest.Create(Base + "__down?bytes=0&r=" + i);
          req.Timeout = 5000; req.KeepAlive = true;
          using (var resp = req.GetResponse()) { }
          sw.Stop();
          if (i > 0) { t[ok++] = sw.Elapsed.TotalMilliseconds; }   // a primeira abre a conexao
        } catch { }
      }
      if (ok == 0) { Error = "sem resposta do servidor"; return 0; }
      Array.Resize(ref t, ok); Array.Sort(t);
      Ping = t[ok / 2];
      double j = 0; for (int i = 1; i < ok; i++) j += Math.Abs(t[i] - t[i - 1]);
      Jitter = ok > 1 ? j / (ok - 1) : 0;
      return Ping;
    }
    static double Run(bool upload, int streams, int seconds) {
      Prepare(); bytes = 0; Current = 0;
      var stop = DateTime.UtcNow.AddSeconds(seconds);
      var threads = new Thread[streams];
      for (int s = 0; s < streams; s++) {
        threads[s] = new Thread(() => {
          var buf = new byte[65536];
          while (DateTime.UtcNow < stop) {
            try {
              if (!upload) {
                var req = (HttpWebRequest)WebRequest.Create(Base + "__down?bytes=50000000");
                req.Timeout = 15000; req.ReadWriteTimeout = 15000;
                using (var resp = req.GetResponse()) using (var st = resp.GetResponseStream()) {
                  int n;
                  while (DateTime.UtcNow < stop && (n = st.Read(buf, 0, buf.Length)) > 0) Interlocked.Add(ref bytes, n);
                }
              } else {
                var req = (HttpWebRequest)WebRequest.Create(Base + "__up");
                req.Method = "POST"; req.ContentType = "application/octet-stream";
                req.Timeout = 15000; req.ReadWriteTimeout = 15000;
                req.ContentLength = 25000000; req.AllowWriteStreamBuffering = false;
                using (var st = req.GetRequestStream()) {
                  long sent = 0;
                  while (sent < 25000000 && DateTime.UtcNow < stop) {
                    int n = (int)Math.Min(buf.Length, 25000000 - sent);
                    st.Write(buf, 0, n); sent += n; Interlocked.Add(ref bytes, n);
                  }
                  if (sent < 25000000) { req.Abort(); }
                }
                if (DateTime.UtcNow < stop) { try { using (var r = req.GetResponse()) { } } catch { } }
              }
            } catch { if (DateTime.UtcNow < stop) Thread.Sleep(200); }
          }
        });
        threads[s].IsBackground = true; threads[s].Start();
      }
      // Velocidade ao vivo (janela de 1 s) e media depois do arranque (1,5 s)
      var clock = Stopwatch.StartNew();
      long lastBytes = 0; double lastT = 0; long rampBytes = -1; double rampT = 0;
      var hist = new System.Collections.Generic.Queue<double[]>();
      while (DateTime.UtcNow < stop) {
        Thread.Sleep(200);
        double now = clock.Elapsed.TotalSeconds; long b = Interlocked.Read(ref bytes);
        hist.Enqueue(new double[] { now, b });
        while (hist.Count > 6) hist.Dequeue();
        var first = hist.Peek();
        if (now - first[0] > 0) Current = (b - first[1]) * 8 / (now - first[0]) / 1e6;
        if (rampBytes < 0 && now >= 1.5) { rampBytes = b; rampT = now; }
        lastBytes = b; lastT = now;
      }
      foreach (var t in threads) t.Join(3000);
      double result = (rampBytes >= 0 && lastT > rampT) ? (lastBytes - rampBytes) * 8 / (lastT - rampT) / 1e6 : (lastT > 0 ? lastBytes * 8 / lastT / 1e6 : 0);
      Current = result;
      return result;
    }
    public static double MeasureDownload(int streams, int seconds) { Phase = "download"; Down = Run(false, streams, seconds); return Down; }
    public static double MeasureUpload(int streams, int seconds) { Phase = "upload"; Up = Run(true, streams, seconds); return Up; }
  }
}
'@
}

function Invoke-WSCloudflareSpeedTest {
    <#
    .SYNOPSIS
        Mede ping, download e upload usando os servidores da Cloudflare (speed.cloudflare.com).
    #>
    param([int]$Seconds = 10, [int]$Streams = 8)
    Initialize-WSSpeedType
    [WSNative.Speed]::Reset()
    Write-WSLog "Teste de velocidade iniciado (servidores da Cloudflare)."
    [void][WSNative.Speed]::MeasurePing(10)
    if ([WSNative.Speed]::Error) { [WSNative.Speed]::Phase = 'fim'; throw "Sem conexão com o servidor de teste: $([WSNative.Speed]::Error)" }
    [void][WSNative.Speed]::MeasureDownload($Streams, $Seconds)
    [void][WSNative.Speed]::MeasureUpload($Streams, $Seconds)
    [WSNative.Speed]::Phase = 'fim'
    return [pscustomobject]@{
        Ping   = [Math]::Round([WSNative.Speed]::Ping)
        Jitter = [Math]::Round([WSNative.Speed]::Jitter, 1)
        Down   = [Math]::Round([WSNative.Speed]::Down, 1)
        Up     = [Math]::Round([WSNative.Speed]::Up, 1)
        Server = "Cloudflare (rede global, servidor mais próximo)"
        Isp    = ''
        Url    = ''
    }
}

# ---------------------------------------------------------------------------
#  Speedtest oficial da Ookla (o mesmo do speedtest.net), servidor mais proximo
# ---------------------------------------------------------------------------

function Get-WSSpeedtestCli {
    <#
    .SYNOPSIS
        Baixa (uma vez) o Speedtest CLI oficial da Ookla e confere a assinatura digital.
    #>
    $dir = Join-Path $sync.dir 'speedtest'
    $exe = Join-Path $dir 'speedtest.exe'
    if (Test-Path $exe) {
        $sig = Get-AuthenticodeSignature -FilePath $exe
        if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Ookla') { return $exe }
        $known = Join-Path $dir 'speedtest.sha256'
        if ((Test-Path $known) -and (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -eq (Get-Content $known -Raw).Trim()) { return $exe }
        Remove-Item $exe -Force -ErrorAction SilentlyContinue
    }
    New-Item -Path $dir -ItemType Directory -Force | Out-Null
    $zip = Join-Path $dir 'speedtest.zip'
    Write-WSLog "Baixando o Speedtest oficial da Ookla (1,5 MB)..."
    Save-WSDownload -Url 'https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-win64.zip' -Path $zip
    $zipHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
    Remove-Item $zip -Force -ErrorAction SilentlyContinue
    $sig = Get-AuthenticodeSignature -FilePath $exe
    $signed = ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Ookla')
    if (-not $signed -and $zipHash -notin (Get-WSSpeedtestHashes)) {
        Remove-Item $exe -Force -ErrorAction SilentlyContinue
        throw "O Speedtest baixado não confere (assinatura: $($sig.Status) $($sig.SignerCertificate.Subject); SHA256 $zipHash). Download descartado."
    }
    $exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    Set-Content -Path (Join-Path $dir 'speedtest.sha256') -Value $exeHash -Encoding ASCII
    return $exe
}

function Get-WSSpeedtestHashes {
    # SHA256 do ookla-speedtest-1.2.0-win64.zip oficial (usado se o .exe vier sem assinatura digital)
    @('13E3D888B845D301A556419E31F14AB9BFF57E3F06089EF2FD3BDC9BA6841EFA')
}

function Invoke-WSSpeedtestProcess {
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Arguments, [scriptblock]$OnLine)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = "$Arguments --accept-license --accept-gdpr"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $lines = New-Object System.Collections.Generic.List[string]
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        $lines.Add($l)
        if ($OnLine) { & $OnLine $l }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Lines = [string[]]$lines; Err = $errTask.Result }
}

function Get-WSSpeedServers {
    <#
    .SYNOPSIS
        Servidores do Speedtest mais proximos (os mesmos que o speedtest.net oferece).
    #>
    $exe = Get-WSSpeedtestCli
    $r = Invoke-WSSpeedtestProcess -Exe $exe -Arguments '-L -f json'
    $j = ($r.Lines -join "`n") | ConvertFrom-Json
    return @($j.servers | ForEach-Object {
            $o = New-Object PSObject
            $o | Add-Member NoteProperty Id ([int]$_.id)
            $o | Add-Member NoteProperty Name ("{0} - {1}" -f $_.name, $_.location)
            $o
        })
}

function Invoke-WSOoklaSpeedTest {
    <#
    .SYNOPSIS
        Roda o Speedtest oficial (servidor automatico = melhor ping, ou -ServerId) e atualiza o velocimetro ao vivo.
    #>
    param([int]$ServerId = 0)
    Initialize-WSSpeedType
    [WSNative.Speed]::Reset()
    [WSNative.Speed]::Phase = 'ping'
    $exe = Get-WSSpeedtestCli
    Write-WSLog ("Teste de velocidade iniciado (Speedtest by Ookla, " + $(if ($ServerId) { "servidor $ServerId" } else { "servidor automático de menor ping" }) + ").")
    $args_ = '-f jsonl -p yes' + $(if ($ServerId) { " -s $ServerId" } else { '' })
    $script:WSOoklaResult = $null
    $r = Invoke-WSSpeedtestProcess -Exe $exe -Arguments $args_ -OnLine {
        param($l)
        try { $e = $l | ConvertFrom-Json } catch { return }
        switch ([string]$e.type) {
            'ping' { [WSNative.Speed]::Phase = 'ping'; if ($e.ping.latency) { [WSNative.Speed]::Ping = [double]$e.ping.latency } }
            'download' { [WSNative.Speed]::Phase = 'download'; [WSNative.Speed]::Current = [double]$e.download.bandwidth * 8 / 1e6 }
            'upload' { if ([WSNative.Speed]::Phase -ne 'upload') { [WSNative.Speed]::Down = [WSNative.Speed]::Current }; [WSNative.Speed]::Phase = 'upload'; [WSNative.Speed]::Current = [double]$e.upload.bandwidth * 8 / 1e6 }
            'result' { $script:WSOoklaResult = $e }
        }
    }
    [WSNative.Speed]::Phase = 'fim'
    $e = $script:WSOoklaResult
    if (-not $e) { throw ("O Speedtest não terminou (código $($r.ExitCode)). " + ([string]$r.Err).Trim()) }
    return [pscustomobject]@{
        Ping   = [Math]::Round([double]$e.ping.latency)
        Jitter = [Math]::Round([double]$e.ping.jitter, 1)
        Down   = [Math]::Round([double]$e.download.bandwidth * 8 / 1e6, 1)
        Up     = [Math]::Round([double]$e.upload.bandwidth * 8 / 1e6, 1)
        Server = "{0} - {1}" -f $e.server.name, $e.server.location
        Isp    = [string]$e.isp
        Url    = [string]$e.result.url
    }
}

function Invoke-WSSpeedTest {
    <#
    .SYNOPSIS
        Teste de velocidade. Engine auto: Speedtest oficial (servidor mais proximo) e, se falhar, Cloudflare.
    #>
    param([ValidateSet('auto', 'ookla', 'cloudflare')][string]$Engine = 'auto', [int]$ServerId = 0, [int]$Seconds = 10)
    $r = $null
    if ($Engine -in 'auto', 'ookla') {
        try { $r = Invoke-WSOoklaSpeedTest -ServerId $ServerId }
        catch {
            if ($Engine -eq 'ookla') { throw }
            Write-WSLog "Speedtest indisponível ($($_.Exception.Message)); usando a Cloudflare." -Level WARN
        }
    }
    if (-not $r) { $r = Invoke-WSCloudflareSpeedTest -Seconds $Seconds }
    Write-WSLog ("Velocidade: ping {0} ms (variação {1} ms), download {2} Mbps, upload {3} Mbps. Servidor: {4}" -f $r.Ping, $r.Jitter, $r.Down, $r.Up, $r.Server) -Level OK
    return $r
}
