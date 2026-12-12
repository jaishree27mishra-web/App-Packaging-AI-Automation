# Database.ps1 - small SQLite database of known errors. One file per computer, created at the first start.
# Uses the SQLite that is part of Windows (winsqlite3.dll), so nothing has to be installed.
#
# What is saved:     real test results only (the installer, download or detection really ran in this attempt).
# What is not saved: running or waiting apps, apps that were already there, missing assignment or requirements,
#                    the same attempt twice, AI answers.
# An error becomes a "known error" when the same behaviour comes back in another attempt: 2 times,
# or 3 times for errors that often go away alone (network, other installation running, cancelled).

$script:DbPath = $null
$script:DbWords = @()
$script:DbSource = @'
using System; using System.Collections.Generic; using System.Collections.Specialized; using System.Runtime.InteropServices; using System.Text;
namespace IntuneAppWatch {
  public sealed class SqliteDb : IDisposable {
    const string L = "winsqlite3.dll"; const CallingConvention C = CallingConvention.StdCall; const DllImportSearchPath S = DllImportSearchPath.System32;
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_open_v2(byte[] file, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_close_v2(IntPtr db);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_busy_timeout(IntPtr db, int ms);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int n, out IntPtr st, IntPtr tail);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_bind_text(IntPtr st, int i, byte[] v, int n, IntPtr free);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_step(IntPtr st);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_finalize(IntPtr st);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_column_count(IntPtr st);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern IntPtr sqlite3_column_name(IntPtr st, int i);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_column_type(IntPtr st, int i);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern long sqlite3_column_int64(IntPtr st, int i);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern IntPtr sqlite3_column_text(IntPtr st, int i);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern int sqlite3_column_bytes(IntPtr st, int i);
    [DllImport(L, CallingConvention = C), DefaultDllImportSearchPaths(S)] static extern IntPtr sqlite3_errmsg(IntPtr db);
    IntPtr db;
    static byte[] Z(string s) { return Encoding.UTF8.GetBytes(s + "\0"); }
    static string Str(IntPtr p, int n) { if (p == IntPtr.Zero) return ""; if (n < 0) { n = 0; while (Marshal.ReadByte(p, n) != 0) n++; } byte[] b = new byte[n]; Marshal.Copy(p, b, 0, n); return Encoding.UTF8.GetString(b); }
    Exception Err() { return new InvalidOperationException("SQLite: " + Str(sqlite3_errmsg(db), -1)); }
    public SqliteDb(string file) { if (sqlite3_open_v2(Z(file), out db, 6, IntPtr.Zero) != 0) { Exception e = Err(); Dispose(); throw e; } sqlite3_busy_timeout(db, 4000); }
    public List<OrderedDictionary> Run(string sql, string[] values) {
      IntPtr st; if (sqlite3_prepare_v2(db, Z(sql), -1, out st, IntPtr.Zero) != 0) throw Err();
      try {
        for (int i = 0; values != null && i < values.Length; i++) { byte[] v = Encoding.UTF8.GetBytes(values[i] ?? ""); byte[] buf = v.Length == 0 ? new byte[1] : v; if (sqlite3_bind_text(st, i + 1, buf, v.Length, new IntPtr(-1)) != 0) throw Err(); }
        List<OrderedDictionary> rows = new List<OrderedDictionary>(); int rc;
        while ((rc = sqlite3_step(st)) == 100) {
          OrderedDictionary r = new OrderedDictionary(StringComparer.OrdinalIgnoreCase);
          for (int c = 0; c < sqlite3_column_count(st); c++) { object o; if (sqlite3_column_type(st, c) == 1) o = sqlite3_column_int64(st, c); else { IntPtr p = sqlite3_column_text(st, c); o = Str(p, sqlite3_column_bytes(st, c)); } r[Str(sqlite3_column_name(st, c), -1)] = o; }
          rows.Add(r);
        }
        if (rc != 101) throw Err();
        return rows;
      } finally { sqlite3_finalize(st); }
    }
    public void Dispose() { if (db != IntPtr.Zero) { sqlite3_close_v2(db); db = IntPtr.Zero; } }
  }
}
'@

