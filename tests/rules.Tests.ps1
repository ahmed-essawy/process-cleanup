BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:RealPath = Join-Path (Get-RepoRoot) 'skills\process-cleanup\rules\rules.json'
    $script:FixturePath = Join-Path (Get-RepoRoot) 'tests\fixtures\rules.test.json'
    $script:sb = Initialize-TestSandbox
    $script:Real = Get-Content -LiteralPath $script:RealPath -Raw | ConvertFrom-Json
    $script:Fixture = Get-Content -LiteralPath $script:FixturePath -Raw | ConvertFrom-Json
    $script:ExpectedNames = @(
        'system', 'registry', 'smss', 'csrss', 'wininit', 'winlogon', 'services', 'lsass', 'fontdrvhost', 'dwm',
        'sihost', 'ctfmon', 'taskhostw', 'runtimebroker', 'searchhost', 'startmenuexperiencehost',
        'shellexperiencehost', 'textinputhost', 'explorer', 'conhost', 'cmd', 'powershell', 'pwsh',
        'windowsterminal', 'wt', 'openconsole', 'msmpeng', 'nissrv', 'securityhealthservice',
        'securityhealthsystray', 'smartscreen', 'mpdefendercoreservice', 'avgsvc', 'avastsvc', 'ekrn', 'avp',
        'mcshield', 'nortonsvc', 'bdservicehost', 'mbamservice', 'mbam', 'onedrive', 'onedrive.sync.service',
        'claude', 'codex', 'gemini', 'antigravity', 'cursor', 'code'
    )
    $vendors = @(
        'NVIDIA Corporation', 'NVIDIA', 'AMD', 'Intel', 'Realtek', 'Common Files', 'Avast Software', 'AVG',
        'ESET', 'Kaspersky Lab', 'McAfee', 'Norton', 'Bitdefender', 'Malwarebytes'
    )
    $script:ExpectedPaths = @(
        '${SystemRoot}', '${ProgramFiles}/Windows Defender', '${ProgramData}/Microsoft/Windows Defender',
        '${ProgramFiles}/Microsoft Security Client'
    )
    foreach ($vendor in $vendors) {
        $script:ExpectedPaths += '${ProgramFiles}/' + $vendor
        $script:ExpectedPaths += '${ProgramFiles(x86)}/' + $vendor
    }
    $script:ExpectedPaths += @(
        '${ProgramData}/Avast Software', '${ProgramData}/Malwarebytes', '${ProgramData}/McAfee', '${ProgramData}/Norton'
    )
    $script:ExpectedTools = @(
        'bash', 'sh', 'tail', 'head', 'grep', 'cat', 'sleep', 'cut', 'sed', 'awk', 'find', 'xargs', 'tee', 'wc',
        'sort', 'uniq', 'timeout', 'less'
    )
    $script:ExpectedFolders = @(
        '${ProgramFiles}/Git/usr/bin', '${ProgramFiles}/Git/bin', '${LOCALAPPDATA}/Programs/Git/usr/bin',
        'C:/msys64/usr/bin', 'C:/cygwin64/bin'
    )

    function Write-ChangedRules {
        param([scriptblock]$Change)
        $data = Get-Content -LiteralPath $script:RealPath -Raw | ConvertFrom-Json
        & $Change $data
        $path = Join-Path $script:sb.Root ([guid]::NewGuid().ToString('N') + '.json')
        Write-JsonFile -InputObject $data -Path $path
        return $path
    }
}

AfterAll {
    Clear-TestSandbox -Sandbox $script:sb
}

