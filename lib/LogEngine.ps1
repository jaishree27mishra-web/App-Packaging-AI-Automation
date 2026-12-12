# LogEngine.ps1 - reads the IME logs (live, with log rotation) and builds the install story of every app.

$script:EntryRx = New-Object System.Text.RegularExpressions.Regex ('<!\[LOG\[(?<m>.*?)\]LOG\]!><time="(?<t>[^"]*)" date="(?<d>[^"]*)" component="(?<c>[^"]*)" context="[^"]*" type="(?<y>\d*)"[^>]*>', 'Singleline, Compiled')
$script:GuidRx = New-Object System.Text.RegularExpressions.Regex ('[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', 'Compiled')
$script:Inv = [Globalization.CultureInfo]::InvariantCulture

function ConvertTo-LogTime {
    param([string]$Date, [string]$Time)
    if ($Time -notmatch '^(\d{1,2}:\d{2}:\d{2})(\.\d{1,3})?') { return $null }
    $clock = $Matches[1]; $ms = 0
    if ($Matches[2]) { $ms = [int]($Matches[2].TrimStart('.').PadRight(3, '0')) }
    $out = [datetime]::MinValue
    if ([datetime]::TryParseExact("$Date $clock", 'M-d-yyyy H:mm:ss', $script:Inv, 'None', [ref]$out)) { return $out.AddMilliseconds($ms) }
    return $null
}

function ConvertTo-LooseDate {
    # GRS dates are written in the culture of the device. Try invariant first, then the local culture.
    param([string]$Text)
    $out = [datetime]::MinValue
    if ([datetime]::TryParse($Text, $script:Inv, 'AssumeUniversal, AdjustToUniversal', [ref]$out)) { return $out.ToLocalTime() }
    if ([datetime]::TryParse($Text, [Globalization.CultureInfo]::CurrentCulture, 'AssumeUniversal, AdjustToUniversal', [ref]$out)) { return $out.ToLocalTime() }
    return $null
}

function ConvertFrom-JsonList {
    # Windows PowerShell 5.1 returns a JSON array as one object. This always returns the single items.
    param([string]$Json)
    if ([string]::IsNullOrWhiteSpace($Json)) { return }
    try { $x = ConvertFrom-Json -InputObject $Json -ErrorAction Stop } catch { return }
    foreach ($i in $x) { $i }
}

function Read-SharedText {
    # Opens a file that another process is writing to. Optionally only the last part of it.
    param([string]$Path, [int64]$TailBytes = 0)
    $fs = $null; $sr = $null
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
        $enc = [Text.Encoding]::UTF8
        if ($TailBytes -gt 0 -and $fs.Length -gt $TailBytes) {
            $b0 = $fs.ReadByte(); $b1 = $fs.ReadByte()
            if ($b0 -eq 0xFF -and $b1 -eq 0xFE) { $enc = [Text.Encoding]::Unicode }
            $pos = $fs.Length - $TailBytes
            [void]$fs.Seek($pos - ($pos % 2), 'Begin')
        }
        $sr = New-Object IO.StreamReader($fs, $enc, $true)
        return $sr.ReadToEnd()
    } catch { return '' } finally { if ($sr) { $sr.Dispose() } elseif ($fs) { $fs.Dispose() } }
}

function New-LogReader {
    param([string]$Path)
    [pscustomobject]@{ Path = $Path; Position = [int64]0; Decoder = [Text.Encoding]::UTF8.GetDecoder(); Carry = ''; Context = @() }
}

function Read-FromPosition {
    param([string]$Path, [int64]$Position, $Decoder)
    $fs = $null
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
        $len = $fs.Length
        if ($len -le $Position) { return [pscustomobject]@{ Text = ''; Position = $Position } }
        [void]$fs.Seek($Position, 'Begin')
        $buf = New-Object byte[] ([int]($len - $Position)); $got = 0
        while ($got -lt $buf.Length) { $r = $fs.Read($buf, $got, $buf.Length - $got); if ($r -le 0) { break }; $got += $r }
        $chars = New-Object char[] ($Decoder.GetCharCount($buf, 0, $got))
        $n = $Decoder.GetChars($buf, 0, $got, $chars, 0)
        return [pscustomobject]@{ Text = (New-Object string($chars, 0, $n)); Position = $Position + $got }
    } catch { return [pscustomobject]@{ Text = ''; Position = $Position } } finally { if ($fs) { $fs.Dispose() } }
}

function Read-NewText {
    # Returns only what was added since the last call. Handles the IME rename to <name>-<date>.log when a log is full.
    param($Reader)
    if (-not (Test-Path -LiteralPath $Reader.Path)) { return '' }
    $text = ''
    $len = (Get-Item -LiteralPath $Reader.Path).Length
    if ($len -lt $Reader.Position) {
        $base = [IO.Path]::GetFileNameWithoutExtension($Reader.Path)
        $old = Get-ChildItem -LiteralPath (Split-Path $Reader.Path) -Filter "$base-*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($old -and $old.Length -ge $Reader.Position) { $text = (Read-FromPosition $old.FullName $Reader.Position $Reader.Decoder).Text }
        $Reader.Position = [int64]0
        $Reader.Decoder.Reset()
    }
    $r = Read-FromPosition $Reader.Path $Reader.Position $Reader.Decoder
    $Reader.Position = $r.Position
    return $text + $r.Text
}

function Import-PolicyText {
    # Finds "Get policies = [...]" and keeps the newest policy of each app.
    param([string]$Text, [hashtable]$Policies)
    $added = 0; $at = 0
    while (($at = $Text.IndexOf('Get policies = [{', $at, [StringComparison]::Ordinal)) -ge 0) {
        $s = $Text.IndexOf('[{', $at, [StringComparison]::Ordinal)
        $e = $Text.IndexOf(']LOG]!>', $s, [StringComparison]::Ordinal)
        if ($e -lt 0) { break }
        foreach ($p in (ConvertFrom-JsonList $Text.Substring($s, $e - $s))) { if ($p.Id) { $Policies["$($p.Id)".ToLowerInvariant()] = $p; $added++ } }
        $at = $e
    }
    return $added
}

