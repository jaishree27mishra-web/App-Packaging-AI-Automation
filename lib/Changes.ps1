# Changes.ps1 - everything an installation changes on the device.
# Files come from Files.ps1. This part adds the registry and the state of the system: installed programs, services, drivers,
# scheduled tasks, autostart, environment variables, firewall rules, certificates, printers, Windows apps and files that wait for a restart.
# The registry knows when every key was written. Compared with a copy of the key names from before the installation this shows
# new, changed and removed keys. Everything is only read. The results are saved in the folder Changes, one file per installation.

$script:Recorder = $null

$script:ChangeSource = @'
namespace IntuneAppWatch {
  public sealed class RegNode { public string N; public long T; public RegNode[] K; }
  public sealed class RegScan {
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegOpenKeyExW(IntPtr h, string s, int o, int sam, out IntPtr r);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegEnumKeyExW(IntPtr h, int i, StringBuilder n, ref int len, IntPtr a, IntPtr b, IntPtr c, out long t);
    [DllImport("advapi32.dll")] static extern int RegCloseKey(IntPtr h);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegQueryInfoKeyW(IntPtr h, IntPtr a, IntPtr b, IntPtr c, IntPtr d, IntPtr e, IntPtr f, IntPtr g, IntPtr i, IntPtr j, IntPtr k, out long t);
    // Large areas of Windows itself that no installer writes on purpose.
    static readonly HashSet<string> Skip = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
      "Microsoft\\Windows\\CurrentVersion\\SideBySide", "Microsoft\\Windows\\CurrentVersion\\AppModel", "Microsoft\\Windows\\CurrentVersion\\Component Based Servicing", "Microsoft\\Windows\\CurrentVersion\\WINEVT",
      "Microsoft\\Windows\\CurrentVersion\\Diagnostics", "Microsoft\\Windows\\CurrentVersion\\Appx", "Microsoft\\Windows\\CurrentVersion\\Group Policy", "Microsoft\\Windows\\CurrentVersion\\WindowsUpdate",
      "Microsoft\\PolicyManager", "Microsoft\\WindowsRuntime", "Microsoft\\SystemSettings", "Microsoft\\Provisioning", "Microsoft\\Input", "Microsoft\\CspSchema", "Microsoft\\Enrollments", "Microsoft\\IntuneManagementExtension", "Microsoft\\Windows Defender",
      "Classes\\Interface", "Classes\\WOW6432Node\\Interface", "Classes\\PackagedCom", "Classes\\Extensions", "Classes\\Local Settings", "Classes\\ActivatableClasses", "WOW6432Node\\Classes" };
    public volatile bool Done; public int Keys; public string Problem = ""; public DateTime Started = DateTime.Now, Finished; string[] names; RegNode[] roots;
    public static RegScan Start(string[] places) { RegScan s = new RegScan(); s.names = places; Thread t = new Thread(s.Run); t.IsBackground = true; t.Start(); return s; }
    public bool Wait(int seconds) { for (int i = 0; i < seconds * 10 && !Done; i++) Thread.Sleep(100); return Done; }
    void Run() {
      try {
        roots = new RegNode[names.Length]; List<KeyValuePair<string, RegNode>> work = new List<KeyValuePair<string, RegNode>>();
        for (int i = 0; i < names.Length; i++) {
          roots[i] = new RegNode(); roots[i].N = names[i]; List(roots[i], names[i]);
          if (roots[i].K != null) foreach (RegNode a in roots[i].K) { string p = names[i] + "\\" + a.N; if (Skipped(p)) continue; List(a, p); if (a.K != null) foreach (RegNode b in a.K) work.Add(new KeyValuePair<string, RegNode>(p + "\\" + b.N, b)); }
        }
        Parallel.ForEach(work, new ParallelOptions { MaxDegreeOfParallelism = Math.Max(2, Math.Min(4, Environment.ProcessorCount)) }, delegate(KeyValuePair<string, RegNode> w) { Walk(w.Value, w.Key); });
      } catch (Exception e) { Problem = e.Message; }
      Finished = DateTime.Now; Done = true;
    }
    static bool Skipped(string path) {
      int i = path.IndexOf("\\SOFTWARE\\", StringComparison.OrdinalIgnoreCase); if (i < 0) return false; string p = path.Substring(i + 10);
      if (Skip.Contains(p) || p.StartsWith("WOW6432Node\\Microsoft", StringComparison.OrdinalIgnoreCase) && Skip.Contains(p.Substring(12))) return true;
      return p.EndsWith("\\Components", StringComparison.OrdinalIgnoreCase) && p.IndexOf("\\Installer\\UserData\\", StringComparison.OrdinalIgnoreCase) > 0;
    }
    static IntPtr Hive(ref string p) { bool lm = p.StartsWith("HKLM\\", StringComparison.Ordinal); p = p.Substring(p.IndexOf('\\') + 1); return new IntPtr(lm ? -2147483646 : -2147483645); }
    void Walk(RegNode n, string p) { if (Skipped(p)) return; List(n, p); if (n.K != null) foreach (RegNode k in n.K) Walk(k, p + "\\" + k.N); }
    void List(RegNode node, string p) {
      string sub = p; IntPtr h = Hive(ref sub), k; if (RegOpenKeyExW(h, sub, 0, (node.T == 0 ? 0x9 : 0x8) | 0x100, out k) != 0) return;
      try {
        if (node.T == 0) { long w; IntPtr z = IntPtr.Zero; if (RegQueryInfoKeyW(k, z, z, z, z, z, z, z, z, z, z, out w) == 0) node.T = w; }
        List<RegNode> l = null; StringBuilder b = new StringBuilder(260);
        for (int i = 0; ; i++) { int len = 260; long t; if (RegEnumKeyExW(k, i, b, ref len, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, out t) != 0) break; if (l == null) l = new List<RegNode>(); RegNode x = new RegNode(); x.N = b.ToString(); x.T = t; l.Add(x); }
        if (l != null) { node.K = l.ToArray(); Interlocked.Add(ref Keys, l.Count); }
      } finally { RegCloseKey(k); }
    }
    public List<FileFact> Compare(RegScan before, DateTime from, DateTime to, DateTime end, DateTime[] installs) {
      // Keys that were also written in the half hour before belong to a program that runs all the time, unless another installation ran then.
      busyFrom = before == null ? long.MaxValue : before.Started.AddMinutes(-30).ToFileTime(); other = new long[installs.Length]; for (int i = 0; i < other.Length; i++) other[i] = installs[i].ToFileTime();
      List<FileFact> r = new List<FileFact>(); long a = from.ToFileTime(), b = to.ToFileTime();
      for (int i = 0; roots != null && i < roots.Length; i++) {
        RegNode old = null; if (before != null && before.roots != null) foreach (RegNode o in before.roots) if (o != null && o.N == roots[i].N) old = o;
        Compare(roots[i], old, old != null, roots[i].N, a, b, r);
      }
      busyFrom = long.MaxValue;
      foreach (FileFact f in r) { f.Group = "Registry"; f.Kind = Area(f.Path); f.Folder = f.Kind; f.Noise = f.Noise || f.Kind == "Windows"; f.Late = f.State == "New" && f.Time > end.AddSeconds(2); }
      return r;
    }
    static void Add(List<FileFact> r, string p, string state, long t) { if (r.Count > 60000) return; FileFact f = new FileFact(); f.Path = p; f.State = state; f.Time = DateTime.FromFileTime(t); r.Add(f); }
    long busyFrom = long.MaxValue; long[] other = new long[0];
    bool Busy(long t) { if (t < busyFrom) return false; for (int i = 0; i + 1 < other.Length; i += 2) if (t >= other[i] && t <= other[i + 1]) return false; return true; }
    void Compare(RegNode n, RegNode old, bool known, string p, long a, long b, List<FileFact> r) {
      Dictionary<string, RegNode> was = null;
      if (old != null && old.K != null) { was = new Dictionary<string, RegNode>(StringComparer.OrdinalIgnoreCase); foreach (RegNode o in old.K) was[o.N] = o; }
      if (n.K != null) foreach (RegNode k in n.K) {
        RegNode o = null; if (was != null && was.TryGetValue(k.N, out o)) was.Remove(k.N);
        string q = p + "\\" + k.N; if (k.T >= a && k.T <= b) { Add(r, q, !known ? "Written" : o == null ? "New" : "Changed", k.T); if (o != null && Busy(o.T)) r[r.Count - 1].Noise = true; }
        Compare(k, o, known, q, a, b, r);
      }
      // A key that is gone: its parent was written at that moment.
      if (was != null && n.T >= a && n.T <= b) foreach (RegNode o in was.Values) { Add(r, p + "\\" + o.N, "Removed", n.T); r[r.Count - 1].Size = Below(o); }
    }
    static int Below(RegNode n) { int c = 0; if (n.K != null) foreach (RegNode k in n.K) c += 1 + Below(k); return c; }

