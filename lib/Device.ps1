# Device.ps1 - read-only checks on the device: registry, event logs, detection rules and installer logs.

$script:ImeLogNames = 'AgentExecutor', 'AppActionProcessor', 'AppWorkload', 'ClientCertCheck', 'ClientHealth', 'DeviceHealthMonitoring', 'HealthScripts', 'IntuneManagementExtension', 'NotificationInfraLogs', 'Sensor', 'SensorFramework', 'SignatureValidation', 'Win32AppInventory'

function Test-Admin { (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }

function Open-RegKey {
    param([string]$Hive = 'LocalMachine', [string]$Path, [string]$View = 'Registry64')
    try { return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$Hive, [Microsoft.Win32.RegistryView]$View).OpenSubKey($Path) } catch { return $null }
}

# ---------------------------------------------------------------- registry: IME
function Get-ImeRegistryState {
    # Stored result of the app per user. 00000000-... is the device itself.
    param([string]$AppId, [string]$Hive = 'LocalMachine', [string]$Root = 'SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps')
    $out = New-Object System.Collections.Generic.List[object]
    $base = Open-RegKey $Hive $Root
    if (-not $base) { return }
    foreach ($user in $base.GetSubKeyNames()) {
        if ($user -notmatch '^[0-9a-fA-F-]{36}$') { continue }
        $uk = $base.OpenSubKey($user); if (-not $uk) { continue }
        $grs = $null
        $gk = $uk.OpenSubKey('GRS')
        if ($gk) { foreach ($h in $gk.GetSubKeyNames()) { $hk = $gk.OpenSubKey($h); $val = $hk.GetValue($AppId); if ($val) { $grs = ConvertTo-LooseDate "$val" } } }
        foreach ($name in $uk.GetSubKeyNames()) {
            if (-not $name.StartsWith($AppId, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $ak = $uk.OpenSubKey($name); $item = [ordered]@{ Scope = $(if ($user -match '^[0-]+$') { 'Device' } else { "User $user" }); Key = $name; Compliance = $null; Enforcement = $null; ErrorCode = $null; Applicability = $null; LastStart = $grs }
            foreach ($part in 'ComplianceStateMessage', 'EnforcementStateMessage') {
                $pk = $ak.OpenSubKey($part); if (-not $pk) { continue }
                $j = ConvertFrom-JsonList "$($pk.GetValue($part))" | Select-Object -First 1; if (-not $j) { continue }
                if ($part -like 'Comp*') {
                    $item.Compliance = switch ([int]$j.ComplianceState) { 1 { 'Installed' } 2 { 'Not installed' } 4 { 'Error' } 5 { 'Unknown' } default { "$($j.ComplianceState)" } }
                    if ($null -ne $j.Applicability) { $item.Applicability = $script:ApplicabilityStates[[int]$j.Applicability] }
                } else { if ($null -ne $j.EnforcementState) { $item.Enforcement = $script:EnforcementStates[[int]$j.EnforcementState] } }
                if ($j.ErrorCode) { $item.ErrorCode = $j.ErrorCode }
            }
            $out.Add([pscustomobject]$item)
        }
    }
    return $out.ToArray()
}

function Get-UninstallEntry {
    # Installed programs of the machine (64 and 32 bit) and of all signed-in users.
    $sub = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $places = @(@('LocalMachine', $sub, 'Registry64', 'Machine 64-bit'), @('LocalMachine', $sub, 'Registry32', 'Machine 32-bit'))
    try { foreach ($sid in [Microsoft.Win32.Registry]::Users.GetSubKeyNames()) { if ($sid -match '^S-1-(5-21|12-1)-[\d-]+$') { $places += , @('Users', "$sid\$sub", 'Registry64', 'User') } } } catch { Write-Verbose 'User hives are not readable.' }
    foreach ($p in $places) {
        $k = Open-RegKey $p[0] $p[1] $p[2]; if (-not $k) { continue }
        foreach ($n in $k.GetSubKeyNames()) {
            $s = $null; try { $s = $k.OpenSubKey($n) } catch { continue }
            if (-not $s) { continue }
            $dn = "$($s.GetValue('DisplayName'))"; if (-not $dn -and $n -notmatch '^\{') { continue }
            [pscustomobject]@{ Key = $n; Name = $dn; Version = "$($s.GetValue('DisplayVersion'))"; Publisher = "$($s.GetValue('Publisher'))"; InstallDate = "$($s.GetValue('InstallDate'))"; Scope = $p[3] }
        }
    }
}

function Get-LobMsi {
    # MSI line-of-business apps are installed by the Windows MDM client, not by the IME.
    $k = Open-RegKey 'LocalMachine' 'SOFTWARE\Microsoft\EnterpriseDesktopAppManagement'; if (-not $k) { return }
    foreach ($sid in $k.GetSubKeyNames()) {
        $mk = $k.OpenSubKey("$sid\MSI"); if (-not $mk) { continue }
        foreach ($pc in $mk.GetSubKeyNames()) {
            $a = $mk.OpenSubKey($pc); $st = [int]$a.GetValue('Status', 0); $u = "$($a.GetValue('CurrentDownloadUrl'))"; $c = $a.GetValue('CreationTime')
            [pscustomobject]@{ ProductCode = $pc; Version = "$($a.GetValue('ProductVersion'))"; Status = $st; StatusText = $script:MsiStatus[$st]; LastError = $a.GetValue('LastError', 0); File = $(if ($u) { ($u -split '\?')[0].TrimEnd('/') -replace '^.*/', '' } else { '' })
                Created = $(if ($c) { try { [datetime]::FromFileTime([int64]$c) } catch { $null } } else { $null }) }
        }
    }
}

# ---------------------------------------------------------------- detection rules
$script:Ops = @{ 0 = 'exists'; 1 = 'equals'; 2 = 'is not equal to'; 4 = 'is greater than'; 5 = 'is greater than or equal to'; 8 = 'is less than'; 9 = 'is less than or equal to' }

function Compare-RuleValue {
    param($Actual, $Expected, [int]$Operator, [string]$Kind)
    $c = $null
    if ($Kind -eq 'version') {
        $va = $null; $ve = $null
        $fix = { param($s) $p = @(("$s" -replace '[^\d\.].*$', '').Trim('.') -split '\.' | Where-Object { $_ -ne '' }); while ($p.Count -lt 4) { $p += '0' }; ($p[0..3] -join '.') }
        if ([version]::TryParse((& $fix $Actual), [ref]$va) -and [version]::TryParse((& $fix $Expected), [ref]$ve)) { $c = $va.CompareTo($ve) }
    }
    elseif ($Kind -eq 'number') { $na = 0.0; $ne = 0.0; if ([double]::TryParse("$Actual", [ref]$na) -and [double]::TryParse("$Expected", [ref]$ne)) { $c = $na.CompareTo($ne) } }
    elseif ($Kind -eq 'date') { $da = [datetime]::MinValue; $de = [datetime]::MinValue; if ([datetime]::TryParse("$Actual", [ref]$da) -and [datetime]::TryParse("$Expected", [ref]$de)) { $c = $da.CompareTo($de) } }
    if ($null -eq $c) { $c = [string]::Compare("$Actual", "$Expected", $true) }
    switch ($Operator) { 1 { $c -eq 0 } 2 { $c -ne 0 } 4 { $c -gt 0 } 5 { $c -ge 0 } 8 { $c -lt 0 } 9 { $c -le 0 } default { $true } }
}

function Expand-RulePath {
    param([string]$Path, [bool]$Use32)
    $p = $Path
    if ($Use32 -and ${env:ProgramFiles(x86)}) { $p = $p -replace '(?i)%ProgramFiles%', ${env:ProgramFiles(x86)}.Replace('$', '$$') }
    elseif ($env:ProgramW6432) { $p = $p -replace '(?i)%ProgramFiles%', $env:ProgramW6432.Replace('$', '$$') }
    [Environment]::ExpandEnvironmentVariables($p)
}

function Test-DetectionRule {
    # Tests file, registry and MSI rules on this device. Scripts are shown but never executed.
    param($Policy, [bool]$Live = $true)
    $ex = ConvertFrom-JsonList "$($Policy.InstallEx)" | Select-Object -First 1
    $asUser = $ex -and [int]$ex.RunAs -eq 0
    foreach ($rule in (ConvertFrom-JsonList "$($Policy.DetectionRule)")) {
        $d = ConvertFrom-JsonList "$($rule.DetectionText)" | Select-Object -First 1; if (-not $d) { continue }
        $o = [pscustomobject]@{ Type = ''; Rule = ''; Actual = ''; Result = 'Not tested'; Hint = ''; Script = $null }
        $userPath = "$($d.Path)" -match '(?i)%(localappdata|appdata|userprofile|temp|tmp)%|^HK(CU|EY_CURRENT_USER)'
        if ($userPath -and -not $asUser) { $o.Hint = 'This app runs as SYSTEM, so this path points to the SYSTEM profile and not to the signed-in user. Use a machine-wide path.' }
        switch ([int]$rule.DetectionType) {
            0 {
                $o.Type = 'Registry'; $use32 = [bool]$d.Check32BitOn64System
                $what = "$($d.Path)$(if ($d.KeyName) { ", value '$($d.KeyName)'" })"
                $kind = switch ([int]$d.DetectionType) { 4 { 'number' } 5 { 'version' } default { 'text' } }
                $o.Rule = switch ([int]$d.DetectionType) { 1 { "$what exists" } 2 { "$what does not exist" } default { "$what $($script:Ops[[int]$d.Operator]) $($d.DetectionValue)" } }
                if (-not $Live) { break }
                if ($userPath) { $o.Result = 'Not tested'; $o.Actual = 'Per-user registry path'; break }
                $sub = "$($d.Path)" -replace '(?i)^(HKEY_LOCAL_MACHINE|HKLM)(:)?\\', ''
                $read = { param($view) $k = Open-RegKey 'LocalMachine' $sub $view; if (-not $k) { return [pscustomobject]@{ Key = $false; Has = $false; Val = $null } }
                    if (-not $d.KeyName) { return [pscustomobject]@{ Key = $true; Has = $true; Val = $k.GetValue('') } }
                    $has = @($k.GetValueNames()) -contains $d.KeyName; [pscustomobject]@{ Key = $true; Has = $has; Val = $(if ($has) { $k.GetValue($d.KeyName) } else { $null }) } }
                $mine = & $read $(if ($use32) { 'Registry32' } else { 'Registry64' }); $other = & $read $(if ($use32) { 'Registry64' } else { 'Registry32' })
                $o.Actual = if (-not $mine.Key) { 'Key not found' } elseif (-not $mine.Has) { 'Key found, value not found' } else { "Found: $($mine.Val)" }
                $pass = switch ([int]$d.DetectionType) { 1 { $mine.Has } 2 { -not $mine.Has } default { $mine.Has -and (Compare-RuleValue $mine.Val $d.DetectionValue ([int]$d.Operator) $kind) } }
                $o.Result = if ($pass) { 'Match' } else { 'No match' }
                if (-not $pass -and -not $mine.Has -and $other.Has) { $o.Hint = "The value exists in the $(if ($use32) { '64-bit' } else { '32-bit' }) registry. Change 'Associated with a 32-bit app on 64-bit clients' to $(if ($use32) { 'No' } else { 'Yes' })." }
                elseif (-not $pass -and $mine.Has -and [int]$d.Operator -eq 1 -and $kind -eq 'version') { $o.Hint = 'The rule needs exactly this version. Use "greater than or equal" for apps that update themselves.' }
            }
            1 {
                $o.Type = 'MSI'; $o.Rule = "Product code $($d.ProductCode)$(if ($d.ProductVersion) { ", version $($script:Ops[[int]$d.ProductVersionOperator]) $($d.ProductVersion)" })"
                if (-not $Live) { break }
                $hit = Get-UninstallEntry | Where-Object { $_.Key -eq $d.ProductCode } | Select-Object -First 1
                $pass = [bool]$hit; if ($hit -and $d.ProductVersion) { $pass = Compare-RuleValue $hit.Version $d.ProductVersion ([int]$d.ProductVersionOperator) 'version' }
                $o.Actual = if ($hit) { "Installed: $($hit.Name) $($hit.Version)" } else { 'Product code is not installed' }
                $o.Result = if ($pass) { 'Match' } else { 'No match' }
                if (-not $hit) { $o.Hint = 'The product code changes with most new MSI versions. Compare it with the product code of the MSI in the package.' }
            }
            2 {
                $o.Type = 'File'; $use32 = "$($d.Check32BitOn64System)" -eq 'True'; $raw = (Join-Path "$($d.Path)" "$($d.FileOrFolderName)")
                $dt = [int]$d.DetectionType
                $o.Rule = switch ($dt) { 1 { "$raw exists" } 6 { "$raw does not exist" } default { "$raw $(switch ($dt) { 2 { 'modified date' } 3 { 'created date' } 4 { 'version' } 5 { 'size in MB' } }) $($script:Ops[[int]$d.Operator]) $($d.DetectionValue)" } }
                if (-not $Live) { break }
                if ($userPath) { $o.Actual = 'Per-user path'; break }
                $full = Expand-RulePath $raw $use32; $alt = Expand-RulePath $raw (-not $use32)
                $item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue; $val = $null; $kind = 'text'
                if ($item) {
                    switch ($dt) { 2 { $val = $item.LastWriteTime; $kind = 'date' } 3 { $val = $item.CreationTime; $kind = 'date' } 5 { $val = [math]::Floor($item.Length / 1MB); $kind = 'number' }
                        4 { $vi = $item.VersionInfo; $val = "$($vi.FileMajorPart).$($vi.FileMinorPart).$($vi.FileBuildPart).$($vi.FilePrivatePart)"; $kind = 'version' } }
                }
                $o.Actual = if (-not $item) { "Not found: $full" } elseif ($null -ne $val) { "Found with: $val" } else { 'Found' }
                $pass = switch ($dt) { 1 { [bool]$item } 6 { -not $item } default { $item -and (Compare-RuleValue $val $d.DetectionValue ([int]$d.Operator) $kind) } }
                $o.Result = if ($pass) { 'Match' } else { 'No match' }
                if (-not $item -and $alt -ne $full -and (Test-Path -LiteralPath $alt)) { $o.Hint = "The file exists here: $alt. Change 'Associated with a 32-bit app on 64-bit clients' to $(if ($use32) { 'No' } else { 'Yes' })." }
                elseif ($item -and -not $pass -and $dt -eq 4 -and [int]$d.Operator -eq 1) { $o.Hint = 'The rule needs exactly this version. Use "greater than or equal" for apps that update themselves.' }
            }
            3 {
                $o.Type = 'Script'; $o.Rule = 'PowerShell script: must end with exit code 0 AND write text to the output'
                try { $o.Script = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("$($d.ScriptBody)")).TrimStart([char]0xFEFF) } catch { $o.Script = $null }
                $o.Actual = 'Not executed by this tool, see the detection lines from the logs'
            }
        }
        $o
    }
}

# ---------------------------------------------------------------- AgentExecutor (detection and requirement scripts)
function Get-ScriptRun {
    param([string]$LogPath, [string]$AppId, $Since)
    $files = Get-ChildItem -LiteralPath $LogPath -Filter 'AgentExecutor*.log' -ErrorAction SilentlyContinue | Where-Object { -not $Since -or $_.LastWriteTime -ge $Since } | Sort-Object LastWriteTime
    $last = $null
    foreach ($f in $files) {
        $text = Read-SharedText $f.FullName
        $i = $text.LastIndexOf($AppId, [StringComparison]::OrdinalIgnoreCase); if ($i -lt 0) { continue }
        $s = $text.LastIndexOf('AgentExecutor gets invoked', $i, [StringComparison]::Ordinal); if ($s -lt 0) { $s = $i }
        $e = $text.IndexOf('AgentExecutor gets invoked', $i, [StringComparison]::Ordinal); if ($e -lt 0) { $e = $text.Length }
        $part = $text.Substring($s, $e - $s); $run = [pscustomobject]@{ Time = $null; ExitCode = $null; Output = ''; Error = '' }
        foreach ($m in $script:EntryRx.Matches($part)) {
            $msg = $m.Groups['m'].Value; $run.Time = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value
            if ($msg -match '(?i)Powershell exit code is (-?\d+)') { $run.ExitCode = [int64]$Matches[1] }
            elseif ($msg -match '(?is)^error from script\s*=\s*(.+)$') { $run.Error = $Matches[1].Trim() }
            elseif ($msg -match '(?is)output\s*=\s*(.*?),\s*error\s*=\s*(.*)$') { $run.Output = $Matches[1].Trim(); if (-not $run.Error) { $run.Error = $Matches[2].Trim() } }
        }
        $last = $run
    }
    return $last
}

# ---------------------------------------------------------------- installer logs
function Get-MsiFinding {
    param([string]$Text)
    $lines = $Text -split "`r?`n"; $out = [pscustomobject]@{ Kind = 'MSI log'; Code = $null; ExitCode = $null; Lines = New-Object System.Collections.Generic.List[string] }
    if ($Text -match 'MainEngineThread is returning (\d+)') { $out.ExitCode = [int]$Matches[1] }
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '(?i)(return value|R.ckgabewert|valeur renvoy.e) 3\b') { $at = $i; break } }
    if ($at -ge 0) {
        for ($i = [math]::Max(0, $at - 40); $i -le $at; $i++) {
            $l = $lines[$i].Trim()
            if ($l -match '(?i)\bError (\d{4,5})\b|actual error code (-?\d+)|Return value 3|R.ckgabewert 3|Note: 1: (1[3-9]\d\d|2\d\d\d) |exception|access is denied|cannot|could not|failed') {
                if ($l -match '(?i)(?<!actual )\bError (\d{4,5})\b' -and -not $out.Code) { $out.Code = [int]$Matches[1] }
                $out.Lines.Add($l)
            }
        }
        while ($out.Lines.Count -gt 12) { $out.Lines.RemoveAt(0) }
    }
    foreach ($l in $lines) { if ($l -match '(?i)Product: .* -- (Error \d+|.*fail|.*not)' -and $out.Lines.Count -lt 15) { $x = $l.Trim(); if (-not $out.Lines.Contains($x)) { $out.Lines.Add($x) }; if (-not $out.Code -and $l -match '-- Error (\d{4,5})') { $out.Code = [int]$Matches[1] } } }
    return $out
}

