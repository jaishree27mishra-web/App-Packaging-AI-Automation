# Live.ps1 - the live list: every app that Intune downloads or installs on this device right now or in the last days.
# Sources: IME logs, Delivery Optimization (download progress), event log (MSI apps, Windows Installer) and registry.

# Events of the Windows MDM client for MSI line-of-business apps. The meaning comes from the event provider itself.
$script:LobEvents = @{
    1901 = @('WAITING', 'Intune sent the app, the download has not started yet'); 1902 = @('FAILED', 'Windows could not register the app')
    1905 = @('IN PROGRESS', 'Content is downloading'); 1906 = @('IN PROGRESS', 'Content is ready, the installer starts next')
    1907 = @('FAILED', 'The download failed'); 1908 = @('FAILED', 'The download could not start'); 1909 = @('WAITING', 'Waiting until a user signs in')
    1913 = @('FAILED', 'The installation job could not be created'); 1914 = @('FAILED', 'The uninstall job could not be created')
    1915 = @('FAILED', 'The installer process could not be started'); 1916 = @('FAILED', 'The uninstall process could not be started')
    1920 = @('IN PROGRESS', 'The installer is running'); 1921 = @('IN PROGRESS', 'The uninstall is running')
    1922 = @('SUCCESS', 'App was installed'); 1923 = @('SUCCESS', 'App was removed'); 1924 = @('FAILED', 'The installation failed'); 1925 = @('FAILED', 'The uninstall failed')
    1926 = @('IN PROGRESS', 'The installer needs more time than expected')
}

function ConvertFrom-LobEvent {
    # Uses the values of the event and not the text, so it works in every Windows language.
    param($LogEvent)
    $info = $script:LobEvents[[int]$LogEvent.Id]; if (-not $info) { return }
    $values = @($LogEvent.Properties | ForEach-Object { $_.Value })
    $product = $values | Where-Object { "$_" -match '^\{?[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\}?$' } | Select-Object -First 1
    if (-not $product) { return }
    $code = $null; $end = $values[$values.Count - 1]
    if ($end -isnot [string] -and $info[0] -eq 'FAILED') { $code = "$end" }
    [pscustomobject]@{ Time = $LogEvent.TimeCreated; Id = [int]$LogEvent.Id; ProductCode = "{$("$product".Trim('{', '}').ToUpperInvariant())}"; Status = $info[0]; Text = $info[1]; Code = $code
        LogFile = $(if ($LogEvent.Id -in 1924, 1925) { "$($values[0])" } else { '' }) }
}

function Get-LobEvent {
    param([datetime]$From)
    try { $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Id = @($script:LobEvents.Keys); StartTime = $From } -ErrorAction Stop) } catch { return }
    foreach ($e in ($ev | Sort-Object TimeCreated, RecordId)) { ConvertFrom-LobEvent $e }
}

function Get-MsiEvent {
    # Windows Installer results: 1033 installed, 1034 removed.
    param([datetime]$From)
    try { $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; Id = 1033, 1034; StartTime = $From } -ErrorAction Stop) } catch { return }
    foreach ($e in ($ev | Sort-Object TimeCreated)) { if ($e.Properties.Count -ge 4) { [pscustomobject]@{ Time = $e.TimeCreated; Key = "$($e.RecordId)"; Removed = $e.Id -eq 1034; Name = "$($e.Properties[0].Value)"; Version = "$($e.Properties[1].Value)"; Result = "$($e.Properties[3].Value)" } } }
}

function Get-DownloadProgress {
    # Intune downloads with Delivery Optimization. The file ID of the job ends with the app ID and the app version.
    $out = @{}
    try {
        foreach ($j in (Get-DeliveryOptimizationStatus -ErrorAction Stop)) {
            if ("$($j.FileId)" -notmatch 'intunewin-bin_([0-9a-fA-F-]{36})_\d+') { continue }
            $id = $Matches[1].ToLowerInvariant(); if ([double]$j.FileSize -le 0) { continue }
            $out[$id] = [pscustomobject]@{ Percent = [int][math]::Floor(100 * [double]$j.TotalBytesDownloaded / [double]$j.FileSize); TotalMB = [math]::Round([double]$j.FileSize / 1MB, 1) }
        }
    } catch { Write-Verbose 'Delivery Optimization is not available.' }
    return $out
}

