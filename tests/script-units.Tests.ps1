BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path (Get-RepoRoot) 'skills\process-cleanup\scripts\classify.ps1')
    $script:ScriptsDir = Join-Path (Get-RepoRoot) 'skills\process-cleanup\scripts'
    $script:ClosePath = Join-Path $script:ScriptsDir 'close.ps1'
    . (Get-ScriptDefinitions -Path $script:ClosePath)

    $script:Created = '2026-11-25T09:00:00.0000000Z'
    $script:CreatedTicks = (ConvertTo-UtcDateTime $script:Created).Ticks

    function Build-TestItem {
        return [pscustomobject]@{ RowId = 'leftover'; Label = 'tail'; TargetPid = 4242; CreatedAt = $script:Created; Name = 'tail.exe'; PrivateBytes = [long]1048576; HasWindow = $false; Outcome = 'confirmed'; Detail = '' }
    }

    function Build-FakeHandle {
        param([bool]$HasExited, [datetime]$StartTime, [scriptblock]$Refresh)
        $process = [pscustomobject]@{ HasExited = $HasExited; StartTime = $StartTime }
        $process | Add-Member -MemberType ScriptMethod -Name Refresh -Value $Refresh
        return [pscustomobject]@{ Item = (Build-TestItem); Process = $process }
    }
}

Describe 'close.ps1 stop outcomes' {
    BeforeEach {
        $script:LiveCalls = 0
    }

    It 'I2 Invoke-TargetStop gives skipped already closed when the target exits before the stop' {
        Mock Get-LiveCreatedTicks { $script:LiveCalls++; if ($script:LiveCalls -eq 1) { return $script:CreatedTicks }; return $null }
        Mock Stop-Process { throw [Microsoft.PowerShell.Commands.ProcessCommandException]::new('Cannot find a process with the process identifier 4242.') }
        $result = Invoke-TargetStop -Item (Build-TestItem)
        $result.Outcome | Should -BeExactly 'skipped'
        $result.Detail | Should -BeExactly 'already closed'
    }

    It 'I2 Invoke-TargetStop gives skipped changed since the scan when the PID was reused before the failed stop' {
        Mock Get-LiveCreatedTicks { $script:LiveCalls++; if ($script:LiveCalls -eq 1) { return $script:CreatedTicks }; return $script:CreatedTicks + 10000000 }
        Mock Stop-Process { throw [Microsoft.PowerShell.Commands.ProcessCommandException]::new('Cannot find a process with the process identifier 4242.') }
        $result = Invoke-TargetStop -Item (Build-TestItem)
        $result.Outcome | Should -BeExactly 'skipped'
        $result.Detail | Should -BeExactly 'changed since the scan'
    }

    It 'I2 Invoke-TargetStop gives failed access denied when the same process cannot be stopped' {
        Mock Get-LiveCreatedTicks { $script:LiveCalls++; if ($script:LiveCalls -eq 1) { return $script:CreatedTicks }; return $script:CreatedTicks }
        Mock Stop-Process { throw [System.UnauthorizedAccessException]::new('Access is denied') }
        $result = Invoke-TargetStop -Item (Build-TestItem)
        $result.Outcome | Should -BeExactly 'failed'
        $result.Detail | Should -BeExactly 'access denied'
    }

    It 'I2 Invoke-TargetStop gives stopped when the stop works' {
        Mock Get-LiveCreatedTicks { $script:CreatedTicks }
        Mock Stop-Process { }
        $result = Invoke-TargetStop -Item (Build-TestItem)
        $result.Outcome | Should -BeExactly 'stopped'
        $result.Detail | Should -BeExactly ''
        Should -Invoke Stop-Process -Times 1 -Exactly
    }

    It 'I2 a target that exited on its own is not a failure in the summary' {
        $item = Build-TestItem
        $item.Outcome = 'skipped'
        $item.Detail = 'already closed'
        $totals = [ordered]@{ processCount = 10; memoryUsedBytes = [long]2147483648; memoryTotalBytes = [long]4294967296; cpuLoadPercent = 5 }
        $lines = @(Get-SummaryLines -Before $totals -After $totals -Items @($item) -RefusedCount 0)
        $lines[1] | Should -BeExactly 'Closed 0 (0 needed force) | Skipped 1 | Failed 0'
        $lines[2] | Should -BeExactly 'Not closed: tail (already closed)'
        Get-FailedCount -Items @($item) | Should -Be 0
    }
}

