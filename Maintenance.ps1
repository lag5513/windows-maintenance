$ProgressPreference = "Continue"

$CurrentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$Principal = New-Object Security.Principal.WindowsPrincipal($CurrentIdentity)

if (-not $Principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host ""
    Write-Host "Administrator privileges are required for maintenance operations." -ForegroundColor Yellow
    $ElevationConfirmation = Read-Host "Run this script with elevation? (Y/N)"

    if ($ElevationConfirmation -match '^(Y|YES)$') {
        $ScriptPath = $PSCommandPath
        if (-not $ScriptPath) {
            $ScriptPath = $MyInvocation.MyCommand.Path
        }

        try {
            if ($ScriptPath) {
                Start-Process `
                    -FilePath "powershell.exe" `
                    -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`"" `
                    -Verb RunAs `
                    -ErrorAction Stop
            }
            else {
                $ScriptUrl = "https://raw.githubusercontent.com/lag5513/windows-maintenance/main/Maintenance.ps1"
                $ElevatedCommand = "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-Expression (Invoke-RestMethod -Uri '$ScriptUrl' -ErrorAction Stop)"
                $EncodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($ElevatedCommand))

                Write-Host "Re-launching the downloaded script with administrator privileges..." -ForegroundColor Cyan
                Start-Process `
                    -FilePath "powershell.exe" `
                    -ArgumentList "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $EncodedCommand" `
                    -Verb RunAs `
                    -ErrorAction Stop
            }
        }
        catch {
            Write-Host "Elevation was canceled or unavailable: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
    else {
        Write-Host "Elevation canceled." -ForegroundColor Yellow
    }

    exit
}

# ============================================================
# Windows Maintenance Utility
# ============================================================

#$ErrorActionPreference = "Continue"


Write-Host "Configuring PowerShell execution policy..." -ForegroundColor Yellow

try {
    Set-ExecutionPolicy Bypass -Scope Process -Force
    Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction SilentlyContinue
}
catch {
    Write-Warning "Unable to modify execution policy."
}

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ============================================================
# FUNCTIONS
# ============================================================

function Invoke-SystemRepair {

    Write-Host ""
    Write-Host "===== SYSTEM REPAIR =====" -ForegroundColor Cyan

    Write-Host "[1/4] Running SFC Scan..." -ForegroundColor Yellow
    Start-Process cmd.exe `
    -ArgumentList '/c sfc /scannow' `
    -Wait `
    -NoNewWindow

    Write-Host ""
    Write-Host "[2/4] Running DISM CheckHealth..." -ForegroundColor Yellow

    & DISM.exe `
        /Online `
        /Cleanup-Image `
        /CheckHealth 2>&1 |
        Tee-Object -Variable CheckHealthOutput |
        Out-Host

    $CheckHealthText = $CheckHealthOutput | Out-String
    $CorruptionDetected = $CheckHealthText -match "repairable"
    
    if ($CorruptionDetected) {
    
        Write-Host ""
        Write-Host "[3/4] Component Store Corruption Detected" -ForegroundColor Yellow
    
        Start-Process cmd.exe `
        -ArgumentList '/c DISM /Online /Cleanup-Image /RestoreHealth' `
        -Wait `
        -NoNewWindow
    
        Write-Host ""
        Write-Host "[4/4] Running Validation SFC..." -ForegroundColor Yellow
    
        Start-Process cmd.exe `
        -ArgumentList '/c sfc /scannow' `
        -Wait `
        -NoNewWindow
    
        return "Corruption Repaired"
    }
    
    Write-Host "No corruption detected." -ForegroundColor Green
    return "No Corruption Detected"
}

function Reset-PrintSpooler {

    Write-Host ""
    Write-Host "===== PRINT SPOOLER RESET =====" -ForegroundColor Cyan

    try {

        Write-Host "Stopping Spooler Service..." -ForegroundColor Yellow

        Stop-Service Spooler -Force -ErrorAction Stop

        Start-Sleep 3

        Write-Host "Clearing Print Queue..." -ForegroundColor Yellow

        $SpoolPath = "$env:SystemRoot\System32\spool\PRINTERS"

        if (Test-Path $SpoolPath) {

            Get-ChildItem $SpoolPath -Force -ErrorAction SilentlyContinue |
                Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
        }

        Write-Host "Starting Spooler Service..." -ForegroundColor Yellow

        Start-Service Spooler -ErrorAction Stop

        Start-Sleep 2

        if ((Get-Service Spooler).Status -eq "Running") {

            Write-Host "Print Spooler Reset Successful" -ForegroundColor Green
            return $true
        }

        return $false
    }
    catch {

        Write-Host $_.Exception.Message -ForegroundColor Red
        return $false
    }
}

function Remove-WindowsUpdateBackupFolders {

    $BackupLocations = @(
        @{
            Parent = $env:SystemRoot
            Pattern = '^SoftwareDistribution\.bak\d*$'
        },
        @{
            Parent = Join-Path $env:SystemRoot "System32"
            Pattern = '^catroot2\.bak\d*$'
        }
    )

    foreach ($Location in $BackupLocations) {
        try {
            $BackupFolders = @(
                Get-ChildItem `
                    -LiteralPath $Location.Parent `
                    -Directory `
                    -Force `
                    -ErrorAction Stop |
                    Where-Object { $_.Name -match $Location.Pattern }
            )

            foreach ($BackupFolder in $BackupFolders) {
                Remove-Item -LiteralPath $BackupFolder.FullName -Recurse -Force -ErrorAction Stop
                Write-Host "Removed Windows Update backup folder: $($BackupFolder.FullName)" -ForegroundColor Green
            }
        }
        catch {
            Write-Host "Unable to clean Windows Update backup folders in '$($Location.Parent)': $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

function Import-PSWindowsUpdateModule {

    $MinimumNuGetVersion = [version]"2.8.5.201"
    $ConfirmPreference = "None"

    if (-not (Get-PSRepository -Name PSGallery -ErrorAction SilentlyContinue)) {
        Register-PSRepository `
            -Default `
            -ErrorAction Stop
    }

    Set-PSRepository `
        -Name PSGallery `
        -InstallationPolicy Trusted `
        -ErrorAction Stop

    $NuGetProvider = Get-PackageProvider `
        -Name NuGet `
        -ListAvailable `
        -ErrorAction SilentlyContinue |
        Where-Object { $_.Version -ge $MinimumNuGetVersion } |
        Sort-Object Version -Descending |
        Select-Object -First 1

    if (-not $NuGetProvider) {
        Write-Host "Installing NuGet provider..." -ForegroundColor Yellow

        Install-PackageProvider `
            -Name NuGet `
            -MinimumVersion $MinimumNuGetVersion `
            -Force `
            -ForceBootstrap `
            -Scope AllUsers `
            -Confirm:$false `
            -ErrorAction Stop

        $NuGetProvider = Get-PackageProvider `
            -Name NuGet `
            -ListAvailable `
            -ErrorAction SilentlyContinue |
            Where-Object { $_.Version -ge $MinimumNuGetVersion } |
            Sort-Object Version -Descending |
            Select-Object -First 1

        if (-not $NuGetProvider) {
            throw "NuGet provider was not installed or could not be detected."
        }
    }

    Import-PackageProvider `
        -Name NuGet `
        -MinimumVersion $MinimumNuGetVersion `
        -Force `
        -ErrorAction Stop |
        Out-Null

    Write-Host "NuGet provider ready." -ForegroundColor Green

    if (-not (Get-Module -ListAvailable -Name PSWindowsUpdate)) {
        Install-Module `
            -Name PSWindowsUpdate `
            -Repository PSGallery `
            -Scope AllUsers `
            -Force `
            -AllowClobber `
            -Confirm:$false `
            -ErrorAction Stop
    }

    $ModulePath = Get-Module `
        -ListAvailable `
        -Name PSWindowsUpdate |
        Sort-Object Version -Descending |
        Select-Object -First 1

    if (-not $ModulePath) {
        throw "PSWindowsUpdate module not found."
    }

    Unblock-File `
        -Path $ModulePath.Path `
        -ErrorAction SilentlyContinue

    Import-Module `
        $ModulePath.Path `
        -Force `
        -DisableNameChecking `
        -ErrorAction Stop
}

function Invoke-WindowsUpdateComponentReset {

    Write-Host ""
    Write-Host "===== RESET WINDOWS UPDATE COMPONENTS =====" -ForegroundColor Cyan

    try {
        Import-PSWindowsUpdateModule

        if (-not (Get-Command Reset-WUComponents -ErrorAction SilentlyContinue)) {
            throw "Reset-WUComponents is not available in the installed PSWindowsUpdate module."
        }

        Reset-WUComponents -Verbose -ErrorAction Stop | Out-Host
        Write-Host "Windows Update components reset successfully." -ForegroundColor Green
        return $true
    }
    catch {
        Write-Host "Unable to reset Windows Update components: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Invoke-WindowsUpdates {

    Write-Host ""
    Write-Host "===== WINDOWS UPDATES =====" -ForegroundColor Cyan

    try {

        Import-PSWindowsUpdateModule

        Write-Host "Installing Windows updates..." -ForegroundColor Yellow
        Install-WindowsUpdate `
            -AcceptAll `
            -IgnoreReboot `
            -Confirm:$false `
            -Verbose `
            -ErrorAction Stop
    }
    catch {

        Write-Host $_.Exception.Message -ForegroundColor Red
        return
    }
    finally {
        Remove-WindowsUpdateBackupFolders
    }
}

function Invoke-ApplicationUpdates {

    Write-Host ""
    Write-Host "===== APPLICATION UPDATES =====" -ForegroundColor Cyan

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {

        Write-Host "Winget Not Installed" -ForegroundColor Red
        return 
    }

    try {

        winget source update

        winget upgrade `
            --all `
            --silent `
            --accept-source-agreements `
            --accept-package-agreements `
            --disable-interactivity

        Write-Host "Application Updates Completed" -ForegroundColor Green
    }
    catch {

        Write-Host $_.Exception.Message -ForegroundColor Red
    }
}

function Install-ScreenConnect {

    $DownloadUrl = "https://rmmus-NationalNetworksLLC.screenconnect.com/Bin/ScreenConnect.ClientSetup.msi?e=Access&y=Guest"
    $DownloadPath = Join-Path $env:TEMP ("ScreenConnect.ClientSetup-{0}.msi" -f [guid]::NewGuid().ToString("N"))

    try {
        Write-Host "Starting ScreenConnect download..." -ForegroundColor Cyan
        Invoke-WebRequest -Uri $DownloadUrl -OutFile $DownloadPath -UseBasicParsing -ErrorAction Stop

        if (-not (Test-Path $DownloadPath) -or (Get-Item $DownloadPath).Length -eq 0) {
            throw "The ScreenConnect installer download is missing or empty."
        }

        Write-Host "Download completed successfully." -ForegroundColor Green
        Write-Host "Installing ScreenConnect..." -ForegroundColor Cyan

        $InstallProcess = Start-Process `
            -FilePath "msiexec.exe" `
            -ArgumentList "/i `"$DownloadPath`" /qn /norestart" `
            -Wait `
            -PassThru `
            -ErrorAction Stop

        if ($InstallProcess.ExitCode -eq 0) {
            Write-Host "ScreenConnect installation completed successfully." -ForegroundColor Green
            return "Completed"
        }
        elseif ($InstallProcess.ExitCode -eq 3010) {
            Write-Host "ScreenConnect installed successfully; a restart is required." -ForegroundColor Yellow
            return "Completed - Restart Required"
        }

        Write-Host "ScreenConnect installation failed with Exit Code: $($InstallProcess.ExitCode)" -ForegroundColor Red
        return "Failed - Exit Code $($InstallProcess.ExitCode)"
    }
    catch {
        Write-Host "ScreenConnect installation failed: $($_.Exception.Message)" -ForegroundColor Red
        return "Failed"
    }
    finally {
        if (Test-Path $DownloadPath) {
            try {
                Remove-Item -Path $DownloadPath -Force -ErrorAction Stop
            }
            catch {
                Write-Warning "Unable to remove the downloaded installer at $DownloadPath`: $($_.Exception.Message)"
            }
        }
    }
}

function Uninstall-ScreenConnect {

    $WmicCommand = Get-Command wmic.exe -ErrorAction SilentlyContinue
    if (-not $WmicCommand) {
        Write-Host "WMIC is not available on this computer." -ForegroundColor Red
        return "Failed - WMIC Not Available"
    }

    $Confirmation = Read-Host "Uninstall ScreenConnect? (Y/N)"
    if ($Confirmation -notmatch '^(Y|YES)$') {
        Write-Host "ScreenConnect uninstall canceled." -ForegroundColor Yellow
        return "Cancelled"
    }

    Write-Host "Uninstalling ScreenConnect..." -ForegroundColor Cyan
    $WmicOutput = @(& $WmicCommand.Source product where "name like '%ScreenConnect%'" call uninstall 2>&1)
    $WmicExitCode = $LASTEXITCODE
    $WmicOutput | ForEach-Object { Write-Host $_ }

    if ($WmicExitCode -ne 0) {
        Write-Host "ScreenConnect uninstall failed (WMIC exit code $WmicExitCode)." -ForegroundColor Red
        return "Failed - Exit Code $WmicExitCode"
    }
    if ($WmicOutput -match 'No Instance\(s\) Available') {
        Write-Host "No ScreenConnect product was found." -ForegroundColor Yellow
        return "Not Installed"
    }
    if ($WmicOutput -match 'ReturnValue\s*=\s*0') {
        Write-Host "ScreenConnect uninstall completed successfully." -ForegroundColor Green
        return "Completed"
    }

    Write-Host "WMIC did not confirm whether ScreenConnect was uninstalled." -ForegroundColor Yellow
    return "Unconfirmed"
}

function Install-Software {

    Write-Host ""
    Write-Host "===== INSTALL SOFTWARE =====" -ForegroundColor Cyan

    do {
        Write-Host ""
        Write-Host " 1. Microsoft Office" -ForegroundColor Yellow
        Write-Host " 2. Adobe Acrobat Reader" -ForegroundColor Yellow
        Write-Host " 3. Install Both" -ForegroundColor Yellow
        Write-Host " 4. Install ScreenConnect" -ForegroundColor Yellow
        Write-Host " 5. Uninstall ScreenConnect" -ForegroundColor Yellow
        Write-Host " 0. Back" -ForegroundColor Yellow

        $InstallSelection = (Read-Host "Select software to install").Trim()
        Clear-Host

        switch ($InstallSelection) {
            "1" {
                $Packages = @(
                    [PSCustomObject]@{ Name = "Microsoft Office"; Id = "Microsoft.Office" }
                )
            }
            "2" {
                $Packages = @(
                    [PSCustomObject]@{ Name = "Adobe Acrobat Reader"; Id = "Adobe.Acrobat.Reader.64-bit" }
                )
            }
            "3" {
                $Packages = @(
                    [PSCustomObject]@{ Name = "Microsoft Office"; Id = "Microsoft.Office" }
                    [PSCustomObject]@{ Name = "Adobe Acrobat Reader"; Id = "Adobe.Acrobat.Reader.64-bit" }
                )
            }
            "4" {
                return Install-ScreenConnect
            }
            "5" {
                return Uninstall-ScreenConnect
            }
            "0" {
                return "Cancelled"
            }
            default {
                Write-Host "Invalid install option." -ForegroundColor Red
                continue
            }
        }

        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
            Write-Host "Winget is not installed. Install App Installer from Microsoft Store, then try again." -ForegroundColor Red
            return "Failed - Winget Not Installed"
        }

        $AllSucceeded = $true

        foreach ($Package in $Packages) {
            Write-Host ""
            Write-Host "Installing $($Package.Name)... " -ForegroundColor Yellow

            winget install `
                --id $Package.Id `
                --exact `
                --silent `
                --accept-source-agreements `
                --accept-package-agreements `
                --disable-interactivity

            if ($LASTEXITCODE -ne 0) {
                $AllSucceeded = $false
                Write-Host "$($Package.Name) installation failed (exit code $LASTEXITCODE)." -ForegroundColor Red
            }
            else {
                Write-Host "$($Package.Name) installation completed." -ForegroundColor Green
            }
        }

        Read-Host "Press Enter to continue"
        if ($AllSucceeded) {
            return "Completed"
        }
        return "Completed with Errors"
    } while ($true)
}

function Get-RebootStatus {

    try {

        if (Get-Command Get-WURebootStatus -ErrorAction SilentlyContinue) {

            return (Get-WURebootStatus -Silent)
        }

        $Keys = @(
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending",
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired"
        )

        foreach ($Key in $Keys) {

            if (Test-Path $Key) {
                return $true
            }
        }

        return $false
    }
    catch {
        return $false
    }
}

function Repair-SystemClock {

    Write-Host ""
    Write-Host "===== SYSTEM CLOCK REPAIR =====" -ForegroundColor Cyan
    Write-Host ""

    try {

        $CurrentSource = (w32tm /query /source 2>&1)

        Write-Host "Current Time Source:" -ForegroundColor Yellow
        Write-Host "   $CurrentSource" -ForegroundColor Green
        Write-Host ""

        $Proceed = Read-Host "Do you want to repair Windows Time Service? (Y/N)"

        if ($Proceed -notmatch '^(Y|y)$') {

            Write-Host "Clock repair cancelled." -ForegroundColor Yellow
            return $false
        }

        $DomainJoined = (Get-CimInstance Win32_ComputerSystem).PartOfDomain

        Write-Host ""
        Write-Host "Restarting Windows Time Service..." -ForegroundColor Yellow

        Stop-Service w32time -Force -ErrorAction SilentlyContinue

        w32tm /unregister | Out-Null
        w32tm /register | Out-Null

        Start-Service w32time

        if ($DomainJoined) {

            Write-Host ""
            Write-Host "Domain-joined computer detected." -ForegroundColor Cyan
            Write-Host "Configuring domain hierarchy synchronization..." -ForegroundColor Yellow

            w32tm /config /syncfromflags:domhier
            w32tm /config /update

        }
        else {

            Write-Host ""
            Write-Host "Standalone computer detected." -ForegroundColor Cyan
            Write-Host "Configuring public NTP servers..." -ForegroundColor Yellow

            w32tm /config /manualpeerlist:"0.pool.ntp.org,1.pool.ntp.org" | Out-Null
            w32tm /config /syncfromflags:manual | Out-Null
            w32tm /config /update | Out-Null
        }

        Write-Host ""
        Write-Host "Forcing time synchronization..." -ForegroundColor Yellow

        w32tm /resync

        Start-Sleep -Seconds 3

        Write-Host ""
        Write-Host "Updated Time Source:" -ForegroundColor Yellow

        w32tm /query /source

        Write-Host ""
        Write-Host "Clock repair completed successfully." -ForegroundColor Green

        return $true
    }
    catch {

        Write-Host ""
        Write-Host $_.Exception.Message -ForegroundColor Red

        return $false
    }
}

function Test-DiskHealth {

    Write-Host ""
    Write-Host "===== DISK HEALTH CHECK =====" -ForegroundColor Cyan

    $IssuesFound = $false
    $CheckFailed = $false
    $FailedDisks = @()

    try {
        $PhysicalDisks = @(Get-PhysicalDisk -ErrorAction Stop)

        if ($PhysicalDisks.Count -gt 0) {
            Write-Host "Physical disk status:" -ForegroundColor Yellow

            foreach ($Disk in $PhysicalDisks) {
                $OperationalStatus = @($Disk.OperationalStatus) -join ", "
                Write-Host ("  {0}: Health={1}; Operational={2}" -f $Disk.FriendlyName, $Disk.HealthStatus, $OperationalStatus)

                if ($Disk.HealthStatus -in @("Warning", "Unhealthy") -or
                    $OperationalStatus -match "Degraded|Lost Communication|Failed") {
                    $FailedDisks += [PSCustomObject]@{
                        Name = if ($Disk.FriendlyName) { $Disk.FriendlyName } else { "Unknown disk" }
                        Size = $Disk.Size
                    }
                    $IssuesFound = $true
                }
            }
        }
        else {
            Write-Host "No physical disks were reported by Windows Storage Management." -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host "Unable to query physical disk status: $($_.Exception.Message)" -ForegroundColor Red
        $CheckFailed = $true
    }

    if ($FailedDisks.Count -gt 0) {
        $RunChkdsk = Read-Host "A disk health issue was detected. Run CHKDSK /scan on NTFS volumes? (Y/N)"

        if ($RunChkdsk -match '^(Y|YES)$') {
            try {
                $Volumes = @(
                    Get-Volume -ErrorAction Stop |
                        Where-Object { $_.DriveLetter -and $_.FileSystem -eq "NTFS" }
                )

                if ($Volumes.Count -eq 0) {
                    Write-Host "No drive-letter NTFS volumes found for an online file-system scan." -ForegroundColor Yellow
                    $CheckFailed = $true
                }

                foreach ($Volume in $Volumes) {
                    $Drive = "$($Volume.DriveLetter):"
                    $VolumeName = if ($Volume.FileSystemLabel) { $Volume.FileSystemLabel } else { "Unlabeled volume" }
                    Write-Host ""
                    Write-Host "Scanning $Drive ($VolumeName) with CHKDSK..." -ForegroundColor Yellow

                    try {
                        & chkdsk.exe $Drive /scan 2>&1 | Out-Host

                        if ($LASTEXITCODE -ne 0) {
                            Write-Host "CHKDSK reported a problem on $Drive ($VolumeName; exit code $LASTEXITCODE)." -ForegroundColor Red
                            $IssuesFound = $true
                        }
                    }
                    catch {
                        Write-Host "Unable to scan $Drive ($VolumeName): $($_.Exception.Message)" -ForegroundColor Red
                        $CheckFailed = $true
                    }
                }
            }
            catch {
                Write-Host "Unable to enumerate volumes: $($_.Exception.Message)" -ForegroundColor Red
                $CheckFailed = $true
            }
        }
        else {
            Write-Host "CHKDSK scan skipped." -ForegroundColor Yellow
        }
    }

    if ($IssuesFound) {
        return [PSCustomObject]@{
            Status = "Issues Found"
            FailedDisks = @($FailedDisks)
        }
    }

    if ($CheckFailed) {
        return [PSCustomObject]@{
            Status = "Check Incomplete"
            FailedDisks = @($FailedDisks)
        }
    }

    Write-Host "Disk health check completed." -ForegroundColor Green
    return [PSCustomObject]@{
        Status = "Healthy"
        FailedDisks = @($FailedDisks)
    }
}

function Get-PageFileStatus {

    Write-Host ""
    Write-Host "===== PAGE FILE CHECK =====" -ForegroundColor Cyan

    try {
        $ComputerSystem = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $PageFiles = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)

        Write-Host ("Automatically managed: {0}" -f $ComputerSystem.AutomaticManagedPagefile)

        if ($PageFiles.Count -eq 0) {
            Write-Host "Windows did not report an active page file." -ForegroundColor Yellow
            return "Not Active"
        }

        foreach ($PageFile in $PageFiles) {
            Write-Host ("Page file: {0}" -f $PageFile.Name) -ForegroundColor Yellow
            Write-Host ("  Allocated: {0} MB" -f $PageFile.AllocatedBaseSize)
            Write-Host ("  In use:    {0} MB" -f $PageFile.CurrentUsage)
            Write-Host ("  Peak use:  {0} MB" -f $PageFile.PeakUsage)
            Write-Host ("  Temporary: {0}" -f $PageFile.TempPageFile)
        }

        return "Active"
    }
    catch {
        Write-Host "Unable to query page file status: $($_.Exception.Message)" -ForegroundColor Red
        return "Check Failed"
    }
}

function Set-RecommendedPageFileSize {

    Write-Host ""
    Write-Host "===== INCREASE PAGE FILE SIZE =====" -ForegroundColor Cyan

    try {
        $ComputerSystem = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $InstalledMemoryMB = [Math]::Ceiling($ComputerSystem.TotalPhysicalMemory / 1MB)

        if ($InstalledMemoryMB -le 0) {
            throw "Windows did not report a valid installed memory size."
        }

        $InitialSizeMB = [long]($InstalledMemoryMB * 2)
        $MaximumSizeMB = [long]($InstalledMemoryMB * 3)

        if ($MaximumSizeMB -gt [uint32]::MaxValue) {
            throw "The recommended page file size is outside the range Windows can configure."
        }

        $PageFileSettings = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction Stop)

        if ($PageFileSettings.Count -gt 1) {
            throw "Multiple page file locations are configured. This option will not change them automatically."
        }

        if ($PageFileSettings.Count -eq 1) {
            $PageFilePath = $PageFileSettings[0].Name
        }
        else {
            $PageFilePath = Join-Path $env:SystemDrive "pagefile.sys"
        }

        Write-Host ("Installed RAM: {0:N0} MB" -f $InstalledMemoryMB)
        Write-Host ("Recommended initial size: {0:N0} MB (2x RAM)" -f $InitialSizeMB)
        Write-Host ("Recommended maximum size: {0:N0} MB (3x RAM)" -f $MaximumSizeMB)
        Write-Host ("Page file location: {0}" -f $PageFilePath)

        if ($ComputerSystem.AutomaticManagedPagefile) {
            Write-Host "Applying this size will turn off automatic page file management." -ForegroundColor Yellow
        }

        $Proceed = Read-Host "Apply these settings? A restart will be required (Y/N)"
        if ($Proceed -notmatch '^(Y|y)$') {
            Write-Host "Page file change cancelled." -ForegroundColor Yellow
            return "Cancelled"
        }

        $PreviousAutomaticManagement = [bool]$ComputerSystem.AutomaticManagedPagefile
        $PreviousPageFileSetting = if ($PageFileSettings.Count -eq 1) {
            $PageFileSettings[0]
        }
        else {
            $null
        }
        $PreviousInitialSizeMB = if ($PreviousPageFileSetting) {
            $PreviousPageFileSetting.InitialSize
        }
        else {
            $null
        }
        $PreviousMaximumSizeMB = if ($PreviousPageFileSetting) {
            $PreviousPageFileSetting.MaximumSize
        }
        else {
            $null
        }
        $PageFileSetting = $null

        try {
            if ($PreviousAutomaticManagement) {
                Set-CimInstance `
                    -InputObject $ComputerSystem `
                    -Property @{ AutomaticManagedPagefile = $false } `
                    -ErrorAction Stop |
                    Out-Null
            }

            if ($PreviousPageFileSetting) {
                $PageFileSetting = Set-CimInstance `
                    -InputObject $PreviousPageFileSetting `
                    -Property @{
                        InitialSize = $InitialSizeMB
                        MaximumSize = $MaximumSizeMB
                    } `
                    -ErrorAction Stop
            }
            else {
                $PageFileSetting = New-CimInstance `
                    -ClassName Win32_PageFileSetting `
                    -Property @{
                        Name = $PageFilePath
                        InitialSize = $InitialSizeMB
                        MaximumSize = $MaximumSizeMB
                    } `
                    -ErrorAction Stop
            }

            $VerifiedSetting = Get-CimInstance `
                -ClassName Win32_PageFileSetting `
                -ErrorAction Stop |
                Where-Object { $_.Name -eq $PageFilePath }

            if (-not $VerifiedSetting -or
                $VerifiedSetting.InitialSize -ne $InitialSizeMB -or
                $VerifiedSetting.MaximumSize -ne $MaximumSizeMB) {
                throw "Windows did not report the requested page file settings after the change."
            }
        }
        catch {
            if ($PreviousPageFileSetting) {
                try {
                    Set-CimInstance `
                        -InputObject $PreviousPageFileSetting `
                        -Property @{
                            InitialSize = $PreviousInitialSizeMB
                            MaximumSize = $PreviousMaximumSizeMB
                        } `
                        -ErrorAction Stop |
                        Out-Null
                }
                catch {
                    Write-Host "WARNING: Failed to restore the previous page file size: $($_.Exception.Message)" -ForegroundColor Red
                }
            }
            elseif ($PageFileSetting) {
                try {
                    Remove-CimInstance -InputObject $PageFileSetting -ErrorAction Stop
                }
                catch {
                    Write-Host "WARNING: Failed to remove the new page file setting: $($_.Exception.Message)" -ForegroundColor Red
                }
            }

            if ($PreviousAutomaticManagement) {
                try {
                    Set-CimInstance `
                        -InputObject $ComputerSystem `
                        -Property @{ AutomaticManagedPagefile = $true } `
                        -ErrorAction Stop |
                        Out-Null
                }
                catch {
                    Write-Host "WARNING: Failed to restore automatic page file management: $($_.Exception.Message)" -ForegroundColor Red
                }
            }

            throw
        }

        Write-Host "Page file size updated. Restart Windows for the change to take effect." -ForegroundColor Green
        return "Updated - Restart Required"
    }
    catch {
        Write-Host "Unable to update page file size: $($_.Exception.Message)" -ForegroundColor Red
        return "Update Failed"
    }
}

function Invoke-PageFileManagement {

    $CurrentStatus = Get-PageFileStatus
    if ($CurrentStatus -eq "Check Failed") {
        return "Check Failed"
    }

    $ChangeStatus = Set-RecommendedPageFileSize
    return "Check: $CurrentStatus; Size change: $ChangeStatus"
}

# ============================================================
# MENU
# ============================================================

do {

    Clear-Host

    Write-Host ""
    Write-Host "======================================" -ForegroundColor Cyan
    Write-Host " Windows Maintenance Utility" -ForegroundColor Cyan
    Write-Host "======================================" -ForegroundColor Cyan
    Write-Host ""

    Write-Host " 1. Repair Windows"                   -ForegroundColor Yellow
    Write-Host " 2. Update Windows"                   -ForegroundColor Yellow
    Write-Host " 3. Reset Windows Update Components"  -ForegroundColor Yellow
    Write-Host " 4. Repair + Update Windows"          -ForegroundColor Yellow
    Write-Host " 5. Update Applications"              -ForegroundColor Yellow
    Write-Host " 6. Reset Print Spooler"              -ForegroundColor Yellow
    Write-Host " 7. Repair System Clock"              -ForegroundColor Yellow
    Write-Host " 8. Check Disk Health"                -ForegroundColor Yellow
    Write-Host " 9. Check Page File"                  -ForegroundColor Yellow
    Write-Host "10. Restart Computer"                 -ForegroundColor Yellow
    Write-Host "11. Install Software"                 -ForegroundColor Yellow
    Write-Host " 0. Exit"                             -ForegroundColor Yellow
    Write-Host ""

    $ValidOptions = @("0","1","2","3","4","5","6","7","8","9","10","11")

    $Selections = (
        (Read-Host "Select option(s) (example: 1,2,3,7,9)") -split ','
    ).Trim() | Select-Object -Unique
    
    $InvalidOptions = $Selections | Where-Object { $_ -notin $ValidOptions }
    
    if ($InvalidOptions) {
    
        Write-Host ""
        Write-Host "Invalid option(s): $($InvalidOptions -join ', ')" -ForegroundColor Red
        Read-Host "Press Enter to continue"
    
        return
    }

    if ($Selections -contains "10" -and $Selections.Count -gt 1) {
        Write-Host ""
        Write-Host "Restart Computer must be selected by itself." -ForegroundColor Red
        Read-Host "Press Enter to continue"
        continue
    }

    $StartTime = Get-Date
    $RepairStatus = ""
    $SpoolerStatus = ""
    $AppsStatus = ""
    $ClockStatus = ""
    $DiskStatus = ""
    $PageFileStatus = ""
    $WindowsUpdateResetStatus = ""
    $InstallStatus = ""

    foreach ($Selection in $Selections) {
        Clear-Host

    switch ($Selection) {

        "1" {
            $RepairStatus = Invoke-SystemRepair
        }

        "3" {
            $WindowsUpdateResetStatus = if (Invoke-WindowsUpdateComponentReset) { "Completed" } else { "Failed" }
        }

        "4" {
            $RepairStatus = Invoke-SystemRepair
        }

        "5" {
            Invoke-ApplicationUpdates
            $AppsStatus = "Completed"
        }

        "6" {
            $SpoolerStatus = if (Reset-PrintSpooler) { "Completed" } else { "Failed" }
        }

        "7" {
            $ClockStatus = if (Repair-SystemClock) { "Completed" } else { "Failed" }
        }

        "8" {
            $DiskStatus = Test-DiskHealth
        }

        "9" {
            $PageFileStatus = Invoke-PageFileManagement
        }

        "10" {
            $RestartConfirmation = Read-Host "Are you sure you want to restart this computer? (Y/N)"
            if ($RestartConfirmation -match '^(Y|YES)$') {
                try {
                    Restart-Computer -ErrorAction Stop
                    exit
                }
                catch {
                    Write-Host "Unable to restart the computer: $($_.Exception.Message)" -ForegroundColor Red
                }
            }
            else {
                Write-Host "Restart canceled." -ForegroundColor Yellow
            }
        }

        "11" {
            $InstallStatus = Install-Software
        }

        "0" {
            exit
        }
    }
}

    if ($Selections -contains "2" -or $Selections -contains "4") {
        Invoke-WindowsUpdates
    }

    if ($Selection -ne "0") {

        $EndTime = Get-Date

        Clear-Host
        Write-Host ""
        Write-Host "======================================" -ForegroundColor Cyan
        Write-Host " MAINTENANCE SUMMARY" -ForegroundColor Cyan
        Write-Host "======================================" -ForegroundColor Cyan

        Write-Host "Start Time  : $StartTime"
        Write-Host "End Time    : $EndTime"

        if ($RepairStatus) {
            Write-Host "Repair      : $RepairStatus"
        }

        if ($SpoolerStatus) {
            Write-Host "Spooler     : $SpoolerStatus"
        }
        if ($ClockStatus) {
            Write-Host "Clock       : $ClockStatus"
        }

        if ($DiskStatus) {
            Write-Host "Disk Health : $($DiskStatus.Status)"
            foreach ($Disk in $DiskStatus.FailedDisks) {
                if ($Disk.Size -gt 0) {
                    $DiskSize = "{0:N1} GB" -f ($Disk.Size / 1GB)
                }
                else {
                    $DiskSize = "Size unavailable"
                }
                Write-Host "Failed Disk: $($Disk.Name) ($DiskSize)" -ForegroundColor Red
            }
        }

        if ($PageFileStatus) {
            Write-Host "Page File   : $PageFileStatus"
        }

        if ($WindowsUpdateResetStatus) {
            Write-Host "Update Reset: $WindowsUpdateResetStatus"
        }

        if ($AppsStatus) {
            Write-Host "Applications: $AppsStatus"
        }

        if ($InstallStatus) {
            Write-Host "Install      : $InstallStatus"
        }

        Write-Host ""
        Read-Host "Press Enter to return to the menu"
    }

} while ($Selection -ne "0")

Read-Host "Press Enter to close"


# ============================================================
# REBOOT STATUS
# ============================================================

$RebootRequired = Get-RebootStatus

Write-Host ""
Write-Host "===== REBOOT STATUS =====" -ForegroundColor Cyan

if ($RebootRequired) {

    Write-Host ""
    Write-Host "****************************************" -ForegroundColor Red
    Write-Host "* REBOOT REQUIRED                      *" -ForegroundColor Red
    Write-Host "****************************************" -ForegroundColor Red
}
else {

    Write-Host "No Reboot Required" -ForegroundColor Green
}
