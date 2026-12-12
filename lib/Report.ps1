# Report.ps1 - console output and the HTML report. Everything from logs, articles or AI is HTML-encoded.

function Protect-Html { param($Text) [Net.WebUtility]::HtmlEncode("$Text") }

$script:LevelColor = @{ Info = 'Gray'; Good = 'Green'; Warn = 'Yellow'; Bad = 'Red' }
$script:StatusColor = @{ 'SUCCESS' = 'Green'; 'FAILED' = 'Red'; 'IN PROGRESS' = 'Cyan'; 'WAITING' = 'Yellow'; 'NOT APPLICABLE' = 'Yellow'; 'NOT ASSIGNED' = 'Yellow'; 'REPLACED' = 'Yellow' }

function Write-Wrapped {
    param([string]$Text, [string]$Indent = '  ', [string]$Bullet = '', [string]$Color = 'Gray')
    $w = 100; try { if ([Console]::WindowWidth -gt 40) { $w = [math]::Min(120, [Console]::WindowWidth - 2) } } catch { $w = 100 }
    $line = $Indent + $Bullet; $pad = ' ' * $line.Length; $empty = $true
    foreach ($word in ($Text -split '\s+')) {
        if (-not $empty -and ($line.Length + 1 + $word.Length) -gt $w) { Write-Host $line -ForegroundColor $Color; $line = $pad; $empty = $true }
        if ($empty) { $line += $word; $empty = $false } else { $line += " $word" }
    }
    Write-Host $line -ForegroundColor $Color
}

function Write-Story {
    param($State, [int]$Last = 0)
    $new = @($State.Timeline | Where-Object { -not $_.Shown })
    if ($Last -and $new.Count -gt $Last) { $new | Select-Object -First ($new.Count - $Last) | ForEach-Object { $_.Shown = $true }; $new = @($new | Select-Object -Last $Last) }
    foreach ($e in $new) {
        $e.Shown = $true; $ts = if ($e.Time) { $e.Time.ToString('MM-dd HH:mm:ss') } else { '              ' }
        Write-Host "  $ts  " -NoNewline -ForegroundColor DarkGray
        Write-Host ("{0,-13}" -f $e.Stage) -NoNewline -ForegroundColor DarkCyan
        Write-Host $e.Text -ForegroundColor $script:LevelColor[$e.Level]
    }
}

