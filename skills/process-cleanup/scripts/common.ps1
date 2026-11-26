Set-StrictMode -Version Latest

$script:ThresholdNames = @(
    'sampleSeconds', 'quietCpuMs', 'lifetimeCpuSharePercent', 'lifetimeIoBytesPerHour', 'leftoverMinAgeMinutes',
    'idleMinAgeMinutes', 'ownRowMinBytes', 'snapshotMaxAgeMinutes', 'politeCloseSeconds'
)
$script:CategoryIds = @('leftover', 'busy-leftover', 'not-responding', 'idle-background')
$script:StateFileNames = @('snapshot.json', 'close.log')
$script:BytesPerKilobyte = 1024
$script:BytesPerMegabyte = 1048576
$script:BytesPerGigabyte = 1073741824
$script:TicksPerMillisecond = 10000
$script:NativeProgramFilesVariable = 'ProgramW6432'

$script:RuleKeys = @('version', 'platform', 'thresholds', 'protectedNames', 'protectedPaths', 'leftoverTools', 'categories')
$script:LeftoverToolKeys = @('names', 'folders')
$script:CategoryKeys = @('id', 'label', 'recommended', 'grouped')
$script:GroupedCategoryIds = @('leftover', 'busy-leftover')
$script:RuleNamePattern = '^[a-z0-9._-]+$'
$script:MinimumTextLength = 3
$script:WholeRanges = [ordered]@{
    sampleSeconds = @(1, 30)
    quietCpuMs = @(0, 1000)
    leftoverMinAgeMinutes = @(0, [long]::MaxValue)
    idleMinAgeMinutes = @(0, [long]::MaxValue)
    ownRowMinBytes = @(0, [long]::MaxValue)
    snapshotMaxAgeMinutes = @(1, 120)
    politeCloseSeconds = @(1, 60)
}
$script:NumberRanges = [ordered]@{
    lifetimeCpuSharePercent = @(0, 5)
    lifetimeIoBytesPerHour = @(0, [double]::MaxValue)
}

function Test-IsWholeNumber {
    param([object]$Value)
    return ($Value -is [int]) -or ($Value -is [long])
}

function Test-IsJsonNumber {
    param([object]$Value)
    return (Test-IsWholeNumber -Value $Value) -or ($Value -is [double]) -or ($Value -is [decimal])
}

function Test-InRange {
    param(
        [object]$Value,
        [object[]]$Range
    )
    return ($Value -ge $Range[0]) -and ($Value -le $Range[1])
}

function Test-ExactProperties {
    param(
        [object]$Object,
        [string[]]$Names
    )
    if ($Object -isnot [System.Management.Automation.PSCustomObject]) {
        return $false
    }
    $actual = (@($Object.PSObject.Properties.Name) | Sort-Object) -join "`n"
    $expected = (@($Names) | Sort-Object) -join "`n"
    return $actual -ceq $expected
}

function Test-IsUniqueList {
    param([string[]]$Items)
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Items) {
        if (-not $seen.Add($item)) {
            return $false
        }
    }
    return $true
}

function Test-RuleNameList {
    param([object]$List)
    if ($List -isnot [array] -or $List.Count -lt 1) {
        return $false
    }
    foreach ($item in $List) {
        if ($item -isnot [string] -or $item -cnotmatch $script:RuleNamePattern) {
            return $false
        }
    }
    return Test-IsUniqueList -Items $List
}

function Test-RulePathList {
    param([object]$List)
    if ($List -isnot [array] -or $List.Count -lt 1) {
        return $false
    }
    foreach ($item in $List) {
        if ($item -isnot [string] -or $item.Length -lt $script:MinimumTextLength) {
            return $false
        }
    }
    return Test-IsUniqueList -Items $List
}

function Test-RuleThresholds {
    param([object]$Thresholds)
    if (-not (Test-ExactProperties -Object $Thresholds -Names $script:ThresholdNames)) {
        return $false
    }
    foreach ($name in $script:WholeRanges.Keys) {
        $value = $Thresholds.$name
        if (-not ((Test-IsWholeNumber -Value $value) -and (Test-InRange -Value $value -Range $script:WholeRanges[$name]))) {
            return $false
        }
    }
    foreach ($name in $script:NumberRanges.Keys) {
        $value = $Thresholds.$name
        if (-not ((Test-IsJsonNumber -Value $value) -and (Test-InRange -Value $value -Range $script:NumberRanges[$name]))) {
            return $false
        }
    }
    return $true
}

