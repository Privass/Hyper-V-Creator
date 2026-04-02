[CmdletBinding()]
param(
    [string]$InstallRoot = 'C:\ProgramData\HyperVCreator',
    [string]$TemplateParentPath = 'D:\Hyper-V\Virtual Hard Disks\Windows11_25H2_Parent.vhdx',
    [string]$TemplateDiffPath = 'D:\Hyper-V\Virtual Hard Disks\Windows11_25H2_Diff.vhdx',
    [string]$VmRootPath = 'D:\Hyper-V\UserVMs',
    [string]$DefaultSwitchName = 'External',
    [int]$DefaultMemoryGB = 4
)

$ErrorActionPreference = 'Stop'

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Ce script doit etre execute en administrateur.'
    }
}

function Ensure-Directory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
    }
}

function New-RandomPassword {
    param([int]$Length = 24)
    $chars = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@$%*_+-'
    -join (1..$Length | ForEach-Object { $chars[(Get-Random -Minimum 0 -Maximum $chars.Length)] })
}

Assert-Administrator

if (-not (Test-Path -LiteralPath $TemplateParentPath)) {
    throw "Parent VHDX introuvable: $TemplateParentPath"
}

if (-not (Test-Path -LiteralPath $TemplateDiffPath)) {
    throw "Template diff VHDX introuvable: $TemplateDiffPath"
}

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$appSource = Join-Path $scriptRoot 'HyperVCreatorApp.ps1'
$workerSource = Join-Path $scriptRoot 'Process-HyperVRequests.ps1'
$autopilotSource = Join-Path $scriptRoot 'Get-VMAutopilotHash.ps1'
$cleanupSource = Join-Path $scriptRoot 'Cleanup-AutopilotHashes.ps1'

if (-not (Test-Path -LiteralPath $appSource)) {
    throw "Script app introuvable: $appSource"
}

if (-not (Test-Path -LiteralPath $workerSource)) {
    throw "Script worker introuvable: $workerSource"
}

if (-not (Test-Path -LiteralPath $autopilotSource)) {
    throw "Script Autopilot introuvable: $autopilotSource"
}

if (-not (Test-Path -LiteralPath $cleanupSource)) {
    throw "Script cleanup introuvable: $cleanupSource"
}

$requestsPath = Join-Path $InstallRoot 'Requests'
$processingPath = Join-Path $InstallRoot 'Processing'
$resultsPath = Join-Path $InstallRoot 'Results'
$processedPath = Join-Path $InstallRoot 'Processed'
$failedPath = Join-Path $InstallRoot 'Failed'
$autopilotHashesPath = Join-Path $InstallRoot 'AutopilotHashes'
$guestAdminCredentialPath = Join-Path $InstallRoot 'GuestAdminCredential.json'

Ensure-Directory -Path $InstallRoot
Ensure-Directory -Path $requestsPath
Ensure-Directory -Path $processingPath
Ensure-Directory -Path $resultsPath
Ensure-Directory -Path $processedPath
Ensure-Directory -Path $failedPath
Ensure-Directory -Path $autopilotHashesPath
Ensure-Directory -Path $VmRootPath

Copy-Item -LiteralPath $appSource -Destination (Join-Path $InstallRoot 'HyperVCreatorApp.ps1') -Force
Copy-Item -LiteralPath $workerSource -Destination (Join-Path $InstallRoot 'Process-HyperVRequests.ps1') -Force
Copy-Item -LiteralPath $autopilotSource -Destination (Join-Path $InstallRoot 'Get-VMAutopilotHash.ps1') -Force
Copy-Item -LiteralPath $cleanupSource -Destination (Join-Path $InstallRoot 'Cleanup-AutopilotHashes.ps1') -Force

try {
    $switches = @(Get-VMSwitch -Name $DefaultSwitchName -ErrorAction Stop | Select-Object -ExpandProperty Name)
} catch {
    throw "Le switch virtuel impose est introuvable: $DefaultSwitchName"
}