function Get-NameToken {
    # Words that identify an app. Filler words are ignored so "Contoso Reader 1.0 English" still finds its logs.
    param([string]$Name)
    $stop = 'the', 'and', 'for', 'inc', 'ltd', 'gmbh', 'corp', 'software', 'multilanguage', 'english', 'german', 'version', 'x64', 'x86', 'system', 'user', 'app', 'apps', 'application', 'microsoft', 'windows', 'client', 'gpl'
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($w in ($Name -split '[^\p{L}\p{Nd}\.\+]+')) {
        $t = $w.Trim('.').ToLowerInvariant()
        if ($t.Length -lt 2 -or $stop -contains $t) { continue }
        if (-not $out.Contains($t)) { $out.Add($t) }
    }
    return , $out.ToArray()
}

function Get-TokenScore {
    # Share of the app name tokens that appear in a text (0 to 1). At least one real word must match.
    param([string[]]$Tokens, [string]$Text)
    if (-not $Tokens -or -not $Text) { return 0.0 }
    $flat = ($Text.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]', '')
    $hit = 0; $word = $false
    foreach ($t in $Tokens) {
        $f = $t -replace '[^\p{L}\p{Nd}]', ''
        if ($f.Length -ge 2 -and $flat.Contains($f)) { $hit++; if ($f -match '\p{L}{3,}') { $word = $true } }
    }
    if (-not $word) { return 0.0 }
    return [double]$hit / $Tokens.Count
}

function Find-App {
    # Matches a typed name or app ID against the policies. Best match first, assigned apps before unassigned ones.
    param([string]$Name, [hashtable]$Policies)
    $n = $Name.Trim()
    if ($n -match '^\{?([0-9a-fA-F-]{36})\}?$') { $p = $Policies[$Matches[1].ToLowerInvariant()]; if ($p) { return $p }; return }
    $words = @($n.ToLowerInvariant() -split '\s+' | Where-Object { $_ })
    $found = foreach ($p in $Policies.Values) {
        $pn = "$($p.Name)".ToLowerInvariant(); $score = 0
        if ($pn -eq $n.ToLowerInvariant()) { $score = 100 }
        elseif ($pn.Contains($n.ToLowerInvariant())) { $score = 80 }
        elseif (@($words | Where-Object { -not $pn.Contains($_) }).Count -eq 0) { $score = 60 }
        if ($score) { if ([int]$p.Intent -ne 0) { $score += 10 }; [pscustomobject]@{ Score = $score; Policy = $p } }
    }
    $found | Sort-Object @{ e = 'Score'; Descending = $true }, @{ e = { $_.Policy.Name } } | ForEach-Object { $_.Policy }
}

function Get-TypoCount {
    # Number of letters that must change to turn one word into the other.
    param([string]$A, [string]$B)
    $row = 0..$B.Length
    for ($i = 1; $i -le $A.Length; $i++) {
        $old = $row[0]; $row[0] = $i
        for ($j = 1; $j -le $B.Length; $j++) { $keep = $row[$j]; $cost = if ($A[$i - 1] -eq $B[$j - 1]) { 0 } else { 1 }; $row[$j] = [math]::Min([math]::Min($row[$j] + 1, $row[$j - 1] + 1), $old + $cost); $old = $keep }
    }
    return $row[$B.Length]
}

function Find-SimilarApp {
    # For a name that matches no app: other spelling (7zip), first letters (vsc), small typing errors, or only some of the words. The user always confirms the result.
    param([string]$Name, [hashtable]$Policies)
    $words = @($Name.ToLowerInvariant() -split '[^\p{L}\p{Nd}]+' | Where-Object { $_.Length -ge 3 -and $_ -notin 'app', 'the', 'for', 'and', 'version' })
    $whole = $Name.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]', ''
    if (-not $words.Count -or $whole.Length -lt 3) { return }
    $found = foreach ($p in $Policies.Values) {
        $parts = @("$($p.Name)".ToLowerInvariant() -split '[^\p{L}\p{Nd}]+' | Where-Object { $_ }); if (-not $parts.Count) { continue }
        $joined = $parts -join ''; $first = -join @($parts | ForEach-Object { $_[0] }); $sum = 0
        if ($joined.Contains($whole)) { $sum = $words.Count }
        else {
            foreach ($w in $words) {
                if ($joined.Contains($w)) { $sum += 1; continue }
                if ($w.Length -le 5 -and $first.Contains($w)) { $sum += 0.8; continue }
                $max = if ($w.Length -ge 7) { 2 } elseif ($w.Length -ge 5) { 1 } else { 0 }; if (-not $max) { continue }
                foreach ($x in $parts) {
                    if ($x.Length -lt $w.Length - $max) { continue }
                    # A longer word of the name is compared with its beginning too.
                    if ((Get-TypoCount $w $x.Substring(0, [math]::Min($x.Length, $w.Length))) -le $max -or ([math]::Abs($x.Length - $w.Length) -le $max -and (Get-TypoCount $w $x) -le $max)) { $sum += 0.7; break }
                }
            }
        }
        $score = $sum / $words.Count
        if ($score -ge 0.5) { [pscustomobject]@{ Score = $score; Policy = $p } }
    }
    $found | Sort-Object @{ e = 'Score'; Descending = $true }, @{ e = { [int]$_.Policy.Intent -eq 0 } }, @{ e = { $_.Policy.Name } } | ForEach-Object { $_.Policy }
}

# A line that means: Intune really works on the app (download or installation), not only a routine check.
$script:ActivityRx = New-Object System.Text.RegularExpressions.Regex ('File to the Job|AppDownloadExecutor\]|===Step=== Execute retry|^\[Win32App\] lpExitCode|WinGetAppExecutionExecutor\]|Reset GRS value for app|\bbytes \d+/\d+|(?i:fail\w* to (download|unzip|decrypt|extract))', 'Compiled')