function New-LiveList {
    param($Session, [int]$Days = 7)
    $live = [pscustomobject]@{ Session = $Session; Rows = @{}; Next = 1; Days = $Days; EventFrom = (Get-Date).AddDays(-$Days); SeenEvents = @{}; Installed = $null; LobName = @{}; SlowCheck = [datetime]::MinValue; Typed = ''; Note = ''; Admin = (Test-Admin); Tick = 0
        Feed = (New-Object System.Collections.Generic.List[object]); FeedPos = @{}; FeedCheckin = $null }
    [void](Update-LiveList $live -First)
    return $live
}

function Add-Feed {
    # One line of the latest activity. A line with the same key as the newest one replaces it (for example a growing number of files).
    param($Live, $Time, [string]$Text, [string]$Color = 'Gray', [string]$Key)
    $f = $Live.Feed; $n = $f.Count; $x = [pscustomobject]@{ Time = $Time; Text = $Text; Color = $Color; Key = $Key }
    if ($n -and $Key -and $f[$n - 1].Key -eq $Key) { $f[$n - 1] = $x; return }
    $f.Add($x); if ($f.Count -gt 60) { $f.RemoveRange(0, 20) }
}

function Update-Feed {
    # Collects what is new in the stories of these apps since the last round.
    param($Live, [string[]]$Ids, [int]$Checked = 0)
    $s = $Live.Session; $first = $null -eq $Live.FeedCheckin; $new = @()
    if ($s.LastCheckin -and $s.LastCheckin -ne $Live.FeedCheckin) { $new += [pscustomobject]@{ Time = $s.LastCheckin; Text = 'Intune started to check the apps of this device'; Color = 'DarkCyan'; Key = '' } }
    $Live.FeedCheckin = if ($s.LastCheckin) { $s.LastCheckin } else { [datetime]::MinValue }
    foreach ($id in $Ids) {
        $st = $s.States[$id]; if (-not $st) { continue }
        $from = [int]$Live.FeedPos[$id]; $Live.FeedPos[$id] = $st.Timeline.Count
        for ($i = $from; $i -lt $st.Timeline.Count; $i++) {
            $e = $st.Timeline[$i]; if (-not $e.Time -or $e.Stage -eq 'Check-in') { continue }
            $c = $script:LevelColor[$e.Level]; $new += [pscustomobject]@{ Time = $e.Time; Text = "$($st.Name): $($e.Text)"; Color = $(if ($c) { $c } else { 'Gray' }); Key = $(if ($e.Text -like 'Downloading*') { "D|$id" } else { '' }) }
        }
    }
    foreach ($x in ($new | Sort-Object Time | Select-Object -Last 20)) { Add-Feed $Live $x.Time $x.Text $x.Color $x.Key }
    if ($Checked -and -not $first) { Add-Feed $Live $s.LastTime "$Checked other app$(if ($Checked -ne 1) { 's' }) checked, nothing to install" 'DarkGray' 'checked' }
}

function Set-LiveRow {
    # Creates or updates a row. The number of a row never changes, so the user cannot pick the wrong app while the list moves.
    param($Live, [string]$Key, [string]$Kind, [string]$Name, $Time, [string]$Status, [string]$Text, [string]$Seen)
    $row = $Live.Rows[$Key]
    if (-not $row) { $row = [pscustomobject]@{ Number = $Live.Next++; Key = $Key; Kind = $Kind; Name = $Name; Time = $Time; Status = ''; Text = ''; Seen = @(); Events = (New-Object System.Collections.Generic.List[object]) }; $Live.Rows[$Key] = $row }
    if ($Name) { $row.Name = $Name }
    if ($Time) { $row.Time = $Time }
    if ($Seen -and $row.Seen -notcontains $Seen) { $row.Seen += $Seen }
    $changed = $row.Status -ne $Status
    $row.Status = $Status; $row.Text = $Text
    return $changed
}

