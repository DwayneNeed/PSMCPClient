<#
.SYNOPSIS
Regenerates a dynamic MCP module from its server's current tool catalog.

.DESCRIPTION
Builds a complete replacement module from the current cached catalog and then
atomically replaces the generated commands. Run Update-McpServer first when
the server has reported tools/list_changed.

.PARAMETER Name
Names the generated MCP module to update.
#>
function Update-McpServerModule {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string] $Name
    )

    process {
        $projection = $null
        if (-not $script:GeneratedModules.TryGetValue(
            $Name,
            [ref]$projection)) {
            throw [System.Management.Automation.ItemNotFoundException]::new(
                "No generated MCP module named '$Name' is loaded.")
        }

        $session = $script:SessionRegistry.Get($projection.ServerName) |
            Select-Object -First 1
        if ($null -eq $session) {
            throw [System.InvalidOperationException]::new(
                "MCP server '$($projection.ServerName)' is not connected.")
        }
        if ($session.State -eq [PSMCPClient.McpSessionState]::Stale) {
            throw [System.InvalidOperationException]::new(
                "MCP server '$($projection.ServerName)' reported a changed " +
                "tool list. Run Update-McpServer first.")
        }

        if ($PSCmdlet.ShouldProcess($Name, 'Regenerate MCP server module')) {
            $null = Replace-McpGeneratedModule `
                -Projection $projection `
                -Session $session
            Get-McpServerModule -Name $Name
        }
    }
}