    static readonly string[] Map = {
      "Windows", @"\\Services\\(?:bam|dam|CSAgent|Sense|WinDefend|WdFilter|IBMPMSVC|Tcpip6?|W32Time|BITS|Dhcp|Dnscache|NetBT|rdyboost|VSS|iphlpsvc|LanmanServer|LanmanWorkstation|WdiServiceHost|Netlogon|SharedAccess\\Epoch|SharedAccess\\Defaults)(?:\\|$)|\\Services\\[^\\]+_[0-9a-f]{4,8}(?:\\|$)",
      "Installed program", @"\\CurrentVersion\\Uninstall\\.", "Autostart", @"\\CurrentVersion\\Run(?:Once|OnceEx)?(?:\\|$)|\\Active Setup\\Installed Components\\.",
      "Firewall", @"\\FirewallPolicy(?:\\|$)", "Service", @"\\CurrentControlSet\\Services\\.", "Environment", @"\\Session Manager\\Environment$|^HKU\\[^\\]+\\Environment(?:\\|$)", "Windows", @"\\Session Manager(?:\\|$)",
      "Printer", @"\\Control\\Print\\|\\Windows NT\\CurrentVersion\\Print\\Printers", "Scheduled task", @"\\Schedule\\TaskCache\\Tree\\(?!Microsoft(?:\\|$))", "Policy", @"\\SOFTWARE\\(?:WOW6432Node\\)?Policies\\|\\CurrentVersion\\Policies\\",
      "App path", @"\\CurrentVersion\\App Paths\\.", "Certificate", @"\\SystemCertificates\\(?:ROOT|TrustedPublisher)\\Certificates\\.", "Font", @"\\CurrentVersion\\Fonts$", "ODBC", @"\\ODBC\\",
      "Office add-in", @"\\Office\\(?:[^\\]+\\)*Addins\\.", "Browser", @"\\(?:NativeMessagingHosts|Chrome\\Extensions|Edge\\Extensions)\\.", "Shell extension", @"\\ShellIconOverlayIdentifiers\\|\\Shell Extensions\\|\\Browser Helper Objects\\|\\shellex\\",
      "Windows Installer", @"\\Installer\\(?:Products|Features|UpgradeCodes|UserData|Patches|Folders|Assemblies|Win32Assemblies|Dependencies|LocalPackages|InProgress)|\\Installer$|\\CurrentVersion\\SharedDLLs$",
      "Windows", @"^HKU\\[^\\]+\\Software\\Microsoft\\(?:Windows|Windows NT|Office|OneDrive|Edge|Internet Explorer|GameBar|Input|InputPersonalization|Personalization|Speech[^\\]*|Phone|Poom|IdentityCRL|SystemCertificates|AuthCookies|Cryptography|Multimedia|RestartManager|UserData|F12|Notepad|Clipboard|Feeds|MSF|Fax|CTF|EventSystem)(?:\\|$)",
      "COM", @"\\Classes\\(?:WOW6432Node\\)?(?:CLSID|TypeLib|AppID|Record|Component Categories)(?:\\|$)", "File type or link", @"\\SOFTWARE\\Classes\\.",
      "Windows", @"^HKLM\\SOFTWARE\\(?:WOW6432Node\\)?Microsoft\\(?:Windows|Windows NT|Windows Search|WindowsUpdate|Wbem|SystemCertificates|EnterpriseCertificates|Cryptography|Tracing|RAS[^\\]*|DeviceRegistryStore|Device Association Framework|DiagTrack|Windows Advanced Threat Protection|Security Center|SecurityManager|EdgeUpdate|UserData|MDM[^\\]*|EnterpriseDesktopAppManagement|EnterpriseResourceManager|SQMClient|Multimedia|TelemetryClient|Dfrg|Reliability Analysis|Update|Audio|BcastDVR|DirectDraw|Direct3D|TaskFlow[^\\]*|WlanSvc|WcmSvc|WwanSvc|Surface[^\\]*|TPM|Virtual Machine|AppV|DataMarketplace|Semgr|PushRouter|MessageTransfer|IdentityStore|Settings|EventSystem|Windows Script Host|Function Discovery|CTF|Rpc|Ole|NetSh|COM3|LanguageOverlay|ClipboardServer|OneSettings|InstallAgent|StrongName|DevDiv|Fusion)(?:\\|$)",
      "Windows", @"^HKLM\\SYSTEM\\|\\Microsoft\\(?:Windows|Windows NT)$|\\(?:Microsoft|Classes|WOW6432Node|Policies)$", "Program settings", "" };
    static readonly Regex[] Rules = Compile();
    static Regex[] Compile() { Regex[] r = new Regex[Map.Length / 2]; for (int i = 0; i < r.Length; i++) r[i] = new Regex(Map[2 * i + 1], RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled); return r; }
    public static string Area(string p) { for (int i = 0; i < Rules.Length; i++) if (Rules[i].IsMatch(p)) return Map[2 * i]; return "Program settings"; }