function Add-LateStory {
    # Puts a finding from the event log or registry at the right place of the timeline.
    param($State, [datetime]$Time, [string]$Stage, [string]$Text, [string]$Level = 'Info')
    foreach ($x in $State.Timeline) { if ($x.Text -eq $Text -and $x.Time -eq $Time) { return } }
    $at = $State.Timeline.Count
    while ($at -gt 0 -and $State.Timeline[$at - 1].Time -and $State.Timeline[$at - 1].Time -gt $Time) { $at-- }
    $State.Timeline.Insert($at, [pscustomobject]@{ Time = $Time; Stage = $Stage; Text = $Text; Level = $Level; Shown = $false })
}

function Find-LiveOwner {
    # Which app caused this installer event or registry change? Only an app whose installer ran at that time can be the owner.
    param($Live, [datetime]$Time, [string]$Name)
    $open = foreach ($row in $Live.Rows.Values) {
        if ($row.Kind -ne 'Win32') { continue }
        $st = $Live.Session.States[$row.Key]; if (-not $st -or -not $st.Attempts.Count) { continue }
        foreach ($a in $st.Attempts) {
            $end = if ($a.End) { $a.End } elseif ($a.Runs.Count -and $a.Runs[$a.Runs.Count - 1].ExitTime) { $a.Runs[$a.Runs.Count - 1].ExitTime } else { [datetime]::MaxValue.AddDays(-1) }
            if ($Time -ge $a.Start.AddSeconds(-5) -and $Time -le $end.AddMinutes(2)) { [pscustomobject]@{ Row = $row; State = $st; Score = (Get-TokenScore (Get-NameToken $st.Name) $Name) }; break }
        }
    }
    $open = @($open | Sort-Object Score -Descending)
    if ($open.Count -and ($open[0].Score -ge 0.5 -or $open.Count -eq 1)) { return $open[0] }
}

function Update-LiveEvent {
    param($Live)
    $from = $Live.EventFrom; $Live.EventFrom = (Get-Date).AddSeconds(-20); $changed = @()
    foreach ($e in @(Get-LobEvent $from)) {
        $id = "L|$($e.Time.Ticks)|$($e.Id)|$($e.ProductCode)"; if ($Live.SeenEvents[$id]) { continue }; $Live.SeenEvents[$id] = $true
        $text = if ($e.Code) { $i = Get-ErrorInfo $e.Code; "$($e.Text): $($i.Title)" } else { $e.Text }
        if (Set-LiveRow $Live $e.ProductCode 'MSI' (Get-LobName $Live $e.ProductCode) $e.Time $e.Status $text 'Event') { $changed += $e.ProductCode }
        $Live.Rows[$e.ProductCode].Events.Add($e)
    }
    foreach ($e in @(Get-MsiEvent $from)) {
        $id = "M|$($e.Key)"; if ($Live.SeenEvents[$id]) { continue }; $Live.SeenEvents[$id] = $true
        $o = Find-LiveOwner $Live $e.Time $e.Name; if (-not $o) { continue }
        $good = $e.Result -in '0', '3010', '1641'
        Add-LateStory $o.State $e.Time 'Event Viewer' "Windows Installer: $($e.Name) $($e.Version) $(if ($e.Removed) { 'removed' } else { 'installed' }), result $($e.Result)" $(if ($good) { 'Good' } else { 'Bad' })
        if ($o.Row.Seen -notcontains 'Event') { $o.Row.Seen += 'Event' }
    }
    return $changed
}

function Get-LobName {
    param($Live, [string]$ProductCode)
    if (-not $Live.LobName[$ProductCode]) {
        $u = Get-UninstallEntry | Where-Object { $_.Key -eq $ProductCode -and $_.Name } | Select-Object -First 1
        $f = if ($u) { $u.Name } else { Get-LobMsi | Where-Object { $_.ProductCode -eq $ProductCode } | Select-Object -First 1 | ForEach-Object { $_.File } }
        if (-not $f) { return "MSI app $ProductCode" }
        $Live.LobName[$ProductCode] = $f
    }
    return $Live.LobName[$ProductCode]
}

