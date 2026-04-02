[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Read-Config {
    $configPath = 'C:\ProgramData\HyperVCreator\config.json'
    if (-not (Test-Path -LiteralPath $configPath)) {
        throw "Configuration introuvable: $configPath"
    }

    return Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
}

function Ensure-UserDirectory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
    }
}

function Get-CurrentUserKey {
    return ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name -replace '[\\/:*?""<>| ]', '_')
}

function Get-CurrentUserName {
    return [System.Security.Principal.WindowsIdentity]::GetCurrent().Name.Split('\')[-1]
}

function Refresh-Results {
    param(
        [System.Windows.Forms.ListView]$List,
        [string]$ResultsPath,
        [string]$UserName
    )

    $List.Items.Clear()
    if (-not (Test-Path -LiteralPath $ResultsPath)) {
        return
    }

    $files = Get-ChildItem -LiteralPath $ResultsPath -Filter *.json -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 25

    foreach ($file in $files) {
        try {
            $result = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            if ($result.requestedBy -ne $UserName) {
                continue
            }

            $item = New-Object System.Windows.Forms.ListViewItem($result.vmName)
            [void]$item.SubItems.Add([string]$result.operation)
            [void]$item.SubItems.Add($result.status)
            [void]$item.SubItems.Add($result.message)
            [void]$item.SubItems.Add([string]$result.completedAt)
            [void]$List.Items.Add($item)
        } catch {
        }
    }
}

function Add-PendingItem {
    param(
        [System.Windows.Forms.ListView]$List,
        [string]$VMName,
        [string]$Operation,
        [string]$Message
    )

    $item = New-Object System.Windows.Forms.ListViewItem($VMName)
    [void]$item.SubItems.Add($Operation)
    [void]$item.SubItems.Add('Pending')
    [void]$item.SubItems.Add($Message)
    [void]$item.SubItems.Add((Get-Date).ToString('s'))
    [void]$List.Items.Insert(0, $item)
}

function Get-SelectedResultPath {
    param(
        [System.Windows.Forms.ListView]$List,
        [string]$ResultsPath
    )

    if ($List.SelectedItems.Count -eq 0) {
        return $null
    }

    $selectedVm = $List.SelectedItems[0].SubItems[0].Text
    $selectedDate = $List.SelectedItems[0].SubItems[4].Text
    if (-not (Test-Path -LiteralPath $ResultsPath)) {
        return $null
    }

    $files = Get-ChildItem -LiteralPath $ResultsPath -Filter *.json -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending

    foreach ($file in $files) {
        try {
            $result = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            if ($result.requestedBy -eq $requestedBy -and $result.vmName -eq $selectedVm -and [string]$result.completedAt -eq $selectedDate) {
                return $result
            }
        } catch {
        }
    }

    return $null
}

$config = Read-Config
$installRoot = 'C:\ProgramData\HyperVCreator'
$requestsPath = Join-Path $installRoot 'Requests'
$resultsPath = Join-Path $installRoot 'Results'
$requestedBy = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$currentUserName = Get-CurrentUserName
$userKey = Get-CurrentUserKey
$vmPrefix = $currentUserName + $config.vmNamePrefixSuffix

Ensure-UserDirectory -Path $requestsPath
Ensure-UserDirectory -Path $resultsPath

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Hyper-V Creator'
$form.Size = New-Object System.Drawing.Size(760, 520)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

$title = New-Object System.Windows.Forms.Label
$title.Location = New-Object System.Drawing.Point(20, 15)
$title.Size = New-Object System.Drawing.Size(700, 25)
$title.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
$title.Text = 'Creation de VM a partir du template de differenciation impose'
$form.Controls.Add($title)

$info = New-Object System.Windows.Forms.Label
$info.Location = New-Object System.Drawing.Point(20, 45)
$info.Size = New-Object System.Drawing.Size(700, 55)
$info.Text = "Utilisateur: $requestedBy`r`nTemplate force: $($config.templateDiffPath)`r`nSwitch force: $($config.defaultSwitchName) | Secure Boot: On | TPM: On | CPU min: 2 | RAM min: 4 Go"
$form.Controls.Add($info)

$nameLabel = New-Object System.Windows.Forms.Label
$nameLabel.Location = New-Object System.Drawing.Point(20, 115)
$nameLabel.Size = New-Object System.Drawing.Size(150, 20)
$nameLabel.Text = 'Suffixe de la VM'
$form.Controls.Add($nameLabel)

$nameTextBox = New-Object System.Windows.Forms.TextBox
$nameTextBox.Location = New-Object System.Drawing.Point(200, 111)
$nameTextBox.Size = New-Object System.Drawing.Size(250, 25)
$nameTextBox.Text = ''
$form.Controls.Add($nameTextBox)

$prefixLabel = New-Object System.Windows.Forms.Label
$prefixLabel.Location = New-Object System.Drawing.Point(470, 115)
$prefixLabel.Size = New-Object System.Drawing.Size(250, 20)
$prefixLabel.Text = "Prefixe impose: $vmPrefix"
$form.Controls.Add($prefixLabel)

$memoryLabel = New-Object System.Windows.Forms.Label
$memoryLabel.Location = New-Object System.Drawing.Point(20, 155)
$memoryLabel.Size = New-Object System.Drawing.Size(150, 20)
$memoryLabel.Text = 'RAM de demarrage (Go)'
$form.Controls.Add($memoryLabel)

$memoryNumeric = New-Object System.Windows.Forms.NumericUpDown
$memoryNumeric.Location = New-Object System.Drawing.Point(200, 151)
$memoryNumeric.Size = New-Object System.Drawing.Size(120, 25)
$memoryNumeric.Minimum = 4
$memoryNumeric.Maximum = 8
$memoryNumeric.Value = [decimal]$config.defaultMemoryGB
$form.Controls.Add($memoryNumeric)

$diskInfoLabel = New-Object System.Windows.Forms.Label
$diskInfoLabel.Location = New-Object System.Drawing.Point(20, 195)
$diskInfoLabel.Size = New-Object System.Drawing.Size(700, 30)
$diskInfoLabel.Text = 'Disque: cree automatiquement en differenciation depuis le template impose. Aucune selection manuelle autorisee.'
$form.Controls.Add($diskInfoLabel)

$switchLabel = New-Object System.Windows.Forms.Label
$switchLabel.Location = New-Object System.Drawing.Point(20, 240)
$switchLabel.Size = New-Object System.Drawing.Size(150, 20)
$switchLabel.Text = 'Switch virtuel'
$form.Controls.Add($switchLabel)

$switchCombo = New-Object System.Windows.Forms.ComboBox
$switchCombo.Location = New-Object System.Drawing.Point(200, 236)
$switchCombo.Size = New-Object System.Drawing.Size(250, 25)
$switchCombo.DropDownStyle = 'DropDownList'
foreach ($switchName in $config.allowedSwitches) {
    [void]$switchCombo.Items.Add($switchName)
}
$switchCombo.SelectedItem = $config.defaultSwitchName
if (-not $switchCombo.SelectedItem -and $switchCombo.Items.Count -gt 0) {
    $switchCombo.SelectedIndex = 0
}
$switchCombo.Enabled = $false
$form.Controls.Add($switchCombo)

$createButton = New-Object System.Windows.Forms.Button
$createButton.Location = New-Object System.Drawing.Point(20, 285)
$createButton.Size = New-Object System.Drawing.Size(170, 34)
$createButton.Text = 'Creer la demande'
$form.Controls.Add($createButton)

$refreshButton = New-Object System.Windows.Forms.Button
$refreshButton.Location = New-Object System.Drawing.Point(205, 285)
$refreshButton.Size = New-Object System.Drawing.Size(120, 34)
$refreshButton.Text = 'Rafraichir'
$form.Controls.Add($refreshButton)

$hashButton = New-Object System.Windows.Forms.Button
$hashButton.Location = New-Object System.Drawing.Point(340, 285)
$hashButton.Size = New-Object System.Drawing.Size(180, 34)
$hashButton.Text = 'Exporter hash CSV'
$form.Controls.Add($hashButton)

$openFolderButton = New-Object System.Windows.Forms.Button
$openFolderButton.Location = New-Object System.Drawing.Point(535, 285)
$openFolderButton.Size = New-Object System.Drawing.Size(185, 34)
$openFolderButton.Text = 'Ouvrir dossier CSV'
$form.Controls.Add($openFolderButton)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Location = New-Object System.Drawing.Point(20, 335)
$statusLabel.Size = New-Object System.Drawing.Size(700, 20)
$statusLabel.Text = 'Statut'
$form.Controls.Add($statusLabel)

$resultsList = New-Object System.Windows.Forms.ListView
$resultsList.Location = New-Object System.Drawing.Point(20, 360)
$resultsList.Size = New-Object System.Drawing.Size(700, 130)
$resultsList.View = 'Details'
$resultsList.FullRowSelect = $true
[void]$resultsList.Columns.Add('VM', 170)
[void]$resultsList.Columns.Add('Operation', 110)
[void]$resultsList.Columns.Add('Statut', 90)
[void]$resultsList.Columns.Add('Message', 210)
[void]$resultsList.Columns.Add('Date', 120)
$form.Controls.Add($resultsList)

$messageBox = {
    param([string]$Text, [string]$Title = 'Hyper-V Creator')
    [System.Windows.Forms.MessageBox]::Show($Text, $Title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
}

$createButton.Add_Click({
    $vmSuffix = $nameTextBox.Text.Trim()
    if ($vmSuffix -notmatch '^[A-Za-z0-9][A-Za-z0-9._ -]{1,30}$') {
        & $messageBox 'Le suffixe est invalide. Utilise 2 a 31 caracteres alphanumeriques, espace, point, tiret ou underscore.' 'Validation'
        return
    }

    if ([string]$switchCombo.SelectedItem -ne $config.defaultSwitchName) {
        & $messageBox "Le switch est impose a $($config.defaultSwitchName)." 'Validation'
        return
    }

    $requestId = [guid]::NewGuid().ToString()
    $payload = [ordered]@{
        operation = 'CreateVm'
        requestId = $requestId
        requestedBy = $requestedBy
        userKey = $userKey
        vmSuffix = $vmSuffix
        memoryGB = [Math]::Max(4, [int]$memoryNumeric.Value)
        switchName = [string]$switchCombo.SelectedItem
        requestedAt = (Get-Date).ToString('s')
    }

    $requestFile = Join-Path $requestsPath "$requestId.json"
    $payload | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $requestFile -Encoding UTF8
    Add-PendingItem -List $resultsList -VMName ($vmPrefix + $vmSuffix) -Operation 'CreateVm' -Message 'Demande en file de traitement'
    $statusLabel.Text = 'Statut'
})

$hashButton.Add_Click({
    $vmSuffix = $nameTextBox.Text.Trim()
    if ($vmSuffix -notmatch '^[A-Za-z0-9][A-Za-z0-9._ -]{1,30}$') {
        & $messageBox 'Le suffixe est invalide. Utilise 2 a 31 caracteres alphanumeriques, espace, point, tiret ou underscore.' 'Validation'
        return
    }

    $requestId = [guid]::NewGuid().ToString()
    $payload = [ordered]@{
        operation = 'ExportAutopilotHash'
        requestId = $requestId
        requestedBy = $requestedBy
        userKey = $userKey
        vmSuffix = $vmSuffix
        requestedAt = (Get-Date).ToString('s')
    }

    $requestFile = Join-Path $requestsPath "$requestId.json"
    $payload | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $requestFile -Encoding UTF8
    Add-PendingItem -List $resultsList -VMName ($vmPrefix + $vmSuffix) -Operation 'ExportAutopilotHash' -Message 'Export CSV en file de traitement'
    $statusLabel.Text = 'Statut'
})

$openFolderButton.Add_Click({
    $selectedResult = Get-SelectedResultPath -List $resultsList -ResultsPath $resultsPath
    if ($selectedResult -and $selectedResult.csvPath -and (Test-Path -LiteralPath $selectedResult.csvPath)) {
        Start-Process explorer.exe "/select,`"$($selectedResult.csvPath)`""
        return
    }

    $folder = 'C:\ProgramData\HyperVCreator\AutopilotHashes'
    if (Test-Path -LiteralPath $folder) {
        Start-Process explorer.exe "`"$folder`""
    } else {
        & $messageBox 'Le dossier des CSV Autopilot est introuvable.' 'Hyper-V Creator'
    }
})

$refreshButton.Add_Click({
    Refresh-Results -List $resultsList -ResultsPath $resultsPath -UserName $requestedBy
})

Refresh-Results -List $resultsList -ResultsPath $resultsPath -UserName $requestedBy
[void]$form.ShowDialog()
