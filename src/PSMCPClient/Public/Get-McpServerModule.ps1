<#
.SYNOPSIS
Gets generated MCP module projections.

.DESCRIPTION
Returns generated-module identity, source server, command mappings, and the
catalog fingerprints captured when each module was generated.

.PARAMETER Name
Gets only the named generated module. Omitting it returns all projections.
#>
function Get-McpServerModule {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [string] $Name
    )

    $projection = $null
    $projections =
        if ([string]::IsNullOrWhiteSpace($Name)) {
            @($script:GeneratedModules.Values)
        }
        elseif ($script:GeneratedModules.TryGetValue(
            $Name,
            [ref]$projection)) {
            @($projection)
        }
        else {
            @()
        }

    foreach ($item in $projections | Sort-Object Name) {
        $session = $script:SessionRegistry.Get($item.ServerName) |
            Select-Object -First 1
        $state =
            if ($null -eq $session) {
                'Disconnected'
            }
            elseif ($session.State -eq [PSMCPClient.McpSessionState]::Stale -or
                $session.FingerprintAlgorithm -ne $item.FingerprintAlgorithm -or
                $session.CatalogFingerprint -ne $item.CatalogFingerprint) {
                'Stale'
            }
            else {
                'Ready'
            }

        [pscustomobject] @{
            PSTypeName = 'PSMCPClient.McpServerModuleProjection'
            Name = $item.Name
            Server = $item.ServerName
            Prefix = $item.Prefix
            State = $state
            RequestTimeoutSeconds = $item.RequestTimeoutSeconds
            FingerprintAlgorithm = $item.FingerprintAlgorithm
            CatalogFingerprint = $item.CatalogFingerprint
            Commands = @($item.Module.ExportedFunctions.Keys)
            Tools = @($item.Tools)
            Module = $item.Module
        }
    }
}
