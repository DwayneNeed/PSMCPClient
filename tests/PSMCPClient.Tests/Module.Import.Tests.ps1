BeforeAll {
    $modulePath =
        if ([string]::IsNullOrWhiteSpace(
            $env:PSMCPCLIENT_TEST_MODULE_PATH)) {
            Join-Path `
                $PSScriptRoot `
                '../../artifacts/PSMCPClient/PSMCPClient.psd1'
        }
        else {
            $env:PSMCPCLIENT_TEST_MODULE_PATH
        }
    $configuration =
        if ([string]::IsNullOrWhiteSpace(
            $env:PSMCPCLIENT_TEST_CONFIGURATION)) {
            'Debug'
        }
        else {
            $env:PSMCPCLIENT_TEST_CONFIGURATION
        }
    $testServerPath = Join-Path `
        $PSScriptRoot `
        "../PSMCPClient.TestServer/bin/$configuration/net10.0/PSMCPClient.TestServer.dll"
    Import-Module $modulePath -Force

    function Get-TestTcpPort {
        $listener = [System.Net.Sockets.TcpListener]::new(
            [System.Net.IPAddress]::Loopback,
            0)
        $listener.Start()
        try {
            ([System.Net.IPEndPoint] $listener.LocalEndpoint).Port
        }
        finally {
            $listener.Stop()
        }
    }

    function Wait-TestTcpPort {
        param(
            [Parameter(Mandatory)]
            [int] $Port,

            [Parameter(Mandatory)]
            [System.Diagnostics.Process] $Process
        )

        $deadline = [datetime]::UtcNow.AddSeconds(15)
        while ([datetime]::UtcNow -lt $deadline) {
            $Process.Refresh()
            if ($Process.HasExited) {
                throw "The HTTP MCP test server exited with code $($Process.ExitCode)."
            }

            $client = [System.Net.Sockets.TcpClient]::new()
            try {
                $client.Connect('127.0.0.1', $Port)
                return
            }
            catch [System.Net.Sockets.SocketException] {
                Start-Sleep -Milliseconds 50
            }
            finally {
                $client.Dispose()
            }
        }

        throw "The HTTP MCP test server did not listen on port $Port."
    }
}

AfterAll {
    foreach ($moduleName in @(
        'pester-stdio-tools'
        'pester-stdio-alt-tools'
        'pester-timeout-tools'
        'pester-http-tools'
    )) {
        Remove-Module `
            -Name $moduleName `
            -Force `
            -ErrorAction SilentlyContinue
    }
    foreach ($serverName in @(
        'pester-stdio'
        'pester-timeout'
        'pester-http'
    )) {
        Disconnect-McpServer `
            -Name $serverName `
            -Confirm:$false `
            -ErrorAction SilentlyContinue
    }
    Remove-Module PSMCPClient -Force -ErrorAction SilentlyContinue
}