function Invoke-Db {
    # Runs one or more statements in one transaction. The file is closed again at once, so OneDrive can sync it.
    # $Work gets a script block to run SQL: & $sql 'SELECT ... WHERE x = ?' value
    param([scriptblock]$Work)
    $db = New-Object IntuneAppWatch.SqliteDb $script:DbPath
    $run = { param([string]$Text) $v = [string[]]@($args | ForEach-Object { "$_" }); foreach ($r in $db.Run($Text, $v)) { [pscustomobject]$r } }
    try {
        [void]$db.Run('BEGIN IMMEDIATE', $null)
        & $Work $run
        [void]$db.Run('COMMIT', $null)
    } finally { $db.Dispose() }
}

function Initialize-Database {
    # Opens or creates the database. A problem here never stops the analysis.
    param([string]$Path, [string[]]$RedactWord)
    $script:DbPath = $null; $out = [pscustomobject]@{ Ok = $false; Created = $false; Path = $Path; Problem = '' }
    try {
        if (-not ('IntuneAppWatch.SqliteDb' -as [type])) { Add-Type -TypeDefinition $script:DbSource -ErrorAction Stop }
        $dir = Split-Path $Path
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop) }
        $out.Created = -not (Test-Path -LiteralPath $Path); $script:DbPath = $Path
        $schema = {
            param($sql)
            & $sql 'CREATE TABLE IF NOT EXISTS Info (Name TEXT PRIMARY KEY, Value TEXT NOT NULL)'
            & $sql 'CREATE TABLE IF NOT EXISTS App (AppKey TEXT PRIMARY KEY, Name TEXT NOT NULL, FirstTest TEXT NOT NULL, LastTest TEXT NOT NULL, Passed INTEGER NOT NULL DEFAULT 0, Failed INTEGER NOT NULL DEFAULT 0)'
            & $sql 'CREATE TABLE IF NOT EXISTS Issue (Id INTEGER PRIMARY KEY, AppKey TEXT NOT NULL, Fingerprint TEXT NOT NULL, Stage TEXT NOT NULL, Code TEXT NOT NULL, Title TEXT NOT NULL, Detail TEXT NOT NULL, IsSpecific INTEGER NOT NULL, IsTransient INTEGER NOT NULL, Seen INTEGER NOT NULL, FirstSeen TEXT NOT NULL, LastSeen TEXT NOT NULL, Settings TEXT NOT NULL, FixedOn TEXT NOT NULL DEFAULT '''', FixFound TEXT NOT NULL DEFAULT '''', MyNote TEXT NOT NULL DEFAULT '''', Articles TEXT NOT NULL DEFAULT '''', UNIQUE (AppKey, Fingerprint))'
            & $sql 'CREATE TABLE IF NOT EXISTS Attempt (AttemptKey TEXT PRIMARY KEY, AppKey TEXT NOT NULL, Started TEXT NOT NULL, Result TEXT NOT NULL, IssueId INTEGER NOT NULL DEFAULT 0)'
            & $sql 'INSERT OR IGNORE INTO Info VALUES (''SchemaVersion'', ''1''), (''Computer'', ?), (''Created'', ?)' $env:COMPUTERNAME (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            # Clean up: an error that was seen only once, has no fix and no note is noise after 90 days.
            & $sql 'DELETE FROM Issue WHERE Seen < 2 AND FixFound = '''' AND MyNote = '''' AND LastSeen < ?' (Get-Date).AddDays(-90).ToString('yyyy-MM-dd HH:mm:ss')
            & $sql 'DELETE FROM Attempt WHERE Started < ?' (Get-Date).AddDays(-365).ToString('yyyy-MM-dd HH:mm:ss')
        }
        try { Invoke-Db $schema | Out-Null }
        catch {
            if ($_.Exception.GetBaseException().Message -notmatch 'not a database|malformed') { throw }
            # Damaged file: keep it under another name and start a new one.
            Move-Item -LiteralPath $Path -Destination "$Path.damaged-$((Get-Date).ToString('yyyyMMdd-HHmmss'))" -ErrorAction Stop
            $out.Created = $true; Invoke-Db $schema | Out-Null
        }
        $script:DbWords = Get-RedactionList $RedactWord ''
        $out.Ok = $true
    } catch { $script:DbPath = $null; $out.Problem = $_.Exception.GetBaseException().Message }
    return $out
}

