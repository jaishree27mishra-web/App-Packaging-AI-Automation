# Fixtures.ps1 - builds made-up Intune logs. No real app, device or user is used.
$script:AppA = '11111111-aaaa-4aaa-8aaa-111111111111'
$script:AppB = '22222222-bbbb-4bbb-8bbb-222222222222'
$script:Codes = '[{"ReturnCode":0,"Type":1},{"ReturnCode":1707,"Type":1},{"ReturnCode":3010,"Type":2},{"ReturnCode":1641,"Type":3},{"ReturnCode":1618,"Type":4}]'

function New-FakePolicy {
    param([string]$Id = $script:AppA, [string]$Name = 'Contoso Reader 1.0', [int]$Intent = 3, [string]$Detection, [string]$Setup = 'ContosoReader.msi')
    if (-not $Detection) { $Detection = ConvertTo-Json -Compress -InputObject @(@{ DetectionType = 2; DetectionText = (ConvertTo-Json -Compress -InputObject @{ Path = '%ProgramFiles%\ContosoDoesNotExist'; FileOrFolderName = 'reader.exe'; Check32BitOn64System = $false; DetectionType = 1; Operator = 0; DetectionValue = $null }) }) }
    [ordered]@{ Id = $Id; Name = $Name; Version = 1; Intent = $Intent; DetectionRule = $Detection; InstallCommandLine = "msiexec /i `"$Setup`" /qn"; UninstallCommandLine = 'msiexec /x {0} /qn'; SetUpFilePath = $Setup
        InstallEx = '{"RunAs":1,"RequiresLogon":true,"MaxRetries":3,"RetryIntervalInMinutes":5,"MaxRunTimeInMinutes":60,"DeviceRestartBehavior":2}'; ReturnCodes = $script:Codes; FlatDependencies = $null }
}

function New-FakeLog {
    # $Steps: strings. "+30" moves the clock by 30 seconds. {A} is the app ID, {B} the ID of another app.
    param([string]$Folder, [string[]]$Steps, [object[]]$Policies = @((New-FakePolicy), (New-FakePolicy -Id $script:AppB -Name 'Fabrikam Tool 2.0')), [datetime]$Start = '2026-12-10 10:00:00', [string]$File = 'AppWorkload.log', [switch]$NoPolicy)
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder) }
    $now = $Start; $sb = New-Object Text.StringBuilder
    $all = @(); if (-not $NoPolicy) { $all += 'Get policies = ' + (ConvertTo-Json -InputObject @($Policies) -Depth 6 -Compress) }; $all += $Steps
    foreach ($s in $all) {
        if ($s -match '^\+(\d+)$') { $now = $now.AddSeconds([int]$Matches[1]); continue }
        $now = $now.AddSeconds(1); $type = 1; if ($s -like '!*') { $type = 3; $s = $s.Substring(1) }
        $msg = $s.Replace('{A}', $script:AppA).Replace('{B}', $script:AppB)
        $c = [Globalization.CultureInfo]::InvariantCulture
        [void]$sb.Append("<![LOG[$msg]LOG]!><time=`"$($now.ToString('HH:mm:ss.fffffff', $c))`" date=`"$($now.ToString('M-d-yyyy', $c))`" component=`"AppWorkload`" context=`"`" type=`"$type`" thread=`"12`" file=`"`">`r`n")
    }
    [IO.File]::AppendAllText((Join-Path $Folder $File), $sb.ToString(), (New-Object Text.UTF8Encoding $false))
    return $now
}

$script:Begin = @(
    '[Win32App][V3Processor] Processing subgraph with app ids: {A}'
    '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Success and detection state: NotDetected.'
    '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Success and applicability state: Applicable.'
)
$script:Run = @('[Win32App][GRSManager] Reset GRS value for app: {A} and user: 00000000-0000-0000-0000-000000000000.', '+20', '[Win32App] ===Step=== Execute retry 0', '[Win32App] Installer process timeout milliseconds: 3600000.', '+60')
$script:NotFound = '[Win32App] Exitcode is defined as success but it actually failed according to detection result'
$script:Found = '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Success and detection state: Detected.'
$script:Failed = '[Win32App][ExecutionActionHandler] Handler completed with action status: Failed.'
# Download with Delivery Optimization, wording of a real IntuneManagementExtension.log. The app ID is only in the file ID.
$script:Job = '33333333-cccc-4ccc-8ccc-333333333333'
$script:DoStart = @("DO Job Id = $Job ", "Add File to the Job, File Id: 501FCB7D-A970-4E34-A753-4B48FE5D8BEF_x-intunewin-bin_{A}_1", "Starting job $Job...", "...job $Job started", 'Waiting 1800000 ms for 1 jobs to complete')
$script:DoEnd = @("JobTransferred callback for job = $Job", "Completing job $Job", 'Notified DO Service the job is complete.', '[Win32App][Win32AppDownloadExecutor] Execution completed with action status: Success, enforcement state: InProgressDownloadCompleted, error code: , and download running in background: False.')

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDPeHL9gUuxyx2v
# UlzJYluSVZ8alhAVgDhXndnIazcGe6CCBBAwggQMMIICdKADAgECAggIKauryask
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
# BCAPyo7TxJkBkYY4MGLmobUi4kA5NoOvASpVuwpBXTDgZTANBgkqhkiG9w0BAQEF
# AASCAYA8Aw0dtewDUyHq+C7gqEnwn6ncNk/LNywemtDGZ05bGFXQGKMrY41KH+/R
# Xsqg8lH8D0DS5ovFFSjbgRuDy6R/+E9ymwTTwSc58tdu790mDVRzjTKNOnL9NG/x
# CFw348kRiwdLFrYKXsEOiBhVs+ezRvewgHZAcOCsje82YaBjKswoPtmjIhC1kzep
# mjQqGLA32kvwgO0qLFO6vAOsptv5oI0ngQxcz7tITST11tcWpXXrdXDoH7kruom3
# HC0P1oUA6WlljGwdvyDl1EbTdjCJSGJfHgiP3x8G7d0g37mHv6/ZBhJkiY3Y9ILv
# 3/So9jhgImdHH/1Axof1QSJ8unh/Tvwh+K5yFrxyJsxOuJvjQUgr9eXLotb9CZ9d
# 1PssaBRYsaKRKQ68efg9Xq+6f0KU3HJnUU6/u/5kc5xw6xEgLjt9ebhhbdmF3S5N
# ivyKJOkZijo1JfrhGA+aiZvcObn5EMyEJqmteG1YPSVuoSscwHB1E3by2YPkd13y
# wrD8fIg=
# SIG # End signature block
