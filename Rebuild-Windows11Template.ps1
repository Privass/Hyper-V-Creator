[CmdletBinding()]
param(
    [string]$IsoPath = 'D:\ISOs\Win11_25H2_French_x64.iso',
    [string]$ParentPath = 'D:\Hyper-V\Virtual Hard Disks\Windows11_25H2_Parent.vhdx',
    [string]$TemplateDiffPath = 'D:\Hyper-V\Virtual Hard Disks\Windows11_25H2_Diff.vhdx',
    [string]$GuestAdminCredentialPath = 'C:\ProgramData\HyperVCreator\GuestAdminCredential.json',
    [int]$ImageIndex = 6,
    [int]$DiskSizeGB = 64
)

$ErrorActionPreference = 'Stop'
Import-Module Hyper-V -ErrorAction Stop

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Ce script doit etre execute en administrateur.'
    }
}

Assert-Administrator

if (-not (Test-Path -LiteralPath $IsoPath)) {
    throw "ISO introuvable: $IsoPath"
}

if (-not (Test-Path -LiteralPath $GuestAdminCredentialPath)) {
    throw "Fichier de credential guest introuvable: $GuestAdminCredentialPath"
}

$guestAdmin = Get-Content -LiteralPath $GuestAdminCredentialPath -Raw | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($guestAdmin.userName) -or [string]::IsNullOrWhiteSpace($guestAdmin.password)) {
    throw "Credential guest invalide dans: $GuestAdminCredentialPath"
}

foreach ($path in @($TemplateDiffPath, $ParentPath)) {
    if (Test-Path -LiteralPath $path) {
        try { Dismount-VHD -Path $path -ErrorAction SilentlyContinue | Out-Null } catch {}
        Remove-Item -LiteralPath $path -Force
    }
}

$mountedIso = $null
try {
    $mountedIso = Mount-DiskImage -ImagePath $IsoPath -PassThru
    $driveLetter = ($mountedIso | Get-Volume).DriveLetter
    if (-not $driveLetter) {
        throw "Impossible de determiner la lettre du lecteur ISO pour $IsoPath"
    }

    $wimPath = "$driveLetter`:\sources\install.wim"
    $esdPath = "$driveLetter`:\sources\install.esd"
    $imagePath = if (Test-Path -LiteralPath $wimPath) { $wimPath } elseif (Test-Path -LiteralPath $esdPath) { $esdPath } else { throw 'Aucun install.wim ou install.esd trouve dans l ISO.' }

    New-VHD -Path $ParentPath -Dynamic -SizeBytes ($DiskSizeGB * 1GB) | Out-Null
    Mount-VHD -Path $ParentPath | Out-Null

    $disk = Get-VHD -Path $ParentPath | Get-Disk
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT -Confirm:$false | Out-Null

    $efi = New-Partition -DiskNumber $disk.Number -Size 100MB -GptType '{C12A7328-F81F-11D2-BA4B-00A0C93EC93B}' -AssignDriveLetter
    Format-Volume -Partition $efi -FileSystem FAT32 -NewFileSystemLabel 'SYSTEM' -Confirm:$false | Out-Null
    $efiLetter = ($efi | Get-Volume).DriveLetter

    New-Partition -DiskNumber $disk.Number -Size 16MB -GptType '{E3C9E316-0B5C-4DB8-817D-F92DF00215AE}' | Out-Null

    $os = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
    Format-Volume -Partition $os -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false | Out-Null
    $osLetter = ($os | Get-Volume).DriveLetter

    Expand-WindowsImage -ImagePath $imagePath -Index $ImageIndex -ApplyPath "$osLetter`:\" | Out-Null
    bcdboot "$osLetter`:\Windows" /s "$efiLetter`:" /f UEFI | Out-Null

    $setupScripts = "$osLetter`:\Windows\Setup\Scripts"
    New-Item -ItemType Directory -Path $setupScripts -Force | Out-Null

    $guestExportScript = @"
`$ErrorActionPreference = 'SilentlyContinue'
`$exportRoot = 'C:\ProgramData\HyperVCreator\Autopilot'
New-Item -ItemType Directory -Path `$exportRoot -Force | Out-Null
icacls `$exportRoot /grant 'Users:(OI)(CI)(RX)' | Out-Null

for (`$i = 0; `$i -lt 60; `$i++) {
    try {
        `$serial = (Get-CimInstance -ClassName Win32_BIOS).SerialNumber
        `$productId = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').ProductId
        `$devDetail = Get-CimInstance -Namespace 'root/cimv2/mdm/dmmap' -ClassName 'MDM_DevDetail_Ext01' -Filter "InstanceID='Ext' AND ParentID='./DevDetail'"
        if (`$devDetail.DeviceHardwareData) {
            `$csvPath = Join-Path `$exportRoot 'AutopilotHash.csv'
            `$jsonPath = Join-Path `$exportRoot 'AutopilotHash.json'
            [pscustomobject]@{
                'Device Serial Number' = `$serial
                'Windows Product ID' = `$productId
                'Hardware Hash' = `$devDetail.DeviceHardwareData
            } | Export-Csv -LiteralPath `$csvPath -NoTypeInformation -Encoding UTF8

            [pscustomobject]@{
                SerialNumber = `$serial
                ProductId = `$productId
                CsvPath = `$csvPath
                ExportedAt = (Get-Date).ToString('s')
            } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath `$jsonPath -Encoding UTF8

            Set-Content -LiteralPath (Join-Path `$exportRoot 'AutopilotHash.ready') -Value (Get-Date).ToString('s') -Encoding ASCII
            exit 0
        }
    } catch {
    }

    Start-Sleep -Seconds 30
}

