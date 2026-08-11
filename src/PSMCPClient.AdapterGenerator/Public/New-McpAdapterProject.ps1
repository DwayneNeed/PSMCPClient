<#
.SYNOPSIS
Creates a reviewable MCP adapter project skeleton.

.DESCRIPTION
Creates an adapter.json template and fixture directory. Placeholder fingerprints
and mappings must be replaced with values from an exported MCP catalog before
the adapter is used.

.PARAMETER Path
Specifies the project directory.

.PARAMETER Name
Names the generated adapter module.

.PARAMETER DefaultServerName
Sets the default connected MCP session name used by generated commands.

.PARAMETER Force
Replaces an existing adapter.json file but does not remove other project files.
#>
function New-McpAdapterProject {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $Path,

        [Parameter(Mandatory, Position = 1)]
        [ValidatePattern('^[A-Za-z][A-Za-z0-9.]*$')]
        [string] $Name,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $DefaultServerName,

        [Parameter()]
        [guid] $Guid = [guid]::NewGuid(),

        [Parameter()]
        [switch] $Force
    )

    $resolvedPath =
        $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            $Path)
    $specificationPath = Join-Path $resolvedPath 'adapter.json'
    if ((Test-Path -LiteralPath $specificationPath) -and -not $Force) {
        throw [System.IO.IOException]::new(
            "Adapter specification '$specificationPath' already exists. " +
            'Use -Force to replace it.')
    }
    if (-not $PSCmdlet.ShouldProcess($resolvedPath, 'Create MCP adapter project')) {
        return
    }

    New-Item -ItemType Directory -Path $resolvedPath -Force | Out-Null
    New-Item `
        -ItemType Directory `
        -Path (Join-Path $resolvedPath 'fixtures') `
        -Force |
        Out-Null

    $noun = ($Name -replace '[^A-Za-z0-9]', '')
    $specification = [ordered] @{
        formatVersion = '1'
        module = [ordered] @{
            name = $Name
            guid = $Guid.ToString()
            version = '0.1.0'
            description = "PowerShell adapter for $DefaultServerName."
            minimumPSMCPClientVersion = '0.1.0'
            defaultServerName = $DefaultServerName
        }
        catalog = [ordered] @{
            fingerprintAlgorithm = 'psmcpclient-v1'
            catalogFingerprint = '0' * 64
            tools = @(
                [ordered] @{
                    name = 'replace_with_original_tool_name'
                    contractFingerprint = '0' * 64
                    metadataFingerprint = '0' * 64
                }
            )
        }
        commands = @(
            [ordered] @{
                name = "Search-$($noun)Item"
                toolName = 'replace_with_original_tool_name'
                synopsis = 'Searches the MCP server.'
                description = 'Replace this placeholder with reviewed adapter semantics.'
                parameters = @(
                    [ordered] @{
                        name = 'Query'
                        toolArgument = 'query'
                        type = 'string'
                        mandatory = $true
                        description = 'Supplies the search query.'
                    }
                )
                response = [ordered] @{
                    unwrap = @(
                        [ordered] @{
                            operation = 'selectContent'
                            kind = 'Text'
                            index = 0
                        }
                        [ordered] @{
                            operation = 'parseJson'
                        }
                    )
                    itemsPath = 'items[*]'
                    pagination = [ordered] @{
                        kind = 'offset'
                        offsetArgument = 'offset'
                        pageSizeArgument = 'size'
                        defaultPageSize = 25
                        morePath = 'moreResultsAvailable'
                        defaultMaxPages = 100
                        defaultMaxItems = 2500
                    }
                }
            }
        )
    }

    Write-McpAdapterTextFile `
        -Path $specificationPath `
        -Content (ConvertTo-McpAdapterCanonicalJson $specification)
    Write-McpAdapterTextFile `
        -Path (Join-Path $resolvedPath 'README.md') `
        -Content @"
# $Name adapter project

Replace the placeholder catalog fingerprints, tool name, parameters, response
paths, and help in **adapter.json**. Keep synthetic responses under
**fixtures**.

Validate and build with:

~~~powershell
Test-McpAdapterSpecification ./adapter.json
Build-McpAdapterModule ./adapter.json ./out
~~~
"@

    Get-Item -LiteralPath $resolvedPath
}
