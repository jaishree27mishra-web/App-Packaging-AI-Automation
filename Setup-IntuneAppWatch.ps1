#Requires -Version 5.1
<#
.SYNOPSIS
    Prepares a computer for Intune App Watch. Run it once per user, with Setup-IntuneAppWatch.cmd.
.DESCRIPTION
    1. Checks that all scripts are signed and unchanged.
    2. Trusts the certificate of the tool, only for the current user.
    3. Sets the PowerShell execution policy to RemoteSigned, only for the current user.
    No administrator rights needed. -Remove takes the certificate and the policy back.
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool.')]
param([switch]$Remove)

$script:Stores = 'TrustedPublisher', 'Root'
function Write-Step { param([string]$Text, [string]$Color = 'Gray') Write-Host "  $Text" -ForegroundColor $Color }

function Get-ToolCertificate {
    # Accepts only a certificate that can sign code and nothing else.
    param([string]$Path)
    $c = New-Object Security.Cryptography.X509Certificates.X509Certificate2 $Path
    $use = @($c.Extensions | Where-Object { $_ -is [Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] } | ForEach-Object { $_.EnhancedKeyUsages } | ForEach-Object { $_.Value })
    $ca = @($c.Extensions | Where-Object { $_ -is [Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] -and $_.CertificateAuthority }).Count
    if ($use.Count -ne 1 -or $use[0] -ne '1.3.6.1.5.5.7.3.3' -or $ca) { throw 'This certificate can do more than sign scripts, so it is not used.' }
    return $c
}

function Test-ToolFile {
    # Returns the scripts that are not signed with this certificate or were changed afterwards.
    param([string]$Folder, [string]$Thumbprint)
    foreach ($f in (Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File)) {
        $s = Get-AuthenticodeSignature -LiteralPath $f.FullName -ErrorAction Stop
        if ($s.Status -in 'NotSigned', 'HashMismatch', 'NotSupportedFileFormat', 'Incompatible' -or -not $s.SignerCertificate -or $s.SignerCertificate.Thumbprint -ne $Thumbprint) { [pscustomobject]@{ Name = $f.Name; Status = "$($s.Status)" } }
    }
}

function Set-ToolTrust {
    param($Certificate, [bool]$Trust)
    foreach ($n in $script:Stores) {
        $st = New-Object Security.Cryptography.X509Certificates.X509Store $n, 'CurrentUser'; $st.Open('ReadWrite')
        try {
            $has = @($st.Certificates | Where-Object { $_.Thumbprint -eq $Certificate.Thumbprint }).Count
            if ($Trust -and -not $has) { $st.Add($Certificate) } elseif (-not $Trust -and $has) { $st.Remove($Certificate) }
        } finally { $st.Close() }
    }
}

function Set-ToolPolicy {
    # Returns the text for the user. Keeps a policy that already lets the tool run.
    $now = "$(Get-ExecutionPolicy -Scope CurrentUser)"
    if ($now -in 'Undefined', 'Restricted', 'Default') {
        # Windows reports an error when a policy with higher priority exists, although the value was saved. So the value is read back.
        try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Verbose $_.Exception.Message }
        $now = "$(Get-ExecutionPolicy -Scope CurrentUser)"
        if ($now -ne 'RemoteSigned') { return [pscustomobject]@{ Ok = $false; Text = 'The execution policy could not be saved.' } }
    }
    foreach ($s in 'MachinePolicy', 'UserPolicy') {
        $g = "$(Get-ExecutionPolicy -Scope $s)"
        if ($g -eq 'Restricted') { return [pscustomobject]@{ Ok = $false; Text = 'Your company blocks all PowerShell scripts with a Group Policy. Only your IT can change this.' } }
        if ($g -ne 'Undefined') { return [pscustomobject]@{ Ok = $true; Text = "Execution policy of this user: $now. A Group Policy of your company has priority: $g." } }
    }
    return [pscustomobject]@{ Ok = $true; Text = "Execution policy of this user: $now." }
}

# Dot-sourcing loads the functions only (used by the tests).
if ($MyInvocation.InvocationName -eq '.') { return }

