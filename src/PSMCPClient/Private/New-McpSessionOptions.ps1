function New-McpSessionOptions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [PSMCPClient.McpTransportKind] $Transport,

        [string] $Command,

        [string[]] $ArgumentList = @(),

        [string] $WorkingDirectory,

        [System.Collections.IDictionary] $Environment = @{},

        [bool] $InheritEnvironment,

        [uri] $Uri,

        [System.Collections.IDictionary] $Headers = @{},

        [securestring] $AccessToken,

        [Parameter(Mandatory)]
        [int] $ConnectionTimeoutSeconds,

        [Parameter(Mandatory)]
        [int] $RequestTimeoutSeconds,

        [Parameter(Mandatory)]
        [int] $ShutdownTimeoutSeconds
    )

    $options = [PSMCPClient.McpSessionOptions]::new()
    $options.Name = $Name
    $options.Transport = $Transport
    $options.ConnectionTimeout =
        [timespan]::FromSeconds($ConnectionTimeoutSeconds)
    $options.RequestTimeout =
        [timespan]::FromSeconds($RequestTimeoutSeconds)
    $options.ShutdownTimeout =
        [timespan]::FromSeconds($ShutdownTimeoutSeconds)

    if ($Transport -eq [PSMCPClient.McpTransportKind]::Stdio) {
        $environmentValues =
            [System.Collections.Generic.Dictionary[string, string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase)

        foreach ($entry in $Environment.GetEnumerator()) {
            $environmentValues[[string] $entry.Key] =
                if ($null -eq $entry.Value) {
                    $null
                }
                else {
                    [string] $entry.Value
                }
        }

        $options.Command = $Command
        $options.Arguments = [string[]] $ArgumentList
        $options.WorkingDirectory = $WorkingDirectory
        $options.Environment = $environmentValues
        $options.InheritEnvironment = $InheritEnvironment
    }
    else {
        $headerValues =
            [System.Collections.Generic.Dictionary[string, string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase)

        foreach ($entry in $Headers.GetEnumerator()) {
            $headerValues[[string] $entry.Key] = [string] $entry.Value
        }

        $options.Endpoint = $Uri
        $options.Headers = $headerValues

        if ($null -ne $AccessToken) {
            # The MCP SDK transport ultimately requires a plaintext HTTP header.
            # Keep the token out of snapshots/catalogs and only place it in the
            # private options object retained for connection and restart.
            $credential = [System.Net.NetworkCredential]::new('', $AccessToken)
            $options.AccessToken = $credential.Password
        }
    }

    $options
}