function Update-LiveRegistry {
    param($Live)
    $now = Get-Date; $changed = @()
    # MSI apps: the status in the registry is newer than the last event.
    foreach ($m in @(Get-LobMsi)) {
        $pc = $m.ProductCode.ToUpperInvariant(); $row = $Live.Rows[$pc]
        $state = switch ($m.Status) { { $_ -in 30, 60 } { 'FAILED' } 70 { 'SUCCESS' } { $_ -in 20, 40, 50 } { 'IN PROGRESS' } default { 'WAITING' } }
        if (-not $row) { if ($state -eq 'SUCCESS') { continue } }
        elseif ($row.Status -eq $state) { if ($row.Seen -notcontains 'Reg') { $row.Seen += 'Reg' }; continue }
        $text = "$($m.StatusText)$(if ($m.LastError) { ": $((Get-ErrorInfo $m.LastError).Title)" })"
        if (Set-LiveRow $Live $pc 'MSI' (Get-LobName $Live $m.ProductCode) $(if ($row) { $now } else { $m.Created }) $state $text 'Reg') { $changed += $pc }
    }
    # Installed programs: what appeared or disappeared since the last check?
    $list = @{}; foreach ($u in @(Get-UninstallEntry)) { if ($u.Name) { $list["$($u.Scope)|$($u.Key)|$($u.Version)"] = $u } }
    if ($Live.Installed) {
        $diff = @($list.Keys | Where-Object { -not $Live.Installed.ContainsKey($_) } | ForEach-Object { [pscustomobject]@{ Entry = $list[$_]; Text = 'Windows now lists' } }) + @($Live.Installed.Keys | Where-Object { -not $list.ContainsKey($_) } | ForEach-Object { [pscustomobject]@{ Entry = $Live.Installed[$_]; Text = 'Windows no longer lists' } })
        foreach ($d in $diff) {
            $o = Find-LiveOwner $Live $now $d.Entry.Name; if (-not $o) { continue }
            Add-LateStory $o.State $now 'Registry' "$($d.Text): $($d.Entry.Name) $($d.Entry.Version)" 'Info'
            if ($o.Row.Seen -notcontains 'Reg') { $o.Row.Seen += 'Reg' }
        }
    }
    $Live.Installed = $list
    return $changed
}

function Update-ImeRegistry {
    # Result that Intune stored for the app. Readable for administrators only.
    param($Live, [string]$Id)
    foreach ($r in @(Get-ImeRegistryState $Id)) {
        $t = @($r.Compliance, $r.Enforcement, $(if ($r.ErrorCode) { (Get-ErrorInfo $r.ErrorCode).Hex }) | Where-Object { $_ }) -join ', '; if (-not $t) { continue }
        $row = $Live.Rows[$Id]; if ($row.Seen -notcontains 'Reg') { $row.Seen += 'Reg' }
        $st = $Live.Session.States[$Id]; $txt = "Intune stored ($($r.Scope)): $t"
        if (-not @($st.Timeline | Where-Object { $_.Stage -eq 'Registry' } | Select-Object -Last 2 | Where-Object { $_.Text -eq $txt }).Count) { Add-LateStory $st (Get-Date) 'Registry' $txt }
    }
}

