# Knowledge.ps1 - error codes and Intune state codes in plain English.
# Sources: Microsoft Learn (MSI error codes, Intune app install errors, EnterpriseDesktopAppManagement CSP, Graph enums),
#          winget-cli returnCodes.md, PSAppDeployToolkit docs, MSEndpointMgr "Win32 app State Messages Demystified".

$script:Url = @{
    Msi      = 'https://learn.microsoft.com/en-us/windows/win32/msi/error-codes'
    MsiText  = 'https://learn.microsoft.com/en-us/windows/win32/msi/windows-installer-error-messages'
    Intune   = 'https://learn.microsoft.com/en-us/troubleshoot/mem/intune/app-management/app-install-error-codes'
    Win32    = 'https://learn.microsoft.com/en-us/intune/app-management/deployment/troubleshoot-win32'
    AddWin32 = 'https://learn.microsoft.com/en-us/intune/app-management/deployment/add-win32'
    System   = 'https://learn.microsoft.com/en-us/windows/win32/debug/system-error-codes'
    Winget   = 'https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md'
    Psadt    = 'https://psappdeploytoolkit.com/docs/reference/exit-codes'
    States   = 'https://msendpointmgr.com/2023/08/28/win32-app-state-messages-demystified/'
    Grs      = 'https://msendpointmgr.com/2026/11/22/deep-dive-how-intune-grs-retries-required-and-failed-apps/'
}

$script:Kb = @{}
function Add-Kb {
    param([string]$Key, [string]$Title, [string]$Why, [string[]]$Fix, [string]$Url)
    $script:Kb[$Key] = [pscustomobject]@{ Title = $Title; Why = $Why; Fix = @($Fix); Url = $Url }
}

# --- Windows / generic installer exit codes ---------------------------------------------------------------
Add-Kb 'W1' 'Generic failure (exit code 1)' 'The installer or script returned 1, which only means "something went wrong". The real reason is in the installer log, not in Intune.' @(
    'Read the installer log findings in this report first.',
    'Run the same install command as SYSTEM: psexec -s -i cmd, then start the command from the package folder.',
    'If the vendor documents 1 as a normal result, add it to the return codes of the app in Intune.') $Url.System
Add-Kb 'W2' 'File not found' 'Windows could not find a file that the install command needs.' @(
    'Compare the file name in the Intune install command with the files in the source folder you wrapped into the .intunewin.',
    'Use a path relative to the package root, not a path from your packaging PC.') $Url.System
Add-Kb 'W3' 'Path not found' 'The install command points to a folder that does not exist on this device.' @(
    'Check folder names in the install command and in the script.',
    'Use a path relative to the package root.') $Url.System
Add-Kb 'W5' 'Access denied' 'The installer was not allowed to write or run something.' @(
    'Check the install behavior: an app that writes to Program Files or HKLM must run as System, not User.',
    'Check the event section of this report for AppLocker, App Control or Defender blocks.') $Url.System
Add-Kb 'W13' 'The data is invalid' 'Windows Installer reported invalid data, often a damaged or incomplete package file.' @('Download the installer again, test it locally and rebuild the .intunewin.') $Url.Msi
Add-Kb 'W87' 'Invalid parameter' 'One of the command line switches is wrong for this installer.' @('Check the silent switches with the vendor documentation and test the exact command locally.') $Url.Msi
Add-Kb 'W112' 'Disk full' 'There is not enough free disk space on the device.' @('Free up space or enlarge the VM disk.', 'Add a minimum disk space requirement to the app.') $Url.System
Add-Kb 'W193' 'Not a valid Windows application' 'The setup file is damaged or built for another processor type.' @('Check that the EXE matches the device architecture (x64, x86, ARM64).', 'Rebuild the .intunewin from a fresh download.') $Url.System
Add-Kb 'W740' 'Needs administrator rights' 'The installer needs elevation but was started without it.' @('Set the install behavior of the app to System.') $Url.System
Add-Kb 'W1223' 'Cancelled by the user' 'A prompt was shown and cancelled.' @('Check that the silent switches really suppress every prompt.') $Url.System
Add-Kb 'W1259' 'Blocked as incompatible' 'Windows considers this product incompatible with this Windows version.' @('Use a newer version of the application.') $Url.Msi
Add-Kb 'W1260' 'Blocked by policy' 'A software restriction, AppLocker or App Control policy blocked the program.' @('Check the event section of this report.', 'Ask the security team for an allow rule (publisher rule if the file is signed).') $Url.System
Add-Kb 'W1460' 'Timed out' 'The operation took longer than allowed.' @('Check if the installer waits for input.', 'Raise the maximum install time of the app in Intune.') $Url.System

