BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path (Get-RepoRoot) 'skills\process-cleanup\scripts\classify.ps1')

    $script:SettleSeconds = 4

    function Get-SignalName {
        return 'pc' + [guid]::NewGuid().ToString('N').Substring(0, 16)
    }

    function Invoke-WaitforOrphans {
        param([int]$Count)
        foreach ($index in 1..$Count) {
            Invoke-OrphanDummy -Sandbox $script:sb -Exe 'waitfor.exe' -Arguments @('/T', '300', (Get-SignalName)) | Out-Null
        }
    }

    function Invoke-TestScan {
        Start-Sleep -Seconds $script:SettleSeconds
        $result = Invoke-ProcessCleanupScript -Name 'scan.ps1' -Arguments @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath)
        $result.ExitCode | Should -Be 0
    }

    function Invoke-TestClose {
        param([string[]]$CloseArguments, [switch]$GuardedBeforeEdit, [switch]$Async)
        if (-not $GuardedBeforeEdit -and (Test-Path -LiteralPath $script:SnapshotPath)) {
            $idsIndex = [array]::IndexOf($CloseArguments, '-Ids')
            Assert-OnlyDummyTargets -SnapshotPath $script:SnapshotPath -Ids @($CloseArguments[$idsIndex + 1]) -Dummies $script:sb.Dummies
        }
        $name = 'close.ps1'
        $arguments = @('-StateDir', $script:sb.State, '-RulesPath', $script:RulesPath) + $CloseArguments
        if ($Async) {
            return Invoke-ProcessCleanupScriptAsync -Sandbox $script:sb -Name $name -Arguments $arguments
        }
        return Invoke-ProcessCleanupScript -Name $name -Arguments $arguments
    }

    function Get-OutputLines {
        param([object]$Result)
        return , @($Result.StdOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }

    function Get-LogRows {
        return @(Get-Content -LiteralPath $script:LogPath | Where-Object { $_ } | ForEach-Object { , @($_ -split "`t") })
    }

    function Test-DummyAlive {
        param([object]$Dummy)
        return (Get-DummyCreatedAt -ProcessId $Dummy.pid) -eq $Dummy.createdAt
    }

    function Get-DummyOf {
        param([object]$Target)
        return $script:sb.Dummies | Where-Object { [int]$_.pid -eq [int]$Target.pid } | Select-Object -First 1
    }

    function Initialize-CloseSandbox {
        $script:sb = Initialize-TestSandbox
        Build-TestDummies -Sandbox $script:sb
        $script:SnapshotPath = Join-Path $script:sb.State 'snapshot.json'
        $script:LogPath = Join-Path $script:sb.State 'close.log'
    }

    function Clear-CloseState {
        Clear-TestDummies -Sandbox $script:sb
        foreach ($path in @($script:SnapshotPath, $script:LogPath)) {
            if (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Force
            }
        }
    }
}