function Update-LiveList {
    # One round: read everything that is new. Returns the keys of the rows whose status changed.
    param($Live, [switch]$First)
    $s = $Live.Session; $changed = @(); $todo = @{}; $other = 0
    if ($First) { foreach ($id in @($s.Active.Keys)) { $t = (Get-AppState $s $id).Active; if (-not $s.Live -or $t -ge (Get-Date).AddDays(-$Live.Days)) { $todo[$id] = $true } } }
    else {
        foreach ($id in @(Update-Session $s)) { if ($s.Active[$id] -or $Live.Rows[$id]) { $todo[$id] = $true } elseif ([int]$s.Policies[$id].Intent -ne 0) { $other++ } }
        foreach ($id in $s.NewApps.ToArray()) { if ([int]$s.Policies[$id].Intent -ne 0) { $todo[$id] = $true } }
        $s.NewApps.Clear()
    }
    foreach ($row in $Live.Rows.Values) { if ($row.Kind -eq 'Win32' -and $row.Status -in 'IN PROGRESS', 'NEW') { $todo[$row.Key] = $true } }
    $now = if ($s.Live) { Get-Date } elseif ($s.LastTime) { $s.LastTime } else { Get-Date }

    if ($s.Live) {
        $loading = @($todo.Keys | Where-Object { $d = (Get-AppState $s $_).Download; $d -and $d.Percent -lt 100 -and -not $d.Error -and $now -lt $d.Start.AddHours(2) })
        if ($loading.Count) {
            $progress = Get-DownloadProgress
            foreach ($id in $loading) {
                $p = $progress[$id]; if (-not $p) { continue }
                $st = Get-AppState $s $id; $st.Download.Percent = [math]::Min(99, $p.Percent); $st.Download.TotalMB = $p.TotalMB
                Add-Story $st $now 'Download' "Downloading: $($st.Download.Percent)% of $($p.TotalMB) MB"
            }
        }
    }
    # On the first run the newest activity gets number 1.
    $ids = @($todo.Keys | Sort-Object { $t = (Get-AppState $s $_).Active; if ($t) { - $t.Ticks } else { 0 } })
    foreach ($id in $ids) {
        $st = Get-AppState $s $id; $v = Get-Verdict $st $now
        $text = $v.Headline; if ($v.Code -and $v.Status -eq 'FAILED') { $text = "$(if ($v.Code.Win32) { $v.Code.Win32 } else { $v.Code.Hex }): $text" }
        $run = if ($st.Attempts.Count) { $st.Attempts[$st.Attempts.Count - 1] } else { $null }
        if ($run -and $v.Status -eq 'IN PROGRESS' -and $v.Stage -eq 'Installer') {
            $fc = Get-FileCount $run.Start
            if ($fc -and $fc.Files) { $text += ", $($fc.Files) new files"; Add-Feed $Live $now "$($st.Name): $($fc.Files) new files ($($fc.Binaries) programs and DLLs), last $($fc.Last)" 'Gray' "F|$id" }
        }
        $status = if (-not $st.Active -and $v.Status -eq 'WAITING') { 'NEW' } else { $v.Status }
        $time = if ($st.Active) { $st.Active } elseif ($Live.Rows[$id]) { $null } else { $now }
        if (Set-LiveRow $Live $id 'Win32' $st.Name $time $status $text 'Log') { $changed += $id }
        if ($s.Live -and $Live.Admin) { Update-ImeRegistry $Live $id }
    }
    if ($s.Live -and ($First -or $ids.Count -or (Get-Date) -ge $Live.SlowCheck)) {
        $Live.SlowCheck = (Get-Date).AddSeconds(15)
        $msi = @(Update-LiveEvent $Live) + @(Update-LiveRegistry $Live); $changed += $msi
        if (-not $First) { foreach ($k in ($msi | Select-Object -Unique)) { $r = $Live.Rows[$k]; Add-Feed $Live $now "$($r.Name): $($r.Text)" $script:StatusColor[$r.Status] } }
    }
    Update-Feed $Live $ids $other
    return $changed
}

# ---------------------------------------------------------------- screen
function Limit-Text { param([string]$Text, [int]$Width) if ($Text.Length -le $Width) { $Text.PadRight($Width) } else { $Text.Substring(0, [math]::Max(0, $Width - 2)) + '..' } }

function Get-LiveHead {
    # First line with a running clock, so everybody sees that the tool is working.
    param($Live, [int]$Width = 120)
    $w = [math]::Max(70, [math]::Min(170, $Width - 1)); $s = $Live.Session
    $right = "$('|/-\'[$Live.Tick % 4])  $((Get-Date).ToString('HH:mm:ss'))"
    return , @(@{ T = '  Intune App Watch'; C = 'White' }, @{ T = " by $script:Author  "; C = 'Magenta' }, @{ T = (Limit-Text $(if ($s.Live) { 'WATCHING all apps' } else { 'WATCHING copied logs' }) ($w - 25 - $script:Author.Length - $right.Length)); C = 'Green' }, @{ T = $right; C = 'Green' })
}

