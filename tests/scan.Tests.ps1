BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path (Get-RepoRoot) 'skills\process-cleanup\scripts\classify.ps1')

    function Get-SignalName {
        return 'pc' + [guid]::NewGuid().ToString('N').Substring(0, 16)
    }

    function Get-SandboxFileList {
        param([object]$Sandbox)
        $prefix = $Sandbox.Root.TrimEnd('\') + '\'
        return @(Get-ChildItem -LiteralPath $Sandbox.Root -Recurse -Force -File | ForEach-Object { $_.FullName.Substring($prefix.Length) })
    }
}

Describe 'scan.ps1 with leftover dummies' {
    BeforeAll {
        $script:sb = Initialize-TestSandbox
        Build-TestDummies -Sandbox $script:sb
        $script:RulesPath = Write-TestRules -Sandbox $script:sb -Overrides @{ lifetimeCpuSharePercent = 5; lifetimeIoBytesPerHour = 1099511627776 }
        foreach ($index in 1..3) {
            Invoke-OrphanDummy -Sandbox $script:sb -Exe 'waitfor.exe' -Arguments @('/T', '300', (Get-SignalName)) | Out-Null
        }
        Start-Sleep -Seconds 4
        $script:Before = Get-SandboxFileList -Sandbox $script:sb
        $script:Result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath)
        $script:After = Get-SandboxFileList -Sandbox $script:sb
        $script:Snapshot = Get-TestSnapshot -Sandbox $script:sb
        $script:LeftoverRows = @($script:Snapshot.rows | Where-Object { $_.id -eq 'leftover' })
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'exits 0 and prints exactly one Scan complete line' {
        $script:Result.ExitCode | Should -Be 0
        $lines = @($script:Result.StdOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '^Scan complete: .+snapshot\.json \(\d+ rows, \d+ programs checked\)$'
        $script:Result.StdErr | Should -BeNullOrEmpty
    }

    It 'writes only snapshot.json in the sandbox' {
        @($script:After | Where-Object { $script:Before -notcontains $_ }) | Should -Be @('state\snapshot.json')
    }

    It 'starts, stops and changes no dummy' {
        foreach ($dummy in $script:sb.Dummies) {
            Get-DummyCreatedAt -ProcessId $dummy.pid | Should -Be $dummy.createdAt
        }
    }

    It 'writes the snapshot fields of data-model section 6' {
        $snapshot = $script:Snapshot
        $snapshot.schemaVersion | Should -Be 1
        $age = ([datetime]::UtcNow - (ConvertTo-UtcDateTime $snapshot.createdAt)).TotalSeconds
        [math]::Abs($age) | Should -BeLessThan 60
        $snapshot.platform | Should -BeExactly 'windows'
        $snapshot.sessionId | Should -Be (Get-Process -Id $PID).SessionId
        $snapshot.focus | Should -BeExactly 'memory'
        $snapshot.checked | Should -BeGreaterThan 0
        foreach ($name in @('processCount', 'memoryUsedBytes', 'memoryTotalBytes', 'cpuLoadPercent')) {
            $snapshot.totals.PSObject.Properties.Name | Should -Contain $name
        }
        $snapshot.PSObject.Properties.Name | Should -Contain 'rows'
    }

    It 'lists the orphaned waitfor dummies as the recommended leftover row' {
        $script:LeftoverRows.Count | Should -Be 1
        $row = $script:LeftoverRows[0]
        $row.category | Should -BeExactly 'leftover'
        $row.name | Should -BeExactly 'Leftover helpers from closed terminals'
        $row.count | Should -Be 3
        $row.freesBytes | Should -BeGreaterThan 0
        $row.recommended | Should -BeTrue
        @($row.targets | ForEach-Object { [int]$_.pid } | Sort-Object) | Should -Be @($script:sb.Dummies | ForEach-Object { [int]$_.pid } | Sort-Object)
    }

    It 'recommends no other row' {
        foreach ($row in @($script:Snapshot.rows | Where-Object { $_.id -ne 'leftover' })) {
            $row.recommended | Should -BeFalse
        }
    }

    It 'S1 S2 S3 never lists the scan ancestors, session 0 or an unknown path' {
        $chain = Get-SelfChain -Sample (Get-ProcessSample) -StopFolders (Get-ProcessCleanupRules -Path $script:RulesPath).resolvedProtectedPaths
        $sessionId = (Get-Process -Id $PID).SessionId
        foreach ($row in @($script:Snapshot.rows)) {
            foreach ($target in @($row.targets)) {
                $chain | Should -Not -Contain ([int]$target.pid)
                $target.path | Should -Not -BeNullOrEmpty
                $live = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $([int]$target.pid)" -Property ProcessId, SessionId
                if ($null -ne $live) {
                    $live.SessionId | Should -Be $sessionId
                }
            }
        }
    }
}

Describe 'scan.ps1 with one leftover dummy' {
    BeforeAll {
        $script:sb = Initialize-TestSandbox
        Build-TestDummies -Sandbox $script:sb
        $script:RulesPath = Write-TestRules -Sandbox $script:sb -Overrides @{ lifetimeCpuSharePercent = 5; lifetimeIoBytesPerHour = 1099511627776 }
        Invoke-OrphanDummy -Sandbox $script:sb -Exe 'waitfor.exe' -Arguments @('/T', '300', (Get-SignalName)) | Out-Null
        Start-Sleep -Seconds 4
        $script:Result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath)
        $script:Snapshot = Get-TestSnapshot -Sandbox $script:sb
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'I3 keeps the category label on a leftover row with one member' {
        $script:Result.ExitCode | Should -Be 0
        $rows = @($script:Snapshot.rows | Where-Object { $_.id -eq 'leftover' })
        $rows.Count | Should -Be 1
        $rows[0].count | Should -Be 1
        $rows[0].name | Should -BeExactly 'Leftover helpers from closed terminals'
    }
}

Describe 'scan.ps1 with US2 dummies' {
    BeforeAll {
        function Get-RowsOf {
            param([object]$Dummy)
            return @($script:Snapshot.rows | Where-Object { @($_.targets | Where-Object { [int]$_.pid -eq [int]$Dummy.pid }).Count -gt 0 })
        }

        $script:sb = Initialize-TestSandbox
        Build-TestDummies -Sandbox $script:sb
        $script:RulesPath = Write-TestRules -Sandbox $script:sb -Overrides @{ lifetimeCpuSharePercent = 5; lifetimeIoBytesPerHour = 1099511627776 }
        $script:Spin = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'spin.exe' -Arguments @()
        $script:Hang = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'hang.exe' -Arguments @((Join-Path $script:sb.Root 'never-thaw')) -Windowed
        $script:Hog = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'hog.exe' -Arguments @('150')
        $script:Form = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'form.exe' -Arguments @() -Windowed
        Start-Sleep -Seconds 7
        Wait-DummyQuiet -Dummy $script:Hog -TimeoutSeconds 30
        $script:Result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath)
        $script:Snapshot = Get-TestSnapshot -Sandbox $script:sb
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'S13 lists the busy spin dummy as the busy-leftover-spin row' {
        $script:Result.ExitCode | Should -Be 0
        $rows = @(Get-RowsOf -Dummy $script:Spin)
        $rows.Count | Should -Be 1
        $rows[0].id | Should -BeExactly 'busy-leftover-spin'
        $rows[0].category | Should -BeExactly 'busy-leftover'
        $rows[0].name | Should -BeExactly 'spin'
        $rows[0].reason | Should -BeExactly 'Left behind by a closed terminal, still active'
        $rows[0].count | Should -Be 1
        @($rows[0].targets).Count | Should -Be 1
        $rows[0].recommended | Should -BeFalse
    }

    It 'lists the frozen hang dummy as a not-responding row' {
        $rows = @(Get-RowsOf -Dummy $script:Hang)
        $rows.Count | Should -Be 1
        $rows[0].category | Should -BeExactly 'not-responding'
        $rows[0].reason | Should -BeExactly 'Not responding'
    }

    It 'lists the 150 MB hog dummy as an idle-background row' {
        $rows = @(Get-RowsOf -Dummy $script:Hog)
        $rows.Count | Should -Be 1
        $rows[0].category | Should -BeExactly 'idle-background'
        $rows[0].id | Should -Match '^p\d+-\d+$'
        $rows[0].count | Should -Be 1
        $rows[0].recommended | Should -BeFalse
    }

    It 'does not list the responsive form dummy' {
        @(Get-RowsOf -Dummy $script:Form).Count | Should -Be 0
    }

    It 'gives single rows a friendly name' {
        (Get-RowsOf -Dummy $script:Hog)[0].name | Should -Not -BeNullOrEmpty
    }
}

Describe 'scan.ps1 refusals' {
    BeforeAll {
        $script:sb = Initialize-TestSandbox
        $script:RulesPath = Write-TestRules -Sandbox $script:sb
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'S11 exits 3 for a state folder under TEMP' {
        $folder = Join-Path $env:TEMP ('pc-scan-' + [guid]::NewGuid().ToString('N'))
        $result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $folder, '-RulesPath', $script:RulesPath)
        $result.ExitCode | Should -Be 3
        $result.StdErr | Should -Match '^State folder refused: '
        Test-Path -LiteralPath $folder | Should -BeFalse
    }

    It 'S11 exits 3 for a junction state folder' {
        $target = Join-Path $script:sb.Root 'junction-target'
        $junction = Join-Path $script:sb.Root 'junction'
        [System.IO.Directory]::CreateDirectory($target) | Out-Null
        New-Item -ItemType Junction -Path $junction -Target $target | Out-Null
        try {
            $result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $junction, '-RulesPath', $script:RulesPath)
        } finally {
            [System.IO.Directory]::Delete($junction)
        }
        $result.ExitCode | Should -Be 3
        $result.StdErr | Should -Match 'is a link'
    }

    It 'exits 4 for a broken rules file' {
        $bad = Join-Path $script:sb.Root 'bad.json'
        [System.IO.File]::WriteAllText($bad, '{ broken')
        $result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $bad)
        $result.ExitCode | Should -Be 4
        $result.StdErr | Should -Match '^Rules file invalid: '
    }
}

