#Requires -Version 5.1
<#
.SYNOPSIS
    Shows live which apps Intune downloads and installs on this device. Pick one to see why it failed or succeeded.
.DESCRIPTION
    Reads (never changes) the Intune Management Extension logs, installer logs, Device Management and other event logs
    and the Intune registry keys. Notes which files, registry keys, services, tasks and other settings an installation changes. Searches Microsoft Learn, Microsoft Q&A, MVP and community blogs for the error code.
    When no article matches, it asks Copilot (if you signed in) or an AI model that runs on this device (if one is installed).
.EXAMPLE
    .\Watch-IntuneApp.ps1
    Asks if you want the live list of all apps, one app by name, or both in two windows.
.EXAMPLE
    .\Watch-IntuneApp.ps1 "7-Zip"
    Goes straight to the in-depth analysis of one app and watches it.
.EXAMPLE
    .\Watch-IntuneApp.ps1 "7-Zip" -Once
    Analyses what is in the logs now and stops.
.EXAMPLE
    .\Watch-IntuneApp.ps1 -ShowDatabase
    Shows the known errors of all apps tested on this computer.
.EXAMPLE
    .\Watch-IntuneApp.ps1 "7-Zip" -LogPath D:\CollectedLogs -Once
    Analyses logs copied from another device.
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool.')]
param(
    # App name, part of the name, or app ID. Without a name the live list of all apps starts.
    [Parameter(Position = 0)][string]$AppName,
    # Analyse once and stop instead of watching.
    [switch]$Once,
    # Folder with the Intune Management Extension logs.
    [string]$LogPath = (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'),
    # More folders with installer logs.
    [string[]]$PackageLogPath = @((Join-Path $env:windir 'Logs\Software')),
    # Folder for the HTML reports.
    [string]$ReportPath,
    [ValidateRange(2, 300)][int]$PollSeconds = 5,
    [ValidateRange(1, 90)][int]$LookbackDays = 7,
    # Do not search for articles.
    [switch]$NoWeb,
    # Also send the app name to the article search. Off by default because names can contain the company name.
    [switch]$IncludeAppName,
    # Auto: only when no article matches. Asks Copilot if you signed in, otherwise the local AI. Key C in the list sets up both.
    # Always: for every failure. Local: only a model on this device, never Copilot. Off: never.
    # Copilot: without a sign-in in the tool it opens Microsoft Copilot Chat in the browser.
    [ValidateSet('Auto', 'Always', 'Copilot', 'Local', 'Off')][string]$Ai = 'Auto',
    # Own path of the GitHub Copilot CLI. Normally not needed.
    [string]$CopilotPath,
    [string]$AiModel,
    # Own OpenAI-compatible server on this device, for example http://localhost:1234
    [string]$AiEndpoint,
    # More words to mask in the AI prompt, for example your company name.
    [string[]]$RedactWord,
    # Do not note files, registry keys and other changes of the installations.
    [switch]$NoChanges,
    # Database with known errors. Default: Database\<computer name>.db in the tool folder, so every computer has its own.
    [string]$DatabasePath,
    [switch]$NoDatabase,
    # Show the known errors (of one app or of all apps) and stop.
    [switch]$ShowDatabase,
    # Open the report in the browser when a final result is found.
    [switch]$OpenReport,
    # Ask: question at the start. Live: list of all apps. App: one app by name. Both: two windows.
    [ValidateSet('Ask', 'Live', 'App', 'Both')][string]$View = 'Ask',
    # Used by the tool itself for the second window.
    [Parameter(DontShow)][string]$PickFile
)

foreach ($part in 'Knowledge', 'LogEngine', 'Device', 'Web', 'Ai', 'LocalAi', 'Copilot', 'Database', 'Report', 'Files', 'Changes', 'Package', 'Suspect', 'Live', 'Windows') { . (Join-Path $PSScriptRoot "lib\$part.ps1") }

$script:DefaultLogPath = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'
$script:WatchedLogs = 'AppWorkload', 'AppActionProcessor', 'IntuneManagementExtension'

function New-Session {
    # Loads the logs of the last days and prepares one reader per log for live watching.
    param([string]$Path, [int]$Days)
    $s = [pscustomobject]@{ Path = $Path; Live = ($Path.TrimEnd('\') -eq $script:DefaultLogPath); Policies = @{}; Readers = @(); Entries = @{}; States = @{}; Active = @{}; NewApps = New-Object System.Collections.Generic.List[string]; Seq = 0; LastCheckin = $null; LastTime = $null }
    $history = foreach ($n in $script:WatchedLogs) {
        $r = New-LogReader (Join-Path $Path "$n.log"); $s.Readers += $r
        $files = @(Get-ChildItem -LiteralPath $Path -Filter "$n-*.log" -File -ErrorAction SilentlyContinue | Where-Object { -not $s.Live -or $_.LastWriteTime -ge (Get-Date).AddDays(-$Days) } | Sort-Object LastWriteTime)
        foreach ($f in $files) { [pscustomobject]@{ Reader = $r; Text = (Read-SharedText $f.FullName) } }
        [pscustomobject]@{ Reader = $r; Text = (Read-NewText $r) }
    }
    foreach ($h in $history) { [void](Import-PolicyText $h.Text $s.Policies) }
    foreach ($h in $history) { Split-LogEntry $h.Text $h.Reader $s $s.Entries }
    return $s
}

function Update-Session {
    # Reads new log text and updates the apps it belongs to. Returns the IDs of these apps.
    param($Session)
    $fresh = @{}; $before = @{}; foreach ($k in $Session.Policies.Keys) { $before[$k] = $true }
    foreach ($r in $Session.Readers) {
        $text = Read-NewText $r; if (-not $text) { continue }
        if (Import-PolicyText ($r.Carry + $text) $Session.Policies) {
            foreach ($k in $Session.Policies.Keys) { if (-not $before[$k]) { $before[$k] = $true; $Session.NewApps.Add($k) } }
            foreach ($st in $Session.States.Values) { $p = $Session.Policies[$st.Id.ToLowerInvariant()]; if ($p) { $st.Policy = $p; $st.Intent = [int]$p.Intent } }
        }
        Split-LogEntry $text $r $Session $fresh
    }
    foreach ($k in $fresh.Keys) {
        $state = $Session.States[$k]
        if ($state) { foreach ($e in (Select-InOrder $fresh[$k].ToArray())) { Update-AppState $state $e } }
        else { if (-not $Session.Entries.ContainsKey($k)) { $Session.Entries[$k] = New-Object System.Collections.Generic.List[object] }; $Session.Entries[$k].AddRange($fresh[$k]) }
    }
    foreach ($st in $Session.States.Values) { $st.LastCheckin = $Session.LastCheckin }
    return @($fresh.Keys)
}
function Select-Policy {
    # One word of the name is enough: shows what was found and lets the user confirm. Returns nothing when it is none of them.
    param([object[]]$Found, [bool]$Ask, [string]$Typed, [switch]$Similar)
    if (-not $Ask) { return $Found[0] }
    # A full name or an app ID needs no question.
    $t = $Typed.Trim().Trim('{', '}'); $same = @($Found | Where-Object { $_.Name -eq $t -or "$($_.Id)" -eq $t }); if ($same.Count -eq 1) { return $same[0] }
    while ($true) {
        if ($Found.Count -eq 1) {
            Write-Host ''; Write-Host "  $(if ($Similar) { 'Not found like this. Do you mean:' } else { 'Found:' }) " -ForegroundColor Cyan -NoNewline; Write-Host "$($Found[0].Name)  [$($script:IntentNames[[int]$Found[0].Intent])]" -ForegroundColor White
            if ("$(Read-Host '  Is this the app? (Enter = yes, N = no)')".Trim() -in 'n', 'no') { return }
            return $Found[0]
        }
        Write-Host ''; Write-Host "  $(if ($Similar) { "Not found like this. $($Found.Count) similar apps:" } else { "$($Found.Count) apps match:" })" -ForegroundColor Cyan
        $show = [math]::Min(20, $Found.Count)
        for ($i = 0; $i -lt $show; $i++) { Write-Host ("  {0,2}. {1}  [{2}]" -f ($i + 1), $Found[$i].Name, $script:IntentNames[[int]$Found[$i].Intent]) }
        if ($Found.Count -gt $show) { Write-Host "      ... and $($Found.Count - $show) more" -ForegroundColor DarkGray }
        $a = "$(Read-Host '  Number, or one more word of the name (Enter = 1, 0 = none of them)')".Trim(); $n = 0
        if (-not $a) { return $Found[0] }
        if ([int]::TryParse($a, [ref]$n)) { if ($n -eq 0) { return }; if ($n -ge 1 -and $n -le $show) { return $Found[$n - 1] }; Write-Host "  There is no number $n." -ForegroundColor Yellow; continue }
        $map = @{}; foreach ($f in $Found) { $map["$($f.Id)"] = $f }; $less = @(Find-App $a $map); if (-not $less.Count) { $less = @(Find-SimilarApp $a $map) }
        if ($less.Count) { $Found = $less } else { Write-Host "  None of them contains '$a'." -ForegroundColor Yellow }
    }
}

function Wait-App {
    # The app is not in the logs yet. Looks again and again, and shows every app that Intune starts to work on, because its name can be different.
    # Returns B or Q, or the key of the app.
    param($Live, [string]$Name, [string]$Back)
    $s = $Live.Session; $offer = ''
    Write-Host ''; Write-Host "  '$Name' is not in the Intune logs yet ($($s.Policies.Count) apps known)." -ForegroundColor Yellow
    Write-Wrapped 'Intune writes the name of an optional app only after you click Install in the Company Portal. This can take some minutes. The tool keeps looking and starts by itself.' '  ' '' 'Gray'
    Write-Host "  $Back  [Q] quit" -ForegroundColor DarkGray
    while ($true) {
        if ($s.Live) { Write-Host "`r  Looking... $((Get-Date).ToString('HH:mm:ss')) " -ForegroundColor Green -NoNewline }
        $k = Wait-Key $PollSeconds
        if ($k -eq 'Q') { Write-Host ''; return 'Q' }; if ($k -in 'B', 'N') { Write-Host ''; return 'B' }
        if ($k -eq 'Y' -and $offer) { Write-Host ''; return $offer }
        $keys = @(Update-LiveList $Live); $f = @(Find-App $Name $s.Policies)
        if ($f.Count) { Write-Host ''; Write-Host "  Now in the logs: $($f[0].Name)" -ForegroundColor Green; return "$($f[0].Id)" }
        foreach ($x in $keys) { $r = $Live.Rows[$x]; if ($r) { $offer = $x; Write-Host "`r  Intune works on: $($r.Name) - $($r.Status).  [Y] = this is my app" -ForegroundColor Cyan } }
    }
}

function Get-AiAnswer {
    # Copilot first if the user signed in, then a model on this device.
    param($Analysis)
    $words = Get-RedactionList $RedactWord $Analysis.State.Name; $before = ''
    if ($Ai -ne 'Local' -and (Get-CopilotSetting).On) {
        Write-Host '  Asking Copilot...' -ForegroundColor DarkGray
        $r = Invoke-CopilotAnswer $Analysis $words $CopilotPath
        if ($r.Used -or $Ai -eq 'Copilot') { return (Add-AiFileNote $r) }
        $before = "$($r.Problem) "
    }
    elseif ($Ai -eq 'Copilot') { return Invoke-CopilotFallback $Analysis $words }
    Write-Host '  Looking for a local AI model (an answer can take a few minutes)...' -ForegroundColor DarkGray
    $r = Invoke-AiFallback $Analysis $AiEndpoint $AiModel $words
    if ($r.Problem) { $r.Problem = $before + $r.Problem }
    return (Add-AiFileNote $r)
}

function Invoke-AiKey {
    # Key C in the in-depth analysis: asks an AI about this error and adds the answer to the report.
    param($Analysis, [string]$ReportFile)
    $words = Get-RedactionList $RedactWord $Analysis.State.Name; $local = $false
    if ($Ai -eq 'Local' -or -not (Get-CopilotSetting).On) {
        $s = if ($AiEndpoint) { [pscustomobject]@{ Ready = $true; Text = 'set up' } } else { Get-LocalAiState }
        Write-Host ''; Write-Host '  Which AI should explain this error?' -ForegroundColor Cyan
        Write-Host "  1 = Local AI: $($s.Text). $(if ($s.Ready) { 'Your logs stay on this computer.' } else { 'The tool sets it up now, free and without sign-in.' })"
        if ($Ai -ne 'Local') { Write-Host '  2 = Copilot: sign in with a GitHub Copilot license'; Write-Host '  3 = Copilot Chat in the browser' }
        $a = "$(Read-Host '  Number (Enter = cancel)')".Trim()
        if ($a -eq '1') { if (-not $s.Ready -and -not (Connect-LocalAi)) { return }; $local = $true }
        elseif ($Ai -eq 'Local') { return }
        elseif ($a -eq '3') { Write-Wrapped (Invoke-CopilotFallback $Analysis $words).Problem '  ' '' 'Cyan'; return }
        elseif ($a -ne '2' -or -not (Connect-Copilot $CopilotPath)) { return }
    }
    Write-Host $(if ($local) { '  Asking the local AI. An answer can take a few minutes...' } else { '  Asking Copilot...' }) -ForegroundColor DarkGray
    $Analysis.Ai = Add-AiFileNote $(if ($local) { Invoke-AiFallback $Analysis $AiEndpoint $AiModel $words } else { Invoke-CopilotAnswer $Analysis $words $CopilotPath })
    Write-AiText $Analysis.Ai
    if ($ReportFile -and $Analysis.Ai.Used) { try { [void](New-HtmlReport $Analysis $ReportFile); Write-Host "  Added to the report: $ReportFile" -ForegroundColor Green } catch { Write-Host '  The report could not be updated.' -ForegroundColor Yellow } }
}

function Invoke-Analysis {
    # Collects all evidence around the last attempt and improves the verdict with it.
    param($Session, $State, $Verdict)
    $an = [pscustomobject]@{ State = $State; Verdict = $Verdict; Live = $Session.Live; IsAdmin = (Test-Admin); Rules = @(); ScriptRun = $null; PackageLogs = @(); Events = @(); EventsNotReadable = @(); Registry = @(); Installed = @(); Coverage = @(); Related = @(); Web = $null; Ai = $null; Known = $null; Saved = ''; Changes = $null; ChangeLink = ''; Suspect = $null }
    $v = $Verdict
    $from = $v.From; if (-not $from) { $from = $State.CycleStart }
    $to = if ($v.To) { $v.To.AddMinutes(5) } elseif ($Session.Live) { Get-Date } else { $State.LastEntry }
    $attempt = if ($State.Attempts.Count) { $State.Attempts[$State.Attempts.Count - 1] } else { $null }

    $an.Rules = @(Test-DetectionRule $State.Policy $Session.Live)
    if ($an.Rules | Where-Object { $_.Type -eq 'Script' }) { $an.ScriptRun = Get-ScriptRun $Session.Path $State.Id $null }
    $an.PackageLogs = @(Get-PackageLog $State $Session.Path $(if ($Session.Live) { $PackageLogPath } else { @() }) $(if ($attempt) { $attempt.Start } elseif ($v.Status -eq 'FAILED') { $from } else { $null }) $(if ($attempt) { $to } else { $null }) | Select-Object -First 6)
    $an.Coverage = @(Get-LogCoverage $State $Session.Path $(if ($from) { $from.AddMinutes(-2) } else { $null }) $to)
    foreach ($d in (@($State.Policy.FlatDependencies) | Where-Object { $_ -and $_.ChildId -and $_.AppId -eq $State.Id })) {
        $p = $Session.Policies["$($d.ChildId)".ToLowerInvariant()]
        $an.Related += [pscustomobject]@{ Kind = $(if ([int]$d.Type -eq 0) { 'Depends on' } else { 'Replaces' }); Id = $d.ChildId; Name = $(if ($p) { $p.Name } else { 'Unknown app' }) }
    }
    $by = @($State.Report.ReportingImpact.ImpactingApps | Where-Object { $_.AppId -and [int]$_.RelationshipType -eq 1 } | Select-Object -First 1)
    if ($v.Status -eq 'REPLACED' -and $by.Count) { $p = $Session.Policies["$($by[0].AppId)".ToLowerInvariant()]; $n = if ($p) { $p.Name } else { 'Unknown app' }; $v.Why.Add("The newer app: $n"); $an.Related += [pscustomobject]@{ Kind = 'Replaced by'; Id = $by[0].AppId; Name = $n } }
    if ($Session.Live) {
        $an.Registry = @(Get-ImeRegistryState $State.Id)
        $tokens = Get-NameToken $State.Name; $word = $tokens | Where-Object { $_ -match '\p{L}{3,}' } | Select-Object -First 1
        $an.Installed = @(Get-UninstallEntry | Where-Object { $_.Name -and ((Get-TokenScore $tokens $_.Name) -ge 0.5 -or ($word -and $_.Name -match "(?i)\b$([regex]::Escape($word))\b")) } | Select-Object -First 8)
        $ef = if ($from) { $from.AddMinutes(-2) } else { (Get-Date).AddHours(-24) }; if (-not $attempt -and $ef -lt (Get-Date).AddHours(-24)) { $ef = (Get-Date).AddHours(-24) }
        $et = if ($attempt -and $to) { $to } else { Get-Date }
        $r = Get-RelatedEvent $State $ef $et; $an.Events = $r.Events; $an.EventsNotReadable = $r.NotReadable
    }
    if ($Session.Live -and $attempt -and $script:ChangePath) { try { $an.Changes = Find-ChangeRecord $script:ChangePath $State.Id $attempt.Start } catch { Write-Verbose $_.Exception.Message } }
    if ($v.Status -ne 'FAILED') { $an.Saved = Save-TestResult $an; return $an }

    # --- better reasons than the plain exit code
    $codes = New-Object System.Collections.Generic.List[object]; $topic = ''
    $blocks = @($an.Events | Where-Object { $_.Block -and $_.Related })
    if ($blocks.Count) {
        $b = $blocks[$blocks.Count - 1]; $v.Headline = "$($b.Log) blocked a file of this app"; $topic = "$($b.Log) blocked"
        $v.Why.Insert(0, "$($b.Log) event $($b.Id): $($b.Message.Substring(0, [math]::Min(300, $b.Message.Length)))")
        $v.Fix.Insert(0, 'Ask the security team for an allow rule for this file (publisher rule if the file is signed), or test on a device without this policy.')
    }
    if ($v.Code -and $v.Code.Hex -eq '0x87D1041C') {
        $topic = 'detection rule'
        foreach ($r in ($an.Rules | Where-Object { $_.Result -eq 'No match' })) { $v.Why.Add("Rule: $($r.Rule). On the device: $($r.Actual)."); if ($r.Hint) { $v.Fix.Insert(0, $r.Hint) } }
        if ($an.Rules.Count -and -not ($an.Rules | Where-Object { $_.Result -ne 'Match' })) { $v.Why.Add('The detection rule matches NOW. The installer probably finished in the background after Intune had already checked.'); $v.Fix.Insert(0, 'Let the install command wait until the real setup process has ended (for example Start-Process -Wait, or wait for the child process).') }
        foreach ($r in ($an.Rules | Where-Object { $_.Result -eq 'Not tested' -and $_.Hint })) { $v.Fix.Insert(0, $r.Hint) }
        if ($an.ScriptRun) { if ($an.ScriptRun.Error) { $v.Why.Add("The detection script reported an error: $($an.ScriptRun.Error)") } elseif ($an.ScriptRun.ExitCode -eq 0 -and -not $an.ScriptRun.Output) { $v.Why.Add('The detection script ended with 0 but wrote no text. Intune needs both.'); $v.Fix.Insert(0, 'Add Write-Output "Detected" before exit 0 in the detection script.') } elseif ($an.ScriptRun.ExitCode) { $v.Why.Add("The detection script ended with exit code $($an.ScriptRun.ExitCode). Intune needs 0 and output text.") } }
        if ($an.Installed.Count) { $i = $an.Installed[0]; $v.Why.Add("Windows lists this as installed: $($i.Name) $($i.Version) ($($i.Scope), key $($i.Key)).") }
    }
    foreach ($p in ($an.PackageLogs | Where-Object { $_.InWindow })) {
        if ($p.Kind -eq 'MSI log' -and $p.Code) { $mi = Get-MsiMessageInfo $p.Code; $v.Why.Add("The MSI log $($p.Name) shows error $($p.Code)$(if ($mi.Known) { ": $($mi.Title)" })."); $codes.Add($mi)
            # The cause is better than "fatal error", and the hint to create a log is not needed any more.
            if ($mi.Known -and -not $blocks.Count) { $v.Headline = "$($mi.Title) (MSI error $($p.Code))" }
            foreach ($x in @($v.Fix | Where-Object { $_ -like 'No MSI log*' })) { [void]$v.Fix.Remove($x) } }
        elseif ($p.Kind -eq 'Deployment log' -and $p.Code -and (-not $v.Code -or $p.Code -ne $v.Code.Code)) { $x = Get-ErrorInfo $p.Code; $v.Why.Add("The deployment log $($p.Name) shows exit code $($p.Code): $($x.Title)."); $codes.Add($x) }
    }
    if ($v.Code) { $codes.Insert(0, $v.Code) }
    # Exit codes like 1 or 1603 are only the result. A code from the installer log gives better articles.
    if ($codes.Count -gt 1 -and $codes[0].Win32 -in 1, 1603, 60001) { $first = $codes[0]; $codes.RemoveAt(0); $codes.Add($first) }
    $svc = if ($Session.Live) { Get-Service IntuneManagementExtension -ErrorAction SilentlyContinue } else { $null }
    if ($svc -and $svc.Status -ne 'Running') { $v.Why.Add('The Intune Management Extension service is not running.'); $v.Fix.Insert(0, 'Start the service IntuneManagementExtension.') }

    # Which file is it? Only names from events and logs, compared with the list of changes.
    $an.Suspect = Get-Suspect $an
    $an.Known = Get-KnownIssue $an
    if (-not $NoWeb) {
        Write-Host '  Searching Microsoft, MVP and community articles...' -ForegroundColor DarkGray
        if (-not $topic -and -not $codes.Count) { $topic = "$($v.Stage) failed" }
        $an.Web = Find-Article $codes.ToArray() $topic $(if ($IncludeAppName) { $State.Name } else { '' })
    }
    if ($an.Known -and $an.Known.Issue -and $an.Known.Issue.Articles -and (-not $an.Web -or -not $an.Web.Online)) {
        # No internet: show the articles found last time.
        $old = @(ConvertFrom-JsonList $an.Known.Issue.Articles | ForEach-Object { [pscustomobject]@{ Title = $_.Title; Url = $_.Url; Source = $_.Source; Tier = $_.Tier; Excerpt = 'Saved from an earlier search.'; Date = ''; Score = 0 } })
        $an.Web = [pscustomobject]@{ Articles = $old; Online = $false; Asked = 0; NoAnswer = @(); Query = $(if ($v.Code) { $v.Code.Phrase } else { $topic }) }
    }
    $noArticle = -not $an.Web -or -not $an.Web.Articles.Count
    $noFix = -not $an.Known -or -not $an.Known.Issue -or -not "$($an.Known.Issue.MyNote)$($an.Known.Issue.FixFound)"
    # Articles explain an error code, but not a file of this app. So the AI is also asked when a file is suspected, or when nothing names one and Copilot is ready.
    $aboutFile = $an.Suspect -and ($an.Suspect.Named -or ($Ai -ne 'Local' -and (Get-CopilotSetting).On))
    if ($Ai -eq 'Always' -or ($Ai -ne 'Off' -and ($noArticle -or $aboutFile) -and $noFix)) { $an.Ai = Get-AiAnswer $an }
    $an.Saved = Save-TestResult $an
    return $an
}

function Write-LobResult {
    # MSI line-of-business apps: answer from registry, events and the MSI log. By product code (live list) or by name.
    param([string]$Name, [string]$ProductCode)
    $inst = @(Get-UninstallEntry); $hit = @(); $all = @(Get-LobMsi)
    $tokens = Get-NameToken $Name; if (-not $ProductCode -and -not $tokens.Count) { return $false }
    foreach ($m in $all) {
        $u = $inst | Where-Object { $_.Key -eq $m.ProductCode } | Select-Object -First 1
        if ($ProductCode) { if ($m.ProductCode -ne $ProductCode) { continue } } elseif ((Get-TokenScore $tokens "$($u.Name) $($m.File)") -lt 0.6) { continue }
        $hit += $m | Add-Member -NotePropertyName Name -NotePropertyValue $(if ($u) { $u.Name } elseif ($m.File) { $m.File } else { $m.ProductCode }) -PassThru
    }
    if ($ProductCode -and -not $hit.Count) { $hit = @([pscustomobject]@{ ProductCode = $ProductCode; Name = $(if ($Name) { $Name } else { $ProductCode }); Version = ''; Status = 0; StatusText = 'Not in the registry any more, see the events'; LastError = 0 }) }
    foreach ($m in $hit) {
        $events = @(Get-LobEvent (Get-Date).AddDays(-$LookbackDays) | Where-Object { $_.ProductCode -eq $m.ProductCode })
        $fail = $events | Where-Object { $_.Status -eq 'FAILED' } | Select-Object -Last 1
        $bad = $m.Status -in 30, 60 -or $m.LastError -or ($fail -and $m.Status -ne 70);
        # Without a registry entry (app was removed) the last event decides.
        $word = if ($bad) { 'FAILED' } elseif ($m.Status -eq 70) { 'SUCCESS' } elseif (-not $m.Status -and $events.Count) { $events[$events.Count - 1].Status } else { 'IN PROGRESS' }
        $c = $script:StatusColor[$word]; if (-not $c) { $c = 'Yellow' }
        Write-Host ''; Write-ToolName; Write-Host ('=' * 78) -ForegroundColor $c; Write-Host "  $word  -  $($m.Name) $($m.Version)" -ForegroundColor $c; Write-Host ('=' * 78) -ForegroundColor $c
        Write-Host '  MSI line-of-business app. Windows installs it, not the Intune Management Extension.'; Write-Host "  State in the registry: $($m.StatusText)"; Write-Host "  Product code: $($m.ProductCode)" -ForegroundColor DarkGray
        if ($events.Count) { Write-Host ''; Write-Host '  FROM THE EVENT VIEWER (DEVICE MANAGEMENT)' -ForegroundColor Cyan; foreach ($e in ($events | Select-Object -Last 12)) { Write-Host "  $($e.Time.ToString('MM-dd HH:mm:ss'))  event $($e.Id)  $($e.Text)$(if ($e.Code) { " ($((Get-ErrorInfo $e.Code).Display))" })" -ForegroundColor $script:StatusColor[$e.Status] } }
        if (-not $bad) { continue }
        $codes = New-Object System.Collections.Generic.List[object]
        $log = if ($fail) { $fail.LogFile } else { '' }
        if ($log -and (Test-Path -LiteralPath $log)) {
            $f = Get-MsiFinding (Read-SharedText $log 8MB)
            if ($f.Lines.Count) { Write-Host ''; Write-Host '  FROM THE INSTALLER LOG' -ForegroundColor Cyan; Write-Host "  $log" -ForegroundColor DarkGray; foreach ($l in $f.Lines) { Write-Wrapped $l '    ' } }
            if ($f.Code) { $codes.Add((Get-MsiMessageInfo $f.Code)) }
        }
        elseif ($log) { Write-Host "  Installer log (not readable or deleted): $log" -ForegroundColor DarkGray }
        $code = if ($fail -and $fail.Code) { $fail.Code } elseif ($m.LastError) { $m.LastError }
        if ($code) { $codes.Add((Get-ErrorInfo $code)) }
        foreach ($i in $codes) { Write-Host ''; Write-Wrapped "$($i.Display): $($i.Title)" '  ' '' 'White'; if ($i.Why) { Write-Wrapped $i.Why '  ' '- ' }; foreach ($x in $i.Fix) { Write-Wrapped $x '  ' '- ' } }
        if (-not $NoWeb -and $codes.Count) { Write-Host ''; Write-Host '  ARTICLES FOR THIS ERROR' -ForegroundColor Cyan; foreach ($a in ((Find-Article $codes.ToArray()).Articles | Select-Object -First 5)) { Write-Wrapped "$($a.Title)  [$($a.Tier)]" '  ' '- ' 'White'; Write-Host "    $($a.Url)" -ForegroundColor DarkGray } }
    }
    return [bool]$hit.Count
}
function Get-WritableFolder {
    # The tool folder, or the profile of the user when the tool folder is write-protected (no admin rights).
    param([string]$Name)
    foreach ($base in $PSScriptRoot, (Join-Path $env:LOCALAPPDATA 'IntuneAppWatch')) {
        $dir = Join-Path $base $Name
        try {
            if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop) }
            $f = Join-Path $dir ".write-$PID.tmp"; [IO.File]::WriteAllText($f, ''); [IO.File]::Delete($f)
            return $dir
        } catch { Write-Verbose "No write access: $dir" }
    }
    return $env:TEMP
}

function Wait-Key {
    # Waits for the next poll. Returns B, Q, N, R, F, L, C or Y when pressed.
    param([int]$Seconds)
    Set-WindowTitle; $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        if ($PickFile -and (Test-Path -LiteralPath $PickFile)) { return 'B' }
        try { if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true).Key.ToString(); if ($k -eq 'Escape') { $k = 'B' }; if ($k -in 'B', 'Q', 'N', 'R', 'F', 'L', 'C', 'Y') { return $k } } } catch { Write-Verbose 'No keyboard available.' }
        Start-Sleep -Milliseconds 200
    }
    return ''
}