function Get-LiveScreen {
    # Builds the screen as lines of colored parts. Keeps to the given size, so nothing wraps or scrolls.
    param($Live, [int]$Width = 120, [int]$Height = 30)
    $s = $Live.Session; $w = [math]::Max(70, [math]::Min(170, $Width - 1)); $lines = New-Object System.Collections.Generic.List[object]
    $add = { param([object[]]$parts) $lines.Add($parts) }
    & $add (Get-LiveHead $Live $Width)
    & $add @(@{ T = '  ' + ('-' * ($w - 4)); C = 'DarkGray' })
    $rows = @($Live.Rows.Values | Sort-Object @{ e = { if ($_.Status -eq 'IN PROGRESS') { 0 } else { 1 } } }, @{ e = { $_.Time }; Descending = $true })
    $feedMax = if ($Height -ge 28) { 6 } elseif ($Height -ge 22) { 4 } else { 0 }
    $max = [math]::Max(3, $Height - 12 - $(if ($feedMax) { $feedMax + 2 } else { 0 })); $show = @($rows | Select-Object -First $max)
    if ($show.Count) {
        $free = $w - 2 - 5 - 13 - 16 - 14; $nameW = [int][math]::Floor($free * 0.45); $textW = $free - $nameW - 2
        & $add @(@{ T = "  $('No'.PadLeft(3))  $('Time'.PadRight(13))$('App'.PadRight($nameW))  $('Status'.PadRight(16))$('What happens'.PadRight($textW))Seen in"; C = 'DarkCyan' })
        foreach ($r in $show) {
            $time = if (-not $r.Time) { '' } elseif ($r.Time.Date -eq (Get-Date).Date) { $r.Time.ToString('HH:mm:ss') } else { $r.Time.ToString('MM-dd HH:mm') }
            $c = if ($r.Status -eq 'NEW') { 'Cyan' } else { $script:StatusColor[$r.Status] }; if (-not $c) { $c = 'Gray' }
            & $add @(@{ T = "  $("$($r.Number)".PadLeft(3))  "; C = 'White' }, @{ T = $time.PadRight(13); C = 'DarkGray' }, @{ T = (Limit-Text $r.Name $nameW) + '  '; C = 'Gray' }, @{ T = $r.Status.PadRight(16); C = $c }, @{ T = (Limit-Text $r.Text ($textW - 1)) + ' '; C = 'Gray' }, @{ T = ($r.Seen -join '+'); C = 'DarkGray' })
        }
        if ($rows.Count -gt $show.Count) { & $add @(@{ T = "       ... and $($rows.Count - $show.Count) older"; C = 'DarkGray' }) }
    }
    else {
        & $add @(@{ T = '  Nothing is downloading or installing right now.'; C = 'Yellow' })
        & $add @(@{ T = '  Start the app in the Company Portal or sync the device. It appears here.'; C = 'Gray' })
    }
    if ($feedMax) {
        & $add @(); & $add @(@{ T = '  Latest activity'; C = 'DarkCyan' })
        $last = @($Live.Feed | Select-Object -Last $feedMax)
        for ($i = $last.Count - 1; $i -ge 0; $i--) {
            $f = $last[$i]; $time = if (-not $f.Time) { '' } elseif ($f.Time.Date -eq (Get-Date).Date) { $f.Time.ToString('HH:mm:ss') } else { $f.Time.ToString('MM-dd HH:mm') }
            & $add @(@{ T = "  $($time.PadRight(13))"; C = 'DarkGray' }, @{ T = (Limit-Text $f.Text ($w - 17)).TrimEnd(); C = $f.Color })
        }
        if (-not $last.Count) { & $add @(@{ T = '  Nothing new yet.'; C = 'DarkGray' }) }
        for ($i = [math]::Max(1, $last.Count); $i -lt $feedMax; $i++) { & $add @() }
    }
    & $add @()
    $count = @($s.Policies.Values | Where-Object { [int]$_.Intent -ne 0 }).Count
    & $add @(@{ T = (Limit-Text "  $count apps assigned. $(if ($s.LastCheckin) { "Last app check-in of Intune: $($s.LastCheckin.ToString('MM-dd HH:mm'))." }) The list shows the last $($Live.Days) days." ($w - 1)); C = 'DarkGray' })
    if ($Live.Note) { & $add @(@{ T = (Limit-Text "  $($Live.Note)" ($w - 1)); C = 'Yellow' }) }
    & $add @(@{ T = '  Keeps watching by itself. You do not need to type anything.'; C = 'Green' })
    & $add @(@{ T = "  Number or app name = details    L2 = everything that number 2 changed"; C = 'DarkCyan' })
    & $add @(@{ T = "  T = track own setup  C = AI help$(if ((Get-CopilotSetting).On) { ' (Copilot on)' } elseif (Get-LocalAiModel) { ' (local AI on)' })  ? = known errors  Q = quit"; C = 'DarkCyan' })
    return , $lines.ToArray()
}

