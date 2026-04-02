[CmdletBinding()]
param(
    [string]$Path = 'C:\ProgramData\HyperVCreator\AutopilotHashes',
    [int]$RetentionDays = 1
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Path)) {
    exit 0
}

$cutoff = (Get-Date).AddDays(-$RetentionDays)
$targets = Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -in '.csv', '.json' -and $_.LastWriteTime -lt $cutoff }

foreach ($target in $targets) {
    Remove-Item -LiteralPath $target.FullName -Force -ErrorAction SilentlyContinue
}
