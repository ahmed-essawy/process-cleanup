BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path (Get-RepoRoot) 'skills\process-cleanup\scripts\classify.ps1')

    $script:Rules = Get-ProcessCleanupRules -Path (Join-Path (Get-RepoRoot) 'skills\process-cleanup\rules\rules.json')
    $script:Fixture = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures\records.hard-cases.json') -Raw | ConvertFrom-Json
    $script:Records = @($script:Fixture.records)
    $fixtureContext = $script:Fixture.context
    $script:Context = Get-ClassifyContext -Now $fixtureContext.now -CurrentSessionId $fixtureContext.currentSessionId -SelfChain @($fixtureContext.selfChain) -Focus $fixtureContext.focus -SampleMs $fixtureContext.sampleMs -ProcessorCount $fixtureContext.processorCount -Records $script:Records

    function Get-FixtureRecord {
        param([int]$ProcessId)
        return $script:Records | Where-Object { $_.pid -eq $ProcessId } | Select-Object -First 1
    }

    function Get-ReasonOf {
        param([int]$ProcessId)
        return Get-ProtectionReason -Record (Get-FixtureRecord -ProcessId $ProcessId) -Context $script:Context -Rules $script:Rules
    }

    function Get-RawSample {
        param([int]$ProcessId, [string]$CreatedAt, [long]$CpuMs, [long]$IoBytes, [long]$IoAllBytes)
        return [pscustomobject]@{
            pid = $ProcessId
            parentPid = 4
            name = 'x.exe'
            path = 'C:\Tools\x.exe'
            createdAt = $CreatedAt
            sessionId = 1
            cpuMs = $CpuMs
            ioBytes = $IoBytes
            ioAllBytes = $IoAllBytes
            privateBytes = 5000
            workingSetBytes = 6000
        }
    }

    function Get-CategoryOf {
        param([int]$ProcessId)
        return Get-ProcessCategory -Record (Get-FixtureRecord -ProcessId $ProcessId) -Context $script:Context -Rules $script:Rules
    }

    function Get-ContextWith {
        param([hashtable]$Changes, [int]$ProcessId)
        $records = @($script:Records | ForEach-Object {
            if ($_.pid -eq $ProcessId) { Copy-FixtureRecord -ProcessId $ProcessId -Changes $Changes } else { $_ }
        })
        $fixtureContext = $script:Fixture.context
        return @{
            Records = $records
            Context = Get-ClassifyContext -Now $fixtureContext.now -CurrentSessionId $fixtureContext.currentSessionId -SelfChain @($fixtureContext.selfChain) -Focus $fixtureContext.focus -SampleMs $fixtureContext.sampleMs -ProcessorCount $fixtureContext.processorCount -Records $records
        }
    }

    function Copy-FixtureRecord {
        param([int]$ProcessId, [hashtable]$Changes)
        $copy = (Get-FixtureRecord -ProcessId $ProcessId).PSObject.Copy()
        foreach ($key in $Changes.Keys) {
            $copy.$key = $Changes[$key]
        }
        return $copy
    }
}