# --- Windows Installer ------------------------------------------------------------------------------------
Add-Kb 'W1601' 'Windows Installer service not reachable' 'The Windows Installer service could not be accessed.' @('Restart the device and try again.', 'Check that the msiserver service is not disabled.') $Url.Msi
Add-Kb 'W1602' 'Installation cancelled' 'Windows Installer reports that the user cancelled the installation.' @('Use fully silent switches (/qn for MSI).', 'Look for a prompt or a close-applications dialog that timed out.') $Url.Msi
Add-Kb 'W1603' 'Fatal error during installation' 'Windows Installer rolled the installation back. 1603 is the result, not the cause. The cause is the first "Return value 3" in the verbose MSI log.' @(
    'Read the MSI log findings in this report.',
    'No MSI log? Add /l*v "C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\MyApp.log" to the install command.',
    'Common causes: older version still present, files in use, missing prerequisite, a custom action that fails as SYSTEM.') $Url.Msi
Add-Kb 'W1605' 'Product is not installed' 'The command only works for a product that is installed. Typical for an uninstall or patch with the wrong product code.' @('Compare the product code in the command with the installed product.') $Url.Msi
Add-Kb 'W1612' 'Installation source not available' 'Windows Installer cannot find the original MSI of the product.' @('Remove the old version with its original MSI or the vendor cleanup tool, then install the new one.') $Url.Msi
Add-Kb 'W1618' 'Another installation is running' 'Windows Installer can only run one installation at a time. Intune normally treats this as Retry.' @('Keep 1618 as Retry in the return codes.', 'Do not mix Win32 apps and line-of-business MSI apps during enrollment.', 'Check if Windows Update or another app installs at the same time.') $Url.Msi
Add-Kb 'W1619' 'MSI file cannot be opened' 'The MSI in the command does not exist in the package or is not readable.' @('Check the MSI file name in the install command, including spaces and quotes.', 'Check that the MSI is in the folder you wrapped.') $Url.Msi
Add-Kb 'W1620' 'MSI file is not valid' 'Windows Installer cannot read the package.' @('Download the MSI again and rebuild the .intunewin.') $Url.Msi
Add-Kb 'W1622' 'MSI log file cannot be written' 'The folder of the /l*v log does not exist or is not writable.' @('Create the log folder first or use an existing folder.') $Url.Msi
Add-Kb 'W1624' 'Transform (MST) error' 'The MST file is missing or does not fit this MSI.' @('Check the TRANSFORMS path and that the MST was built for exactly this MSI version.') $Url.Msi
Add-Kb 'W1625' 'Forbidden by system policy' 'A policy does not allow this installation.' @('Check Windows Installer policies, AppLocker and App Control. See the event section.') $Url.Msi
Add-Kb 'W1632' 'Temp folder full or not accessible' 'Windows Installer cannot write to the Temp folder.' @('Check free disk space and the permissions of C:\Windows\Temp.') $Url.Msi
Add-Kb 'W1633' 'Platform not supported' 'The package does not support this processor type.' @('Use the package for the device architecture and set the architecture requirement in Intune.') $Url.Msi
Add-Kb 'W1638' 'Another version is already installed' 'A different version with the same product code is installed, so this MSI refuses to run.' @('Uninstall the old version first (supersedence with uninstall, or in the script).') $Url.Msi
Add-Kb 'W1639' 'Invalid command line' 'msiexec does not understand one of the arguments.' @('Check quotes and property names. Use straight quotes, not quotes copied from a web page or Word.') $Url.Msi
Add-Kb 'W1642' 'Patch target not found' 'The MSP does not match the installed product.' @('Install the matching base version first.') $Url.Msi
Add-Kb 'W1654' 'Not supported on this Windows version' 'Windows rejected the package for this version or platform.' @('Use a package for this Windows version and architecture.') $Url.Msi
Add-Kb 'W3010' 'Success, restart needed' 'The installation worked. A restart is needed to finish.' @('Keep 3010 as Soft reboot in the return codes.') $Url.Msi
Add-Kb 'W1641' 'Success, restart started' 'The installation worked and the installer started a restart.' @('Add /norestart if the device must not restart on its own.') $Url.Msi