Describe 'close script' {
    BeforeAll {
        Initialize-CloseSandbox
        $script:RulesPath = Write-TestRules -Sandbox $script:sb -Overrides @{ lifetimeCpuSharePercent = 5; lifetimeIoBytesPerHour = 1099511627776 }
    }

    AfterEach {
        Clear-CloseState
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

        It 'S9 refuses an id that is not in the snapshot and closes nothing' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'nothere')
            $result.ExitCode | Should -Be 0
            (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 0 (0 needed force) | Skipped 0 | Failed 0'
            (Get-OutputLines -Result $result)[2] | Should -BeExactly 'Not closed: 1 unknown choice (not in the last scan)'
            $refused = @(Get-LogRows | Where-Object { $_[1] -eq 'nothere' })
            $refused.Count | Should -Be 1
            $refused[0][4] | Should -BeExactly 'refused'
            foreach ($dummy in $script:sb.Dummies) {
                Test-DummyAlive -Dummy $dummy | Should -BeTrue
            }
        }

        It 'S7 skips a target that exited' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            $gone = $script:sb.Dummies[0]
            Stop-Process -Id $gone.pid -Force
            Wait-Process -Id $gone.pid -Timeout 5 -ErrorAction SilentlyContinue
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            $result.ExitCode | Should -Be 0
            $lines = Get-OutputLines -Result $result
            $lines[1] | Should -BeExactly 'Closed 2 (0 needed force) | Skipped 1 | Failed 0'
            $lines[2] | Should -BeExactly 'Not closed: waitfor (already closed)'
        }

        It 'S7 skips a target whose creation time differs' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Assert-OnlyDummyTargets -SnapshotPath $script:SnapshotPath -Ids @('leftover') -Dummies $script:sb.Dummies
            Edit-TestSnapshot -Sandbox $script:sb -Change {
                param($snapshot)
                $target = @($snapshot.rows | Where-Object { $_.id -eq 'leftover' })[0].targets[0]
                $script:EditedPid = [int]$target.pid
                $target.createdAt = Format-UtcTimestamp ((ConvertTo-UtcDateTime $target.createdAt).AddSeconds(1))
            }
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover') -GuardedBeforeEdit
            $lines = Get-OutputLines -Result $result
            $lines[1] | Should -BeExactly 'Closed 2 (0 needed force) | Skipped 1 | Failed 0'
            $lines[2] | Should -BeExactly 'Not closed: waitfor (changed since the scan)'
            $edited = $script:sb.Dummies | Where-Object { [int]$_.pid -eq $script:EditedPid } | Select-Object -First 1
            Test-DummyAlive -Dummy $edited | Should -BeTrue
        }

        It 'S13 skips a leftover target that is busy now' {
            Invoke-WaitforOrphans -Count 1
            $spin = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'spin.exe' -Arguments @()
            Invoke-TestScan
            $script:SpinDummy = $spin
            Edit-TestSnapshot -Sandbox $script:sb -Change {
                param($snapshot)
                $target = @($snapshot.rows | Where-Object { $_.id -eq 'leftover' })[0].targets[0]
                $target.pid = [int]$script:SpinDummy.pid
                $target.createdAt = [string]$script:SpinDummy.createdAt
            }
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 0 (0 needed force) | Skipped 1 | Failed 0'
            Test-DummyAlive -Dummy $spin | Should -BeTrue
        }

        It 'D1 closes every target of a busy-leftover row, including one that went quiet' {
            Invoke-WaitforOrphans -Count 1
            $spin = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'spin.exe' -Arguments @()
            Invoke-TestScan
            $waitfor = $script:sb.Dummies[0]
            Edit-TestSnapshot -Sandbox $script:sb -Change {
                param($snapshot)
                $leftover = @($snapshot.rows | Where-Object { $_.id -eq 'leftover' })[0]
                $busy = @($snapshot.rows | Where-Object { $_.id -eq 'busy-leftover-spin' })[0]
                $quiet = @($leftover.targets)[0]
                $busy.targets = @($busy.targets) + @($quiet)
                $busy.count = @($busy.targets).Count
            }
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'busy-leftover-spin')
            $result.ExitCode | Should -Be 0
            (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 2 (0 needed force) | Skipped 0 | Failed 0'
            Test-DummyAlive -Dummy $spin | Should -BeFalse
            Test-DummyAlive -Dummy $waitfor | Should -BeFalse
        }
        It 'S10 dry run closes nothing' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover', '-DryRun')
            $result.ExitCode | Should -Be 0
            $lines = Get-OutputLines -Result $result
            $lines.Count | Should -Be 1
            $lines[0] | Should -Match '^Dry run: nothing closed\. Would close 3 programs, about \d+ MB\.$'
            foreach ($dummy in $script:sb.Dummies) {
                Test-DummyAlive -Dummy $dummy | Should -BeTrue
            }
            Test-Path -LiteralPath $script:LogPath | Should -BeFalse
        }

        It 'closes exactly the leftover targets and no other dummy' {
            Invoke-WaitforOrphans -Count 3
            $waitfors = @($script:sb.Dummies)
            $hog = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'hog.exe' -Arguments @('150')
            Invoke-TestScan
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            $result.ExitCode | Should -Be 0
            $lines = Get-OutputLines -Result $result
            $lines.Count | Should -Be 2
            $lines[0] | Should -Match '^Programs: \d+ -> \d+ \| Memory in use: .+ -> .+ \(freed .+\) \| CPU: \d+% -> \d+%$'
            $lines[1] | Should -BeExactly 'Closed 3 (0 needed force) | Skipped 0 | Failed 0'
            foreach ($dummy in $waitfors) {
                Test-DummyAlive -Dummy $dummy | Should -BeFalse
            }
            Test-DummyAlive -Dummy $hog | Should -BeTrue
        }

        It 'S8 leaves a child of a selected target running' {
            $pair = Invoke-ChildDummy -Sandbox $script:sb -ChildExe 'waitfor.exe' -ChildArguments @('/T', '300', (Get-SignalName))
            Invoke-TestScan
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 1 (0 needed force) | Skipped 0 | Failed 0'
            Test-DummyAlive -Dummy $pair.Parent | Should -BeFalse
            Test-DummyAlive -Dummy $pair.Child | Should -BeTrue
        }

        It 'stops windowless targets and logs them as stopped' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Invoke-TestClose -CloseArguments @('-Ids', 'leftover') | Out-Null
            $targets = @(Get-LogRows | Where-Object { $_[1] -eq 'leftover' })
            $targets.Count | Should -Be 3
            foreach ($row in $targets) {
                $row[4] | Should -BeExactly 'stopped'
            }
        }

        It 'writes the start line, one line per target and the end line to close.log' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Invoke-TestClose -CloseArguments @('-Ids', 'leftover') | Out-Null
            $rows = Get-LogRows
            $rows.Count | Should -Be 5
            foreach ($row in $rows) {
                $row.Count | Should -Be 7
            }
            $rows[0][3] | Should -BeExactly 'run'
            $rows[0][4] | Should -BeExactly 'start'
            $rows[0][6] | Should -BeExactly 'ids=leftover'
            foreach ($index in 1..3) {
                $rows[$index][1] | Should -BeExactly 'leftover'
                $rows[$index][4] | Should -BeExactly 'stopped'
            }
            $rows[4][3] | Should -BeExactly 'run'
            $rows[4][4] | Should -BeExactly 'end'
            $rows[4][6] | Should -BeExactly 'failed=0'
        }

        It 'S9 exits 6 for a snapshot older than the limit and closes nothing' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Edit-TestSnapshot -Sandbox $script:sb -Change {
                param($snapshot)
                $snapshot.createdAt = Format-UtcTimestamp ([datetime]::UtcNow.AddMinutes(-16))
            }
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            $result.ExitCode | Should -Be 6
            $result.StdErr | Should -Match '^Snapshot too old or from another session: '
            foreach ($dummy in $script:sb.Dummies) {
                Test-DummyAlive -Dummy $dummy | Should -BeTrue
            }
            Test-Path -LiteralPath $script:LogPath | Should -BeFalse
        }

        It 'M4 exits 6 for a snapshot created in the future and closes nothing' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Edit-TestSnapshot -Sandbox $script:sb -Change {
                param($snapshot)
                $snapshot.createdAt = Format-UtcTimestamp ([datetime]::UtcNow.AddMinutes(10))
            }
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            $result.ExitCode | Should -Be 6
            $result.StdErr | Should -Match '^Snapshot too old or from another session: '
            foreach ($dummy in $script:sb.Dummies) {
                Test-DummyAlive -Dummy $dummy | Should -BeTrue
            }
            Test-Path -LiteralPath $script:LogPath | Should -BeFalse
        }

        It 'S9 exits 6 for a snapshot from another session' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Edit-TestSnapshot -Sandbox $script:sb -Change {
                param($snapshot)
                $snapshot.sessionId = (Get-Process -Id $PID).SessionId + 1
            }
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            $result.ExitCode | Should -Be 6
            foreach ($dummy in $script:sb.Dummies) {
                Test-DummyAlive -Dummy $dummy | Should -BeTrue
            }
        }

        It 'exits 3 when the snapshot is missing' {
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover')
            $result.ExitCode | Should -Be 3
            $result.StdErr | Should -Match 'has no snapshot.json'
        }

        It 'exits 2 when no id is given' {
            $result = Invoke-TestClose -CloseArguments @('-Ids', ' , ')
            $result.ExitCode | Should -Be 2
            $result.StdErr.Trim() | Should -BeExactly 'Invalid argument: no ids'
        }

        It 'accepts a comma list and drops blanks and duplicates' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover, ,leftover,nothere')
            (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 3 (0 needed force) | Skipped 0 | Failed 0'
            (Get-LogRows)[0][6] | Should -BeExactly 'ids=leftover,nothere'
        }

        It 'G4-M2 exits 3 for a snapshot whose rows or targets lack required fields' {
            Invoke-WaitforOrphans -Count 3
            Invoke-TestScan
            Assert-OnlyDummyTargets -SnapshotPath $script:SnapshotPath -Ids @('leftover') -Dummies $script:sb.Dummies
            $backup = Join-Path $script:sb.Root 'snapshot.backup.json'
            Copy-Item -LiteralPath $script:SnapshotPath -Destination $backup
            $removals = @(
                { param($snapshot) $snapshot.rows[0].PSObject.Properties.Remove('id') }
                { param($snapshot) $snapshot.rows[0].PSObject.Properties.Remove('category') }
                { param($snapshot) $snapshot.rows[0].PSObject.Properties.Remove('targets') }
                { param($snapshot) $snapshot.rows[0].targets[0].PSObject.Properties.Remove('pid') }
                { param($snapshot) $snapshot.rows[0].targets[0].PSObject.Properties.Remove('createdAt') }
            )
            foreach ($removal in $removals) {
                Edit-TestSnapshot -Sandbox $script:sb -Change $removal
                $result = Invoke-TestClose -CloseArguments @('-Ids', 'leftover') -GuardedBeforeEdit
                $result.ExitCode | Should -Be 3
                $result.StdErr | Should -Match 'snapshot\.json is not valid'
                Copy-Item -LiteralPath $backup -Destination $script:SnapshotPath -Force
            }
            foreach ($dummy in $script:sb.Dummies) {
                Test-DummyAlive -Dummy $dummy | Should -BeTrue
            }
            Test-Path -LiteralPath $script:LogPath | Should -BeFalse
        }
}

