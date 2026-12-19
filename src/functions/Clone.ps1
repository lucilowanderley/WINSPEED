# ============================================================================
#  Clonar o disco inteiro (setor por setor) para outro disco
# ============================================================================

function Initialize-WSCloneType {
    if (([System.Management.Automation.PSTypeName]'WSNative.Clone').Type) { return }
    Add-Type -ReferencedAssemblies System -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace WSNative {
  public static class Clone {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000, SHARE_RW = 3, OPEN_EXISTING = 3;
    const uint NO_BUFFERING = 0x20000000, WRITE_THROUGH = 0x80000000;
    public static long Total, Done, BadBytes;
    public static int BadBlocks;
    public static volatile bool Running, Cancel;
    public static string Error = "";
    static FileStream Open(int n, bool write) {
      SafeFileHandle h = CreateFile(@"\\.\PhysicalDrive" + n, write ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_READ, SHARE_RW, IntPtr.Zero, OPEN_EXISTING, (write ? WRITE_THROUGH : 0), IntPtr.Zero);
      if (h.IsInvalid) throw new IOException("Nao foi possivel abrir o disco " + n + " (erro " + Marshal.GetLastWin32Error() + ")");
      return new FileStream(h, write ? FileAccess.ReadWrite : FileAccess.Read, 1, false);
    }
    public static void Start(int src, int dst, long size, int sector) {
      Total = size; Done = 0; BadBytes = 0; BadBlocks = 0; Error = ""; Cancel = false; Running = true;
      Thread t = new Thread(() => {
        try { Run(src, dst, size, sector); } catch (Exception e) { Error = e.Message; }
        finally { Running = false; }
      });
      t.IsBackground = true; t.Start();
    }
    static void Run(int src, int dst, long size, int sector) {
      if (sector < 512) sector = 512;
      int block = 1024 * 1024;
      byte[] buf = new byte[block];
      byte[] small = new byte[sector];
      using (FileStream r = Open(src, false))
      using (FileStream w = Open(dst, true)) {
        long pos = 0;
        while (pos < size && !Cancel) {
          int len = (int)Math.Min(block, size - pos);
          len -= len % sector;
          if (len <= 0) break;
          bool ok = true;
          try { r.Position = pos; ReadFull(r, buf, len); } catch (IOException) { ok = false; }
          if (!ok) {
            // Bloco com setor ruim: le setor por setor e preenche com zeros o que falhar
            for (int off = 0; off < len; off += sector) {
              try { r.Position = pos + off; ReadFull(r, small, sector); }
              catch (IOException) { Array.Clear(small, 0, sector); BadBytes += sector; }
              Buffer.BlockCopy(small, 0, buf, off, sector);
            }
            BadBlocks++;
          }
          w.Position = pos;
          w.Write(buf, 0, len);
          pos += len;
          Done = pos;
        }
        w.Flush();
      }
      if (Cancel) Error = "cancelado";
    }
    public static void StartZero(int dst, long size, int sector) {
      Total = size; Done = 0; BadBytes = 0; BadBlocks = 0; Error = ""; Cancel = false; Running = true;
      Thread t = new Thread(() => {
        try {
          if (sector < 512) sector = 512;
          byte[] zero = new byte[1024 * 1024];
          using (FileStream w = Open(dst, true)) {
            long pos = 0;
            while (pos < size && !Cancel) {
              int len = (int)Math.Min(zero.Length, size - pos);
              len -= len % sector;
              if (len <= 0) break;
              try { w.Position = pos; w.Write(zero, 0, len); }
              catch (IOException) {
                for (int off = 0; off < len; off += sector) {
                  try { w.Position = pos + off; w.Write(zero, 0, sector); } catch (IOException) { BadBytes += sector; }
                }
                BadBlocks++;
              }
              pos += len; Done = pos;
            }
            w.Flush();
          }
          if (Cancel) Error = "cancelado";
        } catch (Exception e) { Error = e.Message; }
        finally { Running = false; }
      });
      t.IsBackground = true; t.Start();
    }
    static void ReadFull(FileStream s, byte[] b, int len) {
      int got = 0;
      while (got < len) { int n = s.Read(b, got, len - got); if (n <= 0) throw new IOException("fim do disco"); got += n; }
    }
  }
}
'@
}