# --- NTSTATUS crashes -------------------------------------------------------------------------------------
Add-Kb 'H0xC0000005' 'Installer crashed (access violation)' 'The setup program crashed.' @('Check the Application Error event in this report.', 'Test the installer locally as SYSTEM.') $Url.System
Add-Kb 'H0xC0000135' 'A DLL or runtime is missing' 'The program could not start because a DLL was not found. Often a missing .NET or Visual C++ runtime.' @('Add the missing runtime as a dependency app in Intune.') $Url.System
Add-Kb 'H0xC0000142' 'Program could not initialize' 'A DLL failed to initialize. Often a program that needs a user desktop but runs as SYSTEM.' @('Use real silent switches.', 'Test the command as SYSTEM with psexec -s.') $Url.System
Add-Kb 'H0xC000013A' 'Process was terminated' 'The installer process was closed before it finished.' @('Check if a restart, sign-out or script ended the process.') $Url.System

# --- Intune Management Extension --------------------------------------------------------------------------
Add-Kb 'H0x87D1041C' 'Installed, but not detected' 'The installer reported success, but the detection rule did not find the app afterwards.' @(
    'Compare the detection rule with what is really on the device. This report tests file, registry and MSI rules for you.',
    'For apps that update themselves use "greater than or equal", not "equals".',
    'Check the 32-bit setting of the rule.',
    'If the installer starts a second process and returns early, let your script wait for it.') $Url.Intune
Add-Kb 'H0x87D30065' 'Content information could not be retrieved' 'Intune did not get the download details of the app content.' @('Check internet access and proxy for the SYSTEM account.', 'Upload the .intunewin again.') $Url.Win32
Add-Kb 'H0x87D30067' 'Downloaded content could not be unzipped' 'The .intunewin was downloaded but could not be extracted. The install command never ran.' @(
    'Rebuild the .intunewin with the current Win32 Content Prep Tool and upload it again.',
    'Check free disk space.',
    'Exclude C:\Windows\IMECache and the IME Content folder from antivirus scanning.') $Url.Win32
Add-Kb 'H0x87D300C9' 'Installer still running or lost' 'Intune started the installer but lost track of it. Often a hidden prompt or an installer that never ends.' @('Check that the install is fully silent.', 'Check the maximum install time.') $Url.Win32

# --- Download / network -----------------------------------------------------------------------------------
Add-Kb 'H0x80072EE7' 'Server name not resolved' 'DNS could not resolve the download server.' @('Check DNS and proxy on the VM.') $Url.Win32
Add-Kb 'H0x80072EFD' 'Cannot connect to server' 'The download server cannot be reached.' @('Check firewall and proxy for the SYSTEM account.') $Url.Win32
Add-Kb 'H0x80072EE2' 'Network timeout' 'The connection to the server timed out.' @('Check network, proxy and TLS inspection exceptions.') $Url.Win32
Add-Kb 'H0x80072EFE' 'Connection aborted' 'The connection was closed during the transfer.' @('Check proxy and TLS inspection. Retry on another network.') $Url.Win32
Add-Kb 'H0x80D02002' 'Delivery Optimization made no progress' 'The download did not progress for a long time.' @('Check Delivery Optimization settings, proxy and firewall.', 'Set the delivery priority of the assignment to foreground for tests.') $Url.Win32

# --- APPX / MSIX ------------------------------------------------------------------------------------------
Add-Kb 'H0x80073CF0' 'Package could not be opened' 'The package is unsigned or the publisher name does not match the certificate.' @('Check the signature of the MSIX/APPX.') $Url.Intune
Add-Kb 'H0x80073CF3' 'Package dependency or conflict' 'A dependency is missing, a conflicting package is installed, or the architecture is wrong.' @('Install the framework dependency.', 'Check the AppXDeployment-Server events in this report.') $Url.Intune
Add-Kb 'H0x80073CFB' 'Same package already installed with other content' 'A package with the same version but different content is installed.' @('Increase the version number and sign again, or remove the old package for all users.') $Url.Intune
Add-Kb 'H0x80073CFF' 'Sideloading or signature problem' 'The device does not trust the package.' @('Deploy the signing certificate and allow trusted apps by policy.') $Url.Intune

