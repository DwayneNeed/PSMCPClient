<#
.SYNOPSIS
Compares a connected MCP server with an adapter specification.

.DESCRIPTION
Fails on fingerprint-algorithm or tool-contract drift and warns on metadata-only
changes. No MCP tools are invoked.

.PARAMETER SpecificationPath
Specifies the adapter specification to compare.

.PARAMETER Server
Names the connected MCP server session.
#>
function Test-McpAdapterContract {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $SpecificationPath,

        [Parameter(Mandatory, Position = 1)]
        [ValidateNotNullOrEmpty()]
        [string] $Server
    )

    $specification = (
        Read-McpAdapterSpecification -Path $SpecificationPath
    ).Specification
    $session = Get-McpServer -Name $Server | Select-Object -First 1
    if ($null -eq $session) {
        throw [System.Management.Automation.ItemNotFoundException]::new(
            "No MCP server named '$Server' is connected.")
    }
    if ($session.FingerprintAlgorithm -cne
        $specification.catalog.fingerprintAlgorithm) {
        throw [System.IO.InvalidDataException]::new(
            'The MCP fingerprint algorithm differs from the adapter lock.')
    }

    foreach ($expected in $specification.catalog.tools) {
        $actual = $session.Tools |
            Where-Object Name -CEQ $expected.name |
            Select-Object -First 1
        if ($null -eq $actual) {
            throw [System.IO.InvalidDataException]::new(
                "MCP tool '$($expected.name)' is missing.")
        }
        if ($actual.ContractFingerprint -cne $expected.contractFingerprint) {
            throw [System.IO.InvalidDataException]::new(
                "MCP tool '$($expected.name)' changed incompatibly.")
        }
        if ($actual.MetadataFingerprint -cne $expected.metadataFingerprint) {
            Write-Warning(
                "MCP tool '$($expected.name)' documentation changed.")
        }
    }

    $true
}
