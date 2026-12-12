# Files.ps1 - which files does an installation put on the device?
# While the tool runs, Windows reports every new, changed and deleted file on the local drives (no administrator rights needed).
# If the tool was not running during the installation, it searches the drive for files that were created in that time.
# Windows does not tell which program wrote a file. So the list contains everything that happened between the start and the
# end of the installer, without the places where Windows and other programs write all the time.

$script:Trace = $null

# Places that change all the time and do not belong to an installation.
$script:FileSkip = '^[A-Za-z]:\\(?:' + (@(
        '\$[^\\]+', 'System Volume Information', '(?:pagefile|swapfile|hiberfil)\.sys', 'Config\.Msi', 'Recovery'
        'Windows\\(?:CCM|ccmcache|ccmsetup|Prefetch|Logs|SoftwareDistribution|ServiceState|ServiceProfiles|IMECache|Debug|Performance|rescache|appcompat|AppReadiness|CbsTemp|servicing|SystemTemp|WinSxS\\(?:Temp|ManifestCache|Catalogs|Backup))(?:\\|$)'
        'Windows\\(?:System32|SysWOW64)\\(?:config\\systemprofile\\(?:ntuser|AppData\\(?:LocalLow|Local\\Microsoft))|[0-9A-Fa-f-]{36}[^\\]*$)'
        'Users\\.*\\(?:Cache_Data|Code Cache|GPUCache|Dawn[^\\]*Cache|GrShaderCache|WebStorage|Service Worker|IndexedDB|Local Storage|Session Storage|blob_storage|shared_proto_db|Crashpad|EBWebView|(?:Chrome|Edge|Chromium|Brave-Browser)\\User Data)(?:\\|$)'
        'Windows\\(?:bootstat\.dat|WindowsUpdate\.log|[^\\]+\.(?:log|etl)$)'
        'Windows\\System32\\(?:config(?!\\systemprofile)|winevt|sru|LogFiles|SleepStudy|WDI|catroot2|wbem\\(?:Repository|AutoRecover|Logs)|Microsoft|spool\\PRINTERS|Tasks\\Microsoft|DDFs|DriverState|NDF|AppLocker|CodeIntegrity)(?:\\|$)'
        'Program Files \(x86\)\\(?:Microsoft Intune Management Extension|Microsoft\\(?:EdgeUpdate|Temp))(?:\\|$)'
        'Program Files\\(?:Microsoft OneDrive\\StandaloneUpdater|WindowsApps\\(?:Deleted|MutableBackup)|Windows Defender Advanced Threat Protection)'
        'ProgramData\\(?:USOShared|USOPrivate|Packages|Microsoft\\(?:Windows Defender|Windows Defender Advanced Threat Protection|Windows Security Health|Diagnosis|IntuneManagementExtension|EdgeUpdate|Search|Network|Crypto|SmsRouter|DeviceSync|MapData|NetFramework|ClickToRun\\(?:MachineData|UserData|ProductReleases)|Windows\\(?:WER|CapabilityAccessManager|AppRepository|Caches|SystemData|LfSvc|ClipSVC|DeviceMetadataCache|wfp|ContainerStorage)))(?:\\|$)'
        'Users\\[^\\]+\\(?:ntuser[^\\]*|AppData\\LocalLow|\.[^\\]+)(?:\\|$)'
        'Users\\[^\\]+\\OneDrive[^\\]*\\(?!.*\.lnk$)'
        'Users\\[^\\]+\\AppData\\Local\\(?:Packages|IntuneAppWatch|CrashDumps|D3DSCache|ConnectedDevicesPlatform|Comms|IconCache\.db|Google\\Chrome\\User Data|Mozilla|Microsoft\\(?:Edge|EdgeWebView|Office|Outlook|OneNote|TokenBroker|CLR_v[^\\]*|Event Viewer|Credentials|Vault|IdentityCache|OneAuth|Olk|PowerShell|TeamsMeetingAddin\\Logs|OneDrive\\(?:logs|settings|setup\\logs)|Windows(?!Apps)(?! Sidebar)|Windows Sidebar|FontCache))(?:\\|$)'
        'Users\\[^\\]+\\AppData\\Roaming\\(?:Mozilla|Microsoft\\(?!Windows\\Start Menu|Internet Explorer\\Quick Launch))'
    ) -join '|') + ')|^' + [regex]::Escape((Split-Path $PSScriptRoot)) + '\\(?:Database|Reports|Changes)(?:\\|$)'

