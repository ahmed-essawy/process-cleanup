[CmdletBinding()]
param(
    [string]$Focus = 'memory',
    [string]$StateDir = '',
    [string]$RulesPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'classify.ps1')

$script:SnapshotSchemaVersion = 1
$script:MillisecondsPerSecond = 1000

if (-not (Test-IsWindows)) {
    Exit-WithError -Message "Unsupported OS: $([Environment]::OSVersion.Platform)" -Code 2
}

if ([string]::IsNullOrEmpty($RulesPath)) {
    $RulesPath = Join-Path $PSScriptRoot '..\rules\rules.json'
}
if ([string]::IsNullOrEmpty($StateDir)) {
    $StateDir = Join-Path $env:LOCALAPPDATA 'process-cleanup'
}

$Focus = $Focus.ToLowerInvariant()
if ($Focus -notin @('cpu', 'memory')) {
    Exit-WithError -Message 'Invalid argument: Focus must be cpu or memory' -Code 2
}

try {
    $rules = Get-ProcessCleanupRules -Path $RulesPath
} catch {
    Exit-WithError -Message $_.Exception.Message -Code 4
}

try {
    $stateFolder = Resolve-StateDir -Path $StateDir
} catch {
    Exit-WithError -Message $_.Exception.Message -Code 3
}

$first = @(Get-ProcessSample)
$window1 = Get-WindowInfo
Start-Sleep -Seconds $rules.thresholds.sampleSeconds
$second = @(Get-ProcessSample)
$window2 = Get-WindowInfo
$now = [datetime]::UtcNow

$sessionId = (Get-Process -Id $PID).SessionId
$records = @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @($window1, $window2))
$context = Get-ClassifyContext -Now $now -CurrentSessionId $sessionId -SelfChain (Get-SelfChain -Sample $second -StopFolders $rules.resolvedProtectedPaths) -Focus $Focus -SampleMs ($rules.thresholds.sampleSeconds * $script:MillisecondsPerSecond) -ProcessorCount ([Environment]::ProcessorCount) -Records $records
$rows = @(ConvertTo-CleanupRows -Records $records -Context $context -Rules $rules)

$singleRowCategories = @($rules.categories | Where-Object { -not $_.grouped } | ForEach-Object { $_.id })
foreach ($row in $rows) {
    if ($singleRowCategories -contains $row.category) {
        $row.name = Get-FriendlyName -Path $row.targets[0].path
    }
}

$snapshotPath = Join-Path $stateFolder 'snapshot.json'
$snapshot = [ordered]@{
    schemaVersion = $script:SnapshotSchemaVersion
    createdAt = Format-UtcTimestamp $now
    platform = 'windows'
    sessionId = $sessionId
    focus = $Focus
    checked = $records.Count
    totals = Get-SystemTotals -ProcessCount $second.Count
    rows = @($rows)
}

Write-JsonFile -InputObject $snapshot -Path $snapshotPath

Write-Output ('Scan complete: {0} ({1} rows, {2} programs checked)' -f $snapshotPath, $rows.Count, $records.Count)
exit 0