# --- PSAppDeployToolkit -----------------------------------------------------------------------------------
Add-Kb 'W60001' 'PSADT: error in the deployment script' 'An error occurred in Invoke-AppDeployToolkit.ps1 (v3: Deploy-Application.ps1).' @('Open the PSADT log and look for the first red (error) line.', 'Check the script syntax.') $Url.Psadt
Add-Kb 'W60002' 'PSADT v3: Execute-Process failed' 'The toolkit could not run a program.' @('Check file name and path in the Files folder.') $Url.Psadt
Add-Kb 'W60003' 'PSADT v3: administrator rights needed' 'Execute-ProcessAsUser needs administrator rights.' @('Run the app as System.') $Url.Psadt
Add-Kb 'W60008' 'PSADT: toolkit could not be loaded' 'The toolkit module could not be imported or the session could not be opened.' @('Check that the whole toolkit folder is in the package.', 'Check for blocked files (Unblock-File before you build the .intunewin).', 'Check AppLocker or App Control script rules.') $Url.Psadt
Add-Kb 'W60010' 'PSADT: failed before PowerShell started' 'Invoke-AppDeployToolkit.exe failed before it could start PowerShell.' @('Check that the script is next to the EXE in the package.') $Url.Psadt
Add-Kb 'W60011' 'PSADT: PowerShell could not be started' 'Invoke-AppDeployToolkit.exe could not run PowerShell.' @('Check if PowerShell is blocked by policy.') $Url.Psadt
Add-Kb 'W60012' 'PSADT: deferred or prompt timed out' 'The user postponed the installation or the dialog timed out.' @('Add 60012 as Retry in the return codes.', 'For tests close the app first or use silent mode.') $Url.Psadt

# --- WinGet / Microsoft Store (new) -----------------------------------------------------------------------
$script:WingetCodes = @{
    '0x8A150006' = 'Running the installer failed'; '0x8A150008' = 'Downloading the installer failed'
    '0x8A15000F' = 'Data required by the source is missing'; '0x8A150010' = 'No installer fits this system'
    '0x8A150011' = 'The installer hash does not match the manifest'; '0x8A150014' = 'No package found'
    '0x8A150019' = 'Administrator rights are needed'; '0x8A15001B' = 'The Microsoft Store client is blocked by policy'
    '0x8A15001C' = 'The Microsoft Store app is blocked by policy'; '0x8A15001E' = 'Failed to install the Microsoft Store app'
    '0x8A15002B' = 'No applicable update found'; '0x8A15002D' = 'The installer failed the security check'
    '0x8A15002E' = 'The download size does not match'; '0x8A150030' = 'Running the uninstall command failed'
    '0x8A15003A' = 'Blocked by Group Policy'; '0x8A150045' = 'The source could not be opened'
    '0x8A150049' = 'Running the MSI install failed'; '0x8A150056' = 'The installer cannot run from an administrator context'
    '0x8A15005E' = 'The server certificate did not match (check TLS inspection)'; '0x8A150068' = 'A pin prevents the upgrade'
    '0x8A150101' = 'The application is running'; '0x8A150102' = 'Another installation is in progress'
    '0x8A150103' = 'A file is in use'; '0x8A150104' = 'A dependency is missing'; '0x8A150105' = 'No disk space left'
    '0x8A150106' = 'Not enough memory'; '0x8A150107' = 'Internet connectivity is needed'
    '0x8A150108' = 'The application reported an installation error'; '0x8A150109' = 'Restart needed to finish'
    '0x8A15010A' = 'Installation failed, restart and try again'; '0x8A15010C' = 'The installation was cancelled'
    '0x8A15010D' = 'Another version is already installed'; '0x8A15010E' = 'A higher version is already installed'
    '0x8A15010F' = 'Organization policies prevent the installation'; '0x8A150110' = 'Dependencies could not be installed'
    '0x8A150111' = 'The application is in use by another application'; '0x8A150113' = 'The package is not supported by this system'
    '0x8A150115' = 'The installer returned its own custom error'
}