function Get-AppKey {
    # "Contoso Reader 1.0 x64" and "Contoso Reader 1.1" are the same app, so knowledge survives a new version.
    param([string]$Name)
    $w = @($Name.ToLowerInvariant() -split '[\s_]+' | Where-Object { $_ -and $_ -notmatch '^\(?v?\d+([\.,\-]\d+)*\)?$' -and $_ -notmatch '^\(?(x64|x86|arm64|amd64|64-?bit|32-?bit|win32|copy|test|-)\)?$' })
    if ($w.Count) { return ($w -join ' ') } else { return $Name.Trim().ToLowerInvariant() }
}

function Get-AppSetting {
    # Settings that a packager changes to fix an app. Used to find out what solved an error.
    param($Analysis)
    $p = $Analysis.State.Policy; $ex = ConvertFrom-JsonList "$($p.InstallEx)" | Select-Object -First 1
    $hash = { param($t) if (-not $t) { return '' }; $h = [Security.Cryptography.SHA256]::Create(); try { -join ($h.ComputeHash([Text.Encoding]::UTF8.GetBytes("$t"))[0..3] | ForEach-Object { $_.ToString('x2') }) } finally { $h.Dispose() } }
    [ordered]@{
        'Install command' = Protect-Text "$($p.InstallCommandLine)" $script:DbWords -KeepId
        'Runs as' = $(if ($ex) { if ([int]$ex.RunAs -eq 0) { 'User' } else { 'System' } } else { '' })
        'Detection rule' = ((@($Analysis.Rules | ForEach-Object { if ($_.Script) { "Script $(& $hash $_.Script)" } else { $_.Rule } })) -join '; ')
        'Setup file' = "$($p.SetUpFilePath)"
        'Max run time' = $(if ($ex) { "$($ex.MaxRunTimeInMinutes) min" } else { '' })
        'Return codes' = ((@(ConvertFrom-JsonList "$($p.ReturnCodes)" | ForEach-Object { "$($_.ReturnCode)=$($_.Type)" })) -join ' ')
        'App name' = "$($p.Name)"; 'App ID' = "$($p.Id)"; 'App revision' = "$($p.Version)"
    }
}

function ConvertTo-Behaviour {
    # Removes everything that changes from run to run (times, IDs, numbers, paths), so the same error looks the same.
    param([string]$Line)
    $t = $Line.ToLowerInvariant() -replace '\{?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\}?', '#' -replace '[a-z]:\\[^\s"'']+\\', '' -replace '0x[0-9a-f]+', '#' -replace '\d+', '#' -replace '[^\p{L}#]+', ' '
    $t = $t.Trim(); return $t.Substring(0, [math]::Min(120, $t.Length))
}

$script:TransientCodes = @('112', '1223', '1500', '1601', '1602', '1618', '60012', '0x80072EE7', '0x80072EFD', '0x80072EE2', '0x80072EFE', '0x80D02002', '0x8A150008', '0x8A150101', '0x8A150102', '0x8A150103', '0x8A150105', '0x8A150106', '0x8A150107', '0x8A15010C', 'MSI1500', 'MSI1306')