function Split-LogEntry {
    # Sorts new log lines to the apps they belong to. Download and exit code lines often do not contain the app ID.
    # They belong to the app that was named last in the same log, so every reader remembers this app as context.
    param([string]$Text, $Reader, $Session, [hashtable]$Target)
    $all = $Reader.Carry + $Text
    if (-not $all) { return }
    $e = $null; $last = 0; $source = [IO.Path]::GetFileName($Reader.Path); $known = $Session.Policies
    foreach ($m in $script:EntryRx.Matches($all)) {
        $last = $m.Index + $m.Length
        $msg = $m.Groups['m'].Value
        if ($msg.Length -gt 60000) { continue }
        $ids = @()
        foreach ($g in $script:GuidRx.Matches($msg)) { if ($known.ContainsKey($g.Value)) { $id = $g.Value.ToLowerInvariant(); if ($ids -notcontains $id) { $ids += $id } } }
        if ($ids.Count) { $Reader.Context = $ids }
        $tagged = $msg.IndexOf('[Win32App', [StringComparison]::Ordinal) -ge 0
        if ($tagged -and $msg -match 'application poller (starts|stopped)|Requesting (required|available) apps|\[Win32AppAsync\] (Starting|End) app check in') {
            $Reader.Context = @(); $t = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value
            if ($t -and $t -gt $Session.LastCheckin) { $Session.LastCheckin = $t }
            continue
        }
        if (-not $Reader.Context.Count) { continue }
        if ($msg.IndexOf('Reading GRS values', [StringComparison]::Ordinal) -ge 0) { continue }
        if (-not $tagged -and ($msg -notmatch 'ProcessMonitor|AgentExecutor|StatusService|\bDO |Delivery|File to the Job|JobTransferred|JobError|jobs? to complete|\bjob [0-9a-fA-F-]{36}' -or $msg -match 'remediationScript| -proxy |Proxy Poller')) { continue }
        # The time is converted later, only for the apps that are really looked at. This makes the start much faster.
        $e = [pscustomobject]@{ Seq = ($Session.Seq++); Time = $null; Day = $m.Groups['d'].Value; Clock = $m.Groups['t'].Value; Type = [int]("0" + $m.Groups['y'].Value); Source = $source; Message = $msg }
        $busy = $script:ActivityRx.IsMatch($msg)
        foreach ($id in $Reader.Context) {
            if (-not $Target.ContainsKey($id)) { $Target[$id] = New-Object System.Collections.Generic.List[object] }
            $Target[$id].Add($e)
            if ($busy) { $Session.Active[$id] = $true }
        }
    }
    if ($e) { $t = ConvertTo-LogTime $e.Day $e.Clock; if ($t -and $t -gt $Session.LastTime) { $Session.LastTime = $t } }
    $rest = $all.Substring($last)
    $open = $rest.IndexOf('<![LOG[', [StringComparison]::Ordinal)
    $Reader.Carry = if ($open -ge 0) { $rest.Substring($open) } else { '' }
}

function Select-InOrder {
    # Adds the time and sorts the lines of several logs into one story.
    param([object[]]$Entries)
    foreach ($e in $Entries) { if (-not $e.Time) { $e.Time = ConvertTo-LogTime $e.Day $e.Clock } }
    $Entries | Sort-Object @{ e = { if ($_.Time) { $_.Time } else { [datetime]::MinValue } } }, Seq
}

function Get-AppState {
    # Builds the story of one app from its log lines the first time it is needed, then keeps it up to date.
    param($Session, [string]$Id)
    $k = $Id.ToLowerInvariant()
    if (-not $Session.States.ContainsKey($k)) {
        $state = New-AppState $Session.Policies[$k]; $state.LastCheckin = $Session.LastCheckin
        if ($Session.Entries.ContainsKey($k)) { foreach ($e in (Select-InOrder $Session.Entries[$k].ToArray())) { Update-AppState $state $e }; $Session.Entries.Remove($k) }
        $Session.States[$k] = $state
    }
    return $Session.States[$k]
}
function New-AppState {
    param($Policy)
    [pscustomobject]@{
        Policy = $Policy; Id = "$($Policy.Id)"; Name = "$($Policy.Name)"; Intent = [int]$Policy.Intent
        Timeline = New-Object System.Collections.Generic.List[object]; Attempts = New-Object System.Collections.Generic.List[object]; Open = $null
        Evidence = New-Object System.Collections.Generic.List[object]; DetectionNotes = New-Object System.Collections.Generic.List[string]
        CycleStart = $null; Detection = $null; DetectionTime = $null; DetectionError = $null; Applicability = $null
        InGrs = $false; GrsTime = $null; ScheduleStart = $null; BlockedBy = $null; NoAction = $false; Desired = $null; CycleDone = $false
        Download = $null; LastDownload = $null; Active = $null; Report = $null; LastEntry = $null; LastCheckin = $null
    }
}

function New-Download { param($Time) [pscustomobject]@{ Start = $Time; Percent = 0; TotalMB = $null; WaitMinutes = $null; Error = $null; ErrorCode = $null; Time = $Time } }

function Get-DownloadText {
    param($Download)
    if (-not $Download) { return 'Intune is preparing the installation' }
    if ($Download.Percent -ge 100) { return 'Content is ready, the installer starts next' }
    return "Content is downloading$(if ($Download.Percent) { " ($($Download.Percent)%$(if ($Download.TotalMB) { " of $($Download.TotalMB) MB" }))" })"
}

function Add-Story {
    param($State, $Time, [string]$Stage, [string]$Text, [ValidateSet('Info', 'Good', 'Warn', 'Bad')][string]$Level = 'Info')
    $n = $State.Timeline.Count
    if ($n -and $State.Timeline[$n - 1].Text -eq $Text) { return }
    if ($n -and $Stage -eq 'Download' -and $Text -like 'Downloading*' -and $State.Timeline[$n - 1].Text -like 'Downloading*') { $State.Timeline[$n - 1].Text = $Text; return }
    $State.Timeline.Add([pscustomobject]@{ Time = $Time; Stage = $Stage; Text = $Text; Level = $Level; Shown = $false })
}

function Get-ReturnCodeType {
    # 0 Failed, 1 Success, 2 Soft reboot, 3 Hard reboot, 4 Retry. Null when the admin did not map the code.
    param($Policy, [int64]$Code)
    foreach ($r in (ConvertFrom-JsonList "$($Policy.ReturnCodes)")) { if ([int64]$r.ReturnCode -eq $Code) { return [int]$r.Type } }
    return $null
}

function Start-Attempt {
    param($State, $Time, [bool]$WinGet = $false)
    $a = [pscustomobject]@{ Start = $Time; End = $null; Runs = New-Object System.Collections.Generic.List[object]; TimeoutMinutes = $null; Status = $null
        DetectionAfter = $null; NotDetectedAfterSuccess = $false; GaveUp = $false; WinGet = $WinGet; WinGetResult = $null; ErrorCode = $null; RebootNeeded = $false; ReportState = 0; ReportCode = $null }
    $ex = ConvertFrom-JsonList "$($State.Policy.InstallEx)" | Select-Object -First 1
    if ($ex -and [int]$ex.MaxRunTimeInMinutes -gt 0) { $a.TimeoutMinutes = [int]$ex.MaxRunTimeInMinutes }
    $State.Attempts.Add($a); $State.Open = $a
    return $a
}

