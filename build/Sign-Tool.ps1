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
# 8Ka8W/ZMTrzZKz3Mnqp3WPD6bohqpKCCBBAwggQMMIICdKADAgECAggIKauryask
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
# BCCuo3Vp8+KmXRxf49RviTQowrtWZcVwrd/kpvQaXaVkZzANBgkqhkiG9w0BAQEF
# AASCAYBnIwVBBPb2vnVvxftvOp3XiOqJpdfw7TUQHGWfnS0vw7ZbaeYUSvJptz4N
# ZGdjjedP9wQLZxV9hpjH4iZd4a3TeIYvtjd6mso5hImKXMc8HQeeQLk/MZH/lnxf
# IvphzX9x2Sge4iaXD879gl0OJWXKvuqWjg4LdA/sbceIQKUibSwjrjS8aL447yDL
# h5OMAv/K8/MnwH0BL8UmpIDd2hwmrp+wTonZv0vAhC5AOXXLHNbXMhaUxzhAQab8
# 7i4jSHRgVIRCQ/FZIK88zs8nNc1UAznrnglE3II/elLGAhv/T9FVpMQAwAAid5uE
# Wk2Qe6dot1tCT2/1kw57SiYFe8A0VLNQn5VONWvfgzld7/83gVgcRb79+vvhnuBs
# Qk4Bc9fo+Mvzw0mix/Wh6S6gfPFfz3Zj0EsMOnlLHWiYKFl12dinwQ7RR+gdFCq1
# 4ZZuMs1nQDheBOP7G/72KwPD3O2EeeLIS3C5csUalXpAuWXhSqrSZxvLOH7q//OI
# 8BMMlvg=
# SIG # End signature block
