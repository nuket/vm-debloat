# SPDX-License-Identifier: MIT
#
# vm-debloat
# Copyright (c) 2026 - 2027 Max Vilimpoc
#
# MIT License
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#
# vm-debloat.ps1 - the Windows 10/11 counterpart of vm-debloat.sh. Removes the
# bundled consumer apps, and switches off services, scheduled tasks and optional
# components that serve hardware or features a VM does not have, while keeping
# Windows Update, Defender, the firewall, networking, OpenSSH, the Store and the
# VirtualBox Guest Additions working.
#
# Design rules:
#   * Everything is named explicitly, group by group. Nothing is matched by a
#     broad wildcard, and nothing you installed yourself is touched.
#   * Services and tasks are disabled, never deleted. What they were set to is
#     written to an undo file, and -Undo puts it back.
#   * A service is left alone if the device it serves is present (a Wi-Fi or
#     Bluetooth adapter passed through from the host, a smart card reader...) or
#     if something else that is running depends on it.
#   * The plan is shown first. If it names anything on the protected lists the
#     script stops before touching the system.
#   * Every run writes its log next to this script.
#
# It is written for Windows PowerShell 5.1, which every Windows 10/11 has; when
# started from PowerShell 7 it re-runs itself in 5.1.

[CmdletBinding()]
param(
    [switch]$List,
    [Alias('n')][switch]$DryRun,
    [Alias('y')][switch]$Yes,
    [string[]]$With = @(),
    [string[]]$Skip = @(),
    [string[]]$Only = @(),
    [switch]$All,
    [string]$Undo = '',
    [Alias('h')][switch]$Help
)