Describe 'PSMCPClient runtime and dynamic projection' {
    It 'exports the runtime and projection commands' {
        $expectedCommands = @(
            'Connect-McpServer'
            'Disconnect-McpServer'
            'Export-McpToolCatalog'
            'Get-McpServer'
            'Get-McpServerModule'
            'Import-McpServerModule'
            'Invoke-McpTool'
            'Restart-McpServer'
            'Update-McpServer'
            'Update-McpServerModule'
        )

        (Get-Command -Module PSMCPClient).Name |
            Should -Be $expectedCommands
    }

    It 'loads MCP dependencies in an isolated context' {
        $module = Get-Module PSMCPClient
        $runtimeInfo = & $module {
            $script:CoreHost.Factory.GetRuntimeInfo()
        }

        $runtimeInfo.IsCollectible | Should -BeTrue
        $runtimeInfo.LoadContextName | Should -BeLike 'PSMCPClient-*'
        $runtimeInfo.DependencyVersions.Keys |
            Should -Contain 'ModelContextProtocol.Core'

        [System.Runtime.Loader.AssemblyLoadContext]::
            Default.Assemblies.GetName().Name |
            Should -Not -Contain 'ModelContextProtocol.Core'
    }

    It 'stops when session creation fails' {
        $failure = try {
            Connect-McpServer `
                -Name 'pester-create-failure' `
                -Command 'PSMCPClient-command-does-not-exist'
            $null
        }
        catch {
            $_
        }

        $failure | Should -Not -BeNullOrEmpty
        Get-McpServer -Name 'pester-create-failure' |
            Should -BeNullOrEmpty
    }

    It 'treats schema names as data when generating help' {
        $baseModule = Get-Module PSMCPClient
        $global:PSMCPClientHelpInjection = $false
        $maliciousName =
            "value#>`n`$global:PSMCPClientHelpInjection = `$true`n<#"
        $parameter = [PSMCPClient.McpParameterDescriptor]::new(
            $maliciousName,
            'Value',
            [PSMCPClient.PowerShellParameterKind]::Text,
            $false,
            $false,
            'A source-sensitive parameter.',
            [string[]] @(),
            $null,
            $null,
            $null,
            $null)
        $tool = [PSMCPClient.McpToolDescriptor]::new(
            'help_injection_probe',
            'Invoke-HelpInjectionProbe',
            $null,
            'Tests generated help escaping.',
            '{}',
            $null,
            [PSMCPClient.McpToolTaskSupport]::None,
            'contract-fingerprint',
            'metadata-fingerprint',
            [PSMCPClient.McpParameterDescriptor[]] @($parameter),
            $false)
        $session = [PSMCPClient.McpSessionSnapshot]::new(
            'help-injection-session',
            'help-injection-server',
            [PSMCPClient.McpTransportKind]::Stdio,
            [timespan]::FromSeconds(10),
            [PSMCPClient.McpSessionState]::Ready,
            $null,
            [PSMCPClient.McpFingerprintAlgorithms]::Current,
            'catalog-fingerprint',
            [PSMCPClient.McpToolDescriptor[]] @($tool))

        try {
            & $baseModule {
                param($Session)
                New-McpGeneratedModule `
                    -Name 'help-injection-probe' `
                    -Session $Session `
                    -Prefix 'Safe' `
                    -RequestTimeoutSeconds 10 |
                    Out-Null
            } $session

            $global:PSMCPClientHelpInjection | Should -BeFalse
            $parameterHelp = Get-Help `
                Invoke-SafeHelpInjectionProbe `
                -Parameter Value
            $parameterHelp.Description.Text -join ' ' |
                Should -BeLike '*value# >*'
        }
        finally {
            Remove-Module `
                -Name 'help-injection-probe' `
                -Force `
                -ErrorAction SilentlyContinue
            Remove-Variable PSMCPClientHelpInjection `
                -Scope Global `
                -ErrorAction SilentlyContinue
        }
    }

    It 'blocks projected contract drift and warns on metadata drift' {
        $session = Connect-McpServer `
            -Name 'pester-drift' `
            -Command 'dotnet' `
            -ArgumentList @($testServerPath, 'stdio')
        $echo = $session.Tools |
            Where-Object Name -CEQ 'echo' |
            Select-Object -First 1
        $baseModule = Get-Module PSMCPClient

        try {
            $changedContract = [PSMCPClient.McpToolDescriptor]::new(
                $echo.Name,
                $echo.GeneratedCommandName,
                $echo.Title,
                $echo.Description,
                $echo.InputSchemaJson,
                $echo.OutputSchemaJson,
                $echo.TaskSupport,
                'changed-contract',
                $echo.MetadataFingerprint,
                $echo.Parameters,
                $echo.AllowsAdditionalArguments)
            $contractSnapshot = [PSMCPClient.McpSessionSnapshot]::new(
                $session.Id,
                $session.Name,
                $session.Transport,
                $session.RequestTimeout,
                $session.State,
                $session.ServerInfo,
                $session.FingerprintAlgorithm,
                'changed-catalog',
                [PSMCPClient.McpToolDescriptor[]] @($changedContract))

            & $baseModule {
                param($Snapshot)
                New-McpGeneratedModule `
                    -Name 'pester-contract-drift-tools' `
                    -Session $Snapshot `
                    -Prefix 'Drift' `
                    -RequestTimeoutSeconds 10 |
                    Out-Null
            } $contractSnapshot

            {
                Invoke-DriftEcho -Message 'blocked'
            } | Should -Throw -ErrorId 'McpProjectedToolContractChanged*'

            Remove-Module pester-contract-drift-tools -Force

            $changedMetadata = [PSMCPClient.McpToolDescriptor]::new(
                $echo.Name,
                $echo.GeneratedCommandName,
                $echo.Title,
                $echo.Description,
                $echo.InputSchemaJson,
                $echo.OutputSchemaJson,
                $echo.TaskSupport,
                $echo.ContractFingerprint,
                'changed-metadata',
                $echo.Parameters,
                $echo.AllowsAdditionalArguments)
            $metadataSnapshot = [PSMCPClient.McpSessionSnapshot]::new(
                $session.Id,
                $session.Name,
                $session.Transport,
                $session.RequestTimeout,
                $session.State,
                $session.ServerInfo,
                $session.FingerprintAlgorithm,
                'changed-catalog',
                [PSMCPClient.McpToolDescriptor[]] @($changedMetadata))

            & $baseModule {
                param($Snapshot)
                New-McpGeneratedModule `
                    -Name 'pester-metadata-drift-tools' `
                    -Session $Snapshot `
                    -Prefix 'Metadata' `
                    -RequestTimeoutSeconds 10 |
                    Out-Null
            } $metadataSnapshot

            $warnings = @()
            Invoke-MetadataEcho `
                -Message 'allowed' `
                -WarningVariable warnings |
                Should -Be 'allowed'
            $warnings -join ' ' |
                Should -BeLike '*documentation changed*'
        }
        finally {
            Remove-Module `
                pester-contract-drift-tools `
                -Force `
                -ErrorAction SilentlyContinue
            Remove-Module `
                pester-metadata-drift-tools `
                -Force `
                -ErrorAction SilentlyContinue
            Disconnect-McpServer `
                -Name 'pester-drift' `
                -Confirm:$false `
                -ErrorAction SilentlyContinue
        }
    }

    It 'supports direct invocation and non-owning dynamic projection' {
        $session = Connect-McpServer `
            -Name 'pester-stdio' `
            -Command 'dotnet' `
            -ArgumentList @($testServerPath, 'stdio')

        $session.State | Should -Be 'Ready'
        $session.FingerprintAlgorithm |
            Should -Be ([PSMCPClient.McpFingerprintAlgorithms]::Current)
        $session.CatalogFingerprint | Should -Not -BeNullOrEmpty
        $session.Tools.Name | Should -Contain 'echo'

        Invoke-McpTool `
            -Server 'pester-stdio' `
            -ToolName 'echo' `
            -Arguments @{ message = 'direct invocation' } |
            Should -Be 'direct invocation'

        $rawDirect = Invoke-McpTool `
            -Server 'pester-stdio' `
            -ToolName 'add_numbers' `
            -Arguments @{ left = 2; right = 3 } `
            -Raw
        $rawDirect.IsError | Should -BeFalse
        $rawDirect.Content.Text | Should -Contain '5'

        $projection = Import-McpServerModule `
            -Server 'pester-stdio' `
            -Name 'pester-stdio-tools' `
            -PassThru

        $projection.Server | Should -Be 'pester-stdio'
        $projection.State | Should -Be 'Ready'
        (Get-Command Invoke-Echo).Parameters['Message'].ParameterType |
            Should -Be ([string])
        (Get-Help Invoke-Echo).Synopsis |
            Should -Be 'Returns the supplied message.'
        ((Get-Help Invoke-Echo -Parameter Message).Description.Text -join ' ') |
            Should -Be 'The message to return.'
        (Get-Help Invoke-UnsafeHelp).Synopsis |
            Should -BeLike '*# > terminator*'

        Invoke-Echo -Message 'generated invocation' |
            Should -Be 'generated invocation'
        Invoke-DelayedEcho `
            -Message 'progress completed' `
            -DelayMilliseconds 25 |
            Should -Be 'progress completed'
        Invoke-TaskEcho -Message 'task result' -DelayMilliseconds 10 |
            Should -Be 'task result'
        Invoke-DescribeOptions -Options ([pscustomobject] @{
            name = 'sample'
            count = 3
        }) | Should -Be 'sample:3'

        $toolErrors = @()
        $errorResult = Invoke-FailTool `
            -Raw `
            -ErrorAction Continue `
            -ErrorVariable toolErrors
        $toolErrors.Count | Should -Be 1
        $toolErrors[0].FullyQualifiedErrorId |
            Should -BeLike 'McpToolExecutionError*'
        $errorResult.IsError | Should -BeTrue

        {
            Disconnect-McpServer `
                -Name 'pester-stdio' `
                -Confirm:$false
        } | Should -Throw -ErrorId 'McpServerHasAttachedModules*'

        Invoke-NotifyToolsChanged -Message 'notified' |
            Should -Be 'notified'
        $deadline = [datetime]::UtcNow.AddSeconds(5)
        while ((Get-McpServer -Name 'pester-stdio').State -ne 'Stale' -and
            [datetime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 20
        }
        (Get-McpServer -Name 'pester-stdio').State |
            Should -Be 'Stale'
        (Get-McpServerModule -Name 'pester-stdio-tools').State |
            Should -Be 'Stale'

        $staleWarnings = @()
        Invoke-Echo `
            -Message 'while stale' `
            -WarningVariable staleWarnings |
            Should -Be 'while stale'
        $staleWarnings -join ' ' |
            Should -BeLike '*Update-McpServer*Update-McpServerModule*'

        $updatedSession = Update-McpServer `
            -Name 'pester-stdio' `
            -Confirm:$false
        $updatedSession.Id | Should -Be $session.Id

        $updatedProjection = Update-McpServerModule `
            -Name 'pester-stdio-tools' `
            -Confirm:$false
        $updatedProjection.State | Should -Be 'Ready'
        Invoke-Echo -Message 'after update' | Should -Be 'after update'

        $restartedSession = Restart-McpServer `
            -Name 'pester-stdio' `
            -Confirm:$false
        $restartedSession.Id | Should -Not -Be $session.Id
        Invoke-Echo -Message 'after restart' | Should -Be 'after restart'

        Import-McpServerModule `
            -Server 'pester-stdio' `
            -Name 'pester-stdio-alt-tools' `
            -Prefix 'Alt'
        Invoke-AltEcho -Message 'second projection' |
            Should -Be 'second projection'

        Remove-Module -Name 'pester-stdio-tools' -Force
        Get-McpServerModule -Name 'pester-stdio-tools' |
            Should -BeNullOrEmpty
        Get-Command Invoke-Echo -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        Invoke-AltEcho -Message 'first projection removed' |
            Should -Be 'first projection removed'

        Remove-Module -Name 'pester-stdio-alt-tools' -Force
        Get-Command Invoke-AltEcho -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty

        Invoke-McpTool `
            -Server 'pester-stdio' `
            -ToolName 'echo' `
            -Arguments @{ message = 'session remains connected' } |
            Should -Be 'session remains connected'

        Disconnect-McpServer -Name 'pester-stdio' -Confirm:$false
        Get-McpServer -Name 'pester-stdio' | Should -BeNullOrEmpty
    }

    It 'exports a stable credential-free catalog' {
        Connect-McpServer `
            -Name 'pester-catalog' `
            -Command 'dotnet' `
            -ArgumentList @($testServerPath, 'stdio') |
            Out-Null
        $firstPath = Join-Path $TestDrive 'catalog-one.json'
        $secondPath = Join-Path $TestDrive 'catalog-two.json'

        try {
            Export-McpToolCatalog `
                -Name 'pester-catalog' `
                -Path $firstPath |
                Out-Null
            Export-McpToolCatalog `
                -Name 'pester-catalog' `
                -Path $secondPath |
                Out-Null

            (Get-Content $firstPath -Raw) |
                Should -BeExactly (Get-Content $secondPath -Raw)
            $catalog = Get-Content $firstPath -Raw | ConvertFrom-Json
            $catalog.formatVersion | Should -Be '1'
            $catalog.fingerprintAlgorithm |
                Should -Be ([PSMCPClient.McpFingerprintAlgorithms]::Current)
            $catalog.catalogFingerprint | Should -Not -BeNullOrEmpty
            $catalog.tools.name | Should -Contain 'echo'
            $catalog.PSObject.Properties.Name |
                Should -Not -Contain 'accessToken'
            $catalog.PSObject.Properties.Name |
                Should -Not -Contain 'headers'
        }
        finally {
            Disconnect-McpServer `
                -Name 'pester-catalog' `
                -Confirm:$false `
                -ErrorAction SilentlyContinue
        }
    }

    It 'reports request timeouts distinctly from cancellation' {
        try {
            Connect-McpServer `
                -Name 'pester-timeout' `
                -Command 'dotnet' `
                -ArgumentList @($testServerPath, 'stdio') `
                -RequestTimeoutSeconds 1 |
                Out-Null

            {
                Invoke-McpTool `
                    -Server 'pester-timeout' `
                    -ToolName 'delayed_echo' `
                    -Arguments @{
                        message = 'too slow directly'
                        delayMilliseconds = 5000
                    }
            } | Should -Throw -ErrorId 'McpToolCallTimedOut*'

            Import-McpServerModule `
                -Server 'pester-timeout' `
                -Name 'pester-timeout-tools' `
                -Prefix 'Timeout'

            {
                Invoke-TimeoutDelayedEcho `
                    -Message 'too slow' `
                    -DelayMilliseconds 5000
            } | Should -Throw -ErrorId 'McpToolCallTimedOut*'
        }
        finally {
            Remove-Module `
                -Name 'pester-timeout-tools' `
                -Force `
                -ErrorAction SilentlyContinue
            Disconnect-McpServer `
                -Name 'pester-timeout' `
                -Confirm:$false `
                -ErrorAction SilentlyContinue
        }
    }

    It 'invokes tools over authenticated Streamable HTTP' {
        $port = Get-TestTcpPort
        $baseUri = "http://127.0.0.1:$port"
        $stdoutPath = Join-Path $TestDrive 'http-server.stdout.log'
        $stderrPath = Join-Path $TestDrive 'http-server.stderr.log'
        $serverProcess = Start-Process `
            -FilePath 'dotnet' `
            -ArgumentList @(
                $testServerPath
                'http'
                '--urls'
                $baseUri
                '--require-bearer'
                'test-token'
                '--require-header'
                'X-PSMCPClient-Test=accepted'
            ) `
            -RedirectStandardOutput $stdoutPath `
            -RedirectStandardError $stderrPath `
            -PassThru

        try {
            Wait-TestTcpPort -Port $port -Process $serverProcess
            $accessToken = ConvertTo-SecureString `
                -String 'test-token' `
                -AsPlainText `
                -Force

            $session = Connect-McpServer `
                -Name 'pester-http' `
                -Uri "$baseUri/mcp" `
                -Headers @{ 'X-PSMCPClient-Test' = 'accepted' } `
                -AccessToken $accessToken
            $session.Transport | Should -Be 'StreamableHttp'

            Import-McpServerModule `
                -Server 'pester-http' `
                -Name 'pester-http-tools' `
                -Prefix 'Http'

            Invoke-HttpEcho -Message 'hello over HTTP' |
                Should -Be 'hello over HTTP'
            Invoke-McpTool `
                -Server 'pester-http' `
                -ToolName 'echo' `
                -Arguments @{ message = 'direct HTTP' } |
                Should -Be 'direct HTTP'
        }
        finally {
            Remove-Module `
                -Name 'pester-http-tools' `
                -Force `
                -ErrorAction SilentlyContinue
            Disconnect-McpServer `
                -Name 'pester-http' `
                -Confirm:$false `
                -ErrorAction SilentlyContinue
            if (-not $serverProcess.HasExited) {
                Stop-Process -Id $serverProcess.Id -Force
                $serverProcess.WaitForExit()
            }
            $serverProcess.Dispose()
        }
    }

    It 'cleans stdio processes when a PowerShell process exits' {
        $pidPath = Join-Path $TestDrive 'stdio-server.pid'
        $childScript = @"
`$ErrorActionPreference = 'Stop'
Import-Module '$($modulePath.Replace("'", "''"))' -Force
Connect-McpServer -Name 'child-cleanup' -Command 'dotnet' -ArgumentList @('$($testServerPath.Replace("'", "''"))', 'stdio') -Environment @{ PSMCPCLIENT_TEST_PID_PATH = '$($pidPath.Replace("'", "''"))' } | Out-Null
Import-McpServerModule -Server 'child-cleanup' -Name 'child-cleanup-tools'
if ((Invoke-Echo -Message 'child') -ne 'child') { exit 10 }
Remove-Module -Name 'child-cleanup-tools' -Force
if (`$null -ne (Get-Command Invoke-Echo -ErrorAction SilentlyContinue)) { exit 11 }
if (`$null -eq (Get-McpServer -Name 'child-cleanup')) { exit 12 }
Disconnect-McpServer -Name 'child-cleanup' -Confirm:`$false
"@
        $encodedCommand = [Convert]::ToBase64String(
            [Text.Encoding]::Unicode.GetBytes($childScript))
        $pwshPath = (Get-Process -Id $PID).Path
        $childProcess = Start-Process `
            -FilePath $pwshPath `
            -ArgumentList @(
                '-NoLogo'
                '-NoProfile'
                '-NonInteractive'
                '-EncodedCommand'
                $encodedCommand
            ) `
            -Wait `
            -PassThru

        $childProcess.ExitCode | Should -Be 0
        Test-Path -LiteralPath $pidPath | Should -BeTrue
        $stdioServerId = [int] (Get-Content -LiteralPath $pidPath -Raw)
        $deadline = [datetime]::UtcNow.AddSeconds(10)
        do {
            $stdioServer = Get-Process `
                -Id $stdioServerId `
                -ErrorAction SilentlyContinue
            if ($null -eq $stdioServer) {
                break
            }
            Start-Sleep -Milliseconds 50
        } while ([datetime]::UtcNow -lt $deadline)

        $stdioServer | Should -BeNullOrEmpty
        $childProcess.Dispose()
    }

    It 'cleans stdio processes when an in-process runspace is disposed' {
        $pidPath = Join-Path $TestDrive 'runspace-server.pid'
        $nestedScript = @"
`$ErrorActionPreference = 'Stop'
Import-Module '$($modulePath.Replace("'", "''"))' -Force
Connect-McpServer -Name 'runspace-cleanup' -Command 'dotnet' -ArgumentList @('$($testServerPath.Replace("'", "''"))', 'stdio') -Environment @{ PSMCPCLIENT_TEST_PID_PATH = '$($pidPath.Replace("'", "''"))' } | Out-Null
Import-McpServerModule -Server 'runspace-cleanup' -Name 'runspace-cleanup-tools' -Prefix 'Runspace'
Invoke-RunspaceDelayedEcho -Message 'cancelled' -DelayMilliseconds 30000
"@
        $nestedPowerShell = [powershell]::Create()
        $null = $nestedPowerShell.AddScript($nestedScript)
        $asyncResult = $nestedPowerShell.BeginInvoke()
        $serverProcess = $null

        try {
            $deadline = [datetime]::UtcNow.AddSeconds(15)
            while (-not (Test-Path -LiteralPath $pidPath) -and
                [datetime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 50
            }
            Test-Path -LiteralPath $pidPath | Should -BeTrue

            $stdioServerId = [int] (Get-Content -LiteralPath $pidPath -Raw)
            $serverProcess = Get-Process -Id $stdioServerId -ErrorAction Stop

            $nestedPowerShell.Stop()
            try {
                $null = $nestedPowerShell.EndInvoke($asyncResult)
            }
            catch [System.Management.Automation.MethodInvocationException] {
                $_.Exception.InnerException |
                    Should -BeOfType `
                        ([System.Management.Automation.PipelineStoppedException])
            }
            finally {
                $nestedPowerShell.Dispose()
            }

            $deadline = [datetime]::UtcNow.AddSeconds(10)
            do {
                $serverProcess.Refresh()
                if ($serverProcess.HasExited) {
                    break
                }
                Start-Sleep -Milliseconds 50
            } while ([datetime]::UtcNow -lt $deadline)

            $serverProcess.HasExited | Should -BeTrue
        }
        finally {
            if ($null -ne $serverProcess -and -not $serverProcess.HasExited) {
                Stop-Process -Id $serverProcess.Id -Force
                $serverProcess.WaitForExit()
            }
            if ($null -ne $serverProcess) {
                $serverProcess.Dispose()
            }
            $nestedPowerShell.Dispose()
        }
    }
}