Describe 'close script with windows' {
    BeforeAll {
        function Get-ThawPath {
            return Join-Path $script:sb.Root ('thaw-' + [guid]::NewGuid().ToString('N'))
        }

        function Invoke-HangDummy {
            param([string]$ThawPath, [int]$PoliteSeconds)
            $script:RulesPath = Write-TestRules -Sandbox $script:sb -Overrides @{ lifetimeCpuSharePercent = 5; lifetimeIoBytesPerHour = 1099511627776; politeCloseSeconds = $PoliteSeconds }
            $dummy = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'hang.exe' -Arguments @($ThawPath) -Windowed
            Start-Sleep -Seconds 7
            return $dummy
        }

        function Get-RowOfDummy {
            param([object]$Dummy)
            $snapshot = Get-TestSnapshot -Sandbox $script:sb
            return $snapshot.rows | Where-Object { @($_.targets | Where-Object { [int]$_.pid -eq [int]$Dummy.pid }).Count -gt 0 } | Select-Object -First 1
        }

        function Get-LogRowOfDummy {
            param([object]$Dummy)
            return Get-LogRows | Where-Object { $_[2] -eq [string]$Dummy.pid } | Select-Object -First 1
        }

        Initialize-CloseSandbox
    }

    AfterEach {
        Clear-CloseState
    }

    AfterAll {
        Clear-TestSandbox -Sandbox $script:sb
    }

    It 'closes a frozen window that responds again during the polite wait as closed' {
        $thaw = Get-ThawPath
        $hang = Invoke-HangDummy -ThawPath $thaw -PoliteSeconds 30
        Invoke-TestScan
        $run = Invoke-TestClose -CloseArguments @('-Ids', (Get-RowOfDummy -Dummy $hang).id) -Async
        Wait-CloseLogLine -Path $script:LogPath -Pattern '	run	start	' -TimeoutSeconds 60 | Should -BeTrue
        New-Item -ItemType File -Path $thaw | Out-Null
        $result = Wait-ProcessCleanupScript -Run $run -TimeoutSeconds 90
        $result.ExitCode | Should -Be 0
        (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 1 (0 needed force) | Skipped 0 | Failed 0'
        (Get-LogRowOfDummy -Dummy $hang)[4] | Should -BeExactly 'closed'
        Test-DummyAlive -Dummy $hang | Should -BeFalse
    }

    It 'forces a frozen window after politeCloseSeconds and marks it needed force' {
        $hang = Invoke-HangDummy -ThawPath (Get-ThawPath) -PoliteSeconds 3
        Invoke-TestScan
        $result = Invoke-TestClose -CloseArguments @('-Ids', (Get-RowOfDummy -Dummy $hang).id)
        $result.ExitCode | Should -Be 0
        (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 1 (1 needed force) | Skipped 0 | Failed 0'
        (Get-LogRowOfDummy -Dummy $hang)[4] | Should -BeExactly 'forced'
        Test-DummyAlive -Dummy $hang | Should -BeFalse
    }

    It 'S8 stops a windowless target without waiting for the polite close timer' {
        $hang = Invoke-HangDummy -ThawPath (Get-ThawPath) -PoliteSeconds 20
        $hog = Invoke-OrphanDummy -Sandbox $script:sb -Exe 'hog.exe' -Arguments @('150')
        Wait-DummyQuiet -Dummy $hog -TimeoutSeconds 30
        Invoke-TestScan
        $ids = @((Get-RowOfDummy -Dummy $hang).id, (Get-RowOfDummy -Dummy $hog).id) -join ','
        $run = Invoke-TestClose -CloseArguments @('-Ids', $ids) -Async
        Wait-CloseLogLine -Path $script:LogPath -Pattern '	run	start	' -TimeoutSeconds 60 | Should -BeTrue
        $deadline = [datetime]::UtcNow.AddSeconds(5)
        while ((Test-DummyAlive -Dummy $hog) -and [datetime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 100
        }
        Test-DummyAlive -Dummy $hog | Should -BeFalse
        $run.Process.HasExited | Should -BeFalse
        $result = Wait-ProcessCleanupScript -Run $run -TimeoutSeconds 90
        (Get-OutputLines -Result $result)[1] | Should -BeExactly 'Closed 2 (1 needed force) | Skipped 0 | Failed 0'
        (Get-LogRowOfDummy -Dummy $hog)[4] | Should -BeExactly 'stopped'
        (Get-LogRowOfDummy -Dummy $hang)[4] | Should -BeExactly 'forced'
    }

    It 'S7 skips a not-responding target whose window recovered' {
        $thaw = Get-ThawPath
        $hang = Invoke-HangDummy -ThawPath $thaw -PoliteSeconds 3
        Invoke-TestScan
        $row = Get-RowOfDummy -Dummy $hang
        New-Item -ItemType File -Path $thaw | Out-Null
        Start-Sleep -Seconds 2
        $result = Invoke-TestClose -CloseArguments @('-Ids', $row.id)
        $lines = Get-OutputLines -Result $result
        $lines[1] | Should -BeExactly 'Closed 0 (0 needed force) | Skipped 1 | Failed 0'
        $lines[2] | Should -BeExactly ('Not closed: {0} (changed since the scan)' -f $row.name)
        Test-DummyAlive -Dummy $hang | Should -BeTrue
    }
}
