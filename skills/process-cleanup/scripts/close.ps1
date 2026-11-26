[CmdletBinding()]
param(
    [string[]]$Ids,
    [switch]$DryRun,
    [string]$StateDir = '',
    [string]$RulesPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'classify.ps1')

$script:CloseSampleSeconds = 2
$script:AfterCloseWaitSeconds = 2
$script:MillisecondsPerSecond = 1000
$script:AccessDeniedErrorCode = 5
$script:PollMilliseconds = 250
$script:StartTimeToleranceTicks = [TimeSpan]::TicksPerMillisecond
$script:ChangedDetail = 'changed since the scan'
$script:GoneDetail = 'already closed'
$script:DeniedDetail = 'access denied'
$script:NotClosedDetail = 'could not be closed'
$script:OpenStateResults = @{
    exited = @{ Outcome = 'skipped'; Detail = $script:GoneDetail }
    changed = @{ Outcome = 'skipped'; Detail = $script:ChangedDetail }
    denied = @{ Outcome = 'failed'; Detail = $script:DeniedDetail }
}
$script:ForceStateResults = @{
    exited = @{ Outcome = 'closed'; Detail = '' }
    changed = @{ Outcome = 'skipped'; Detail = $script:ChangedDetail }
    denied = @{ Outcome = 'failed'; Detail = $script:DeniedDetail }
}

function ConvertTo-RequestedIds {
    param([string[]]$Values)
    $requested = [System.Collections.Generic.List[string]]::new()
    foreach ($value in @($Values)) {
        foreach ($part in ([string]$value -split ',')) {
            $id = $part.Trim()
            if ($id -ne '' -and -not $requested.Contains($id)) {
                $requested.Add($id)
            }
        }
    }
    return [string[]]$requested.ToArray()
}

function Test-HasProperties {
    param(
        [object]$Object,
        [string[]]$Names
    )
    foreach ($name in $Names) {
        if ($null -eq $Object.PSObject.Properties[$name]) {
            return $false
        }
    }
    return $true
}

function Test-SnapshotRow {
    param([object]$Row)
    if (-not (Test-HasProperties -Object $Row -Names @('id', 'category', 'name', 'count', 'targets'))) {
        return $false
    }
    foreach ($target in @($Row.targets)) {
        if (-not (Test-HasProperties -Object $target -Names @('pid', 'name', 'createdAt'))) {
            return $false
        }
        $null = ConvertTo-UtcDateTime $target.createdAt
    }
    return $true
}

function Read-Snapshot {
    param([string]$Path)
    try {
        $snapshot = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        if (-not (Test-HasProperties -Object $snapshot -Names @('createdAt', 'sessionId', 'focus', 'rows'))) {
            return $null
        }
        $null = ConvertTo-UtcDateTime $snapshot.createdAt
        foreach ($row in @($snapshot.rows)) {
            if (-not (Test-SnapshotRow -Row $row)) {
                return $null
            }
        }
        return $snapshot
    } catch {
        return $null
    }
}

function Test-IsAccessDenied {
    param([object]$ErrorRecord)
    $exception = $ErrorRecord.Exception
    for ($current = $exception; $null -ne $current; $current = $current.InnerException) {
        if ($current -is [System.UnauthorizedAccessException]) {
            return $true
        }
        if ($current -is [System.ComponentModel.Win32Exception] -and $current.NativeErrorCode -eq $script:AccessDeniedErrorCode) {
            return $true
        }
    }
    return $exception.Message -like '*Access is denied*'
}

function Get-LiveCreatedTicks {
    param([int]$TargetPid)
    $live = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $TargetPid" -Property ProcessId, CreationDate
    if ($null -eq $live -or $null -eq $live.CreationDate) {
        return $null
    }
    return (ConvertTo-UtcDateTime $live.CreationDate).Ticks
}

