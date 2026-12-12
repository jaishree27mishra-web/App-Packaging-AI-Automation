# Suspect.ps1 - which file made the installation fail?
# Only a name that Windows, .NET or an installer log wrote down counts. If nothing names a file, the tool says so and does not guess.

$script:FileExt = 'dll|exe|ocx|sys|cpl|ax|drv|cab|msi|msp|tlb|tmp|bat|cmd|ps1|vbs'
# With a folder (then blanks are allowed) or the plain file name.
$script:FileNameRx = New-Object regex -ArgumentList ('(?<p>(?:[A-Z]:|%\w+%|\\Device\\HarddiskVolume\d+)\\[^/:*?"<>|\r\n]+?\.(?:' + $script:FileExt + '))(?![\w\-]|\.\w)|(?<![\w\-\\.])(?<f>[\w\-.+~]+?\.(?:' + $script:FileExt + '))(?![\w\-]|\.\w)'), 'IgnoreCase, CultureInvariant, Compiled'
$script:AssemblyRx = New-Object regex -ArgumentList '(?<![\w.\-])(?<n>[\w.\-]+), ?Version=[\d.]+, ?Culture=|(?:file or assembly|Datei oder Assembly)\s+["''\u201E\u201C]?(?:file:///)?(?<n>[^,"''\u201C\u201D\r\n]+?\.(?:dll|exe))\b', 'IgnoreCase, CultureInvariant, Compiled'
$script:LackRx = New-Object regex -ArgumentList 'not (?:be )?found|is missing|(?:cannot|could not|failed to) (?:find|load)|specified module|LoadLibrary|nicht ge(?:funden|laden)', 'IgnoreCase, CultureInvariant, Compiled'
# A crash in these files says where Windows noticed the problem, not which file caused it.
$script:WindowsModule = '(?i)^(?:ntdll|kernelbase|kernel32|user32|win32u|gdi32(?:full)?|ucrtbase|msvcrt|combase|ole32|oleaut32|rpcrt4|sechost|advapi32|shell32|msi|clr|clrjit|coreclr|mscorwks|mscorlib(?:\.ni)?|kernel\.appcore|twinapi\.appcore|msvcp_win|unknown|hungapp\w*)(?:\.dll)?$'
# Programs that start other programs. Their name alone does not prove that the app is meant.
$script:HelperProgram = '(?i)^(?:msiexec|rundll32|regsvr32|powershell|pwsh|cmd|cscript|wscript|deploy-application|invoke-appdeploytoolkit|serviceui|setup\w*|install\w*|_is\w*|[\w\-]+\.tmp|msi\w{1,6})(?:\.exe|\.tmp)?$'
$script:WindowsTool = '(?i)^(?:msiexec|rundll32|regsvr32|powershell|pwsh|cmd|cscript|wscript)\.exe$'

# Who brings a well-known file. Source: "Microsoft Visual C++ Redistributable latest supported downloads" on Microsoft Learn.
$script:VcPage = 'https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist'
$script:FileOwners = @(
    @{ Rx = '^(?:vcruntime140(?:_\w+)?d|msvcp140(?:_\w+)?d|concrt140d|ucrtbased|mfc140u?d|msvc[rp]\d{2,3}d|mfc\d{2,3}u?d)\.dll$'; Name = 'a debug version of the Visual C++ runtime'; Fix = 'The vendor delivered a debug build. Debug runtimes must not be installed on user devices, so ask the vendor for a release build.' }
    @{ Rx = '^(?:vcruntime140|msvcp140|concrt140|vccorlib140|vcomp140|vcamp140|mfc140|mfcm140)\w*\.dll$'; Name = 'Microsoft Visual C++ v14 Redistributable (Visual Studio 2015 and newer)'; Url = $script:VcPage }
    @{ Rx = '^(?:msvc[rp]|vccorlib|vcomp|vcamp|mfcm?|atl)120\w*\.dll$'; Name = 'Microsoft Visual C++ 2013 Redistributable'; Url = $script:VcPage }
    @{ Rx = '^(?:msvc[rp]|vccorlib|vcomp|vcamp|mfcm?|atl)110\w*\.dll$'; Name = 'Microsoft Visual C++ 2012 Redistributable'; Url = $script:VcPage }
    @{ Rx = '^(?:msvc[rp]|vcomp|mfcm?|atl)100\w*\.dll$'; Name = 'Microsoft Visual C++ 2010 Redistributable'; Url = $script:VcPage }
    @{ Rx = '^(?:(?:msvc[rp]|vcomp|mfcm?|atl)90\w*\.dll|microsoft\.vc90\..+)$'; Name = 'Microsoft Visual C++ 2008 Redistributable'; Url = $script:VcPage }
    @{ Rx = '^(?:(?:msvc[rp]|vcomp|mfcm?|atl)80\w*\.dll|microsoft\.vc80\..+)$'; Name = 'Microsoft Visual C++ 2005 Redistributable'; Url = $script:VcPage }
    @{ Rx = '^(?:mscoree|mscorlib)\.dll$'; Name = '.NET Framework' }
    @{ Rx = '^(?:hostfxr|hostpolicy|coreclr|system\.runtime)\.dll$'; Name = '.NET runtime (check which version and if the Desktop Runtime is needed)' }
    @{ Rx = '^(?:d3dx(?:9|10|11)_\w+|xinput1_[1-3]|xaudio2_[0-7]|d3dcompiler_(?:3\d|4[0-3]))\.dll$'; Name = 'DirectX End-User Runtime (June 2010)' }
    @{ Rx = '^(?:jvm|java)\.dll$'; Name = 'a Java runtime' }
    @{ Rx = '^api-ms-win-.+\.dll$'; Name = 'Windows itself. The program was probably made for another Windows version' }
)