# --- Messages inside a verbose MSI log ("Error 1722..."). Not the same as Windows error codes with the same number.
$script:MsiMessages = @{
    1303 = 'The installer has no permission for a folder'; 1304 = 'A file could not be written'; 1306 = 'A file is in use by another program'; 1307 = 'Not enough disk space'
    1308 = 'A source file is missing'; 1309 = 'A source file could not be opened'; 1310 = 'A target file could not be created'; 1311 = 'A CAB source file is missing'
    1316 = 'The MSI file could not be read'; 1321 = 'The installer has no permission to change a file'; 1327 = 'A drive in the path does not exist'
    1330 = 'A CAB file has an invalid signature'; 1335 = 'A CAB file is corrupt'; 1401 = 'A registry key could not be created'; 1402 = 'A registry key could not be opened'
    1406 = 'A registry value could not be written'; 1500 = 'Another installation is in progress'; 1605 = 'Not enough disk space'; 1606 = 'A network or folder location could not be accessed'
    1609 = 'A user or group in the package does not exist'; 1704 = 'Another installation is suspended'; 1706 = 'The installation source of a product is missing'
    1714 = 'The older version could not be removed'; 1719 = 'The Windows Installer service could not be accessed'; 1720 = 'A script inside the MSI failed'
    1721 = 'A program needed by the MSI could not be started'; 1722 = 'A program started by the MSI failed'; 1723 = 'A DLL inside the MSI could not be run'
    1730 = 'Administrator rights are needed to remove the app'; 1731 = 'The MSI does not match the installed product'; 1904 = 'A DLL could not be registered'
    1920 = 'A service could not be started'; 1921 = 'A service could not be stopped'; 1922 = 'A service could not be deleted'; 1923 = 'A service could not be installed'
    1925 = 'No permission to install for all users'; 1935 = 'A Windows assembly could not be installed'; 1937 = 'The signature of an assembly could not be verified'
    2203 = 'The MSI database could not be opened'; 2738 = 'VBScript is not available for a step of the MSI'; 2739 = 'JScript is not available for a step of the MSI'
}

function Get-MsiMessageInfo {
    param([int]$Code)
    $txt = $script:MsiMessages[$Code]
    [pscustomobject]@{ Code = [int64]$Code; Hex = "MSI$Code"; Win32 = $null; Known = [bool]$txt; Tokens = @("$Code"); Search = "$Code"; Phrase = "Windows Installer MSI Error $Code"; Need = '(?i)windows installer|\bmsi\b|msiexec'
        Display = "MSI message $Code"; Title = $(if ($txt) { $txt } else { "Windows Installer message $Code" }); Why = $(if ($txt) { "$txt." } else { '' }); Fix = @(); Url = $script:Url.MsiText }
}