function Get-ChangedTargetResult {
    param([object]$Item)
    $ticks = Get-LiveCreatedTicks -TargetPid $Item.TargetPid
    if ($null -eq $ticks) {
        return [pscustomobject]@{ Outcome = 'skipped'; Detail = $script:GoneDetail }
    }
    if ($ticks -ne (ConvertTo-UtcDateTime $Item.CreatedAt).Ticks) {
        return [pscustomobject]@{ Outcome = 'skipped'; Detail = $script:ChangedDetail }
    }
    return $null
}

function Get-FailedCount {
    param([object[]]$Items)
    return @($Items | Where-Object { $_.Outcome -eq 'failed' }).Count
}

function Complete-ItemResult {
    param(
        [object]$Item,
        [string]$Outcome,
        [string]$Detail = ''
    )
    $Item.Outcome = $Outcome
    $Item.Detail = $Detail
}

function Invoke-TargetStop {
    param([object]$Item)
    $changed = Get-ChangedTargetResult -Item $Item
    if ($null -ne $changed) {
        return $changed
    }
    try {
        Stop-Process -Id $Item.TargetPid -Force -ErrorAction Stop
    } catch {
        $after = Get-ChangedTargetResult -Item $Item
        if ($null -ne $after) {
            return $after
        }
        $detail = if (Test-IsAccessDenied -ErrorRecord $_) { $script:DeniedDetail } else { $script:NotClosedDetail }
        return [pscustomobject]@{ Outcome = 'failed'; Detail = $detail }
    }
    return [pscustomobject]@{ Outcome = 'stopped'; Detail = '' }
}

function Open-LiveProcess {
    param([object]$Item)
    $changed = Get-ChangedTargetResult -Item $Item
    if ($null -ne $changed) {
        Complete-ItemResult -Item $Item -Outcome $changed.Outcome -Detail $changed.Detail
        return $null
    }
    $process = $null
    try {
        $process = [System.Diagnostics.Process]::GetProcessById($Item.TargetPid)
        $null = $process.Handle
    } catch {
        if ($null -ne $process) {
            $process.Dispose()
        }
        $result = if (Test-IsAccessDenied -ErrorRecord $_) { $script:OpenStateResults['denied'] } else { $script:OpenStateResults['exited'] }
        Complete-ItemResult -Item $Item -Outcome $result.Outcome -Detail $result.Detail
        return $null
    }
    $handle = [pscustomobject]@{ Item = $Item; Process = $process }
    $state = Get-HeldProcessState -Handle $handle
    if ($state -eq 'same') {
        return $handle
    }
    $process.Dispose()
    $result = $script:OpenStateResults[$state]
    Complete-ItemResult -Item $Item -Outcome $result.Outcome -Detail $result.Detail
    return $null
}

function Test-HasExited {
    param([object]$Process)
    try {
        $Process.Refresh()
        return $Process.HasExited
    } catch {
        return $false
    }
}

function Send-CloseRequest {
    param([object]$Process)
    try {
        return $Process.CloseMainWindow()
    } catch {
        return $false
    }
}

function Invoke-PoliteClose {
    param([object[]]$Items)
    $handles = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Items) {
        $handle = Open-LiveProcess -Item $item
        if ($null -eq $handle) {
            continue
        }
        $null = Send-CloseRequest -Process $handle.Process
        $handles.Add($handle)
    }
    return @($handles.ToArray())
}

function Wait-PoliteClose {
    param(
        [object[]]$Handles,
        [int]$Seconds
    )
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $pending = @($Handles)
    while ($pending.Count -gt 0 -and $watch.Elapsed.TotalSeconds -lt $Seconds) {
        Start-Sleep -Milliseconds $script:PollMilliseconds
        $pending = @($pending | Where-Object { -not (Test-HasExited -Process $_.Process) })
    }
    foreach ($handle in $Handles) {
        if ($pending -notcontains $handle) {
            Complete-ItemResult -Item $handle.Item -Outcome 'closed'
        }
    }
    return $pending
}