function Get-WSCloneTargets {
    <#
    .SYNOPSIS
        Discos que podem receber o clone de -Source: outros discos, do mesmo tamanho ou maiores,
        que nao sejam o disco do Windows.
    #>
    param([Parameter(Mandatory)][int]$Source)
    $src = Get-Disk -Number $Source -ErrorAction Stop
    $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction SilentlyContinue).DiskNumber
    foreach ($d in (Get-Disk | Sort-Object Number)) {
        if ($d.Number -eq $Source) { continue }
        $o = New-Object PSObject
        $o | Add-Member NoteProperty Number ([int]$d.Number)
        $o | Add-Member NoteProperty Name ([string]$d.FriendlyName).Trim()
        $o | Add-Member NoteProperty SizeGB ([Math]::Round($d.Size / 1GB, 1))
        $o | Add-Member NoteProperty Letters ((@(Get-WSDiskLetters -Number $d.Number)) -join ' ')
        $why = $null
        if ($d.Number -eq $sysDisk) { $why = "é o disco do Windows" }
        elseif ($d.Size -lt $src.Size) { $why = "menor que o disco de origem ({0:N1} GB)" -f ($src.Size / 1GB) }
        $o | Add-Member NoteProperty Blocked $why
        $o
    }
}

function Invoke-WSDiskClone {
    <#
    .SYNOPSIS
        Copia o disco -Source inteiro para -Target (apaga tudo no destino).
        Setores ilegiveis viram zeros e sao contados. O destino fica offline no fim
        para nao conflitar com o original (mesma assinatura).
    #>
    param([Parameter(Mandatory)][int]$Source, [Parameter(Mandatory)][int]$Target)
    $ErrorActionPreference = 'Stop'
    $src = Get-Disk -Number $Source
    $dst = Get-Disk -Number $Target
    $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction SilentlyContinue).DiskNumber
    if ($Source -eq $Target) { throw "Origem e destino são o mesmo disco." }
    if ($Target -eq $sysDisk) { throw "O destino é o disco do Windows. Escolha outro disco." }
    if ($dst.Size -lt $src.Size) { throw "O destino é menor que a origem." }
    $sector = [int]$src.LogicalSectorSize
    if ($dst.LogicalSectorSize -ne $src.LogicalSectorSize) { Write-WSLog "Tamanho de setor diferente entre os discos ($($src.LogicalSectorSize) e $($dst.LogicalSectorSize)); o clone pode não iniciar." -Level WARN }
    Initialize-WSCloneType
    $srcWasOnline = -not $src.IsOffline
    $live = ($Source -eq $sysDisk)
    Write-WSLog ("Clonando disco {0} ({1}, {2:N1} GB) para o disco {3} ({4})" -f $Source, $src.FriendlyName, ($src.Size / 1GB), $Target, $dst.FriendlyName)
    # Destino offline: o Windows bloqueia gravacao direta em setores de volumes montados
    if ($dst.IsReadOnly) { Set-Disk -Number $Target -IsReadOnly $false }
    if (-not $dst.IsOffline) { Set-Disk -Number $Target -IsOffline $true }
    # Origem offline (se nao for o Windows) para os arquivos nao mudarem durante a copia
    if (-not $live -and $srcWasOnline) { try { Set-Disk -Number $Source -IsOffline $true } catch { Write-WSLog "Não foi possível pausar o disco de origem; feche os programas que usam esse disco." -Level WARN } }
    $start = Get-Date
    try {
        [WSNative.Clone]::Start($Source, $Target, [int64]$src.Size, $sector)
        while ([WSNative.Clone]::Running) {
            Start-Sleep -Milliseconds 800
            $done = [WSNative.Clone]::Done; $total = [WSNative.Clone]::Total
            $pct = if ($total) { [int]($done * 100 / $total) } else { 0 }
            $secs = ((Get-Date) - $start).TotalSeconds
            $rate = if ($secs -gt 0) { $done / $secs } else { 0 }
            $eta = if ($rate -gt 0) { [TimeSpan]::FromSeconds(($total - $done) / $rate).ToString('hh\:mm\:ss') } else { '--' }
            Set-WSStatus -Text ("Clonando: {0:N1} de {1:N1} GB ({2:N0} MB/s, falta {3})" -f ($done / 1GB), ($total / 1GB), ($rate / 1MB), $eta) -Percent $pct
        }
    } finally {
        if (-not $live -and $srcWasOnline) { try { Set-Disk -Number $Source -IsOffline $false } catch { } }
    }
    $err = [WSNative.Clone]::Error
    $bad = [WSNative.Clone]::BadBytes
    $o = New-Object PSObject
    $o | Add-Member NoteProperty CloneOk (-not $err)
    $o | Add-Member NoteProperty CloneError $err
    $o | Add-Member NoteProperty BadMB ([Math]::Round($bad / 1MB, 2))
    $o | Add-Member NoteProperty Minutes ([Math]::Round(((Get-Date) - $start).TotalMinutes, 1))
    if ($err) { Write-WSLog "Clone interrompido: $err" -Level ERROR }
    else {
        Write-WSLog ("Clone concluído em {0} min. Setores ilegíveis: {1:N2} MB (preenchidos com zeros)." -f $o.Minutes, $o.BadMB) -Level OK
    }
    return $o
}