function Get-IssueSignature {
    # The fingerprint of a failure: stage + code + real cause from the installer log. Returns nothing when it is noise.
    param($Analysis)
    $v = $Analysis.Verdict
    if ($v.Status -ne 'FAILED' -or -not $v.Tested -or -not $v.From) { return }
    $code = if ($v.Code) { if ($null -ne $v.Code.Win32) { "$($v.Code.Win32)" } else { $v.Code.Hex } } else { '' }
    $cause = ''; $detail = ''; $title = $v.Headline; $stage = $v.Stage; $transient = $script:TransientCodes -contains $code
    $block = $Analysis.Events | Where-Object { $_.Block -and $_.Related } | Select-Object -Last 1
    $log = $Analysis.PackageLogs | Where-Object { $_.InWindow -and $_.Lines.Count } | Sort-Object @{ e = { [bool]$_.Code }; Descending = $true } | Select-Object -First 1
    if ($block) { $cause = "blocked:$($block.Log)"; $detail = $block.Message }
    elseif ($stage -eq 'Detection') { $cause = 'rule:' + (@($Analysis.Rules | Where-Object { $_.Result -ne 'Match' } | ForEach-Object { if ($_.Script) { 'script' } else { $_.Rule } }) -join ';'); $detail = (@($Analysis.Rules | Where-Object { $_.Result -ne 'Match' } | ForEach-Object { "$($_.Rule) | $($_.Actual)" }) -join '; ') }
    elseif ($Analysis.Suspect -and $Analysis.Suspect.Named -and $Analysis.Suspect.Certainty -ne 'low' -and $Analysis.Suspect.Kind -ne 'Crash' -and -not ($log -and $log.Kind -eq 'MSI log' -and $log.Code)) {
        # The same missing file is the same error, also in another app. Temporary names of the MSI change every time.
        $x = $Analysis.Suspect; $cause = "file:$($x.Kind):" + ($x.Name.ToLowerInvariant() -replace '^msi[0-9a-f]+\.tmp$', "msi.tmp $($x.Detail)".Trim()); $detail = $x.Quote; $title = $x.Line.TrimEnd('.')
    }
    elseif ($log) {
        if ($log.Kind -eq 'MSI log' -and $log.Code) { $cause = "MSI$($log.Code)"; $detail = "$($log.Lines | Where-Object { $_ -match "\b$($log.Code)\b" } | Select-Object -First 1)"; $mi = Get-MsiMessageInfo $log.Code; if ($mi.Known) { $title = $mi.Title }; if ($script:TransientCodes -contains $cause) { $transient = $true } }
        else { $line = if ($log.Code) { $log.Lines | Where-Object { $_ -match [regex]::Escape("$($log.Code)") } | Select-Object -First 1 } else { $log.Lines | Select-Object -First 1 }; $detail = "$line"; $cause = "log:$($log.Code):" + (ConvertTo-Behaviour "$line") }
    }
    elseif ($v.Headline -match 'did not finish') { $cause = 'timeout' }
    if (-not $code -and -not $cause) { return }
    $detail = Protect-Text ($detail -replace '\s+', ' ').Trim() $script:DbWords
    [pscustomobject]@{ Fingerprint = "$stage|$code|$cause"; Stage = $stage; Code = $(if ($v.Code) { $v.Code.Display } else { '' }); Title = $title; Detail = $detail.Substring(0, [math]::Min(400, $detail.Length))
        Specific = [bool]($cause -and $stage -ne 'Detection' -and $cause -ne 'timeout'); Transient = [bool]$transient }
}

function Test-KnownIssue { param($Issue) return ([int]$Issue.Seen -ge $(if ([int]$Issue.IsTransient) { 3 } else { 2 })) }

function Get-KnownIssue {
    # What the database knows about this failure, before the current attempt is added.
    param($Analysis)
    if (-not $script:DbPath) { return $null }
    $sig = Get-IssueSignature $Analysis; if (-not $sig) { return $null }
    $key = Get-AppKey $Analysis.State.Name
    $r = [pscustomobject]@{ Signature = $sig; Issue = $null; Others = @(); Saved = ''; Known = $false }
    try {
        $r.Issue = Invoke-Db { param($sql) & $sql 'SELECT * FROM Issue WHERE AppKey = ? AND Fingerprint = ?' $key $sig.Fingerprint } | Select-Object -First 1
        # The same cause in another app helps only when the cause is specific. A plain 1603 says nothing.
        if ($sig.Specific) { $r.Others = @(Invoke-Db { param($sql) & $sql 'SELECT a.Name, i.Seen, i.LastSeen, i.FixedOn, i.FixFound, i.MyNote FROM Issue i JOIN App a ON a.AppKey = i.AppKey WHERE i.Fingerprint = ? AND i.AppKey <> ? ORDER BY (i.MyNote <> '''') DESC, (i.FixFound <> '''') DESC, i.Seen DESC LIMIT 3' $sig.Fingerprint $key }) }
    } catch { Write-Verbose "Database not readable: $($_.Exception.Message)" }
    return $r
}

function Compare-AppSetting {
    param([string]$OldJson, $New)
    $old = ConvertFrom-JsonList $OldJson | Select-Object -First 1; if (-not $old) { return '' }
    $d = foreach ($k in $New.Keys) { if ($k -in 'App ID', 'App revision', 'App name') { continue }; if ("$($old.$k)" -ne "$($New[$k])") { "${k}: $($old.$k) -> $($New[$k])" } }
    if ($d) { return ($d -join "`n") }
    if ("$($old.'App ID')" -ne $New['App ID'] -or "$($old.'App revision')" -ne $New['App revision']) { return 'Same settings, but a new app or new package content in Intune.' }
    return 'Nothing changed in the app. The error was probably temporary or fixed on the device.'
}