Describe 'classification base' {
    It 'S1 protects session 0 records' -ForEach @(
        @{ ProcessId = 1000 }
        @{ ProcessId = 1001 }
        @{ ProcessId = 1008 }
    ) {
        Get-ReasonOf -ProcessId $ProcessId | Should -BeExactly 'session-0'
    }

    It 'S3 protects a record of another session' {
        Get-ReasonOf -ProcessId 1500 | Should -BeExactly 'other-session'
    }

    It 'S1 protects records with an unknown path' -ForEach @(
        @{ ProcessId = 1021 }
        @{ ProcessId = 1022 }
    ) {
        Get-ReasonOf -ProcessId $ProcessId | Should -BeExactly 'unknown-path'
    }

    It 'S1 protects another user process in the current session whose path is unreadable' {
        $record = Get-FixtureRecord -ProcessId 1021
        $record.sessionId | Should -Be $script:Context.currentSessionId
        $record.path | Should -BeNullOrEmpty
        Get-ReasonOf -ProcessId 1021 | Should -BeExactly 'unknown-path'
    }

    It 'S1 protects records under the Windows folder' -ForEach @(
        @{ ProcessId = 1002 }
        @{ ProcessId = 1003 }
        @{ ProcessId = 1009 }
        @{ ProcessId = 1016 }
    ) {
        Get-ReasonOf -ProcessId $ProcessId | Should -BeExactly 'protected-path'
    }

    It 'S1 protects records under every vendor and security folder' {
        foreach ($processId in 1100..1114) {
            Get-ReasonOf -ProcessId $processId | Should -BeExactly 'protected-path'
        }
    }

    It 'S1 protects every protected name' {
        foreach ($processId in (@(1200..1248) + @(1004, 1005, 1006))) {
            Get-ReasonOf -ProcessId $processId | Should -BeExactly 'protected-name'
        }
    }

    It 'S2 protects the self chain, its children and grandchildren' -ForEach @(
        @{ ProcessId = 1400 }
        @{ ProcessId = 1401 }
        @{ ProcessId = 1402 }
        @{ ProcessId = 1403 }
    ) {
        Get-ReasonOf -ProcessId $ProcessId | Should -BeExactly 'self-chain'
    }

    It 'S4 does not protect an orphaned py.exe or node.exe' -ForEach @(
        @{ ProcessId = 1010 }
        @{ ProcessId = 1011 }
    ) {
        Get-ReasonOf -ProcessId $ProcessId | Should -BeNullOrEmpty
    }

    It 'returns no protection reason for unprotected records' {
        foreach ($processId in @(1007, 1012, 1013, 1014, 1015, 1017, 1018, 1019, 1020, 1300, 1301, 1302, 1303, 1600, 1601, 1700, 1701, 1702, 1800, 1810, 1820, 1821, 1822, 1823, 1830, 1831, 1832, 1834, 1836, 1840, 1850, 1851, 1852, 1853, 1854, 1855, 1856, 1857, 1858, 1859)) {
            Get-ReasonOf -ProcessId $processId | Should -BeNullOrEmpty
        }
    }

    It 'I5 Get-ProcessCategory equals the candidate category of every unprotected fixture and null for every protected one' {
        foreach ($record in $script:Records) {
            $isProtected = $null -ne (Get-ProtectionReason -Record $record -Context $script:Context -Rules $script:Rules)
            $expected = if ($isProtected) { $null } else { Get-CandidateCategory -Record $record -Context $script:Context -Rules $script:Rules }
            Get-ProcessCategory -Record $record -Context $script:Context -Rules $script:Rules | Should -Be $expected -Because "pid $($record.pid)"
        }
    }

    It 'I5 does not compute protection for a record that meets no category rule' {
        Mock Get-ProtectionReason { 'session-0' }
        Get-CategoryOf -ProcessId 1011 | Should -BeNullOrEmpty
        Should -Invoke Get-ProtectionReason -Times 0 -Exactly
    }

    It 'S5 Test-IsOrphan is true for a missing parent' {        Test-IsOrphan -Record (Get-FixtureRecord -ProcessId 1012) -ByPid $script:Context.byPid | Should -BeTrue
    }

    It 'S5 Test-IsOrphan is true for a reused parent PID' {
        Test-IsOrphan -Record (Get-FixtureRecord -ProcessId 1300) -ByPid $script:Context.byPid | Should -BeTrue
    }

    It 'S5 Test-IsOrphan is false for a living older parent' {
        Test-IsOrphan -Record (Get-FixtureRecord -ProcessId 1302) -ByPid $script:Context.byPid | Should -BeFalse
    }

    It 'I5 speed Get-ClassifyContext keeps the Test-IsOrphan result of every record in orphanByPid' {
        foreach ($record in $script:Records) {
            $script:Context.orphanByPid[[int]$record.pid] | Should -Be (Test-IsOrphan -Record $record -ByPid $script:Context.byPid) -Because "pid $($record.pid)"
        }
    }

    It 'I5 speed classifies every fixture without calling Test-IsOrphan again' {
        Mock Test-IsOrphan { $true }
        foreach ($record in $script:Records) {
            $null = Get-ProcessCategory -Record $record -Context $script:Context -Rules $script:Rules
        }
        Should -Invoke Test-IsOrphan -Times 0 -Exactly
    }

    It 'Merge-ProcessSamples computes the deltas and keeps the second sample values' {
        $created = '2026-11-25T10:00:00.0000000Z'
        $first = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 100 -IoBytes 1000 -IoAllBytes 1500)
        $second = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 130 -IoBytes 1200 -IoAllBytes 2000)
        $merged = @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @(@{ 10 = $false }, @{ 10 = $true }))
        $merged.Count | Should -Be 1
        $record = $merged[0]
        $record.cpuMs | Should -Be 130
        $record.cpuDeltaMs | Should -Be 30
        $record.ioDeltaBytes | Should -Be 500
        $record.ioBytes | Should -Be 1200
        $record.hasWindow | Should -BeTrue
        $record.respondingChecks | Should -Be @($false, $true)
        $expected = @('pid', 'parentPid', 'name', 'path', 'createdAt', 'sessionId', 'cpuMs', 'cpuDeltaMs', 'ioDeltaBytes', 'ioBytes', 'privateBytes', 'workingSetBytes', 'hasWindow', 'respondingChecks')
        @($record.PSObject.Properties.Name) | Should -Be $expected
    }

    It 'Merge-ProcessSamples drops a process missing from the second sample or with a different creation time' {
        $created = '2026-11-25T10:00:00.0000000Z'
        $first = @(
            (Get-RawSample -ProcessId 11 -CreatedAt $created -CpuMs 1 -IoBytes 1 -IoAllBytes 1),
            (Get-RawSample -ProcessId 12 -CreatedAt $created -CpuMs 1 -IoBytes 1 -IoAllBytes 1)
        )
        $second = @(
            (Get-RawSample -ProcessId 11 -CreatedAt '2026-11-25T10:00:01.0000000Z' -CpuMs 2 -IoBytes 2 -IoAllBytes 2),
            (Get-RawSample -ProcessId 13 -CreatedAt $created -CpuMs 2 -IoBytes 2 -IoAllBytes 2)
        )
        @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @(@{}, @{})).Count | Should -Be 0
    }

    It 'Merge-ProcessSamples marks a window seen at one check only as responding at the other' {
        $created = '2026-11-25T10:00:00.0000000Z'
        $first = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 100 -IoBytes 1000 -IoAllBytes 1500)
        $second = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 130 -IoBytes 1200 -IoAllBytes 2000)
        $record = @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @(@{}, @{ 10 = $false }))[0]
        $record.hasWindow | Should -BeTrue
        $record.respondingChecks | Should -Be @($true, $false)
    }

    It 'Merge-ProcessSamples gives a windowless process an empty respondingChecks' {
        $created = '2026-11-25T10:00:00.0000000Z'
        $first = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 100 -IoBytes 1000 -IoAllBytes 1500)
        $second = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 130 -IoBytes 1200 -IoAllBytes 2000)
        $record = @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @(@{}, @{}))[0]
        $record.hasWindow | Should -BeFalse
        @($record.respondingChecks).Count | Should -Be 0
    }

    It 'I5 speed Merge-ProcessSamples does not parse equal creation texts' {
        $created = '2026-11-25T10:00:00.0000000Z'
        $first = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 100 -IoBytes 1000 -IoAllBytes 1500)
        $second = @(Get-RawSample -ProcessId 10 -CreatedAt $created -CpuMs 130 -IoBytes 1200 -IoAllBytes 2000)
        Mock ConvertTo-UtcDateTime { [datetime]::MinValue }
        @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @(@{}, @{})).Count | Should -Be 1
        Should -Invoke ConvertTo-UtcDateTime -Times 0 -Exactly
    }

    It 'I5 speed Merge-ProcessSamples keeps a process whose two creation texts name the same instant' {
        $first = @(Get-RawSample -ProcessId 10 -CreatedAt '2026-11-25T10:00:00.0000000Z' -CpuMs 100 -IoBytes 1000 -IoAllBytes 1500)
        $second = @(Get-RawSample -ProcessId 10 -CreatedAt '2026-11-25T10:00:00Z' -CpuMs 130 -IoBytes 1200 -IoAllBytes 2000)
        @(Merge-ProcessSamples -First $first -Second $second -WindowInfo @(@{}, @{})).Count | Should -Be 1
    }

    It 'Get-AgeMinutes reads the age from Context.now' {
        Get-AgeMinutes -Record (Get-FixtureRecord -ProcessId 1012) -Context $script:Context | Should -Be 144
    }

    It 'Get-LifetimeSharePercent divides lifetime CPU by age' {
        Get-LifetimeSharePercent -Record (Get-FixtureRecord -ProcessId 1012) -Context $script:Context | Should -BeLessThan 0.05
        $share = Get-LifetimeSharePercent -Record (Get-FixtureRecord -ProcessId 1013) -Context $script:Context
        $share | Should -BeGreaterThan 0.127
        $share | Should -BeLessThan 0.128
    }

    It 'Get-LifetimeSharePercent returns 100 for a process with age 0' {
        $record = Copy-FixtureRecord -ProcessId 1012 -Changes @{ createdAt = $script:Fixture.context.now }
        Get-LifetimeSharePercent -Record $record -Context $script:Context | Should -Be 100
    }

    It 'Test-IsQuietNow needs CPU growth at most quietCpuMs and zero IO growth' {
        Test-IsQuietNow -Record (Get-FixtureRecord -ProcessId 1012) -Rules $script:Rules | Should -BeTrue
        Test-IsQuietNow -Record (Get-FixtureRecord -ProcessId 1701) -Rules $script:Rules | Should -BeFalse
        Test-IsQuietNow -Record (Get-FixtureRecord -ProcessId 1007) -Rules $script:Rules | Should -BeFalse
    }

    It 'Get-LifetimeIoBytesPerHour divides lifetime read and write bytes by age in hours' {
        [math]::Round((Get-LifetimeIoBytesPerHour -Record (Get-FixtureRecord -ProcessId 1800) -Context $script:Context), 2) | Should -Be 357913941.33
        [math]::Round((Get-LifetimeIoBytesPerHour -Record (Get-FixtureRecord -ProcessId 1700) -Context $script:Context), 2) | Should -Be 1747626.67
    }

    It 'Get-LifetimeIoBytesPerHour returns the largest double for a process with age 0' {
        $record = Copy-FixtureRecord -ProcessId 1012 -Changes @{ createdAt = $script:Fixture.context.now }
        Get-LifetimeIoBytesPerHour -Record $record -Context $script:Context | Should -Be ([double]::MaxValue)
    }

    It 'Test-IsLeftoverTool needs both the name and the exact leftover folder' {
        Test-IsLeftoverTool -Record (Get-FixtureRecord -ProcessId 1012) -Rules $script:Rules | Should -BeTrue
        Test-IsLeftoverTool -Record (Get-FixtureRecord -ProcessId 1019) -Rules $script:Rules | Should -BeTrue
        Test-IsLeftoverTool -Record (Get-FixtureRecord -ProcessId 1017) -Rules $script:Rules | Should -BeFalse
        Test-IsLeftoverTool -Record (Get-FixtureRecord -ProcessId 1016) -Rules $script:Rules | Should -BeFalse
        Test-IsLeftoverTool -Record (Get-FixtureRecord -ProcessId 1011) -Rules $script:Rules | Should -BeFalse
        $noPath = Copy-FixtureRecord -ProcessId 1012 -Changes @{ path = $null }
        Test-IsLeftoverTool -Record $noPath -Rules $script:Rules | Should -BeFalse
    }

    It 'R2 classify.ps1 reads no clock, no CIM, no file and no environment' {
        $text = Get-Content -LiteralPath (Join-Path (Get-RepoRoot) 'skills\process-cleanup\scripts\classify.ps1') -Raw
        $text | Should -Not -Match 'Get-CimInstance|Get-WmiObject|Get-Process(?![A-Za-z])|Get-ProcessSample|Get-WindowInfo|Get-SystemTotals|Get-Date|UtcNow|\]::Now|Get-Content|Set-Content|Out-File|System\.IO\.File|\$env:'
    }
}