$script:FileSource = @'
using System; using System.Collections.Generic; using System.Diagnostics; using System.IO; using System.IO.Compression; using System.Runtime.InteropServices; using System.Security.Cryptography.X509Certificates; using System.Text; using System.Text.RegularExpressions; using System.Threading; using System.Threading.Tasks; using Microsoft.Win32;
namespace IntuneAppWatch {
  // One change. Group: File, Registry, System (services, tasks, firewall ...) or Left (still there after the uninstallation).
  public sealed class FileFact {
    public string Group = "File", Path = "", State = "", Kind = "", Folder = "", Detail = "", Version = "", Company = "", Bits = ""; public DateTime Time; public long Size; public bool Late, Noise;
  }
  public sealed class FileList { public List<FileFact> Items = new List<FileFact>(); public bool Complete = true; }
  public sealed class FileCount { public int Files, Binaries; public string Last = ""; }

  public sealed class FileTrace : IDisposable {
    struct Ev { public DateTime T; public string P; public char K; }
    readonly List<Ev> log = new List<Ev>(); readonly Dictionary<string, DateTime> seen = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
    readonly List<FileSystemWatcher> watchers = new List<FileSystemWatcher>(); readonly Regex skip; readonly object gate = new object(); readonly List<DateTime> lost = new List<DateTime>();
    public DateTime Started = DateTime.Now;
    public FileTrace(string[] roots, string skipPattern) {
      skip = new Regex(skipPattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
      foreach (string r in roots) {
        try {
          FileSystemWatcher w = new FileSystemWatcher(r); w.IncludeSubdirectories = true; w.InternalBufferSize = 262144; w.Filter = "*";
          w.NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite;
          w.Created += delegate(object s, FileSystemEventArgs e) { Add(e.FullPath, 'C'); };
          w.Changed += delegate(object s, FileSystemEventArgs e) { Add(e.FullPath, 'M'); };
          w.Deleted += delegate(object s, FileSystemEventArgs e) { Add(e.FullPath, 'D'); };
          w.Renamed += delegate(object s, RenamedEventArgs e) { Add(e.OldFullPath, 'D'); Add(e.FullPath, 'C'); };
          w.Error += delegate(object s, ErrorEventArgs e) { lock (gate) { lost.Add(DateTime.Now); } };
          w.EnableRaisingEvents = true; watchers.Add(w);
        } catch (Exception) { }
      }
      Started = DateTime.Now;
    }
    public int Drives { get { return watchers.Count; } }
    void Add(string p, char k) {
      if (string.IsNullOrEmpty(p) || skip.IsMatch(p)) return;
      DateTime now = DateTime.Now;
      lock (gate) {
        if (k == 'M') { DateTime t; if (seen.TryGetValue(p, out t) && (now - t).TotalSeconds < 5) return; if (seen.Count > 100000) seen.Clear(); seen[p] = now; }
        if (log.Count >= 400000) { log.RemoveRange(0, 100000); Started = log[0].T; }
        Ev e; e.T = now; e.P = p; e.K = k; log.Add(e);
      }
    }
    public int Lost(DateTime from, DateTime to) { int n = 0; lock (gate) { foreach (DateTime t in lost) if (t >= from && t <= to) n++; } return n; }
    public FileCount Count(DateTime from) {
      FileCount c = new FileCount(); HashSet<string> one = new HashSet<string>(StringComparer.OrdinalIgnoreCase); string last = "";
      lock (gate) {
        for (int i = First(from); i < log.Count; i++) {
          if (log[i].K == 'C') { if (System.IO.Path.HasExtension(log[i].P) && !Files.IsTemp(log[i].P)) { one.Add(log[i].P); last = log[i].P; } } else if (log[i].K == 'D') one.Remove(log[i].P);
        }
      }
      foreach (string p in one) if (Files.IsBinary(p)) c.Binaries++;
      c.Files = one.Count; c.Last = last; return c;
    }
    int First(DateTime from) { int a = 0, b = log.Count; while (a < b) { int m = (a + b) / 2; if (log[m].T < from) a = m + 1; else b = m; } return a; }

    public FileList Get(DateTime from, DateTime to, DateTime end, DateTime[] installs) {
      // Busy folders: other programs also wrote there in the half hour before. A virus scanner only touches files, so new and removed files need more than that.
      List<Ev> part; HashSet<string> touched = new HashSet<string>(StringComparer.OrdinalIgnoreCase), busy = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      lock (gate) {
        int a = First(from), b = First(to); part = log.GetRange(a, b - a);
        for (int i = First(from.AddMinutes(-30)); i < a; i++) {
          bool other = false; for (int n = 0; n + 1 < installs.Length; n += 2) if (log[i].T >= installs[n] && log[i].T <= installs[n + 1]) other = true;
          if (!other) (log[i].K == 'M' ? touched : busy).Add(Files.Parent(log[i].P));
        }
      }
      Dictionary<string, FileFact> map = new Dictionary<string, FileFact>(StringComparer.OrdinalIgnoreCase); HashSet<string> parents = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      foreach (Ev e in part) {
        parents.Add(Files.Parent(e.P)); FileFact f;
        if (!map.TryGetValue(e.P, out f)) { f = new FileFact(); f.Path = e.P; f.Time = e.T; f.State = e.K == 'C' ? "New" : e.K == 'M' ? "Changed" : "Removed"; map[e.P] = f; continue; }
        if (e.K == 'C') { f.State = f.State == "Temporary" || f.State == "New" ? "New" : "Changed"; f.Time = e.T; }
        else if (e.K == 'D') { f.State = f.State == "New" ? "Temporary" : f.State == "Temporary" ? "Temporary" : "Removed"; f.Time = e.T; }
      }
      FileList r = new FileList(); List<string> moved = new List<string>();
      foreach (KeyValuePair<string, FileFact> x in map) {
        FileFact f = x.Value; bool dir = parents.Contains(f.Path);
        if (!dir && (f.State == "New" || f.State == "Changed") && Directory.Exists(f.Path)) dir = true;
        // A folder that was moved into place reports only itself, so its files are read from the disk.
        if (dir) { if (f.State == "New") moved.Add(f.Path); continue; }
        r.Items.Add(f);
      }
      Stopwatch clock = Stopwatch.StartNew();
      foreach (string d in moved) Files.Walk(d, skip, clock, 10, r, delegate(FileInfo i) {
        if (map.ContainsKey(i.FullName) || i.CreationTime > to || skip.IsMatch(i.FullName)) return; FileFact f = new FileFact(); f.Path = i.FullName; f.State = "New"; f.Time = i.CreationTime > from ? i.CreationTime : from; map[f.Path] = f; r.Items.Add(f); });
      foreach (FileFact f in r.Items) { f.Late = f.Time > end.AddSeconds(2); string p = Files.Parent(f.Path); f.Noise = (busy.Contains(p) || (f.State == "Changed" || f.State == "Temporary") && touched.Contains(p)) && (f.Path.IndexOf("\\Program Files", StringComparison.OrdinalIgnoreCase) != 2 || f.State == "Changed" && !Files.IsBinary(f.Path)) || Files.IsUserData(f); }
      return r;
    }
    public void Dispose() { foreach (FileSystemWatcher w in watchers) { try { w.EnableRaisingEvents = false; w.Dispose(); } catch (Exception) { } } watchers.Clear(); }
  }

