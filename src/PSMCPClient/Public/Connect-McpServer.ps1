<#
.SYNOPSIS
Connects to an MCP server and registers a named session.

.DESCRIPTION
Connects over stdio or Streamable HTTP, initializes MCP, discovers tools, and
stores the session in the current PowerShell runspace. This command does not
generate PowerShell functions; use Import-McpServerModule for that projection.

.PARAMETER Name
Names the MCP session.

.PARAMETER Command
Specifies the executable for a stdio MCP server.

.PARAMETER ArgumentList
Supplies arguments to the stdio server executable.

.PARAMETER WorkingDirectory
Sets the working directory of the stdio server process.

.PARAMETER Environment
Adds environment variables to the stdio server process.

.PARAMETER InheritEnvironment
Allows the stdio server to inherit the caller's full environment.

.PARAMETER Uri
Specifies the Streamable HTTP MCP endpoint.

.PARAMETER Headers
Adds HTTP request headers.

.PARAMETER AccessToken
Supplies a bearer token as a SecureString.
#>
function Connect-McpServer {
    [CmdletBinding(DefaultParameterSetName = 'Stdio')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $Name,

        [Parameter(Mandatory, ParameterSetName = 'Stdio')]
        [ValidateNotNullOrEmpty()]
        [string] $Command,

        [Parameter(ParameterSetName = 'Stdio')]
        [string[]] $ArgumentList = @(),

        [Parameter(ParameterSetName = 'Stdio')]
        [string] $WorkingDirectory,

        [Parameter(ParameterSetName = 'Stdio')]
        [hashtable] $Environment = @{},

        [Parameter(ParameterSetName = 'Stdio')]
        [switch] $InheritEnvironment,

        [Parameter(Mandatory, ParameterSetName = 'Http')]
        [uri] $Uri,

        [Parameter(ParameterSetName = 'Http')]
        [hashtable] $Headers = @{},

        [Parameter(ParameterSetName = 'Http')]
        [securestring] $AccessToken,

        [Parameter()]
        [ValidateRange(1, 3600)]
        [int] $ConnectionTimeoutSeconds = 30,

        [Parameter()]
        [ValidateRange(1, 86400)]
        [int] $RequestTimeoutSeconds = 120,

        [Parameter()]
        [ValidateRange(1, 300)]
        [int] $ShutdownTimeoutSeconds = 5
    )

    $transport =
        if ($PSCmdlet.ParameterSetName -eq 'Stdio') {
            [PSMCPClient.McpTransportKind]::Stdio
        }
        else {
            [PSMCPClient.McpTransportKind]::StreamableHttp
        }

    $options = New-McpSessionOptions `
        -Name $Name `
        -Transport $transport `
        -Command $Command `
        -ArgumentList $ArgumentList `
        -WorkingDirectory $WorkingDirectory `
        -Environment $Environment `
        -InheritEnvironment $InheritEnvironment.IsPresent `
        -Uri $Uri `
        -Headers $Headers `
        -AccessToken $AccessToken `
        -ConnectionTimeoutSeconds $ConnectionTimeoutSeconds `
        -RequestTimeoutSeconds $RequestTimeoutSeconds `
        -ShutdownTimeoutSeconds $ShutdownTimeoutSeconds

    try {
        $script:SessionRegistry.Create($options)
    }
    catch {
        throw
    }
}