function Get-HeldProcessState {
    param([object]$Handle)
    try {
        $Handle.Process.Refresh()
        if ($Handle.Process.HasExited) {
            return 'exited'
        }
        $startTicks = $Handle.Process.StartTime.ToUniversalTime().Ticks
    } catch {
        if (Test-IsAccessDenied -ErrorRecord $_) {
            return 'denied'
        }
        if (Test-HasExited -Process $Handle.Process) {
            return 'exited'
        }
        return 'changed'
    }
    $createdTicks = (ConvertTo-UtcDateTime $Handle.Item.CreatedAt).Ticks
    if ([math]::Abs($startTicks - $createdTicks) -le $script:StartTimeToleranceTicks) {
        return 'same'
    }
    return 'changed'
}

function Invoke-HeldKill {
    param([object]$Handle)
    try {
        $Handle.Process.Kill()
    } catch {
        if (Test-HasExited -Process $Handle.Process) {
            return [pscustomobject]@{ Outcome = 'closed'; Detail = '' }
        }
        $detail = if (Test-IsAccessDenied -ErrorRecord $_) { $script:DeniedDetail } else { $script:NotClosedDetail }
        return [pscustomobject]@{ Outcome = 'failed'; Detail = $detail }
    }
    return [pscustomobject]@{ Outcome = 'forced'; Detail = '' }
}

function Invoke-ForceStop {
    param([object]$Handle)
    $state = Get-HeldProcessState -Handle $Handle
    $result = if ($state -eq 'same') { Invoke-HeldKill -Handle $Handle } else { [pscustomobject]$script:ForceStateResults[$state] }
    Complete-ItemResult -Item $Handle.Item -Outcome $result.Outcome -Detail $result.Detail
}

function ConvertTo-PlanItem {
    param(
        [object]$Row,
        [object]$Target,
        [object[]]$Records,
        [hashtable]$Context,
        [object]$Rules
    )
    $fresh = $Records | Where-Object { [int]$_.pid -eq [int]$Target.pid } | Select-Object -First 1
    $label = if ([int]$Row.count -eq 1) { [string]$Row.name } else { [System.IO.Path]::GetFileNameWithoutExtension([string]$Target.name) }
    $item = [pscustomobject]@{
        RowId = [string]$Row.id
        Label = $label
        TargetPid = [int]$Target.pid
        CreatedAt = $Target.createdAt
        Name = [string]$Target.name
        PrivateBytes = if ($null -eq $fresh) { [long]0 } else { [long]$fresh.privateBytes }
        HasWindow = if ($null -eq $fresh) { $false } else { [bool]$fresh.hasWindow }
        Outcome = 'confirmed'
        Detail = ''
    }
    if (Test-TargetStillValid -Target $Target -Category ([string]$Row.category) -Records $Records -Context $Context -Rules $Rules) {
        return $item
    }
    $item.Outcome = 'skipped'
    $item.Detail = if ($null -eq $fresh) { $script:GoneDetail } else { $script:ChangedDetail }
    return $item
}

function Get-RefusedEntry {
    param([int]$Count)
    $noun = if ($Count -eq 1) { 'choice' } else { 'choices' }
    return '{0} unknown {1} (not in the last scan)' -f $Count, $noun
}

function Get-NotClosedLine {
    param(
        [object[]]$Items,
        [int]$RefusedCount
    )
    $unclosed = @($Items | Where-Object { $_.Outcome -in @('skipped', 'failed') })
    $entries = @($unclosed | ForEach-Object { '{0} ({1})' -f $_.Label, $_.Detail })
    if ($RefusedCount -gt 0) {
        $entries += Get-RefusedEntry -Count $RefusedCount
    }
    if ($entries.Count -eq 0) {
        return $null
    }
    return 'Not closed: ' + ($entries -join ', ')
}