Describe 'rules.json' {
    It 'accepts the real rules.json' {
        { Get-ProcessCleanupRules -Path $script:RealPath } | Should -Not -Throw
    }

    It 'accepts the test fixture rules.test.json' {
        { Get-ProcessCleanupRules -Path $script:FixturePath } | Should -Not -Throw
    }

    It 'has version 1 and platform windows' {
        foreach ($data in @($script:Real, $script:Fixture)) {
            $data.version | Should -Be 1
            $data.platform | Should -BeExactly 'windows'
        }
    }

    It 'uses the default thresholds of data-model section 1' {
        $thresholds = $script:Real.thresholds
        $thresholds.sampleSeconds | Should -Be 5
        $thresholds.quietCpuMs | Should -Be 10
        $thresholds.lifetimeCpuSharePercent | Should -Be 0.05
        $thresholds.lifetimeIoBytesPerHour | Should -Be 10485760
        $thresholds.leftoverMinAgeMinutes | Should -Be 60
        $thresholds.idleMinAgeMinutes | Should -Be 120
        $thresholds.ownRowMinBytes | Should -Be 209715200
        $thresholds.snapshotMaxAgeMinutes | Should -Be 15
        $thresholds.politeCloseSeconds | Should -Be 10
    }

    It 'has unique lowercase protected names and leftover tool names' {
        foreach ($data in @($script:Real, $script:Fixture)) {
            foreach ($list in @(@($data.protectedNames), @($data.leftoverTools.names))) {
                foreach ($name in $list) {
                    $name | Should -MatchExactly '^[a-z0-9._-]+$'
                }
                @($list | Select-Object -Unique).Count | Should -Be $list.Count
            }
        }
    }

    It 'protects every name of research R4' {
        @($script:Real.protectedNames).Count | Should -Be 49
        $script:Real.protectedNames | Should -BeExactly $script:ExpectedNames
    }

    It 'protects the Windows, Defender and vendor folders' {
        @($script:Real.protectedPaths).Count | Should -Be 36
        $script:Real.protectedPaths | Should -BeExactly $script:ExpectedPaths
    }

    It 'lists the leftover tools and folders of research R6' {
        $script:Real.leftoverTools.names | Should -BeExactly $script:ExpectedTools
        $script:Real.leftoverTools.folders | Should -BeExactly $script:ExpectedFolders
    }

    It 'lists exactly the four categories in the fixed order with only leftover recommended and both leftover categories grouped' {
        $categories = @($script:Real.categories)
        @($categories.id) | Should -BeExactly @('leftover', 'busy-leftover', 'not-responding', 'idle-background')
        @($categories.label) | Should -BeExactly @(
            'Leftover helpers from closed terminals', 'Busy leftovers', 'Not responding', 'Idle in the background'
        )
        foreach ($category in $categories) {
            $category.recommended | Should -Be ($category.id -eq 'leftover')
            $category.grouped | Should -Be ($category.id -in @('leftover', 'busy-leftover'))
        }
    }

    It 'keeps protected names, paths and categories identical in the fixture' {
        $script:Fixture.protectedNames | Should -BeExactly $script:Real.protectedNames
        $script:Fixture.protectedPaths | Should -BeExactly $script:Real.protectedPaths
        (ConvertTo-Json -InputObject $script:Fixture.categories -Depth 8) | Should -BeExactly (ConvertTo-Json -InputObject $script:Real.categories -Depth 8)
    }

    It 'rejects a file with a fifth category' {
        $path = Write-ChangedRules {
            param($data)
            $extra = [pscustomobject]@{ id = 'leftover'; label = 'Extra'; recommended = $false; grouped = $false }
            $data.categories = @($data.categories) + $extra
        }
        { Get-ProcessCleanupRules -Path $path } | Should -Throw "Rules file invalid: $path"
    }

    It 'rejects a file with a missing threshold' {
        $path = Write-ChangedRules {
            param($data)
            $data.thresholds.PSObject.Properties.Remove('politeCloseSeconds')
        }
        { Get-ProcessCleanupRules -Path $path } | Should -Throw "Rules file invalid: $path"
    }

    It 'rejects a file with invalid JSON' {
        $path = Join-Path $script:sb.Root 'broken.json'
        [System.IO.File]::WriteAllText($path, '{ broken')
        { Get-ProcessCleanupRules -Path $path } | Should -Throw "Rules file invalid: $path"
    }

    It 'rejects a threshold outside its range' {
        $path = Write-ChangedRules {
            param($data)
            $data.thresholds.sampleSeconds = 31
        }
        { Get-ProcessCleanupRules -Path $path } | Should -Throw "Rules file invalid: $path"
    }

    It 'rejects an upper case protected name' {
        $path = Write-ChangedRules {
            param($data)
            $data.protectedNames = @($data.protectedNames) + 'Explorer'
        }
        { Get-ProcessCleanupRules -Path $path } | Should -Throw "Rules file invalid: $path"
    }

    It 'rejects an unknown top-level property' {
        $path = Write-ChangedRules {
            param($data)
            $data | Add-Member -NotePropertyName extra -NotePropertyValue 1
        }
        { Get-ProcessCleanupRules -Path $path } | Should -Throw "Rules file invalid: $path"
    }

    It 'resolves tokens into resolvedProtectedPaths and resolvedLeftoverFolders' {
        $rules = Get-ProcessCleanupRules -Path $script:RealPath
        $rules.resolvedProtectedPaths | Should -Contain $env:SystemRoot
        $rules.resolvedLeftoverFolders | Should -Contain (Join-Path $env:ProgramFiles 'Git\usr\bin')
    }
}