Describe 'G3 fixes' {
    It 'Get-ExecutableBaseName returns null for a record without a name' {
        Get-ExecutableBaseName -Record (Copy-FixtureRecord -ProcessId 1012 -Changes @{ name = $null }) | Should -BeNullOrEmpty
        Get-ExecutableBaseName -Record (Copy-FixtureRecord -ProcessId 1012 -Changes @{ name = '' }) | Should -BeNullOrEmpty
    }

    It 'S1 protects a record without a name' {
        $record = Copy-FixtureRecord -ProcessId 1012 -Changes @{ name = $null }
        Get-ProtectionReason -Record $record -Context $script:Context -Rules $script:Rules | Should -BeExactly 'protected-name'
    }
}

Describe 'US1 leftover classification' {
    BeforeAll {
        $script:ProtectedPids = @(1000..1006) + @(1008, 1009, 1021, 1022) + @(1100..1114) + @(1200..1248) + @(1400..1403) + @(1500) + @(1837)
    }

    It 'classifies the idle tail as leftover' {
        Get-CategoryOf -ProcessId 1012 | Should -BeExactly 'leftover'
    }

    It 'classifies the idle Git bash, sh and sleep as leftover' -ForEach @(
        @{ ProcessId = 1018 }
        @{ ProcessId = 1019 }
        @{ ProcessId = 1020 }
    ) {
        Get-CategoryOf -ProcessId $ProcessId | Should -BeExactly 'leftover'
    }

    It 'S5 classifies a tail whose parent PID was reused as leftover' {
        Get-CategoryOf -ProcessId 1300 | Should -BeExactly 'leftover'
    }

    It 'S13 classifies a quiet leftover with lifetime IO above the limit as busy-leftover' {
        Get-CategoryOf -ProcessId 1800 | Should -BeExactly 'busy-leftover'
    }

    It 'classifies the busy grep and head as busy-leftover' -ForEach @(
        @{ ProcessId = 1013 }
        @{ ProcessId = 1014 }
        @{ ProcessId = 1810 }
    ) {
        Get-CategoryOf -ProcessId $ProcessId | Should -BeExactly 'busy-leftover'
    }

    It 'returns no category for a leftover younger than leftoverMinAgeMinutes' {
        Get-CategoryOf -ProcessId 1015 | Should -BeNullOrEmpty
    }

    It 'S6 returns no category for find.exe in System32 or a tail outside the leftover folders' -ForEach @(
        @{ ProcessId = 1016 }
        @{ ProcessId = 1017 }
    ) {
        Get-CategoryOf -ProcessId $ProcessId | Should -BeNullOrEmpty
    }

    It 'S4 returns no category for an orphaned py.exe or node.exe' -ForEach @(
        @{ ProcessId = 1010 }
        @{ ProcessId = 1011 }
    ) {
        Get-CategoryOf -ProcessId $ProcessId | Should -BeNullOrEmpty
    }

    It 'returns no category for a tail with a living older parent' {
        Get-CategoryOf -ProcessId 1302 | Should -BeNullOrEmpty
    }

    It 'S1 S2 S3 returns no category for every protected hard case' {
        $categories = @($script:ProtectedPids | ForEach-Object { Get-CategoryOf -ProcessId $_ } | Where-Object { $null -ne $_ })
        $categories.Count | Should -Be 0
    }

    It 'S1 returns no category for a record without a name' {
        $record = Copy-FixtureRecord -ProcessId 1012 -Changes @{ name = $null }
        Get-ProcessCategory -Record $record -Context $script:Context -Rules $script:Rules | Should -BeNullOrEmpty
    }

    It 'returns no category for adb' {
        Get-CategoryOf -ProcessId 1007 | Should -BeNullOrEmpty
    }

    It 'groups the quiet leftovers into one recommended leftover row' {
        $rows = @(ConvertTo-CleanupRows -Records $script:Records -Context $script:Context -Rules $script:Rules | Where-Object { $_.category -eq 'leftover' })
        $rows.Count | Should -Be 1
        $row = $rows[0]
        $row.id | Should -BeExactly 'leftover'
        $row.category | Should -BeExactly 'leftover'
        $row.name | Should -BeExactly 'Leftover helpers from closed terminals'
        $row.reason | Should -BeExactly 'Left behind by a closed terminal, idle'
        $row.count | Should -Be 6
        $row.freesBytes | Should -Be 12582912
        $row.recommended | Should -BeTrue
        @($row.targets | ForEach-Object { $_.pid }) | Should -Be @(1012, 1018, 1019, 1020, 1300, 1822)
        foreach ($target in $row.targets) {
            @($target.Keys) | Should -Be @('pid', 'createdAt', 'name', 'path')
        }
    }

    It 'returns no rows when nothing is a leftover' {
        $none = @($script:Records | Where-Object { $_.pid -eq 1007 })
        $context = Get-ClassifyContext -Now $script:Fixture.context.now -CurrentSessionId 1 -SelfChain @() -Focus 'memory' -SampleMs 5000 -ProcessorCount 8 -Records $none
        @(ConvertTo-CleanupRows -Records $none -Context $context -Rules $script:Rules).Count | Should -Be 0
    }

    It 'D1 Test-TargetStillValid accepts a busy-leftover target that went quiet' {
        $changed = Get-ContextWith -ProcessId 1013 -Changes @{ cpuMs = 100 }
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1013)
        Test-TargetStillValid -Target $target -Category 'busy-leftover' -Records $changed.Records -Context $changed.Context -Rules $script:Rules | Should -BeTrue
    }

    It 'D1 Test-TargetStillValid rejects a busy-leftover target that is now protected' {
        $changed = Get-ContextWith -ProcessId 1013 -Changes @{ sessionId = 0 }
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1013)
        Test-TargetStillValid -Target $target -Category 'busy-leftover' -Records $changed.Records -Context $changed.Context -Rules $script:Rules | Should -BeFalse
    }

    It 'R16 does not list an orphaned bash with a living child that is not a leftover tool' {
        Get-CategoryOf -ProcessId 1820 | Should -BeNullOrEmpty
    }

    It 'R16 lists an orphaned bash whose only living child is a leftover tool' {
        Get-CategoryOf -ProcessId 1822 | Should -BeExactly 'leftover'
    }

    It 'R16 ignores a console host child when it decides whether a leftover tool is still running a job' {
        $changed = Get-ContextWith -ProcessId 1821 -Changes @{ name = 'conhost.exe'; path = 'C:\Windows\System32\conhost.exe' }
        $record = $changed.Records | Where-Object { $_.pid -eq 1820 } | Select-Object -First 1
        Get-ProcessCategory -Record $record -Context $changed.Context -Rules $script:Rules | Should -BeExactly 'leftover'
    }
    It 'R16 does not list a helper with a living parent' -ForEach @(
        @{ ProcessId = 1821 }
        @{ ProcessId = 1823 }
    ) {
        Get-CategoryOf -ProcessId $ProcessId | Should -BeNullOrEmpty
    }

    It 'R16 Get-ClassifyContext indexes living children by parent PID' {
        @($script:Context.childrenByPid[1820] | ForEach-Object { $_.pid }) | Should -Be @(1821)
        $script:Context.childrenByPid.ContainsKey(1301) | Should -BeFalse
    }

    It 'S7 Test-TargetStillValid is true for an unchanged leftover target' {        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1012)
        Test-TargetStillValid -Target $target -Category 'leftover' -Records $script:Records -Context $script:Context -Rules $script:Rules | Should -BeTrue
    }

    It 'S7 Test-TargetStillValid is false for a gone target' {
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1012)
        $target.pid = 4242
        Test-TargetStillValid -Target $target -Category 'leftover' -Records $script:Records -Context $script:Context -Rules $script:Rules | Should -BeFalse
    }

    It 'S7 Test-TargetStillValid is false for a reused PID' {
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1012)
        $target.createdAt = Format-UtcTimestamp ((ConvertTo-UtcDateTime $target.createdAt).AddSeconds(1))
        Test-TargetStillValid -Target $target -Category 'leftover' -Records $script:Records -Context $script:Context -Rules $script:Rules | Should -BeFalse
    }

    It 'S7 Test-TargetStillValid is false for a target that is now protected' {
        $changed = Get-ContextWith -ProcessId 1012 -Changes @{ sessionId = 0 }
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1012)
        Test-TargetStillValid -Target $target -Category 'leftover' -Records $changed.Records -Context $changed.Context -Rules $script:Rules | Should -BeFalse
    }

    It 'S13 Test-TargetStillValid is false for a leftover target that is no longer quiet' {
        $changed = Get-ContextWith -ProcessId 1012 -Changes @{ cpuDeltaMs = 500 }
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1012)
        Test-TargetStillValid -Target $target -Category 'leftover' -Records $changed.Records -Context $changed.Context -Rules $script:Rules | Should -BeFalse
    }
}

