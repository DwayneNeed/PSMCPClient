<#
.SYNOPSIS
Invokes an MCP tool by its original server-defined name.

.DESCRIPTION
Normalizes and validates PowerShell arguments, invokes the named tool on an
existing MCP session, and projects the result into PowerShell output.

.PARAMETER Server
Names the connected MCP server session.

.PARAMETER ToolName
Specifies the original case-sensitive MCP tool name.

.PARAMETER Arguments
Supplies tool arguments keyed by their original JSON property names.

.PARAMETER TimeoutSeconds
Limits this invocation.

.PARAMETER Raw
Returns the complete neutral MCP invocation result.
#>
function Invoke-McpTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $Server,

        [Parameter(Mandatory, Position = 1)]
        [ValidateNotNullOrEmpty()]
        [string] $ToolName,

        [Parameter()]
        [System.Collections.IDictionary] $Arguments = @{},

        [Parameter()]
        [ValidateRange(1, 86400)]
        [int] $TimeoutSeconds,

        [Parameter()]
        [switch] $Raw
    )

    $session = $script:SessionRegistry.Get($Server) |
        Select-Object -First 1
    if ($null -eq $session) {
        throw [System.Management.Automation.ItemNotFoundException]::new(
            "No MCP server named '$Server' is connected.")
    }
    $effectiveTimeout =
        if ($PSBoundParameters.ContainsKey('TimeoutSeconds')) {
            $TimeoutSeconds
        }
        else {
            # Keep direct invocation consistent with projections created from
            # the same session.
            [int] [math]::Ceiling($session.RequestTimeout.TotalSeconds)
        }

    $invokeParameters = @{
        Registry = $script:SessionRegistry
        SessionName = $Server
        ToolName = $ToolName
        Arguments = $Arguments
        TimeoutSeconds = $effectiveTimeout
        Raw = $Raw.IsPresent
    }

    & $script:InvokerCommand @invokeParameters
}
