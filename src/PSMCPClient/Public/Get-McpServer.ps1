<#
.SYNOPSIS
Gets connected MCP server sessions.

.DESCRIPTION
Returns redacted session state, server identity, and discovered tool
descriptors. Configured credentials are not returned.

.PARAMETER Name
Gets only the named MCP server. Omitting it returns all sessions.
#>
function Get-McpServer {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [string] $Name
    )

    $script:SessionRegistry.Get($Name)
}