Describe 'US2 single rows' {
    BeforeAll {
        function Get-SingleRowId {
            param([int]$ProcessId)
            return 'p{0}-{1}' -f $ProcessId, (ConvertTo-UtcDateTime (Get-FixtureRecord -ProcessId $ProcessId).createdAt).Ticks
        }

        function Get-RowById {
            param([string]$Id)
            return $script:Rows | Where-Object { $_.id -eq $Id } | Select-Object -First 1
        }

        $script:Rows = @(ConvertTo-CleanupRows -Records $script:Records -Context $script:Context -Rules $script:Rules)
    }

    It 'S13 keeps the busy grep, head and cat out of the leftover row' {
        @((Get-RowById -Id 'leftover').targets | ForEach-Object { $_.pid }) | Should -Be @(1012, 1018, 1019, 1020, 1300, 1822)
    }

    It 'D1 groups busy leftovers into one row per tool that is not recommended' -ForEach @(
        @{ Id = 'busy-leftover-grep'; Name = 'grep'; Pids = @(1013, 1810) }
        @{ Id = 'busy-leftover-head'; Name = 'head'; Pids = @(1014) }
        @{ Id = 'busy-leftover-cat'; Name = 'cat'; Pids = @(1800) }
    ) {
        $row = Get-RowById -Id $Id
        $row | Should -Not -BeNullOrEmpty
        $row.category | Should -BeExactly 'busy-leftover'
        $row.name | Should -BeExactly $Name
        $row.reason | Should -BeExactly 'Left behind by a closed terminal, still active'
        $row.count | Should -Be $Pids.Count
        $row.recommended | Should -BeFalse
        @($row.targets | ForEach-Object { $_.pid }) | Should -Be $Pids
    }

    It 'classifies a frozen window as not-responding' {
        Get-CategoryOf -ProcessId 1600 | Should -BeExactly 'not-responding'
    }

    It 'does not classify a window frozen at one check only' {
        Get-CategoryOf -ProcessId 1601 | Should -BeNullOrEmpty
    }

    It 'gives a not-responding row the reason Not responding with no duration' {
        (Get-RowById -Id (Get-SingleRowId -ProcessId 1600)).reason | Should -BeExactly 'Not responding'
    }

    It 'D2 does not list an idle helper whose living parent has the same executable name' {
        Get-CategoryOf -ProcessId 1830 | Should -BeNullOrEmpty
    }

    It 'D2 does not list an idle helper whose living parent has a protected name' {
        Get-CategoryOf -ProcessId 1832 | Should -BeNullOrEmpty
    }

    It 'D2 does not list an idle helper whose living parent has no name' {
        Get-CategoryOf -ProcessId 1836 | Should -BeNullOrEmpty
    }

    It 'D3 does not list an idle program whose living parent has another unprotected name' {
        Get-CategoryOf -ProcessId 1834 | Should -BeNullOrEmpty
    }

    It 'D2 gives an idle-background row the reason Quiet during the check' {
        (Get-RowById -Id (Get-SingleRowId -ProcessId 1856)).reason | Should -BeExactly 'Quiet during the check'
    }

    It 'D3 does not list the helpers of a Playwright tree under a living unprotected parent' -ForEach @(
        @{ ProcessId = 1851 }
        @{ ProcessId = 1852 }
        @{ ProcessId = 1853 }
        @{ ProcessId = 1854 }
        @{ ProcessId = 1855 }
    ) {
        Get-CategoryOf -ProcessId $ProcessId | Should -BeNullOrEmpty
    }

    It 'D3 lists an idle program whose parent PID was reused by a newer program' {
        Get-CategoryOf -ProcessId 1856 | Should -BeExactly 'idle-background'
    }

    It 'D3 does not list an idle job under an orphaned leftover shell' {
        Get-CategoryOf -ProcessId 1859 | Should -BeNullOrEmpty
    }

    It 'D3 keeps the orphaned leftover shell that runs the job out of every row' {
        Get-CategoryOf -ProcessId 1858 | Should -BeNullOrEmpty
    }

    It 'I4 lists a frozen child of explorer as not-responding' {
        Get-CategoryOf -ProcessId 1840 | Should -BeExactly 'not-responding'
    }

    It 'I4 protects the children of explorer only when explorer is in the self chain' {
        $fixtureContext = $script:Fixture.context
        $context = Get-ClassifyContext -Now $fixtureContext.now -CurrentSessionId $fixtureContext.currentSessionId -SelfChain @(1400, 1401, 1009) -Focus $fixtureContext.focus -SampleMs $fixtureContext.sampleMs -ProcessorCount $fixtureContext.processorCount -Records $script:Records
        Get-ProtectionReason -Record (Get-FixtureRecord -ProcessId 1840) -Context $context -Rules $script:Rules | Should -BeExactly 'self-chain'
    }

    It 'classifies the idle 750 MB node as idle-background' {        Get-CategoryOf -ProcessId 1700 | Should -BeExactly 'idle-background'
        $row = Get-RowById -Id (Get-SingleRowId -ProcessId 1700)
        $row.reason | Should -BeExactly 'Quiet during the check'
        $row.freesBytes | Should -Be 786432000
    }

    It 'does not list the busy 750 MB node' {
        Get-CategoryOf -ProcessId 1701 | Should -BeNullOrEmpty
    }

    It 'does not list an idle 750 MB node whose lifetime IO per hour is above the limit' {
        Get-CategoryOf -ProcessId 1702 | Should -BeNullOrEmpty
    }

    It 'gives single rows the id p, then the pid, a dash and the created ticks, count 1 and recommended false' {
        $row = Get-RowById -Id ('p1700-' + (ConvertTo-UtcDateTime '2026-11-25T06:00:00.0000000Z').Ticks)
        $row | Should -Not -BeNullOrEmpty
        $row.count | Should -Be 1
        $row.recommended | Should -BeFalse
        @($row.targets).Count | Should -Be 1
        @($row.Keys) | Should -Be @('id', 'category', 'name', 'reason', 'count', 'freesBytes', 'cpuPercent', 'recommended', 'targets')
    }

    It 'orders the rows by category then freesBytes then id' {
        $expected = @('leftover', 'busy-leftover-grep', 'busy-leftover-cat', 'busy-leftover-head') + @(1600, 1840, 1700, 1856 | ForEach-Object { Get-SingleRowId -ProcessId $_ })
        $script:Rows.Count | Should -Be 8
        @($script:Rows | ForEach-Object { $_.id }) | Should -Be $expected
    }

    It 'S13 Test-TargetStillValid is false for a leftover target that became busy' {
        $changed = Get-ContextWith -ProcessId 1012 -Changes @{ cpuDeltaMs = 500 }
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1012)
        Test-TargetStillValid -Target $target -Category 'leftover' -Records $changed.Records -Context $changed.Context -Rules $script:Rules | Should -BeFalse
    }

    It 'S7 Test-TargetStillValid is false for a not-responding target whose window recovered' {
        $changed = Get-ContextWith -ProcessId 1600 -Changes @{ respondingChecks = @($true, $true) }
        $target = ConvertTo-RowTarget -Record (Get-FixtureRecord -ProcessId 1600)
        Test-TargetStillValid -Target $target -Category 'not-responding' -Records $changed.Records -Context $changed.Context -Rules $script:Rules | Should -BeFalse
    }
}