function Get-KnownText {
    # What the own database says about this result, as plain sentences.
    param($Analysis)
    $k = $Analysis.Known; $out = New-Object System.Collections.Generic.List[string]
    if ($k -and $k.Issue) {
        $i = $k.Issue
        $out.Add("$(if (Test-KnownIssue $i) { 'Known error' } else { 'Seen before' }): this app failed the same way $($i.Seen) time$(if ($i.Seen -ne 1) { 's' }) before. First $($i.FirstSeen.Substring(0, 16)), last $($i.LastSeen.Substring(0, 16)).")
        if ($i.MyNote) { $out.Add("Your note: $($i.MyNote)") }
        if ($i.FixFound) { $out.Add("What changed before it worked last time: $($i.FixFound -replace "`n", '; ')") }
    }
    foreach ($o in $(if ($k) { $k.Others })) { $out.Add("Same cause in another app: $($o.Name) ($($o.Seen)x, last $($o.LastSeen.Substring(0, 10))).$(if ($o.MyNote) { " Note: $($o.MyNote)" } elseif ($o.FixFound) { " What changed before it worked: $($o.FixFound -replace "`n", '; ')" })") }
    if ($Analysis.Saved) { $out.Add($Analysis.Saved) }
    return , $out.ToArray()
}

function Write-Verdict {
    param($Analysis, [string]$ReportFile)
    $v = $Analysis.Verdict; $c = $script:StatusColor[$v.Status]; if (-not $c) { $c = 'White' }
    Write-Host ''; Write-ToolName; Write-Host ('=' * 78) -ForegroundColor $c
    Write-Host "  $($v.Status)  -  $($Analysis.State.Name)" -ForegroundColor $c
    Write-Host ('=' * 78) -ForegroundColor $c
    Write-Wrapped $v.Headline '  ' '' 'White'
    if ($v.Code) { Write-Host "  Code: $($v.Code.Display)" -ForegroundColor White }
    Write-Suspect $Analysis.Suspect
    if ($v.Why.Count) { Write-Host ''; Write-Host '  WHY' -ForegroundColor Cyan; foreach ($x in $v.Why) { Write-Wrapped $x '  ' '- ' } }
    $logLines = @($Analysis.PackageLogs | Where-Object { $_.Lines.Count } | Select-Object -First 2)
    if ($v.Status -eq 'FAILED' -and $logLines) { Write-Host ''; Write-Host '  FROM THE INSTALLER LOG' -ForegroundColor Cyan; foreach ($p in $logLines) { Write-Host "  $($p.Name)" -ForegroundColor DarkGray; foreach ($l in ($p.Lines | Select-Object -Last 5)) { Write-Wrapped $l.Substring(0, [math]::Min(260, $l.Length)) '    ' } } }
    if ($v.Fix.Count) { Write-Host ''; Write-Host '  WHAT TO DO' -ForegroundColor Cyan; $i = 1; foreach ($x in $v.Fix) { Write-Wrapped $x '  ' "$i. "; $i++ } }
    $kt = Get-KnownText $Analysis
    if ($kt.Count) { Write-Host ''; Write-Host '  FROM YOUR DATABASE' -ForegroundColor Cyan; foreach ($x in $kt) { Write-Wrapped $x '  ' '- ' } }
    if ($Analysis.Web) {
        Write-Host ''; Write-Host '  ARTICLES FOR THIS ERROR' -ForegroundColor Cyan
        if ($Analysis.Web.Articles.Count) { foreach ($a in ($Analysis.Web.Articles | Select-Object -First 5)) { Write-Wrapped "$($a.Title)  [$($a.Tier): $($a.Source)]" '  ' '- ' 'White'; Write-Host "    $($a.Url)" -ForegroundColor DarkGray } }
        elseif (-not $Analysis.Web.Online) { Write-Host '  No internet access, so no articles were searched.' -ForegroundColor Yellow }
        else { Write-Host '  No article contains this error code.' -ForegroundColor Yellow }
    }
    if ($Analysis.Ai) { Write-AiText $Analysis.Ai }
    if ($ReportFile) { Write-Host ''; Write-Host "  Report: $ReportFile" -ForegroundColor Green }
    Write-Host ''
}

function Get-AiSource {
    param($Ai)
    if ($Ai.Cloud) { return "$($Ai.Engine) with your account. The masked prompt was sent to it." }
    return "$($Ai.Engine), model $($Ai.Model). It runs on this device, no data was sent out."
}

function Write-AiText {
    param($Ai)
    Write-Host ''; Write-Host $(if ($Ai.Used) { '  AI SUGGESTION (not verified)' } else { '  ASK AN AI' }) -ForegroundColor Magenta
    if ($Ai.Used) { Write-Host "  $(Get-AiSource $Ai)" -ForegroundColor DarkGray; foreach ($l in ($Ai.Answer -split "`r?`n")) { if ($l.Trim()) { Write-Wrapped $l.Trim() '  ' } }; return }
    Write-Wrapped $Ai.Problem '  ' '' 'Yellow'
    Write-Wrapped 'The report contains a ready prompt for Copilot. Names and IDs are masked, but read it before you send it.' '  ' '' 'Gray'
}

function Get-ReportHead {
    # Start of every report page. The page loads nothing from the internet.
    param([string]$Title)
    return @'
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<style>
:root{--bg:#f5f6f8;--card:#fff;--ink:#1c2330;--dim:#5b6575;--line:#dfe3e9;--good:#157347;--bad:#b3261e;--warn:#8a5a00;--link:#0b5cad;--code:#f0f2f5}
@media(prefers-color-scheme:dark){:root{--bg:#14181f;--card:#1d232d;--ink:#e7ebf1;--dim:#a0aab9;--line:#323a47;--good:#5fcf95;--bad:#ff8d84;--warn:#f0c060;--link:#7db8f5;--code:#262d39}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 "Segoe UI",system-ui,sans-serif}
.by{position:sticky;top:0;z-index:5;background:var(--card);border-bottom:1px solid var(--line);padding:8px 16px;font-size:14px;text-align:center}.by b{font-weight:700}@media print{.by{position:static}}
main{max-width:1000px;margin:0 auto;padding:24px 16px 60px}h1{font-size:24px;margin:2px 0 4px}h2{font-size:17px;margin:0 0 10px}h3{font-size:15px;margin:14px 0 4px}
section,header{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:18px 20px;margin:0 0 14px}
header{border-top:6px solid var(--warn)}header.good{border-top-color:var(--good)}header.bad{border-top-color:var(--bad)}
.status{font-weight:700}.good .status,.t-Good{color:var(--good)}.bad .status,.t-Bad{color:var(--bad)}.warn .status,.t-Warn{color:var(--warn)}
.dim{color:var(--dim);font-size:13px}a{color:var(--link);overflow-wrap:anywhere}ul,ol{margin:6px 0;padding-left:22px}li{margin:4px 0}
.scroll{overflow-x:auto}table{border-collapse:collapse;width:100%;font-size:14px}th,td{text-align:left;vertical-align:top;padding:6px 10px 6px 0;border-bottom:1px solid var(--line)}th{color:var(--dim);font-weight:600}
td.n{white-space:nowrap;font-variant-numeric:tabular-nums}pre{background:var(--code);padding:10px 12px;border-radius:6px;overflow-x:auto;white-space:pre-wrap;overflow-wrap:anywhere;font:12.5px/1.45 Consolas,monospace;margin:8px 0}
summary{cursor:pointer;font-weight:600}button{font:inherit;padding:6px 12px;border:1px solid var(--line);border-radius:6px;background:var(--code);color:var(--ink);cursor:pointer}
.tall{max-height:70vh;overflow:auto}.tall thead th{position:sticky;top:0;background:var(--card)}.list td{overflow-wrap:anywhere;min-width:60px}input.find{font:inherit;width:min(420px,100%);padding:6px 10px;border:1px solid var(--line);border-radius:6px;background:var(--code);color:var(--ink)}
</style>
'@ + "`n<title>$(Protect-Html $Title)</title></head><body><div class=`"by`">Intune App Watch by <b>$(Protect-Html $script:Author)</b></div><main>"
}

function New-HtmlReport {
    param($Analysis, [string]$Path)
    $v = $Analysis.Verdict; $s = $Analysis.State; $h = New-Object System.Text.StringBuilder
    $cls = switch ($v.Status) { 'SUCCESS' { 'good' } 'FAILED' { 'bad' } default { 'warn' } }
    $ap = { param($x) [void]$h.AppendLine($x) }
    $list = { param($items, $tag) if (@($items).Count) { & $ap "<$tag>"; foreach ($i in $items) { $t = Protect-Html $i; $t = [regex]::Replace($t, 'https://[^\s<]+', '<a href="$0" rel="noreferrer noopener" target="_blank">$0</a>'); & $ap "<li>$t</li>" }; & $ap "</$tag>" } }

    & $ap (Get-ReportHead "$($v.Status) - $($s.Name)")
    & $ap "<header class=`"$cls`"><div class=`"status`">$(Protect-Html $v.Status)</div><h1>$(Protect-Html $s.Name)</h1><p>$(Protect-Html $v.Headline)</p>"
    if ($v.Code) { & $ap "<p><b>Code:</b> $(Protect-Html $v.Code.Display) &nbsp; <a href=`"$(Protect-Html $v.Code.Url)`" rel=`"noreferrer noopener`" target=`"_blank`">Reference</a></p>" }
    & $ap "<p class=`"dim`">$(Protect-Html $env:COMPUTERNAME) &middot; report created $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))</p></header>"

    Add-SuspectSection $h $Analysis.Suspect
    if ($v.Why.Count) { & $ap '<section><h2>Why</h2>'; & $list $v.Why 'ul'; & $ap '</section>' }
    if ($v.Fix.Count) { & $ap '<section><h2>What to do</h2>'; & $list $v.Fix 'ol'; & $ap '</section>' }
    $kt = Get-KnownText $Analysis
    if ($kt.Count) { & $ap '<section><h2>From your database</h2>'; & $list $kt 'ul'; & $ap '</section>' }

    if ($Analysis.Changes) { Add-ChangeSection $h $Analysis.Changes $Analysis.ChangeLink }

    if ($Analysis.Rules.Count) {
        & $ap "<section><h2>Detection rules</h2><p class=`"dim`">$(if ($Analysis.Live) { 'Tested on this device when the report was created.' } else { 'Not tested, because the logs are from another device.' })</p>"
        & $ap '<div class="scroll"><table><tr><th>Type</th><th>Rule</th><th>On the device</th><th>Result</th></tr>'
        foreach ($r in $Analysis.Rules) { $rc = switch ($r.Result) { 'Match' { 't-Good' } 'No match' { 't-Bad' } default { 'dim' } }; & $ap "<tr><td>$(Protect-Html $r.Type)</td><td>$(Protect-Html $r.Rule)</td><td>$(Protect-Html $r.Actual)$(if ($r.Hint) { "<br><b>Hint:</b> $(Protect-Html $r.Hint)" })</td><td class=`"n $rc`">$(Protect-Html $r.Result)</td></tr>" }
        & $ap '</table></div>'
        foreach ($r in ($Analysis.Rules | Where-Object { $_.Script })) { & $ap "<details><summary>Detection script</summary><pre>$(Protect-Html $r.Script)</pre></details>" }
        if ($Analysis.ScriptRun) {
            & $ap "<h3>Last script run in AgentExecutor.log</h3><p>Exit code: $(Protect-Html $Analysis.ScriptRun.ExitCode)</p>"
            if ($Analysis.ScriptRun.Output) { & $ap "<pre>$(Protect-Html $Analysis.ScriptRun.Output)</pre>" }
            if ($Analysis.ScriptRun.Error) { & $ap "<p class=`"t-Bad`">Script error</p><pre>$(Protect-Html $Analysis.ScriptRun.Error)</pre>" }
        }
        if ($s.DetectionNotes.Count) { & $ap "<details><summary>Detection lines from the Intune log</summary><pre>$(Protect-Html (($s.DetectionNotes | Select-Object -Last 25) -join "`n"))</pre></details>" }
        & $ap '</section>'
    }

    if ($Analysis.PackageLogs.Count) {
        & $ap '<section><h2>Installer logs</h2>'
        foreach ($p in $Analysis.PackageLogs) {
            & $ap "<h3>$(Protect-Html $p.Name)</h3><p class=`"dim`">$(Protect-Html $p.Kind), last change $($p.Time.ToString('yyyy-MM-dd HH:mm:ss'))$(if ($null -ne $p.ExitCode) { ", exit code $(Protect-Html $p.ExitCode)" })$(if (-not $p.InWindow) { ', not from the last attempt (found by name)' })</p>"
            if ($p.Lines.Count) { & $ap "<pre>$(Protect-Html ($p.Lines -join "`n"))</pre>" } else { & $ap '<p>No error lines found.</p>' }
        }
        & $ap '</section>'
    }

    if ($Analysis.Web) {
        & $ap '<section><h2>Articles for this error</h2>'
        if ($Analysis.Web.Articles.Count) { foreach ($a in $Analysis.Web.Articles) { & $ap "<h3><a href=`"$(Protect-Html $a.Url)`" rel=`"noreferrer noopener`" target=`"_blank`">$(Protect-Html $a.Title)</a></h3><div class=`"dim`">$(Protect-Html $a.Tier) &middot; $(Protect-Html $a.Source)$(if ($a.Date) { " &middot; $(Protect-Html $a.Date)" })</div>$(if ($a.Excerpt) { '<p>' + (Protect-Html $a.Excerpt) + '</p>' })" } }
        elseif (-not $Analysis.Web.Online) { & $ap '<p>No internet access, so no articles were searched.</p>' } else { & $ap '<p>No article in the searched sources contains this error code.</p>' }
        $q = [uri]::EscapeDataString("Intune Win32 app $($Analysis.Web.Query)")
        & $ap "<p class=`"dim`">Search yourself: <a href=`"https://www.bing.com/search?q=$q`" rel=`"noreferrer noopener`" target=`"_blank`">Bing</a> &middot; <a href=`"https://www.google.com/search?q=$q`" rel=`"noreferrer noopener`" target=`"_blank`">Google</a> &middot; <a href=`"https://www.reddit.com/r/Intune/search/?q=$q&amp;restrict_sr=1`" rel=`"noreferrer noopener`" target=`"_blank`">Reddit r/Intune</a></p>"
        if ($Analysis.Web.NoAnswer.Count) { & $ap "<p class=`"dim`">No answer from: $(Protect-Html ($Analysis.Web.NoAnswer -join ', '))</p>" }
        & $ap '</section>'
    }

    if ($Analysis.Ai) {
        & $ap "<section><h2>$(if ($Analysis.Ai.Used) { 'AI suggestion (not verified)' } else { 'Ask an AI' })</h2>"
        if ($Analysis.Ai.Used) { & $ap "<p class=`"dim`">$(Protect-Html (Get-AiSource $Analysis.Ai)) An AI makes mistakes, so check every point.</p><pre>$(Protect-Html $Analysis.Ai.Answer)</pre>" }
        else { & $ap "<p>$(Protect-Html $Analysis.Ai.Problem) You can paste this prompt into <a href=`"https://m365.cloud.microsoft/chat`" rel=`"noreferrer noopener`" target=`"_blank`">Microsoft Copilot Chat</a>. Names, IDs and addresses are masked, but read it before you send it.</p>" }
        & $ap "<details$(if (-not $Analysis.Ai.Used) { ' open' })><summary>Prompt</summary><pre id=`"prompt`">$(Protect-Html $Analysis.Ai.Prompt)</pre><button type=`"button`" onclick=`"var b=this;navigator.clipboard.writeText(document.getElementById('prompt').innerText).then(function(){b.textContent='Copied'})`">Copy prompt</button></details></section>"
    }

    & $ap '<section><h2>Timeline</h2><div class="scroll"><table>'
    foreach ($e in ($s.Timeline | Select-Object -Last 60)) { & $ap "<tr><td class=`"n dim`">$(if ($e.Time) { $e.Time.ToString('yyyy-MM-dd HH:mm:ss') })</td><td class=`"n`">$(Protect-Html $e.Stage)</td><td class=`"t-$($e.Level)`">$(Protect-Html $e.Text)</td></tr>" }
    & $ap '</table></div></section>'

    $rel = @($Analysis.Events | Where-Object { $_.Related }); $oth = @($Analysis.Events | Where-Object { -not $_.Related })
    if ($Analysis.Live) {
        & $ap '<section><h2>Event Viewer</h2>'
        $evt = { param($rows) & $ap '<div class="scroll"><table><tr><th>Time</th><th>Log</th><th>ID</th><th>Message</th></tr>'; foreach ($e in $rows) { $lc = if ($e.Block) { 't-Bad' } else { '' }; $msg = $e.Message.Substring(0, [math]::Min(600, $e.Message.Length)); & $ap "<tr><td class=`"n`">$($e.Time.ToString('MM-dd HH:mm:ss'))</td><td>$(Protect-Html $e.Log)</td><td class=`"n`">$($e.Id)</td><td class=`"$lc`">$(Protect-Html $msg)</td></tr>" }; & $ap '</table></div>' }
        if ($rel.Count) { & $ap '<h3>Events about this app</h3>'; & $evt ($rel | Select-Object -Last 40) } else { & $ap '<p>No event names this app in the checked period.</p>' }
        if ($oth.Count) { & $ap "<details><summary>Other events at the same time ($($oth.Count)), probably not related</summary>"; & $evt ($oth | Select-Object -Last 60); & $ap '</details>' }
        if ($Analysis.EventsNotReadable.Count) { & $ap "<p class=`"t-Warn`">Not readable (start the tool as administrator): $(Protect-Html ($Analysis.EventsNotReadable -join ', '))</p>" }
        & $ap '</section><section><h2>Registry</h2>'
        if ($Analysis.Registry.Count) { & $ap '<div class="scroll"><table><tr><th>Scope</th><th>State</th><th>Enforcement</th><th>Error</th><th>Last start</th></tr>'; foreach ($r in $Analysis.Registry) { & $ap "<tr><td>$(Protect-Html $r.Scope)</td><td>$(Protect-Html $r.Compliance)</td><td>$(Protect-Html $r.Enforcement)</td><td>$(if ($r.ErrorCode) { Protect-Html (Get-ErrorInfo $r.ErrorCode).Display })</td><td class=`"n`">$(if ($r.LastStart) { $r.LastStart.ToString('yyyy-MM-dd HH:mm') })</td></tr>" }; & $ap '</table></div>' }
        else { & $ap "<p>$(if ($Analysis.IsAdmin) { 'No stored result for this app under HKLM\SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps.' } else { 'The Intune registry keys can only be read as administrator.' })</p>" }
        if ($Analysis.Installed.Count) { & $ap '<h3>Installed programs with a similar name</h3><div class="scroll"><table><tr><th>Name</th><th>Version</th><th>Scope</th><th>Uninstall key</th></tr>'; foreach ($r in $Analysis.Installed) { & $ap "<tr><td>$(Protect-Html $r.Name)</td><td>$(Protect-Html $r.Version)</td><td>$(Protect-Html $r.Scope)</td><td>$(Protect-Html $r.Key)</td></tr>" }; & $ap '</table></div>' }
        & $ap '</section>'
    }

    if ($Analysis.Coverage.Count) {
        & $ap '<section><h2>Intune logs checked</h2><div class="scroll"><table><tr><th>Log</th><th>Entries in period</th><th>About this app</th><th>Errors in period</th></tr>'
        foreach ($l in $Analysis.Coverage) { & $ap "<tr><td>$(Protect-Html $l.File)</td><td class=`"n`">$($l.Entries)</td><td class=`"n`">$($l.ForApp)</td><td>$(($l.Errors | ForEach-Object { Protect-Html $_ }) -join '<br>')</td></tr>" }
        & $ap '</table></div></section>'
    }

    $ex = ConvertFrom-JsonList "$($s.Policy.InstallEx)" | Select-Object -First 1
    & $ap "<section><h2>App details</h2><div class=`"scroll`"><table><tr><th>App ID</th><td>$(Protect-Html $s.Id)</td></tr><tr><th>Assignment</th><td>$(Protect-Html $script:IntentNames[$s.Intent])</td></tr><tr><th>Install command</th><td>$(Protect-Html $s.Policy.InstallCommandLine)</td></tr><tr><th>Uninstall command</th><td>$(Protect-Html $s.Policy.UninstallCommandLine)</td></tr><tr><th>Runs as</th><td>$(if ($ex) { if ([int]$ex.RunAs -eq 0) { 'User' } else { 'System' } })</td></tr><tr><th>Max run time</th><td>$(if ($ex) { "$($ex.MaxRunTimeInMinutes) min" })</td></tr>"
    foreach ($d in $Analysis.Related) { & $ap "<tr><th>$(Protect-Html $d.Kind)</th><td>$(Protect-Html $d.Name)<br><span class=`"dim`">$(Protect-Html $d.Id)</span></td></tr>" }
    & $ap '</table></div></section>'
    $raw = @($s.Evidence | Select-Object -Last 250 | ForEach-Object { "$(if ($_.Time) { $_.Time.ToString('MM-dd HH:mm:ss.fff') })  $($_.Source)  $($_.Message.Substring(0, [math]::Min(1200, $_.Message.Length)))" })
    if ($raw.Count) { & $ap "<section><details><summary>Raw Intune log lines of this app ($($raw.Count))</summary><pre>$(Protect-Html ($raw -join "`n"))</pre></details></section>" }
    & $ap '</main></body></html>'
    [IO.File]::WriteAllText($Path, $h.ToString(), (New-Object Text.UTF8Encoding $true))
    return $Path
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBm1tFI96hOGlEQ
# oC6KcbczYessCzPGDgrEt/w6QLwLv6CCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCAlnlUyNFBKJg3czg/8E0TLFWeu/+a/BYmwNzPQyylxKTANBgkqhkiG9w0BAQEF
# AASCAYAHM2CatetkusBvJvwGqF/yM2Jx59u8ARLeTKJjOlyGwc8I42e1bHYs6DzZ
# Dbl2cT0Ymw1seaGm3Zsal2g4Agua4bd5ioX9qJ8Q7P6T2AqYjFqyLLojMim9a2tB
# aP3dc0PjKYEZR31b61CzCfkauV/3+urU3Xyv/ZtqXhtrsZSgX6M+p9Da57ydsFUc
# H2OqdLfvCx/7bMSKhm9zB1PT6I+fAW5cM63/gaLBF17r/JODY9s9v52Tc2U3DWdx
# OlR1CLcBuMgm4Bu8ebl0VrhHR98OGHuS9YnbBnPJdKFb4Df9w2VkXTVrhti8Xn/I
# 1exNGRAVR7A4Jp8vURIqv4bipOX9aQ5HrL9ecl6jz9S7Cj+yidhw9gxFJOYmNXKD
# 5gvC4BrokR/tGtzzHKhfKQfNWDzKFyUVLSJHcRfMGn7pERBDolX/b7T4jl5Y2LeK
# q2BGfYUqaKnrsbM0TGsPTsR3p/Rri1JnkYGOErqjfpsXK3UdZS0G2/icuAIg/iUx
# XppryPk=
# SIG # End signature block
