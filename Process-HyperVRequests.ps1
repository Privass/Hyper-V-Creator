[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module Hyper-V -ErrorAction Stop

function Read-Config {
    $configPath = 'C:\ProgramData\HyperVCreator\config.json'
    if (-not (Test-Path -LiteralPath $configPath)) {
        throw "Configuration introuvable: $configPath"
    }

    return Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
}

function Ensure-Directory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
    }
}

function Write-Result {
    param(
        [string]$ResultsPath,
        [string]$RequestId,
        [hashtable]$Body
    )

    $filePath = Join-Path $ResultsPath "$RequestId.json"
    $Body | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $filePath -Encoding UTF8
}

function Wait-ForAutopilotHashInGuest {
    param(
        [string]$VMName,
        [int]$MaxAttempts = 30,
        [int]$DelaySeconds = 30
    )

    $credential = Read-GuestAdminCredential
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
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

            if ($guestExport.CsvExists) {
                return $guestExport
            }
        } catch {
        }

        Start-Sleep -Seconds $DelaySeconds
    }

    return $null
}

function Read-GuestAdminCredential {
    $credentialPath = 'C:\ProgramData\HyperVCreator\GuestAdminCredential.json'
    if (-not (Test-Path -LiteralPath $credentialPath)) {
        throw "Credential guest introuvable: $credentialPath"
    }

    $raw = Get-Content -LiteralPath $credentialPath -Raw | ConvertFrom-Json
    $securePassword = ConvertTo-SecureString -String ([string]$raw.password) -AsPlainText -Force
    return New-Object System.Management.Automation.PSCredential([string]$raw.userName, $securePassword)
}

