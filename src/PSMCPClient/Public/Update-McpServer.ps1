<#
.SYNOPSIS
Refreshes a connected MCP server's tool catalog.

.DESCRIPTION
Runs tools/list on the existing connection and atomically replaces the
session's compiled tool catalog.

.PARAMETER Name
Names the MCP server session to update.
#>
function Update-McpServer {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string] $Name
    )

    process {
        if ($PSCmdlet.ShouldProcess($Name, 'Refresh MCP server tool catalog')) {
            try {
                $script:SessionRegistry.Refresh($Name)
            }
            catch {
                throw
            }
        }
    }
}
