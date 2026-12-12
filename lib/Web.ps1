# Web.ps1 - article search. Only the error code and general words are sent, never log text, device or user names.
# Results are kept only when the article really contains the error code.

$script:Blogs = @(
    @{ Name = 'Call4Cloud'; Base = 'https://call4cloud.nl'; Tier = 'MVP blog' }
    @{ Name = 'Patch My PC'; Base = 'https://patchmypc.com'; Tier = 'MVP blog'; TitlesOnly = $true }
    @{ Name = 'Peter van der Woude'; Base = 'https://petervanderwoude.nl'; Tier = 'MVP blog' }
    @{ Name = 'MSEndpointMgr'; Base = 'https://msendpointmgr.com'; Tier = 'MVP blog' }
    @{ Name = 'Andrew Taylor'; Base = 'https://andrewstaylor.com'; Tier = 'MVP blog' }
    @{ Name = 'Anoop C Nair (HTMD)'; Base = 'https://www.anoopcnair.com'; Tier = 'MVP blog' }
    @{ Name = 'Prajwal Desai'; Base = 'https://www.prajwaldesai.com'; Tier = 'Community' }
    @{ Name = 'System Center Dudes'; Base = 'https://www.systemcenterdudes.com'; Tier = 'Community' }
    @{ Name = 'CloudInfra'; Base = 'https://cloudinfra.net'; Tier = 'Community' }
    @{ Name = 'TechUisitive'; Base = 'https://techuisitive.com'; Tier = 'Community' }
    @{ Name = 'Silent Install HQ'; Base = 'https://silentinstallhq.com'; Tier = 'Community' }
)
$script:WebCache = @{}
$script:FirstWaitSec = 9
$script:SecondWaitSec = 15

function Get-HttpClient {
    param([int]$TimeoutSec = 15)
    Add-Type -AssemblyName System.Net.Http
    if ($PSVersionTable.PSVersion.Major -lt 6) { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; [Net.ServicePointManager]::DefaultConnectionLimit = [math]::Max(8, [Net.ServicePointManager]::DefaultConnectionLimit) }
    $h = New-Object System.Net.Http.HttpClientHandler
    try { $h.DefaultProxyCredentials = [Net.CredentialCache]::DefaultCredentials } catch { Write-Verbose 'Proxy credentials not supported.' }
    $c = New-Object System.Net.Http.HttpClient $h
    $c.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    [void]$c.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) IntuneAppWatch/1.0')
    return $c
}

function Set-IPv4Only {
    # A network can have an IPv6 route that leads nowhere. Windows PowerShell then waits 20 seconds per address.
    # For the second try the connection is limited to IPv4. PowerShell 7 does not need this.
    param([string]$Url)
    if ($PSVersionTable.PSVersion.Major -ge 6) { return }
    try {
        if (-not ('IntuneAppWatch.V4' -as [type])) {
            Add-Type -TypeDefinition 'namespace IntuneAppWatch { using System; using System.Net; using System.Net.Sockets; public static class V4 { public static void Use(string url) { ServicePointManager.FindServicePoint(new Uri(url)).BindIPEndPointDelegate = (sp, remote, n) => { if (remote.AddressFamily == AddressFamily.InterNetwork) return new IPEndPoint(IPAddress.Any, 0); throw new InvalidOperationException("IPv4 only"); }; } } }' -ErrorAction Stop
        }
        [IntuneAppWatch.V4]::Use($Url)
    } catch { Write-Verbose 'IPv4 limit not available.' }
}

function Invoke-Request {
    # Sends all requests at the same time. Sources that do not answer get one second try.
    param([object[]]$Jobs)
    for ($try = 1; $try -le 2; $try++) {
        $open = @($Jobs | Where-Object { -not $_.Done }); if (-not $open.Count) { break }
        $wait = if ($try -eq 1) { $script:FirstWaitSec } else { $script:SecondWaitSec }
        $client = Get-HttpClient $wait
        foreach ($j in $open) {
            $j.Task = $null
            if ($try -eq 2) { Set-IPv4Only $j.Url }
            try {
                if ($j.Body) {
                    $req = New-Object System.Net.Http.HttpRequestMessage ([System.Net.Http.HttpMethod]::Post), $j.Url
                    $req.Content = New-Object System.Net.Http.StringContent $j.Body, ([Text.Encoding]::UTF8), 'application/json'
                    [void]$req.Headers.TryAddWithoutValidation('Accept', 'application/json, text/event-stream')
                    $j.Task = $client.SendAsync($req)
                } else { $j.Task = $client.GetAsync($j.Url) }
            } catch { Write-Verbose "Request failed: $($j.Name)" }
        }
        $tasks = @($open | Where-Object { $_.Task } | ForEach-Object { $_.Task })
        if ($tasks.Count) { try { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$tasks, ($wait + 1) * 1000) } catch { Write-Verbose 'Some sources did not answer.' } }
        foreach ($j in $open) {
            if (-not $j.Task -or $j.Task.Status -ne 'RanToCompletion') { continue }
            $j.Done = $true
            try { if ($j.Task.Result.IsSuccessStatusCode) { $j.Raw = [Text.Encoding]::UTF8.GetString($j.Task.Result.Content.ReadAsByteArrayAsync().Result) } } catch { $j.Raw = $null }
        }
        $client.CancelPendingRequests(); $client.Dispose()
    }
}