Describe 'scan.ps1 focus' {
    BeforeAll {
        function Get-DummyOnlyRows {
            param([object]$Snapshot)
            $recorded = @($script:sb.Dummies | ForEach-Object { [int]$_.pid })
            return @($Snapshot.rows | Where-Object { @($_.targets | Where-Object { $recorded -notcontains [int]$_.pid }).Count -eq 0 })
        }

        $script:sb = Initialize-TestSandbox
        Build-TestDummies -Sandbox $script:sb
        $script:RulesPath = Write-TestRules -Sandbox $script:sb -Overrides @{ lifetimeCpuSharePercent = 5; lifetimeIoBytesPerHour = 1099511627776 }
        foreach ($index in 1..3) {
            Invoke-OrphanDummy -Sandbox $script:sb -Exe 'waitfor.exe' -Arguments @('/T', '300', (Get-SignalName)) | Out-Null
        }
        Invoke-OrphanDummy -Sandbox $script:sb -Exe 'spin.exe' -Arguments @() | Out-Null
        Invoke-OrphanDummy -Sandbox $script:sb -Exe 'hog.exe' -Arguments @('150') | Out-Null
        Start-Sleep -Seconds 4
        $script:MemoryResult = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath, '-Focus', 'memory')
        $script:MemorySnapshot = Get-TestSnapshot -Sandbox $script:sb
        $script:CpuResult = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath, '-Focus', 'cpu')
        $script:CpuSnapshot = Get-TestSnapshot -Sandbox $script:sb
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'writes focus memory and focus cpu into the snapshot' {
        $script:MemoryResult.ExitCode | Should -Be 0
        $script:CpuResult.ExitCode | Should -Be 0
        $script:MemorySnapshot.focus | Should -BeExactly 'memory'
        $script:CpuSnapshot.focus | Should -BeExactly 'cpu'
    }

    It 'gives both focuses the same row ids for the dummy rows' {
        $memoryIds = @(Get-DummyOnlyRows -Snapshot $script:MemorySnapshot | ForEach-Object { $_.id } | Sort-Object)
        $cpuIds = @(Get-DummyOnlyRows -Snapshot $script:CpuSnapshot | ForEach-Object { $_.id } | Sort-Object)
        $memoryIds.Count | Should -BeGreaterThan 0
        $cpuIds | Should -Be $memoryIds
    }

    It 'writes cpuPercent on every row' -ForEach @(
        @{ Name = 'memory' }
        @{ Name = 'cpu' }
    ) {
        $snapshot = if ($Name -eq 'cpu') { $script:CpuSnapshot } else { $script:MemorySnapshot }
        @($snapshot.rows).Count | Should -BeGreaterThan 0
        foreach ($row in $snapshot.rows) {
            $row.cpuPercent | Should -BeOfType [ValueType]
            [double]$row.cpuPercent | Should -BeGreaterOrEqual 0
            [double]$row.cpuPercent | Should -BeLessOrEqual 100
        }
    }

    It 'exits 2 for an unknown focus' {
        $result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath, '-Focus', 'disk')
        $result.ExitCode | Should -Be 2
        $result.StdErr.Trim() | Should -BeExactly 'Invalid argument: Focus must be cpu or memory'
    }
}
