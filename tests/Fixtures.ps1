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
# UlzJYluSVZ8alhAVgDhXndnIazcGe6CCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCAPyo7TxJkBkYY4MGLmobUi4kA5NoOvASpVuwpBXTDgZTANBgkqhkiG9w0BAQEF
# AASCAYDflyWKvvNUP0fNYDh8djbMx4olgv26tlFW/r/1offw6K6PC+RPrQdU6vif
# sutfFyT+POlwd9aUmVCOWy21H4jdMfn0UB4bP/4WJJckk0+QOH8vc0hVNjMpHps7
# 9rdBtzyfwfm5X82qiZE+qcpQ2L2SSXAtgQoeKTdtSTjFwyc+uefZl6Pg0DkSLweA
# IYHtjyxrdKNtphJMEDe5ZYFqQ4hSVLH9HebFtg2tJmhdlp3Rg8pknL4t/Ksr8KZo
# CuP7asmyH8bv93Kirkzguk6L5c2EhXPm3P0/FDE7YsP4UoXlMEbQkYNq2DNHWaCZ
# wJhUky9zMH6eIMkYcp/8G0MFQvowxiaSBjAwvpyB58EJtWqsxamKFdzItsAss+II
# mQFR7jIio5boKvOe2cSHsvAR5S2kGX/sfinoxj91HBPle/9e5JnELh56KqBSM1xo
# 0lnt/TXOOXwMSAfMoSjfyWTfYCQ4xLty2KEzMTuJyNImaf/lsXaRofuEy59tv0G5
# SAhUe/o=
# SIG # End signature block