    static readonly Regex Secret = new Regex("passw|pwd|secret|token|credential|licen[sc]e.?(?:key|code)|serial|api.?key|product.?key|pidkey", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    static RegistryKey Open(string p) { bool lm = p.StartsWith("HKLM\\", StringComparison.Ordinal); return RegistryKey.OpenBaseKey(lm ? RegistryHive.LocalMachine : RegistryHive.Users, RegistryView.Registry64).OpenSubKey(p.Substring(p.IndexOf('\\') + 1)); }
    public static bool Exists(string p) { try { using (RegistryKey k = Open(p)) return k != null; } catch (Exception) { return true; } }
    public static void Describe(List<FileFact> items, int maxSeconds) {
      // The values of the key as they are now. Values that look like a password or license key are not shown.
      Stopwatch c = Stopwatch.StartNew();
      foreach (FileFact f in items) {
        if (f.Group != "Registry") continue; if (f.State == "Removed") { if (f.Size > 0) f.Detail = "with " + f.Size + " keys below"; f.Size = 0; continue; }
        if (f.Noise || c.Elapsed.TotalSeconds > maxSeconds) continue;
        try { using (RegistryKey k = Open(f.Path)) { if (k == null) { f.State = "Temporary"; continue; } StringBuilder b = new StringBuilder(); int n = 0;
            foreach (string v in k.GetValueNames()) {
              if (++n > 12 || b.Length > 400) { b.Append("; ..."); break; } object o = k.GetValue(v, null, RegistryValueOptions.DoNotExpandEnvironmentNames); string s = o is byte[] ? "(binary, " + ((byte[])o).Length + " bytes)" : o is string[] ? string.Join(" | ", (string[])o) : Convert.ToString(o);
              if (Secret.IsMatch(v)) s = "(hidden)"; if (s.Length > 160) s = s.Substring(0, 160) + ".."; if (b.Length > 0) b.Append("; "); b.Append(v.Length == 0 ? "(Default)" : v).Append(" = ").Append(s); }
            f.Detail = b.ToString(); } } catch (Exception) { }
      }
    }
  }

