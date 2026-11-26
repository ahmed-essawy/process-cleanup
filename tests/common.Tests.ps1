BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function Get-ThrownMessage {
        param([scriptblock]$Action)
        try {
            & $Action
        } catch {
            return $_.Exception.Message
        }
        return $null
    }

    function Add-StateJunction {
        param([string]$Link, [string]$Target)
        New-Item -ItemType Junction -Path $Link -Target $Target | Out-Null
        $script:Junctions.Add($Link)
    }

    function Write-SnapshotFor {
        param([int]$TargetPid, [string]$CreatedAt)
        $target = [ordered]@{ pid = $TargetPid; createdAt = $CreatedAt; name = 'pwsh.exe'; path = $null }
        $row = [ordered]@{ id = 'leftover'; targets = @($target) }
        $path = Join-Path $script:sb.Root 'snapshot.json'
        Write-JsonFile -InputObject ([ordered]@{ schemaVersion = 1; rows = @($row) }) -Path $path
        return $path
    }
}

Describe 'common helpers' {
    BeforeEach {
        $script:sb = Initialize-TestSandbox
        $script:Junctions = [System.Collections.Generic.List[string]]::new()
    }
    AfterEach {
        foreach ($junction in $script:Junctions) {
            if (Test-Path -LiteralPath $junction) {
                [System.IO.Directory]::Delete($junction)
            }
        }
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'Expand-RuleToken expands <Token>' -ForEach @(
        @{ Token = 'SystemRoot' }
        @{ Token = 'ProgramFiles' }
        @{ Token = 'ProgramFiles(x86)' }
        @{ Token = 'ProgramData' }
        @{ Token = 'LOCALAPPDATA' }
        @{ Token = 'APPDATA' }
        @{ Token = 'USERPROFILE' }
    ) {
        Expand-RuleToken -Entry ('${' + $Token + '}/x') | Should -BeExactly ([Environment]::GetEnvironmentVariable($Token) + '\x')
    }

    It 'Expand-RuleToken drops an entry whose token is empty' {
        $saved = [Environment]::GetEnvironmentVariable('APPDATA')
        try {
            [Environment]::SetEnvironmentVariable('APPDATA', '', 'Process')
            Expand-RuleToken -Entry '${APPDATA}/x' | Should -BeNullOrEmpty
        } finally {
            [Environment]::SetEnvironmentVariable('APPDATA', $saved, 'Process')
        }
    }

    It 'Expand-RuleToken drops an entry whose token is unset' {
        Expand-RuleToken -Entry '${PROCESS_CLEANUP_UNSET_TOKEN}/x' | Should -BeNullOrEmpty
    }

    It 'Expand-RuleToken turns forward slashes into backslashes' {
        Expand-RuleToken -Entry 'C:/msys64/usr/bin' | Should -BeExactly 'C:\msys64\usr\bin'
    }

    It 'M7 Expand-RuleToken uses ProgramW6432 for ProgramFiles when it is set' {
        $savedNative = [Environment]::GetEnvironmentVariable('ProgramW6432')
        $savedPlain = [Environment]::GetEnvironmentVariable('ProgramFiles')
        try {
            [Environment]::SetEnvironmentVariable('ProgramW6432', 'C:\PF64', 'Process')
            [Environment]::SetEnvironmentVariable('ProgramFiles', 'C:\PF86', 'Process')
            Expand-RuleToken -Entry '${ProgramFiles}/Git' | Should -BeExactly 'C:\PF64\Git'
        } finally {
            [Environment]::SetEnvironmentVariable('ProgramW6432', $savedNative, 'Process')
            [Environment]::SetEnvironmentVariable('ProgramFiles', $savedPlain, 'Process')
        }
    }

    It 'M7 Expand-RuleToken uses ProgramFiles when ProgramW6432 is empty' {
        $savedNative = [Environment]::GetEnvironmentVariable('ProgramW6432')
        $savedPlain = [Environment]::GetEnvironmentVariable('ProgramFiles')
        try {
            [Environment]::SetEnvironmentVariable('ProgramW6432', '', 'Process')
            [Environment]::SetEnvironmentVariable('ProgramFiles', 'C:\PF86', 'Process')
            Expand-RuleToken -Entry '${ProgramFiles}/Git' | Should -BeExactly 'C:\PF86\Git'
        } finally {
            [Environment]::SetEnvironmentVariable('ProgramW6432', $savedNative, 'Process')
            [Environment]::SetEnvironmentVariable('ProgramFiles', $savedPlain, 'Process')
        }
    }

    It 'Format-Size gives MB below 1 GB' {
        Format-Size -Bytes 0 | Should -BeExactly '0 MB'
        Format-Size -Bytes 524288000 | Should -BeExactly '500 MB'
        Format-Size -Bytes 1073741823 | Should -BeExactly '1024 MB'
    }

    It 'Format-Size gives GB with one decimal from 1 GB' {
        Format-Size -Bytes 1073741824 | Should -BeExactly '1.0 GB'
        Format-Size -Bytes 26951761920 | Should -BeExactly '25.1 GB'
    }

    It 'Test-PathUnder matches the folder itself and paths below it, ignoring case' {
        Test-PathUnder -Path 'C:\Program Files\Git\usr\bin\tail.exe' -Folder 'c:/program files/git' | Should -BeTrue
        Test-PathUnder -Path 'C:\Program Files\Git' -Folder 'C:\Program Files\Git' | Should -BeTrue
    }

    It 'Test-PathUnder does not match a sibling folder with the same prefix' {
        Test-PathUnder -Path 'C:\Program Files\Git2\x.exe' -Folder 'C:\Program Files\Git' | Should -BeFalse
        Test-PathUnder -Path '' -Folder 'C:\Program Files\Git' | Should -BeFalse
    }

    It 'I5 speed Test-IsUnderAnyFolder matches a folder or a path below it, ignoring case and slash style' {
        Test-IsUnderAnyFolder -Path 'C:\Program Files\Git\usr\bin\tail.exe' -Folders @('C:\Other', 'c:/program files/git/') | Should -BeTrue
        Test-IsUnderAnyFolder -Path 'C:\Program Files\Git' -Folders @('C:\Program Files\Git') | Should -BeTrue
    }

    It 'I5 speed Test-IsUnderAnyFolder skips an empty folder entry and checks the next one' {
        Test-IsUnderAnyFolder -Path 'C:\Tools\x.exe' -Folders @('', 'C:\Tools') | Should -BeTrue
        Test-IsUnderAnyFolder -Path 'C:\Tools\x.exe' -Folders @('') | Should -BeFalse
    }

    It 'I5 speed Test-IsUnderAnyFolder is false for an empty path, a sibling prefix or no folders' {
        Test-IsUnderAnyFolder -Path '' -Folders @('C:\Tools') | Should -BeFalse
        Test-IsUnderAnyFolder -Path 'C:\Tools2\x.exe' -Folders @('C:\Tools') | Should -BeFalse
        Test-IsUnderAnyFolder -Path 'C:\Tools\x.exe' -Folders @() | Should -BeFalse
    }

    It 'I5 speed Test-IsUnderAnyFolder compares in place without a call per folder' {
        Mock Test-PathUnder { $true }
        Test-IsUnderAnyFolder -Path 'C:\Tools2\x.exe' -Folders @('C:\Tools', 'C:\Other') | Should -BeFalse
        Should -Invoke Test-PathUnder -Times 0 -Exactly
    }

    It 'ConvertTo-UtcDateTime reads a round-trip string and a DateTime to the same ticks' {
        $text = '2026-11-25T12:00:00.1234567Z'
        $parsed = [datetime]::Parse($text, [CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        $fromString = ConvertTo-UtcDateTime $text
        $fromDate = ConvertTo-UtcDateTime $parsed
        $fromString.Ticks | Should -Be $fromDate.Ticks
        $fromString.Kind | Should -Be ([DateTimeKind]::Utc)
        $fromDate.Kind | Should -Be ([DateTimeKind]::Utc)
    }

    It 'Format-UtcTimestamp writes the round-trip UTC format' {
        $value = [datetime]::new(2026, 11, 25, 12, 0, 0, [DateTimeKind]::Utc)
        Format-UtcTimestamp -Value $value | Should -BeExactly '2026-11-25T12:00:00.0000000Z'
    }

    It 'S11 Resolve-StateDir creates a missing folder' {
        $path = Join-Path $script:sb.Root 'newstate'
        $resolved = Resolve-StateDir -Path $path
        $resolved | Should -BeExactly ([System.IO.Path]::GetFullPath($path))
        Test-Path -LiteralPath $path -PathType Container | Should -BeTrue
    }

    It 'S11 Resolve-StateDir refuses a folder under TEMP' {
        $path = Join-Path $env:TEMP ('pc-state-' + [guid]::NewGuid().ToString('N'))
        Get-ThrownMessage { Resolve-StateDir -Path $path } | Should -Match '^State folder refused: .* is inside a Temp folder$'
        Test-Path -LiteralPath $path | Should -BeFalse
    }

    It 'S11 Resolve-StateDir refuses a drive root' {
        Get-ThrownMessage { Resolve-StateDir -Path 'C:\' } | Should -Match '^State folder refused: C:\\ is a drive root$'
    }

    It 'S11 Test-IsTempPath matches a long-form path when TEMP and TMP are in 8.3 short form' {
        $longRoot = Join-Path $script:sb.Root 'long temp root folder'
        [System.IO.Directory]::CreateDirectory($longRoot) | Out-Null
        $shortRoot = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($longRoot).ShortPath
        if ($shortRoot -eq $longRoot) {
            Set-ItResult -Skipped -Because '8.3 short names are disabled on this volume'
            return
        }
        $saved = @{ TEMP = $env:TEMP; TMP = $env:TMP }
        try {
            [Environment]::SetEnvironmentVariable('TEMP', $shortRoot, 'Process')
            [Environment]::SetEnvironmentVariable('TMP', $shortRoot, 'Process')
            Test-IsTempPath -Path (Join-Path $longRoot 'state') | Should -BeTrue
            Test-IsTempPath -Path (Join-Path $shortRoot 'state') | Should -BeTrue
            Test-IsTempPath -Path (Join-Path $script:sb.Root 'other') | Should -BeFalse
        } finally {
            [Environment]::SetEnvironmentVariable('TEMP', $saved.TEMP, 'Process')
            [Environment]::SetEnvironmentVariable('TMP', $saved.TMP, 'Process')
        }
    }
    It 'S11 Resolve-StateDir refuses a junction' {
        $link = Join-Path $script:sb.Root 'statelink'
        Add-StateJunction -Link $link -Target $script:sb.State
        Get-ThrownMessage { Resolve-StateDir -Path $link } | Should -Match 'is a link$'
    }

    It 'S11 Resolve-StateDir refuses a snapshot.json that is a reparse point' {
        Add-StateJunction -Link (Join-Path $script:sb.State 'snapshot.json') -Target $script:sb.Bin
        Get-ThrownMessage { Resolve-StateDir -Path $script:sb.State } | Should -Match 'snapshot.json is a link$'
    }

    It 'S11 Resolve-StateDir refuses a close.log that is a reparse point' {
        Add-StateJunction -Link (Join-Path $script:sb.State 'close.log') -Target $script:sb.Bin
        Get-ThrownMessage { Resolve-StateDir -Path $script:sb.State } | Should -Match 'close.log is a link$'
    }

    It 'Add-CloseLogLine appends one line with 7 tab-separated columns' {
        $path = Join-Path $script:sb.State 'close.log'
        Add-CloseLogLine -Path $path -RowId 'p1-2' -ProcessId '1' -Name 'a.exe' -Outcome 'closed' -PrivateBytes '10' -Detail 'ok'
        Add-CloseLogLine -Path $path -RowId 'p3-4' -ProcessId '3' -Name 'b.exe' -Outcome 'failed' -PrivateBytes '20' -Detail 'denied'
        $lines = @([System.IO.File]::ReadAllLines($path))
        $lines.Count | Should -Be 2
        foreach ($line in $lines) {
            $columns = $line -split "`t"
            $columns.Count | Should -Be 7
            { ConvertTo-UtcDateTime $columns[0] } | Should -Not -Throw
        }
    }

    It 'Add-CloseLogLine replaces tabs and line breaks inside values with spaces' {
        $path = Join-Path $script:sb.State 'close.log'
        Add-CloseLogLine -Path $path -RowId 'r' -ProcessId '1' -Name 'a.exe' -Outcome 'closed' -PrivateBytes '10' -Detail "a`tb`nc"
        $columns = @([System.IO.File]::ReadAllLines($path))[0] -split "`t"
        $columns[6] | Should -BeExactly 'a b c'
    }

    It 'Write-JsonFile writes UTF-8 without BOM' {
        $path = Join-Path $script:sb.Root 'out.json'
        Write-JsonFile -InputObject @{ a = 1 } -Path $path
        [System.IO.File]::ReadAllBytes($path)[0] | Should -Be 0x7B
    }

    It 'Get-SelfChain starts at the current process and walks living older parents' {
        $now = [datetime]::UtcNow
        $sample = @(
            [pscustomobject]@{ pid = $PID; parentPid = 50001; path = 'C:\Program Files\Sample\a.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-1)) },
            [pscustomobject]@{ pid = 50001; parentPid = 50002; path = 'C:\Program Files\Sample\a.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-10)) },
            [pscustomobject]@{ pid = 50002; parentPid = 0; path = 'C:\Program Files\Sample\a.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-5)) }
        )
        @(Get-SelfChain -Sample $sample -StopFolders @('C:\Windows')) | Should -Be @($PID, 50001)
    }

    It 'I4 Get-SelfChain stops before the first ancestor under a stop folder' {
        $now = [datetime]::UtcNow
        $sample = @(
            [pscustomobject]@{ pid = $PID; parentPid = 50011; path = 'C:\Program Files\Sample\shell.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-1)) },
            [pscustomobject]@{ pid = 50011; parentPid = 50012; path = 'C:\Program Files\Sample\terminal.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-10)) },
            [pscustomobject]@{ pid = 50012; parentPid = 50013; path = 'C:\Windows\explorer.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-60)) },
            [pscustomobject]@{ pid = 50013; parentPid = 0; path = 'C:\Windows\System32\userinit.exe'; createdAt = (Format-UtcTimestamp $now.AddMinutes(-61)) }
        )
        @(Get-SelfChain -Sample $sample -StopFolders @('C:\Windows')) | Should -Be @($PID, 50011)
        @(Get-SelfChain -Sample $sample -StopFolders @()) | Should -Be @($PID, 50011, 50012, 50013)
    }

    It 'Get-ProcessSample returns raw records with the sample fields' {
        $record = @(Get-ProcessSample) | Where-Object { $_.pid -eq $PID } | Select-Object -First 1
        $record | Should -Not -BeNullOrEmpty
        $record.name | Should -Not -BeNullOrEmpty
        $record.createdAt | Should -Match '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z$'
        $record.cpuMs | Should -BeGreaterOrEqual 0
        $expected = @('pid', 'parentPid', 'name', 'path', 'createdAt', 'sessionId', 'cpuMs', 'ioBytes', 'ioAllBytes', 'privateBytes', 'workingSetBytes')
        @($record.PSObject.Properties.Name) | Should -Be $expected
    }

    It 'Get-WindowInfo returns a table of process ids to responding flags' {
        $info = Get-WindowInfo
        $info | Should -BeOfType [hashtable]
        foreach ($key in $info.Keys) {
            $key | Should -BeOfType [int]
            $info[$key] | Should -BeOfType [bool]
        }
    }

    It 'Get-SystemTotals returns positive memory totals and a CPU load from 0 to 100' {
        $totals = Get-SystemTotals -ProcessCount 7
        $totals.processCount | Should -Be 7
        $totals.memoryTotalBytes | Should -BeGreaterThan 0
        $totals.memoryUsedBytes | Should -BeGreaterThan 0
        $totals.cpuLoadPercent | Should -BeGreaterOrEqual 0
        $totals.cpuLoadPercent | Should -BeLessOrEqual 100
    }

    It 'I5 Get-ProcessCount counts the running processes' {
        Get-ProcessCount | Should -BeGreaterThan 0
    }

    It 'Get-FriendlyName falls back to the file name without extension' {
        Get-FriendlyName -Path 'C:\Program Files\Sample\nothere.exe' | Should -BeExactly 'nothere'
    }

    It 'Test-IsWindows is true on Windows' {
        Test-IsWindows | Should -BeTrue
    }

    It 'S12 Assert-OnlyDummyTargets throws for a target that is not a recorded dummy' {
        $snapshot = Write-SnapshotFor -TargetPid $PID -CreatedAt (Get-DummyCreatedAt -ProcessId $PID)
        { Assert-OnlyDummyTargets -SnapshotPath $snapshot -Ids 'leftover' -Dummies @() } | Should -Throw '*Test guard: target*'
    }

    It 'S12 Assert-OnlyDummyTargets passes when every target is a recorded dummy' {
        $createdAt = Get-DummyCreatedAt -ProcessId $PID
        $snapshot = Write-SnapshotFor -TargetPid $PID -CreatedAt $createdAt
        $dummies = @([pscustomobject]@{ pid = $PID; createdAt = $createdAt; exe = 'x.exe' })
        { Assert-OnlyDummyTargets -SnapshotPath $snapshot -Ids 'leftover' -Dummies $dummies } | Should -Not -Throw
    }

    It 'S12 Assert-OnlyDummyTargets ignores an id that is not in the snapshot' {
        $snapshot = Write-SnapshotFor -TargetPid $PID -CreatedAt (Get-DummyCreatedAt -ProcessId $PID)
        { Assert-OnlyDummyTargets -SnapshotPath $snapshot -Ids 'nothere' -Dummies @() } | Should -Not -Throw
    }
}