Describe 'close.ps1 held process state' {
    BeforeAll {
        $script:Start = ConvertTo-UtcDateTime $script:Created
    }

    It 'M2 Get-HeldProcessState returns same for the checked process' {
        $handle = Build-FakeHandle -HasExited $false -StartTime $script:Start -Refresh {}
        Get-HeldProcessState -Handle $handle | Should -BeExactly 'same'
    }

    It 'M2 Get-HeldProcessState returns exited for an exited process' {
        $handle = Build-FakeHandle -HasExited $true -StartTime $script:Start -Refresh {}
        Get-HeldProcessState -Handle $handle | Should -BeExactly 'exited'
    }

    It 'M2 Get-HeldProcessState returns changed when the start time differs by more than 1 ms' {
        $handle = Build-FakeHandle -HasExited $false -StartTime $script:Start.AddMilliseconds(2) -Refresh {}
        Get-HeldProcessState -Handle $handle | Should -BeExactly 'changed'
    }

    It 'M2 Get-HeldProcessState returns denied when the process cannot be read' {
        $handle = Build-FakeHandle -HasExited $false -StartTime $script:Start -Refresh { throw [System.UnauthorizedAccessException]::new('x') }
        Get-HeldProcessState -Handle $handle | Should -BeExactly 'denied'
    }

    It 'TR1 Get-HeldProcessState returns exited when the process exits while the start time is read' {
        $handle = Build-FakeHandle -HasExited $false -StartTime $script:Start -Refresh {}
        $script:ExitReads = 0
        $handle.Process | Add-Member -MemberType ScriptProperty -Name HasExited -Force -Value { $script:ExitReads++; return $script:ExitReads -gt 1 }
        $handle.Process | Add-Member -MemberType ScriptProperty -Name StartTime -Force -Value { throw [System.InvalidOperationException]::new('exited') }
        Get-HeldProcessState -Handle $handle | Should -BeExactly 'exited'
    }

    It 'TR1 Get-HeldProcessState returns changed when the start time cannot be read and the process is still running' {
        $handle = Build-FakeHandle -HasExited $false -StartTime $script:Start -Refresh {}
        $handle.Process | Add-Member -MemberType ScriptProperty -Name StartTime -Force -Value { throw [System.InvalidOperationException]::new('gone') }
        Get-HeldProcessState -Handle $handle | Should -BeExactly 'changed'
    }

    It 'M2 Invoke-ForceStop records failed access denied for a process it cannot read' {
        $handle = Build-FakeHandle -HasExited $false -StartTime $script:Start -Refresh { throw [System.UnauthorizedAccessException]::new('x') }
        Invoke-ForceStop -Handle $handle
        $handle.Item.Outcome | Should -BeExactly 'failed'
        $handle.Item.Detail | Should -BeExactly 'access denied'
    }

    It 'M2 Invoke-ForceStop records closed for a process that exited during the wait' {
        $handle = Build-FakeHandle -HasExited $true -StartTime $script:Start -Refresh {}
        Invoke-ForceStop -Handle $handle
        $handle.Item.Outcome | Should -BeExactly 'closed'
    }

    It 'M1 Open-LiveProcess pins the handle of the checked process and returns it' {
        $item = Build-TestItem
        $item.TargetPid = $PID
        $item.CreatedAt = Format-UtcTimestamp (Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $PID" -Property CreationDate).CreationDate
        $handle = Open-LiveProcess -Item $item
        try {
            $handle.Process.Id | Should -Be $PID
            $handle.Process.Handle | Should -Not -Be ([IntPtr]::Zero)
            $item.Outcome | Should -BeExactly 'confirmed'
        } finally {
            $handle.Process.Dispose()
        }
    }

    It 'M1 Open-LiveProcess skips a pinned process whose state changed' {
        $item = Build-TestItem
        $item.TargetPid = $PID
        $item.CreatedAt = Format-UtcTimestamp (Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $PID" -Property CreationDate).CreationDate
        Mock Get-HeldProcessState { 'changed' }
        Open-LiveProcess -Item $item | Should -BeNullOrEmpty
        $item.Outcome | Should -BeExactly 'skipped'
        $item.Detail | Should -BeExactly 'changed since the scan'
    }

    It 'M1 Open-LiveProcess records failed access denied when the pinned process cannot be read' {
        $item = Build-TestItem
        $item.TargetPid = $PID
        $item.CreatedAt = Format-UtcTimestamp (Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $PID" -Property CreationDate).CreationDate
        Mock Get-HeldProcessState { 'denied' }
        Open-LiveProcess -Item $item | Should -BeNullOrEmpty
        $item.Outcome | Should -BeExactly 'failed'
        $item.Detail | Should -BeExactly 'access denied'
    }
}

Describe 'close.ps1 summary lines' {
    It 'M5 Get-NotClosedLine adds one unknown choice' {
        Get-NotClosedLine -Items @() -RefusedCount 1 | Should -BeExactly 'Not closed: 1 unknown choice (not in the last scan)'
    }

    It 'M5 Get-NotClosedLine counts several unknown choices after the skipped items' {
        $item = Build-TestItem
        $item.Outcome = 'skipped'
        $item.Detail = 'already closed'
        Get-NotClosedLine -Items @($item) -RefusedCount 2 | Should -BeExactly 'Not closed: tail (already closed), 2 unknown choices (not in the last scan)'
    }

    It 'M5 Get-NotClosedLine returns nothing when nothing was skipped, failed or refused' {
        Get-NotClosedLine -Items @() -RefusedCount 0 | Should -BeNullOrEmpty
    }
}

Describe 'script structure' {
    It 'M3 writes the close.log target lines and the end line in a finally block' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ClosePath, [ref]$tokens, [ref]$errors)
        $tries = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.TryStatementAst] }, $false) | Where-Object {
            $_.Body.Extent.Text -match 'Invoke-ConfirmedItems' -and $_.Finally.Extent.Text -match 'Write-CloseLog' -and $_.Finally.Extent.Text -match "'end'"
        })
        $tries.Count | Should -Be 1
    }

    It 'TR2 M3 still writes the target lines and the run end line when the closing step throws' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ClosePath, [ref]$tokens, [ref]$errors)
        $try = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.TryStatementAst] }, $false) | Where-Object {
            $_.Body.Extent.Text -match 'Invoke-ConfirmedItems'
        })[0]
        $runClosing = [scriptblock]::Create($try.Extent.Text)
        Mock Invoke-ConfirmedItems { throw 'closing failed' }
        Mock Write-CloseLog {}
        Mock Add-CloseLogLine {}
        $context = @(
            [psvariable]::new('items', @()),
            [psvariable]::new('refusedIds', @()),
            [psvariable]::new('logPath', 'unused'),
            [psvariable]::new('rules', [pscustomobject]@{ thresholds = [pscustomobject]@{ politeCloseSeconds = 1 } })
        )
        { $runClosing.InvokeWithContext(@{}, $context) } | Should -Throw '*closing failed*'
        Should -Invoke Write-CloseLog -Times 1 -Exactly
        Should -Invoke Add-CloseLogLine -Times 1 -Exactly -ParameterFilter { $Outcome -eq 'end' }
    }

    It 'M6 <Name> checks Windows before it reads LOCALAPPDATA' -ForEach @(@{ Name = 'scan.ps1' }, @{ Name = 'close.ps1' }) {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:ScriptsDir $Name))
        $windowsIndex = $text.IndexOf('if (-not (Test-IsWindows))')
        $windowsIndex | Should -BeGreaterOrEqual 0
        $windowsIndex | Should -BeLessThan $text.IndexOf('$env:LOCALAPPDATA')
    }
}