function Start-Watch {
    # In-depth analysis of one app. Returns B for the live list or Q to quit.
    param($Live, [string]$Name, [bool]$Ask)
    $session = $Live.Session; $back = if ($View -eq 'App') { '[B] another app' } else { '[B] back to the list' }
    $found = @(Find-App $Name $session.Policies)
    $code = if ($Name -match '^\{[0-9a-fA-F-]{36}\}$') { $Name } else { '' }
    if (-not $found.Count -and $session.Live -and (Write-LobResult $(if (-not $code) { $Name }) $code)) { if ($Once) { return 'Q' }; if ($View -ne 'App') { [void](Read-Host "`n  Enter = back to the list") }; return 'B' }
    $near = if (-not $found.Count) { @(Find-SimilarApp $Name $session.Policies) } else { @() }; $policy = $null
    if ($found.Count) { $policy = Select-Policy $found $Ask $Name; if (-not $policy) { return 'B' } }
    elseif ($Once) {
        Write-Host ''; Write-Host "  No app like '$Name' in the Intune logs of this device ($($session.Policies.Count) apps known)." -ForegroundColor Yellow
        if ($near.Count) { Write-Host '  Similar apps:'; foreach ($x in ($near | Select-Object -First 10)) { Write-Host "    $($x.Name)" } } else { Write-Wrapped 'Check the assignment, sync the device, or use a longer -LookbackDays.' }
        return 'Q'
    }
    elseif ($near.Count -and $Ask) { $policy = Select-Policy $near $true $Name -Similar }
    if (-not $policy) {
        $key = Wait-App $Live $Name $back; if ($key -in 'B', 'Q') { return $key }
        $policy = @(Find-App $key $session.Policies)[0]; if (-not $policy) { return (Start-Watch $Live $key $false) }
    }
    $state = Get-AppState $session "$($policy.Id)"; $myKey = $state.Id.ToLowerInvariant()
    foreach ($x in $state.Timeline) { $x.Shown = $false }
    Write-Host ''; Write-Host "  App:        $($state.Name)" -ForegroundColor White
    Write-Host "  App ID:     $($state.Id)" -ForegroundColor DarkGray
    Write-Host "  Assignment: $($script:IntentNames[$state.Intent])" -ForegroundColor DarkGray
    if ($session.LastCheckin) { Write-Host "  Last app check-in of Intune: $($session.LastCheckin.ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor DarkGray }
    Write-Host ''; Write-Story $state 15
    $done = ''; $pending = ''; $first = $true; $lastResult = $null; $lastFile = ''; $noted = $false
    while ($true) {
        $now = if ($session.Live) { Get-Date } elseif ($state.LastEntry) { $state.LastEntry } else { Get-Date }
        $verdict = Get-Verdict $state $now
        $sig = "$($verdict.Status)|$($verdict.Stage)|$(if ($verdict.Code) { $verdict.Code.Hex })|$($state.Attempts.Count)|$($state.Detection)"
        # A fresh result waits one more round, so the installer log and the report line are complete.
        if ($sig -ne $done -and ($Once -or $first -or ($verdict.Final -and $sig -eq $pending))) {
            $an = Invoke-Analysis $session $state $verdict
            $file = $null
            if ($verdict.Final -or $Once) {
                if (-not (Test-Path -LiteralPath $ReportPath)) { [void](New-Item -ItemType Directory -Path $ReportPath -Force) }
                $safe = ($state.Name -replace '[^\w\.\-]+', '_').Trim('_'); $safe = $safe.Substring(0, [math]::Min(60, $safe.Length))
                if ($an.Changes) { try { $an.ChangeLink = Split-Path (Save-ChangeReport $an.Changes $ReportPath) -Leaf } catch { Write-Verbose $_.Exception.Message } }
                try { $file = New-HtmlReport $an (Join-Path $ReportPath "$safe`_$((Get-Date).ToString('yyyyMMdd-HHmmss')).html") }
                catch { $file = $null; Write-Wrapped "The report could not be saved: $($_.Exception.GetBaseException().Message)" '  ' '' 'Yellow' }
            }
            Write-Verdict $an $file; $done = $sig; $noted = [bool]$an.Changes
            if ($an.Changes) { Write-ChangeSummary $an.Changes }
            if ($verdict.Final) { $lastResult = $an; $lastFile = $file }
            if ($file -and $OpenReport) { Start-Process explorer.exe "`"$file`"" }
            if ($Once) { return 'Q' }
            Write-Host "  Watching for changes. $back  [R] analyse again  $(if ($state.Attempts.Count -and $session.Live -and -not $NoChanges) { '[L] everything the app changed  ' })$(if ($script:DbPath) { '[F] note how you fixed it  ' })$(if ($verdict.Status -eq 'FAILED') { '[C] ask AI  ' })[Q] quit" -ForegroundColor DarkGray
        }
        elseif (-not $verdict.Final -and $sig -ne $pending) { Write-Host "  -> $($verdict.Status): $($verdict.Headline)" -ForegroundColor Cyan }
        $first = $false; $pending = $sig
        $k = Wait-Key $PollSeconds
        if ($k -eq 'Q') { return 'Q' }; if ($k -in 'B', 'N') { return 'B' }; if ($k -eq 'R') { $done = ''; $first = $true }
        if ($k -eq 'L') { [void](Show-ChangeReport $Live $myKey $script:ChangePath $ReportPath) }
        if ($k -eq 'C') {
            if (-not $lastResult -or $lastResult.Verdict.Status -ne 'FAILED') { Write-Host '  There is no error to ask about.' -ForegroundColor Yellow }
            else { Invoke-AiKey $lastResult $lastFile }
        }
        if ($k -eq 'F') {
            if (-not $lastResult) { Write-Host '  There is no result yet.' -ForegroundColor Yellow }
            elseif (Set-IssueNote $lastResult (Read-Host '  How did you fix it? (one line, Enter = cancel)')) { Write-Host '  Note saved.' -ForegroundColor Green }
            else { Write-Host '  Nothing saved. There is no saved error for this app, or the note was empty.' -ForegroundColor Yellow }
        }
        $news = @(Update-LiveList $Live); Update-Recorder $Live
        # The list of changes is ready about a minute after the installation. Shown as soon as it is there.
        if (-not $noted -and $lastResult -and $state.Attempts.Count -and $script:ChangePath -and $session.Live) {
            $rec = Find-ChangeRecord $script:ChangePath $myKey $state.Attempts[$state.Attempts.Count - 1].Start
            if ($rec) {
                $noted = $true; Write-ChangeSummary $rec; $lastResult.Changes = $rec
                # Now it is known if the suspected file was installed, is missing or was removed again.
                if ($lastResult.Verdict.Status -eq 'FAILED') { $lastResult.Suspect = Get-Suspect $lastResult; if ($lastResult.Suspect -and $lastResult.Suspect.Named) { Write-Suspect $lastResult.Suspect } }
                try { $lastResult.ChangeLink = Split-Path (Save-ChangeReport $rec $ReportPath) -Leaf; if ($lastFile) { [void](New-HtmlReport $lastResult $lastFile); Write-Host "  Added to the report: $lastFile" -ForegroundColor Green } } catch { Write-Verbose $_.Exception.Message }
                Write-Host "  $back  [L] report with all changes  [Q] quit" -ForegroundColor DarkGray
            }
        }
        foreach ($key in $news) { if ($key -ne $myKey -and $View -ne 'App') { $o = $Live.Rows[$key]; Write-Host "  Other app: $($o.Name) - $($o.Status): $($o.Text)" -ForegroundColor DarkYellow } }
        Write-Story $state
    }
}

function Invoke-ChangeKey {
    # L in the list: everything one app changed. By key of the list or by name.
    param($Live, [string]$Text)
    if (-not $script:ChangePath) { Write-Host '  Switched off with -NoChanges.' -ForegroundColor Yellow; return }
    $id = if ($Live.Rows[$Text]) { $Text } else { '' }; $rec = $null
    if (-not $id) { $f = @(Find-App $Text $Live.Session.Policies); if ($f.Count) { $one = Select-Policy $f $true $Text; if (-not $one) { return }; $id = "$($one.Id)".ToLowerInvariant() } }
    if (-not $id) {
        # MSI apps and setups that were started by hand are found by the name in the saved lists.
        $t = Get-NameToken $Text; $h = Get-ChangeHead $script:ChangePath | Where-Object { (Get-TokenScore $t $_.Name) -ge 0.6 } | Sort-Object Start -Descending | Select-Object -First 1
        $near = if (-not $h) { @(Find-SimilarApp $Text $Live.Session.Policies) }
        if ($h) { $rec = Read-ChangeRecord $h.File }
        elseif ($near) { $one = Select-Policy $near $true $Text -Similar; if (-not $one) { return }; $id = "$($one.Id)".ToLowerInvariant() }
        else { Write-Host "  No app like '$Text' found." -ForegroundColor Yellow; return }
    }
    [void](Show-ChangeReport $Live $id $script:ChangePath $ReportPath $rec)
}

function Invoke-OwnKey {
    # T in the list: track a setup that the user starts by hand.
    if (-not $script:ChangePath) { Write-Host '  Switched off with -NoChanges.' -ForegroundColor Yellow; return }
    $rec = Invoke-OwnSetup $script:ChangePath
    if ($rec) { [void](Show-ChangeReport $null $rec.Id $script:ChangePath $ReportPath $rec) }
}

# Dot-sourcing loads the functions only (used by the tests).
if ($MyInvocation.InvocationName -eq '.') { return }

if (-not $ReportPath) { $ReportPath = Get-WritableFolder 'Reports' }
Write-Host ''; Write-ToolName
if (-not $NoDatabase) {
    if (-not $DatabasePath) { $DatabasePath = Join-Path $PSScriptRoot "Database\$env:COMPUTERNAME.db" }
    $ownPath = Join-Path $env:LOCALAPPDATA "IntuneAppWatch\Database\$env:COMPUTERNAME.db"
    $db = Initialize-Database $DatabasePath $RedactWord
    # Write-protected tool folder or a database that belongs to an administrator: use an own one in the profile.
    if (-not $db.Ok -and -not $PSBoundParameters.ContainsKey('DatabasePath')) { $DatabasePath = $ownPath; $db = Initialize-Database $DatabasePath $RedactWord }
    if (-not $db.Ok) { Write-Wrapped "The database cannot be used, results are not saved: $($db.Problem)" '  ' '' 'Yellow' }
    elseif ($db.Created) { Write-Wrapped "New database for this computer: $DatabasePath" '  ' '' 'Green' }
}
if ($ShowDatabase) { Write-DatabaseList $AppName; Write-Host ''; return }
if (-not (Test-Path -LiteralPath $LogPath)) { Write-Host "  Log folder not found: $LogPath" -ForegroundColor Red; Write-Host '  Is the Intune Management Extension installed on this device?'; exit 2 }
if ($LogPath.TrimEnd('\') -eq $script:DefaultLogPath -and -not (Test-Admin)) { Write-Wrapped 'Running without administrator rights. The log analysis works as usual. Only the Intune status in the registry is missing. The report names every event log that could not be read.' '  ' '' 'Yellow' }

if ($View -eq 'Ask') {
    if ($AppName -or $Once -or -not (Test-Keyboard)) { $View = 'Live' }
    else { $s = Select-View; if ($s.View -eq 'Quit') { return }; $View = $s.View; $AppName = $s.Name }
}
$second = $null; $ownPick = ''
if ($View -eq 'Both') {
    $ownPick = Join-Path $env:LOCALAPPDATA "IntuneAppWatch\pick-$PID.txt"
    $second = New-AnalysisWindow $PSCommandPath $PSBoundParameters $ownPick $AppName; $AppName = ''
}
Set-WindowTitle $(if ($View -eq 'App') { 'Intune App Watch - one app' } else { 'Intune App Watch - live list' })

$script:ChangePath = if ($NoChanges) { '' } else { Join-Path (Get-WritableFolder 'Changes') $env:COMPUTERNAME }
if ($script:ChangePath -and -not (Test-Path -LiteralPath $script:ChangePath)) { [void](New-Item -ItemType Directory -Path $script:ChangePath -Force) }
if ($script:ChangePath -and -not $Once) {
    # A strict App Control policy can block this part. Everything else works without it.
    try { Import-ChangeSource } catch { $script:ChangePath = ''; Write-Wrapped "The changes of installations cannot be noted on this device: $($_.Exception.GetBaseException().Message)" '  ' '' 'Yellow' }
}
# Only one window records: the live list, or the analysis window when it is alone.
if ($script:ChangePath -and -not $Once -and -not $PickFile -and $LogPath.TrimEnd('\') -eq $script:DefaultLogPath) {
    Write-Host ''; Write-Host '  Getting ready to note all changes of the next installations...' -ForegroundColor DarkGray
    if (-not (Start-Recorder $script:ChangePath)) { Write-Wrapped 'Windows does not allow to watch the drive. Changes are searched after the installation instead.' '  ' '' 'Yellow' }
}

Write-Host ''; Write-Host '  Reading logs...' -ForegroundColor DarkGray
$live = New-LiveList (New-Session $LogPath $LookbackDays) $LookbackDays

if ($View -eq 'App') {
    $next = 'B'
    while ($next -ne 'Q') {
        if (-not $AppName) { $AppName = Read-AppName $live $PickFile }
        $name = $AppName.Trim(); $AppName = ''
        if ($name -in 'q', 'quit', 'exit') { break }
        elseif ($name -eq '?') { Write-DatabaseList '' }
        elseif ($name -in 'c', 'ai', 'copilot') { Show-AiMenu $CopilotPath }
        elseif ($name -in 't', 'track') { Invoke-OwnKey }
        elseif ($name -match '^l\s+(\S.*)$') { [void](Update-LiveList $live); Invoke-ChangeKey $live $Matches[1] }
        elseif ($name) { [void](Update-LiveList $live); $next = Start-Watch $live $name (-not $Once); if ($Once) { break } }
        $AppName = Receive-Pick $PickFile
    }
    return
}

$next = 'B'
if ($AppName) { $next = Start-Watch $live $AppName (-not $Once); if ($Once) { return } }
while ($next -ne 'Q') {
    $pick = Start-LiveList $live $PollSeconds -Once:$Once
    if ($second -and $pick.Kind -in 'Changes', 'Own') { $pick.Value = if ($pick.Kind -eq 'Own') { 't' } else { "l $($pick.Value)" } }
    if ($second -and $pick.Kind -in 'Win32', 'MSI', 'Name', 'Changes', 'Own') {
        # Two windows: the other window analyses the app, this list keeps running. A closed window is opened again.
        if ($second.HasExited) { $second = New-AnalysisWindow $PSCommandPath $PSBoundParameters $ownPick $pick.Value } else { Send-Pick $ownPick $pick.Value }
        $row = $live.Rows["$($pick.Value)" -replace '^l ', '']; $live.Note = "Shown in the other window: $(if ($pick.Kind -eq 'Own') { 'track own setup' } elseif ($row) { $row.Name } else { $pick.Value })"
        continue
    }
    switch ($pick.Kind) {
        'Quit' { $next = 'Q' }
        'Copilot' { Show-AiMenu $CopilotPath; [void](Read-Host "`n  Enter = back to the list") }
        'Known' { Write-DatabaseList ''; if (Test-Keyboard) { [void](Read-Host "`n  Enter = back to the list") } }
        'Changes' { Invoke-ChangeKey $live $pick.Value; [void](Read-Host "`n  Enter = back to the list") }
        'Own' { Invoke-OwnKey; [void](Read-Host "`n  Enter = back to the list") }
        'MSI' { [void](Write-LobResult $live.Rows[$pick.Value].Name $pick.Value); [void](Read-Host "`n  Enter = back to the list") }
        'Stay' { $next = 'B'; if ($pick.Note) { Write-Host "  $($pick.Note)" -ForegroundColor Yellow } }
        default { $next = Start-Watch $live $pick.Value ($pick.Kind -eq 'Name') }
    }
}
if ($ownPick) { Remove-Item -LiteralPath $ownPick -Force -ErrorAction SilentlyContinue }

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAqdeolKbznOHRP
# 3bLPuAiz2vQZR5+DVpd1g+ogSTTR76CCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCAoI5pZ951lwLVS3JXblvu9Rs+3tinkU8JYAFZb6OK0oTANBgkqhkiG9w0BAQEF
# AASCAYA9UyU7V51LPbdYtEBuhHdyYSBAzPo2vfgovz9g2iIt/t9slpKqEfocWqXZ
# PFzanUVF12p25NfGlz7wUPeLSNX3vqQvyfgYvN5lSOerCIgcmRtFYQdh1ae9uT6S
# 9iAg4XZfqLLf89vdEkSrv88UH2r6qylKNQ/pypnuJ3xk+4YGxcPidXWJDqRZew7v
# piex5PKWiaO2j7TPSatlpMryV4JO1lbBAmwNNuXh6GdNB4SFHtEFwz6Tr7KjLDM1
# bP6GEmK8EjT+vuBXPPMZ0eVeKxvXR+QBvgchMnM2Doq8WzuU0PFMpaksVll1jvil
# PanVXYx6fDN0tvP+cz+ExHs5Xf3tx14DEB3SVqzojoxshKjp7UNpWTSPMym41c0T
# LMIEYPjm89txPrg9WnMGiORJgnI2ByOu3kU6Ei8HB1iIUQbC/7wRkoxJ6dgclHVl
# Z/Zvbq4q+3d0LK2Nsk87zPcjzhwIwt1Y89kqXTGPKsrC0YQmXUSLPJHP7/hFqK9L
# CDN2KDM=
# SIG # End signature block
