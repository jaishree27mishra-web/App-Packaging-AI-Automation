# Windows.ps1 - the question at the start and the second window.
# Two windows: the live window writes the picked app into a small file in the profile of the user, the analysis window reads it.

function Select-View {
    # Returns View (Live, App, Both, Quit) and Name.
    Write-Host ''; Write-Host '  What do you want to do?' -ForegroundColor Cyan
    Write-Host '  1 = Live: see every app that Intune installs on this device'
    Write-Host '  2 = One app: type its name and watch it'
    Write-Host '  3 = Both, in two windows'
    $a = (Read-Host '  Number or app name (Enter = 3, Q = quit)').Trim()
    $view = switch ($a) { '' { 'Both' } '1' { 'Live' } '2' { 'App' } '3' { 'Both' } 'q' { 'Quit' } default { 'App' } }
    return [pscustomobject]@{ View = $view; Name = $(if ($a -notin '', '1', '2', '3', 'q') { $a }) }
}

function Set-WindowTitle { param([string]$Text) try { $Host.UI.RawUI.WindowTitle = $Text } catch { Write-Verbose 'No window title.' } }

function ConvertTo-ScriptCall {
    # Builds the PowerShell command that starts the tool again with the same options.
    param([string]$Script, [Collections.IDictionary]$Options)
    $quote = { param($x) "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent("$x") + "'" }
    $t = "& $(& $quote $Script)"
    foreach ($k in ($Options.Keys | Sort-Object)) {
        $v = $Options[$k]
        if ($v -is [switch] -or $v -is [bool]) { if ($v) { $t += " -$k" } }
        elseif ($v -is [array]) { if ($v.Count) { $t += " -$k " + (@($v | ForEach-Object { & $quote $_ }) -join ',') } }
        elseif ("$v" -ne '') { $t += " -$k $(& $quote $v)" }
    }
    return $t
}

function New-AnalysisWindow {
    # Opens the second window with the same rights as this one.
    param([string]$Script, [Collections.IDictionary]$Bound, [string]$PickFile, [string]$Name)
    $o = @{}; foreach ($k in $Bound.Keys) { if ($k -notin 'AppName', 'View', 'PickFile', 'Once', 'ShowDatabase') { $o[$k] = $Bound[$k] } }
    $o.View = 'App'; $o.PickFile = $PickFile; if ($Name) { $o.AppName = $Name }
    $exe = (Get-Process -Id $PID).Path
    return Start-Process -FilePath $exe -ArgumentList ('-NoProfile -Command ' + (ConvertTo-NativeArgument (ConvertTo-ScriptCall $Script $o))) -PassThru
}

function Send-Pick {
    param([string]$File, [string]$Text)
    $d = Split-Path $File; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    [IO.File]::WriteAllText("$File.new", $Text)
    Move-Item -LiteralPath "$File.new" -Destination $File -Force
}

function Receive-Pick {
    # Returns the app picked in the live window, or nothing. The text is only used to search for an app.
    param([string]$File)
    if (-not $File -or -not (Test-Path -LiteralPath $File)) { return }
    try { $t = [IO.File]::ReadAllText($File); Remove-Item -LiteralPath $File -Force -ErrorAction Stop } catch { return }
    $t = ($t -replace '[^\x20-\x7E\xA0-\uFFFD]', '').Trim(); if ($t.Length -gt 100) { $t = $t.Substring(0, 100) }
    return $t
}

function Read-AppName {
    # Asks for an app in the analysis window. A pick in the live window answers the question too.
    param($Live, [string]$PickFile)
    Write-Host ''; Write-Host '  App name or part of it.  L + name = everything the app changed' -ForegroundColor Cyan
    Write-Host '  T = track own setup  C = AI help  ? = known errors  Q = quit' -ForegroundColor Cyan
    if ($PickFile) { Write-Host '  Or type a number, or L and a number, in the live window.' -ForegroundColor DarkGray }
    if (-not (Test-Keyboard)) { return (Read-Host '  >') }
    $Live.Typed = ''; [Console]::Write('  > ')
    while ($true) {
        $p = Receive-Pick $PickFile; if ($p) { Write-Host '(picked in the live window)' -ForegroundColor DarkGray; return $p }
        while ([Console]::KeyAvailable) {
            $r = Add-LiveKey $Live ([Console]::ReadKey($true))
            if ($r) { Write-Host ''; if ($r.Text) { return $r.Text }; [Console]::Write('  > '); continue }
            [Console]::Write("`r  > $($Live.Typed.PadRight(62))`r  > $($Live.Typed)")
        }
        Start-Sleep -Milliseconds 100
    }
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBhMtL2lE+PYkZz
# 5xBxvn2MZ1/Z9m37Mp86Y5ON2g0796CCBBAwggQMMIICdKADAgECAggIKauryask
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
# BCAEoVmvIGUWQZwvaLnSer8FX2Uwyt072FXgPncmBmdfpDANBgkqhkiG9w0BAQEF
# AASCAYB43bVmP2IUwjVgPR+nDT47ivQeE7iRSwe4nZEM+8RUl/L7YOR2HSVvLWvi
# 2SWYEZx4St30NsOPcx19lVZ311yWfKNDriODl4ArnkqTocSgUjFxkms7CnEkdo/G
# SYem0+vEw5bsbte7Z3DRLA3h/5Zs5jHRS7/1f9UMG36b/AArOeBewRisYMFx8Vv8
# lCVolwKU0doB8AqhnzY2AssZACj8mdVAdSS/pPGC1sj+uApXWaSIqSnaO8wqxbM6
# M6euW1GUS8fv+6oAYcjwvIgkByZ+GPuMMhZXbbbWPwo7oIEPQlrA4MEDFraWW4P9
# sFwFd1U78Y110jteM+Hk8SkPcSZciEcXwHV357CZWnikR8UgwxrinNslpXYQ3gN0
# o1j678JZlwg1hJ8VuTmBKU4osuCW3nn8pqHMA68aSBOfWHI3o3fZdpJkMd8o0EHX
# VUJw8prv2sCjLDh9eK6uYgNOkIuI+G2dUIossdeEqPq6RXAR6O7Su7sE/ZYHmhPV
# DldTJbI=
# SIG # End signature block