function Get-SummaryLines {
    param(
        [object]$Before,
        [object]$After,
        [object[]]$Items,
        [int]$RefusedCount
    )
    $freed = [math]::Max([long]0, [long]$Before.memoryUsedBytes - [long]$After.memoryUsedBytes)
    $closed = @($Items | Where-Object { $_.Outcome -in @('stopped', 'closed', 'forced') }).Count
    $forced = @($Items | Where-Object { $_.Outcome -eq 'forced' }).Count
    $skipped = @($Items | Where-Object { $_.Outcome -eq 'skipped' }).Count
    $failed = Get-FailedCount -Items $Items
    $lines = @(
        ('Programs: {0} -> {1} | Memory in use: {2} -> {3} (freed {4}) | CPU: {5}% -> {6}%' -f $Before.processCount, $After.processCount, (Format-Size $Before.memoryUsedBytes), (Format-Size $After.memoryUsedBytes), (Format-Size $freed), $Before.cpuLoadPercent, $After.cpuLoadPercent),
        ('Closed {0} ({1} needed force) | Skipped {2} | Failed {3}' -f $closed, $forced, $skipped, $failed)
    )
    $notClosed = Get-NotClosedLine -Items $Items -RefusedCount $RefusedCount
    if ($null -ne $notClosed) {
        $lines += $notClosed
    }
    return $lines
}

function Write-CloseLog {
    param(
        [string]$Path,
        [string[]]$RefusedIds,
        [object[]]$Items
    )
    foreach ($id in $RefusedIds) {
        Add-CloseLogLine -Path $Path -RowId $id -ProcessId '-' -Name '-' -Outcome 'refused' -PrivateBytes '-' -Detail 'unknown id'
    }
    foreach ($item in $Items) {
        Add-CloseLogLine -Path $Path -RowId $item.RowId -ProcessId ([string]$item.TargetPid) -Name $item.Name -Outcome $item.Outcome -PrivateBytes ([string]$item.PrivateBytes) -Detail $item.Detail
    }
}

function Invoke-WindowedItems {
    param(
        [object[]]$Items,
        [int]$Seconds
    )
    if ($Items.Count -eq 0) {
        return
    }
    $handles = @(Invoke-PoliteClose -Items $Items)
    $survivors = @(Wait-PoliteClose -Handles $handles -Seconds $Seconds)
    foreach ($handle in $survivors) {
        Invoke-ForceStop -Handle $handle
    }
    foreach ($handle in $handles) {
        $handle.Process.Dispose()
    }
}

function Invoke-ConfirmedItems {
    param(
        [object[]]$Items,
        [int]$PoliteSeconds
    )
    $confirmed = @($Items | Where-Object { $_.Outcome -eq 'confirmed' })
    foreach ($item in @($confirmed | Where-Object { -not $_.HasWindow })) {
        $result = Invoke-TargetStop -Item $item
        Complete-ItemResult -Item $item -Outcome $result.Outcome -Detail $result.Detail
    }
    Invoke-WindowedItems -Items @($confirmed | Where-Object { $_.HasWindow }) -Seconds $PoliteSeconds
}

if (-not (Test-IsWindows)) {
    Exit-WithError -Message "Unsupported OS: $([Environment]::OSVersion.Platform)" -Code 2
}
if ([string]::IsNullOrEmpty($RulesPath)) {
    $RulesPath = Join-Path $PSScriptRoot '..\rules\rules.json'
}
if ([string]::IsNullOrEmpty($StateDir)) {
    $StateDir = Join-Path $env:LOCALAPPDATA 'process-cleanup'
}