$config = [ordered]@{
    templateParentPath = $TemplateParentPath
    templateDiffPath = $TemplateDiffPath
    vmRootPath = $VmRootPath
    defaultMemoryGB = $DefaultMemoryGB
    defaultSwitchName = $DefaultSwitchName
    allowedSwitches = $switches
    vmNamePrefixSuffix = '-W11-'
}

$config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $InstallRoot 'config.json') -Encoding UTF8

if (-not (Test-Path -LiteralPath $guestAdminCredentialPath)) {
    [ordered]@{
        userName = '.\HyperVCreatorAdmin'
        password = (New-RandomPassword)
        createdAt = (Get-Date).ToString('s')
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $guestAdminCredentialPath -Encoding UTF8
}

$userFolders = @($requestsPath, $resultsPath)
foreach ($folder in $userFolders) {
    & icacls $folder /inheritance:e | Out-Null
    & icacls $folder /grant 'Users:(OI)(CI)(M)' | Out-Null
}

foreach ($folder in @($processingPath, $processedPath, $failedPath, $InstallRoot)) {
    & icacls $folder /inheritance:e | Out-Null
}

& icacls $guestAdminCredentialPath /inheritance:r | Out-Null
& icacls $guestAdminCredentialPath /grant 'Administrators:F' 'SYSTEM:F' | Out-Null

$taskName = 'HyperVCreator-ProcessQueue'
$workerPath = Join-Path $InstallRoot 'Process-HyperVRequests.ps1'
$taskCommand = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \`"$workerPath\`""
$deleteTask = Start-Process -FilePath 'schtasks.exe' -ArgumentList "/Delete /TN `"$taskName`" /F" -Wait -PassThru -WindowStyle Hidden
$createTask = Start-Process -FilePath 'schtasks.exe' -ArgumentList "/Create /TN `"$taskName`" /SC MINUTE /MO 1 /TR `"$taskCommand`" /RU SYSTEM /RL HIGHEST /F" -Wait -PassThru -WindowStyle Hidden
if ($createTask.ExitCode -ne 0) {
    throw "Echec creation tache planifiee. ExitCode=$($createTask.ExitCode)"
}

$runTask = Start-Process -FilePath 'schtasks.exe' -ArgumentList "/Run /TN `"$taskName`"" -Wait -PassThru -WindowStyle Hidden
if ($runTask.ExitCode -ne 0) {
    throw "Echec demarrage tache planifiee. ExitCode=$($runTask.ExitCode)"
}

$cleanupTaskName = 'HyperVCreator-CleanupAutopilotHashes'
$cleanupPath = Join-Path $InstallRoot 'Cleanup-AutopilotHashes.ps1'
$cleanupCommand = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \`"$cleanupPath\`""
$cleanupDeleteTask = Start-Process -FilePath 'schtasks.exe' -ArgumentList "/Delete /TN `"$cleanupTaskName`" /F" -Wait -PassThru -WindowStyle Hidden
$cleanupCreateTask = Start-Process -FilePath 'schtasks.exe' -ArgumentList "/Create /TN `"$cleanupTaskName`" /SC DAILY /ST 03:00 /TR `"$cleanupCommand`" /RU SYSTEM /RL HIGHEST /F" -Wait -PassThru -WindowStyle Hidden
if ($cleanupCreateTask.ExitCode -ne 0) {
    throw "Echec creation tache cleanup. ExitCode=$($cleanupCreateTask.ExitCode)"
}

$shortcutPath = Join-Path $env:Public 'Desktop\Hyper-V Creator.lnk'
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = 'powershell.exe'
$shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$InstallRoot\HyperVCreatorApp.ps1`""
$shortcut.WorkingDirectory = $InstallRoot
$shortcut.IconLocation = "$env:SystemRoot\System32\vmconnect.exe,0"
$shortcut.Save()

[pscustomobject]@{
    InstallRoot = $InstallRoot
    ConfigPath = (Join-Path $InstallRoot 'config.json')
    AutopilotExportPath = $autopilotHashesPath
    WorkerTask = $taskName
    CleanupTask = $cleanupTaskName
    AppShortcut = $shortcutPath
    VmRootPath = $VmRootPath
    TemplateDiffPath = $TemplateDiffPath
} | Format-List