Describe 'US3 focus ordering' {
    BeforeAll {
        function Get-FocusRows {
            param([string]$Focus, [hashtable]$Changes = @{})
            $records = @($script:Records | ForEach-Object {
                if ($Changes.ContainsKey([int]$_.pid)) { Copy-FixtureRecord -ProcessId $_.pid -Changes $Changes[[int]$_.pid] } else { $_ }
            })
            $fixtureContext = $script:Fixture.context
            $context = Get-ClassifyContext -Now $fixtureContext.now -CurrentSessionId $fixtureContext.currentSessionId -SelfChain @($fixtureContext.selfChain) -Focus $Focus -SampleMs $fixtureContext.sampleMs -ProcessorCount $fixtureContext.processorCount -Records $records
            return @(ConvertTo-CleanupRows -Records $records -Context $context -Rules $script:Rules)
        }

        function Get-RowsById {
            param([object[]]$Rows, [string]$Id)
            return $Rows | Where-Object { $_.id -eq $Id } | Select-Object -First 1
        }

        $script:FocusChanges = @{
            1013 = @{ cpuDeltaMs = 0 }
            1014 = @{ cpuDeltaMs = 400 }
            1800 = @{ privateBytes = 10485760 }
        }
        $script:MemoryRows = Get-FocusRows -Focus 'memory' -Changes $script:FocusChanges
        $script:CpuRows = Get-FocusRows -Focus 'cpu' -Changes $script:FocusChanges
        $script:CategoryOrder = @($script:Rules.categories | ForEach-Object { $_.id })
    }

    It 'orders rows inside a category by freesBytes then id with memory focus' {
        @($script:MemoryRows | Where-Object { $_.category -eq 'busy-leftover' } | ForEach-Object { $_.id }) | Should -Be @('busy-leftover-cat', 'busy-leftover-grep', 'busy-leftover-head')
    }

    It 'orders rows inside a category by cpuPercent then freesBytes then id with cpu focus' {
        @($script:CpuRows | Where-Object { $_.category -eq 'busy-leftover' } | ForEach-Object { $_.id }) | Should -Be @('busy-leftover-head', 'busy-leftover-cat', 'busy-leftover-grep')
    }

    It 'keeps the category order with either focus' -ForEach @(
        @{ Focus = 'memory' }
        @{ Focus = 'cpu' }
    ) {
        $rows = if ($Focus -eq 'cpu') { $script:CpuRows } else { $script:MemoryRows }
        $positions = @($rows | ForEach-Object { $script:CategoryOrder.IndexOf($_.category) })
        $positions | Should -Be @($positions | Sort-Object)
    }

    It 'gives both focuses the same set of row ids' {
        @($script:CpuRows | ForEach-Object { $_.id } | Sort-Object) | Should -Be @($script:MemoryRows | ForEach-Object { $_.id } | Sort-Object)
    }

    It 'computes cpuPercent as the share of total CPU capacity during the sample' {
        (Get-RowsById -Rows $script:CpuRows -Id 'busy-leftover-head').cpuPercent | Should -Be 1.0
        (Get-RowsById -Rows $script:CpuRows -Id 'busy-leftover-grep').cpuPercent | Should -Be 0
    }

    It 'sums member cpuPercent for the leftover group row' {
        $quiet = Get-FocusRows -Focus 'cpu' -Changes @{ 1012 = @{ cpuDeltaMs = 8 } }
        (Get-RowsById -Rows $quiet -Id 'leftover').cpuPercent | Should -Be 0.0
        $four = Get-FocusRows -Focus 'cpu' -Changes @{ 1012 = @{ cpuDeltaMs = 10 }; 1018 = @{ cpuDeltaMs = 10 }; 1019 = @{ cpuDeltaMs = 10 }; 1020 = @{ cpuDeltaMs = 10 } }
        (Get-RowsById -Rows $four -Id 'leftover').cpuPercent | Should -Be 0.1
    }

    It 'gives identical output for identical input' {
        $first = Get-FocusRows -Focus 'cpu' -Changes $script:FocusChanges | ConvertTo-Json -Depth 8
        $second = Get-FocusRows -Focus 'cpu' -Changes $script:FocusChanges | ConvertTo-Json -Depth 8
        $first | Should -BeExactly $second
    }
}
