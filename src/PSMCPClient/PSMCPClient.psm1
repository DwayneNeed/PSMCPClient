$coreAssemblyPath = Join-Path -Path $PSScriptRoot -ChildPath 'Dependencies/PSMCPClient.Core.dll'
$script:CoreHost = [PSMCPClient.Loader.CoreHost]::Load($coreAssemblyPath)
$script:SessionRegistry = [PSMCPClient.Loader.McpSessionRegistry]::new(
    $script:CoreHost.Factory)
$script:OwningRunspace = [runspace]::DefaultRunspace
# Some hosts destroy runspaces without invoking module OnRemove. Register a
# second, idempotent cleanup path so owned stdio processes are still stopped.
$script:RunspaceCleanup =
    [PSMCPClient.Loader.RunspaceCleanupRegistration]::new(
        $script:OwningRunspace,
        $script:SessionRegistry,
        $script:CoreHost)
$script:InvokerCommand = Get-Command `
    -Name 'Invoke-McpToolInternal' `
    -CommandType Cmdlet `
    -ErrorAction Stop
$script:GeneratedModules =
    [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)

$ExecutionContext.SessionState.Module.OnRemove = {
    try {
        if ($null -ne $script:RunspaceCleanup) {
            $script:RunspaceCleanup.Dispose()
            $script:RunspaceCleanup = $null
        }

        $script:GeneratedModules.Clear()

        # Sessions hold objects from the isolated core, so dispose them before
        # asking the collectible AssemblyLoadContext to unload.
        if ($null -ne $script:SessionRegistry) {
            $script:SessionRegistry.Dispose()
            $script:SessionRegistry = $null
        }
    }
    finally {
        if ($null -ne $script:CoreHost) {
            $script:CoreHost.Dispose()
            $script:CoreHost = $null
        }
    }
}

$privatePath = Join-Path -Path $PSScriptRoot -ChildPath 'Private'
$publicPath = Join-Path -Path $PSScriptRoot -ChildPath 'Public'

Get-ChildItem -LiteralPath $privatePath -Filter '*.ps1' |
    Sort-Object -Property Name |
    ForEach-Object {
        . $_.FullName
    }

Get-ChildItem -LiteralPath $publicPath -Filter '*.ps1' |
    Sort-Object -Property Name |
    ForEach-Object {
        . $_.FullName
    }

Export-ModuleMember -Function @(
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
