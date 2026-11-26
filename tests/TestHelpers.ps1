Set-StrictMode -Version Latest
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'skills\process-cleanup\scripts\common.ps1')

$script:SandboxBase = Join-Path $env:LOCALAPPDATA 'process-cleanup-tests'
$script:DummyLifetimeSeconds = 300
$script:DummyLifetimeMilliseconds = $script:DummyLifetimeSeconds * 1000
$script:RemoveAttempts = 40
$script:RemoveRetryMilliseconds = 250
$script:QuietCheckSeconds = 1
$script:WindowReferences = 'System.Windows.Forms, System.Drawing'

$script:SpinSource = @'
using System;
using System.Diagnostics;
using System.Threading;

public static class Spin
{
    public static int Main(string[] args)
    {
        if (args.Length >= 2 && args[0] == "quiet")
        {
            return RunQuiet(args);
        }
        Stopwatch watch = Stopwatch.StartNew();
        long value = 1;
        while (watch.ElapsedMilliseconds < __LIFETIME__)
        {
            value = value * 31 + 7;
        }
        return value == 42 ? 1 : 0;
    }

    private static int RunQuiet(string[] args)
    {
        string[] childArguments = new string[args.Length - 2];
        for (int index = 2; index < args.Length; index++)
        {
            childArguments[index - 2] = "\"" + args[index] + "\"";
        }
        ProcessStartInfo start = new ProcessStartInfo(args[1]);
        start.Arguments = string.Join(" ", childArguments);
        start.UseShellExecute = false;
        start.CreateNoWindow = true;
        Process.Start(start);
        Thread.Sleep(__LIFETIME__);
        return 0;
    }
}
'@

$script:HogSource = @'
using System;
using System.Collections.Generic;
using System.Threading;

public static class Hog
{
    public static int Main(string[] args)
    {
        int blocks = int.Parse(args[0]);
        List<byte[]> list = new List<byte[]>();
        for (int index = 0; index < blocks; index++)
        {
            byte[] block = new byte[1048576];
            for (int offset = 0; offset < block.Length; offset += 4096)
            {
                block[offset] = 1;
            }
            list.Add(block);
        }
        Thread.Sleep(__LIFETIME__);
        GC.KeepAlive(list);
        return 0;
    }
}
'@

$script:WindowSourceTemplate = @'
using System;
using System.IO;
using System.Threading;
using System.Windows.Forms;

public static class WindowDummy
{
    [STAThread]
    public static void Main(string[] args)
    {
        string thawFile = args.Length > 0 ? args[0] : null;
        Form form = new Form();
        form.Text = "process-cleanup test dummy";
        form.WindowState = FormWindowState.Minimized;
        form.ShowInTaskbar = true;
        Thread exitThread = new Thread(delegate ()
        {
            Thread.Sleep(__LIFETIME__);
            Environment.Exit(0);
        });
        exitThread.IsBackground = true;
        exitThread.Start();
__FREEZE__
        Application.Run(form);
    }
}
'@

$script:FreezeSource = @'
        System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        timer.Interval = 500;
        timer.Tick += delegate (object sender, EventArgs e)
        {
            timer.Stop();
            while (thawFile == null || !File.Exists(thawFile))
            {
                Thread.Sleep(100);
            }
        };
        timer.Start();
'@

function Get-RepoRoot {
    Split-Path -Parent $PSScriptRoot
}

function Get-ScriptDefinitions {
    param([string]$Path)
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    $parts = foreach ($statement in $ast.EndBlock.Statements) {
        if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
            $statement.Extent.Text
        } elseif ($statement -is [System.Management.Automation.Language.AssignmentStatementAst] -and $statement.Left.Extent.Text -like '$script:*') {
            $statement.Extent.Text
        }
    }
    return [scriptblock]::Create(($parts -join "`n"))
}

function Assert-SandboxPath {
    param([string]$Path)
    $base = [System.IO.Path]::GetFullPath($script:SandboxBase) + '\'
    $full = [System.IO.Path]::GetFullPath($Path)
    if (-not $full.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Sandbox path outside process-cleanup-tests: $Path"
    }
}

function Initialize-TestSandbox {
    $root = Join-Path $script:SandboxBase ([guid]::NewGuid().ToString('N'))
    $bin = Join-Path $root 'bin'
    $state = Join-Path $root 'state'
    Assert-SandboxPath $root
    [System.IO.Directory]::CreateDirectory($bin) | Out-Null
    [System.IO.Directory]::CreateDirectory($state) | Out-Null
    return [pscustomobject]@{
        Root = [System.IO.Path]::GetFullPath($root)
        Bin = [System.IO.Path]::GetFullPath($bin)
        State = [System.IO.Path]::GetFullPath($state)
        Dummies = [System.Collections.Generic.List[object]]::new()
    }
}