Write-Host ''; Write-Host '  Intune App Watch by Jaishree - setup' -ForegroundColor White; Write-Host ''
$cerFile = Join-Path $PSScriptRoot 'IntuneAppWatch.cer'
try { $cert = Get-ToolCertificate $cerFile } catch { Write-Step "The certificate IntuneAppWatch.cer cannot be used: $($_.Exception.GetBaseException().Message)" 'Red'; exit 1 }

if ($Remove) {
    Set-ToolTrust $cert $false; Write-Step 'The certificate is removed.' 'Green'
    if ((Read-Host '  Also remove the execution policy of this user? (Y = yes, Enter = no)') -eq 'y') {
        try { Set-ExecutionPolicy -ExecutionPolicy Undefined -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Verbose $_.Exception.Message }
        Write-Step "Execution policy of this user: $(Get-ExecutionPolicy -Scope CurrentUser)."
    }
    exit 0
}

$bad = @(Test-ToolFile $PSScriptRoot $cert.Thumbprint)
if ($bad.Count) {
    Write-Step 'These scripts are not signed or were changed. Copy the tool folder again:' 'Red'
    foreach ($b in $bad) { Write-Step "- $($b.Name)  ($($b.Status))" 'Red' }
    exit 1
}
Write-Step '1. All scripts are signed and unchanged.' 'Green'
Get-ChildItem -LiteralPath $PSScriptRoot -Recurse -File -Include *.ps1, *.cmd, *.cer | Unblock-File

$me = Join-Path $PSScriptRoot 'Watch-IntuneApp.ps1'
if ((Get-AuthenticodeSignature -LiteralPath $me).Status -ne 'Valid') {
    Write-Step 'Windows asks now if you trust the certificate of this tool. Compare the thumbprint and click Yes:' 'Cyan'
    Write-Step "$($cert.Subject)   $($cert.Thumbprint)" 'White'
    Write-Step 'It can only sign scripts. Its private key was deleted after signing, so nobody can sign anything else with it.'
    try { Set-ToolTrust $cert $true } catch { Write-Verbose $_.Exception.Message }
}
$valid = (Get-AuthenticodeSignature -LiteralPath $me).Status -eq 'Valid'
if ($valid) { Write-Step '2. The signature is trusted for this user.' 'Green' }
else { Write-Step '2. The certificate is not trusted. The tool still works, unless your company allows only trusted scripts (AllSigned).' 'Yellow' }

$p = Set-ToolPolicy
Write-Step "3. $($p.Text)" $(if ($p.Ok) { 'Green' } else { 'Red' })
if (-not $p.Ok) { exit 1 }
Write-Host ''; Write-Step 'Ready. Start the tool with Start-IntuneAppWatch.cmd, or without administrator rights with Start-IntuneAppWatch-NoAdmin.cmd.' 'White'

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAtExx/OTWwFb2n
# QVvVdLUVpsDXJLmmc9Wcglk2+uAxlqCCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCDoFJpXrV97QpcdErkS2kOorkhEsp22iZMIgT9nIfrZjDANBgkqhkiG9w0BAQEF
# AASCAYDM6l/EltV6WpN6g9a0ijiQ1Q2K7HviAjr3x13HPzXOmRNJf9eia6izU2TO
# 1onOc8WViGErwyiP/sIjBvR+ZS5x7ihVE5bGYUJDqniBlIE/GTS5DrBHydu29Xxc
# TYPk2YMkoEuban2WSpAIlwbqxlUORzuk+LlUGpmoMwOLHQf3rR2qJTRMOzfsLlG6
# GSKLHBq2cFi4kYArO0ix0IQADIIAaoVHOo5eRlLQss404Gt/1GpdSHa521iP/hwY
# vWfICB/9TubHqpMGp9xZlChztU32DmdKf/JimvYfIwRG4qOg9IpBaxWNsbHkJ/Pa
# JgiaJctTfC+y+88fifUK71GNBSKsiPHmQg7RVPvGUNZzcwS7FurTLHkfxCIvFTdP
# jPcCUGRyRnkhS+IBexfLsGIZ/Z0RLr+Ik5ZhFKKO5wBaI7n70pZG39RUNwd6oFG5
# IPuNmsuxRQzksaBTJkWCPNQQ2ymD1c4qgbyoGzk+CpNN+YeBd/lIz46BUJjK6iYN
# RkCm1Y0=
# SIG # End signature block