function Reset-WSDiskFull {
    <#
    .SYNOPSIS
        Reescreve o disco inteiro com zeros (APAGA TUDO) e recria uma particao NTFS com a mesma letra.
        Ao regravar, o disco conserta ou troca os setores pendentes por reservas.
    #>
    param([Parameter(Mandatory)][int]$Number)
    $ErrorActionPreference = 'Stop'
    $disk = Get-Disk -Number $Number
    $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction SilentlyContinue).DiskNumber
    if ($Number -eq $sysDisk) { throw "Este é o disco do Windows: não pode ser reescrito com o Windows em uso." }
    $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue | ForEach-Object { ([string]$_.Name).Substring(0, 2).ToUpper() })
    $vols = @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -ne "`0" })
    if ($vols | Where-Object { $pf -contains "$($_.DriveLetter):" }) { throw "O arquivo de paginação do Windows está neste disco. Mude-o de disco antes (Sistema > Configurações avançadas > Desempenho)." }
    $first = $vols | Sort-Object Size -Descending | Select-Object -First 1
    $letter = if ($first) { [string]$first.DriveLetter } else { $null }
    $label = if ($first) { (Get-Volume -DriveLetter $letter -ErrorAction SilentlyContinue).FileSystemLabel } else { '' }
    $before = (Get-WSSmartAttributes)[$Number]
    $pendBefore = if ($before) { [int64]$before[197].Raw } else { $null }
    Initialize-WSCloneType
    Write-WSLog ("Reescrevendo o disco {0} ({1}, {2:N0} GB) com zeros. Tudo nele será apagado." -f $Number, $disk.FriendlyName, ($disk.Size / 1GB)) -Level WARN
    if ($disk.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
    if (-not $disk.IsOffline) { Set-Disk -Number $Number -IsOffline $true }
    $start = Get-Date
    [WSNative.Clone]::StartZero($Number, [int64]$disk.Size, [int]$disk.LogicalSectorSize)
    while ([WSNative.Clone]::Running) {
        Start-Sleep -Milliseconds 800
        $done = [WSNative.Clone]::Done; $total = [WSNative.Clone]::Total
        $secs = ((Get-Date) - $start).TotalSeconds
        $rate = if ($secs -gt 0) { $done / $secs } else { 0 }
        $eta = if ($rate -gt 0) { [TimeSpan]::FromSeconds(($total - $done) / $rate).ToString('hh\:mm\:ss') } else { '--' }
        Set-WSStatus -Text ("Reescrevendo: {0:N1} de {1:N1} GB ({2:N0} MB/s, falta {3})" -f ($done / 1GB), ($total / 1GB), ($rate / 1MB), $eta) -Percent $(if ($total) { [int]($done * 100 / $total) } else { 0 })
    }
    $err = [WSNative.Clone]::Error
    $bad = [WSNative.Clone]::BadBytes
    Set-Disk -Number $Number -IsOffline $false
    Start-Sleep -Seconds 2
    $newLetter = $null
    if (-not $err) {
        Set-WSStatus -Text "Criando a partição" -Percent -1
        $d2 = Get-Disk -Number $Number
        if ([string]$d2.PartitionStyle -in 'RAW', '0') { Initialize-Disk -Number $Number -PartitionStyle GPT }
        $part = if ($letter -and -not (Get-PSDrive $letter -ErrorAction SilentlyContinue)) { New-Partition -DiskNumber $Number -UseMaximumSize -DriveLetter $letter } else { New-Partition -DiskNumber $Number -UseMaximumSize -AssignDriveLetter }
        $vol = Format-Volume -Partition $part -FileSystem NTFS -NewFileSystemLabel $(if ($label) { $label } else { 'Dados' }) -Confirm:$false
        $newLetter = [string]$part.DriveLetter
    }
    $after = (Get-WSSmartAttributes)[$Number]
    $o = New-Object PSObject
    $o | Add-Member NoteProperty ResetOk (-not $err)
    $o | Add-Member NoteProperty ResetError $err
    $o | Add-Member NoteProperty BadMB ([Math]::Round($bad / 1MB, 2))
    $o | Add-Member NoteProperty Letter $newLetter
    $o | Add-Member NoteProperty PendingBefore $pendBefore
    $o | Add-Member NoteProperty PendingAfter $(if ($after) { [int64]$after[197].Raw } else { $null })
    $o | Add-Member NoteProperty ReallocAfter $(if ($after) { [int64]$after[5].Raw } else { $null })
    $o | Add-Member NoteProperty Minutes ([Math]::Round(((Get-Date) - $start).TotalMinutes, 1))
    if ($err) { Write-WSLog "Reescrita interrompida: $err" -Level ERROR }
    else { Write-WSLog ("Disco reescrito em {0} min. Pendentes: {1} antes, {2} depois. Unidade {3}: pronta." -f $o.Minutes, $pendBefore, $o.PendingAfter, $newLetter) -Level OK }
    return $o
}