$requestedIds = @(ConvertTo-RequestedIds -Values $Ids)
if ($requestedIds.Count -eq 0) {
    Exit-WithError -Message 'Invalid argument: no ids' -Code 2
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

$snapshotPath = Join-Path $stateFolder 'snapshot.json'
$logPath = Join-Path $stateFolder 'close.log'
if (-not (Test-Path -LiteralPath $snapshotPath -PathType Leaf)) {
    Exit-WithError -Message "State folder refused: $stateFolder has no snapshot.json" -Code 3
}
$snapshot = Read-Snapshot -Path $snapshotPath
if ($null -eq $snapshot) {
    Exit-WithError -Message "State folder refused: $stateFolder snapshot.json is not valid" -Code 3
}

$sessionId = (Get-Process -Id $PID).SessionId
$ageMinutes = ([datetime]::UtcNow - (ConvertTo-UtcDateTime $snapshot.createdAt)).TotalMinutes
if ($ageMinutes -lt 0 -or $ageMinutes -gt $rules.thresholds.snapshotMaxAgeMinutes -or [int]$snapshot.sessionId -ne $sessionId) {
    Exit-WithError -Message "Snapshot too old or from another session: $snapshotPath. Run the scan again." -Code 6
}

$snapshotRows = @($snapshot.rows)
$knownIds = @($snapshotRows | ForEach-Object { [string]$_.id })
$refusedIds = @($requestedIds | Where-Object { $knownIds -notcontains $_ })
$selectedRows = @($snapshotRows | Where-Object { $requestedIds -contains [string]$_.id })

$first = @(Get-ProcessSample)
$window1 = Get-WindowInfo
Start-Sleep -Seconds $script:CloseSampleSeconds
$second = @(Get-ProcessSample)
$window2 = Get-WindowInfo
$records = @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @($window1, $window2))
$context = Get-ClassifyContext -Now ([datetime]::UtcNow) -CurrentSessionId $sessionId -SelfChain (Get-SelfChain -Sample $second -StopFolders $rules.resolvedProtectedPaths) -Focus ([string]$snapshot.focus) -SampleMs ($script:CloseSampleSeconds * $script:MillisecondsPerSecond) -ProcessorCount ([Environment]::ProcessorCount) -Records $records

$items = @(foreach ($row in $selectedRows) {
    foreach ($target in @($row.targets)) {
        ConvertTo-PlanItem -Row $row -Target $target -Records $records -Context $context -Rules $rules
    }
})

if ($DryRun) {
    $valid = @($items | Where-Object { $_.Outcome -eq 'confirmed' })
    $notClosed = Get-NotClosedLine -Items $items -RefusedCount $refusedIds.Count
    if ($null -ne $notClosed) {
        Write-Output $notClosed
    }
    $bytes = [long]($valid | Measure-Object -Property PrivateBytes -Sum).Sum
    Write-Output ('Dry run: nothing closed. Would close {0} programs, about {1}.' -f $valid.Count, (Format-Size $bytes))
    exit 0
}

$before = Get-SystemTotals -ProcessCount (Get-ProcessCount)
Add-CloseLogLine -Path $logPath -RowId '-' -ProcessId '-' -Name 'run' -Outcome 'start' -PrivateBytes '-' -Detail ('ids=' + ($requestedIds -join ','))
try {
    Invoke-ConfirmedItems -Items $items -PoliteSeconds $rules.thresholds.politeCloseSeconds
} finally {
    Write-CloseLog -Path $logPath -RefusedIds $refusedIds -Items $items
    Add-CloseLogLine -Path $logPath -RowId '-' -ProcessId '-' -Name 'run' -Outcome 'end' -PrivateBytes '-' -Detail ('failed=' + (Get-FailedCount -Items $items))
}
Start-Sleep -Seconds $script:AfterCloseWaitSeconds
$after = Get-SystemTotals -ProcessCount (Get-ProcessCount)

foreach ($line in (Get-SummaryLines -Before $before -After $after -Items $items -RefusedCount $refusedIds.Count)) {
    Write-Output $line
}
if ((Get-FailedCount -Items $items) -gt 0) {
    exit 1
}
exit 0