# --- State codes used by the Intune Management Extension --------------------------------------------------
$script:EnforcementStates = @{
    1000 = 'Success'; 1003 = 'Success (fast notify)'; 1004 = 'Success, but a dependency failed'; 1005 = 'Success, but a dependency does not meet requirements'
    1006 = 'Success, dependency needs a restart'; 1007 = 'Success, dependency is not set to install automatically'; 1011 = 'Success, uninstall needs a restart'
    1012 = 'Success, but the superseded app could not be removed'; 1013 = 'Success, removal of superseded app needs a restart'; 1014 = 'Success, a superseding app was found'
    1015 = 'Success, a superseded app was found'; 1016 = 'Removed by supersedence'; 1017 = 'Success, dependency blocked by managed installer policy'; 1018 = 'Success, removing superseded apps'
    2000 = 'In progress'; 2007 = 'In progress, installing a dependency'; 2008 = 'In progress, restart pending'; 2009 = 'In progress, download complete'
    2010 = 'In progress, removing superseded apps'; 2011 = 'In progress, uninstall needs a restart'; 2012 = 'In progress, waiting for managed installer'
    3000 = 'Requirements not met'; 4000 = 'Unknown'; 5000 = 'Error'; 5003 = 'Error while downloading content'; 5006 = 'Error, app conflict prevents installation'
    5015 = 'Error, managed installer AppLocker policy not applied'; 5999 = 'Error, will retry right away'; 6000 = 'Not attempted'
    6001 = 'Not attempted, a dependency failed'; 6002 = 'Not attempted, restart pending'; 6003 = 'Not attempted, a dependency does not meet requirements'
    6004 = 'Not attempted, automatic install is off'; 6005 = 'Not attempted, a dependency is not set to install automatically'; 6006 = 'Not attempted, app no longer managed'
    6009 = 'Not attempted, the superseded app could not be removed'; 6010 = 'Not attempted, removal of superseded app needs a restart'
    6011 = 'Not attempted, an untargeted superseding app was found'; 6012 = 'Not attempted, dependency blocked by managed installer policy'; 6013 = 'Not attempted, unsupported superseded app'
}
$script:ApplicabilityStates = @{
    0 = 'Applicable'; 1 = 'Requirements not met'; 3 = 'Host platform not applicable'; 1000 = 'Processor architecture does not match'; 1001 = 'Not enough free disk space'
    1002 = 'Windows version is too old'; 1003 = 'Not enough memory'; 1004 = 'Not enough processors'; 1005 = 'CPU speed too low'; 1006 = 'File requirement rule not met'
    1007 = 'Registry requirement rule not met'; 1008 = 'Script requirement rule not met'; 1009 = 'Not targeted and superseding apps not applicable'
    1010 = 'Assignment filter excludes this device'; 1011 = 'Not supported for an unknown reason'; 1012 = 'User app not supported during a device-only check-in'
}
$script:IntentNames = @{ 0 = 'Not assigned directly (dependency or superseded app)'; 1 = 'Available'; 3 = 'Required'; 4 = 'Uninstall' }
$script:MsiStatus = @{
    10 = 'Initialized'; 20 = 'Download in progress'; 25 = 'Waiting to retry the download'; 30 = 'Download failed'; 40 = 'Download complete'
    48 = 'Waiting for a user session'; 50 = 'Installation in progress'; 55 = 'Waiting to retry the installation'; 60 = 'Installation failed'; 70 = 'Installation complete'
}