function ConvertFrom-Post {
    # A blog post becomes one item. Links to other posts are separate items, so a "related posts" list is not a hit.
    param($Post, [string]$Base)
    $title = (ConvertTo-PlainText "$($Post.title.rendered)").Trim(); $html = "$($Post.content.rendered)" -replace '(?is)<pre\b.*?</pre>', ' '
    $hostName = ([uri]$Base).Host -replace '^www\.', ''
    foreach ($m in [regex]::Matches($html, '(?is)<a\b[^>]*?href="(https://[^"#]+)[^"]*"[^>]*>(.*?)</a>')) {
        $lt = (ConvertTo-PlainText $m.Groups[2].Value).Trim(); $u = $m.Groups[1].Value
        if ($lt.Length -ge 20 -and ([uri]$u).Host -like "*$hostName" -and $u -ne $Post.link) { [pscustomobject]@{ Title = $lt; Url = $u; Text = $lt; Date = $null } }
    }
    [pscustomobject]@{ Title = $title; Url = $Post.link; Text = "$title`n$(ConvertTo-PlainText ($html -replace '(?is)<a\b[^>]*>.*?</a>', ' '))"; Date = $Post.date }
}
function ConvertTo-PlainText {
    param([string]$Html)
    $t = $Html -replace '(?is)<(script|style)\b.*?</\1>', ' ' -replace '(?i)</(p|li|tr|h\d|div|pre)>|<br[^>]*>', "`n" -replace '<[^>]+>', ' '
    [Net.WebUtility]::HtmlDecode($t) -replace '[ \t\xA0]+', ' ' -replace '(\s*\n\s*)+', "`n"
}

function Test-ArticleUrl {
    param([string]$Url)
    $u = $null
    return ([Uri]::TryCreate($Url, 'Absolute', [ref]$u) -and $u.Scheme -eq 'https')
}

function Get-CodeExcerpt {
    # Returns the sentence that contains the code, or null when the code is only an unrelated number (build, date, price).
    param([string]$Text, [string[]]$Tokens)
    foreach ($tok in $Tokens) {
        $e = [regex]::Escape($tok); $long = $tok -match '^0x' -or $tok -match '^-' -or $tok.Length -ge 7
        foreach ($m in [regex]::Matches($Text, "(?i)(?<![\w\.])$e(?![\w]|\.\d)")) {
            $s = [math]::Max(0, $m.Index - 130); $near = $Text.Substring($s, [math]::Min($Text.Length - $s, 360))
            if (-not $long) {
                $cs = [math]::Max(0, $m.Index - 45); $close = $Text.Substring($cs, [math]::Min($Text.Length - $cs, 95))
                if ($close -notmatch '(?i)\b(exit|return|error|code|fail\w*|msi\w*|fehler)\b') { continue }
            }
            $x = ($near -replace '\s+', ' ').Trim()
            return $(if ($s -gt 0) { "...$x..." } else { "$x..." })
        }
    }
    return $null
}

