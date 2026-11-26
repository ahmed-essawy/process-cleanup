Set-StrictMode -Version Latest

$script:MinutesPerHour = 60
$script:MillisecondsPerMinute = 60000
$script:FullSharePercent = 100
$script:MaxAncestorDepth = 64
$script:CpuPercentDecimals = 1
$script:ConsoleHostName = 'conhost'

function Get-ClassifyContext {
    param(
        [object]$Now,
        [int]$CurrentSessionId,
        [int[]]$SelfChain,
        [string]$Focus,
        [long]$SampleMs,
        [int]$ProcessorCount,
        [object[]]$Records
    )
    $byPid = @{}
    foreach ($record in $Records) {
        $byPid[[int]$record.pid] = $record
    }
    $childrenByPid = @{}
    $orphanByPid = @{}
    foreach ($record in $Records) {
        $isOrphan = Test-IsOrphan -Record $record -ByPid $byPid
        $orphanByPid[[int]$record.pid] = $isOrphan
        if ($isOrphan) {
            continue
        }
        $parentPid = [int]$record.parentPid
        if (-not $childrenByPid.ContainsKey($parentPid)) {
            $childrenByPid[$parentPid] = [System.Collections.Generic.List[object]]::new()
        }
        $childrenByPid[$parentPid].Add($record)
    }
    return @{
        now = ConvertTo-UtcDateTime $Now
        currentSessionId = $CurrentSessionId
        selfChain = [int[]]@($SelfChain)
        focus = $Focus
        sampleMs = $SampleMs
        processorCount = $ProcessorCount
        byPid = $byPid
        childrenByPid = $childrenByPid
        orphanByPid = $orphanByPid
    }
}

function Get-RespondingChecks {
    param(
        [int]$ProcessId,
        [hashtable[]]$WindowInfo
    )
    $checks = foreach ($table in $WindowInfo) {
        if ($table.ContainsKey($ProcessId)) { [bool]$table[$ProcessId] } else { $true }
    }
    return @($checks)
}

function Test-HasWindow {
    param(
        [int]$ProcessId,
        [hashtable[]]$WindowInfo
    )
    foreach ($table in $WindowInfo) {
        if ($table.ContainsKey($ProcessId)) {
            return $true
        }
    }
    return $false
}

function ConvertTo-MergedRecord {
    param(
        [object]$First,
        [object]$Second,
        [hashtable[]]$WindowInfo
    )
    $processId = [int]$Second.pid
    $hasWindow = Test-HasWindow -ProcessId $processId -WindowInfo $WindowInfo
    $checks = if ($hasWindow) { Get-RespondingChecks -ProcessId $processId -WindowInfo $WindowInfo } else { @() }
    return [pscustomobject]@{
        pid = $processId
        parentPid = $Second.parentPid
        name = $Second.name
        path = $Second.path
        createdAt = $Second.createdAt
        sessionId = $Second.sessionId
        cpuMs = $Second.cpuMs
        cpuDeltaMs = $Second.cpuMs - $First.cpuMs
        ioDeltaBytes = $Second.ioAllBytes - $First.ioAllBytes
        ioBytes = $Second.ioBytes
        privateBytes = $Second.privateBytes
        workingSetBytes = $Second.workingSetBytes
        hasWindow = $hasWindow
        respondingChecks = $checks
    }
}

function Merge-ProcessSamples {
    param(
        [object[]]$First,
        [object[]]$Second,
        [hashtable[]]$WindowInfo
    )
    $firstByPid = @{}
    foreach ($entry in $First) {
        $firstByPid[[int]$entry.pid] = $entry
    }
    foreach ($entry in $Second) {
        $earlier = $firstByPid[[int]$entry.pid]
        if ($null -eq $earlier) {
            continue
        }
        if ($earlier.createdAt -cne $entry.createdAt -and (ConvertTo-UtcDateTime $earlier.createdAt).Ticks -ne (ConvertTo-UtcDateTime $entry.createdAt).Ticks) {
            continue
        }
        ConvertTo-MergedRecord -First $earlier -Second $entry -WindowInfo $WindowInfo
    }
}

function Test-IsOrphan {
    param(
        [object]$Record,
        [hashtable]$ByPid
    )
    $parent = $ByPid[[int]$Record.parentPid]
    if ($null -eq $parent) {
        return $true
    }
    return (ConvertTo-UtcDateTime $parent.createdAt) -gt (ConvertTo-UtcDateTime $Record.createdAt)
}

