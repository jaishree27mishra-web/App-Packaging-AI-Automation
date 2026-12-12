#Requires -Version 5.1
<#
.SYNOPSIS
    Signs all scripts of the tool again. Needed only after you changed a script.
.DESCRIPTION
    Without a parameter it creates a certificate only for this one signing. The private key is deleted afterwards.
    Nothing is added to the certificate stores of this computer. Then run Setup-IntuneAppWatch.cmd again where you use the tool.
.EXAMPLE
    .\Sign-Tool.ps1 -Thumbprint 1234...
    Uses a code signing certificate of your company from your personal certificate store.
#>
[CmdletBinding()]
param([string]$Folder = (Split-Path $PSScriptRoot), [string]$Thumbprint)

$ErrorActionPreference = 'Stop'
$x = 'Security.Cryptography.X509Certificates'
$key = $null; $cert = $null
try {
    if ($Thumbprint) { $cert = Get-Item -LiteralPath "Cert:\CurrentUser\My\$($Thumbprint -replace '\s')" }
    else {
        $key = New-Object Security.Cryptography.RSACng 3072
        $req = New-Object "$x.CertificateRequest" 'CN=Intune App Watch (self-signed)', $key, ([Security.Cryptography.HashAlgorithmName]::SHA256), ([Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $oid = New-Object Security.Cryptography.OidCollection; [void]$oid.Add((New-Object Security.Cryptography.Oid '1.3.6.1.5.5.7.3.3'))
        $req.CertificateExtensions.Add((New-Object "$x.X509BasicConstraintsExtension" $false, $false, 0, $true))
        $req.CertificateExtensions.Add((New-Object "$x.X509KeyUsageExtension" ([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature), $true))
        $req.CertificateExtensions.Add((New-Object "$x.X509EnhancedKeyUsageExtension" $oid, $true))
        $one = $req.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1), [DateTimeOffset]::Now.AddYears(5))
        # Windows signs only with a key that it can open by name. This temporary key is deleted by Dispose() below.
        $pw = [guid]::NewGuid().ToString(); $pfx = $one.Export('Pfx', $pw); $one.Dispose()
        $cert = New-Object "$x.X509Certificate2" $pfx, $pw, 'UserKeySet'; [Array]::Clear($pfx, 0, $pfx.Length)
    }
    foreach ($f in (Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File)) {
        $s = Set-AuthenticodeSignature -LiteralPath $f.FullName -Certificate $cert -HashAlgorithm SHA256
        if (-not $s.SignerCertificate -or $s.SignerCertificate.Thumbprint -ne $cert.Thumbprint -or $s.Status -in 'HashMismatch', 'NotSigned') { throw "$($f.Name) was not signed: $($s.StatusMessage)" }
    }
    [IO.File]::WriteAllBytes((Join-Path $Folder 'IntuneAppWatch.cer'), $cert.Export('Cert'))
    "Signed with $($cert.Subject), thumbprint $($cert.Thumbprint), valid until $($cert.NotAfter.ToString('yyyy-MM-dd'))"
}
finally { if ($cert -and -not $Thumbprint) { $cert.Dispose() }; if ($key) { $key.Dispose() } }

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCA0kyi4Pj6DMKwc
# 8Ka8W/ZMTrzZKz3Mnqp3WPD6bohqpKCCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCCuo3Vp8+KmXRxf49RviTQowrtWZcVwrd/kpvQaXaVkZzANBgkqhkiG9w0BAQEF
# AASCAYCnhTEHfcLQUcSmRs7IvcbuYYtzdaBmW3YPWkiDWZjReCPuXh48CA/Tej2S
# DgHyA9QMRUA3i5reVBo1Kinpr768uiJehYa7EWx0w/si1g/7Li5I3TcWaVBJgobq
# yTfN0zPazmQv6dFjjOKH4Exuhq+yij9QJTJYwpVaMFI4NATmRP2/KtQZLUQqPr14
# GZY1VJVMxWyFwiFei8sQBUIy1C8lFLuUJ803OYklveeRztqPqjGEcqdAkvDwgdzi
# bYcL3jCVwqt6OeRPssi3JoZmKyduPETKYW0rGSSYgVVwdATy4BhLbKVzh8pitIqZ
# 7zFo4EoqFVfDDRPrbSg5A+wG73o+AoLlUuZ9JbB3g9MYh8/o8/bbOyp0dKO48smt
# r81MMmS8Jee9uFnu6q0OpbE0WAAW98tAJY7sIsGZROq+nLRbfaxshrBgEdM43n5S
# GumW943iTRcypADkbPW+A2OkO427yyXhfx19fs95j5iAr2VhGhMKRuDDGc4UTwjR
# 1uaQSyk=
# SIG # End signature block