function Get-LiveProcessCreation {
    param([int]$ProcessId)
    $live = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcessId" -Property ProcessId, CreationDate
    if ($null -eq $live) {
        return $null
    }
    return Format-UtcTimestamp $live.CreationDate
}

function Close-RecordedDummy {
    param([object]$Dummy)
    $targetPid = [int]$Dummy.pid
    if ((Get-LiveProcessCreation -ProcessId $targetPid) -ne $Dummy.createdAt) {
        return
    }
    Stop-Process -Id $targetPid -Force -ErrorAction SilentlyContinue
    Wait-Process -Id $targetPid -Timeout 5 -ErrorAction SilentlyContinue
}

function Clear-TestSandbox {
    param([object]$Sandbox)
    Clear-TestDummies -Sandbox $Sandbox
    Assert-SandboxPath $Sandbox.Root
    for ($attempt = 1; $attempt -le $script:RemoveAttempts; $attempt++) {
        if (-not (Test-Path -LiteralPath $Sandbox.Root)) {
            return
        }
        try {
            Remove-Item -LiteralPath $Sandbox.Root -Recurse -Force -ErrorAction Stop
        } catch {
            if ($attempt -eq $script:RemoveAttempts) {
                throw
            }
            Start-Sleep -Milliseconds $script:RemoveRetryMilliseconds
        }
    }
}

function ConvertTo-ProcessArgument {
    param([string]$Value)
    if ($Value -match '^[A-Za-z0-9_./:\\-]+$') {
        return $Value
    }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Write-TestRules {
    param(
        [object]$Sandbox,
        [hashtable]$Overrides
    )
    $fixture = Join-Path (Get-RepoRoot) 'tests\fixtures\rules.test.json'
    $raw = [System.IO.File]::ReadAllText($fixture).Replace('__SANDBOX_BIN__', $Sandbox.Bin.Replace('\', '/'))
    $data = $raw | ConvertFrom-Json
    if ($null -ne $Overrides) {
        foreach ($key in $Overrides.Keys) {
            if ($null -eq $data.thresholds.PSObject.Properties[$key]) {
                throw "Unknown threshold: $key"
            }
            $data.thresholds.$key = $Overrides[$key]
        }
    }
    $path = Join-Path $Sandbox.Root 'rules.json'
    Write-JsonFile -InputObject $data -Path $path
    return $path
}

function Get-DummyCreatedAt {
    param([int]$ProcessId)
    return Get-LiveProcessCreation -ProcessId $ProcessId
}

function Get-DummySources {
    $lifetime = [string]$script:DummyLifetimeMilliseconds
    $window = $script:WindowSourceTemplate.Replace('__LIFETIME__', $lifetime)
    return [ordered]@{
        'spin' = @{ Source = $script:SpinSource.Replace('__LIFETIME__', $lifetime); Type = 'ConsoleApplication'; References = '' }
        'hog' = @{ Source = $script:HogSource.Replace('__LIFETIME__', $lifetime); Type = 'ConsoleApplication'; References = '' }
        'form' = @{ Source = $window.Replace('__FREEZE__', ''); Type = 'WindowsApplication'; References = $script:WindowReferences }
        'hang' = @{ Source = $window.Replace('__FREEZE__', $script:FreezeSource); Type = 'WindowsApplication'; References = $script:WindowReferences }
    }
}

function Build-TestDummy {
    param(
        [object]$Sandbox,
        [string]$Name,
        [hashtable]$Definition
    )
    $sourceDir = Join-Path $Sandbox.Root 'src'
    [System.IO.Directory]::CreateDirectory($sourceDir) | Out-Null
    $sourcePath = Join-Path $sourceDir "$Name.cs"
    $exePath = Join-Path $Sandbox.Bin "$Name.exe"
    [System.IO.File]::WriteAllText($sourcePath, $Definition.Source, (New-Object System.Text.UTF8Encoding $false))
    $command = "Add-Type -Path '$sourcePath' -OutputAssembly '$exePath' -OutputType $($Definition.Type)"
    if ($Definition.References) {
        $command += " -ReferencedAssemblies $($Definition.References)"
    }
    & powershell.exe -NoProfile -NonInteractive -Command $command 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exePath)) {
        throw "Dummy build failed: $Name"
    }
}

function Build-TestDummies {
    param([object]$Sandbox)
    $sources = Get-DummySources
    foreach ($name in $sources.Keys) {
        Build-TestDummy -Sandbox $Sandbox -Name $name -Definition $sources[$name]
    }
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\waitfor.exe') -Destination (Join-Path $Sandbox.Bin 'waitfor.exe')
}

function Invoke-Launcher {
    param([string]$ScriptText)
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($ScriptText))
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = 'powershell.exe'
    $start.Arguments = "-NoProfile -NonInteractive -EncodedCommand $encoded"
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.CreateNoWindow = $true
    $launcher = [System.Diagnostics.Process]::Start($start)
    $output = $launcher.StandardOutput.ReadToEnd()
    $launcher.WaitForExit()
    return $output.Trim()
}