function Write-LiveLine {
    param([object[]]$Parts, [int]$Pad = 0)
    $n = 0
    foreach ($p in $Parts) { if ($p) { Write-Host $p.T -NoNewline -ForegroundColor $p.C; $n += $p.T.Length } }
    Write-Host $(if ($Pad -gt $n) { ' ' * ($Pad - $n) } else { '' })
}

function Test-Keyboard { try { if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $false }; [void][Console]::KeyAvailable; return $true } catch { return $false } }

function Show-LiveScreen {
    # Redraws in place. A new page is started only at the beginning and after the window size changed, so older output stays in the scroll area.
    param($Live, $View)
    $w = [Console]::WindowWidth; $h = [Console]::WindowHeight
    if ($View.Width -ne $w -or $View.Height -ne $h) {
        for ($i = 0; $i -lt $h; $i++) { [Console]::WriteLine() }
        $View.Width = $w; $View.Height = $h; $View.Top = [math]::Max(0, [Console]::CursorTop - $h + 1); $View.Lines = 0
    }
    $lines = Get-LiveScreen $Live $w $h
    [Console]::CursorVisible = $false
    try {
        [Console]::SetCursorPosition(0, $View.Top)
        foreach ($l in $lines) { Write-LiveLine $l ($w - 1) }
        # The input line appears only while the user types.
        Write-LiveLine @(@{ T = $(if ($Live.Typed) { "  > $($Live.Typed)" } else { '' }); C = 'White' }) ($w - 1)
        for ($i = $lines.Count + 1; $i -lt $View.Lines; $i++) { Write-LiveLine @() ($w - 1) }
        $View.Lines = $lines.Count + 1
        [Console]::SetCursorPosition([math]::Min($w - 1, 4 + $Live.Typed.Length), $View.Top + $lines.Count)
    } finally { [Console]::CursorVisible = [bool]$Live.Typed }
}

function Show-LiveHead {
    # Only the first line, every second. Skipped while the user types, so the cursor does not jump.
    param($Live, $View)
    $Live.Tick++
    if ($Live.Typed -or $View.Width -ne [Console]::WindowWidth -or $View.Height -ne [Console]::WindowHeight) { return }
    $x = [Console]::CursorLeft; $y = [Console]::CursorTop
    [Console]::SetCursorPosition(0, $View.Top); Write-LiveLine (Get-LiveHead $Live $View.Width) ($View.Width - 1); [Console]::SetCursorPosition($x, $y)
}

function Add-LiveKey {
    # Handles one key of the input line. Returns the text when Enter was pressed, otherwise nothing.
    param($Live, [ConsoleKeyInfo]$Key)
    if ($Key.Key -eq 'Enter') { $t = $Live.Typed.Trim(); $Live.Typed = ''; return [pscustomobject]@{ Text = $t } }
    if ($Key.Key -eq 'Escape') { $Live.Typed = '' }
    elseif ($Key.Key -eq 'Backspace') { if ($Live.Typed) { $Live.Typed = $Live.Typed.Substring(0, $Live.Typed.Length - 1) } }
    elseif ([int]$Key.KeyChar -ge 32 -and $Live.Typed.Length -lt 60) { $Live.Typed += $Key.KeyChar }
}

function Read-LiveInput {
    # Waits for the next round. Waits longer while the user is typing, so the input line does not freeze.
    param($Live, $View, [int]$Seconds)
    $end = (Get-Date).AddSeconds($Seconds); $beat = (Get-Date).AddSeconds(1)
    while ((Get-Date) -lt $end) {
        if ((Get-Date) -ge $beat) { $beat = (Get-Date).AddSeconds(1); Show-LiveHead $Live $View }
        if ([Console]::KeyAvailable) {
            while ([Console]::KeyAvailable) { $r = Add-LiveKey $Live ([Console]::ReadKey($true)); if ($r) { return $r } }
            $Live.Note = ''; Show-LiveScreen $Live $View
            if ($Live.Typed) { $end = (Get-Date).AddSeconds([math]::Max(6, $Seconds)) }
        }
        Start-Sleep -Milliseconds 60
    }
}