function Test-IsProtectedPath {
    param(
        [string]$Path,
        [object]$Rules
    )
    return Test-IsUnderAnyFolder -Path $Path -Folders $Rules.resolvedProtectedPaths
}

function Get-ExecutableBaseName {
    param([object]$Record)
    if ([string]::IsNullOrEmpty($Record.name)) {
        return $null
    }
    return [System.IO.Path]::GetFileNameWithoutExtension($Record.name).ToLowerInvariant()
}

function Test-IsInSelfChain {
    param(
        [object]$Record,
        [hashtable]$Context
    )
    $current = $Record
    for ($depth = 0; $depth -lt $script:MaxAncestorDepth; $depth++) {
        if ($Context.selfChain -contains [int]$current.pid) {
            return $true
        }
        $parent = $Context.byPid[[int]$current.parentPid]
        if ($null -eq $parent) {
            return $false
        }
        if ((ConvertTo-UtcDateTime $parent.createdAt) -gt (ConvertTo-UtcDateTime $current.createdAt)) {
            return $false
        }
        $current = $parent
    }
    return $false
}

function Get-ProtectionReason {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    if ($Record.sessionId -eq 0) {
        return 'session-0'
    }
    if ($Record.sessionId -ne $Context.currentSessionId) {
        return 'other-session'
    }
    if ([string]::IsNullOrEmpty($Record.path)) {
        return 'unknown-path'
    }
    if (Test-IsProtectedPath -Path $Record.path -Rules $Rules) {
        return 'protected-path'
    }
    $baseName = Get-ExecutableBaseName -Record $Record
    if ($null -eq $baseName -or $Rules.protectedNames -contains $baseName) {
        return 'protected-name'
    }
    if (Test-IsInSelfChain -Record $Record -Context $Context) {
        return 'self-chain'
    }
    return $null
}

function Get-AgeMinutes {
    param(
        [object]$Record,
        [hashtable]$Context
    )
    return [double]($Context.now - (ConvertTo-UtcDateTime $Record.createdAt)).TotalMinutes
}

function Get-LifetimeSharePercent {
    param(
        [object]$Record,
        [hashtable]$Context
    )
    $age = Get-AgeMinutes -Record $Record -Context $Context
    if ($age -le 0) {
        return $script:FullSharePercent
    }
    return $Record.cpuMs / ($age * $script:MillisecondsPerMinute) * $script:FullSharePercent
}

function Test-IsQuietNow {
    param(
        [object]$Record,
        [object]$Rules
    )
    return $Record.cpuDeltaMs -le $Rules.thresholds.quietCpuMs -and $Record.ioDeltaBytes -eq 0
}

function Get-LifetimeIoBytesPerHour {
    param(
        [object]$Record,
        [hashtable]$Context
    )
    $age = Get-AgeMinutes -Record $Record -Context $Context
    if ($age -le 0) {
        return [double]::MaxValue
    }
    return $Record.ioBytes / ($age / $script:MinutesPerHour)
}