function Get-ErrorInfo {
    # Accepts decimal (1603, -2147023293) or hex (0x80070643) and returns every useful form plus a plain explanation.
    param([Parameter(Mandatory)]$Code)
    $text = "$Code".Trim()
    [int64]$n = 0
    if ($text -match '^0x([0-9a-fA-F]{1,8})$') { $n = [Convert]::ToInt64($Matches[1], 16) }
    elseif (-not [int64]::TryParse($text, [ref]$n)) { return $null }
    if ($n -gt 2147483647) { $n = $n - 4294967296 }
    $hex = '0x{0:X8}' -f ($n -band [int64]4294967295)

    $win32 = $null
    if ($n -ge 0 -and $n -le 79999) { $win32 = [int]$n }
    elseif ($hex -match '^0x8007([0-9A-F]{4})$') { $win32 = [Convert]::ToInt32($Matches[1], 16) }

    # Search words for articles. "Need" is a word the article must contain, so the same number in another topic is ignored.
    $tokens = New-Object System.Collections.Generic.List[string]
    $need = '(?i)intune|installer|installation|\bmsi|deploy|packag'
    if ($null -eq $win32) { $tokens.Add($hex); $tokens.Add("$n"); $phrase = $hex }
    elseif ($win32 -ge 60000) { $tokens.Add("$win32"); $phrase = "exit code $win32"; $need = '(?i)psappdeploy|psadt|appdeploytoolkit|deploy-application' }
    elseif ($win32 -ge 100) { $tokens.Add("$win32"); $tokens.Add(('0x8007{0:X4}' -f $win32)); $phrase = "exit code $win32" }
    elseif ($n -lt 0) { $tokens.Add($hex); $phrase = $hex }
    else { $tokens.Add("exit code $win32"); $tokens.Add("return code $win32"); $phrase = "exit code $win32"; $need = '(?i)intune|win32 app|psappdeploy|msiexec' }

    $entry = $null
    if ($null -ne $win32 -and $script:Kb.ContainsKey("W$win32")) { $entry = $script:Kb["W$win32"] }
    elseif ($script:Kb.ContainsKey("H$hex")) { $entry = $script:Kb["H$hex"] }
    elseif ($script:WingetCodes.ContainsKey($hex)) {
        $entry = [pscustomobject]@{ Title = "WinGet: $($script:WingetCodes[$hex])"; Why = "The Microsoft Store / WinGet installation reported: $($script:WingetCodes[$hex])."
            Fix = @('Test the same package on the VM: winget install --id <package id> --source msstore', 'Check Microsoft Store and App Installer policies.'); Url = $script:Url.Winget }
    }
    elseif ($null -ne $win32 -and $win32 -ge 69000 -and $win32 -le 69999) {
        $entry = [pscustomobject]@{ Title = 'PSADT: exit code set by the package author'; Why = 'Codes 69000-69999 are reserved for your own exit codes in Invoke-AppDeployToolkit.ps1.'; Fix = @("Search your script for $win32."); Url = $script:Url.Psadt }
    }
    elseif ($null -ne $win32 -and $win32 -ge 70000) {
        $entry = [pscustomobject]@{ Title = 'PSADT: exit code set by an extension'; Why = 'Codes 70000-79999 are reserved for the PSAppDeployToolkit.Extensions module.'; Fix = @("Search your extensions module for $win32."); Url = $script:Url.Psadt }
    }
    $known = [bool]$entry
    if (-not $entry) {
        $msg = ''
        try {
            $arg = if ($null -ne $win32) { [int]$win32 } else { [int]$n }
            $msg = (New-Object System.ComponentModel.Win32Exception $arg).Message
        } catch { $msg = '' }
        if ($msg -match '(?i)^unknown error|^unbekannter fehler|0x[0-9a-f]{6,8}\)?$') { $msg = '' }
        $why = if ($msg) { "Windows describes this code as: $msg" } else { 'Windows has no description for this code. It is most likely a code of the installer itself, so check the vendor documentation.' }
        $title = if ($msg) { $msg.TrimEnd('.') } else { "Unknown code $n, set by the installer itself" }
        $entry = [pscustomobject]@{ Title = $title; Why = $why; Fix = @('Check the installer log findings in this report.', 'Look up the exit code in the vendor documentation.'); Url = $script:Url.System }
    }
    [pscustomobject]@{
        Code = $n; Hex = $hex; Win32 = $win32; Known = $known; Tokens = $tokens.ToArray(); Search = $tokens[0]; Phrase = $phrase; Need = $need
        Display = $(if ($null -ne $win32 -and $n -ge 0) { if ($win32 -le 65535) { "$win32 ($('0x8007{0:X4}' -f $win32))" } else { "$win32" } } elseif ($null -ne $win32) { "$hex ($win32)" } else { $hex })
        Title = $entry.Title; Why = $entry.Why; Fix = @($entry.Fix); Url = $entry.Url
    }
}

# SIG # Begin signature block
# MIIHIQYJKoZIhvcNAQcCoIIHEjCCBw4CAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCB0lJjOhe+4JDea
# Hmzoen0VCwjzRaezWuwk59vyDL7G3qCCBBAwggQMMIICdKADAgECAgh1OupobKt1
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
# BCDL3SO9iZAye44WvQ0u8mZSJRTFQespBLmuc7hIdCFypjANBgkqhkiG9w0BAQEF
# AASCAYBaJFnHQg5FVjWBwT+B1nq2//F7IEp9HDVrLHboOr5E8vPasXIcCtfR1OaP
# nV0MrD8+YPDPvRxCw1R50SBbCnLwosBIEO68ZxsiULUJW363pRAh4N9hx+SLvddM
# xLEVMfIsACdynN/GzI1hm+UA8Z5sUrIYJrtVCTLyakYx0VMJ3NIwngHq7EYASDaU
# HV0N1kI6PwjdyAzrz0IDiM0vJmZCYWDGVA4cs9+SCc4PPyEKaP4efcn4V6Fb9HpC
# QczPbt9RR0M12jHAprgLu8ZKf+AmAGh+2956khY5yiRmjgui50xHpY6xtBtMlmKI
# /uEPYHlVyWFzxdJF3oPMuvNHYByQZpOg/kys9soQvIzrrgodWQABqU3eDq/YjZez
# J4RoksbneJjvZGCCALcQgu5UVXCOp5g4ybFBp56CKqDuk0qr+/zfpwvTA/zNxfHP
# BVGdBxhU1/EVF2aB1zFcCPob1OuzjSwjBLTDZ54fAnt8QGCtaVhkviBBdxu0Ch+q
# Yk7XJEc=
# SIG # End signature block