function Invoke-OrphanDummy {
    param(
        [object]$Sandbox,
        [string]$Exe,
        [string[]]$Arguments,
        [switch]$Windowed
    )
    $exePath = (Join-Path $Sandbox.Bin $Exe).Replace("'", "''")
    $style = if ($Windowed) { 'Normal' } else { 'Hidden' }
    $argumentText = ''
    if (@($Arguments).Count -gt 0) {
        $joined = (@($Arguments) | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' '
        $argumentText = " -ArgumentList '" + $joined.Replace("'", "''") + "'"
    }
    $scriptText = "`$ProgressPreference = 'SilentlyContinue'; `$p = Start-Process -FilePath '$exePath'$argumentText -WindowStyle $style -PassThru; [Console]::Out.Write(`$p.Id)"
    $dummyPid = [int](Invoke-Launcher -ScriptText $scriptText)
    $dummy = [pscustomobject]@{ pid = $dummyPid; createdAt = (Get-DummyCreatedAt -ProcessId $dummyPid); exe = $Exe }
    $Sandbox.Dummies.Add($dummy)
    return $dummy
}

function Wait-ChildProcess {
    param(
        [int]$ParentId,
        [string]$ChildExe
    )
    $deadline = [datetime]::UtcNow.AddSeconds(5)
    while ([datetime]::UtcNow -lt $deadline) {
        $child = @(Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId = $ParentId AND Name = '$ChildExe'" -Property ProcessId, CreationDate) | Select-Object -First 1
        if ($null -ne $child) {
            return $child
        }
        Start-Sleep -Milliseconds 100
    }
    throw 'Child dummy did not start'
}

function Get-DummyActivity {
    param([int]$ProcessId)
    $live = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcessId" -Property KernelModeTime, UserModeTime, ReadTransferCount, WriteTransferCount, OtherTransferCount
    if ($null -eq $live) {
        throw "Dummy $ProcessId is not running"
    }
    return '{0}|{1}|{2}|{3}|{4}' -f $live.KernelModeTime, $live.UserModeTime, $live.ReadTransferCount, $live.WriteTransferCount, $live.OtherTransferCount
}

function Wait-DummyQuiet {
    param(
        [object]$Dummy,
        [int]$TimeoutSeconds
    )
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    $previous = Get-DummyActivity -ProcessId $Dummy.pid
    while ([datetime]::UtcNow -lt $deadline) {
        Start-Sleep -Seconds $script:QuietCheckSeconds
        $current = Get-DummyActivity -ProcessId $Dummy.pid
        if ($current -eq $previous) {
            return
        }
        $previous = $current
    }
    throw "Dummy $($Dummy.pid) did not become quiet within $TimeoutSeconds seconds"
}

function Invoke-ChildDummy {
    param(
        [object]$Sandbox,
        [string]$ChildExe,
        [string[]]$ChildArguments
    )
    $arguments = @('quiet', (Join-Path $Sandbox.Bin $ChildExe)) + @($ChildArguments)
    $parent = Invoke-OrphanDummy -Sandbox $Sandbox -Exe 'spin.exe' -Arguments $arguments
    $live = Wait-ChildProcess -ParentId $parent.pid -ChildExe $ChildExe
    $child = [pscustomobject]@{ pid = [int]$live.ProcessId; createdAt = (Format-UtcTimestamp $live.CreationDate); exe = $ChildExe }
    $Sandbox.Dummies.Add($child)
    return [pscustomobject]@{ Parent = $parent; Child = $child }
}

function Assert-DummyTarget {
    param(
        [object]$Target,
        [string]$RowId,
        [object[]]$Dummies
    )
    $targetTicks = (ConvertTo-UtcDateTime $Target.createdAt).Ticks
    foreach ($dummy in $Dummies) {
        if ([int]$dummy.pid -eq [int]$Target.pid -and (ConvertTo-UtcDateTime $dummy.createdAt).Ticks -eq $targetTicks) {
            return
        }
    }
    throw "Test guard: target $($Target.pid) $($Target.name) in row $RowId is not a test dummy"
}

function Assert-OnlyDummyTargets {
    param(
        [string]$SnapshotPath,
        [string[]]$Ids,
        [object[]]$Dummies
    )
    $requested = @($Ids | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $snapshot = Get-Content -LiteralPath $SnapshotPath -Raw | ConvertFrom-Json
    foreach ($row in @($snapshot.rows | Where-Object { $requested -contains $_.id })) {
        foreach ($target in @($row.targets)) {
            Assert-DummyTarget -Target $target -RowId $row.id -Dummies $Dummies
        }
    }
}

function Invoke-ProcessCleanupScript {
    param(
        [string]$Name,
        [string[]]$Arguments
    )
    $script = Join-Path (Get-RepoRoot) "skills\process-cleanup\scripts\$Name"
    $argumentList = [System.Collections.Generic.List[string]]::new()
    foreach ($part in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (ConvertTo-ProcessArgument $script))) {
        $argumentList.Add($part)
    }
    foreach ($argument in @($Arguments)) {
        $argumentList.Add((ConvertTo-ProcessArgument $argument))
    }
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = (Get-Process -Id $PID).Path
    $start.Arguments = $argumentList -join ' '
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.CreateNoWindow = $true
    $child = [System.Diagnostics.Process]::Start($start)
    $outputTask = $child.StandardOutput.ReadToEndAsync()
    $errorTask = $child.StandardError.ReadToEndAsync()
    $child.WaitForExit()
    return [pscustomobject]@{
        ExitCode = $child.ExitCode
        StdOut = $outputTask.Result
        StdErr = $errorTask.Result
    }
}

function Clear-TestDummies {
    param([object]$Sandbox)
    $recorded = @($Sandbox.Dummies)
    [array]::Reverse($recorded)
    foreach ($dummy in $recorded) {
        Close-RecordedDummy -Dummy $dummy
    }
    $Sandbox.Dummies.Clear()
}

function Get-TestSnapshot {
    param([object]$Sandbox)
    return Get-Content -LiteralPath (Join-Path $Sandbox.State 'snapshot.json') -Raw | ConvertFrom-Json
}

function Edit-TestSnapshot {
    param(
        [object]$Sandbox,
        [scriptblock]$Change
    )
    $snapshot = Get-TestSnapshot -Sandbox $Sandbox
    & $Change $snapshot
    Write-JsonFile -InputObject $snapshot -Path (Join-Path $Sandbox.State 'snapshot.json')
}

function Invoke-ProcessCleanupScriptAsync {
    param(
        [object]$Sandbox,
        [string]$Name,
        [string[]]$Arguments
    )
    $script = Join-Path (Get-RepoRoot) "skills\process-cleanup\scripts\$Name"
    $argumentList = [System.Collections.Generic.List[string]]::new()
    foreach ($part in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script)) {
        $argumentList.Add((ConvertTo-ProcessArgument $part))
    }
    foreach ($argument in @($Arguments)) {
        $argumentList.Add((ConvertTo-ProcessArgument $argument))
    }
    $runId = [guid]::NewGuid().ToString('N')
    $outPath = Join-Path $Sandbox.Root "out-$runId.txt"
    $errPath = Join-Path $Sandbox.Root "err-$runId.txt"
    $process = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList ($argumentList -join ' ') -RedirectStandardOutput $outPath -RedirectStandardError $errPath -NoNewWindow -PassThru
    $null = $process.Handle
    return [pscustomobject]@{ Process = $process; OutPath = $outPath; ErrPath = $errPath }
}

function Read-OptionalText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return ''
    }
    return [System.IO.File]::ReadAllText($Path)
}

function Wait-ProcessCleanupScript {
    param(
        [object]$Run,
        [int]$TimeoutSeconds
    )
    if (-not $Run.Process.WaitForExit($TimeoutSeconds * 1000)) {
        throw "Script did not finish in $TimeoutSeconds seconds"
    }
    return [pscustomobject]@{
        ExitCode = $Run.Process.ExitCode
        StdOut = Read-OptionalText -Path $Run.OutPath
        StdErr = Read-OptionalText -Path $Run.ErrPath
    }
}

function Wait-CloseLogLine {
    param(
        [string]$Path,
        [string]$Pattern,
        [int]$TimeoutSeconds
    )
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([datetime]::UtcNow -lt $deadline) {
        if ((Test-Path -LiteralPath $Path) -and @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue | Where-Object { $_ -match $Pattern }).Count -gt 0) {
            return $true
        }
        Start-Sleep -Milliseconds 100
    }
    return $false
}