function Find-Article {
    # $Infos: results of Get-ErrorInfo, most important first. $Topic: general words such as "detection rule".
    param([object[]]$Infos, [string]$Topic = '', [string]$AppTerm = '', [int]$Max = 8)
    $infoList = @($Infos | Where-Object { $_ } | Select-Object -First 2)
    $key = (($infoList | ForEach-Object { $_.Hex }) -join '|') + "|$Topic|$AppTerm"
    if ($script:WebCache.ContainsKey($key)) { return $script:WebCache[$key] }
    $jobs = New-Object System.Collections.Generic.List[object]
    $add = { param($Name, $Tier, $Kind, $Url, $Body, $Info) $jobs.Add([pscustomobject]@{ Name = $Name; Tier = $Tier; Kind = $Kind; Url = $Url; Body = $Body; Info = $Info; Task = $null; Done = $false; Raw = $null }) }
    $learn = { param($q) @{ jsonrpc = '2.0'; id = 1; method = 'tools/call'; params = @{ name = 'microsoft_docs_search'; arguments = @{ query = ($q -replace '\s+', ' ').Trim() } } } | ConvertTo-Json -Depth 6 -Compress }

    $queries = New-Object System.Collections.Generic.List[string]
    if (-not $infoList.Count -and $Topic) { & $add 'Microsoft Learn' 'Microsoft' 'mcp-topic' 'https://learn.microsoft.com/api/mcp' (& $learn "Intune Win32 app $Topic $AppTerm") $null; $queries.Add($Topic) }
    foreach ($i in $infoList) {
        $queries.Add("$($i.Phrase) $Topic".Trim())
        if ($null -ne $i.Win32 -and $i.Win32 -ge 60000) { & $add 'PSADT forum' 'Community' 'discourse' "https://discourse.psappdeploytoolkit.com/search.json?q=$($i.Search)" $null $i }
        else {
            & $add 'Microsoft Learn' 'Microsoft' 'mcp' 'https://learn.microsoft.com/api/mcp' (& $learn "Intune Win32 app installation error $($i.Phrase) $(@($i.Tokens) -join ' ') $Topic $AppTerm") $i
            $qa = [uri]::EscapeDataString($(if ($i.Phrase -match '^0x') { $i.Phrase } else { "intune win32 app $($i.Phrase)" }))
            & $add 'Microsoft Q&A' 'Microsoft' 'learn' "https://learn.microsoft.com/api/search?search=$qa&locale=en-us&`$top=5&scope=Q%26A" $null $i
        }
        $qb = [uri]::EscapeDataString($i.Search)
        foreach ($b in $script:Blogs) {
            if ($b.TitlesOnly) { & $add $b.Name $b.Tier 'wpsearch' "$($b.Base)/wp-json/wp/v2/search?search=$qb&per_page=5&subtype=post" $null $i }
            else { & $add $b.Name $b.Tier 'wp' "$($b.Base)/wp-json/wp/v2/posts?search=$qb&per_page=4&_fields=title,link,date,content" $null $i }
        }
    }
    Invoke-Request $jobs.ToArray()

    $hits = New-Object System.Collections.Generic.List[object]; $answered = 0; $failed = New-Object System.Collections.Generic.List[string]
    foreach ($j in $jobs) {
        $raw = $j.Raw
        if (-not $raw) { if (-not $failed.Contains($j.Name)) { $failed.Add($j.Name) }; continue }
        $answered++
        $items = @()
        try {
            switch -Wildcard ($j.Kind) {
                'mcp*' {
                    $line = ($raw -split "`n" | Where-Object { $_ -like 'data:*' } | Select-Object -First 1); $json = if ($line) { $line.Substring(5) } else { $raw }
                    $inner = (ConvertFrom-Json -InputObject $json).result.content[0].text
                    $items = @((ConvertFrom-Json -InputObject $inner).results | ForEach-Object { [pscustomobject]@{ Title = $_.title; Url = $_.contentUrl; Text = $_.content; Date = $null } })
                }
                'learn' { $items = @((ConvertFrom-Json -InputObject $raw).results | ForEach-Object { [pscustomobject]@{ Title = ("$($_.title)" -replace ' - Microsoft Q&A$', ''); Url = $_.url; Text = "$($_.title). $(ConvertTo-PlainText "$($_.description)")"; Date = $_.lastUpdatedDate } }) }
                'wp' { $base = $j.Url -replace '/wp-json/.*$', ''; $items = @(ConvertFrom-JsonList $raw | ForEach-Object { ConvertFrom-Post $_ $base }) }
                'wpsearch' { $items = @(ConvertFrom-JsonList $raw | ForEach-Object { $tt = (ConvertTo-PlainText $_.title).Trim(); [pscustomobject]@{ Title = $tt; Url = $_.url; Text = $tt; Date = $null } }) }
                'discourse' {
                    $d = ConvertFrom-Json -InputObject $raw
                    $items = @($d.topics | Select-Object -First 5 | ForEach-Object { $tp = $_; $blurb = ($d.posts | Where-Object { $_.topic_id -eq $tp.id } | Select-Object -First 1).blurb; [pscustomobject]@{ Title = $tp.title; Url = "https://discourse.psappdeploytoolkit.com/t/$($tp.slug)/$($tp.id)"; Text = "$($tp.title). $blurb"; Date = $tp.created_at } })
                }
            }
        } catch { Write-Verbose "Answer of $($j.Name) not understood." }
        foreach ($it in $items) {
            if (-not (Test-ArticleUrl "$($it.Url)")) { continue }
            if ("$($it.Title)" -match '(?i)\b(android|ios|ipados|macos|linux|ubuntu|wsl)\b') { continue }
            $ex = $null; $score = 0; $tok = @(); if ($j.Info) { $tok = @($j.Info.Tokens); if ("$($it.Title) $($it.Text)" -notmatch $j.Info.Need) { continue } }
            if ($j.Kind -eq 'mcp-topic') { $ex = (($it.Text -replace '\s+', ' ').Trim()); $ex = $ex.Substring(0, [math]::Min(300, $ex.Length)) + '...'; $score = 10 }
            else {
                # A sentence from the article says more than the title again.
                $body = "$($it.Text)"; if ($it.Title -and $body.StartsWith("$($it.Title)")) { $body = $body.Substring("$($it.Title)".Length) }
                $ex = Get-CodeExcerpt $body $tok; $inBody = [bool]$ex; if (-not $ex) { $ex = Get-CodeExcerpt "$($it.Text)" $tok }
                if (-not $ex -or ($j.Info.Hex -like 'MSI*' -and $ex -notmatch $j.Info.Need)) { continue }; $score = 20; if ($inBody) { $score += 2 }; if ((Get-CodeExcerpt "$($it.Title)" $tok) -and ($j.Info.Hex -notlike 'MSI*' -or "$($it.Title)" -match $j.Info.Need)) { $score += 40 }
                if (-not $inBody) { $ex = '' }
            }
            if ("$($it.Title)" -match '(?i)intune|win32') { $score += 20 } elseif ("$($it.Text)" -match '(?i)intune') { $score += 8 }
            if ([regex]::Matches("$($it.Title)", '[^\x00-\u024F\u2010-\u2030]').Count -gt 5) { $score -= 30 }
            $score += switch ($j.Tier) { 'Microsoft' { 12 } 'MVP blog' { 8 } default { 4 } }
            if ($infoList.Count -gt 1 -and $j.Info -eq $infoList[0]) { $score += 5 }
            $when = [datetime]::MinValue; $dateText = ''; if ($it.Date -and [datetime]::TryParse("$($it.Date)", [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$when)) { $dateText = $when.ToString('yyyy-MM-dd'); if ($when -gt (Get-Date).AddYears(-3)) { $score += 4 } }
            $hits.Add([pscustomobject]@{ Title = "$($it.Title)"; Url = "$($it.Url)"; Source = $j.Name; Tier = $j.Tier; Excerpt = $ex; Date = $dateText; Score = $score })
        }
    }
    $seen = @{}; $per = @{}; $best = New-Object System.Collections.Generic.List[object]
    foreach ($h in ($hits | Sort-Object Score -Descending)) {
        $u = ($h.Url -replace '#.*$', '' -replace '[?&]wt\.mc_id=[^&]*', '').TrimEnd('/').ToLowerInvariant(); $t = ($h.Title -replace '\W', '').ToLowerInvariant()
        if ($seen[$u] -or $seen[$t] -or [int]$per[$h.Source] -ge 3) { continue }
        $seen[$u] = $true; $seen[$t] = $true; $per[$h.Source] = [int]$per[$h.Source] + 1; $best.Add($h)
        if ($best.Count -ge $Max) { break }
    }
    $result = [pscustomobject]@{ Articles = $best.ToArray(); Online = ($answered -gt 0); Asked = $jobs.Count; NoAnswer = $failed.ToArray(); Query = ($queries | Select-Object -First 1) }
    if ($result.Online) { $script:WebCache[$key] = $result }
    return $result
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDs1lWw3uW5CWKE
# Z9S1kygE0SbxtpN/dcR5xs1q4TNUF6CCBBAwggQMMIICdKADAgECAggIKauryask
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
# BCCJZtWDAtSYFxw83yBBT2xrBE+7/7cjhwGddIdbvRo7QTANBgkqhkiG9w0BAQEF
# AASCAYAOkvU6dpfL031VE5AtYsQ3+YwnbJbEvh3VmHqQl8LNLr+RQSEgm5lOGlmg
# 2kGmxYmKpRBrWRvUN9QTujSs7I1mFVCjUWUAgC8iY1iP+JLQd8hn1kyzTOBllWbB
# lEZAWQtCpsK7qvyMMoKxzX1K1r+3+HzOMsMlIFkdKt6NoKSSBxwyB329a19hG9ug
# UOs3JZWWtdKOzOb0nfZIvyixKNealr5TKYpLftXNEyYUWavkxOBFGp5t8yZGPGkS
# STZMilniYahVIMwfrfqagrRLU/RajBY4ZwTn6M2GqOTNrsvXg4pk6UDT7bQnaKqT
# PxBiglpC/jArhyOBgQwFEi0YSoeC6/2bOOjNClX8jLwl4g4fQgDebzUpKGDbzZeq
# hEd96Npi5lNBApKOTSjG3g8Wrw1Eo0lsZl5eymU9n2hR3fX18bcT7blIIS/+ztDw
# LUo46wOHfEmYbSpu7LKZldPxuIMb4uclK/tLlCs8bQNTbdNXqwYCC0XVQ4Zql0bJ
# iua5L30=
# SIG # End signature block