if ($PSVersionTable.PSEdition -eq 'Core') {
    # The Appx and Dism modules only load reliably in Windows PowerShell.
    $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    foreach ($k in $PSBoundParameters.Keys) {
        $v = $PSBoundParameters[$k]
        if ($v -is [switch]) { if ($v) { $relaunch += "-$k" } }
        elseif ($v -is [array]) { if ($v.Count) { $relaunch += "-$k"; $relaunch += ($v -join ',') } }
        elseif ("$v" -ne '') { $relaunch += "-$k"; $relaunch += "$v" }
    }
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @relaunch
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$ScriptDir = Split-Path -Parent $PSCommandPath
$OrigArgs = ($PSBoundParameters.Keys | ForEach-Object { "-$_ $($PSBoundParameters[$_] -join ',')" }) -join ' '

# --------------------------------------------------------------------------
# Groups
# --------------------------------------------------------------------------
# Appx          package names, exact
# Win32         DisplayName of a program in "Apps & features", exact
# Services      service names
# Tasks         'folder|name', name may be * for every task in the folder
# Registry      values to set
# Features      names for Disable-WindowsOptionalFeature
# Capabilities  name prefixes for Remove-WindowsCapability
# Groups with Special = $true also have a step of their own further down.
$GroupOrder = @()
$Groups = @{}

function Add-Group([string]$Name, [string]$Default, [string]$Desc, [hashtable]$Items = @{}) {
    $script:GroupOrder += $Name
    $g = @{ Name = $Name; Default = $Default; Desc = $Desc; Appx = @(); Win32 = @(); Services = @()
            Tasks = @(); Registry = @(); Features = @(); Capabilities = @(); Special = $false }
    foreach ($k in $Items.Keys) { $g[$k] = $Items[$k] }
    $script:Groups[$Name] = $g
}

function Reg([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    @{ Path = $Path; Name = $Name; Value = $Value; Type = $Type }
}

$CDM = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'

# ---- removed by default: no function is lost on a VM ----------------------

Add-Group apps on "Bundled consumer apps (Copilot, Cortana, Mail, Skype, Solitaire, Your Phone...)" @{
    Appx = @(
        'Microsoft.549981C3F5F10', 'Microsoft.BingSearch', 'Microsoft.BingWeather', 'Microsoft.BingNews',
        'Microsoft.GetHelp', 'Microsoft.Getstarted', 'Microsoft.Microsoft3DViewer', 'Microsoft.Print3D',
        'Microsoft.MicrosoftOfficeHub', 'Microsoft.MicrosoftSolitaireCollection',
        'Microsoft.MixedReality.Portal', 'Microsoft.Office.OneNote', 'Microsoft.OutlookForWindows',
        'Microsoft.People', 'Microsoft.SkypeApp', 'Microsoft.Wallet', 'Microsoft.Windows.DevHome',
        'Microsoft.WindowsFeedbackHub', 'Microsoft.WindowsMaps', 'Microsoft.YourPhone',
        'Microsoft.ZuneMusic', 'Microsoft.ZuneVideo', 'microsoft.windowscommunicationsapps',
        'Microsoft.Messaging', 'Microsoft.OneConnect', 'Microsoft.Todos', 'Microsoft.Copilot',
        'Microsoft.PowerAutomateDesktop', 'Microsoft.MicrosoftJournal', 'Microsoft.GamingApp',
        'Clipchamp.Clipchamp', 'MicrosoftTeams', 'MSTeams', 'MicrosoftCorporationII.QuickAssist',
        'MicrosoftCorporationII.MicrosoftFamily'
    )
    Win32 = @('Copilot')
    # Stops Windows from quietly installing "suggested" apps again.
    Registry = @(
        (Reg $CDM 'SilentInstalledAppsEnabled' 0), (Reg $CDM 'PreInstalledAppsEnabled' 0),
        (Reg $CDM 'OemPreInstalledAppsEnabled' 0)
    )
}

Add-Group xbox on "Xbox apps, Game Bar, game recording and the Xbox services" @{
    Appx = @('Microsoft.XboxApp', 'Microsoft.Xbox.TCUI', 'Microsoft.XboxGameOverlay',
             'Microsoft.XboxGamingOverlay', 'Microsoft.XboxIdentityProvider',
             'Microsoft.XboxSpeechToTextOverlay')
    Services = @('XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc')
    Tasks = @('\Microsoft\XblGameSave\|*')
    Registry = @(
        (Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0),
        (Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0),
        (Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0)
    )
}

# Handled specially: uninstalled with its own setup program, and left alone if
# an account is signed in, because folders may be syncing.
Add-Group onedrive on "OneDrive sync client (left alone if an account is signed in)" @{ Special = $true }

Add-Group telemetry on "Telemetry, compatibility appraiser, error reporting, feedback" @{
    Services = @('DiagTrack', 'dmwappushservice', 'diagnosticshub.standardcollector.service',
                 'WerSvc', 'wercplsupport')
    Tasks = @(
        '\Microsoft\Windows\Application Experience\|Microsoft Compatibility Appraiser',
        '\Microsoft\Windows\Application Experience\|ProgramDataUpdater',
        '\Microsoft\Windows\Application Experience\|MareBackup',
        '\Microsoft\Windows\Application Experience\|StartupAppTask',
        '\Microsoft\Windows\Application Experience\|PcaPatchDbTask',
        '\Microsoft\Windows\Customer Experience Improvement Program\|*',
        '\Microsoft\Windows\Feedback\Siuf\|*',
        '\Microsoft\Windows\Flighting\FeatureConfig\|UsageDataFlushing',
        '\Microsoft\Windows\Flighting\FeatureConfig\|UsageDataReporting',
        '\Microsoft\Windows\Windows Error Reporting\|QueueReporting',
        '\Microsoft\Windows\DiskDiagnostic\|Microsoft-Windows-DiskDiagnosticDataCollector',
        '\Microsoft\Windows\Autochk\|Proxy'
    )
    Registry = @(
        (Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0),
        (Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' 'Disabled' 1)
    )
}

Add-Group background on "Prefetching (SysMain), update peer sharing, Edge preloading, benchmark tasks" @{
    Services = @('SysMain', 'PcaSvc', 'MapsBroker')
    Tasks = @(
        '\Microsoft\Windows\Maintenance\|WinSAT',
        '\Microsoft\Windows\Power Efficiency Diagnostics\|AnalyzeSystem',
        '\Microsoft\Windows\Maps\|*'
    )
    Registry = @(
        # 0 = download updates from Microsoft only, no peer-to-peer sharing.
        (Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0),
        # Edge otherwise starts hidden at sign-in and keeps running when closed.
        (Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0),
        (Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0)
    )
}

Add-Group printing on "Print spooler, fax, scanners, XPS (also takes away 'Print to PDF')" @{
    Services = @('Spooler', 'PrintNotify', 'Fax', 'stisvc', 'WiaRpc')
    Tasks = @('\Microsoft\Windows\Printing\|*')
    Features = @('Printing-XPSServices-Features', 'FaxServicesClientPackage')
    Capabilities = @('Print.Fax.Scan', 'XPS.Viewer')
}

Add-Group bluetooth on "Bluetooth services (left alone if an adapter is present)" @{
    Services = @('bthserv', 'BTAGService', 'BthAvctpSvc')
    Tasks = @('\Microsoft\Windows\Bluetooth\|*')
}

Add-Group hardware on "Services for hardware a VM does not have (sensors, biometrics, NFC, mobile broadband...)" @{
    Services = @('WwanSvc', 'WbioSrvc', 'SensorService', 'SensrSvc',
                 'SensorDataService', 'lfsvc', 'PhoneSvc', 'SmsRouter', 'SEMgrSvc', 'SCardSvr',
                 'ScDeviceEnum', 'NaturalAuthentication', 'AJRouter', 'DisplayEnhancementService',
                 'RetailDemo', 'wisvc', 'WMPNetworkSvc')
    Capabilities = @('Hello.Face')
}

Add-Group legacy on "Internet Explorer 11 (and Edge's IE mode), SMB1, PowerShell 2.0, Work Folders" @{
    Features = @('Internet-Explorer-Optional-amd64', 'SMB1Protocol', 'MicrosoftWindowsPowerShellV2Root',
                 'WorkFolders-Client')
    Capabilities = @('Browser.InternetExplorer', 'MathRecognizer', 'App.StepsRecorder')
}

# Handled specially: powercfg /h off. Also ends Fast Startup, so a shutdown is a
# real shutdown and the host can compact the disk image.
Add-Group hibernate on "Hibernation and Fast Startup (deletes hiberfil.sys)" @{ Special = $true }

# Handled specially: superseded Windows components, update downloads, old temp files.
Add-Group cleanup on "Superseded Windows components, update downloads, old temp files" @{ Special = $true }

# ---- opt-in with -With NAME: there is a real trade-off --------------------

Add-Group utilities off "Small bundled utilities (Calculator, Photos, Paint 3D, Camera, Sticky Notes...)" @{
    Appx = @('Microsoft.WindowsCalculator', 'Microsoft.WindowsAlarms', 'Microsoft.WindowsCamera',
             'Microsoft.WindowsSoundRecorder', 'Microsoft.MicrosoftStickyNotes', 'Microsoft.MSPaint',
             'Microsoft.ScreenSketch', 'Microsoft.Windows.Photos')
}

# Opt-in because a USB Wi-Fi adapter may be passed through from the host later.
# With one plugged in right now the services are left alone anyway.
Add-Group wifi off "Wi-Fi and mobile hotspot services (a USB Wi-Fi adapter passed through later will not work)" @{
    Services = @('WlanSvc', 'icssvc')
}

Add-Group indexing off "Windows Search indexer (Start menu still finds apps; file search gets slow)" @{
    Services = @('WSearch')
}

Add-Group effects off "Transparency and window animations, for the user running the script" @{
    Registry = @(
        (Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0),
        (Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 2),
        (Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String')
    )
}

# Handled specially: existing restore points are deleted and cannot come back.
Add-Group restore off "System Restore and its restore points (use VM snapshots instead)" @{
    Tasks = @('\Microsoft\Windows\SystemRestore\|SR')
    Special = $true
}

# Handled specially. Without a page file Windows can only commit as much memory
# as the VM has RAM, and cannot write a crash dump.
Add-Group pagefile off "The page file (give the VM more RAM instead; takes effect after a reboot)" @{ Special = $true }

# --------------------------------------------------------------------------
# Never touched. The plan is rejected if it names any of these.
# --------------------------------------------------------------------------
$ProtectedServices = @(
    'wuauserv', 'UsoSvc', 'BITS', 'WaaSMedicSvc', 'TrustedInstaller', 'CryptSvc',
    'WinDefend', 'MDCoreSvc', 'WdNisSvc', 'Sense', 'SecurityHealthService', 'wscsvc', 'mpssvc', 'BFE',
    'sshd', 'ssh-agent', 'TermService', 'VBoxService',
    'Dhcp', 'Dnscache', 'NlaSvc', 'netprofm', 'nsi', 'LanmanWorkstation', 'LanmanServer',
    'Audiosrv', 'AudioEndpointBuilder', 'Themes', 'TabletInputService', 'CDPSvc',
    'AppXSvc', 'ClipSVC', 'LicenseManager', 'TokenBroker', 'StateRepository',
    'Schedule', 'EventLog', 'Winmgmt', 'W32Time', 'Power', 'ProfSvc', 'PlugPlay', 'RpcSs', 'DcomLaunch'
)
$ProtectedAppx = @(
    'Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp', 'Microsoft.DesktopAppInstaller',
    'Microsoft.Winget.Source', 'Microsoft.WindowsTerminal', 'Microsoft.PowerShell',
    'Microsoft.MicrosoftEdge*', 'Microsoft.Windows.SecHealthUI', 'Microsoft.SecHealthUI',
    'Microsoft.VCLibs*', 'Microsoft.UI.Xaml*', 'Microsoft.NET.Native*', 'Microsoft.WindowsAppRuntime*',
    '*Extension', '*Extensions'
)

# A service is skipped when the kind of device it serves is present.
$DeviceGuard = @{
    WlanSvc = 'wifi'; icssvc = 'wifi'; WwanSvc = 'wwan'
    bthserv = 'bluetooth'; BTAGService = 'bluetooth'; BthAvctpSvc = 'bluetooth'
    WbioSrvc = 'biometric'; NaturalAuthentication = 'biometric'
    SCardSvr = 'smartcard'; ScDeviceEnum = 'smartcard'
    SensorService = 'sensor'; SensrSvc = 'sensor'; SensorDataService = 'sensor'
    stisvc = 'imaging'; WiaRpc = 'imaging'
}

# --------------------------------------------------------------------------
# Arguments
# --------------------------------------------------------------------------
function Show-Usage {
    @"
Usage:
  .\vm-debloat.ps1 -List                show groups and what is present in each
  .\vm-debloat.ps1 -DryRun              show the full plan (no administrator needed)
  .\vm-debloat.ps1                      apply the default groups (asks first)
  .\vm-debloat.ps1 -With indexing,utilities
  .\vm-debloat.ps1 -Skip printing,legacy
  .\vm-debloat.ps1 -Only apps,xbox
  .\vm-debloat.ps1 -Undo .\vm-debloat-<date>-undo.json

Applying needs a PowerShell window opened with "Run as administrator". If
scripts are blocked on this machine, start it like this instead:
  powershell -ExecutionPolicy Bypass -File .\vm-debloat.ps1 -DryRun

Options:
  -DryRun, -n     show the plan, change nothing
  -List           list groups and exit
  -Yes, -y        do not ask for confirmation
  -With GROUPS    add opt-in groups        (comma separated)
  -Skip GROUPS    leave groups alone       (comma separated)
  -Only GROUPS    run just these groups    (comma separated)
  -All            every group, opt-in ones included
  -Undo FILE      put back the services, tasks, settings and Windows features
                  recorded in an undo file

Groups (* = on by default):
"@ | Write-Host
    foreach ($g in $GroupOrder) {
        $star = ' '; if ($Groups[$g].Default -eq 'on') { $star = '*' }
        Write-Host ("  {0} {1,-11} {2}" -f $star, $g, $Groups[$g].Desc)
    }
}

if ($Help) { Show-Usage; exit 0 }

function Expand-Names([string[]]$Names) {
    $out = @()
    foreach ($n in $Names) {
        foreach ($p in ($n -split ',')) {
            $p = $p.Trim()
            if ($p -eq '') { continue }
            if (-not $Groups.ContainsKey($p)) {
                Write-Host "Unknown group: '$p' (try -List)" -ForegroundColor Red
                exit 2
            }
            $out += $p.ToLower()
        }
    }
    , $out
}
$With = Expand-Names $With
$Skip = Expand-Names $Skip
$Only = Expand-Names $Only
if ($All) { $With = $GroupOrder }

function Test-GroupEnabled([string]$g) {
    if ($Skip -contains $g) { return $false }
    if ($Only.Count) { return ($Only -contains $g) }
    return ($Groups[$g].Default -eq 'on' -or $With -contains $g)
}

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
$IsAdmin = (New-Object Security.Principal.WindowsPrincipal(
        [Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

# The administrator window often belongs to a different account than the one
# signed in at the desktop (a standard user who typed an administrator's
# password at the UAC prompt). Per-user settings, OneDrive and temp files are
# then the desktop user's, reached through HKEY_USERS\<SID>.
$MySid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$DesktopUser = "$((Get-CimInstance Win32_ComputerSystem).UserName)"
$DesktopSid = ''
if ($DesktopUser) {
    try { $DesktopSid = (New-Object Security.Principal.NTAccount($DesktopUser)).Translate([Security.Principal.SecurityIdentifier]).Value } catch { }
}
$OtherUser = [bool]($DesktopSid -and $DesktopSid -ne $MySid -and (Test-Path "Registry::HKEY_USERS\$DesktopSid"))

function Resolve-UserPath([string]$Path) {
    if ($OtherUser -and $Path -like 'HKCU:\*') { return "Registry::HKEY_USERS\$DesktopSid\" + $Path.Substring(6) }
    return $Path
}
foreach ($g in $GroupOrder) { foreach ($v in $Groups[$g].Registry) { $v.Path = Resolve-UserPath $v.Path } }

$TempDirs = @("$env:SystemRoot\Temp", $env:TEMP)
if ($OtherUser) {
    $profileDir = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$DesktopSid" -ErrorAction SilentlyContinue
    if ($profileDir.ProfileImagePath) { $TempDirs += Join-Path $profileDir.ProfileImagePath 'AppData\Local\Temp' }
}

$Log = ''
function Say([string]$Text = '') {
    Write-Host $Text
    if ($Log) { Add-Content -LiteralPath $Log -Value $Text -Encoding UTF8 }
}
function Warn([string]$Text) {
    Write-Host "!! $Text" -ForegroundColor Yellow
    if ($Log) { Add-Content -LiteralPath $Log -Value "!! $Text" -Encoding UTF8 }
}

# Prints a list of names as an indented, wrapped paragraph.
function Say-Wrapped([string[]]$Items, [int]$Width = 76) {
    $line = '   '
    foreach ($i in $Items) {
        if ($line.Length + $i.Length + 1 -gt $Width -and $line.Trim() -ne '') { Say $line; $line = '   ' }
        $line += " $i"
    }
    if ($line.Trim() -ne '') { Say $line }
}

function Say-Folded([string]$Text, [string]$Prefix = '', [int]$Width = 78) {
    $line = $Prefix
    foreach ($w in ($Text -split ' ')) {
        if ($line.Length + $w.Length + 1 -gt $Width -and $line -ne $Prefix) { Say $line; $line = ' ' * $Prefix.Length }
        if ($line.Trim() -eq '' -or $line -eq $Prefix) { $line += $w } else { $line += " $w" }
    }
    if ($line.Trim() -ne '') { Say $line }
}

# Runs a console program and puts its output in the log. Returns the exit code.
function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    & $Exe @Arguments 2>&1 | ForEach-Object {
        $l = "$_".TrimEnd()
        if ($l -ne '' -and $l -notmatch '^\[=*\s*[0-9.]+%\s*=*\s*\]') { Say "    $l" }
    }
    return $LASTEXITCODE
}

function Get-RegValue([string]$Path, [string]$Name) {
    try { return (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

function Get-DirSizeMB([string]$Path, [int]$OlderThanHours = 0) {
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $limit = (Get-Date).AddHours(-$OlderThanHours)
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $limit } | Measure-Object Length -Sum).Sum
    return [int]($sum / 1MB)
}

$DeviceCache = @{}
function Test-DevicePresent([string]$Kind) {
    if ($DeviceCache.ContainsKey($Kind)) { return $DeviceCache[$Kind] }
    $found = $false
    try {
        switch ($Kind) {
            'wifi' { $found = [bool](Get-NetAdapter -ErrorAction Stop | Where-Object { $_.PhysicalMediaType -match '802\.11' }) }
            'wwan' { $found = [bool](Get-NetAdapter -ErrorAction Stop | Where-Object { $_.PhysicalMediaType -match 'WWAN|Wireless WAN' }) }
            'bluetooth' { $found = [bool](Get-PnpDevice -PresentOnly -Class Bluetooth -ErrorAction Stop) }
            'biometric' { $found = [bool](Get-PnpDevice -PresentOnly -Class Biometric -ErrorAction Stop) }
            'smartcard' { $found = [bool](Get-PnpDevice -PresentOnly -Class SmartCardReader, SmartCard -ErrorAction Stop) }
            'sensor' { $found = [bool](Get-PnpDevice -PresentOnly -Class Sensor -ErrorAction Stop) }
            'imaging' { $found = [bool](Get-PnpDevice -PresentOnly -Class Image -ErrorAction Stop) }
        }
    } catch { $found = $false }   # Get-PnpDevice reports "nothing found" as an error
    $DeviceCache[$Kind] = $found
    return $found
}

# ---- what is on the system now -------------------------------------------
$ServiceByName = @{}
function Read-Services {
    $script:ServiceByName = @{}
    foreach ($s in (Get-CimInstance Win32_Service)) { $script:ServiceByName[$s.Name] = $s }
}

$AllTasks = @()
function Read-Tasks { $script:AllTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue) }

$AppxNames = @{}        # name -> $true, for every user when elevated
$AppxScope = 'this user'
function Read-Appx {
    $script:AppxNames = @{}
    $pk = $null
    if ($IsAdmin) {
        try { $pk = Get-AppxPackage -AllUsers -ErrorAction Stop; $script:AppxScope = 'all users' } catch { $pk = $null }
    }
    if ($null -eq $pk) { $pk = Get-AppxPackage -ErrorAction SilentlyContinue }
    foreach ($p in $pk) { $script:AppxNames[$p.Name] = $true }
    if ($IsAdmin) {
        try {
            foreach ($p in (Get-AppxProvisionedPackage -Online -ErrorAction Stop)) { $script:AppxNames[$p.DisplayName] = $true }
        } catch { }
    }
}

$FeatureState = $null   # name -> state; $null = could not be read
$CapabilityState = $null
function Read-Features {
    $script:FeatureState = $null; $script:CapabilityState = $null
    if (-not $IsAdmin) { return }
    try {
        $f = @{}
        foreach ($x in (Get-WindowsOptionalFeature -Online -ErrorAction Stop)) { $f[$x.FeatureName] = "$($x.State)" }
        $script:FeatureState = $f
    } catch { }
    try {
        $c = @{}
        foreach ($x in (Get-WindowsCapability -Online -ErrorAction Stop)) { $c[$x.Name] = "$($x.State)" }
        $script:CapabilityState = $c
    } catch { }
}

# Every "Apps & features" entry with that name: machine-wide, this account's
# and the desktop user's.
function Get-UninstallEntry([string]$DisplayName) {
    $roots = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
               'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
               'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*')
    if ($OtherUser) { $roots += "Registry::HKEY_USERS\$DesktopSid\Software\Microsoft\Windows\CurrentVersion\Uninstall\*" }
    @(Get-ItemProperty $roots -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -eq $DisplayName -and $_.UninstallString })
}

# Runs a command as the user signed in at the desktop, through a scheduled task
# that exists only for the duration. No password is needed for a signed-in user.
function Invoke-AsDesktopUser([string]$Exe, [string]$Arguments) {
    $name = "vm-debloat-$PID"
    if ($Arguments) { $action = New-ScheduledTaskAction -Execute $Exe -Argument $Arguments }
    else { $action = New-ScheduledTaskAction -Execute $Exe }
    $principal = New-ScheduledTaskPrincipal -UserId $DesktopUser -LogonType Interactive -RunLevel Limited
    $null = Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Force -ErrorAction Stop
    try {
        Start-ScheduledTask -TaskName $name -ErrorAction Stop
        for ($i = 0; $i -lt 90; $i++) {
            Start-Sleep -Seconds 2
            if ("$((Get-ScheduledTask -TaskName $name).State)" -ne 'Running') { break }
        }
    } finally { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue }
}

# Runs a program's own registered uninstaller, for every entry it has. True if
# none is left afterwards.
function Invoke-Uninstall([string]$DisplayName, [string]$ExtraArgs = '') {
    foreach ($e in (Get-UninstallEntry $DisplayName)) {
        $cmd = $e.UninstallString.Trim()
        if ($cmd -match '^"([^"]+)"\s*(.*)$') { $exe = $Matches[1]; $rest = $Matches[2] }
        elseif ($cmd -match '^(.+?\.exe)\s*(.*)$') { $exe = $Matches[1]; $rest = $Matches[2] }
        else { Warn "$DisplayName`: cannot read its uninstall command: $cmd"; continue }
        $rest = ("$rest $ExtraArgs").Trim()
        try {
            if ($OtherUser -and $e.PSPath -like "*HKEY_USERS\$DesktopSid\*") {
                # A per-user install of the desktop user: only that user can remove it.
                Invoke-AsDesktopUser $exe $rest
            } elseif ($rest) { $null = Start-Process -FilePath $exe -ArgumentList $rest -Wait -PassThru -ErrorAction Stop }
            else { $null = Start-Process -FilePath $exe -Wait -PassThru -ErrorAction Stop }
        } catch { Warn "$DisplayName`: $($_.Exception.Message)" }
    }
    Start-Sleep -Seconds 3
    $left = @(Get-UninstallEntry $DisplayName)
    if ($left.Count) {
        Warn "$DisplayName`: its uninstaller ran but it is still installed ($(($left | ForEach-Object { $_.PSPath -replace '^.*?::', '' -replace '\\Software\\.*$', '' }) -join ', '))."
        return $false
    }
    return $true
}

# --------------------------------------------------------------------------
# What a group would still change
# --------------------------------------------------------------------------
$Warnings = @()
$Notes = @()

function Get-Pending([string]$GroupName) {
    $g = $Groups[$GroupName]
    $r = @{ Appx = @(); Win32 = @(); Services = @(); Tasks = @(); Registry = @(); Features = @()
            Capabilities = @(); Special = @(); Skipped = @() }

    foreach ($n in $g.Appx) { if ($AppxNames.ContainsKey($n)) { $r.Appx += $n } }
    foreach ($n in $g.Win32) { if (@(Get-UninstallEntry $n).Count) { $r.Win32 += $n } }

    foreach ($n in $g.Services) {
        $s = $ServiceByName[$n]
        if (-not $s -or $s.StartMode -eq 'Disabled') { continue }
        $kind = $DeviceGuard[$n]
        if ($kind -and (Test-DevicePresent $kind)) { $r.Skipped += "$n (a $kind device is present)"; continue }
        $r.Services += $n
    }

    foreach ($spec in $g.Tasks) {
        $folder, $name = $spec -split '\|', 2
        foreach ($t in $AllTasks) {
            if ($t.TaskPath -eq $folder -and $t.TaskName -like $name -and "$($t.State)" -ne 'Disabled') {
                $r.Tasks += "$($t.TaskPath)$($t.TaskName)"
            }
        }
    }

    foreach ($v in $g.Registry) {
        $cur = Get-RegValue $v.Path $v.Name
        if ($null -eq $cur -or "$cur" -ne "$($v.Value)") { $r.Registry += $v }
    }

    if ($null -ne $FeatureState) {
        foreach ($n in $g.Features) { if ($FeatureState[$n] -eq 'Enabled') { $r.Features += $n } }
    }
    if ($null -ne $CapabilityState) {
        foreach ($prefix in $g.Capabilities) {
            foreach ($c in $CapabilityState.Keys) {
                if ($c -like "$prefix*" -and $CapabilityState[$c] -eq 'Installed') { $r.Capabilities += $c }
            }
        }
    }

    switch ($GroupName) {
        'onedrive' {
            if (@(Get-UninstallEntry 'Microsoft OneDrive').Count) {
                $signedIn = @()
                $hives = @('HKCU:\Software\Microsoft\OneDrive\Accounts', (Resolve-UserPath 'HKCU:\Software\Microsoft\OneDrive\Accounts')) | Sort-Object -Unique
                foreach ($k in (Get-ChildItem -LiteralPath $hives -ErrorAction SilentlyContinue)) {
                    $mail = (Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue).UserEmail
                    if ($mail) { $signedIn += $mail }
                }
                if ($signedIn.Count) { $r.Skipped += "OneDrive (signed in as $($signedIn -join ', '); sign out first if it should go)" }
                else { $r.Special += 'OneDrive: uninstalled with its own setup program' }
            }
        }
        'hibernate' {
            if ([IO.File]::Exists("$env:SystemDrive\hiberfil.sys")) {
                $mb = 0
                try { $mb = [int]((Get-Item -LiteralPath "$env:SystemDrive\hiberfil.sys" -Force -ErrorAction Stop).Length / 1MB) } catch { }
                $r.Special += "Hibernation: turned off, hiberfil.sys ($mb MB) deleted"
            }
        }
        'cleanup' {
            $rebootPending = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
            $dl = Get-DirSizeMB "$env:SystemRoot\SoftwareDistribution\Download"
            if ($dl -ge 10 -and $rebootPending) { $r.Skipped += "Windows Update downloads ($dl MB; an update is waiting for a reboot)" }
            elseif ($dl -ge 10) { $r.Special += "Windows Update downloads: $dl MB deleted" }
            $tmp = 0
            foreach ($d in $TempDirs) { $tmp += Get-DirSizeMB $d 24 }
            if ($tmp -ge 10) { $r.Special += "Temp files older than a day: about $tmp MB deleted" }
            if ($IsAdmin) {
                Write-Host "Analysing the Windows component store (takes a minute)..."
                $out = (& dism.exe /Online /Cleanup-Image /AnalyzeComponentStore 2>&1 | Out-String)
                # Only an explicit "No" skips it, so a translated DISM still cleans.
                if ($out -notmatch 'Cleanup Recommended\s*:\s*No') {
                    $r.Special += 'Component store: superseded Windows components removed (DISM, takes several minutes)'
                }
            } else {
                $script:Notes += 'cleanup: the Windows component store is only analysed when run as administrator.'
            }
        }
        'restore' {
            $on = (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'RPSessionInterval') -eq 1
            $shadows = 0
            if ($IsAdmin) { $shadows = @(Get-CimInstance Win32_ShadowCopy -ErrorAction SilentlyContinue).Count }
            if ($on) { $r.Special += 'System Restore: turned off' }
            if ($shadows) { $r.Special += "Restore points: $shadows shadow copies deleted (cannot be undone)" }
        }
        'pagefile' {
            $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue)
            if ($pf.Count) {
                $r.Special += "Page file: $(($pf | ForEach-Object { "$($_.Name) ($($_.AllocatedBaseSize) MB)" }) -join ', ') removed at the next reboot"
            }
        }
    }
    return $r
}

function Get-PendingCount($p) {
    return $p.Appx.Count + $p.Win32.Count + $p.Services.Count + $p.Tasks.Count + $p.Registry.Count +
        $p.Features.Count + $p.Capabilities.Count + $p.Special.Count
}

function Read-System {
    Read-Services; Read-Tasks; Read-Appx; Read-Features
}

# --------------------------------------------------------------------------
# -Undo
# --------------------------------------------------------------------------
function Invoke-Undo([string]$File) {
    if (-not (Test-Path -LiteralPath $File)) { Write-Host "No such file: $File" -ForegroundColor Red; exit 2 }
    if (-not $IsAdmin) { Write-Host 'Run this from a PowerShell window opened with "Run as administrator".' -ForegroundColor Red; exit 1 }
    $u = Get-Content -LiteralPath $File -Raw | ConvertFrom-Json
    Say "vm-debloat undo of $File"

    foreach ($s in @($u.Services)) {
        if (-not $s) { continue }
        $mode = 'Manual'; if ($s.StartMode -eq 'Auto') { $mode = 'Automatic' }
        try {
            Set-Service -Name $s.Name -StartupType $mode -ErrorAction Stop
            if ($s.Delayed) { $null = & sc.exe config $s.Name start= delayed-auto }
            Say "  service $($s.Name): $mode"
        } catch { Warn "service $($s.Name): $($_.Exception.Message)" }
    }
    foreach ($t in @($u.Tasks)) {
        if (-not $t) { continue }
        $i = $t.LastIndexOf('\')
        try {
            $null = Enable-ScheduledTask -TaskPath $t.Substring(0, $i + 1) -TaskName $t.Substring($i + 1) -ErrorAction Stop
            Say "  task $t`: enabled"
        } catch { Warn "task $t`: $($_.Exception.Message)" }
    }
    foreach ($v in @($u.Registry)) {
        if (-not $v) { continue }
        try {
            if ($null -eq $v.Old) {
                Remove-ItemProperty -LiteralPath $v.Path -Name $v.Name -ErrorAction Stop
                Say "  $($v.Path)\$($v.Name): removed"
            } else {
                Set-ItemProperty -LiteralPath $v.Path -Name $v.Name -Value $v.Old -Type $v.OldType -ErrorAction Stop
                Say "  $($v.Path)\$($v.Name): $($v.Old)"
            }
        } catch { Warn "$($v.Path)\$($v.Name): $($_.Exception.Message)" }
    }
    foreach ($f in @($u.Features)) {
        if (-not $f) { continue }
        try {
            $null = Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -WarningAction SilentlyContinue -ErrorAction Stop
            Say "  feature $f`: enabled"
        } catch { Warn "feature $f`: $($_.Exception.Message)" }
    }
    foreach ($c in @($u.Capabilities)) {
        if (-not $c) { continue }
        try {
            $null = Add-WindowsCapability -Online -Name $c -ErrorAction Stop
            Say "  capability $c`: installed"
        } catch { Warn "capability $c`: $($_.Exception.Message)" }
    }
    foreach ($s in @($u.Special)) {
        switch ($s) {
            'hibernate' { $null = Invoke-Native 'powercfg.exe' @('/hibernate', 'on'); Say '  hibernation: on' }
            'pagefile' {
                try {
                    Set-CimInstance -InputObject (Get-CimInstance Win32_ComputerSystem) -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
                    Say '  page file: managed by Windows again, after a reboot'
                } catch { Warn "page file: $($_.Exception.Message)" }
            }
            'restore' {
                try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop; Say '  System Restore: on (the old restore points are gone)' }
                catch { Warn "System Restore: $($_.Exception.Message)" }
            }
        }
    }
    $apps = @($u.Appx) + @($u.Win32) | Where-Object { $_ }
    if ($apps) {
        Say
        Say 'Apps are not reinstalled by -Undo. Get the ones you want back from the Microsoft Store:'
        Say-Wrapped $apps
    }
    Say
    Say 'Done. Reboot to start the services again.'
}

# --------------------------------------------------------------------------
# Storage report
# --------------------------------------------------------------------------
# Read-only. As in vm-debloat.sh: freed space only goes back to the host if the
# virtual disk passes TRIM through, and only if the guest does not encrypt it.
function Show-StorageReport {
    Say "Storage under $env:SystemDrive\:"
    $letter = $env:SystemDrive.TrimEnd(':')
    $pd = $null
    try {
        $num = (Get-Partition -DriveLetter $letter -ErrorAction Stop | Select-Object -First 1).DiskNumber
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { "$($_.DeviceId)" -eq "$num" } | Select-Object -First 1
    } catch { }

    if (-not $IsAdmin) {
        Say '    encryption: not checked (needs administrator)'
    } else {
        $ev = $null
        try {
            $ev = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume `
                -Filter "DriveLetter='$env:SystemDrive'" -ErrorAction Stop
        } catch { }
        if ($ev -and $ev.ConversionStatus -ne 0) {
            Say '    encryption: YES (BitLocker / device encryption)'
            $script:Warnings += "$env:SystemDrive is encrypted with BitLocker. TRIM still reaches the host, but zero-filling free space (sdelete -z) to compact the disk image does not work: the host sees only random data. See README, 'VM host: disk encryption and TRIM'."
        } else {
            Say '    encryption: none'
        }
    }

    if (-not $pd) { Say '    TRIM:       could not be checked'; return }
    $notify = (& fsutil.exe behavior query DisableDeleteNotify 2>&1 | Out-String)
    $isVBox = (Get-CimInstance Win32_ComputerSystem).Model -eq 'VirtualBox'
    if ($isVBox -and "$($pd.BusType)" -eq 'NVMe') {
        Say "    TRIM:       NOT passed on by $($pd.FriendlyName): VirtualBox's NVMe controller has no TRIM"
        $script:Warnings += "The virtual disk hangs off VirtualBox's NVMe controller, which does not implement TRIM, so freed space stays allocated in the disk image. The disk has to move to a SATA controller. See README, 'VM host: disk encryption and TRIM'."
    } elseif ("$($pd.MediaType)" -ne 'SSD') {
        Say "    TRIM:       NOT in use: Windows sees $($pd.FriendlyName) as '$($pd.MediaType)', not as an SSD"
        $script:Warnings += "Windows does not see the virtual disk as an SSD, so it never sends TRIM and freed space stays allocated in the disk image. This is a setting of the VM, changed on the host with vm-enable-trim.sh; see README, 'VM host: disk encryption and TRIM'."
    } elseif ($notify -match 'NTFS DisableDeleteNotify\s*=\s*1') {
        Say '    TRIM:       switched off in Windows (DisableDeleteNotify = 1)'
        $script:Warnings += "Windows is set not to send TRIM. Turn it on with: fsutil behavior set DisableDeleteNotify 0"
    } else {
        Say "    TRIM:       in use; Windows sees $($pd.FriendlyName) as an SSD"
    }
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

if ($Undo) {
    $Log = Join-Path $ScriptDir "vm-debloat-$Stamp-undo.log"
    Invoke-Undo $Undo
    Write-Host "Log: $Log"
    exit 0
}

if ($List) {
    Read-System
    foreach ($g in $GroupOrder) {
        Write-Host
        Write-Host ("[{0}] {1}  ({2} by default)" -f $g, $Groups[$g].Desc, $Groups[$g].Default)
        if ($g -eq 'cleanup') { Write-Host '    (measured by -DryRun -Only cleanup)'; continue }
        $p = Get-Pending $g
        $items = @($p.Appx) + @($p.Win32) + @($p.Services | ForEach-Object { "service:$_" }) +
            @($p.Tasks | ForEach-Object { "task:$(Split-Path $_ -Leaf)" }) +
            @($p.Registry | ForEach-Object { "setting:$($_.Name)" }) +
            @($p.Features | ForEach-Object { "feature:$_" }) + @($p.Capabilities | ForEach-Object { "capability:$_" })
        $items = @($items | Where-Object { $_ })
        if ($items.Count) { Say-Wrapped $items }
        foreach ($s in $p.Special) { Write-Host "    $s" }
        foreach ($s in $p.Skipped) { Write-Host "    left alone: $s" }
        if (-not $items.Count -and -not $p.Special.Count -and -not $p.Skipped.Count) { Write-Host '    (nothing left to do)' }
    }
    Write-Host
    if (-not $IsAdmin) {
        Write-Host 'Not running as administrator: apps are listed for this user only, and Windows'
        Write-Host 'features and capabilities are not listed at all.'
    }
    Write-Host 'For the exact effect of one group: .\vm-debloat.ps1 -DryRun -Only GROUP'
    exit 0
}

if (-not $DryRun -and -not $IsAdmin) {
    Write-Host '!! Applying needs a PowerShell window opened with "Run as administrator" (or use -DryRun).' -ForegroundColor Yellow
    exit 1
}

if ($DryRun) { $Log = Join-Path $ScriptDir "vm-debloat-$Stamp-dryrun.log" }
else { $Log = Join-Path $ScriptDir "vm-debloat-$Stamp.log" }
$UndoFile = Join-Path $ScriptDir "vm-debloat-$Stamp-undo.json"
try { Set-Content -LiteralPath $Log -Value $null -Encoding UTF8 -ErrorAction Stop }
catch { Write-Host "Cannot write a log in $ScriptDir; move the script to a writable folder." -ForegroundColor Red; exit 1 }

$os = Get-CimInstance Win32_OperatingSystem
Say "vm-debloat $(Get-Date -Format s)  args: $(if ($OrigArgs) { $OrigArgs } else { '<none>' })"
Say "$($os.Caption) $($os.Version), $([int]($os.TotalVisibleMemorySize / 1024)) MB RAM, administrator: $(if ($IsAdmin) { 'yes' } else { 'no' })"

Read-System
$Active = @($GroupOrder | Where-Object { Test-GroupEnabled $_ })
Say "Groups: $(if ($Active.Count) { $Active -join ' ' } else { '<none>' })"

# ---- plan ------------------------------------------------------------------
$Plan = @{ Appx = @(); Win32 = @(); Services = @(); Tasks = @(); Registry = @(); Features = @()
           Capabilities = @(); Special = @(); Skipped = @(); SpecialGroups = @() }
foreach ($g in $Active) {
    $p = Get-Pending $g
    foreach ($k in 'Appx', 'Win32', 'Services', 'Tasks', 'Registry', 'Features', 'Capabilities', 'Special', 'Skipped') {
        $Plan[$k] += $p[$k]
    }
    if ($p.Special.Count) { $Plan.SpecialGroups += $g }
}
foreach ($k in 'Appx', 'Win32', 'Services', 'Tasks', 'Features', 'Capabilities') {
    $Plan[$k] = @($Plan[$k] | Sort-Object -Unique)
}

# ---- vet -------------------------------------------------------------------
$problems = @()
foreach ($s in $Plan.Services) { if ($ProtectedServices -contains $s) { $problems += "service $s (protected)" } }
foreach ($a in $Plan.Appx) {
    foreach ($pat in $ProtectedAppx) { if ($a -like $pat) { $problems += "app $a (protected)" } }
}
if ($problems.Count) {
    Warn 'Refusing to continue. The plan names:'
    $problems | ForEach-Object { Say "     $_" }
    Say '   Nothing was changed. This is a mistake in the group lists of the script.'
    exit 1
}

# A service that something else, still running and not in the plan, depends on.
$keep = @()
foreach ($s in $Plan.Services) {
    $deps = @()
    try {
        $deps = @((Get-Service -Name $s -ErrorAction Stop).DependentServices |
            Where-Object { $_.Status -eq 'Running' -and $Plan.Services -notcontains $_.Name } | ForEach-Object { $_.Name })
    } catch { }
    if ($deps.Count) { $Plan.Skipped += "$s (needed by running service $($deps -join ', '))" } else { $keep += $s }
}
$Plan.Services = $keep

if ($OtherUser) {
    $Notes += "This window runs as $env:USERNAME, but $DesktopUser is signed in at the desktop. Per-user settings (HKEY_USERS\$DesktopSid) and OneDrive are changed for $DesktopUser."
}
if ($Active -contains 'pagefile' -and ($Plan.Special -match '^Page file')) {
    $Warnings += "Without a page file Windows can commit no more memory than the VM has RAM ($([int]($os.TotalVisibleMemorySize / 1024)) MB): programs fail with 'out of memory' when that is reached, and crash dumps cannot be written."
}

# ---- show the plan ----------------------------------------------------------
if ($Plan.Appx.Count + $Plan.Win32.Count) {
    Say
    Say "Apps removed ($($Plan.Appx.Count + $Plan.Win32.Count), $AppxScope):"
    Say-Wrapped (@($Plan.Appx) + @($Plan.Win32))
}
if ($Plan.Services.Count) {
    Say
    Say "Services stopped and disabled ($($Plan.Services.Count)):"
    $running = @($Plan.Services | Where-Object { $ServiceByName[$_].State -eq 'Running' })
    Say-Wrapped $Plan.Services
    if ($running.Count) { Say "    running now: $($running -join ', ')" }
}
if ($Plan.Tasks.Count) {
    Say
    Say "Scheduled tasks disabled ($($Plan.Tasks.Count)):"
    $Plan.Tasks | ForEach-Object { Say "    $_" }
}
if ($Plan.Registry.Count) {
    Say
    Say "Settings changed ($($Plan.Registry.Count)):"
    $Plan.Registry | ForEach-Object { Say "    $($_.Path)\$($_.Name) = $($_.Value)" }
}
if ($Plan.Features.Count + $Plan.Capabilities.Count) {
    Say
    Say "Windows features removed ($($Plan.Features.Count + $Plan.Capabilities.Count)):"
    Say-Wrapped (@($Plan.Features) + @($Plan.Capabilities))
}
if ($Plan.Special.Count) {
    Say
    Say 'Also:'
    $Plan.Special | ForEach-Object { Say "    $_" }
}
if ($Plan.Skipped.Count) {
    Say
    Say 'Left alone:'
    $Plan.Skipped | ForEach-Object { Say "    $_" }
}
if (-not $IsAdmin) {
    $note = 'Not running as administrator: apps are listed for this user only.'
    $blind = @($Active | Where-Object { $Groups[$_].Features.Count + $Groups[$_].Capabilities.Count })
    if ($blind.Count) { $note += " Windows features and capabilities ($($blind -join ', ')) could not be inspected." }
    $Notes += $note
}

Say
Show-StorageReport

foreach ($n in $Notes) { Say; Say-Folded $n 'NOTE: ' }
foreach ($w in $Warnings) { Say; Say-Folded $w 'WARNING: ' }

$total = $Plan.Appx.Count + $Plan.Win32.Count + $Plan.Services.Count + $Plan.Tasks.Count + $Plan.Registry.Count +
    $Plan.Features.Count + $Plan.Capabilities.Count + $Plan.Special.Count
if ($total -eq 0) {
    Say
    Say 'Nothing to do: nothing in the selected groups is left to remove or switch off.'
    Say "Log: $Log"
    exit 0
}
if ($DryRun) {
    Say
    Say 'Dry run: nothing was changed.'
    Say "Log: $Log"
    exit 0
}

if (-not $Yes) {
    Say
    $answer = Read-Host 'Proceed? [y/N]'
    if ($Log) { Add-Content -LiteralPath $Log -Value "Proceed? [y/N] $answer" -Encoding UTF8 }
    if ($answer -notmatch '^[yY]') { Say 'Aborted; nothing was changed.'; Say "Log: $Log"; exit 0 }
}

# ---- apply -------------------------------------------------------------------
# The undo file is rewritten after every step, so an interrupted run still
# leaves a record of what it changed.
$Done = @{ Created = (Get-Date -Format s); Groups = $Active; Services = @(); Tasks = @(); Registry = @()
           Features = @(); Capabilities = @(); Special = @(); Appx = @(); Win32 = @() }
function Save-Undo { $Done | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $UndoFile -Encoding UTF8 }

$freeBefore = (Get-PSDrive -Name $env:SystemDrive.TrimEnd(':')).Free
$Failed = 0

if ($Plan.Services.Count) {
    Say
    Say '== Services'
    foreach ($n in $Plan.Services) {
        $s = $ServiceByName[$n]
        try {
            Set-Service -Name $n -StartupType Disabled -ErrorAction Stop
            $Done.Services += @{ Name = $n; StartMode = $s.StartMode; Delayed = [bool]$s.DelayedAutoStart }
            $state = 'disabled'
            if ($s.State -eq 'Running') {
                try { Stop-Service -Name $n -Force -ErrorAction Stop; $state = 'stopped and disabled' }
                catch { $state = 'disabled; it keeps running until the next reboot' }
            }
            Say "  $n`: $state"
        } catch { Warn "$n`: $($_.Exception.Message)"; $Failed++ }
    }
    Save-Undo
}

if ($Plan.Tasks.Count) {
    Say
    Say '== Scheduled tasks'
    foreach ($t in $Plan.Tasks) {
        $i = $t.LastIndexOf('\')
        try {
            $null = Disable-ScheduledTask -TaskPath $t.Substring(0, $i + 1) -TaskName $t.Substring($i + 1) -ErrorAction Stop
            $Done.Tasks += $t
            Say "  $t`: disabled"
        } catch { Warn "$t`: $($_.Exception.Message)"; $Failed++ }
    }
    Save-Undo
}

if ($Plan.Registry.Count) {
    Say
    Say '== Settings'
    foreach ($v in $Plan.Registry) {
        try {
            $old = Get-RegValue $v.Path $v.Name
            $oldType = $null
            if ($null -ne $old) { $oldType = "$((Get-Item -LiteralPath $v.Path).GetValueKind($v.Name))" }
            if (-not (Test-Path -LiteralPath $v.Path)) { $null = New-Item -Path $v.Path -Force -ErrorAction Stop }
            Set-ItemProperty -LiteralPath $v.Path -Name $v.Name -Value $v.Value -Type $v.Type -ErrorAction Stop
            $Done.Registry += @{ Path = $v.Path; Name = $v.Name; Old = $old; OldType = $oldType }
            Say "  $($v.Path)\$($v.Name) = $($v.Value)"
        } catch { Warn "$($v.Path)\$($v.Name): $($_.Exception.Message)"; $Failed++ }
    }
    Save-Undo
}

if ($Plan.Appx.Count + $Plan.Win32.Count) {
    Say
    Say '== Apps'
    # Returns nothing on success, else the last error. Removal for all users at
    # once can fail (0x80073D19, "a user was logged off") when one of the
    # accounts that has the app is not signed in; going user by user gets past it.
    function Remove-AppxEverywhere([string]$n) {
        $err = ''
        try {
            foreach ($pv in @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object { $_.DisplayName -eq $n })) {
                $null = Remove-AppxProvisionedPackage -Online -PackageName $pv.PackageName -ErrorAction Stop
            }
        } catch { $err = "image for new users: $($_.Exception.Message)" }
        foreach ($pk in @(Get-AppxPackage -AllUsers -Name $n -ErrorAction SilentlyContinue)) {
            try { Remove-AppxPackage -Package $pk.PackageFullName -AllUsers -ErrorAction Stop }
            catch {
                $err = ($_.Exception.Message -split "`r?`n")[0]
                foreach ($u in @($pk.PackageUserInformation)) {
                    $sid = "$($u.UserSecurityId.Sid)"
                    if (-not $sid) { continue }
                    try { Remove-AppxPackage -Package $pk.PackageFullName -User $sid -ErrorAction Stop } catch { }
                }
            }
        }
        if (@(Get-AppxPackage -AllUsers -Name $n -ErrorAction SilentlyContinue).Count -eq 0 -and $err -notlike 'image*') { return '' }
        if (-not $err) { $err = 'still installed' }
        return $err
    }

    $retry = @()
    foreach ($n in $Plan.Appx) {
        if (Remove-AppxEverywhere $n) { $retry += $n } else { $Done.Appx += $n; Say "  removed: $n" }
    }
    # Second pass: an app cannot go while another one that uses it is installed.
    foreach ($n in $retry) {
        $err = Remove-AppxEverywhere $n
        if ($err) { Warn "$n`: $err"; $Failed++ } else { $Done.Appx += $n; Say "  removed: $n" }
    }
    foreach ($n in $Plan.Win32) {
        # Edge-family installers only run unattended with --force-uninstall.
        if (Invoke-Uninstall $n '--force-uninstall') { $Done.Win32 += $n; Say "  removed: $n" } else { $Failed++ }
    }
    Save-Undo
}

if ($Plan.Features.Count + $Plan.Capabilities.Count) {
    Say
    Say '== Windows features'
    foreach ($f in $Plan.Features) {
        try {
            $null = Disable-WindowsOptionalFeature -Online -FeatureName $f -NoRestart -WarningAction SilentlyContinue -ErrorAction Stop
            $Done.Features += $f
            Say "  removed: $f"
        } catch { Warn "$f`: $($_.Exception.Message)"; $Failed++ }
    }
    foreach ($c in $Plan.Capabilities) {
        try {
            $null = Remove-WindowsCapability -Online -Name $c -ErrorAction Stop
            $Done.Capabilities += $c
            Say "  removed: $c"
        } catch { Warn "$c`: $($_.Exception.Message)"; $Failed++ }
    }
    Save-Undo
}

foreach ($g in $Plan.SpecialGroups) {
    Say
    switch ($g) {
        'onedrive' {
            Say '== OneDrive'
            Get-Process OneDrive -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            if (Invoke-Uninstall 'Microsoft OneDrive') { $Done.Win32 += 'Microsoft OneDrive'; Say '  removed: Microsoft OneDrive (the OneDrive folder and its files are untouched)' }
            else { $Failed++ }
        }
        'hibernate' {
            Say '== Hibernation'
            $rc = Invoke-Native 'powercfg.exe' @('/hibernate', 'off')
            if ($rc -eq 0 -and -not [IO.File]::Exists("$env:SystemDrive\hiberfil.sys")) { $Done.Special += 'hibernate'; Say '  off; hiberfil.sys is gone' }
            else { Warn "powercfg /hibernate off: exit code $rc, hiberfil.sys is still there."; $Failed++ }
        }
        'cleanup' {
            Say '== Cleanup'
            if ($Plan.Special -match '^Windows Update downloads') {
                Get-ChildItem -LiteralPath "$env:SystemRoot\SoftwareDistribution\Download" -Force -ErrorAction SilentlyContinue |
                    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                Say '  Windows Update downloads deleted'
            }
            if ($Plan.Special -match '^Temp files') {
                $limit = (Get-Date).AddHours(-24)
                foreach ($d in $TempDirs) {
                    Get-ChildItem -LiteralPath $d -Recurse -Force -File -ErrorAction SilentlyContinue |
                        Where-Object { $_.LastWriteTime -lt $limit } | Remove-Item -Force -ErrorAction SilentlyContinue
                }
                Say '  old temp files deleted (files in use stay)'
            }
            # DISM refuses (0x800f0806) while feature changes wait for a reboot,
            # and removing features earlier in this run leaves exactly that.
            $pendingOps = ($Done.Features.Count + $Done.Capabilities.Count) -gt 0 -or
                (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
            if (($Plan.Special -match '^Component store') -and $pendingOps) {
                Say '  Component store: not cleaned yet, because Windows feature changes are waiting for a reboot.'
                Say '  After the reboot, run:  .\vm-debloat.ps1 -Only cleanup'
                $CleanupDeferred = $true
            } elseif ($Plan.Special -match '^Component store') {
                Say '  DISM /StartComponentCleanup, this takes several minutes...'
                $rc = Invoke-Native 'dism.exe' @('/Online', '/Cleanup-Image', '/StartComponentCleanup', '/NoRestart')
                if ($rc -ne 0) { Warn "DISM ended with exit code $rc. A pending reboot is the usual reason; reboot and re-run."; $Failed++ }
            }
        }
        'restore' {
            Say '== System Restore'
            try {
                Disable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
                $Done.Special += 'restore'
                Say '  off'
            } catch { Warn "Disable-ComputerRestore: $($_.Exception.Message)"; $Failed++ }
            $null = Invoke-Native 'vssadmin.exe' @('delete', 'shadows', "/for=$env:SystemDrive", '/all', '/quiet')
            $left = @(Get-CimInstance Win32_ShadowCopy -ErrorAction SilentlyContinue).Count
            if ($left) { Warn "$left shadow copies are still there." } else { Say '  no shadow copies left' }
        }
        'pagefile' {
            Say '== Page file'
            try {
                Set-CimInstance -InputObject (Get-CimInstance Win32_ComputerSystem) -Property @{ AutomaticManagedPagefile = $false } -ErrorAction Stop
                Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue | Remove-CimInstance -ErrorAction Stop
                $Done.Special += 'pagefile'
                Say '  no page file is configured; pagefile.sys goes at the next reboot'
            } catch { Warn "page file: $($_.Exception.Message)"; $Failed++ }
        }
    }
    Save-Undo
}

# ---- read the result back rather than trusting the calls ---------------------
Say
Say '== Checking'
Read-System
$left = 0
foreach ($g in $Active) {
    if ($g -eq 'cleanup') { continue }
    $p = Get-Pending $g
    $names = @($p.Appx) + @($p.Win32) + @($p.Services | Where-Object { $Plan.Services -contains $_ }) + @($p.Tasks) +
        @($p.Registry | ForEach-Object { $_.Name }) + @($p.Features) + @($p.Capabilities)
    # A removed feature stays "Enabled" with a pending action until the reboot.
    $names = @($names | Where-Object { $_ -and $Done.Features -notcontains $_ -and $Done.Capabilities -notcontains $_ })
    if ($names.Count) { $left += $names.Count; Warn "[$g] still present: $($names -join ', ')" }
}
if ($left -eq 0 -and $Failed -eq 0) { Say '  Everything in the plan is done.' }

$freeAfter = (Get-PSDrive -Name $env:SystemDrive.TrimEnd(':')).Free
Say
Say ("Free space on {0} {1:N1} GB -> {2:N1} GB" -f $env:SystemDrive, ($freeBefore / 1GB), ($freeAfter / 1GB))
Say
Say 'Done. Reboot when convenient: stopped services and removed features are only fully gone after it.'
if ($CleanupDeferred) { Say 'After the reboot, to clean the Windows component store:  .\vm-debloat.ps1 -Only cleanup' }
Say "To hand the freed space back to the host:  Optimize-Volume -DriveLetter $($env:SystemDrive.TrimEnd(':')) -ReTrim -Verbose"
Say "To put services, tasks and settings back:  .\vm-debloat.ps1 -Undo '$UndoFile'"
Say "Log: $Log"
if ($left -or $Failed) { exit 1 }