# Exit codes with a clear cause that has nothing to do with a file.
$script:NoFileCodes = 112, 1223, 1500, 1601, 1602, 1618, 1625, 1633, 1638, 1641, 3010, 60012
$script:NoFileMsi = 1500, 1638, 1706, 1714, 1730, 1731, 1925
# Exit codes that say "a file is the reason" without the name.
$script:FileExit = @{
    '0xC0000135' = 'a DLL that the program needs was not found'; '0xC0000139' = 'a DLL has the wrong version, a function is missing in it'; '0xC0000138' = 'a DLL has the wrong version, a function is missing in it'
    '0xC000007B' = 'a DLL is damaged or 32-bit and 64-bit files are mixed'; '0xC000012F' = 'a program or DLL is damaged'; '0xC0000142' = 'a DLL could not start'
}
$script:CertaintyRank = @{ high = 3; medium = 2; low = 1 }

function Get-NamedFile {
    # All file names in a text, in their order.
    param([string]$Text)
    foreach ($m in $script:FileNameRx.Matches($Text)) { if ($m.Groups['p'].Success) { $m.Groups['p'].Value } else { $m.Groups['f'].Value } }
}

function Resolve-LoggedPath {
    # Paths in events use \Device\HarddiskVolume3 or %OSDRIVE%. Returns a normal path, or nothing when there is only a name.
    param([string]$Path)
    $d = $env:SystemDrive
    $p = $Path -replace '(?i)^\\Device\\HarddiskVolume\d+', $d -replace '(?i)^%OSDRIVE%', $d -replace '(?i)^%SYSTEM32%', "$env:windir\System32" -replace '(?i)^%WINDIR%', $env:windir -replace '(?i)^%PROGRAMFILES%', $env:ProgramFiles
    if ($p -match '^[A-Za-z]:\\') { return $p }
}

function New-Suspect {
    param([string]$File, [string]$Kind, [string]$Certainty, [string]$Source, [string]$Quote, $Time, [string]$Program, [string]$ProgramPath, [string]$Detail, [string]$Code)
    $path = Resolve-LoggedPath $File; $quoteText = ($Quote -replace '\s+', ' ').Trim()
    [pscustomobject]@{ Name = ($File -split '\\')[-1]; Path = "$path"; Kind = $Kind; Certainty = $Certainty; Source = $Source; Quote = $quoteText.Substring(0, [math]::Min(320, $quoteText.Length)); Time = $Time
        Program = $Program; ProgramPath = "$(Resolve-LoggedPath $ProgramPath)"; Detail = $Detail; Code = $Code }
}

function Test-OwnProgram {
    # Does a program belong to this app? Own, Helper (a usual setup or script program) or nothing.
    param([string]$Name, [string]$Path, $Analysis)
    if (-not $Name) { return '' }
    $pol = $Analysis.State.Policy; $names = @(Get-NamedFile "$($pol.SetUpFilePath) $($pol.InstallCommandLine) $($pol.UninstallCommandLine)" | ForEach-Object { ($_ -split '\\')[-1] })
    if ($Name -notmatch $script:WindowsTool) {
        if ($Name -in $names -or $Path -match '(?i)\\IMECache\\') { return 'Own' }
        foreach ($f in $(if ($Analysis.Changes) { $Analysis.Changes.Items })) {
            if ($f.Group -ne 'File' -or $f.Noise -or $f.Kind -ne 'Program') { continue }
            if ($(if ($Path) { $f.Path -eq $Path } else { $f.Path.EndsWith("\$Name", [StringComparison]::OrdinalIgnoreCase) })) { return 'Own' }
        }
        if ((Get-TokenScore (Get-NameToken $Analysis.State.Name) "$Path $Name") -ge 0.5) { return 'Own' }
    }
    if ($Name -match $script:HelperProgram) { return 'Helper' }
    return ''
}