function Get-CmLogFinding {
    param([string]$Text)
    $out = [pscustomobject]@{ Kind = 'Deployment log'; Code = $null; ExitCode = $null; Lines = New-Object System.Collections.Generic.List[string] }
    foreach ($m in $script:EntryRx.Matches($Text)) {
        $msg = $m.Groups['m'].Value
        if ($msg -match '(?i)exit ?code:? \[?(-?\d+)\]?') { $c = [int64]$Matches[1]; $out.ExitCode = $c; if ($c -notin 0, 3010, 1641) { $out.Code = $c; $out.Lines.Add((($msg -split "`n")[0]).Trim()) } }
        elseif ($m.Groups['y'].Value -eq '3') { $out.Lines.Add((($msg -split "`n") | Select-Object -First 3 | ForEach-Object { $_.Trim() }) -join ' ') }
    }
    while ($out.Lines.Count -gt 12) { $out.Lines.RemoveAt(0) }
    return $out
}

function Get-PackageLog {
    # Installer logs (MSI, PSADT, own logs) that belong to this app: same time window, app ID, setup file or name.
    param($State, [string]$LogPath, [string[]]$ExtraPath, $From, $To)
    $tokens = Get-NameToken $State.Name; $setup = [IO.Path]::GetFileName("$($State.Policy.SetUpFilePath)")
    $generic = $setup -match '(?i)^(setup|install|deploy-application|invoke-appdeploytoolkit)\.\w+$'
    $files = foreach ($dir in (@($LogPath) + @($ExtraPath))) {
        if ($dir -and (Test-Path -LiteralPath $dir)) {
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.log', '.txt' -and ($script:ImeLogNames -notcontains ($_.BaseName -replace '-\d{8}-\d{6}$', '')) }
        }
    }
    foreach ($f in ($files | Sort-Object LastWriteTime -Descending)) {
        $inTime = $From -and $f.LastWriteTime -ge $From.AddMinutes(-2) -and (-not $To -or $f.LastWriteTime -le $To.AddMinutes(10))
        $score = Get-TokenScore $tokens $f.BaseName
        if (-not $inTime -and ($From -or $score -lt 0.6)) { continue }
        $text = Read-SharedText $f.FullName 8MB
        $linked = $score -ge 0.6 -or $text.IndexOf($State.Id, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or ($setup -and -not $generic -and $text.IndexOf($setup, [StringComparison]::OrdinalIgnoreCase) -ge 0)
        if (-not $linked) { continue }
        $find = if ($text.IndexOf('<![LOG[', [StringComparison]::Ordinal) -ge 0) { Get-CmLogFinding $text }
        elseif ($text -match 'MSI \([cs]\)|MainEngineThread|=== (Verbose )?(L|l)ogging started') { Get-MsiFinding $text }
        else {
            $hits = @($text -split "`r?`n" | Where-Object { $_ -match '(?i)\b(error|failed|failure|exception|denied|fatal)\b' -and $_ -notmatch '(?i)\b(0 errors?|no errors?|error(s)?\s*[:=]\s*0)\b' } | Select-Object -Last 8 | ForEach-Object { $_.Trim() })
            $l = New-Object System.Collections.Generic.List[string]; foreach ($h in $hits) { $l.Add($h) }
            [pscustomobject]@{ Kind = 'Installer log'; Code = $null; ExitCode = $null; Lines = $l }
        }
        [pscustomobject]@{ File = $f.FullName; Name = $f.Name; Time = $f.LastWriteTime; InWindow = [bool]$inTime; Kind = $find.Kind; Code = $find.Code; ExitCode = $find.ExitCode; Lines = $find.Lines.ToArray(); Files = @($(if ($inTime) { Get-LogSuspect $text $find.Kind $f.Name })) }
    }
}

# ---------------------------------------------------------------- event logs
$script:EventSources = @(
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Label = 'Device Management (Admin)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Label = 'Device Management (Admin)'; Id = 1901, 1905, 1906, 1920, 1922, 1924 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Operational'; Label = 'Device Management (Operational)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Sync'; Label = 'Device Management (Sync)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment'; Label = 'Device Management (Enrollment)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Autopilot'; Label = 'Device Management (Autopilot)'; Level = 1, 2, 3 }
    # 1035 (product reconfigured) is written for every installed MSI when a script queries Win32_Product. Thousands of lines, no information.
    @{ Log = 'Application'; Label = 'Application'; Provider = 'MsiInstaller'; Skip = 1035 }
    @{ Log = 'Application'; Label = 'Application'; Provider = 'Application Error', 'Application Hang', '.NET Runtime', 'SideBySide' }
    # "The code execution cannot proceed because X.dll was not found". Windows uses the same event for other messages, so only the ones with a file or an NT error count.
    @{ Log = 'System'; Label = 'System'; Provider = 'Application Popup'; Id = 26; Match = '(?i)\.(?:dll|exe|ocx|sys|cpl|ax|drv)\b|0xc0000' }
    @{ Log = 'Microsoft-Windows-AppLocker/EXE and DLL'; Label = 'AppLocker'; Id = 8004; Block = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/MSI and Script'; Label = 'AppLocker'; Id = 8007; Block = $true }
    @{ Log = 'Microsoft-Windows-CodeIntegrity/Operational'; Label = 'App Control (WDAC)'; Id = 3077; Block = $true }
    @{ Log = 'Microsoft-Windows-Windows Defender/Operational'; Label = 'Microsoft Defender'; Id = 1116, 1117, 1121; Block = $true }
    @{ Log = 'Microsoft-Windows-AppXDeploymentServer/Operational'; Label = 'AppX deployment'; Level = 1, 2 }
    @{ Log = 'System'; Label = 'System'; Provider = 'User32'; Id = 1074 }
)

function Get-RelatedEvent {
    # Related = names the app, its product code, setup file or IME cache folder. The rest only happened at the same time.
    param($State, [datetime]$From, [datetime]$To)
    $tokens = Get-NameToken $State.Name; $keys = New-Object System.Collections.Generic.List[string]; $keys.Add($State.Id)
    $setup = [IO.Path]::GetFileName("$($State.Policy.SetUpFilePath)"); if ($setup) { $keys.Add($setup) }
    foreach ($m in [regex]::Matches("$($State.Policy.DetectionRule) $($State.Policy.InstallCommandLine)", '\{[0-9A-Fa-f-]{36}\}')) { $keys.Add($m.Value) }
    $seen = @{}; $missing = New-Object System.Collections.Generic.List[string]; $list = New-Object System.Collections.Generic.List[object]
    foreach ($src in $script:EventSources) {
        $f = @{ LogName = $src.Log; StartTime = $From; EndTime = $To }
        if ($src.Level) { $f.Level = $src.Level }; if ($src.Id) { $f.Id = $src.Id }; if ($src.Provider) { $f.ProviderName = $src.Provider }
        $ev = @()
        try {
            if ($src.Skip) {
                $utc = { param($d) $d.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture) }
                $ev = @(Get-WinEvent -LogName $src.Log -FilterXPath "*[System[Provider[@Name='$($src.Provider)'] and EventID!=$($src.Skip) and TimeCreated[@SystemTime>='$(& $utc $From)' and @SystemTime<='$(& $utc $To)']]]" -MaxEvents 150 -ErrorAction Stop)
            }
            else { $ev = @(Get-WinEvent -FilterHashtable $f -MaxEvents 150 -ErrorAction Stop) }
        }
        catch { if ($_.FullyQualifiedErrorId -notmatch 'NoMatching(Events|Providers)Found') { if (-not $missing.Contains($src.Label)) { $missing.Add($src.Label) } } }
        foreach ($e in $ev) {
            $id = "$($e.LogName)|$($e.RecordId)"; if ($seen[$id]) { continue }; $seen[$id] = $true
            $msg = "$($e.Message)" -replace '\s+', ' '; if ($src.Match -and $msg -notmatch $src.Match) { continue }
            # The single fields do not depend on the language of Windows.
            $data = if ($e.ProviderName -in 'Application Popup', 'Application Error' -or $src.Log -like '*CodeIntegrity*') { @($e.Properties | ForEach-Object { "$($_.Value)" }) } else { @() }
            $rel = $false; foreach ($k in $keys) { if ($msg.IndexOf($k, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $rel = $true; break } }
            if (-not $rel) { $rel = (Get-TokenScore $tokens $msg) -ge 0.5 }
            if (-not $rel -and $src.Block -and $msg -match '(?i)IMECache') { $rel = $true }
            $list.Add([pscustomobject]@{ Time = $e.TimeCreated; Log = $src.Label; Id = $e.Id; Level = "$($e.LevelDisplayName)"; Provider = "$($e.ProviderName)"; Data = $data; Message = $msg; Related = $rel; Block = [bool]$src.Block })
        }
    }
    [pscustomobject]@{ Events = @($list | Sort-Object Time); NotReadable = $missing.ToArray() }
}

# ---------------------------------------------------------------- overview of every log in the IME folder
function Get-LogCoverage {
    param($State, [string]$LogPath, $From, $To)
    foreach ($f in (Get-ChildItem -LiteralPath $LogPath -File -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $base = $f.BaseName -replace '-\d{8}-\d{6}$', ''
        if ($script:ImeLogNames -notcontains $base) { continue }
        if ($From -and $f.LastWriteTime -lt $From) { continue }
        $n = 0; $app = 0; $err = New-Object System.Collections.Generic.List[string]
        foreach ($m in $script:EntryRx.Matches((Read-SharedText $f.FullName 4MB))) {
            $t = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value
            if (-not $t -or ($From -and $t -lt $From) -or ($To -and $t -gt $To)) { continue }
            $n++; $msg = $m.Groups['m'].Value
            if ($msg.IndexOf($State.Id, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $app++ }
            if ($m.Groups['y'].Value -eq '3' -and $err.Count -lt 5) { $line = (($msg -split "`n")[0]).Trim(); $line = $line.Substring(0, [math]::Min(220, $line.Length)); if (-not $err.Contains($line)) { $err.Add($line) } }
        }
        [pscustomobject]@{ File = $f.Name; Entries = $n; ForApp = $app; Errors = $err.ToArray() }
    }
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBMw/JuTWT75fDH
# npuRIckATr3RcNNJSgXOrjUYrqBCPqCCBBAwggQMMIICdKADAgECAggIKauryask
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
# BCD4w94vf/6sfqk73x3qghrmlSISCbiGQhRvU5QPzeJLvDANBgkqhkiG9w0BAQEF
# AASCAYB3RqnAA2uJug0f+RjxLDg2/n9UVYOw++ya459QGVWoEaw92MWACjqR86rH
# Gy9GXDt45oxoG49gFnMSs88dobBHhu8++lCqX7XMzwmRTlT7pcO2LTaGo9MgWJka
# AkbITWIATI4En3caJDlxUJV38I5fnq1Vf8QVdFcnndG0mG8l1hDC8u9zlg7OPE36
# VZ+Sr/QIZ9BQio88Kfz1aPt/1mTAGEnCWqb081R0bV4gJk4jCOGEXrUHjI5ul2a/
# TBR9U8Fa9mp2tPMxSsBv1SrPS6J6i1/KUsQ3ejZU7otpq9vczwttkxZ26LmlEezH
# FRbnoka/f2BDK1SUPAEK8PLWycKlxSA4XzS0Tx0Hlx4hWADdFh4fMJK62ZVebhV9
# H25mUx9jg3+mu+jMrCtTcfqQkGnmof2NlmO3bYxZ+ZwGmShHq5HSleptRaMNe06R
# K+F3flrvh70BRPhBjubXCxyoNpInDNLwiHPv9HvU6vY52SOWHnkxLM48sciYHim7
# kxkinLI=
# SIG # End signature block
