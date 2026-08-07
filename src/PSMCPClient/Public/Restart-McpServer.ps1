<#
.SYNOPSIS
Restarts a connected MCP server session.

.DESCRIPTION
Creates a replacement connection using the protected original options,
rediscovers tools, atomically swaps sessions, and disposes the old connection.

.PARAMETER Name
Names the MCP server session to restart.
#>
function Restart-McpServer {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string] $Name
    )

    process {
        if ($PSCmdlet.ShouldProcess($Name, 'Restart MCP server session')) {
            try {
                $script:SessionRegistry.Restart($Name)
            }
            catch {
                throw
            }
        }
    }
}
