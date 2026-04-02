[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$VMName,

    [string]$OutputDirectory = 'C:\ProgramData\HyperVCreator\AutopilotHashes'
)

$ErrorActionPreference = 'Stop'
Import-Module Hyper-V -ErrorAction Stop

function Ensure-Directory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
    }
}

function Test-VmRunning {
    param([string]$Name)
    $vm = Get-VM -Name $Name -ErrorAction Stop
    if ($vm.State -ne 'Running') {
        throw "La VM $Name doit etre demarree pour recuperer le hardware hash."
    }
}

Ensure-Directory -Path $OutputDirectory
Test-VmRunning -Name $VMName

$credentialPath = 'C:\ProgramData\HyperVCreator\GuestAdminCredential.json'
if (-not (Test-Path -LiteralPath $credentialPath)) {
    throw "Credential guest introuvable: $credentialPath"
}

$credentialRaw = Get-Content -LiteralPath $credentialPath -Raw | ConvertFrom-Json
$securePassword = ConvertTo-SecureString -String ([string]$credentialRaw.password) -AsPlainText -Force
$credential = New-Object System.Management.Automation.PSCredential([string]$credentialRaw.userName, $securePassword)

$guestExport = Invoke-Command -VMName $VMName -Credential $credential -ScriptBlock {
    $root = 'C:\ProgramData\HyperVCreator\Autopilot'
    $csv = Join-Path $root 'AutopilotHash.csv'
    $json = Join-Path $root 'AutopilotHash.json'
    [pscustomobject]@{
        CsvExists = (Test-Path -LiteralPath $csv)
        JsonExists = (Test-Path -LiteralPath $json)
        CsvContent = if (Test-Path -LiteralPath $csv) { Get-Content -LiteralPath $csv -Raw } else { '' }
        JsonContent = if (Test-Path -LiteralPath $json) { Get-Content -LiteralPath $json -Raw } else { '' }
    }
}

if (-not $guestExport.CsvExists) {
    throw 'Le hardware hash n est pas encore disponible dans la VM. Reessaie dans quelques minutes.'
}

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$safeVmName = $VMName -replace '[\\/:*?""<>| ]', '_'
$csvPath = Join-Path $OutputDirectory "$safeVmName-$timestamp.csv"
$jsonPath = Join-Path $OutputDirectory "$safeVmName-$timestamp.json"

Set-Content -LiteralPath $csvPath -Value ([string]$guestExport.CsvContent) -Encoding UTF8
if ($guestExport.JsonExists) {
    Set-Content -LiteralPath $jsonPath -Value ([string]$guestExport.JsonContent) -Encoding UTF8
} else {
    [pscustomobject]@{
        VMName = $VMName
        CsvPath = $csvPath
        ExportedAt = (Get-Date).ToString('s')
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
}

$jsonData = $null
try { $jsonData = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json } catch {}

[pscustomobject]@{
    VMName = $VMName
    CsvPath = $csvPath
    JsonPath = $jsonPath
    SerialNumber = if ($jsonData) { $jsonData.SerialNumber } else { '' }
} | Format-List
