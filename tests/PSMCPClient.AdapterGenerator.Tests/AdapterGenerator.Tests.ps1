BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $generatorPath = Join-Path `
        $repoRoot `
        'src/PSMCPClient.AdapterGenerator/PSMCPClient.AdapterGenerator.psd1'
    $specificationPath = Join-Path `
        $repoRoot `
        'examples/SyntheticTeamsAdapter/adapter.json'

    if ($env:PSMCPCLIENT_TEST_MODULE_PATH) {
        Import-Module $env:PSMCPCLIENT_TEST_MODULE_PATH -Force
    }
    Import-Module $generatorPath -Force
}

Describe 'PSMCPClient.AdapterGenerator' {
    It 'exports the deterministic generator commands' {
        (Get-Command -Module PSMCPClient.AdapterGenerator).Name |
            Sort-Object |
            Should -Be @(
                'Build-McpAdapterModule'
                'New-McpAdapterProject'
                'Test-McpAdapterContract'
                'Test-McpAdapterSpecification'
            )
    }

    It 'validates the synthetic Teams specification' {
        Test-McpAdapterSpecification $specificationPath |
            Should -BeTrue
    }

    It 'creates a valid project skeleton without control characters' {
        $projectPath = Join-Path $TestDrive 'new-project'
        New-McpAdapterProject `
            -Path $projectPath `
            -Name 'Example.Adapter' `
            -DefaultServerName 'ExampleServer' |
            Out-Null

        Test-McpAdapterSpecification (
            Join-Path $projectPath 'adapter.json'
        ) | Should -BeTrue
        $readme = Get-Content `
            -LiteralPath (Join-Path $projectPath 'README.md') `
            -Raw
        $readme | Should -Not -Match '[\x00-\x08\x0B\x0C\x0E-\x1F]'
    }

    It 'rejects fixture paths that leave the specification directory' {
        $invalidPath = Join-Path $TestDrive 'invalid-adapter.json'
        $specification = Get-Content -LiteralPath $specificationPath -Raw |
            ConvertFrom-Json -Depth 100
        $specification.tests[0].pages[0].fixture = '../live-response.json'
        $specification |
            ConvertTo-Json -Depth 100 |
            Set-Content -LiteralPath $invalidPath -Encoding utf8NoBOM

        {
            Test-McpAdapterSpecification $invalidPath
        } | Should -Throw '*relative*parent directories*'
    }

    It 'produces byte-identical modules from the same inputs' {
        $firstPath = Join-Path $TestDrive 'first'
        $secondPath = Join-Path $TestDrive 'second'

        Build-McpAdapterModule `
            -SpecificationPath $specificationPath `
            -OutputPath $firstPath
        Build-McpAdapterModule `
            -SpecificationPath $specificationPath `
            -OutputPath $secondPath

        $firstFiles = Get-ChildItem -LiteralPath $firstPath -Recurse -File |
            ForEach-Object {
                $_.FullName.Substring($firstPath.Length + 1)
            } |
            Sort-Object
        $secondFiles = Get-ChildItem -LiteralPath $secondPath -Recurse -File |
            ForEach-Object {
                $_.FullName.Substring($secondPath.Length + 1)
            } |
            Sort-Object
        $secondFiles | Should -Be $firstFiles

        foreach ($relativePath in $firstFiles) {
            (Get-FileHash `
                -LiteralPath (Join-Path $firstPath $relativePath) `
                -Algorithm SHA256).Hash |
                Should -Be (
                    Get-FileHash `
                        -LiteralPath (Join-Path $secondPath $relativePath) `
                        -Algorithm SHA256
                ).Hash
        }

        $generatedSource = Get-Content `
            -LiteralPath (
                Join-Path $firstPath 'PSMCPClient.Examples.Teams.psm1'
            ) `
            -Raw
        $generatedSource | Should -Not -Match [regex]::Escape($repoRoot)
    }

    It 'uses the specification-defined offset argument in generated tests' {
        $projectPath = Join-Path $TestDrive 'custom-offset'
        $fixturePath = Join-Path $projectPath 'fixtures'
        New-Item -ItemType Directory -Path $fixturePath -Force | Out-Null
        Copy-Item `
            -Path (
                Join-Path `
                    $repoRoot `
                    'examples/SyntheticTeamsAdapter/fixtures/*'
            ) `
            -Destination $fixturePath

        $specification = Get-Content -LiteralPath $specificationPath -Raw |
            ConvertFrom-Json -Depth 100
        $specification.commands[0].response.pagination.offsetArgument = 'skip'
        $customSpecificationPath = Join-Path $projectPath 'adapter.json'
        $specification |
            ConvertTo-Json -Depth 100 |
            Set-Content `
                -LiteralPath $customSpecificationPath `
                -Encoding utf8NoBOM

        $outputPath = Join-Path $projectPath 'out'
        Build-McpAdapterModule `
            -SpecificationPath $customSpecificationPath `
            -OutputPath $outputPath

        $generatedTest = Get-Content `
            -LiteralPath (
                Join-Path `
                    $outputPath `
                    'Tests/PSMCPClient.Examples.Teams.Tests.ps1'
            ) `
            -Raw
        $generatedTest | Should -Match "\`$Arguments\['skip'\]"
        $generatedTest | Should -Not -Match "\`$Arguments\['from'\]"
    }

    It 'will not overwrite an unrelated directory' {
        $outputPath = Join-Path $TestDrive 'unrelated'
        New-Item -ItemType Directory -Path $outputPath | Out-Null
        Set-Content `
            -LiteralPath (Join-Path $outputPath 'keep.txt') `
            -Value 'do not replace'

        {
            Build-McpAdapterModule `
                -SpecificationPath $specificationPath `
                -OutputPath $outputPath `
                -Force
        } | Should -Throw '*not marked*'
    }

    It 'blocks generated commands before invocation when a contract drifts' {
        $outputPath = Join-Path $TestDrive 'drift'
        Build-McpAdapterModule `
            -SpecificationPath $specificationPath `
            -OutputPath $outputPath
        $manifestPath = Join-Path `
            $outputPath `
            'PSMCPClient.Examples.Teams.psd1'
        Import-Module $manifestPath -Force

        Mock Get-McpServer -ModuleName PSMCPClient.Examples.Teams {
            [pscustomobject] @{
                FingerprintAlgorithm = 'psmcpclient-v1'
                Tools = @(
                    [pscustomobject] @{
                        Name = 'SearchTeamMessagesQueryParameters'
                        ContractFingerprint = ('d' * 64) -join ''
                        MetadataFingerprint = ('c' * 64) -join ''
                    }
                )
            }
        }
        Mock Invoke-McpTool -ModuleName PSMCPClient.Examples.Teams {
            throw 'Invocation should have been blocked.'
        }

        {
            Search-SyntheticTeamsMessage -QueryString 'test'
        } | Should -Throw '*changed incompatibly*'
        Should -Invoke `
            Invoke-McpTool `
            -ModuleName PSMCPClient.Examples.Teams `
            -Times 0

        Remove-Module PSMCPClient.Examples.Teams -Force
    }

    It 'stops on MCP invocation errors without reporting response-shape noise' {
        $outputPath = Join-Path $TestDrive 'invocation-error'
        Build-McpAdapterModule `
            -SpecificationPath $specificationPath `
            -OutputPath $outputPath
        $manifestPath = Join-Path `
            $outputPath `
            'PSMCPClient.Examples.Teams.psd1'
        Import-Module $manifestPath -Force

        Mock Get-McpServer -ModuleName PSMCPClient.Examples.Teams {
            [pscustomobject] @{
                FingerprintAlgorithm = 'psmcpclient-v1'
                Tools = @(
                    [pscustomobject] @{
                        Name = 'SearchTeamMessagesQueryParameters'
                        ContractFingerprint = ('b' * 64) -join ''
                        MetadataFingerprint = ('c' * 64) -join ''
                    }
                )
            }
        }
        Mock Invoke-McpTool -ModuleName PSMCPClient.Examples.Teams {
            Write-Error 'Session not found'
        }

        {
            Search-SyntheticTeamsMessage -QueryString 'test'
        } | Should -Throw '*Session not found*'

        Remove-Module PSMCPClient.Examples.Teams -Force
    }
}