function Get-RequestUserName {
    param([string]$RequestedBy)
    return $RequestedBy.Split('\')[-1]
}

function Get-ExpectedVmName {
    param(
        [pscustomobject]$Request,
        [pscustomobject]$Config
    )

    $requestedUserName = Get-RequestUserName -RequestedBy $Request.requestedBy
    $requiredPrefix = $requestedUserName + [string]$Config.vmNamePrefixSuffix
    $vmSuffix = [string]$Request.vmSuffix
    if ($vmSuffix -notmatch '^[A-Za-z0-9][A-Za-z0-9._ -]{1,30}$') {
        throw "Suffixe de VM invalide: $vmSuffix"
    }

    return $requiredPrefix + $vmSuffix
}

function Export-UserVmAutopilotHash {
    param(
        [pscustomobject]$Request,
        [pscustomobject]$Config
    )

    $vmName = Get-ExpectedVmName -Request $Request -Config $Config
    $vm = Get-VM -Name $vmName -ErrorAction Stop
    if ($vm.State -ne 'Running') {
        throw "La VM $vmName doit etre demarree."
    }

    $autopilotPath = 'C:\ProgramData\HyperVCreator\AutopilotHashes'
    Ensure-Directory -Path $autopilotPath

    $guestExport = Wait-ForAutopilotHashInGuest -VMName $vmName -MaxAttempts 2 -DelaySeconds 5

    if (-not $guestExport -or -not $guestExport.CsvExists) {
        throw 'Le hardware hash n est pas encore disponible dans la VM. Reessaie dans quelques minutes.'
    }

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $safeVmName = $vmName -replace '[\\/:*?""<>| ]', '_'
    $csvPath = Join-Path $autopilotPath "$safeVmName-$timestamp.csv"
    $jsonPath = Join-Path $autopilotPath "$safeVmName-$timestamp.json"

    Set-Content -LiteralPath $csvPath -Value ([string]$guestExport.CsvContent) -Encoding UTF8
    if ($guestExport.JsonExists) {
        Set-Content -LiteralPath $jsonPath -Value ([string]$guestExport.JsonContent) -Encoding UTF8
    } else {
        [pscustomobject]@{
            VMName = $vmName
            CsvPath = $csvPath
            ExportedAt = (Get-Date).ToString('s')
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
    }

    $jsonData = $null
    try { $jsonData = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json } catch {}

    return [ordered]@{
        vmName = $vmName
        csvPath = $csvPath
        jsonPath = $jsonPath
        serialNumber = if ($jsonData) { $jsonData.SerialNumber } else { '' }
    }
}

function New-UserVm {
    param(
        [pscustomobject]$Request,
        [pscustomobject]$Config
    )

    $vmName = Get-ExpectedVmName -Request $Request -Config $Config
    if ($Request.switchName -ne $Config.defaultSwitchName) {
        throw "Switch non autorise: $($Request.switchName). Switch impose: $($Config.defaultSwitchName)"
    }

    $templateDiffPath = [string]$Config.templateDiffPath
    if (-not (Test-Path -LiteralPath $templateDiffPath)) {
        throw "Template diff introuvable: $templateDiffPath"
    }

    $memoryGB = [Math]::Min(8, [Math]::Max(4, [int]$Request.memoryGB))
    $userKey = if ([string]::IsNullOrWhiteSpace($Request.userKey)) { ($Request.requestedBy -replace '[\\/:*?""<>| ]', '_') } else { $Request.userKey }

    $userRoot = Join-Path ([string]$Config.vmRootPath) $userKey
    $vmRoot = Join-Path $userRoot $vmName
    $vhdFolder = Join-Path $vmRoot 'Virtual Hard Disks'
    $childDiskPath = Join-Path $vhdFolder ($vmName + '.vhdx')

    Ensure-Directory -Path $userRoot
    Ensure-Directory -Path $vmRoot
    Ensure-Directory -Path $vhdFolder

    if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) {
        throw "Une VM existe deja avec ce nom: $vmName"
    }

    if (Test-Path -LiteralPath $childDiskPath) {
        throw "Le disque cible existe deja: $childDiskPath"
    }

    New-VHD -Path $childDiskPath -ParentPath $templateDiffPath -Differencing | Out-Null

    try {
        $vm = New-VM -Name $vmName -Generation 2 -Path $vmRoot -VHDPath $childDiskPath -MemoryStartupBytes ($memoryGB * 1GB) -SwitchName $Config.defaultSwitchName
        Set-VM -VM $vm -AutomaticCheckpointsEnabled $false -CheckpointType Disabled | Out-Null
        Set-VMProcessor -VMName $vmName -Count 2 | Out-Null
        Set-VMFirmware -VMName $vmName -EnableSecureBoot On -SecureBootTemplate 'MicrosoftWindows' | Out-Null
        Set-VMKeyProtector -VMName $vmName -NewLocalKeyProtector | Out-Null
        Enable-VMTPM -VMName $vmName | Out-Null
        Enable-VMIntegrationService -VMName $vmName -Name 'Guest Service Interface' -ErrorAction SilentlyContinue | Out-Null
        Set-VM -VMName $vmName -Notes "Created by HyperVCreator for $($Request.requestedBy) from forced diff template $templateDiffPath with External switch, Secure Boot, vTPM, 4GB+ RAM and 2 vCPU minimum." | Out-Null
    } catch {
        Remove-Item -LiteralPath $childDiskPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $vhdFolder -Force -Recurse -ErrorAction SilentlyContinue
        throw
    }

    return [ordered]@{
        vmName = $vmName
        requestedBy = $Request.requestedBy
        vmPath = $vmRoot
        childDiskPath = $childDiskPath
        memoryGB = $memoryGB
        switchName = $Config.defaultSwitchName
        templateDiffPath = $templateDiffPath
    }
}

function Start-UserVmAndExportAutopilotHash {
    param(
        [hashtable]$Creation,
        [pscustomobject]$Request,
        [pscustomobject]$Config
    )

    Start-VM -Name $Creation.vmName -ErrorAction SilentlyContinue | Out-Null
    $guestExport = Wait-ForAutopilotHashInGuest -VMName $Creation.vmName -MaxAttempts 40 -DelaySeconds 30
    if (-not $guestExport -or -not $guestExport.CsvExists) {
        return [ordered]@{
            vmName = $Creation.vmName
            status = 'Pending'
            message = 'VM demarree. Hardware hash pas encore disponible; reessaie l export CSV dans quelques minutes.'
        }
    }

    $autopilotPath = 'C:\ProgramData\HyperVCreator\AutopilotHashes'
    Ensure-Directory -Path $autopilotPath

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $safeVmName = $Creation.vmName -replace '[\\/:*?""<>| ]', '_'
    $csvPath = Join-Path $autopilotPath "$safeVmName-$timestamp.csv"
    $jsonPath = Join-Path $autopilotPath "$safeVmName-$timestamp.json"

    Set-Content -LiteralPath $csvPath -Value ([string]$guestExport.CsvContent) -Encoding UTF8
    if ($guestExport.JsonExists) {
        Set-Content -LiteralPath $jsonPath -Value ([string]$guestExport.JsonContent) -Encoding UTF8
    }

    $jsonData = $null
    try { $jsonData = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json } catch {}

    return [ordered]@{
        vmName = $Creation.vmName
        status = 'Success'
        message = "VM creee, demarree et CSV exporte: $csvPath"
        csvPath = $csvPath
        jsonPath = $jsonPath
        serialNumber = if ($jsonData) { $jsonData.SerialNumber } else { '' }
    }
}

$config = Read-Config
$installRoot = 'C:\ProgramData\HyperVCreator'
$requestsPath = Join-Path $installRoot 'Requests'
$processingPath = Join-Path $installRoot 'Processing'
$resultsPath = Join-Path $installRoot 'Results'
$processedPath = Join-Path $installRoot 'Processed'
$failedPath = Join-Path $installRoot 'Failed'

foreach ($path in @($requestsPath, $processingPath, $resultsPath, $processedPath, $failedPath, $config.vmRootPath)) {
    Ensure-Directory -Path $path
}

$requestFiles = Get-ChildItem -LiteralPath $requestsPath -Filter *.json -File -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime

foreach ($requestFile in $requestFiles) {
    $requestId = [System.IO.Path]::GetFileNameWithoutExtension($requestFile.Name)
    $claimedPath = Join-Path $processingPath $requestFile.Name
    try {
        Move-Item -LiteralPath $requestFile.FullName -Destination $claimedPath -ErrorAction Stop
    } catch {
        continue
    }

    $request = $null
    try {
        $raw = Get-Content -LiteralPath $claimedPath -Raw
        $request = $raw | ConvertFrom-Json
        if (-not $request.operation -or $request.operation -eq 'CreateVm') {
            $creation = New-UserVm -Request $request -Config $config
            $postCreate = Start-UserVmAndExportAutopilotHash -Creation $creation -Request $request -Config $config

            Write-Result -ResultsPath $resultsPath -RequestId $requestId -Body @{
                requestId = $requestId
                requestedBy = $request.requestedBy
                vmName = $creation.vmName
                operation = 'CreateVm'
                status = $postCreate.status
                message = $postCreate.message
                completedAt = (Get-Date).ToString('s')
                vmPath = $creation.vmPath
                childDiskPath = $creation.childDiskPath
                templateDiffPath = $creation.templateDiffPath
                switchName = $creation.switchName
                csvPath = $postCreate.csvPath
                jsonPath = $postCreate.jsonPath
                serialNumber = $postCreate.serialNumber
            }
        } elseif ($request.operation -eq 'ExportAutopilotHash') {
            $export = Export-UserVmAutopilotHash -Request $request -Config $config

            Write-Result -ResultsPath $resultsPath -RequestId $requestId -Body @{
                requestId = $requestId
                requestedBy = $request.requestedBy
                vmName = $export.vmName
                operation = 'ExportAutopilotHash'
                status = 'Success'
                message = "CSV exporte: $($export.csvPath)"
                completedAt = (Get-Date).ToString('s')
                csvPath = $export.csvPath
                jsonPath = $export.jsonPath
                serialNumber = $export.serialNumber
            }
        } else {
            throw "Operation non supportee: $($request.operation)"
        }

        Move-Item -LiteralPath $claimedPath -Destination (Join-Path $processedPath $requestFile.Name) -Force
    } catch {
        $requestedBy = ''
        $vmName = ''
        $operation = ''
        try {
            if ($request) {
                $requestedBy = $request.requestedBy
                $operation = $request.operation
                if ($request.vmSuffix) {
                    $vmName = Get-ExpectedVmName -Request $request -Config $config
                }
            }
        } catch {
        }

        Write-Result -ResultsPath $resultsPath -RequestId $requestId -Body @{
            requestId = $requestId
            requestedBy = $requestedBy
            vmName = $vmName
            operation = $operation
            status = 'Error'
            message = $_.Exception.Message
            completedAt = (Get-Date).ToString('s')
        }

        if (Test-Path -LiteralPath $claimedPath) {
            Move-Item -LiteralPath $claimedPath -Destination (Join-Path $failedPath $requestFile.Name) -Force
        }
    }
}