function Resolve-LiveCommand {
    param($Live, [string]$Text)
    $t = $Text.Trim(); $out = [pscustomobject]@{ Kind = 'Stay'; Value = $null; Note = '' }
    if (-not $t) { return $out }
    if ($t -in 'q', 'quit', 'exit') { $out.Kind = 'Quit' }
    elseif ($t -eq '?') { $out.Kind = 'Known' }
    elseif ($t -in 'c', 'ai', 'copilot') { $out.Kind = 'Copilot' }
    elseif ($t -in 't', 'track') { $out.Kind = 'Own' }
    elseif ($t -match '^l\s*(\d{1,4})?$') {
        # L = changes of the newest installation, L2 = changes of number 2.
        $row = if ($Matches[1]) { $n = [int]$Matches[1]; $Live.Rows.Values | Where-Object { $_.Number -eq $n } | Select-Object -First 1 } else { $x = Get-Installation $Live | Select-Object -Last 1; if ($x) { $Live.Rows[$x.Id] } }
        if ($row) { $out.Kind = 'Changes'; $out.Value = $row.Key } else { $out.Note = 'There is no installation in the list yet.' }
    }
    elseif ($t -match '^(\d{1,4})$') {
        $row = $Live.Rows.Values | Where-Object { $_.Number -eq [int]$t } | Select-Object -First 1
        if ($row) { $out.Kind = $row.Kind; $out.Value = $row.Key } else { $out.Note = "There is no number $t in the list." }
    }
    else { $out.Kind = 'Name'; $out.Value = $t }
    return $out
}

function Start-LiveList {
    # Shows the list until the user picks something. Returns Kind (Win32, MSI, Name, Known, Copilot, Quit) and Value.
    param($Live, [int]$Seconds = 5, [switch]$Once)
    if ($Once -or -not (Test-Keyboard)) {
        Write-Host ''; foreach ($l in (Get-LiveScreen $Live 120 60)) { Write-LiveLine $l }
        if ($Once) { return [pscustomobject]@{ Kind = 'Quit'; Value = $null; Note = '' } }
        $a = Read-Host '  >'; if (-not $a) { return [pscustomobject]@{ Kind = 'Quit'; Value = $null; Note = '' } }
        return Resolve-LiveCommand $Live $a
    }
    $view = [pscustomobject]@{ Width = 0; Height = 0; Top = 0; Lines = 0 }; $Live.Typed = ''
    while ($true) {
        Set-WindowTitle; Show-LiveScreen $Live $view
        $in = Read-LiveInput $Live $view $Seconds
        if ($in) {
            $r = Resolve-LiveCommand $Live $in.Text
            if ($r.Kind -ne 'Stay') { $Live.Note = ''; [Console]::CursorVisible = $true; Write-Host ''; return $r }
            $Live.Note = $r.Note
        }
        else { [void](Update-LiveList $Live); Update-Recorder $Live }
    }
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCCvqNmPg0MqnrVE
# zFDhVqU9KGwxRhmrb+1DeZB4OpgNv6CCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCAGsG8+t6Og4zEY0gNcf0ZEg1KW+rVbfQGhcgq08SvbKDANBgkqhkiG9w0BAQEF
# AASCAYAxr2NwL14PB41D1dKF/aoHacmFnCVLTfVIgcernWi09nGXvxjp42dXQZ0T
# P8r+3PUiDXFaJ5SHnvMCI427aW0DnPmWXfPYCiDG2P3fIhac/9cED/peW5Zp/TOt
# EEV81R294pZkibukGpfbJbjcZQqfItECp52eXvl6PIHLKnWcSKsPgJ8WnEGLwJh9
# ydGRhELfoMxD7923cpBRkKhDZwQTuk1mo9qMRxfl+KjWp44dQP5DJ76eSE1lIkPc
# Giox5xnF3bXhzg2g+H5xpZKE/C7AwcKnGDZ+2rA7VV/9JJVSpb/Jii0M+jsbjFsE
# rGHTYowVx9uFfQVnIZUAEgP88GQudLNUoy2PtYZGmaeh02kMpSuLXDcc6KYhWn5a
# K/Ic6i/HdWAuwtTv0kvc14R0nu0XI4oko/ugj0iZPDsintnxp8IgwHw5EwZM2gGM
# r2ZLiCWLzYMCa3irNEH7Zr1TySZ8h+97NNSQBfPbEqdWiM4ABcz2xyAFDsS8BybI
# y4zeRNw=
# SIG # End signature block