Set-Content -LiteralPath (Join-Path `$exportRoot 'AutopilotHash.pending') -Value (Get-Date).ToString('s') -Encoding ASCII
exit 1
"@
    Set-Content -LiteralPath (Join-Path $setupScripts 'Export-AutopilotHash.ps1') -Value $guestExportScript -Encoding UTF8

    $guestInitScript = @"
`$ErrorActionPreference = 'Stop'
`$userName = '$($guestAdmin.userName)'
`$plainPassword = '$($guestAdmin.password)'
`$localUserName = if (`$userName.Contains('\')) { `$userName.Split('\')[-1] } else { `$userName }
`$securePassword = ConvertTo-SecureString -String `$plainPassword -AsPlainText -Force
if (-not (Get-LocalUser -Name `$localUserName -ErrorAction SilentlyContinue)) {
    New-LocalUser -Name `$localUserName -Password `$securePassword -FullName 'HyperV Creator Admin' -Description 'Managed local admin for HyperV Creator' | Out-Null
}
Add-LocalGroupMember -Group 'Administrators' -Member `$localUserName -ErrorAction SilentlyContinue
wmic useraccount where "name='`$localUserName'" set PasswordExpires=FALSE | Out-Null
New-Item -ItemType Directory -Path 'C:\ProgramData\HyperVCreator' -Force | Out-Null
Set-Content -LiteralPath 'C:\ProgramData\HyperVCreator\GuestBootstrapComplete.txt' -Value (Get-Date).ToString('s') -Encoding ASCII
schtasks.exe /Delete /TN "HyperVCreator-AutopilotHash" /F | Out-Null
schtasks.exe /Create /TN "HyperVCreator-AutopilotHash" /SC ONSTART /RU SYSTEM /RL HIGHEST /TR "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%WINDIR%\Setup\Scripts\Export-AutopilotHash.ps1`"" /F | Out-Null
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:WINDIR\Setup\Scripts\Export-AutopilotHash.ps1" | Out-Null
"@
    Set-Content -LiteralPath (Join-Path $setupScripts 'Initialize-HyperVCreator.ps1') -Value $guestInitScript -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $setupScripts 'SetupComplete.cmd') -Value '@echo off' -Encoding ASCII
    Add-Content -LiteralPath (Join-Path $setupScripts 'SetupComplete.cmd') -Value 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%WINDIR%\Setup\Scripts\Initialize-HyperVCreator.ps1"' -Encoding ASCII

    Dismount-VHD -Path $ParentPath | Out-Null
    New-VHD -Path $TemplateDiffPath -ParentPath $ParentPath -Differencing | Out-Null

    [pscustomobject]@{
        ParentPath = $ParentPath
        TemplateDiffPath = $TemplateDiffPath
        ImagePath = $imagePath
        ImageIndex = $ImageIndex
    } | Format-List
}
finally {
    try {
        Dismount-VHD -Path $ParentPath -ErrorAction SilentlyContinue | Out-Null
    } catch {}
    if ($mountedIso) {
        Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
    }
}