function Test-IsLeftoverTool {
    param(
        [object]$Record,
        [object]$Rules
    )
    if ([string]::IsNullOrEmpty($Record.path)) {
        return $false
    }
    if ($Rules.leftoverTools.names -cnotcontains (Get-ExecutableBaseName -Record $Record)) {
        return $false
    }
    $directory = [System.IO.Path]::GetDirectoryName($Record.path).TrimEnd('\')
    foreach ($folder in $Rules.resolvedLeftoverFolders) {
        if ([string]::Equals($directory, $folder.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Test-HasNonLeftoverChild {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    $children = $Context.childrenByPid[[int]$Record.pid]
    if ($null -eq $children) {
        return $false
    }
    foreach ($child in $children) {
        if (-not (Test-IsLeftoverTool -Record $child -Rules $Rules) -and (Get-ExecutableBaseName -Record $child) -ne $script:ConsoleHostName) {
            return $true
        }
    }
    return $false
}

function Test-IsLeftoverCandidate {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    if ($Record.hasWindow -or -not $Context.orphanByPid[[int]$Record.pid]) {
        return $false
    }
    if (-not (Test-IsLeftoverTool -Record $Record -Rules $Rules)) {
        return $false
    }
    if (Test-HasNonLeftoverChild -Record $Record -Context $Context -Rules $Rules) {
        return $false
    }
    return (Get-AgeMinutes -Record $Record -Context $Context) -ge $Rules.thresholds.leftoverMinAgeMinutes
}

function Test-IsQuietOverLife {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    if ((Get-LifetimeSharePercent -Record $Record -Context $Context) -gt $Rules.thresholds.lifetimeCpuSharePercent) {
        return $false
    }
    return (Get-LifetimeIoBytesPerHour -Record $Record -Context $Context) -le $Rules.thresholds.lifetimeIoBytesPerHour
}

function Test-IsNotResponding {
    param([object]$Record)
    if (-not $Record.hasWindow) {
        return $false
    }
    $checks = @($Record.respondingChecks)
    return $checks.Count -eq 2 -and -not $checks[0] -and -not $checks[1]
}

function Test-IsIdleBackground {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    if ($Record.hasWindow -or $Record.privateBytes -lt $Rules.thresholds.ownRowMinBytes) {
        return $false
    }
    if ((Get-AgeMinutes -Record $Record -Context $Context) -lt $Rules.thresholds.idleMinAgeMinutes) {
        return $false
    }
    if (-not (Test-IsQuietNow -Record $Record -Rules $Rules) -or (Test-IsLeftoverTool -Record $Record -Rules $Rules)) {
        return $false
    }
    if (-not $Context.orphanByPid[[int]$Record.pid]) {
        return $false
    }
    return (Get-LifetimeIoBytesPerHour -Record $Record -Context $Context) -le $Rules.thresholds.lifetimeIoBytesPerHour
}

function Get-LeftoverCategory {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    if ((Test-IsQuietNow -Record $Record -Rules $Rules) -and (Test-IsQuietOverLife -Record $Record -Context $Context -Rules $Rules)) {
        return 'leftover'
    }
    return 'busy-leftover'
}

function Get-ProcessCategory {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    $category = Get-CandidateCategory -Record $Record -Context $Context -Rules $Rules
    if ($null -eq $category) {
        return $null
    }
    if ($null -ne (Get-ProtectionReason -Record $Record -Context $Context -Rules $Rules)) {
        return $null
    }
    return $category
}

function Get-CandidateCategory {
    param(
        [object]$Record,
        [hashtable]$Context,
        [object]$Rules
    )
    if (Test-IsLeftoverCandidate -Record $Record -Context $Context -Rules $Rules) {
        return Get-LeftoverCategory -Record $Record -Context $Context -Rules $Rules
    }
    if (Test-IsNotResponding -Record $Record) {
        return 'not-responding'
    }
    if (Test-IsIdleBackground -Record $Record -Context $Context -Rules $Rules) {
        return 'idle-background'
    }
    return $null
}

function ConvertTo-RowTarget {
    param([object]$Record)
    return [ordered]@{
        pid = [int]$Record.pid
        createdAt = Format-UtcTimestamp (ConvertTo-UtcDateTime $Record.createdAt)
        name = $Record.name
        path = $Record.path
    }
}

function Get-CpuPercent {
    param(
        [object]$Record,
        [hashtable]$Context
    )
    $capacityMs = [double]$Context.sampleMs * [double]$Context.processorCount
    if ($capacityMs -eq 0) {
        return [double]0
    }
    return [double]$Record.cpuDeltaMs / $capacityMs * $script:FullSharePercent
}

function Get-OrderedCleanupRows {
    param(
        [object[]]$Rows,
        [hashtable]$Context,
        [object]$Rules
    )
    $order = @($Rules.categories | ForEach-Object { $_.id })
    $byCategory = @{ Expression = { $order.IndexOf($_.category) } }
    $byCpu = @{ Expression = { $_.cpuPercent }; Descending = $true }
    $byFrees = @{ Expression = { $_.freesBytes }; Descending = $true }
    $byId = @{ Expression = { $_.id } }
    $keys = if ($Context.focus -eq 'cpu') { @($byCategory, $byCpu, $byFrees, $byId) } else { @($byCategory, $byFrees, $byId) }
    return @($Rows | Sort-Object $keys)
}

$script:BusyLeftoverCategory = 'busy-leftover'
$script:GroupRowReasons = @{
    'leftover' = 'Left behind by a closed terminal, idle'
    'busy-leftover' = 'Left behind by a closed terminal, still active'
}
$script:SingleRowReasons = @{
    'not-responding' = 'Not responding'
    'idle-background' = 'Quiet during the check'
}
$script:AcceptedAtClose = @{
    'busy-leftover' = @('busy-leftover', 'leftover')
}

function Get-CategoryDefinition {
    param(
        [string]$Category,
        [object]$Rules
    )
    return $Rules.categories | Where-Object { $_.id -eq $Category } | Select-Object -First 1
}

function ConvertTo-SingleRow {
    param(
        [object]$Record,
        [string]$Category,
        [hashtable]$Context,
        [object]$Rules
    )
    $definition = Get-CategoryDefinition -Category $Category -Rules $Rules
    return [ordered]@{
        id = 'p{0}-{1}' -f [int]$Record.pid, (ConvertTo-UtcDateTime $Record.createdAt).Ticks
        category = $Category
        name = [System.IO.Path]::GetFileNameWithoutExtension($Record.name)
        reason = $script:SingleRowReasons[$Category]
        count = 1
        freesBytes = [long]$Record.privateBytes
        cpuPercent = [math]::Round((Get-CpuPercent -Record $Record -Context $Context), $script:CpuPercentDecimals)
        recommended = [bool]$definition.recommended
        targets = @(ConvertTo-RowTarget -Record $Record)
    }
}

function Get-GroupRowKey {
    param(
        [object]$Record,
        [string]$Category,
        [object]$Rules
    )
    if (-not (Get-CategoryDefinition -Category $Category -Rules $Rules).grouped) {
        return $null
    }
    if ($Category -eq $script:BusyLeftoverCategory) {
        return '{0}-{1}' -f $Category, (Get-ExecutableBaseName -Record $Record)
    }
    return $Category
}

function Get-GroupRowName {
    param(
        [string]$Category,
        [object[]]$Members,
        [object]$Rules
    )
    if ($Category -eq $script:BusyLeftoverCategory) {
        return Get-ExecutableBaseName -Record $Members[0]
    }
    return (Get-CategoryDefinition -Category $Category -Rules $Rules).label
}

function ConvertTo-GroupRow {
    param(
        [string]$Id,
        [string]$Category,
        [object[]]$Members,
        [hashtable]$Context,
        [object]$Rules
    )
    $cpuTotal = [double](@($Members | ForEach-Object { Get-CpuPercent -Record $_ -Context $Context }) | Measure-Object -Sum).Sum
    return [ordered]@{
        id = $Id
        category = $Category
        name = Get-GroupRowName -Category $Category -Members $Members -Rules $Rules
        reason = $script:GroupRowReasons[$Category]
        count = $Members.Count
        freesBytes = [long]($Members | Measure-Object -Property privateBytes -Sum).Sum
        cpuPercent = [math]::Round($cpuTotal, $script:CpuPercentDecimals)
        recommended = [bool](Get-CategoryDefinition -Category $Category -Rules $Rules).recommended
        targets = @($Members | Sort-Object { [int]$_.pid } | ForEach-Object { ConvertTo-RowTarget -Record $_ })
    }
}

function ConvertTo-CleanupRows {
    param(
        [object[]]$Records,
        [hashtable]$Context,
        [object]$Rules
    )
    $groups = [ordered]@{}
    $groupCategories = @{}
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($record in $Records) {
        $category = Get-ProcessCategory -Record $record -Context $Context -Rules $Rules
        if ($null -eq $category) {
            continue
        }
        $key = Get-GroupRowKey -Record $record -Category $category -Rules $Rules
        if ($null -eq $key) {
            $rows.Add((ConvertTo-SingleRow -Record $record -Category $category -Context $Context -Rules $Rules))
            continue
        }
        if (-not $groups.Contains($key)) {
            $groups[$key] = [System.Collections.Generic.List[object]]::new()
            $groupCategories[$key] = $category
        }
        $groups[$key].Add($record)
    }
    foreach ($key in $groups.Keys) {
        $rows.Add((ConvertTo-GroupRow -Id $key -Category $groupCategories[$key] -Members $groups[$key].ToArray() -Context $Context -Rules $Rules))
    }
    return @(Get-OrderedCleanupRows -Rows $rows.ToArray() -Context $Context -Rules $Rules)
}

function Get-AcceptedCategories {
    param([string]$Category)
    if ($script:AcceptedAtClose.ContainsKey($Category)) {
        return $script:AcceptedAtClose[$Category]
    }
    return @($Category)
}

function Test-TargetStillValid {
    param(
        [object]$Target,
        [string]$Category,
        [object[]]$Records,
        [hashtable]$Context,
        [object]$Rules
    )
    $targetTicks = (ConvertTo-UtcDateTime $Target.createdAt).Ticks
    $record = $Records | Where-Object { [int]$_.pid -eq [int]$Target.pid -and (ConvertTo-UtcDateTime $_.createdAt).Ticks -eq $targetTicks } | Select-Object -First 1
    if ($null -eq $record) {
        return $false
    }
    return (Get-AcceptedCategories -Category $Category) -contains (Get-ProcessCategory -Record $record -Context $Context -Rules $Rules)
}
