<#
.SYNOPSIS
Disconnects and removes an MCP server session.

.DESCRIPTION
Disposes the MCP session and any owned stdio process. By default, the command
refuses to disconnect while generated modules still project the session.

.PARAMETER Name
Names the MCP server session to disconnect.

#>
function Disconnect-McpServer {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string] $Name
    )

    process {
        $projections = @(
            $script:GeneratedModules.Values |
                Where-Object ServerName -IEQ $Name
        )

        if ($projections.Count -gt 0) {
            # Generated functions retain the registry but do not own sessions.
            # Refuse to leave loaded commands pointing at a disposed transport.
            $moduleNames = $projections.Name -join ', '
            $exception = [System.InvalidOperationException]::new(
                "MCP server '$Name' is projected by: $moduleNames. " +
                'Remove them with Remove-Module before disconnecting.')
            $PSCmdlet.ThrowTerminatingError(
                [System.Management.Automation.ErrorRecord]::new(
                    $exception,
                    'McpServerHasAttachedModules',
                    [System.Management.Automation.ErrorCategory]::ResourceBusy,
                    $Name))
        }

        if ($PSCmdlet.ShouldProcess($Name, 'Disconnect MCP server')) {
            if (-not $script:SessionRegistry.Remove($Name)) {
                $exception =
                    [System.Management.Automation.ItemNotFoundException]::new(
                        "No MCP server named '$Name' is connected.")
                $PSCmdlet.WriteError(
                    [System.Management.Automation.ErrorRecord]::new(
                        $exception,
                        'McpServerNotFound',
                        [System.Management.Automation.ErrorCategory]::ObjectNotFound,
                        $Name))
            }
        }
    }
}