  public static class Files {
    public static string Parent(string p) { int i = p.LastIndexOf('\\'); return i > 2 ? p.Substring(0, i) : p.Substring(0, Math.Min(3, p.Length)); }
    public static bool IsTemp(string p) { return p.IndexOf("\\Temp\\", StringComparison.OrdinalIgnoreCase) > 0 || p.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase); }
    // Data of running programs in a profile: changed, but not a program, DLL or shortcut.
    public static bool IsUserData(FileFact f) { return f.State == "Changed" && f.Path.IndexOf("\\AppData\\", StringComparison.OrdinalIgnoreCase) > 0 && !IsBinary(f.Path) && KindOf(f.Path) != "Shortcut"; }
    public static bool IsBinary(string p) { string k = KindOf(p); return k == "DLL" || k == "Program" || k == "Driver"; }
    public static string KindOf(string p) {
      if (p.IndexOf("\\System32\\Tasks\\", StringComparison.OrdinalIgnoreCase) > 0) return "Scheduled task";
      if (p.IndexOf("\\Windows\\Installer\\", StringComparison.OrdinalIgnoreCase) > 0) return "Installer cache";
      string e = ""; int i = p.LastIndexOf('.'); if (i > p.LastIndexOf('\\')) e = p.Substring(i).ToLowerInvariant();
      switch (e) {
        case ".dll": case ".ocx": case ".cpl": case ".ax": return "DLL";
        case ".exe": case ".com": case ".scr": return "Program";
        case ".sys": case ".inf": case ".cat": return e == ".sys" ? "Driver" : "Driver package";
        case ".lnk": case ".url": return "Shortcut";
        case ".ttf": case ".otf": case ".ttc": case ".fon": return "Font";
        case ".ps1": case ".psm1": case ".cmd": case ".bat": case ".vbs": return "Script";
        case ".msi": case ".msp": case ".mst": return "Installer cache";
        case ".ini": case ".xml": case ".json": case ".config": case ".cfg": case ".reg": case ".yml": return "Settings";
        case ".log": case ".etl": return "Log";
        default: return "Other";
      }
    }
    public static string Group(string path) {
      string[] a = Parent(path).Split('\\'); int n = 3; if (a.Length < 2) return a[0] + "\\";
      string t = a[1].ToLowerInvariant(), u = a.Length > 2 ? a[2].ToLowerInvariant() : "", v = a.Length > 3 ? a[3].ToLowerInvariant() : "";
      if (t.StartsWith("program files")) n = 4; else if (t == "programdata") n = u == "microsoft" ? 5 : 3;
      else if (t == "windows") n = (u == "system32" || u == "syswow64") && (v == "drivers" || v == "driverstore" || v == "spool" || v == "tasks") || u == "microsoft.net" ? 4 : 3;
      else if (t == "users") n = v == "appdata" ? (a.Length > 5 && a[5].ToLowerInvariant() == "microsoft" ? 7 : 6) : 4;
      return string.Join("\\", a, 0, Math.Min(n, a.Length));
    }
    static void ReadHeader(FileFact f) {
      // 32 or 64 bit, and if the file carries a signature at all (not if it is valid).
      using (FileStream s = new FileStream(f.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) using (BinaryReader b = new BinaryReader(s)) {
        if (s.Length < 512 || b.ReadUInt16() != 0x5A4D) return; s.Position = 0x3C; int o = b.ReadInt32(); if (o < 0 || o > s.Length - 264) return; s.Position = o; if (b.ReadUInt32() != 0x4550) return;
        ushort m = b.ReadUInt16(); f.Bits = m == 0x8664 ? "x64" : m == 0x14C ? "x86" : m == 0xAA64 ? "ARM64" : "";
        s.Position = o + 24; ushort magic = b.ReadUInt16(); s.Position = o + 24 + (magic == 0x20B ? 112 : 96) + 36; if (b.ReadUInt32() == 0) f.Detail = "not signed";
      }
    }
    public static void Describe(List<FileFact> items, int maxSeconds) {
      // Size for all files, version and manufacturer for programs and DLLs, as far as the time allows.
      Stopwatch c = Stopwatch.StartNew();
      foreach (FileFact f in items) { f.Kind = KindOf(f.Path); f.Folder = Group(f.Path); }
      for (int round = 0; round < 2; round++) foreach (FileFact f in items) {
        if (f.State != "New" && f.State != "Changed" || IsBinary(f.Path) != (round == 0)) continue; if (c.Elapsed.TotalSeconds > maxSeconds) return;
        try { FileInfo i = new FileInfo(f.Path); if (!i.Exists) continue; f.Size = i.Length; if (round == 1) continue;
          FileVersionInfo v = FileVersionInfo.GetVersionInfo(f.Path); f.Version = v.FileMajorPart + v.FileMinorPart + v.FileBuildPart + v.FilePrivatePart > 0 ? v.FileMajorPart + "." + v.FileMinorPart + "." + v.FileBuildPart + "." + v.FilePrivatePart : (v.FileVersion ?? "").Trim(); f.Company = (v.CompanyName ?? "").Trim(); ReadHeader(f); } catch (Exception) { }
      }
    }
    public static void Walk(string root, Regex skip, Stopwatch clock, int maxSeconds, FileList r, Action<FileInfo> found) {
      Stack<string> todo = new Stack<string>(); todo.Push(root);
      while (todo.Count > 0) {
        if (clock.Elapsed.TotalSeconds > maxSeconds) { r.Complete = false; return; }
        string d = todo.Pop();
        try { foreach (FileSystemInfo i in new DirectoryInfo(d).EnumerateFileSystemInfos()) {
            if ((i.Attributes & FileAttributes.Directory) != 0) { if ((i.Attributes & FileAttributes.ReparsePoint) == 0 && !skip.IsMatch(i.FullName)) todo.Push(i.FullName); }
            else found((FileInfo)i);
        } } catch (Exception) { }
      }
    }
    public static FileList Search(string[] roots, string skipPattern, DateTime from, DateTime to, DateTime end, int maxSeconds) {
      Regex skip = new Regex(skipPattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled); FileList r = new FileList(); Stopwatch c = Stopwatch.StartNew();
      HashSet<string> one = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      Parallel.ForEach(roots, new ParallelOptions { MaxDegreeOfParallelism = 4 }, delegate(string root) { Walk(root, skip, c, maxSeconds, r, delegate(FileInfo i) {
        bool made = i.CreationTime >= from && i.CreationTime <= to, changed = !made && i.LastWriteTime >= from && i.LastWriteTime <= to && i.CreationTime < from;
        if (!made && !changed || skip.IsMatch(i.FullName)) return;
        FileFact f = new FileFact(); f.Path = i.FullName; f.State = made ? "New" : "Changed"; f.Time = made ? i.CreationTime : i.LastWriteTime; f.Late = f.Time > end.AddSeconds(2); f.Noise = IsUserData(f);
        lock (one) { if (one.Add(i.FullName)) r.Items.Add(f); } }); });
      return r;
    }
  }
}
'@

function Start-FileTrace {
    # Starts to note file changes on all local drives. Returns false when Windows does not allow it.
    param([string[]]$Roots)
    if ($script:Trace) { return $true }
    try {
        Import-ChangeSource
        if (-not $Roots) { $Roots = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady } | ForEach-Object { $_.Name }) }
        $script:Trace = New-Object IntuneAppWatch.FileTrace -ArgumentList ([string[]]$Roots), $script:FileSkip
        return $script:Trace.Drives -gt 0
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

function Stop-FileTrace { if ($script:Trace) { $script:Trace.Dispose(); $script:Trace = $null } }

function Get-FileCount {
    # Quick number for the live list. Nothing when the tool was not watching from the beginning.
    param($From)
    if (-not $script:Trace -or -not $From -or $script:Trace.Started -gt $From) { return }
    return $script:Trace.Count($From)
}

function Get-InstallFile {
    # All files of one installation. Source: Live (noted while it happened) or Search (found by creation time afterwards).
    param($Window, [string[]]$Roots, [datetime[]]$Installs = @(), [int]$MaxSeconds = 120)
    Import-ChangeSource
    $t = $script:Trace; $live = $t -and $t.Started -le $Window.From -and $t.Lost($Window.From, $Window.To) -eq 0
    if ($live) { $list = $t.Get($Window.From, $Window.To, $Window.End, [datetime[]]$Installs) }
    else {
        if (-not $Roots) {
            # The usual places first, in case the time is not enough for the whole drive.
            $d = $env:SystemDrive; $Roots = @("$d\Program Files", "$d\Program Files (x86)", "$d\ProgramData", "$d\Windows\System32", "$d\Windows\SysWOW64", "$d\Windows\Installer", "$d\Windows\Fonts", "$d\Windows\assembly", "$d\Windows\Microsoft.NET", "$d\Windows\INF", "$d\Windows\Temp", "$d\Users")
            $Roots += @(Get-ChildItem -LiteralPath "$d\" -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin 'Program Files', 'Program Files (x86)', 'ProgramData', 'Users', 'Windows' -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | ForEach-Object { $_.FullName })
        }
        $list = [IntuneAppWatch.Files]::Search([string[]]$Roots, $script:FileSkip, $Window.From, $Window.To, $Window.End, $MaxSeconds)
    }
    [IntuneAppWatch.Files]::Describe($list.Items, 30)
    return [pscustomobject]@{ Items = $list.Items; Live = [bool]$live; Complete = $list.Complete }
}

function Format-Size { param([double]$Bytes) if ($Bytes -ge 1GB) { '{0:n1} GB' -f ($Bytes / 1GB) } elseif ($Bytes -ge 1MB) { '{0:n1} MB' -f ($Bytes / 1MB) } else { '{0:n0} KB' -f [math]::Ceiling($Bytes / 1KB) } }

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCC+aCTf4cPC7ySP
# bt5qFysHW4ZSQdWQz9UouSfsLmydBKCCBBAwggQMMIICdKADAgECAggIKauryask
# MTANBgkqhkiG9w0BAQsFADApMScwJQYDVQQDEx5JbnR1bmUgQXBwIFdhdGNoIChz
# ZWxmLXNpZ25lZCkwHhcNMjYxMjExMTMxMDI4WhcNMzExMjEyMTMxMDI4WjApMScw
# JQYDVQQDEx5JbnR1bmUgQXBwIFdhdGNoIChzZWxmLXNpZ25lZCkwggGiMA0GCSqG
# SIb3DQEBAQUAA4IBjwAwggGKAoIBgQDUTqh8RS+XSzeG4NXpG6bc8sZ0Qb4laUo3
# vR79JF++2OVRaU1FVH24oL2J9xV/BwFz2TbtZtJhyP8l4IWqexYlNPjRHfDzQ7AO
# G42l0EsmnclbZukiirYyC4xP8IVPcj7GwHdIcq7g18rWzB8WyvVMIpXfjYmwtuX5
# RhIcOPE4iLEWQXl1BreBo0xyPpFM0UOjhohtthxF+2s2AcNSVMYLJnMeL+RKCrXh
# nArVd6Pwh4KB05zFBGnBbq9GcgD96uzkV84IL6DCIzTkPoegRtWAfmFOzaL72Ilt
# VquP25B9yDI8ZNPB+9S+1fk6/XvWHFkVoB81bAsbP/is34aRtVA0lGWuxaacP4wU
# b1bLN+vySTSvm4Gybmsr+J4/HsXYyzxXpJPUdFMU0qTlXTi2I8XXhUctR21JCqx+
# v7DMMPA4lSYwW1tcDIDCHRQxYvD5k035F1fT9NI6DhzqksvNuapBWrNY7qFJXCJA
# E3lNHzpr3/GweAov4umBKqg1OG7mwLkCAwEAAaM4MDYwDAYDVR0TAQH/BAIwADAO
# BgNVHQ8BAf8EBAMCB4AwFgYDVR0lAQH/BAwwCgYIKwYBBQUHAwMwDQYJKoZIhvcN
# AQELBQADggGBAL7eY8ETTPLnhjNZ/SthvgvKZDWOSWp+DNFtcYNu8o6hEkYbIrsv
# yiOuVK3RvEzkyGlTh4JTr9abSMKJ7eX1lTnary1UuQCDx0lmfxrgoV1y9l2CAJU0
# UUbJAF5XCUSY+NOcHUKrKSk454gUvJa7O07v+EHi7NluE7zOrjEcKuIG0BCq0MaH
# ktbzlGrIpU1otEEw+ZFFmbd6KVexF8kr/9GU4rsKyAW2JAkeWlZsrSe7SceWjW98
# lZxpafmF2IxrndwXtR1QqTWvJYnBz6ppiGME0RcBx3C1ej1rWmL4+Iv+wKcdFynh
# 3SP2UXDy3jj7dfefcdN7q87/+WcSGomz5wTMFH5tvmDIkLznMxC7yufT7pFc07vt
# RRng8TbfhXjMp7pV/try75gSHT6yT3wnnQT6lgQEbuOv0dmNSpTXpYHJRbsWHJE1
# +s2uESDx+f6UW5gY3MLq7ZCwuOPp+DjZ5iduWjl0PxUjaL/BGx+PNi+oV6toOBGy
# 4/O9RTAw4J2kqjGCAmcwggJjAgEBMDUwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBX
# YXRjaCAoc2VsZi1zaWduZWQpAggIKauryaskMTANBglghkgBZQMEAgEFAKCBhDAY
# BgorBgEEAYI3AgEMMQowCKACgAChAoAAMBkGCSqGSIb3DQEJAzEMBgorBgEEAYI3
# AgEEMBwGCisGAQQBgjcCAQsxDjAMBgorBgEEAYI3AgEVMC8GCSqGSIb3DQEJBDEi
# BCA7IGzfN21s/ggZebpdyugAXqcOdzdJnq0dBVXPO4YXWDANBgkqhkiG9w0BAQEF
# AASCAYDN7miPL6takW2tWdFxLtkG2A/IyXrzBNSlnvY4SxfQyBwxSEH4LflaUVeB
# y3nQBjycry8qNOqyCchoQoadfrDyRAvWUZNpXVRrSpqyZMiP98zav7AN1Kjiwfdt
# bS6LLwXg6I7sGkWz+4wGBXE/5BVpSx+O67ZTW8h+S1Vx9ib3KV8J2/fwS/y5nwbV
# +v4uGkgHmtLjUIdT2lST2hhwyhpsZ0eDSXRmAdARKokwYZGJhQOPKCsYNJAQ9xEd
# qXoDLpLMSWuKMJd/wUX5Lav7kx188zIjNlUBWiSUCxzLnc6DEUmpt/BMdYRTU+3z
# r6LKPUvEsUBqu4sVJBCUQnYR/iL3B9u1ccRMcDe/Ya9OKLywHjbH9frUq063bP6f
# EH0UVjCbCVTNKwDcGJJPDExp8dotVrjmdxYfhcY0NRh4zBX/wo/NdpbI2ekTlfrd
# tQz37uPGC1cv7lHxUOnEtedbClNBznxrA1dQ9ytOVtp/jc/tJp9Z0nUhBeolOrG1
# Y0zu5Sw=
# SIG # End signature block