function Get-EventSuspect {
    # Files named by one event of Windows or .NET. Also returns hints when a message has no file name.
    param($Entry, $Analysis)
    $e = $Entry; $msg = "$($e.Message)"; $d = @($e.Data); $src = "Event Viewer, $($e.Log), $($e.Provider) $($e.Id), $($e.Time.ToString('HH:mm:ss'))"
    $sure = { param($own) switch ($own) { 'Own' { 'high' } 'Helper' { 'medium' } default { 'low' } } }
    if ($e.Block) {
        if (-not $e.Related) { return }
        $files = @(Get-NamedFile $msg)
        # App Control names the program first and then the blocked file. In the data of the event the file is at 1 and the program at 3.
        $file = if ($e.Log -like 'App Control*' -and $d.Count -ge 4 -and "$($d[1])" -match '\\') { "$($d[1])" } elseif ($e.Log -like 'App Control*') { $files | Select-Object -Last 1 } else { $files | Select-Object -First 1 }
        $host1 = if ($e.Log -like 'App Control*') { if ($d.Count -ge 4) { "$($d[3])" } elseif ($files.Count -gt 1) { $files[0] } }
        if ($file) { New-Suspect $file 'Blocked' 'high' $src $msg $e.Time (("$host1" -split '\\')[-1]) $host1 $e.Log }
        return
    }
    switch ($e.Provider) {
        'Application Popup' {
            $title = if ($d.Count -ge 2) { "$($d[0])" } else { $msg }; $text = if ($d.Count -ge 2) { "$($d[1])" } else { $msg }
            $prog = if ($title -match '(?i)(?:^|: )\s*([^\\/:*?"<>|]+?\.(?:exe|tmp|com|scr))\b') { $Matches[1].Trim() } else { '' }
            $own = Test-OwnProgram $prog '' $Analysis
            $file = Get-NamedFile $text | Where-Object { ($_ -split '\\')[-1] -ne $prog } | Select-Object -Last 1
            $kind = if ($text -match '(?i)0xc000007b|0xc000012f|not designed to run|bad image') { 'Broken' } elseif ($text -match '(?i)entry point|ordinal|einsprungpunkt|ordinalzahl') { 'Version' } elseif ($text -match '(?i)was not found|bad or missing|nicht gefunden|introuvable') { 'Missing' } elseif ($text -match '(?i)initiali[sz]ation of the dynamic link library') { 'Init' } else { 'Named' }
            # "Bad image" also names the program itself, then this is the damaged file.
            if (-not $file -and $kind -eq 'Broken') { $file = Get-NamedFile $text | Select-Object -Last 1 }
            if ($file) { New-Suspect $file $kind (& $sure $own) $src "$title : $text" $e.Time $prog }
            elseif ($own -and $text -match '(?i)\b0xc0000\w{3}\b') { $c = $Matches[0]; $h = $script:FileExit['0x' + $c.Substring(2).ToUpperInvariant()]; if ($h) { [pscustomobject]@{ Hint = "$prog could not start ($c): $h. The message has no file name." } } }
        }
        'Application Error' {
            if ($d.Count -lt 7) { return }
            $prog = "$($d[0])"; $path = if ($d.Count -gt 10) { "$($d[10])" }; $mod = "$($d[3])"; $modPath = if ($d.Count -gt 11) { "$($d[11])" }
            $own = Test-OwnProgram $prog $path $Analysis; if (-not $own) { return }
            $code = '0x' + ("$($d[6])" -replace '^0x', '').ToUpperInvariant(); $inWindows = $mod -match $script:WindowsModule -or ($modPath -match '(?i)^[A-Z]:\\Windows\\(?!Installer\\|Temp\\|IMECache\\)' -and $mod -ne $prog)
            if ($mod -eq 'unknown') { [pscustomobject]@{ Hint = "$prog crashed ($code). Windows does not know in which file." } }
            elseif ($inWindows) { [pscustomobject]@{ Hint = "$prog crashed ($code). Windows noticed it in $mod, a part of Windows. This does not say which file is the cause." } }
            else { New-Suspect $(if ($modPath -match '\\') { $modPath } else { $mod }) 'Crash' $(if ($own -eq 'Own') { 'medium' } else { 'low' }) $src "$prog crashed with code $code in $mod, version $($d[4])" $e.Time $prog $path '' $code }
        }
        '.NET Runtime' {
            $prog = if ($msg -match '(?i)\b([^\s\\/:*?"<>|]+\.exe)\b') { $Matches[1] } else { '' }
            $own = Test-OwnProgram $prog '' $Analysis; if (-not $own) { return }
            $x = Get-LoadError $msg; if ($x) { New-Suspect $x.File $x.Kind $(if ($own -eq 'Own' -and $x.Sure) { 'high' } elseif ($own -eq 'Own') { 'medium' } else { 'low' }) $src $x.Quote $e.Time $prog }
            elseif ($msg -match 'DllNotFoundException') { [pscustomobject]@{ Hint = "$prog stopped because a DLL was not found. The message has no file name." } }
        }
        'MsiInstaller' {
            # Windows Installer writes its error messages here too, also without a verbose log.
            foreach ($x in @(Get-LogSuspect $msg 'MSI log' '')) { if ($x -and $x.Code -like 'MSI*') { $x.Source = $src; $x.Time = $e.Time; if (-not $e.Related) { $x.Certainty = 'medium' }; $x } }
        }
        'SideBySide' {
            $path = Get-NamedFile $msg | Where-Object { $_ -match '\\' } | Select-Object -First 1; $prog = ("$path" -split '\\')[-1]
            $own = Test-OwnProgram $prog $path $Analysis; if (-not $own) { return }
            if ($msg -match '(?i)([\w.\-]+),(?:\w+="[^"]*",?)*processorArchitecture="(\w+)"') { New-Suspect $Matches[1] 'Component' $(if ($own -eq 'Own') { 'high' } else { 'medium' }) $src $msg $e.Time $prog $path $Matches[2] }
        }
    }
}