function Test-RuleCategory {
    param(
        [object]$Category,
        [string]$Id
    )
    if (-not (Test-ExactProperties -Object $Category -Names $script:CategoryKeys)) {
        return $false
    }
    if ($Category.id -isnot [string] -or $Category.id -cne $Id) {
        return $false
    }
    if ($Category.label -isnot [string] -or $Category.label.Length -lt $script:MinimumTextLength) {
        return $false
    }
    if ($Category.recommended -isnot [bool] -or $Category.grouped -isnot [bool]) {
        return $false
    }
    $isLeftover = $Id -eq 'leftover'
    return ($Category.recommended -eq $isLeftover) -and ($Category.grouped -eq ($script:GroupedCategoryIds -contains $Id))
}

function Test-RuleCategories {
    param([object]$Categories)
    if ($Categories -isnot [array] -or $Categories.Count -ne $script:CategoryIds.Count) {
        return $false
    }
    for ($index = 0; $index -lt $script:CategoryIds.Count; $index++) {
        if (-not (Test-RuleCategory -Category $Categories[$index] -Id $script:CategoryIds[$index])) {
            return $false
        }
    }
    return $true
}

function Test-RulesDocument {
    param([object]$Data)
    if (-not (Test-ExactProperties -Object $Data -Names $script:RuleKeys)) {
        return $false
    }
    if (-not (Test-IsWholeNumber -Value $Data.version) -or $Data.version -ne 1) {
        return $false
    }
    if ($Data.platform -isnot [string] -or $Data.platform -cne 'windows') {
        return $false
    }
    $tools = $Data.leftoverTools
    return (Test-RuleThresholds -Thresholds $Data.thresholds) -and
        (Test-RuleNameList -List $Data.protectedNames) -and
        (Test-RulePathList -List $Data.protectedPaths) -and
        (Test-ExactProperties -Object $tools -Names $script:LeftoverToolKeys) -and
        (Test-RuleNameList -List $tools.names) -and
        (Test-RulePathList -List $tools.folders) -and
        (Test-RuleCategories -Categories $Data.categories)
}

function Get-RuleTokenValue {
    param([string]$Name)
    if ($Name -eq 'ProgramFiles') {
        $native = [Environment]::GetEnvironmentVariable($script:NativeProgramFilesVariable)
        if (-not [string]::IsNullOrEmpty($native)) {
            return $native
        }
    }
    return [Environment]::GetEnvironmentVariable($Name)
}

function Expand-RuleToken {
    param([string]$Entry)
    $resolved = $Entry
    $tokenMatches = [regex]::Matches($Entry, '\$\{([A-Za-z_][A-Za-z0-9_()]*)\}')
    foreach ($tokenMatch in $tokenMatches) {
        $value = Get-RuleTokenValue -Name $tokenMatch.Groups[1].Value
        if ([string]::IsNullOrEmpty($value)) {
            return $null
        }
        $resolved = $resolved.Replace($tokenMatch.Value, $value)
    }
    return $resolved.Replace('/', '\')
}

function Expand-RulePathList {
    param([object[]]$Entries)
    return [string[]]@($Entries | ForEach-Object { Expand-RuleToken -Entry $_ } | Where-Object { $null -ne $_ })
}

function Get-ProcessCleanupRules {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Rules file invalid: $Path"
    }
    try {
        $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        $valid = Test-RulesDocument -Data $data
    } catch {
        $valid = $false
    }
    if (-not $valid) {
        throw "Rules file invalid: $Path"
    }
    $data | Add-Member -NotePropertyName resolvedProtectedPaths -NotePropertyValue (Expand-RulePathList -Entries $data.protectedPaths)
    $data | Add-Member -NotePropertyName resolvedLeftoverFolders -NotePropertyValue (Expand-RulePathList -Entries $data.leftoverTools.folders)
    return $data
}

function Exit-WithError {
    param(
        [string]$Message,
        [int]$Code
    )
    [Console]::Error.WriteLine($Message)
    exit $Code
}

