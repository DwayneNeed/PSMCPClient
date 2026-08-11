<#
.SYNOPSIS
Exports a connected MCP server's tool catalog.

.DESCRIPTION
Writes deterministic, credential-free JSON containing server identity, tool
schemas, parameter mappings, task metadata, and contract fingerprints.

.PARAMETER Name
Names the connected MCP server.

.PARAMETER Path
Specifies the catalog JSON file to write.

.PARAMETER Force
Overwrites an existing file.
#>
function Export-McpToolCatalog {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $Name,

        [Parameter(Mandatory, Position = 1)]
        [ValidateNotNullOrEmpty()]
        [string] $Path,

        [Parameter()]
        [switch] $Force
    )

    $session = $script:SessionRegistry.Get($Name) |
        Select-Object -First 1
    if ($null -eq $session) {
        throw [System.Management.Automation.ItemNotFoundException]::new(
            "No MCP server named '$Name' is connected.")
    }

    $resolvedPath =
        $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            $Path)
    if ((Test-Path -LiteralPath $resolvedPath) -and -not $Force) {
        throw [System.IO.IOException]::new(
            "Catalog file '$resolvedPath' already exists. Use -Force to replace it.")
    }

    $parentPath = Split-Path -Parent $resolvedPath
    if (-not [string]::IsNullOrWhiteSpace($parentPath) -and
        -not (Test-Path -LiteralPath $parentPath -PathType Container)) {
        throw [System.IO.DirectoryNotFoundException]::new(
            "Catalog directory '$parentPath' does not exist.")
    }

    # Ordered dictionaries make the JSON byte-stable for review, source
    # control, and adapter-generation inputs.
    $serverInfo =
        if ($null -eq $session.ServerInfo) {
            $null
        }
        else {
            [ordered] @{
                name = $session.ServerInfo.Name
                title = $session.ServerInfo.Title
                version = $session.ServerInfo.Version
                description = $session.ServerInfo.Description
                protocolVersion = $session.ServerInfo.ProtocolVersion
            }
        }

    $tools = @(
        foreach ($tool in $session.Tools) {
            $parameters = @(
                foreach ($parameter in $tool.Parameters) {
                    [ordered] @{
                        originalName = $parameter.OriginalName
                        powerShellName = $parameter.PowerShellName
                        kind = [string] $parameter.Kind
                        isRequired = $parameter.IsRequired
                        allowsNull = $parameter.AllowsNull
                        description = $parameter.Description
                        allowedValues = @($parameter.AllowedValues)
                        minimum = $parameter.Minimum
                        maximum = $parameter.Maximum
                        minimumLength = $parameter.MinimumLength
                        maximumLength = $parameter.MaximumLength
                    }
                }
            )

            [ordered] @{
                name = $tool.Name
                generatedCommandName = $tool.GeneratedCommandName
                title = $tool.Title
                description = $tool.Description
                inputSchemaJson = $tool.InputSchemaJson
                outputSchemaJson = $tool.OutputSchemaJson
                taskSupport = [string] $tool.TaskSupport
                contractFingerprint = $tool.ContractFingerprint
                metadataFingerprint = $tool.MetadataFingerprint
                parameters = $parameters
                allowsAdditionalArguments = $tool.AllowsAdditionalArguments
            }
        }
    )

    $catalog = [ordered] @{
        formatVersion = '1'
        fingerprintAlgorithm = $session.FingerprintAlgorithm
        catalogFingerprint = $session.CatalogFingerprint
        server = $serverInfo
        tools = $tools
    }
    $json = $catalog | ConvertTo-Json -Depth 100

    if ($PSCmdlet.ShouldProcess($resolvedPath, 'Export MCP tool catalog')) {
        # Avoid a platform-dependent BOM or line ending in deterministic output.
        [System.IO.File]::WriteAllText(
            $resolvedPath,
            $json + "`n",
            [System.Text.UTF8Encoding]::new($false))
        Get-Item -LiteralPath $resolvedPath
    }
}