  // Short list of the things that matter for a package, with their values. Key: area, tab, name.
  public sealed class SystemState {
    public DateTime Time = DateTime.Now; public Dictionary<string, string> Items = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    // Services for single users, and services whose start type Windows changes by itself.
    static readonly Regex PerUser = new Regex("_[0-9a-f]{4,8}$|^(?:BITS|TrustedInstaller|wuauserv|UsoSvc|DoSvc|WaaSMedicSvc|InstallService|ClipSVC|sppsvc|MpKsl.*)$", RegexOptions.IgnoreCase); static readonly Regex User = new Regex(@"^S-1-(?:5-21|12-1)-[\d-]+$");
    static string Text(RegistryKey k, string v) { object o = k.GetValue(v, null, RegistryValueOptions.DoNotExpandEnvironmentNames); return o == null ? "" : o is string[] ? string.Join(" ", (string[])o) : Convert.ToString(o); }
    void Each(RegistryKey root, string path, Action<RegistryKey, string> found) { try { using (RegistryKey k = root.OpenSubKey(path)) { if (k == null) return; foreach (string n in k.GetSubKeyNames()) { try { using (RegistryKey s = k.OpenSubKey(n)) if (s != null) found(s, n); } catch (Exception) { } } } } catch (Exception) { } }
    void Values(RegistryKey root, string path, Action<string, string> found) { try { using (RegistryKey k = root.OpenSubKey(path)) { if (k == null) return; foreach (string n in k.GetValueNames()) found(n, Text(k, n)); } } catch (Exception) { } }
    void Set(string area, string name, string value) { Items[area + "\t" + name] = value; }
    void Variables(RegistryKey root, string path, string who) {
      Values(root, path, delegate(string n, string v) { if (n.Equals("Path", StringComparison.OrdinalIgnoreCase)) { foreach (string e in v.Split(';')) if (e.Trim().Length > 0) Set("PATH", who + ": " + e.Trim(), ""); } else Set("Environment variable", who + ": " + n, v); });
    }
    void Programs(RegistryKey root, string path, string scope) { Each(root, path, delegate(RegistryKey s, string n) { string d = Text(s, "DisplayName"); if (d.Length > 0) Set("Installed program", scope + "\\" + n, (d + " " + Text(s, "DisplayVersion")).Trim()); }); }
    void Tasks(RegistryKey k, string path, int depth) { if (depth > 6) return; foreach (string n in k.GetSubKeyNames()) { if (depth == 0 && n == "Microsoft") continue; try { using (RegistryKey s = k.OpenSubKey(n)) { if (s == null) continue; if (s.GetValue("Id") != null) Set("Scheduled task", path + "\\" + n, ""); Tasks(s, path + "\\" + n, depth + 1); } } catch (Exception) { Set("Scheduled task", path + "\\" + n, ""); } } }
    public static SystemState Read() {
      SystemState r = new SystemState(); RegistryKey lm = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64), us = RegistryKey.OpenBaseKey(RegistryHive.Users, RegistryView.Registry64);
      const string cv = @"SOFTWARE\Microsoft\Windows\CurrentVersion\", cv32 = @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\", cs = @"SYSTEM\CurrentControlSet\";
      r.Programs(lm, cv + "Uninstall", "64-bit"); r.Programs(lm, cv32 + "Uninstall", "32-bit");
      r.Each(lm, cs + "Services", delegate(RegistryKey s, string n) {
        if (PerUser.IsMatch(n)) return; string type = Text(s, "Type"), start = Text(s, "Start"), path = Text(s, "ImagePath"); if (type.Length == 0 || path.Length == 0) return;
        bool driver = type == "1" || type == "2" || type == "8"; string when = start == "0" || start == "1" ? "with Windows" : start == "2" ? "automatic" : start == "3" ? "manual" : start == "4" ? "disabled" : start; string who = Text(s, "ObjectName");
        r.Set(driver ? "Driver" : "Service", n, when + (who.Length > 0 && !driver ? ", " + who : "") + ", " + path); });
      r.Variables(lm, cs + @"Control\Session Manager\Environment", "Machine");
      foreach (string run in new string[] { "Run", "RunOnce" }) { string q = run; r.Values(lm, cv + run, delegate(string n, string v) { r.Set("Autostart", "All users, " + q + ": " + n, v); }); r.Values(lm, cv32 + run, delegate(string n, string v) { r.Set("Autostart", "All users (32-bit), " + q + ": " + n, v); }); }
      r.Each(lm, @"SOFTWARE\Microsoft\Active Setup\Installed Components", delegate(RegistryKey s, string n) { string v = Text(s, "StubPath"); if (v.Length > 0) r.Set("Autostart", "Active Setup: " + n, v); });
      r.Values(lm, cs + @"Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules", delegate(string n, string v) {
        if (v.IndexOf("LUOwn=", StringComparison.Ordinal) >= 0 || v.IndexOf("Active=TRUE", StringComparison.OrdinalIgnoreCase) < 0) return; string act = "", dir = "", app = "", name = n, port = "", prot = "";
        foreach (string e in v.Split('|')) { int i = e.IndexOf('='); if (i < 0) continue; string a = e.Substring(0, i), b = e.Substring(i + 1); if (a == "Action") act = b; else if (a == "Dir") dir = b; else if (a == "App") app = b; else if (a == "Name") name = b; else if (a == "LPort") port += (port.Length > 0 ? "," : "") + b; else if (a == "Protocol") prot = b == "6" ? "TCP" : b == "17" ? "UDP" : "protocol " + b; }
        if (name.StartsWith("@", StringComparison.Ordinal)) return; r.Set("Firewall rule", name + " (" + (dir == "In" ? "incoming" : "outgoing") + (prot.Length > 0 ? ", " + prot : "") + (port.Length > 0 ? " " + port : "") + ")", act + (app.Length > 0 ? ", " + app : "")); });
      try { using (RegistryKey t = lm.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree")) if (t != null) r.Tasks(t, "", 0); } catch (Exception) { }
      foreach (string store in new string[] { "ROOT", "TrustedPublisher" }) { string q = store; r.Each(lm, @"SOFTWARE\Microsoft\SystemCertificates\" + store + @"\Certificates", delegate(RegistryKey s, string n) { r.Set("Certificate", (q == "ROOT" ? "Trusted root: " : "Trusted publisher: ") + n, Subject(q, n)); }); }
      r.Each(lm, cv + "App Paths", delegate(RegistryKey s, string n) { r.Set("App path", n, Text(s, "")); });
      r.Each(lm, cs + @"Control\Print\Printers", delegate(RegistryKey s, string n) { r.Set("Printer", n, Text(s, "Printer Driver")); });
      r.Each(lm, cv + @"Appx\AppxAllUserStore\Applications", delegate(RegistryKey s, string n) { r.Set("Windows app", n, ""); });
      try { using (RegistryKey k = lm.OpenSubKey(cs + @"Control\Session Manager")) { string[] p = k == null ? null : k.GetValue("PendingFileRenameOperations") as string[]; if (p != null) for (int i = 0; i + 1 < p.Length; i += 2) if (p[i].Length > 4) r.Set("Waits for a restart", p[i].Replace(@"\??\", ""), p[i + 1].Length == 0 ? "will be deleted" : "will become " + p[i + 1].TrimStart('!').Replace(@"\??\", "")); } } catch (Exception) { }
      try { foreach (string sid in us.GetSubKeyNames()) {
          if (!User.IsMatch(sid) && sid != ".DEFAULT") continue; string who = "User";
          if (sid == ".DEFAULT") who = "SYSTEM"; else try { using (RegistryKey k = lm.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\" + sid)) if (k != null) who = "User " + System.IO.Path.GetFileName(Convert.ToString(k.GetValue("ProfileImagePath"))); } catch (Exception) { }
          r.Programs(us, sid + "\\" + cv + "Uninstall", who); r.Variables(us, sid + "\\Environment", who); string w = who;
          r.Values(us, sid + "\\" + cv + "Run", delegate(string n, string v) { r.Set("Autostart", w + ", Run: " + n, v); });
      } } catch (Exception) { }
      return r;
    }
    static string Subject(string store, string thumb) { try { X509Store s = new X509Store(store, StoreLocation.LocalMachine); s.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly); try { X509Certificate2Collection c = s.Certificates.Find(X509FindType.FindByThumbprint, thumb, false); return c.Count > 0 ? c[0].Subject : ""; } finally { s.Close(); } } catch (Exception) { return ""; } }
    public List<FileFact> Compare(SystemState before, DateTime time) {
      List<FileFact> r = new List<FileFact>();
      foreach (KeyValuePair<string, string> x in Items) { string o; if (!before.Items.TryGetValue(x.Key, out o)) r.Add(Make(x.Key, "New", x.Value, time)); else if (o != x.Value) r.Add(Make(x.Key, "Changed", x.Value + "   (before: " + o + ")", time)); }
      foreach (KeyValuePair<string, string> x in before.Items) if (!Items.ContainsKey(x.Key)) r.Add(Make(x.Key, "Removed", x.Value, time));
      return r;
    }
    static FileFact Make(string key, string state, string detail, DateTime t) { int i = key.IndexOf('\t'); FileFact f = new FileFact(); f.Group = "System"; f.State = state; f.Kind = key.Substring(0, i); f.Folder = f.Kind; f.Path = key.Substring(i + 1); f.Detail = detail; f.Time = t; return f; }
  }

  // One saved installation: first line = facts as JSON, then one line per change. Compressed, because a large app writes ten thousands of files.
  public sealed class ChangeFile {
    public string Head = ""; public List<FileFact> Items = new List<FileFact>();
    static string C(string s) { return (s ?? "").Replace('\t', ' ').Replace('\r', ' ').Replace('\n', ' '); }
    public static void Save(string path, string head, List<FileFact> items) {
      using (StreamWriter w = new StreamWriter(new GZipStream(new FileStream(path, FileMode.Create), CompressionMode.Compress), new UTF8Encoding(false))) {
        w.WriteLine(C(head)); foreach (FileFact f in items) w.WriteLine(string.Join("\t", new string[] { f.Group, f.State, f.Kind, C(f.Folder), C(f.Path), C(f.Detail), C(f.Version), C(f.Company), f.Bits, f.Size.ToString(), f.Time.Ticks.ToString(), (f.Late ? "L" : "") + (f.Noise ? "N" : "") })); }
    }
    static StreamReader Open(string path) { return new StreamReader(new GZipStream(new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite), CompressionMode.Decompress), Encoding.UTF8); }
    public static string ReadHead(string path) { using (StreamReader r = Open(path)) return r.ReadLine(); }
    public static ChangeFile Read(string path) {
      ChangeFile x = new ChangeFile(); using (StreamReader r = Open(path)) { x.Head = r.ReadLine(); string l; while ((l = r.ReadLine()) != null) { string[] a = l.Split('\t'); if (a.Length < 12) continue; FileFact f = new FileFact(); f.Group = a[0]; f.State = a[1]; f.Kind = a[2]; f.Folder = a[3]; f.Path = a[4]; f.Detail = a[5]; f.Version = a[6]; f.Company = a[7]; f.Bits = a[8]; long n; if (long.TryParse(a[9], out n)) f.Size = n; if (long.TryParse(a[10], out n)) f.Time = new DateTime(n); f.Late = a[11].IndexOf('L') >= 0; f.Noise = a[11].IndexOf('N') >= 0; x.Items.Add(f); } }
      return x;
    }
    // What an installation brought and what is still there now.
    public static List<FileFact> StillThere(List<FileFact> items, SystemState now) {
      List<FileFact> r = new List<FileFact>(); HashSet<string> one = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      foreach (FileFact f in items) {
        if (f.State != "New" || f.Noise || f.Kind == "Log" || f.Kind == "Windows" || f.Kind == "Waits for a restart" || f.Group == "Left" || f.Group == "File" && Files.IsTemp(f.Path) || !one.Add(f.Group + f.Path)) continue;
        bool there = f.Group == "File" ? File.Exists(f.Path) : f.Group == "Registry" ? RegScan.Exists(f.Path) : now.Items.ContainsKey(f.Kind + "\t" + f.Path); if (!there) continue;
        FileFact x = new FileFact(); x.Group = "Left"; x.State = f.Group; x.Kind = f.Kind; x.Folder = f.Folder; x.Path = f.Path; x.Detail = f.Detail; x.Version = f.Version; x.Company = f.Company; x.Size = f.Size; x.Time = f.Time; r.Add(x); }
      return r;
    }
  }
}
'@

function Import-ChangeSource { if (-not ('IntuneAppWatch.RegScan' -as [type])) { Add-Type -TypeDefinition ($script:FileSource + "`n" + $script:ChangeSource) -ErrorAction Stop } }

function Get-RegistryPlace {
    # Machine, SYSTEM profile and all signed-in users (without administrator rights only the own user).
    $p = @('HKLM\SOFTWARE', 'HKLM\SYSTEM\CurrentControlSet\Services', 'HKLM\SYSTEM\CurrentControlSet\Control\Print', 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager', 'HKU\.DEFAULT\Software')
    try { foreach ($sid in [Microsoft.Win32.Registry]::Users.GetSubKeyNames()) { if ($sid -match '^S-1-(5-21|12-1)-[\d-]+$') { $p += "HKU\$sid\Software"; $p += "HKU\$sid\Environment" } } } catch { Write-Verbose 'User hives are not readable.' }
    return , [string[]]$p
}

# --- recorder: notes every installation that Intune runs while the tool is open

function Start-Recorder {
    # Begins to note changes. The copy of the registry keys is made in the background (about 10 seconds).
    param([string]$Folder)
    if ($script:Recorder) { return $true }
    try {
        Import-ChangeSource; $ok = Start-FileTrace
        $script:Recorder = [pscustomobject]@{ Folder = $Folder; Started = (Get-Date); Job = $null; Done = @{}; Checked = (Get-Date); Own = @()
            States = @([IntuneAppWatch.SystemState]::Read()); Scans = @([IntuneAppWatch.RegScan]::Start((Get-RegistryPlace))) }
        return $ok
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

function Stop-Recorder { Stop-FileTrace; $script:Recorder = $null }

function Select-Before {
    # The newest picture of the system that was complete before this time.
    param($Time, [switch]$Registry)
    if ($Registry) { return $script:Recorder.Scans | Where-Object { $_.Done -and -not $_.Problem -and $_.Finished -le $Time } | Select-Object -Last 1 }
    return $script:Recorder.States | Where-Object { $_.Time -le $Time } | Select-Object -Last 1
}

function Get-Installation {
    # Every installation and uninstallation in the logs (Intune apps) and events (MSI line-of-business apps), oldest first.
    # Time: from two seconds before the start until one minute after the end, because many installers go on in the background.
    param($Live, [string]$Id)
    $all = @(
        foreach ($st in $Live.Session.States.Values) {
            $n = 0
            foreach ($a in $st.Attempts) {
                $n++; if (-not $a.Start) { continue }; $run = if ($a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
                $end = $a.End; if (-not $end -and $run) { $end = $run.ExitTime }; if (-not $end -and $n -lt $st.Attempts.Count) { $end = $st.Attempts[$n].Start }
                $ex = ConvertFrom-JsonList "$($st.Policy.InstallEx)" | Select-Object -First 1
                [pscustomobject]@{ Id = $st.Id.ToLowerInvariant(); Name = $st.Name; Kind = 'Win32'; Action = $(if ($st.Intent -eq 4) { 'Uninstall' } else { 'Install' }); Start = $a.Start; End = $end; From = $a.Start.AddSeconds(-2); To = $null
                    ExitCode = $(if ($run -and $null -ne $run.ExitCode) { "$($run.ExitCode)" } else { '' }); Context = $(if ($ex -and [int]$ex.RunAs -eq 0) { 'User' } else { 'System' }); Limit = $a.TimeoutMinutes }
            }
        }
        foreach ($row in $Live.Rows.Values) {
            if ($row.Kind -ne 'MSI' -or -not $row.Events.Count) { continue }
            $ev = @($row.Events | Sort-Object Time); $last = $ev[$ev.Count - 1]; $i = $ev.Count - 1
            # Back to the first event of this round: no result in between and not more than an hour apart.
            while ($i -gt 0 -and $ev[$i - 1].Status -notin 'SUCCESS', 'FAILED' -and $ev[$i].Time - $ev[$i - 1].Time -lt [timespan]::FromHours(1)) { $i-- }
            $end = if ($last.Status -in 'SUCCESS', 'FAILED') { $last.Time } else { $null }
            [pscustomobject]@{ Id = $row.Key; Name = $row.Name; Kind = 'MSI'; Action = $(if ($last.Text -match 'ninstall|removed') { 'Uninstall' } else { 'Install' }); Start = $ev[$i].Time; End = $end; From = $ev[$i].Time.AddSeconds(-2); To = $null; ExitCode = $last.Code; Context = 'System'; Limit = $null }
        }) | Sort-Object Start
    foreach ($x in $all) {
        if (-not $x.End) { continue }
        # Never reach into the installation of the next app.
        $next = $all | Where-Object { $_.Start -ge $x.End -and $_ -ne $x } | Select-Object -First 1
        $x.To = $x.End.AddSeconds(60); if ($next -and $next.Start -lt $x.To) { $x.To = $next.Start }
    }
    if ($Id) { return @($all | Where-Object { $_.Id -eq $Id }) }
    return @($all)
}

function Update-Recorder {
    # Called in every round of the live list. Saves the changes of an installation about one minute after its end.
    param($Live)
    $r = $script:Recorder; if (-not $r) { return }
    $now = Get-Date
    if ($r.Job) {
        if (-not $r.Job.Scan.Done) { return }
        $j = $r.Job; $r.Job = $null
        $rec = Save-ChangeRecord (New-ChangeRecord $j.What $j.Files $j.Scan $j.State $j.Other) $r.Folder
        $r.States = @($r.States + $j.State | Select-Object -Last 3); $r.Scans = @($r.Scans + $j.Scan | Select-Object -Last 2); $r.Checked = $now
        $row = $Live.Rows[$j.What.Id]
        Add-Feed $Live $now "$($rec.Name): all changes saved, $(Get-ChangeCount $rec).$(if ($row) { " L$($row.Number) = report" })" 'Green'
        return
    }
    $all = @(Get-Installation $Live | Where-Object { $_.Start -ge $r.Started })
    $due = $all | Where-Object { $_.To -and $_.To -le $now -and -not $r.Done["$($_.Id)|$($_.Start.Ticks)"] } | Select-Object -First 1
    if ($due) {
        $r.Done["$($due.Id)|$($due.Start.Ticks)"] = $true
        $other = [datetime[]](@($all | Where-Object { $_.To } | ForEach-Object { $_.From; $_.To }) + $r.Own)
        $r.Job = [pscustomobject]@{ What = $due; Other = $other; State = [IntuneAppWatch.SystemState]::Read(); Files = (Get-InstallFile $due -Installs $other); Scan = [IntuneAppWatch.RegScan]::Start((Get-RegistryPlace)) }
        return
    }
    if (@($all | Where-Object { -not $_.To -or $_.To -gt $now }).Count) { return }
    # Nothing is installed right now: refresh the picture, so changes made by hand do not go to the next app.
    if (($now - $r.Checked).TotalSeconds -ge 60) { $r.Checked = $now; $r.States = @($r.States + [IntuneAppWatch.SystemState]::Read() | Select-Object -Last 3) }
    $last = $r.Scans[$r.Scans.Count - 1]; $soon = @($Live.Session.States.Values | Where-Object { $_.Download }).Count -gt 0
    if ($last.Done -and ($now - $last.Finished).TotalMinutes -ge $(if ($soon) { 5 } else { 30 })) { $r.Scans = @($r.Scans + [IntuneAppWatch.RegScan]::Start((Get-RegistryPlace)) | Select-Object -Last 2) }
}

function Get-ProgramDetail {
    # Values of the uninstall keys that are new or changed.
    param($Items)
    $keys = @($Items | Where-Object { $_.Group -eq 'Registry' -and $_.State -in 'New', 'Changed', 'Written' -and $_.Path -match '\\CurrentVersion\\Uninstall\\[^\\]+$' } | ForEach-Object { $_.Path })
    foreach ($p in ($keys | Select-Object -Unique -First 40)) {
        $k = Open-RegKey $(if ($p -like 'HKLM\*') { 'LocalMachine' } else { 'Users' }) ($p -replace '^HK(LM|U)\\', '') 'Registry64'; if (-not $k) { continue }
        $v = { param($n) "$($k.GetValue($n))".Trim() }; $name = & $v 'DisplayName'; if (-not $name) { continue }
        [pscustomobject]@{ Name = $name; Version = (& $v 'DisplayVersion'); Publisher = (& $v 'Publisher'); Key = ($p -split '\\')[-1]; Path = $p; Is32 = $p -match '\\WOW6432Node\\'; User = $p -like 'HKU\*'
            Msi = ((& $v 'WindowsInstaller') -eq '1' -and ($p -split '\\')[-1] -match '^\{[0-9a-fA-F-]{36}\}$'); Hidden = (& $v 'SystemComponent') -eq '1'
            Uninstall = (& $v 'UninstallString'); Quiet = (& $v 'QuietUninstallString'); Icon = (& $v 'DisplayIcon'); Folder = (& $v 'InstallLocation'); SizeKB = (& $v 'EstimatedSize') }
    }
}

function New-ChangeRecord {
    # Puts files, registry and system changes of one installation together.
    param($What, $Files, $Scan, $State, [datetime[]]$Installs = @())
    $regBefore = if ($script:Recorder) { Select-Before $What.Start -Registry }; $stateBefore = if ($script:Recorder) { Select-Before $What.Start }
    $items = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'; $items.AddRange($Files.Items)
    $reg = $Scan.Compare($regBefore, $What.From, $What.To, $What.End, $Installs); [IntuneAppWatch.RegScan]::Describe($reg, 15); $items.AddRange($reg)
    if ($State -and $stateBefore) { $items.AddRange($State.Compare($stateBefore, $What.To)) }
    # Without administrator rights tasks are only visible as files.
    $tasks = @($items | Where-Object { $_.Group -eq 'System' -and $_.Kind -eq 'Scheduled task' } | ForEach-Object { $_.Path })
    foreach ($f in @($Files.Items | Where-Object { $_.Kind -eq 'Scheduled task' -and $_.State -in 'New', 'Removed' })) {
        $n = $f.Path -replace '^.*?\\System32\\Tasks', ''; if ($n -in $tasks) { continue }
        $x = New-Object IntuneAppWatch.FileFact; $x.Group = 'System'; $x.State = $f.State; $x.Kind = 'Scheduled task'; $x.Folder = $x.Kind; $x.Path = $n; $x.Time = $f.Time; $items.Add($x)
    }
    $programs = @(Get-ProgramDetail $items)
    $action = $What.Action
    if (-not $action) { $gone = @($items | Where-Object { $_.Group -eq 'System' -and $_.Kind -eq 'Installed program' -and $_.State -eq 'Removed' }); $action = if ($gone.Count -and -not $programs.Count) { 'Uninstall' } else { 'Install' } }
    return [pscustomobject]@{ Id = $What.Id; Name = $What.Name; Kind = $What.Kind; Action = $action; Start = $What.Start; End = $What.End; From = $What.From; To = $What.To; ExitCode = "$($What.ExitCode)"; Context = $What.Context; Limit = $What.Limit
        Live = $Files.Live; Complete = $Files.Complete; Before = [bool]$regBefore; Admin = (Test-Admin); Programs = $programs; Items = $items; File = '' }
}

function Save-ChangeRecord {
    # Saves the record. For an uninstallation it first checks what the installation had brought and what is still there.
    param($Record, [string]$Folder)
    if ($Record.Action -eq 'Uninstall') {
        $before = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'
        foreach ($h in @(Get-ChangeHead $Folder $Record.Id | Where-Object { $_.Start -lt $Record.Start })) { if ($h.Action -eq 'Uninstall') { break }; $before.AddRange((Read-ChangeRecord $h.File).Items) }
        $Record | Add-Member -NotePropertyName Compared -NotePropertyValue ($before.Count -gt 0) -Force
        if ($before.Count) { $Record.Items.AddRange([IntuneAppWatch.ChangeFile]::StillThere($before, [IntuneAppWatch.SystemState]::Read())) }
    }
    $head = [ordered]@{ Format = 1 }; foreach ($p in $Record.PSObject.Properties) { if ($p.Name -notin 'Items', 'File') { $head[$p.Name] = if ($p.Value -is [datetime]) { $p.Value.ToString('o') } else { $p.Value } } }
    $name = "$(Get-SafeName $Record.Name)_$($Record.Start.ToString('yyyyMMdd-HHmmss'))_$(Get-ShortId $Record.Id).changes"
    try {
        $Record.File = Join-Path $Folder $name; [IntuneAppWatch.ChangeFile]::Save($Record.File, (ConvertTo-Json -InputObject $head -Depth 4 -Compress), $Record.Items)
        # The newest 10 of every app are enough.
        Get-ChildItem -LiteralPath $Folder -Filter "*_$(Get-ShortId $Record.Id).changes" | Sort-Object { ($_.BaseName -split '_')[-2] } -Descending | Select-Object -Skip 10 | Remove-Item -Force -ErrorAction SilentlyContinue
    } catch { Write-Verbose $_.Exception.Message; $Record.File = '' }
    return $Record
}

function Get-SafeName { param([string]$Name) $s = ($Name -replace '[^\w\.\-]+', '_').Trim('_'); $s.Substring(0, [math]::Min(60, $s.Length)) }
function Get-ShortId { param([string]$Id) $s = ($Id -replace '[^0-9A-Za-z]', '').ToLowerInvariant(); $s.Substring(0, [math]::Min(12, $s.Length)) }

function ConvertFrom-ChangeHead {
    param([string]$Json, [string]$File)
    $h = ConvertFrom-Json $Json
    foreach ($n in 'Start', 'End', 'From', 'To') { if ($h.$n -and $h.$n -isnot [datetime]) { $h.$n = [datetime]::Parse($h.$n, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind') } }
    $h | Add-Member -NotePropertyName File -NotePropertyValue $File -Force
    return $h
}

function Get-ChangeHead {
    # The saved installations of one app, newest first. Only the facts, not the list of changes.
    param([string]$Folder, [string]$Id)
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder)) { return }
    Import-ChangeSource
    $filter = if ($Id) { "*_$(Get-ShortId $Id).changes" } else { '*.changes' }
    foreach ($f in (Get-ChildItem -LiteralPath $Folder -Filter $filter -File | Sort-Object { ($_.BaseName -split '_')[-2] } -Descending)) { try { ConvertFrom-ChangeHead ([IntuneAppWatch.ChangeFile]::ReadHead($f.FullName)) $f.FullName } catch { Write-Verbose "Not readable: $($f.Name)" } }
}

function Read-ChangeRecord {
    param([string]$File)
    Import-ChangeSource; $x = [IntuneAppWatch.ChangeFile]::Read($File); $h = ConvertFrom-ChangeHead $x.Head $File
    $h | Add-Member -NotePropertyName Items -NotePropertyValue $x.Items -Force; $h.Programs = @($h.Programs | Where-Object { $_ })
    return $h
}

function Find-ChangeRecord {
    # The saved changes of one installation, if there are any.
    param([string]$Folder, [string]$Id, $Start)
    $h = Get-ChangeHead $Folder $Id | Where-Object { -not $Start -or [math]::Abs(($_.Start - $Start).TotalSeconds) -lt 3 } | Select-Object -First 1
    if ($h) { return Read-ChangeRecord $h.File }
}

function Search-ChangeRecord {
    # For an installation that ran before the tool was started: files by creation time, registry keys by the time they were written.
    param($What, [string]$Folder)
    $x = $What.PSObject.Copy(); $now = Get-Date; if (-not $x.End) { $x.End = $now }; if (-not $x.To -or $x.To -gt $now) { $x.To = $now }
    $scan = [IntuneAppWatch.RegScan]::Start((Get-RegistryPlace)); $files = Get-InstallFile $x; [void]$scan.Wait(90)
    return Save-ChangeRecord (New-ChangeRecord $x $files $scan $null) $Folder
}

function Invoke-OwnSetup {
    # Notes the changes of a setup that the user starts by hand, without Intune. Install and uninstall.
    param([string]$Folder)
    Write-Host ''; Write-ToolName; Write-Host '  TRACK A SETUP THAT YOU START YOURSELF' -ForegroundColor Cyan
    Write-Wrapped 'Use this to test a setup before you build the Intune package. Track the uninstallation with the same name, then you also see what it leaves behind.' '  ' '' 'Gray'
    $name = "$(Read-Host '  Name of the app (Enter = cancel)')".Trim(); if (-not $name) { return }
    Write-Host '  Getting ready, about 10 seconds. Do not start the setup yet...' -ForegroundColor DarkGray
    Import-ChangeSource; if (-not (Start-Recorder $Folder)) { Write-Host '  Windows does not allow to watch the drive. The files are searched afterwards.' -ForegroundColor Yellow }
    $r = $script:Recorder; $last = $r.Scans[$r.Scans.Count - 1]
    if ($last.Done) { $last = [IntuneAppWatch.RegScan]::Start((Get-RegistryPlace)); $r.Scans = @($r.Scans + $last | Select-Object -Last 2) }
    [void]$last.Wait(120); $r.States = @($r.States + [IntuneAppWatch.SystemState]::Read() | Select-Object -Last 3); $start = Get-Date
    Write-Host ''; Write-Host '  READY. Start your setup now. Press Enter here when it has finished (Esc = cancel).' -ForegroundColor Green
    if (Test-Keyboard) {
        $next = Get-Date
        while ($true) {
            if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true).Key; if ($k -eq 'Enter') { break }; if ($k -eq 'Escape') { Write-Host ''; return } }
            if ((Get-Date) -ge $next) { $next = (Get-Date).AddSeconds(1); $c = Get-FileCount $start; $w = [math]::Max(40, [Console]::WindowWidth - 1); $t = "  $((Get-Date).ToString('HH:mm:ss'))  $([int]$c.Files) new files, $([int]$c.Binaries) programs and DLLs  $($c.Last)"; [Console]::Write("`r" + $t.Substring(0, [math]::Min($w, $t.Length)).PadRight($w)) }
            Start-Sleep -Milliseconds 100
        }
        Write-Host ''
    } else { [void](Read-Host '  Enter') }
    $end = Get-Date; Write-Host '  Comparing...' -ForegroundColor DarkGray
    $what = [pscustomobject]@{ Id = "own-$(Get-NameId $name)"; Name = $name; Kind = 'Own'; Action = ''; Start = $start; End = $end; From = $start; To = $end.AddSeconds(3); ExitCode = ''; Context = 'Own'; Limit = $null }
    Start-Sleep -Seconds 3
    # What was tracked before is not a foreign program: install and uninstall often follow each other directly.
    $state = [IntuneAppWatch.SystemState]::Read(); $files = Get-InstallFile $what -Installs $r.Own; $scan = [IntuneAppWatch.RegScan]::Start((Get-RegistryPlace)); [void]$scan.Wait(120)
    $rec = Save-ChangeRecord (New-ChangeRecord $what $files $scan $state $r.Own) $Folder; $r.Own += $what.From, $what.To
    $r.Scans = @($r.Scans + $scan | Select-Object -Last 2); $r.States = @($r.States + $state | Select-Object -Last 3)
    return $rec
}

function Get-NameId {
    # Same name, same ID, in every PowerShell version.
    param([string]$Name)
    $sha = [Security.Cryptography.SHA256]::Create(); try { $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Name.Trim().ToLowerInvariant())) } finally { $sha.Dispose() }
    return -join ($b[0..3] | ForEach-Object { $_.ToString('x2') })
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDcfr5ksRvHbsCa
# LMgm+CQgbxwi0XHM+FAly6PRPGVkGKCCBBAwggQMMIICdKADAgECAgh1OupobKt1
# 5zANBgkqhkiG9w0BAQsFADApMScwJQYDVQQDEx5JbnR1bmUgQXBwIFdhdGNoIChz
# ZWxmLXNpZ25lZCkwHhcNMjYxMjExMTM1OTM4WhcNMzExMjEyMTM1OTM4WjApMScw
# JQYDVQQDEx5JbnR1bmUgQXBwIFdhdGNoIChzZWxmLXNpZ25lZCkwggGiMA0GCSqG
# SIb3DQEBAQUAA4IBjwAwggGKAoIBgQDg6dLWGK1/naWUsE6fB1N9cSTe9WqCZZvx
# mnQsGUTLOzVwH+yg7+5u6GjZloQJhLosGs3a2cx15V+uPu0WlO9MkYmfrEDiqQlD
# 9OhSrHvGT3y+f30och8jYrGGE/X8n+pnYS6IhZaLYh/+bS8uufUEbAlZ1irTrkUw
# diIZu+CZtTnoUP4D1GplddtLAWPGkEWbPOp1JDX6vs87ksvkK9CISAiyPkFk6jag
# kJtpPBNCKPkMSbeQM9b0xfD4EuhQ2VHwfUJvRxRR3hgR5gFAwgT6d+0cUYvbkOga
# 3wrzb7AENnA2xhHy27uNWLEZ9jvo24VsKCCg4kUIkoGG83f7vMF0z8kSvVVL6tpf
# On6ODp7JydiYDz2xrVCRIdSV9k21IKUWFFmvzSsnxJJEv1SpZiXF5Ka92pRDnyHk
# kF3cZwZnsffrWQsXoIAJlpSN+rpT1ovFoup48Gxea9bLqh7viL4geVOqaLn/DU5l
# W8ob2NTz9FZXApB3G81oAHY+k/SF5o0CAwEAAaM4MDYwDAYDVR0TAQH/BAIwADAO
# BgNVHQ8BAf8EBAMCB4AwFgYDVR0lAQH/BAwwCgYIKwYBBQUHAwMwDQYJKoZIhvcN
# AQELBQADggGBAIwjOadEdtFmho/QOWqF4J3Cy4Wiif5RZgvLf6mUIXbemHC76wzG
# FjPqBIe6/P6FvVqGGJsjyJ1L60sYa7xMvoI6Zfbbxc/XYEiOU4BqG/dL3FeoH0El
# Q2sjjMfhDM0U3vJyqeTcveefJPzwLru1ggtCo6+JQQk08cnILva8izDlBZB0O9h9
# R7THKQur4HpQqeUofamglO9LBWvPlars3k9pmwrXdQHsIhDuSBi4fxLql28r0iZU
# A20fIiLc5ujX7JmoNzTQJQgeHMtMlf7tEBW1cnLZEDSL0ynvltwUNyWQjRhZlEaK
# PZ/QvtderEvlS70J825bUBZKbuw+kVFOf5dzjaFeDJZFrvLLpktwHDIhmK2mWyzq
# e9ZaIvFH1BWAuDUgTlGuL8wdmGcQ7TJIJCmR762J1hmyswWS5d/YaifcuPiqYGcb
# Q4x8zWFMZNW771kJOSGIEmmPX+amvGsO1NdUtc77770Ve6ThQbWAvq31VGrfS61f
# yTFrhsOXwMmV6zGCAmcwggJjAgEBMDUwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBX
# YXRjaCAoc2VsZi1zaWduZWQpAgh1OupobKt15zANBglghkgBZQMEAgEFAKCBhDAY
# BgorBgEEAYI3AgEMMQowCKACgAChAoAAMBkGCSqGSIb3DQEJAzEMBgorBgEEAYI3
# AgEEMBwGCisGAQQBgjcCAQsxDjAMBgorBgEEAYI3AgEVMC8GCSqGSIb3DQEJBDEi
# BCCltyKK+S//1OX3bCLav2WOhe6jFYpQyFd5azZYK6thOTANBgkqhkiG9w0BAQEF
# AASCAYAzuw1+JmLnVCcjWp/W0SSORTPisxPrCSr6BaEjt37R8Kn3zmNmtHXhwx/s
# qJL8SCOTkniDT3ETTC7jxwErBsIvQPs+gXPbG15qV6Jb1Hisn4/KD/GQwkohmdDX
# 0dDTgcMHf+xIvxXE0GXJzDHQjXuRg9KiCEfu2ImzCI7D2lC4KQUNvWGcqs4mafYQ
# wcxvLbd4bi4gRlZ2COSr51BZXiCvxLnSWF8zE5oGNealuMzaIm9UXFLBDSe7Qv5L
# ee8Ba+TqbAFdZLTM6/Aj4f9pNGZgoGg+aqf/9iQyOHRyyMWyZQacdgyuMyivQORV
# vsEoRV5qbtIXvplHkaOVNXusWG0FzcvB5x4myrPmLid40kurfOf1IsU6BMhQjUlY
# jYsMhk7/IR5b9IIvZWYV+kFWax8HcjGTK1cVPZ1dHJy7AvGlQHzStioKKIm60tDh
# JBLj4UBXITbAQaHZz7SeIVhzj9dZ942i55sFXNnqDfudgo9ljfqy1M4mpgfjOVPq
# jAyGYok=
# SIG # End signature block