function Get-LoadError {
    # .NET messages about a missing or wrong file. Independent of the language: the assembly name always looks the same.
    param([string]$Text)
    # Quick check first, an MSI log can have 100,000 lines.
    $has = { param($w) $Text.IndexOf($w, [StringComparison]::OrdinalIgnoreCase) -ge 0 }
    if (-not ((& $has 'assembly') -or (& $has 'Version=') -or (& $has 'load'))) { return }
    $q = { param($i) $s = [math]::Max(0, $i - 60); $Text.Substring($s, [math]::Min(300, $Text.Length - $s)) }
    if ($Text -match '(?i)(?:Unable to load (?:DLL|shared library)|Die DLL)\s*["''\u201E\u201C]([^"''\u201C\u201D]+)["''\u201C\u201D]') { $f = $Matches[1]; $at = $Text.IndexOf($Matches[0]); if ($f -notmatch '\.\w{2,3}$') { $f += '.dll' }; return [pscustomobject]@{ File = $f; Kind = 'Load'; Sure = $false; Quote = (& $q $at) } }
    $n = 0
    foreach ($m in $script:AssemblyRx.Matches($Text)) {
        $n++; if ($n -gt 300) { return }; $file = $m.Groups['n'].Value.Trim()
        # ".resources" files are only translations, .NET looks for them all the time.
        if ($file -match '(?i)\.(?:resources|XmlSerializers)$') { continue }
        $s = [math]::Max(0, $m.Index - 250); $near = $Text.Substring($s, [math]::Min(600, $Text.Length - $s))
        $kind = if ($near -match '(?i)0x800711C7') { 'Blocked' } elseif ($near -match '(?i)FileNotFoundException|0x80070002|0x8007007E|cannot find the file') { 'Load' } elseif ($near -match '(?i)BadImageFormatException|0x8007000B') { 'Broken' } elseif ($near -match '(?i)FileLoadException|0x80131040') { 'Version' } else { continue }
        return [pscustomobject]@{ File = ($file -replace '/', '\' -replace '(?i)\.(?:dll|exe)$', '') + '.dll'; Kind = $kind; Sure = ($kind -in 'Blocked', 'Broken', 'Version'); Quote = (& $q $m.Index) }
    }
}

function Get-LogSuspect {
    # Files named by the error lines of an installer log. The numbers of the MSI messages are the same in every language.
    param([string]$Text, [string]$Kind, [string]$LogName)
    $src = "Installer log $LogName"; $seen = @{}
    # First the error words, then the line around them. Reading line by line takes much longer in a big MSI log.
    $lineAt = { param($i) $a = $Text.LastIndexOf("`n", [math]::Max(0, $i - 1)) + 1; $b = $Text.IndexOf("`n", $i); if ($b -lt 0) { $b = $Text.Length }; [pscustomobject]@{ Start = $a; Text = $Text.Substring($a, $b - $a) } }
    if ($Kind -eq 'MSI log') {
        foreach ($m in [regex]::Matches($Text, '(?<=\b(?:Error|Info|Fehler|Erreur|Errore|Warning) )(1303|1304|1305|1306|1309|1310|1311|1321|1334|1335|1603|1718|1721|1722|1723|1904|1905|1935|1937)\b\s*[.:]')) {
            $n = [int]$m.Groups[1].Value; if ($seen["$n"]) { continue }; $l = & $lineAt $m.Index; $line = $l.Text.Trim()
            $files = @(Get-NamedFile $Text.Substring($m.Index, $l.Start + $l.Text.Length - $m.Index)); $file = $files | Select-Object -First 1; $kindName = ''; $detail = ''; $code = "MSI$n"
            switch ($n) {
                { $_ -in 1904, 1905 } { $kindName = 'Register'; if ($line -match '(?i)-2147024770|0x8007007E') { $kindName = 'RegisterNeeds' } }
                { $_ -in 1721, 1722 } {
                    $kindName = 'Started'; if ($line -match '(?i)\b(?:action|aktion):?\s+([^\s,]+)') { $detail = $Matches[1] }
                    # A Windows tool is only the messenger. The file behind it is the one to look at.
                    if ("$file" -and ($file -split '\\')[-1] -match $script:WindowsTool) { $other = $files | Where-Object { ($_ -split '\\')[-1] -notmatch $script:WindowsTool } | Select-Object -First 1; if ($other) { $file = $other } }
                }
                1723 { $kindName = 'Action'; if ($line -match '(?i)\b(?:action|aktion):?\s+([^\s,]+)') { $detail = $Matches[1] } }
                { $_ -in 1303, 1304, 1305, 1309, 1310, 1321 } { $kindName = 'Access' }
                { $_ -in 1306, 1603 } { $kindName = 'Locked' }
                { $_ -in 1311, 1334, 1335 } { $kindName = 'Source' }
                1718 { $kindName = 'Blocked'; $detail = 'The software restriction or signature policy' }
                { $_ -in 1935, 1937 } { $kindName = 'Assembly'; if ($line -match "(?i)([\w.\-]+),\s*(?:version|type|processorArchitecture|culture|publicKeyToken)=") { $file = $Matches[1] } }
            }
            # "Error 1603" is the plain result. Only "Info 1603. The file X is being held in use" names a file.
            if (-not $file -or ($n -eq 1603 -and $line -notmatch '(?i)\bInfo 1603\b')) { continue }
            $seen["$n"] = $true; New-Suspect $file $kindName $(if ($n -eq 1603) { 'low' } else { 'high' }) $src $line $null '' '' $detail $code
        }
    }
    $x = Get-LoadError $Text; if ($x) { New-Suspect $x.File $x.Kind 'medium' $src $x.Quote }
    # Own words of other installers and scripts. Only lines that report an error and say that a file is missing.
    $count = 0; $last = -1
    foreach ($m in $script:LackRx.Matches($Text)) {
        if ($m.Index -lt $last) { continue }; $l = & $lineAt $m.Index; $line = $l.Text; $last = $l.Start + $line.Length
        if ($line.Length -gt 1500 -or $line -match '(?i)Property\([SC]\)|Note: 1: |Executing op:') { continue }
        if ($line -notmatch '(?i)\b(?:error|fail\w*|exception|fatal|cannot|could not|unable|fehler\w*)\b|type="3"' -or $line -match '(?i)\bskip|ignor|nothing to (?:do|remove|delete)|not required') { continue }
        $file = Get-NamedFile ($line -replace '\]LOG\]!>.*$', '') | Where-Object { $_ -notmatch '(?i)\.tmp$' } | Select-Object -Last 1
        if ($file -and -not $seen[$file]) { $seen[$file] = $true; New-Suspect $file 'Missing' 'medium' $src ($line -replace '^.*?<!\[LOG\[', '' -replace '\]LOG\]!>.*$', ''); $count++; if ($count -ge 5) { break } }
    }
}

function Get-FileDetail {
    # Version and 32/64 bit of one file on this device, or nothing when it is not there.
    param([string]$Path)
    try { if (-not $Path -or -not [IO.File]::Exists($Path)) { return } } catch { return }
    $o = [pscustomobject]@{ Path = $Path; Version = ''; Bits = '' }
    try {
        Import-ChangeSource; $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'; $f = New-Object IntuneAppWatch.FileFact; $f.Path = $Path; $f.State = 'New'; $l.Add($f)
        [IntuneAppWatch.Files]::Describe($l, 5); $o.Version = $f.Version; $o.Bits = $f.Bits
    } catch { try { $o.Version = "$([Diagnostics.FileVersionInfo]::GetVersionInfo($Path).FileVersion)".Trim() } catch { $o.Version = '' } }
    return $o
}

function Get-BitText { param([string]$Bits) switch ($Bits) { 'x64' { '64-bit' } 'x86' { '32-bit' } 'ARM64' { 'ARM64' } default { '' } } }
function Get-CopyText { param($File) $t = @($(if ($File.Version) { "version $($File.Version)" }), (Get-BitText $File.Bits) | Where-Object { $_ }) -join ', '; "$($File.Path)$(if ($t) { " ($t)" })" }

function Test-SuspectFile {
    # Compares the suspected file with the list of changes and with this device. Fills Checks and Fix.
    param($Suspect, $Analysis)
    $s = $Suspect; $checks = New-Object System.Collections.Generic.List[string]; $fix = New-Object System.Collections.Generic.List[string]; $name = $s.Name
    $owner = $script:FileOwners | Where-Object { $name -match "(?i)$($_.Rx)" } | Select-Object -First 1
    $rec = $Analysis.Changes; $hits = @(); $isFile = $s.Kind -notin 'Component', 'Assembly'
    if ($rec -and $isFile) { $hits = @($rec.Items | Where-Object { $_.Group -eq 'File' -and $_.Path.EndsWith("\$name", [StringComparison]::OrdinalIgnoreCase) }) }

    # --- what the file tracking knows
    if ($isFile) {
        if (-not $Analysis.Live) { $checks.Add('File tracking: not possible, these logs are from another device.') }
        elseif (-not $rec) {
            $soon = $script:ChangePath -and $Analysis.Verdict.To -and ((Get-Date) - $Analysis.Verdict.To).TotalMinutes -lt 4
            $checks.Add($(if ($soon) { 'File tracking: the list of this installation is ready about one minute after the end. This part is then updated.' } else { 'File tracking: there is no list of changes for this installation. Press L to search for it, or keep the live window open during the next test.' }))
        }
        elseif (-not $hits.Count) { $checks.Add("File tracking: this installation did not write $name.$(if (-not $rec.Live) { ' The tool was not recording at that time, so files that were removed again are not known.' })") }
        foreach ($h in ($hits | Select-Object -First 3)) {
            $copy = Get-CopyText $h
            $checks.Add($(switch ($h.State) {
                        'New' { "File tracking: installed by this app: $copy" }
                        'Changed' { "File tracking: this installation replaced the file: $copy" }
                        'Temporary' { "File tracking: the installation wrote the file and removed it again: $($h.Path)" }
                        default { "File tracking: this installation removed the file: $($h.Path)" }
                    }))
        }
    }

    # --- what is on the device now
    $copies = @(); $needBits = ''
    if ($Analysis.Live -and $isFile) {
        $progPath = $s.ProgramPath
        if (-not $progPath -and $s.Program -and $rec) { $progPath = $rec.Items | Where-Object { $_.Group -eq 'File' -and $_.State -in 'New', 'Changed' -and $_.Path.EndsWith("\$($s.Program)", [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1 -ExpandProperty Path }
        $prog = Get-FileDetail $progPath; if ($prog) { $needBits = $prog.Bits }
        $try = @($s.Path) + @($hits | ForEach-Object { $_.Path }) + $(if ($progPath) { Join-Path (Split-Path $progPath) $name }) + "$env:windir\System32\$name", "$env:windir\SysWOW64\$name"
        $copies = @($try | Where-Object { $_ } | Sort-Object -Unique | ForEach-Object { Get-FileDetail $_ })
        if ($copies.Count) { foreach ($c in ($copies | Select-Object -First 4)) { $checks.Add("On the device now: $(Get-CopyText $c)") } }
        else { $checks.Add("On the device now: $name is missing$(if ($s.Path) { " ($($s.Path))" } else { ' in the folder of the program and in the Windows folders' }).") }
        if ($needBits -and $s.Kind -ne 'Crash') { $checks.Add("$(($progPath -split '\\')[-1]) is a $(Get-BitText $needBits) program, so it needs the $(Get-BitText $needBits) version of the file.") }
    }
    elseif ($Analysis.Live -and $s.Kind -eq 'Component') {
        $arch = if ($s.Detail) { $s.Detail } else { '*' }; $there = @(Get-ChildItem -Path "$env:windir\WinSxS\$($arch)_$($name.ToLowerInvariant())_*" -Directory -ErrorAction SilentlyContinue)
        $checks.Add($(if ($there.Count) { "On the device now: another version of this component is there ($($there.Count) in WinSxS), but not the requested one." } else { "On the device now: no version of this component for $arch is in WinSxS." }))
    }

    # --- what it means
    $lack = $s.Kind -in 'Missing', 'Load', 'Component'
    $fits = @($copies | Where-Object { -not $needBits -or -not $_.Bits -or $_.Bits -eq $needBits })
    if ($lack -and $isFile) {
        if ($copies.Count -and -not $fits.Count) { $checks.Add("Result: only the $(Get-BitText $copies[0].Bits) version is there, the $(Get-BitText $needBits) version is missing.") }
        elseif ($copies.Count) { $checks.Add('Result: the file is there now. It came later, it needs another DLL that is missing, or the program looked in another folder.') }
        elseif (@($hits | Where-Object { $_.State -in 'Temporary', 'Removed' }).Count) { $checks.Add('Result: the installation had the file and removed it again. After a failed installation this is normal (rollback), so the missing file can be a result and not the cause.') }
    }
    $need = if ($needBits) { " Install the $(Get-BitText $needBits) version." } else { ' Programs need the version with the same bits (32-bit or 64-bit).' }
    if ($owner -and ($lack -or $s.Kind -in 'Version', 'Broken', 'Init', 'Assembly', 'Named')) {
        if ($owner.Fix) { $fix.Add("$name belongs to $($owner.Name). $($owner.Fix)") }
        elseif ($owner.Name -like 'Windows itself*') { $fix.Add("$name belongs to $($owner.Name). Ask the vendor which Windows versions are supported.") }
        else { $fix.Add("$name belongs to: $($owner.Name). Add it as a dependency app in Intune or install it first in your package.$need$(if ($owner.Url) { " Download: $($owner.Url)" })") }
    }
    else {
        switch ($s.Kind) {
            { $_ -in 'Missing', 'Load', 'Component', 'Named' } { $fix.Add("Find out which component brings $name (vendor documentation, or a device where the app works), and install it before the app.") }
            'Version' { $fix.Add("Compare the version of $name with a device where the app works. Windows can name the file that needs the function or the file that should contain it.") }
            'Broken' { $fix.Add("Check if $name has the right bits (32-bit or 64-bit) and is not damaged. Build the package again from a fresh download.") }
            'Init' { $fix.Add("$name was found but could not start. This often happens when a program needs a user desktop but runs as SYSTEM.") }
            'Register' { $fix.Add("Run regsvr32 `"$(if ($s.Path) { $s.Path } else { $name })`" by hand on the VM. The message shows why the registration fails.") }
            'RegisterNeeds' { $fix.Add("$name itself is there, but a DLL that it needs was not found. Often this is a Visual C++ or .NET runtime. Run regsvr32 `"$(if ($s.Path) { $s.Path } else { $name })`" by hand to test it.") }
            'Started' { $fix.Add("Run $name by hand as SYSTEM on the VM, with the parameters from the log line, and check its own log and exit code.") }
            'Action' { $fix.Add("The DLL is a part of the MSI$(if ($s.Detail) { " (custom action $($s.Detail))" }). Often a runtime is missing, or a security product blocks it. Otherwise ask the vendor.") }
            'Access' { $fix.Add("Check the rights on the folder of $name, and if a security product or a running program blocks the file.") }
            'Locked' { $fix.Add("Close the program that uses $name before the installation, for example in the install script.") }
            'Source' { $fix.Add("$name is missing or damaged in the package. Check the source folder and build the .intunewin file again.") }
            'Assembly' { $fix.Add("The component $name could not be installed. Restart the VM, install all Windows updates and try again.") }
            'Crash' { $fix.Add("A crash shows where the program stopped, not always why. Test another version of $name, or send this event to the vendor.") }
            'Blocked' { $fix.Add("Ask the security team for an allow rule for $name, or test on a device without this policy.") }
        }
    }
    $s | Add-Member -NotePropertyName Checks -NotePropertyValue $checks.ToArray() -Force
    $s | Add-Member -NotePropertyName Fix -NotePropertyValue $fix.ToArray() -Force
    return $s
}

function Get-SuspectLine {
    # One clear sentence about the file.
    param($Suspect)
    $s = $Suspect; $by = if ($s.Program) { " when $($s.Program) started" } else { '' }
    $what = switch ($s.Kind) {
        'Missing' { "was not found$by" }
        'Load' { "or a file that it needs could not be loaded$(if ($s.Program) { " by $($s.Program)" })" }
        'Component' { "(Windows component) was not found$by" }
        'Version' { "has the wrong version or belongs to files that do not fit together$(if ($s.Program) { " ($($s.Program))" })" }
        'Broken' { 'is damaged or has the wrong bits (32-bit and 64-bit mixed)' }
        'Init' { "could not start$(if ($s.Program) { " in $($s.Program)" })" }
        'Named' { "is named in an error message of Windows$(if ($s.Program) { " about $($s.Program)" })" }
        'Blocked' { "was blocked by $(if ($s.Detail) { $s.Detail } else { 'a policy' })" }
        'Crash' { $(if ($s.Name -eq $s.Program) { 'crashed' } else { "is the file in which $($s.Program) crashed" }) + $(if ($s.Code) { " (code $($s.Code))" }) }
        'Register' { 'could not be registered' }
        'RegisterNeeds' { 'could not be registered, because a DLL that it needs was not found' }
        'Started' { "was started by the MSI and failed$(if ($s.Detail) { " (custom action $($s.Detail))" })" }
        'Action' { "is a DLL inside the MSI and could not be run$(if ($s.Detail) { " (custom action $($s.Detail))" })" }
        'Access' { 'could not be read or written' }
        'Locked' { 'is in use by another program' }
        'Source' { 'is missing or damaged in the package' }
        'Assembly' { 'could not be installed as a Windows component' }
    }
    return "$($s.Name) $what."
}

function Get-CertaintyText {
    param([string]$Certainty)
    switch ($Certainty) { 'high' { 'high (Windows or the installer names this file for this app)' } 'medium' { 'medium (the file is named, but the link to the failure is not proven)' } default { 'low (named at the same time, perhaps by another program)' } }
}

function Get-Suspect {
    # The suspected file of a failed installation. Named = false: nothing names a file. Nothing at all: the question does not fit this error.
    param($Analysis)
    $v = $Analysis.Verdict; if ($v.Status -ne 'FAILED' -or $v.Stage -notin 'Installer', 'Detection') { return }
    $all = New-Object System.Collections.Generic.List[object]; $hints = New-Object System.Collections.Generic.List[string]
    foreach ($e in $Analysis.Events) {
        if ($v.From -and $e.Time -lt $v.From.AddSeconds(-5)) { continue }
        foreach ($x in @(Get-EventSuspect $e $Analysis)) { if (-not $x) { continue }; if ($x.PSObject.Properties['Hint']) { if (-not $hints.Contains($x.Hint)) { $hints.Add($x.Hint) } } else { $all.Add($x) } }
    }
    foreach ($p in ($Analysis.PackageLogs | Where-Object { $_.InWindow })) { foreach ($x in @($p.Files)) { if ($x) { $all.Add($x) } } }
    $hex = if ($v.Code) { $v.Code.Hex } else { '' }
    if ($script:FileExit[$hex]) {
        $hints.Insert(0, "The exit code $hex means: $($script:FileExit[$hex]). The code has no file name.")
        # The exit code confirms the message, so the program is the installer of this app.
        foreach ($x in $all) { if ($x.Kind -in 'Missing', 'Version', 'Broken', 'Init' -and $x.Source -like '*Application Popup*') { $x.Certainty = 'high' } }
    }
    $order = 'Blocked', 'Missing', 'Component', 'Broken', 'Version', 'Init', 'RegisterNeeds', 'Register', 'Action', 'Started', 'Source', 'Load', 'Assembly', 'Access', 'Locked', 'Named', 'Crash'
    # After a successful installer only a file of this app is interesting, everything else is a coincidence.
    $good = @($all | Where-Object { $v.Stage -eq 'Installer' -or $_.Certainty -ne 'low' } | Sort-Object @{ e = { -$script:CertaintyRank[$_.Certainty] } }, @{ e = { [array]::IndexOf($order, $_.Kind) } }, @{ e = { if ($_.Time) { $_.Time } else { [datetime]::MaxValue } } })
    if ($good.Count) {
        $s = Test-SuspectFile $good[0] $Analysis
        if ($v.Headline -match 'did not finish' -and $s.Source -like '*Application Popup*') { $hints.Add('The installer did not end in time. A message like this can wait for a click, and nobody sees it when the app installs as SYSTEM.') }
        $others = @($good | Select-Object -Skip 1 | Where-Object { $_.Name -ne $s.Name } | Group-Object Name | Select-Object -First 4 | ForEach-Object { "$(Get-SuspectLine $_.Group[0]) Certainty: $($_.Group[0].Certainty). Source: $($_.Group[0].Source)" })
        foreach ($p in @{ Named = $true; Line = (Get-SuspectLine $s); Others = $others; Hints = $hints.ToArray() }.GetEnumerator()) { $s | Add-Member -NotePropertyName $p.Key -NotePropertyValue $p.Value -Force }
        return $s
    }
    if ($v.Stage -ne 'Installer') { return }
    $win = if ($v.Code) { $v.Code.Win32 } else { $null }
    if ($null -ne $win -and $win -in $script:NoFileCodes -or ($Analysis.PackageLogs | Where-Object { $_.InWindow -and $_.Kind -eq 'MSI log' -and $_.Code -in $script:NoFileMsi })) { return }
    $setup = [IO.Path]::GetFileName("$($Analysis.State.Policy.SetUpFilePath)"); $proc = if ($setup -match '(?i)\.exe$') { $setup } elseif ($setup -match '(?i)\.msi$') { 'msiexec.exe' } elseif (-not $setup) { 'the setup program' } else { "the program that $setup starts" }
    $steps = @(
        'Start Process Monitor as administrator on the VM before the next test: https://learn.microsoft.com/sysinternals/downloads/procmon'
        "Start the installation again. Then set the filter: Process Name is $proc, Result is not SUCCESS. Open Tools > Process Tree to see the programs that it started."
        'Look at the last lines before "Process Exit". Interesting are NAME NOT FOUND for a DLL that is found nowhere afterwards, and ACCESS DENIED. Many other NAME NOT FOUND lines are normal, because Windows looks in several folders.'
    )
    return [pscustomobject]@{ Named = $false; Name = ''; Kind = ''; Certainty = ''; Line = 'No log, event or file list names a file. The tool does not guess.'; Source = ''; Quote = ''; Checks = @(); Fix = $steps; Others = @(); Hints = $hints.ToArray(); Program = ''; Path = ''; Detail = ''; Code = '' }
}

function Write-Suspect {
    param($Suspect)
    $s = $Suspect; if (-not $s) { return }
    Write-Host ''; Write-Host '  SUSPECTED FILE' -ForegroundColor Cyan
    Write-Wrapped $s.Line '  ' '' $(if (-not $s.Named) { 'Yellow' } elseif ($s.Certainty -eq 'high') { 'Red' } else { 'White' })
    if ($s.Named) { Write-Wrapped "Certainty: $(Get-CertaintyText $s.Certainty)" '  ' '- '; Write-Wrapped "Named by: $($s.Source)" '  ' '- '; Write-Wrapped "`"$($s.Quote)`"" '    ' '' 'DarkGray' }
    foreach ($x in $s.Checks) { Write-Wrapped $x '  ' '- ' }
    foreach ($x in $s.Hints) { Write-Wrapped $x '  ' '- ' }
    foreach ($x in $s.Others) { Write-Wrapped "Also named: $x" '  ' '- ' 'DarkGray' }
    if ($s.Fix.Count) { Write-Host "  Next step$(if ($s.Fix.Count -gt 1) { 's' }):" -ForegroundColor White; $i = 1; foreach ($x in $s.Fix) { Write-Wrapped $x '  ' "$i. "; $i++ } }
}

function Add-SuspectSection {
    param([System.Text.StringBuilder]$Html, $Suspect)
    $s = $Suspect; if (-not $s) { return }
    $a = { param($x) [void]$Html.AppendLine($x) }; $link = { param($t) [regex]::Replace((Protect-Html $t), 'https://[^\s<]+', '<a href="$0" rel="noreferrer noopener" target="_blank">$0</a>') }
    & $a "<section id=`"suspect`"><h2>Suspected file</h2><p class=`"$(if ($s.Named -and $s.Certainty -eq 'high') { 't-Bad' } else { 't-Warn' })`"><b>$(Protect-Html $s.Line)</b></p>"
    if ($s.Named) { & $a "<p><b>Certainty:</b> $(Protect-Html (Get-CertaintyText $s.Certainty))<br><b>Named by:</b> $(Protect-Html $s.Source)</p><pre>$(Protect-Html $s.Quote)</pre>" }
    $facts = @($s.Checks) + @($s.Hints) + @($s.Others | ForEach-Object { "Also named: $_" }) | Where-Object { $_ }
    if ($facts) { & $a '<ul>'; foreach ($x in $facts) { & $a "<li>$(& $link $x)</li>" }; & $a '</ul>' }
    if ($s.Fix.Count) { & $a "<h3>Next step$(if ($s.Fix.Count -gt 1) { 's' })</h3><ol>"; foreach ($x in $s.Fix) { & $a "<li>$(& $link $x)</li>" }; & $a '</ol>' }
    & $a '</section>'
}

function Get-SuspectPrompt {
    # What the AI gets to know about the suspected file, and the rule not to invent one.
    param($Suspect)
    $s = $Suspect; if (-not $s) { return '' }
    $l = New-Object System.Collections.Generic.List[string]
    if ($s.Named) {
        $l.Add("Suspected file: $($s.Line) Certainty: $($s.Certainty). Named by: $($s.Source)"); $l.Add("Message: $($s.Quote)")
        foreach ($x in @($s.Checks) + @($s.Others)) { if ($x) { $l.Add("- $x") } }
        $l.Add('Say if this file can be the reason for the failure, which product or runtime normally installs it, and how to add that to the package.')
    }
    else { $l.Add('Suspected file: none. No log, event or file list names a file. Do not name a file as the cause. Say what kind of problem is likely and what to look for with Process Monitor.') }
    foreach ($x in $s.Hints) { $l.Add("- $x") }
    return ($l -join "`n")
}

function Add-AiFileNote {
    # An AI can invent file names. Every file in the answer that is in none of the facts is marked.
    param($Ai)
    if (-not $Ai -or -not $Ai.Used) { return $Ai }
    $tools = '(?i)^(?:procmon(?:64a?)?|psexec(?:64)?|msiexec|regsvr32|sxstrace|dumpbin|depends|dependencies|dependenciesgui|cmd|powershell|pwsh|vc_?redist[\w.\-]*|eventvwr|taskmgr|sfc|dism|setup|install|intunewinapputil)\.exe$'
    $known = @(Get-NamedFile $Ai.Prompt | ForEach-Object { ($_ -split '\\')[-1].ToLowerInvariant() })
    $new = @(Get-NamedFile $Ai.Answer | ForEach-Object { ($_ -split '\\')[-1] } | Where-Object { $_ -notmatch $tools -and $known -notcontains $_.ToLowerInvariant() } | Sort-Object -Unique | Select-Object -First 6)
    if ($new.Count) { $Ai.Answer += "`n`nNote from Intune App Watch: the answer names $($new -join ', '). No log of this installation contains $(if ($new.Count -gt 1) { 'these names' } else { 'this name' }), so it is only an idea of the AI." }
    return $Ai
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBisCuTwwNyE+QQ
# TwFrXTfq3tVOVUHH3a2tTxgwv3eM6KCCBBAwggQMMIICdKADAgECAggIKauryask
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
# BCD015iJE6NMjjUnaCUZO7bkjPhMnJ9T1uHdUfy+CW5KIzANBgkqhkiG9w0BAQEF
# AASCAYAhXzy3urOaQ1A70EKijiJ9IWDOgCklhiAmo3TJKC4r0XTSRWjjQCUAu22+
# HUdRm/ya3lpnBNVE+wj7FkkmZfdA2Vqvt7OxhtZLaaSvfxGYQL+zC1v1i+WFyMRF
# uqy8vrEPM0ncrp8jlug0URIGF+YT12QUoxpWMp9duwN7i1GRAwwGxl2u/R4vfEBz
# R/aQ+OMaS/ETy+VhmF4J5umwovM7Z8ekMVb0rGAPNUU442i9FSTKgIsWRx0fGI5k
# EeJTnVyUtfc9ppcSGHHqT1rgyq/6rQyC1MGelU44OsoY/wj3tyJ86ZuLOk1sETrc
# 7A2VTqNNKqV/AYZl+/hLrg+tjUlWy7a0ePGuUxa6knRJbn+nNOTge3vRAyrbIjz+
# hEwwCBLODyQeLe7677f67WYovlOxDVt+5/RxseIpq0oypKcrIjSOcnhXBU4aJ8+r
# uAt5JAzO6vgEYJNvgTynTlf0tHReZ1c1z1lApT+Z3xLclu9MpTBZL5SplHrciY90
# SX9bMX0=
# SIG # End signature block
