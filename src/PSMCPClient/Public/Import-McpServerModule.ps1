<#
.SYNOPSIS
Projects a connected MCP server's tools as PowerShell functions.

.DESCRIPTION
Reads the compiled tool catalog from an existing MCP session and globally
imports an in-memory module containing typed advanced functions. The generated
module does not own or disconnect the underlying session.

.PARAMETER Server
Names the connected MCP server session to project.

.PARAMETER Name
Names the generated in-memory module. Defaults to the server name.

.PARAMETER Prefix
Adds a prefix to generated command nouns to avoid command collisions.

.PARAMETER RequestTimeoutSeconds
Limits each generated tool invocation.

.PARAMETER PassThru
Returns metadata describing the generated projection.

.EXAMPLE
Connect-McpServer -Name Local -Command node -ArgumentList './server.js'
Import-McpServerModule -Server Local
#>
function Import-McpServerModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $Server,

        [Parameter(Position = 1)]
        [ValidateNotNullOrEmpty()]
        [string] $Name,

        [Parameter()]
        [string] $Prefix,

        [Parameter()]
        [ValidateRange(1, 86400)]
        [int] $RequestTimeoutSeconds,

        [Parameter()]
        [switch] $PassThru
    )

    if ([string]::IsNullOrWhiteSpace($Name)) {
        $Name = $Server
    }

    if ($script:GeneratedModules.ContainsKey($Name)) {
        throw [System.InvalidOperationException]::new(
            "A generated MCP module named '$Name' is already loaded.")
    }
    if ($null -ne (Get-Module -Name $Name)) {
        throw [System.InvalidOperationException]::new(
            "A PowerShell module named '$Name' is already loaded.")
    }

    $session = $script:SessionRegistry.Get($Server) |
        Select-Object -First 1
    if ($null -eq $session) {
        throw [System.Management.Automation.ItemNotFoundException]::new(
            "No MCP server named '$Server' is connected.")
    }
    if ($session.State -eq [PSMCPClient.McpSessionState]::Stale) {
        throw [System.InvalidOperationException]::new(
            "MCP server '$Server' reported a changed tool list. Run " +
            "Update-McpServer -Name '$Server' before generating a module.")
    }
    $effectiveTimeout =
        if ($PSBoundParameters.ContainsKey('RequestTimeoutSeconds')) {
            $RequestTimeoutSeconds
        }
        else {
            # Projections inherit the session policy unless the caller chooses a
            # module-specific limit.
            [int] [math]::Ceiling($session.RequestTimeout.TotalSeconds)
        }

    $null = New-McpGeneratedModule `
        -Name $Name `
        -Session $session `
        -Prefix $Prefix `
        -RequestTimeoutSeconds $effectiveTimeout

    if ($PassThru) {
        Get-McpServerModule -Name $Name
    }
}