function Test-IsWindows {
    return [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
}

function ConvertTo-UtcDateTime {
    param([object]$Value)
    if ($Value -is [datetime]) {
        return $Value.ToUniversalTime()
    }
    $styles = [Globalization.DateTimeStyles]::RoundtripKind
    return [datetime]::Parse([string]$Value, [CultureInfo]::InvariantCulture, $styles).ToUniversalTime()
}

function Format-UtcTimestamp {
    param([datetime]$Value)
    return $Value.ToUniversalTime().ToString('o', [CultureInfo]::InvariantCulture)
}

function Test-PathUnder {
    param(
        [string]$Path,
        [string]$Folder
    )
    return Test-IsUnderAnyFolder -Path $Path -Folders @($Folder)
}

function Test-IsUnderAnyFolder {
    param(
        [string]$Path,
        [string[]]$Folders
    )
    if ([string]::IsNullOrEmpty($Path)) {
        return $false
    }
    $normalPath = $Path.Replace('/', '\').TrimEnd('\')
    foreach ($folder in @($Folders)) {
        if ([string]::IsNullOrEmpty($folder)) {
            continue
        }
        $normalFolder = $folder.Replace('/', '\').TrimEnd('\')
        if ([string]::Equals($normalPath, $normalFolder, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ($normalPath.StartsWith($normalFolder + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Get-ProcessCount {
    return @(Get-CimInstance -ClassName Win32_Process -Property ProcessId).Count
}

function Get-ProcessSample {
    $properties = @(
        'ProcessId', 'ParentProcessId', 'Name', 'ExecutablePath', 'CreationDate', 'SessionId', 'KernelModeTime',
        'UserModeTime', 'ReadTransferCount', 'WriteTransferCount', 'OtherTransferCount', 'PrivatePageCount',
        'WorkingSetSize'
    )
    $processes = Get-CimInstance -ClassName Win32_Process -Property $properties
    foreach ($process in $processes) {
        if ($null -eq $process.CreationDate) {
            continue
        }
        $path = if ([string]::IsNullOrEmpty($process.ExecutablePath)) { $null } else { [string]$process.ExecutablePath }
        $cpuTicks = [long]$process.KernelModeTime + [long]$process.UserModeTime
        $ioBytes = [long]$process.ReadTransferCount + [long]$process.WriteTransferCount
        [pscustomobject]@{
            pid = [int]$process.ProcessId
            parentPid = [int]$process.ParentProcessId
            name = [string]$process.Name
            path = $path
            createdAt = Format-UtcTimestamp $process.CreationDate
            sessionId = [int]$process.SessionId
            cpuMs = [long][math]::Floor($cpuTicks / $script:TicksPerMillisecond)
            ioBytes = $ioBytes
            ioAllBytes = $ioBytes + [long]$process.OtherTransferCount
            privateBytes = [long]$process.PrivatePageCount
            workingSetBytes = [long]$process.WorkingSetSize
        }
    }
}

function Get-WindowInfo {
    $table = @{}
    foreach ($process in Get-Process) {
        try {
            if ($process.MainWindowHandle -eq [IntPtr]::Zero) {
                continue
            }
            $table[[int]$process.Id] = [bool]$process.Responding
        } catch {
            continue
        }
    }
    return $table
}

function Get-SelfChain {
    param(
        [object[]]$Sample,
        [string[]]$StopFolders
    )
    $byId = @{}
    foreach ($record in $Sample) {
        $byId[[int]$record.pid] = $record
    }
    $chain = [System.Collections.Generic.List[int]]::new()
    $chain.Add($PID)
    $current = $byId[$PID]
    while ($null -ne $current) {
        $parent = $byId[[int]$current.parentPid]
        if ($null -eq $parent -or $chain.Contains([int]$parent.pid)) {
            break
        }
        if ((ConvertTo-UtcDateTime $parent.createdAt) -gt (ConvertTo-UtcDateTime $current.createdAt)) {
            break
        }
        if (Test-IsUnderAnyFolder -Path $parent.path -Folders $StopFolders) {
            break
        }
        $chain.Add([int]$parent.pid)
        $current = $parent
    }
    return [int[]]$chain.ToArray()
}

function Get-FriendlyName {
    param([string]$Path)
    $fallback = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    try {
        $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
    } catch {
        return $fallback
    }
    foreach ($candidate in @($info.FileDescription, $info.ProductName)) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            return $candidate.Trim()
        }
    }
    return $fallback
}

function Get-SystemTotals {
    param([int]$ProcessCount)
    $system = Get-CimInstance -ClassName Win32_OperatingSystem -Property TotalVisibleMemorySize, FreePhysicalMemory
    $totalBytes = [long]$system.TotalVisibleMemorySize * $script:BytesPerKilobyte
    $freeBytes = [long]$system.FreePhysicalMemory * $script:BytesPerKilobyte
    $loads = @(Get-CimInstance -ClassName Win32_Processor -Property LoadPercentage | ForEach-Object { [int]$_.LoadPercentage })
    $averageLoad = [double]($loads | Measure-Object -Average).Average
    return [ordered]@{
        processCount = $ProcessCount
        memoryUsedBytes = $totalBytes - $freeBytes
        memoryTotalBytes = $totalBytes
        cpuLoadPercent = [int][math]::Round($averageLoad)
    }
}

function Format-Size {
    param([long]$Bytes)
    if ($Bytes -lt $script:BytesPerGigabyte) {
        return '{0} MB' -f [math]::Round($Bytes / $script:BytesPerMegabyte)
    }
    return '{0} GB' -f ($Bytes / $script:BytesPerGigabyte).ToString('0.0', [CultureInfo]::InvariantCulture)
}

function Write-JsonFile {
    param(
        [object]$InputObject,
        [string]$Path
    )
    $json = ConvertTo-Json -InputObject $InputObject -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding $false))
}

function Add-CloseLogLine {
    param(
        [string]$Path,
        [string]$RowId,
        [string]$ProcessId,
        [string]$Name,
        [string]$Outcome,
        [string]$PrivateBytes,
        [string]$Detail
    )
    $values = @($RowId, $ProcessId, $Name, $Outcome, $PrivateBytes, $Detail) | ForEach-Object { $_ -replace '[\t\r\n]', ' ' }
    $columns = @(Format-UtcTimestamp ([datetime]::UtcNow)) + $values
    $line = ($columns -join "`t") + "`r`n"
    [System.IO.File]::AppendAllText($Path, $line, (New-Object System.Text.UTF8Encoding $false))
}

function Get-TempRoots {
    $roots = [System.Collections.Generic.List[string]]::new()
    foreach ($name in @('TEMP', 'TMP')) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not [string]::IsNullOrEmpty($value)) {
            $roots.Add($value)
        }
    }
    $localAppData = [Environment]::GetEnvironmentVariable('LOCALAPPDATA')
    if (-not [string]::IsNullOrEmpty($localAppData)) {
        $roots.Add((Join-Path $localAppData 'Temp'))
    }
    $systemRoot = [Environment]::GetEnvironmentVariable('SystemRoot')
    if (-not [string]::IsNullOrEmpty($systemRoot)) {
        $roots.Add((Join-Path $systemRoot 'Temp'))
    }
    return [string[]]@($roots)
}

function ConvertTo-LongPath {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        return (Get-Item -LiteralPath $Path -Force).FullName
    }
    $parent = Split-Path -Parent $Path
    if ([string]::IsNullOrEmpty($parent)) {
        return $Path
    }
    return Join-Path (ConvertTo-LongPath -Path $parent) (Split-Path -Leaf $Path)
}

function Test-IsTempPath {
    param([string]$Path)
    $longPath = ConvertTo-LongPath -Path $Path
    foreach ($root in (Get-TempRoots)) {
        if (Test-PathUnder -Path $longPath -Folder (ConvertTo-LongPath -Path $root)) {
            return $true
        }
    }
    return $false
}

function Test-TrustedStateItem {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        return $null
    }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint) {
        return 'is a link'
    }
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        Import-Module Microsoft.PowerShell.Security -RequiredVersion 3.0.0.0 -ErrorAction SilentlyContinue
    }
    $owner = (Get-Acl -LiteralPath $Path).GetOwner([System.Security.Principal.SecurityIdentifier])
    $administrators = New-Object System.Security.Principal.SecurityIdentifier ([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    if (($owner.Value -eq $currentUser.Value) -or ($owner.Value -eq $administrators.Value)) {
        return $null
    }
    return 'is not owned by the current user'
}

function Resolve-StateDir {
    param([string]$Path)
    $absolute = [System.IO.Path]::GetFullPath($Path)
    if ([string]::Equals([System.IO.Path]::GetPathRoot($absolute), $absolute, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "State folder refused: $absolute is a drive root"
    }
    $full = $absolute.TrimEnd('\')
    if (Test-IsTempPath -Path $full) {
        throw "State folder refused: $full is inside a Temp folder"
    }
    $reason = Test-TrustedStateItem -Path $full
    if ($null -ne $reason) {
        throw "State folder refused: $full $reason"
    }
    foreach ($file in $script:StateFileNames) {
        $reason = Test-TrustedStateItem -Path (Join-Path $full $file)
        if ($null -ne $reason) {
            throw "State folder refused: $full $file $reason"
        }
    }
    try {
        [System.IO.Directory]::CreateDirectory($full) | Out-Null
    } catch {
        throw "State folder refused: $full cannot be created"
    }
    return $full
}
