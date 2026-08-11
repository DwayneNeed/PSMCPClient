<#
.SYNOPSIS
Validates a PSMCPClient adapter specification.

.DESCRIPTION
Validates the versioned JSON shape and semantic constraints used by the
deterministic adapter generator. The specification cannot contain executable
PowerShell.

.PARAMETER Path
Specifies the adapter JSON file to validate.

.PARAMETER PassThru
Returns the parsed specification after successful validation.
#>
function Test-McpAdapterSpecification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline)]
        [ValidateNotNullOrEmpty()]
        [string] $Path,

        [Parameter()]
        [switch] $PassThru
    )

    process {
        $validated = Read-McpAdapterSpecification -Path $Path
        if ($PassThru) {
            $validated.Specification
        }
        else {
            $true
        }
    }
}