function Save-TestResult {
    # Adds the result of a real test. Returns one sentence about what was saved, or nothing.
    param($Analysis)
    $v = $Analysis.Verdict
    if (-not $script:DbPath -or -not $v.Tested -or -not $v.From -or $v.Status -notin 'FAILED', 'SUCCESS') { return '' }
    $sig = if ($v.Status -eq 'FAILED') { Get-IssueSignature $Analysis } else { $null }
    if ($v.Status -eq 'FAILED' -and -not $sig) { return '' }
    $st = $Analysis.State; $key = Get-AppKey $st.Name; $start = $v.From.ToString('yyyy-MM-dd HH:mm:ss'); $attempt = "$($st.Id)|$start"; $set = Get-AppSetting $Analysis; $json = $set | ConvertTo-Json -Compress
    $links = ''; if ($Analysis.Web -and $Analysis.Web.Articles.Count) { $links = ConvertTo-Json -Compress -InputObject @($Analysis.Web.Articles | Select-Object -First 3 | ForEach-Object { [ordered]@{ Title = $_.Title; Url = $_.Url; Source = $_.Source; Tier = $_.Tier } }) }
    try {
        return (Invoke-Db {
                param($sql)
                $had = & $sql 'SELECT Result, IssueId FROM Attempt WHERE AttemptKey = ?' $attempt
                if ($had) { if ($links) { & $sql 'UPDATE Issue SET Articles = ? WHERE Id = ?' $links $had.IssueId }; return 'This attempt is already in the database.' }
                & $sql 'INSERT OR IGNORE INTO App (AppKey, Name, FirstTest, LastTest) VALUES (?, ?, ?, ?)' $key $st.Name $start $start
                if ($sig) {
                    & $sql 'UPDATE App SET Failed = Failed + 1, Name = ?, LastTest = MAX(LastTest, ?) WHERE AppKey = ?' $st.Name $start $key
                    & $sql 'INSERT OR IGNORE INTO Issue (AppKey, Fingerprint, Stage, Code, Title, Detail, IsSpecific, IsTransient, Seen, FirstSeen, LastSeen, Settings) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)' $key $sig.Fingerprint $sig.Stage $sig.Code $sig.Title $sig.Detail ([int]$sig.Specific) ([int]$sig.Transient) $start $start $json
                    & $sql 'UPDATE Issue SET Seen = Seen + 1, LastSeen = MAX(LastSeen, ?), FirstSeen = MIN(FirstSeen, ?), FixedOn = '''', Settings = ?, Detail = ?, Articles = CASE WHEN ? <> '''' THEN ? ELSE Articles END WHERE AppKey = ? AND Fingerprint = ?' $start $start $json $sig.Detail $links $links $key $sig.Fingerprint
                    $i = & $sql 'SELECT Id, Seen, IsTransient FROM Issue WHERE AppKey = ? AND Fingerprint = ?' $key $sig.Fingerprint
                    & $sql 'INSERT INTO Attempt VALUES (?, ?, ?, ?, ?)' $attempt $key $start 'FAILED' $i.Id
                    if (Test-KnownIssue $i) { return "Saved as known error, seen $($i.Seen) times with the same behaviour." }
                    return "Noted. It becomes a known error when the same behaviour comes back$(if ([int]$i.IsTransient) { ' (often temporary, so 3 times are needed)' })."
                }
                & $sql 'UPDATE App SET Passed = Passed + 1, Name = ?, LastTest = MAX(LastTest, ?) WHERE AppKey = ?' $st.Name $start $key
                & $sql 'INSERT INTO Attempt VALUES (?, ?, ?, ?, 0)' $attempt $key $start 'SUCCESS'
                $open = @(& $sql 'SELECT Id, Title, Settings FROM Issue WHERE AppKey = ? AND FixedOn = '''' AND LastSeen < ?' $key $start)
                foreach ($o in $open) { & $sql 'UPDATE Issue SET FixedOn = ?, FixFound = ? WHERE Id = ?' $start (Compare-AppSetting $o.Settings $set) $o.Id }
                if ($open.Count) { return "Solved: $(($open | ForEach-Object { $_.Title }) -join '; '). What changed: $((Compare-AppSetting $open[$open.Count - 1].Settings $set) -replace "`n", '; ')" }
                return 'Successful test saved.'
            } | Select-Object -Last 1)
    } catch { return "Not saved: $($_.Exception.GetBaseException().Message)" }
}

function Set-IssueNote {
    # The packager's own note: how the error was solved.
    param($Analysis, [string]$Note)
    if (-not $script:DbPath -or -not $Note.Trim()) { return $false }
    $key = Get-AppKey $Analysis.State.Name; $sig = Get-IssueSignature $Analysis; $n = $Note.Trim()
    try {
        $row = Invoke-Db { param($sql)
            # After a success the note belongs to the error that was solved last.
            $x = if ($sig) { & $sql 'SELECT Id FROM Issue WHERE AppKey = ? AND Fingerprint = ?' $key $sig.Fingerprint } else { & $sql 'SELECT Id FROM Issue WHERE AppKey = ? ORDER BY LastSeen DESC LIMIT 1' $key }
            if ($x) { & $sql 'UPDATE Issue SET MyNote = ? WHERE Id = ?' $n $x.Id; $x }
        }
        return [bool]$row
    } catch { return $false }
}

function Write-DatabaseList {
    # Shows what the database knows. Errors seen only once are listed as "not confirmed".
    param([string]$Name)
    if (-not $script:DbPath) { Write-Host '  The database is not available.' -ForegroundColor Yellow; return }
    $like = if ($Name) { "%$(Get-AppKey $Name)%" } else { '%' }
    $apps = @(Invoke-Db { param($sql) & $sql 'SELECT * FROM App WHERE AppKey LIKE ? ORDER BY LastTest DESC' $like })
    Write-Host ''; Write-Host "  Database: $($script:DbPath)" -ForegroundColor DarkGray
    if (-not $apps.Count) { Write-Host '  No test results yet.' -ForegroundColor Yellow; return }
    foreach ($a in $apps) {
        Write-Host ''; Write-Host "  $($a.Name)" -NoNewline -ForegroundColor White; Write-Host "   tests passed $($a.Passed), failed $($a.Failed), last $($a.LastTest.Substring(0, 16))" -ForegroundColor DarkGray
        foreach ($i in @(Invoke-Db { param($sql) & $sql 'SELECT * FROM Issue WHERE AppKey = ? ORDER BY Seen DESC, LastSeen DESC' $a.AppKey })) {
            $state = if ($i.FixedOn) { 'solved' } elseif (Test-KnownIssue $i) { 'known error' } else { 'not confirmed' }
            Write-Wrapped "[$state, $($i.Seen)x] $($i.Code) $($i.Title)" '    ' '' $(if ($i.FixedOn) { 'Green' } elseif ($state -eq 'known error') { 'Red' } else { 'Gray' })
            if ($i.Detail) { Write-Wrapped $i.Detail '      ' '' 'DarkGray' }
            if ($i.FixFound) { Write-Wrapped "Changed before it worked: $($i.FixFound -replace "`n", '; ')" '      ' }
            if ($i.MyNote) { Write-Wrapped "Your note: $($i.MyNote)" '      ' '' 'Cyan' }
        }
    }
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAf/WPH3xKjy7at
# fAiDtAPH2hhKfym5u7IjeySB3aCwvqCCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCDqen0QRnI/Abfjk266Q8QDDVYk/0uinSmrztGIVHDkkjANBgkqhkiG9w0BAQEF
# AASCAYAPAyoOJxhqtN8FDhoFh+YtyWY754LfWopo03fVojY4MHTiSLNgvzJWU/9P
# S7PyApf8iyfg6tD4nkUBM23S/qDMm0ArJrVfJPYJfaZGUIclXguTkpwUjE2TouL8
# uNihUep4K2HmjF84R6bnGXizHzI20v244NuQSTjaYBUqzkGMMb7t28Ux15v/GOEi
# LkiPgrdCb1FCF+GVdrM1p20SHmG34FcPXpLkwYiROz6l3Pr5PPTDdT6L9CYnNcR5
# /0lo0cADVAzejJaweui+Q4aOOAeAH3MMyhsZvhkqQxfW/9BOvnCPcGjPUeLo30gq
# wXHJ81lQ8RkYyf4V69oa2Igex5AcJAK2SPUDIJjZFECw0bjumdMbQ0hLaij41k5M
# lAYLpivjUAauQcpBrkYzn4wsWldpnvTdipmhg0Z6Am6Z1Cp3FHbfL9ZSs0mFQf8N
# +GVTY/a0FuWXNt044ZcYvKIJ8jnygugt9HkVb1yUYqzqsRSY3NDAPf30CvY/nLLL
# SFoH0FU=
# SIG # End signature block