function Update-AppState {
    # Turns one log entry into facts about the app. Wording follows IME 1.10x logs and the MSEndpointMgr lab logs.
    param($State, $Entry)
    $m = $Entry.Message; $t = $Entry.Time
    $State.LastEntry = $t
    if ($t -and $script:ActivityRx.IsMatch($m)) { $State.Active = $t }
    $verb = if ($State.Intent -eq 4) { 'Uninstall' } else { 'Install' }

    if ($State.Evidence.Count -gt 3000) { $State.Evidence.RemoveRange(0, 500) }
    if ($m -notmatch 'GRS values|ReportingState|prior AppAuthority|no subscriber') { $State.Evidence.Add($Entry) }

    switch -Regex ($m) {
        '\[V3Processor\] Processing subgraph with app ids' {
            $State.CycleStart = $t; $State.Open = $null; $State.Download = $null; $State.Applicability = $null; $State.NoAction = $false; $State.BlockedBy = $null; $State.ScheduleStart = $null; $State.Desired = $null; $State.CycleDone = $false
            $State.DetectionNotes.Clear()
            Add-Story $State $t 'Check-in' 'Intune started to evaluate the app'
            return
        }
        'Detection for policy with id: .* resulted in action status: (\w+) and detection state: (\w+)' {
            $State.Detection = $Matches[2]; $State.DetectionTime = $t
            if ($Matches[1] -ne 'Success') { $State.DetectionError = "Detection ended with status $($Matches[1])" } else { $State.DetectionError = $null }
            Set-DetectionStory $State $t; return
        }
        'WinGetAppDetectionExecutor\] Completed detection' {
            if ($m -match 'Detection state: (\w+)') { $State.Detection = $Matches[1]; $State.DetectionTime = $t; Set-DetectionStory $State $t }
            return
        }
        'Applicability check for policy with id: .* applicability state: (\w+)' {
            $State.Applicability = $Matches[1]
            if ($Matches[1] -eq 'Applicable') { Add-Story $State $t 'Requirements' 'Requirements are met' 'Good' } else { Add-Story $State $t 'Requirements' "Requirements are NOT met: $($Matches[1])" 'Bad' }
            return
        }
        'WinGetAppApplicabilityExecutor\] Completed applicability' {
            if ($m -match 'Applicability state: (\w+)') {
                $State.Applicability = $Matches[1]
                if ($Matches[1] -eq 'Applicable') { Add-Story $State $t 'Requirements' 'Requirements are met' 'Good' } else { Add-Story $State $t 'Requirements' "Requirements are NOT met: $($Matches[1])" 'Bad' }
            }
            return
        }
        # A status line of another app can name this app too (dependency or supersedence). Only the own status counts.
        '(ReportingState|based on report): (\{.*\})' {
            $sent = $Matches[1] -eq 'based on report'
            $j = ConvertFrom-JsonList $Matches[2] | Select-Object -First 1
            if ($j -and "$($j.ApplicationId)" -eq $State.Id) { if ($sent) { $State.Report = $j; Set-ReportStory $State $t } elseif ($null -ne $j.EnforcementState -or -not $State.Report) { $State.Report = $j } }
            return
        }
        'V3Processor\] Done processing subgraph' { $State.CycleDone = $true; return }
        'GRSManager\] App with id: .* is not expired' { $State.InGrs = $true; if ($m -match 'GRSTimeUTC = ([^\|\r\n]+)') { $State.GrsTime = ConvertTo-LooseDate $Matches[1].Trim() }; return }
        'GRSManager\] App with id: .* (is expired|has no recorded GRS)' { $State.InGrs = $false; return }
        'Reset GRS value for app' { if (-not $State.Open -or $State.Open.Runs.Count) { [void](Start-Attempt $State $t) }; return }
        'Saved GRS value: ([^\|]+?) to path' { $d = ConvertTo-LooseDate $Matches[1]; if ($d) { $State.GrsTime = $d }; return }
        'to (install|uninstall) is in GRS' { $State.InGrs = $true; Add-Story $State $t 'Schedule' 'Held back: the last attempt failed less than 24 hours ago (GRS)' 'Warn'; return }
        '\[ActionProcessor\] No action required for app' { $State.NoAction = $true; return }
        'blocked on app with id: (\S+)' { $State.BlockedBy = $Matches[1].Trim('.', ','); Add-Story $State $t 'Schedule' "Waiting for another app: $($State.BlockedBy)" 'Warn'; return }
        'has projected enforcement classification' {
            if ($m -match 'with desired state: (\w+)') { $State.Desired = $Matches[1] }
            if ($m -match 'Resolved local start time = ([^\r\n]+)|Local start time = ([^\r\n]+)') {
                $raw = "$($Matches[1])$($Matches[2])".Trim(); $d = [datetime]::MinValue
                if ([datetime]::TryParse($raw, [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d) -and $d.Year -gt 2000) { $State.ScheduleStart = $d }
            }
            return
        }
        '===Step=== Execute retry (\d+)' {
            $n = [int]$Matches[1]
            if (-not $State.Open) { [void](Start-Attempt $State $t) }
            $State.Open.Runs.Add([pscustomobject]@{ Number = $n; Start = $t; ExitCode = $null; ExitTime = $null; Mapping = $null })
            Add-Story $State $t $verb $(if ($n) { "Installer started again (retry $n)" } else { 'Installer started' })
            return
        }
        'WinGetAppExecutionExecutor\] Starting execution' { $a = Start-Attempt $State $t $true; $a.Runs.Add([pscustomobject]@{ Number = 0; Start = $t; ExitCode = $null; ExitTime = $null; Mapping = $null }); Add-Story $State $t $verb 'WinGet / Store installation started'; return }
        'WinGetAppExecutionExecutor\] Completed execution' {
            $a = $State.Open; if (-not $a) { $a = Start-Attempt $State $t $true }
            $a.End = $t
            if ($m -match 'Operation result =\s*(\w+)') { $a.WinGetResult = $Matches[1] }
            if ($m -match 'Reboot required = True') { $a.RebootNeeded = $true }
            foreach ($p in 'Installer Error code =\s*(-?\d*)\s*\((0x[0-9a-fA-F]+)\)', 'Extended error code =\s*(-?\d*)\s*\((0x[0-9a-fA-F]+)\)') {
                if (-not $a.ErrorCode -and $m -match $p -and $Matches[2] -ne '0x0') { $a.ErrorCode = $Matches[2] }
            }
            $ok = ($a.WinGetResult -eq 'Ok' -and -not $a.ErrorCode)
            $a.Status = if ($ok) { 'Success' } else { 'Failed' }
            Add-Story $State $t $verb $(if ($ok) { 'WinGet reports success' } else { "WinGet reports $($a.WinGetResult) $($a.ErrorCode)" }) $(if ($ok) { 'Good' } else { 'Bad' })
            return
        }
        'Installer process timeout milliseconds: (\d+)' { if ($State.Open) { $State.Open.TimeoutMinutes = [int]([int64]$Matches[1] / 60000) }; return }
        '^\[Win32App\] lpExitCode:? (-?\d+)\s*$' {
            $code = [int64]$Matches[1]
            $a = $State.Open; if (-not $a) { $a = Start-Attempt $State $t }
            if (-not $a.Runs.Count) { $a.Runs.Add([pscustomobject]@{ Number = 0; Start = $t; ExitCode = $null; ExitTime = $null; Mapping = $null }) }
            $r = $a.Runs[$a.Runs.Count - 1]; $r.ExitCode = $code; $r.ExitTime = $t
            $type = Get-ReturnCodeType $State.Policy $code
            $r.Mapping = switch ($type) { 0 { 'Failed' } 1 { 'Success' } 2 { 'SoftReboot' } 3 { 'HardReboot' } 4 { 'Retry' } default { $null } }
            $info = Get-ErrorInfo $code
            if ($r.Mapping -in 'Success', 'SoftReboot', 'HardReboot') { if ($r.Mapping -ne 'Success') { $a.RebootNeeded = $true }; Add-Story $State $t 'Exit code' "Installer returned $code ($($r.Mapping))" 'Good' }
            elseif ($r.Mapping -eq 'Retry') { Add-Story $State $t 'Exit code' "Installer returned $code, Intune will try again: $($info.Title)" 'Warn' }
            else { Add-Story $State $t 'Exit code' "Installer returned ${code}: $($info.Title)" 'Bad' }
            return
        }
        'lpExitCode is defined as (\w+)' { if ($State.Open -and $State.Open.Runs.Count) { $r = $State.Open.Runs[$State.Open.Runs.Count - 1]; if (-not $r.Mapping) { $r.Mapping = $Matches[1] } }; return }
        'Admin did NOT set mapping for lpExitCode' { if ($State.Open -and $State.Open.Runs.Count) { $State.Open.Runs[$State.Open.Runs.Count - 1].Mapping = 'NotMapped' }; return }
        'could not be installed after (\d+) attempts' { if ($State.Open) { $State.Open.GaveUp = $true }; Add-Story $State $t $verb "Intune gave up after $($Matches[1]) tries" 'Bad'; return }
        'defined as success but it actually failed according to detection result' { if ($State.Open) { $State.Open.NotDetectedAfterSuccess = $true; $State.Open.DetectionAfter = 'NotDetected' }; $State.Detection = 'NotDetected'; Add-Story $State $t 'Detection' 'Installer said success, but the detection rule did not find the app' 'Bad'; return }
        '\[ExecutionActionHandler\] Handler completed with action status: (\w+)' { if ($State.Open) { $State.Open.End = $t; $State.Open.Status = $Matches[1] }; return }
        # Delivery Optimization job in IntuneManagementExtension.log. The file ID contains the app ID.
        'File to the Job, File Id:' {
            $State.Download = New-Download $t; Add-Story $State $t 'Download' 'Download started'; return
        }
        'Waiting (\d+) ms for \d+ jobs? to complete' { if ($State.Download) { $State.Download.WaitMinutes = [int]([int64]$Matches[1] / 60000) }; return }
        'JobTransferred callback' { if ($State.Download) { $State.Download.Percent = 100; $State.Download.Time = $t; $State.LastDownload = $t; Add-Story $State $t 'Download' 'Download finished' 'Good' }; return }
        'AppDownloadExecutor\] Execution completed with action status: (\w+), enforcement state: (\w+), error code: ([^,]*)' {
            $status = $Matches[1]; $phase = $Matches[2]; $code = $Matches[3].Trim()
            if (-not $State.Download) { $State.Download = New-Download $t }
            $State.Download.Time = $t
            if ($status -ne 'Success' -or $phase -match 'Error|Fail') {
                $State.Download.Error = ($m -split "`n")[0].Trim(); if ($code -match '^(-?\d+|0x[0-9a-fA-F]+)$' -and $code -notin '0', '0x0') { $State.Download.ErrorCode = $code }
                Add-Story $State $t 'Download' "Download failed: $phase $code" 'Bad'
            }
            elseif ($phase -match 'Completed') { $State.Download.Percent = 100; $State.Download.Error = $null; $State.LastDownload = $t; Add-Story $State $t 'Download' 'Content is ready' 'Good' }
            return
        }
        '(?i)bytes (\d+)/(\d+)' {
            $done = [double]$Matches[1]; $total = [double]$Matches[2]
            if (-not $State.Download) { $State.Download = New-Download $t }
            if ($total -gt 0) { $State.Download.Percent = [int](100 * $done / $total); $State.Download.TotalMB = [math]::Round($total / 1MB, 1); $State.Download.Time = $t; if ($done -ge $total) { $State.LastDownload = $t }; Add-Story $State $t 'Download' "Downloading: $($State.Download.Percent)% of $([math]::Round($total / 1MB, 1)) MB" }
            return
        }
    }

    # Download, hash, decrypt and unzip wording differs between IME versions, so these rules are broad.
    if ($m -match '(?i)download|content (info|cache)|hash|decrypt|unzip|extract' -and $m -notmatch '(?i)Hash = |subgraph|GRS|detection|\[Reporting|RequestPayload|content cache takes') {
        if (-not $State.Download) { $State.Download = New-Download $t; Add-Story $State $t 'Download' 'Content download started' }
        $State.Download.Time = $t
        if ($m -match '(?i)\bfail|\berror\b|exception|mismatch|denied|timed? ?out|not enough' -and $m -notmatch '(?i)error(s)?\s*[:=]\s*(0|none|\(0x0\)|$)|without error|0 fail') {
            $State.Download.Error = ($m -split "`n")[0].Trim()
            if ($m -match '(0x[89a-fA-F][0-9a-fA-F]{7})|(-2\d{9})') { $State.Download.ErrorCode = "$($Matches[1])$($Matches[2])" }
            elseif ($m -match '(?i)unzip|extract') { $State.Download.ErrorCode = '0x87D30067' }
            Add-Story $State $t 'Download' "Problem: $($State.Download.Error)" 'Bad'
        }
        elseif ($m -match '(?i)unzip|extract' -and $m -match '(?i)success|done|complete|finish') { $State.Download.Error = $null; $State.Download.Percent = 100; $State.LastDownload = $t; Add-Story $State $t 'Download' 'Content unpacked' 'Good' }
        elseif ($m -match '(?i)download' -and $m -match '(?i)success|done|complete|finish') { $State.Download.Percent = 100; $State.LastDownload = $t; Add-Story $State $t 'Download' 'Download finished' 'Good' }
    }
    elseif ($m -match "(?i)Checked (filePath|under Path|reg|registry)|Path doesn't exist|Got versionStr|compareVersion|applicationDetected(ByCurrentRule)?: |ProductCode|Powershell script exitCode" -and $State.DetectionNotes.Count -lt 60) {
        $State.DetectionNotes.Add(($m -split "`n")[0].Trim())
    }
}

function Set-DetectionStory {
    param($State, $Time)
    $found = $State.Detection -eq 'Detected'
    $after = $State.Open -and $State.Open.Runs.Count -and ($null -ne $State.Open.Runs[$State.Open.Runs.Count - 1].ExitCode -or $State.Open.End)
    if ($after) { $State.Open.DetectionAfter = $State.Detection }
    $good = if ($State.Intent -eq 4) { -not $found } else { $found }
    $when = if ($after) { 'after the installation' } else { 'before the installation' }
    $txt = if ($found) { "App found $when" } else { "App not found $when" }
    $lvl = if ($good) { 'Good' } elseif ($after) { 'Bad' } else { 'Info' }
    Add-Story $State $Time 'Detection' $txt $lvl
}

function Set-ReportStory {
    param($State, $Time)
    $e = $State.Report.EnforcementState
    if ($null -ne $e -and $State.Open) { $State.Open.ReportState = [int]$e; $State.Open.ReportCode = $State.Report.EnforcementErrorCode }
    if ($null -ne $e -and $script:EnforcementStates.ContainsKey([int]$e)) {
        $lvl = if ([int]$e -lt 2000) { 'Good' } elseif ([int]$e -ge 5000 -and [int]$e -lt 6000) { 'Bad' } else { 'Warn' }
        $code = $State.Report.EnforcementErrorCode
        $txt = "Reported to Intune: $($script:EnforcementStates[[int]$e])"
        if ($code) { $txt += " (code $((Get-ErrorInfo $code).Hex))" }
        Add-Story $State $Time 'Report' $txt $lvl
    }
}

function Get-Verdict {
    # One clear answer from all facts. $Now is the last log time for copied logs, the clock for a live device.
    param($State, [datetime]$Now)
    $v = [pscustomobject]@{ Status = 'WAITING'; Headline = ''; Why = New-Object System.Collections.Generic.List[string]; Fix = New-Object System.Collections.Generic.List[string]; Code = $null; Stage = ''; Final = $false; Tested = $false; From = $null; To = $null }
    $gone = $State.Intent -eq 4
    $want = if ($gone) { 'NotDetected' } else { 'Detected' }
    $ok = $State.Detection -eq $want
    $a = if ($State.Attempts.Count) { $State.Attempts[$State.Attempts.Count - 1] } else { $null }
    $rep = $State.Report; $repState = 0; $repCode = $null
    if ($rep) { if ($null -ne $rep.EnforcementState) { $repState = [int]$rep.EnforcementState }; if ($rep.EnforcementErrorCode) { $repCode = $rep.EnforcementErrorCode } }

    $fail = {
        param($code, $stage, $headline)
        $v.Status = 'FAILED'; $v.Final = $true; $v.Stage = $stage
        $info = if ($null -ne $code -and "$code" -ne '') { Get-ErrorInfo $code } else { $null }
        $v.Code = $info
        $v.Headline = if ($headline) { $headline } elseif ($info) { $info.Title } else { 'The installation failed' }
        if ($info) { $v.Why.Add($info.Why); foreach ($f in $info.Fix) { $v.Fix.Add($f) } }
    }

    $slow = { if ($State.Download -and $State.Download.WaitMinutes -and $State.Download.Percent -lt 100 -and $Now -gt $State.Download.Start.AddMinutes($State.Download.WaitMinutes)) { $v.Why.Add("The download started at $($State.Download.Start.ToString('HH:mm')). Intune waits $($State.Download.WaitMinutes) minutes for it, and no end was logged."); $v.Fix.Add('Check the internet connection, the proxy and Delivery Optimization (Get-DeliveryOptimizationStatus).') } }

    if ($a) {
        $run = if ($a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
        $exit = if ($run) { $run.ExitCode } else { $null }
        $good = ($run -and $run.Mapping -in 'Success', 'SoftReboot', 'HardReboot') -or ($a.WinGet -and $a.Status -eq 'Success')
        $end = $a.End; if (-not $end -and $run) { $end = $run.ExitTime }
        # The install step of the IME includes the detection check, so a successful step or report confirms the result.
        $confirmed = $a.DetectionAfter -eq $want -or ($good -and -not $a.NotDetectedAfterSuccess -and $a.DetectionAfter -ne $(if ($gone) { 'Detected' } else { 'NotDetected' }) -and ($a.Status -eq 'Success' -or ($a.ReportState -ge 1000 -and $a.ReportState -lt 2000)))
        $later = $end -and $State.CycleStart -and $State.CycleStart -gt $end -and $State.DetectionTime -ge $State.CycleStart
        if ($later -and $confirmed -and -not $ok) {
            $v.Why.Add("An earlier attempt at $($a.Start.ToString('yyyy-MM-dd HH:mm')) worked, but a newer check shows a different state. The app was probably $(if ($gone) { 'installed again' } else { 'removed' }) in the meantime.")
            $a = $null
        }
    }
    if ($a -and (-not $run -or $null -eq $exit) -and $State.Download -and $State.Download.Error -and -not $a.WinGet) { $a = $null }
    if ($a) {
        $v.From = $a.Start; $v.To = $end
        $mins = [math]::Max(0, [math]::Round(($Now - $a.Start).TotalMinutes, 0))

        if ($later -and $ok -and -not $confirmed) {
            $v.Status = 'SUCCESS'; $v.Final = $true; $v.Stage = 'Detection'
            $v.Headline = if ($gone) { 'App is gone now, but the last Intune attempt had failed' } else { 'App is installed now, but the last Intune attempt had failed' }
            $v.Why.Add("The attempt at $($a.Start.ToString('yyyy-MM-dd HH:mm')) ended with $(if ($null -ne $exit) { "exit code $exit ($((Get-ErrorInfo $exit).Title))" } else { 'an error' }). A later check satisfies the detection rule, so something else installed or removed the app.")
            $v.Fix.Add('The package itself is not proven to work. Reset the VM and test it again.')
        }
        elseif (-not $run -and -not $a.End) { $v.Status = 'IN PROGRESS'; $v.Stage = 'Download'; $v.Headline = Get-DownloadText $State.Download; & $slow }
        elseif ($confirmed -or ($ok -and $State.DetectionTime -ge $a.Start -and $end)) {
            $v.Status = 'SUCCESS'; $v.Final = $true; $v.Stage = 'Detection'
            $v.Headline = if ($gone) { 'App was removed' } else { 'App was installed' }
            if ($null -ne $exit) {
                if ($good) { $v.Why.Add("The installer returned $exit, which is set as $($run.Mapping) in the app.") }
                else { $v.Why.Add("Warning: the installer returned $exit ($((Get-ErrorInfo $exit).Title)), which is not set as success in the app, but the detection rule is satisfied."); $v.Fix.Add("Check exit code $exit. If it is a normal result, add it to the return codes of the app.") }
            }
            $v.Why.Add($(if ($gone) { 'The detection rule no longer finds the app.' } else { 'The detection rule found the app after the installation.' }))
            if ($a.RebootNeeded) { $v.Headline += ', restart needed'; $v.Fix.Add('Restart the device to finish the installation.') }
        }
        elseif ($null -eq $exit -and -not $a.End -and -not $a.WinGetResult) {
            if ($a.TimeoutMinutes -and $mins -gt ($a.TimeoutMinutes + 5)) {
                & $fail $null 'Installer' "The installer did not finish within $($a.TimeoutMinutes) minutes"
                $v.Why.Add("It started at $($a.Start.ToString('HH:mm:ss')) and no exit code was logged. Usually the installer waits for input that nobody can see, because it runs as SYSTEM.")
                $v.Fix.Add('Check Task Manager for the setup process and its windows (Session 0).'); $v.Fix.Add('Check that the silent switches are correct.'); $v.Fix.Add('Raise the maximum install time if the installation is really that slow.')
            } else { $v.Status = 'IN PROGRESS'; $v.Stage = 'Installer'; $v.Headline = "Installer runs for $mins min"; if ($a.TimeoutMinutes) { $v.Why.Add("Intune waits up to $($a.TimeoutMinutes) minutes.") } }
        }
        elseif ($a.NotDetectedAfterSuccess -or ($good -and $a.DetectionAfter -and $a.DetectionAfter -ne $want) -or ($good -and $a.ReportState -eq 5000)) {
            if ($gone) { & $fail $null 'Detection' 'Uninstall returned success, but the app is still detected'; $v.Why.Add('The detection rule still finds the app after the uninstall command finished.'); $v.Fix.Add('Check if the uninstall command removes exactly what the detection rule looks for.') }
            else { & $fail '0x87D1041C' 'Detection' 'Installed, but the detection rule did not find the app'; if ($null -ne $exit) { $v.Why.Insert(0, "The installer returned $exit ($($run.Mapping)).") } }
        }
        elseif ($good) { $v.Status = 'IN PROGRESS'; $v.Stage = 'Detection'; $v.Headline = 'Installer finished, waiting for the detection result'; $v.Why.Add("Exit code: $exit") }
        elseif ($run -and $run.Mapping -eq 'Retry' -and -not $a.GaveUp -and -not $a.End) { $v.Status = 'IN PROGRESS'; $v.Stage = 'Installer'; $v.Headline = "Exit code $exit, Intune will try again in a few minutes"; $v.Code = Get-ErrorInfo $exit; $v.Why.Add($v.Code.Why) }
        else {
            $c = $exit; if ($null -eq $c) { $c = $a.ErrorCode }; if ($null -eq $c) { $c = $a.ReportCode }; if ($null -eq $c) { $c = $repCode }
            & $fail $c 'Installer' $null
            if ($run -and $run.Mapping -eq 'NotMapped') { $v.Why.Add("Exit code $exit is not in the return code list of the app, so Intune treats it as failed.") }
            if ($a.Runs.Count -gt 1) { $v.Why.Add("Intune started the installer $($a.Runs.Count) times.") }
        }
        # Tested: this result comes from a real attempt. Only these results are saved in the database.
        $v.Tested = $v.Status -eq 'FAILED' -or ($v.Status -eq 'SUCCESS' -and $confirmed -and $good)
        if ($v.Status -eq 'FAILED' -and $State.GrsTime) { $v.Fix.Add("Intune retries a failed required app at the earliest 24 hours after the last start ($($State.GrsTime.ToString('yyyy-MM-dd HH:mm'))), not at every sync. For a quick retest create a new app or see: $($script:Url.Grs)") }
        return $v
    }

    if ($State.Download -and $State.Download.Error) {
        $v.From = $State.Download.Start; $v.To = $State.Download.Time
        $c = $State.Download.ErrorCode; if (-not $c) { $c = $repCode }
        & $fail $c 'Download' $(if ($c) { $null } else { 'The app content could not be downloaded or unpacked' })
        $v.Tested = $true; $v.Why.Add("Log line: $($State.Download.Error)"); return $v
    }
    if ($State.Download -and -not $ok) { $v.Status = 'IN PROGRESS'; $v.Stage = 'Download'; $v.From = $State.Download.Start; $v.Headline = Get-DownloadText $State.Download; & $slow; return $v }

    if ($State.Intent -eq 0 -and $repState -lt 5000) {
        $v.Status = 'NOT ASSIGNED'; $v.Final = $true; $v.Stage = 'Assignment'; $v.Headline = 'The app is not assigned to this device or user'
        $v.Why.Add('Intune only sends it because another app depends on it or replaces it (supersedence).'); $v.Fix.Add('Assign the app as Required or Available to a group that contains this device or user.')
        if ($State.Detection -eq 'Detected') { $v.Why.Add('It is currently detected on the device.') }
        return $v
    }
    if ($State.Detection -and $ok) {
        $v.Status = 'SUCCESS'; $v.Final = $true; $v.Stage = 'Detection'; $v.From = $State.CycleStart; $v.To = $State.DetectionTime
        if ($State.LastDownload -and $State.DetectionTime -gt $State.LastDownload) {
            # The download is logged in another file that is kept longer than the installation itself.
            $v.Headline = if ($gone) { 'App was removed' } else { 'App is installed' }
            $v.Why.Add("Intune downloaded the content at $($State.LastDownload.ToString('yyyy-MM-dd HH:mm')). The log lines of the $(if ($gone) { 'uninstall' } else { 'installation' }) are already overwritten, but the later check gives the wanted result.")
        }
        elseif ($gone) { $v.Headline = 'Nothing to remove, the app is not on the device'; $v.Why.Add('The detection rule does not find the app, so Intune did not start the uninstall.') }
        else {
            $v.Headline = 'App is installed, the installer did not need to run'
            $v.Why.Add('The detection rule already finds the app, so Intune did not start the installer in the period covered by the logs.')
            $v.Fix.Add('Testing a new package? Then this is not a real test. Uninstall the app first and check that the detection rule does not match an older version.')
        }
        if ($repState) { $v.Why.Add("Last state reported to Intune: $($script:EnforcementStates[$repState]).") }
        return $v
    }
    $appl = $State.Applicability; $applText = $null
    if ($rep -and $null -ne $rep.ApplicabilityState -and [int]$rep.ApplicabilityState -ne 0) { $applText = $script:ApplicabilityStates[[int]$rep.ApplicabilityState]; if (-not $appl -or $appl -eq 'Applicable') { $appl = $applText } }
    if ($appl -and $appl -ne 'Applicable') {
        $v.Status = 'NOT APPLICABLE'; $v.Final = $true; $v.Stage = 'Requirements'; $v.From = $State.CycleStart
        $v.Headline = "The device does not meet the requirements: $(if ($applText) { $applText } else { $appl })"
        $v.Why.Add('Intune checked the requirement rules and did not start the installer. This is not an installer error.'); $v.Fix.Add('Compare the requirement rules of the app (architecture, Windows version, disk space, custom rules, assignment filter) with this device.')
        return $v
    }
    if ($repState -ge 6000) {
        & $fail $repCode 'Dependency' $script:EnforcementStates[$repState]
        $v.Why.Add('Intune did not start this app because something it depends on is not ready.'); $v.Fix.Add('Run this tool for the dependency or superseded app. It is listed in the app details.'); return $v
    }
    if ($repState -ge 5000 -or $repCode) {
        & $fail $repCode $(if ($repState -eq 5003) { 'Download' } else { 'Installer' }) $(if ($repCode) { $null } else { $script:EnforcementStates[$repState] })
        $v.Why.Add('This is the last result stored by Intune. The log lines of the attempt itself are already overwritten.')
        if ($State.InGrs -and $State.GrsTime) { $v.From = $State.GrsTime; $v.Fix.Add("Intune waits for the 24 hour retry rule. Last start: $($State.GrsTime.ToString('yyyy-MM-dd HH:mm')). See: $($script:Url.Grs)") }
        return $v
    }
    if ($State.Desired -eq 'NotPresent' -and -not $gone -and $State.Detection -eq 'NotDetected') {
        $v.Status = 'REPLACED'; $v.Final = $true; $v.Stage = 'Supersedence'; $v.From = $State.CycleStart
        $v.Headline = 'A newer app replaces this app, so Intune does not install it'
        $v.Why.Add('The app is assigned as Required, but another app on this device is set to supersede it.')
        $v.Fix.Add('Test the newer app instead, or remove the supersedence or the assignment of the newer app.'); return $v
    }
    if ($State.ScheduleStart -and $State.ScheduleStart -gt $Now) { $v.Headline = "Scheduled, starts at $($State.ScheduleStart.ToString('yyyy-MM-dd HH:mm'))"; $v.Stage = 'Schedule'; return $v }
    if ($State.BlockedBy) { $v.Headline = 'Waiting for another app to finish first'; $v.Stage = 'Dependency'; $v.Why.Add("Blocking app ID: $($State.BlockedBy)"); return $v }
    if ($State.InGrs) { $v.Headline = 'Waiting for the 24 hour retry rule'; $v.Stage = 'Schedule'; $v.Why.Add("The last attempt started at $($State.GrsTime) and the app is still not detected. See: $($script:Url.Grs)"); return $v }
    if ($State.CycleDone) { $v.Headline = 'Intune checked the app, but did not start the installer'; $v.Stage = 'Check-in'; $v.From = $State.CycleStart; $v.Why.Add("Last check: $($State.CycleStart.ToString('yyyy-MM-dd HH:mm')). Detection: $($State.Detection), requirements: $($State.Applicability). Look at the raw log lines in the report for the reason."); return $v }
    if ($State.CycleStart) { $v.Status = 'IN PROGRESS'; $v.Headline = 'Intune is evaluating the app'; $v.Stage = 'Check-in'; $v.From = $State.CycleStart; return $v }
    $v.Headline = if ($State.Intent -eq 1) { 'Available app: start the installation in the Company Portal' } else { 'Policy received, Intune has not processed the app yet' }
    $v.Why.Add('The Intune Management Extension checks for apps about every hour and after a restart of its service.')
    return $v
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBgLpaLm0Y7tg81
# ySURp2G3oHfL0IasJSxq3wG1AE3hTaCCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCA8FUEthaFUQHT0y3EoinfueB4VG9+rKYHasDnKTCR9pDANBgkqhkiG9w0BAQEF
# AASCAYDRDpt21bsAeSP0cAEbLDORKGLu/RabW+UK6Fp4urJ0UpSbQSIy4p9DL4Uz
# Hzcmcyw2D26PR9IqOY2i3T/wvF9kVVqYv4loDW0Gd02cu1Md1+kRY7c0mzNdeUJz
# a+NhJkhsmwBcdHVdWVg4oiX2NE4ZvH7+/mrrpJR8+oZNHg0tEZ4anoJ0KUlQpaFf
# atsr6NWNOH0nkVBAvIwKZgutGH6hLwqcerc8cNYQL1JHNrJdjNCgirWavM0CI4Zg
# IY+UeELbrETZhKMJc90ajLOsYxdzkhbdZrS9tVOTLjzJBGJRRsdq96nO84LK86Qq
# gdbeDHukFrHcm/STKdtqD5ayULlRynrzdaAFN8t9Gyj7rBeoIdAJyQvn9Sjgw7vJ
# zTKFzfJUV59d0xMU71ZU9pvqQiEMJkOYaKzxRjazYqqB/sfhULLMwLO+2EraJnVz
# afg5Gn2skeEMl1z6lJ37zxRQJ8RujgesTfEDj0EK0zNDGMdiE7e7x9zn9Nb/OvMp
# +vxcxCI=
# SIG # End signature block
