function ConvertTo-McpAdapterSingleQuotedLiteral {
    param(
        [AllowNull()]
        [string] $Value
    )

    if ($null -eq $Value) {
        return '$null'
    }

    "'" + $Value.Replace("'", "''") + "'"
}

function ConvertTo-McpAdapterHelpText {
    param(
        [Parameter(Mandatory)]
        [string] $Value
    )

    # Specification text becomes comment-based help in generated source.
    $Value.Replace('#>', '# >') -replace '\s+', ' ' |
        ForEach-Object Trim
}

function ConvertTo-McpAdapterParameterTypeLiteral {
    param(
        [Parameter(Mandatory)]
        [string] $Type
    )

    switch ($Type) {
        'string' { '[string]' }
        'int64' { '[long]' }
        'double' { '[double]' }
        'boolean' { '[bool]' }
        'datetime' { '[datetimeoffset]' }
        'stringArray' { '[string[]]' }
        'object' { '[object]' }
        default {
            throw [System.ArgumentOutOfRangeException]::new(
                'Type',
                $Type,
                'Unsupported adapter parameter type.')
        }
    }
}

function ConvertTo-McpAdapterDataLiteral {
    param(
        [AllowNull()]
        [object] $Value
    )

    if ($null -eq $Value) {
        return '$null'
    }
    if ($Value -is [string]) {
        return ConvertTo-McpAdapterSingleQuotedLiteral $Value
    }
    if ($Value -is [bool]) {
        return $(if ($Value) { '$true' } else { '$false' })
    }
    if ($Value -is [byte] -or
        $Value -is [sbyte] -or
        $Value -is [short] -or
        $Value -is [ushort] -or
        $Value -is [int] -or
        $Value -is [uint] -or
        $Value -is [long] -or
        $Value -is [ulong] -or
        $Value -is [float] -or
        $Value -is [double] -or
        $Value -is [decimal]) {
        return [System.Convert]::ToString(
            $Value,
            [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [array]) {
        $items = @($Value | ForEach-Object {
            ConvertTo-McpAdapterDataLiteral $_
        })
        return "@($($items -join ', '))"
    }

    $json = $Value | ConvertTo-Json -Depth 100 -Compress
    $base64 = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes($json))
    "(ConvertFrom-Json -InputObject " +
        "([Text.Encoding]::UTF8.GetString(" +
        "[Convert]::FromBase64String('$base64'))) -Depth 100)"
}

function ConvertTo-McpAdapterDefaultLiteral {
    param(
        [Parameter(Mandatory)]
        [psobject] $Parameter
    )

    if ($Parameter.type -eq 'datetime') {
        $literal = ConvertTo-McpAdapterSingleQuotedLiteral $Parameter.default
        return "[datetimeoffset] $literal"
    }

    ConvertTo-McpAdapterDataLiteral $Parameter.default
}

function ConvertTo-McpAdapterCanonicalJson {
    param(
        [Parameter(Mandatory)]
        [object] $InputObject
    )

    ($InputObject | ConvertTo-Json -Depth 100) + "`n"
}

function Write-McpAdapterTextFile {
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content
    )

    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $normalized = $Content.Replace("`r`n", "`n").Replace("`r", "`n")
    $normalized = $normalized.TrimEnd("`n") + "`n"
    [System.IO.File]::WriteAllText(
        $Path,
        $normalized,
        [System.Text.UTF8Encoding]::new($false))
}

function Get-McpAdapterGeneratedCommandSource {
    param(
        [Parameter(Mandatory)]
        [psobject] $Command
    )

    $parameterBlocks = [System.Collections.Generic.List[string]]::new()
    $argumentLines = [System.Collections.Generic.List[string]]::new()
    $helpLines = [System.Collections.Generic.List[string]]::new()

    $helpLines.Add('<#')
    $helpLines.Add('.SYNOPSIS')
    $helpLines.Add((ConvertTo-McpAdapterHelpText $Command.synopsis))
    $helpLines.Add('.DESCRIPTION')
    $helpLines.Add((ConvertTo-McpAdapterHelpText $Command.description))

    foreach ($parameter in $Command.parameters) {
        $mandatory = if ($parameter.mandatory) { '$true' } else { '$false' }
        $typeLiteral = ConvertTo-McpAdapterParameterTypeLiteral $parameter.type
        $declaration = "[Parameter(Mandatory = $mandatory)]`n        " +
            "$typeLiteral `$$($parameter.name)"
        if (Test-McpAdapterHasProperty -InputObject $parameter -Name 'default') {
            $declaration += ' = ' +
                (ConvertTo-McpAdapterDefaultLiteral -Parameter $parameter)
        }
        $parameterBlocks.Add($declaration)

        $parameterNameLiteral =
            ConvertTo-McpAdapterSingleQuotedLiteral $parameter.name
        $argumentNameLiteral =
            ConvertTo-McpAdapterSingleQuotedLiteral $parameter.toolArgument
        $includeValue =
            if (Test-McpAdapterHasProperty -InputObject $parameter -Name 'default') {
                '$true'
            }
            else {
                "`$PSBoundParameters.ContainsKey($parameterNameLiteral)"
            }
        $valueExpression =
            if ($parameter.type -eq 'datetime') {
                "`$$($parameter.name).ToString(" +
                    "'O', [Globalization.CultureInfo]::InvariantCulture)"
            }
            else {
                "`$$($parameter.name)"
            }
        $argumentLines.Add(
            @"
        if ($includeValue) {
            `$toolArguments[$argumentNameLiteral] = $valueExpression
        }
"@)

        $helpLines.Add(".PARAMETER $($parameter.name)")
        $helpLines.Add((ConvertTo-McpAdapterHelpText $parameter.description))
    }

    $pagination = $Command.response.pagination
    $parameterBlocks.Add(
        "[Parameter()]`n        [ValidateNotNullOrEmpty()]`n        " +
        "[string] `$Server = `$script:DefaultServerName")
    $parameterBlocks.Add(
        "[Parameter()]`n        [ValidateRange(0, [int]::MaxValue)]`n        " +
        '[int] $StartOffset = 0')
    $parameterBlocks.Add(
        "[Parameter()]`n        [ValidateRange(1, [int]::MaxValue)]`n        " +
        "[int] `$PageSize = $($pagination.defaultPageSize)")
    $parameterBlocks.Add("[Parameter()]`n        [switch] `$All")
    $parameterBlocks.Add(
        "[Parameter()]`n        [ValidateRange(1, [int]::MaxValue)]`n        " +
        "[int] `$MaxPages = $($pagination.defaultMaxPages)")
    $parameterBlocks.Add(
        "[Parameter()]`n        [ValidateRange(1, [int]::MaxValue)]`n        " +
        "[int] `$MaxItems = $($pagination.defaultMaxItems)")

    $helpLines.Add('.PARAMETER Server')
    $helpLines.Add('Names the connected MCP server session.')
    $helpLines.Add('.PARAMETER StartOffset')
    $helpLines.Add('Sets the zero-based offset for the first page.')
    $helpLines.Add('.PARAMETER PageSize')
    $helpLines.Add('Sets the number of server results requested per page.')
    $helpLines.Add('.PARAMETER All')
    $helpLines.Add('Continues requesting pages while the response reports more results.')
    $helpLines.Add('.PARAMETER MaxPages')
    $helpLines.Add('Bounds the number of pages requested when -All is used.')
    $helpLines.Add('.PARAMETER MaxItems')
    $helpLines.Add('Bounds the number of objects written to the pipeline.')
    $helpLines.Add('#>')

    @"
$($helpLines -join "`n")
function $($Command.name) {
    [CmdletBinding()]
    param(
        $($parameterBlocks -join ",`n`n        ")
    )

    `$toolArguments = [ordered] @{}
$($argumentLines -join "`n")
    Invoke-McpAdapterCommand ``
        -CommandName $(ConvertTo-McpAdapterSingleQuotedLiteral $Command.name) ``
        -Server `$Server ``
        -ToolArguments `$toolArguments ``
        -StartOffset `$StartOffset ``
        -PageSize `$PageSize ``
        -All:`$All ``
        -MaxPages `$MaxPages ``
        -MaxItems `$MaxItems
}
"@
}

function Get-McpAdapterGeneratedModuleSource {
    param(
        [Parameter(Mandatory)]
        [psobject] $Specification
    )

    $specificationJson = $Specification |
        ConvertTo-Json -Depth 100 -Compress
    $specificationBase64 = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes($specificationJson))
    $commandSources = @(
        foreach ($command in $Specification.commands) {
            Get-McpAdapterGeneratedCommandSource -Command $command
        }
    )
    $exportedNames = @($Specification.commands.name |
        ForEach-Object { ConvertTo-McpAdapterSingleQuotedLiteral $_ })

    @"
# Generated by PSMCPClient.AdapterGenerator 0.1.0. Do not edit directly.
`$specificationJson = [Text.Encoding]::UTF8.GetString(
    [Convert]::FromBase64String('$specificationBase64'))
`$script:Specification = `$specificationJson | ConvertFrom-Json -Depth 100
`$script:DefaultServerName = $(ConvertTo-McpAdapterSingleQuotedLiteral $Specification.module.defaultServerName)
`$script:CommandsByName = @{}
foreach (`$command in `$script:Specification.commands) {
    `$script:CommandsByName[`$command.name] = `$command
}
`$script:ToolLocks = [System.Collections.Generic.Dictionary[string, object]]::new(
    [System.StringComparer]::Ordinal)
foreach (`$tool in `$script:Specification.catalog.tools) {
    `$script:ToolLocks.Add(`$tool.name, `$tool)
}

function Get-McpAdapterPropertyValue {
    param(
        [AllowNull()]
        [object] `$InputObject,
        [Parameter(Mandatory)]
        [string] `$Name,
        [Parameter(Mandatory)]
        [string] `$Context
    )

    if (`$null -eq `$InputObject) {
        throw "Response shape mismatch at '`$Context': cannot select '`$Name' from null."
    }
    if (`$InputObject -is [System.Collections.IDictionary]) {
        if (-not `$InputObject.Contains(`$Name)) {
            throw "Response shape mismatch at '`$Context': property '`$Name' is missing."
        }
        # Prevent PowerShell from unrolling a one-element JSON array into its
        # only item before a following [0] or [*] path selector sees it.
        return ,`$InputObject[`$Name]
    }

    `$property = `$InputObject.PSObject.Properties[`$Name]
    if (`$null -eq `$property) {
        throw "Response shape mismatch at '`$Context': property '`$Name' is missing."
    }
    return ,`$property.Value
}

function Get-McpAdapterPathValues {
    param(
        [AllowNull()]
        [object] `$InputObject,
        [Parameter(Mandatory)]
        [string] `$Path
    )

    # v1 paths intentionally support only properties, fixed indexes, and [*].
    # This keeps behavior reviewable and avoids a general expression evaluator.
    `$current = [System.Collections.Generic.List[object]]::new()
    `$current.Add(`$InputObject)
    `$context = '$'
    foreach (`$segment in `$Path.Split('.')) {
        if (`$segment -notmatch '^(?<name>[@`$A-Za-z_][@`$A-Za-z0-9_-]*)(?:\[(?<selector>\*|[0-9]+)\])?`$') {
            throw "Unsupported adapter path segment '`$segment' in '`$Path'."
        }

        `$name = `$Matches.name
        `$selector = `$Matches.selector
        `$next = [System.Collections.Generic.List[object]]::new()
        foreach (`$value in `$current) {
            `$selected = Get-McpAdapterPropertyValue ``
                -InputObject `$value ``
                -Name `$name ``
                -Context `$context
            if (-not [string]::IsNullOrEmpty(`$selector)) {
                if (`$selected -is [string] -or
                    `$selected -is [System.Collections.IDictionary] -or
                    `$selected -isnot [System.Collections.IEnumerable]) {
                    throw "Response shape mismatch at '`$context.`$name': an index requires an array."
                }

                `$selectedItems = @(`$selected)
                if (`$selector -eq '*') {
                    foreach (`$item in `$selectedItems) {
                        `$next.Add(`$item)
                    }
                }
                else {
                    `$index = [int] `$selector
                    if (`$index -ge `$selectedItems.Count) {
                        throw "Response shape mismatch at '`$context.`$name': index `$index is out of range."
                    }
                    `$next.Add(`$selectedItems[`$index])
                }
            }
            else {
                `$next.Add(`$selected)
            }
        }
        `$current = `$next
        `$context += ".`$segment"
    }

    `$current.ToArray()
}

function Get-McpAdapterSinglePathValue {
    param(
        [AllowNull()]
        [object] `$InputObject,
        [Parameter(Mandatory)]
        [string] `$Path
    )

    `$values = @(Get-McpAdapterPathValues -InputObject `$InputObject -Path `$Path)
    if (`$values.Count -ne 1) {
        throw "Response path '`$Path' returned `$(`$values.Count) values; exactly one is required."
    }
    `$values[0]
}

function ConvertFrom-McpAdapterPayload {
    param(
        [Parameter(Mandatory)]
        [object] `$Response,
        [Parameter(Mandatory)]
        [object[]] `$Steps
    )

    `$value = `$Response
    foreach (`$step in `$Steps) {
        switch (`$step.operation) {
            'selectContent' {
                `$matches = @(`$value.Content |
                    Where-Object { [string] `$_.Kind -eq `$step.kind })
                if (`$step.index -ge `$matches.Count) {
                    throw "MCP response contains no `$(`$step.kind) content at index `$(`$step.index)."
                }
                `$value = `$matches[`$step.index].Text
            }
            'parseJson' {
                if (`$value -isnot [string]) {
                    throw "Adapter parseJson expected text but received '`$(`$value.GetType().FullName)'."
                }
                try {
                    `$value = ConvertFrom-Json ``
                        -InputObject `$value ``
                        -Depth 100 ``
                        -NoEnumerate ``
                        -ErrorAction Stop
                }
                catch {
                    throw "Adapter could not parse a JSON response layer: `$(`$_.Exception.Message)"
                }
            }
            'selectProperty' {
                `$value = Get-McpAdapterPropertyValue ``
                    -InputObject `$value ``
                    -Name `$step.name ``
                    -Context '$'
            }
            default {
                throw "Unsupported adapter unwrap operation '`$(`$step.operation)'."
            }
        }
    }

    `$value
}

function ConvertTo-McpAdapterOutputValue {
    param(
        [AllowNull()]
        [object] `$Value,
        [Parameter(Mandatory)]
        [string] `$Type,
        [Parameter(Mandatory)]
        [string] `$Path
    )

    if (`$null -eq `$Value -or `$Type -eq 'object') {
        return `$Value
    }

    try {
        switch (`$Type) {
            'string' { [string] `$Value; break }
            'int64' { [Convert]::ToInt64(`$Value, [Globalization.CultureInfo]::InvariantCulture); break }
            'double' { [Convert]::ToDouble(`$Value, [Globalization.CultureInfo]::InvariantCulture); break }
            'boolean' { [Convert]::ToBoolean(`$Value, [Globalization.CultureInfo]::InvariantCulture); break }
            'datetime' {
                [datetimeoffset]::Parse(
                    [string] `$Value,
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::RoundtripKind)
                break
            }
            default { throw "Unsupported output type '`$Type'." }
        }
    }
    catch {
        throw "Response value at '`$Path' cannot be converted to '`$Type': `$(`$_.Exception.Message)"
    }
}

function ConvertTo-McpAdapterOutputObject {
    param(
        [AllowNull()]
        [object] `$Item,
        [object[]] `$Properties
    )

    if (`$null -eq `$Properties -or `$Properties.Count -eq 0) {
        return `$Item
    }

    `$output = [ordered] @{}
    foreach (`$property in `$Properties) {
        `$value = Get-McpAdapterSinglePathValue ``
            -InputObject `$Item ``
            -Path `$property.path
        `$output[`$property.name] = ConvertTo-McpAdapterOutputValue ``
            -Value `$value ``
            -Type `$property.type ``
            -Path `$property.path
    }
    [pscustomobject] `$output
}

function Assert-McpAdapterContract {
    param(
        [Parameter(Mandatory)]
        [string] `$Server,
        [Parameter(Mandatory)]
        [string] `$ToolName
    )

    `$session = Get-McpServer -Name `$Server | Select-Object -First 1
    if (`$null -eq `$session) {
        throw "No MCP server named '`$Server' is connected."
    }
    if (`$session.FingerprintAlgorithm -cne
        `$script:Specification.catalog.fingerprintAlgorithm) {
        throw "MCP fingerprint algorithm changed. Regenerate adapter '$($Specification.module.name)'."
    }

    `$expected = `$script:ToolLocks[`$ToolName]
    `$actual = `$session.Tools |
        Where-Object { `$_.Name -ceq `$ToolName } |
        Select-Object -First 1
    if (`$null -eq `$actual) {
        throw "MCP server '`$Server' no longer exposes tool '`$ToolName'."
    }
    if (`$actual.ContractFingerprint -cne `$expected.contractFingerprint) {
        throw "MCP tool '`$ToolName' changed incompatibly. Regenerate adapter '$($Specification.module.name)'."
    }
    if (`$actual.MetadataFingerprint -cne `$expected.metadataFingerprint) {
        Write-Warning "MCP tool '`$ToolName' documentation changed after this adapter was generated."
    }
}

function Invoke-McpAdapterCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] `$CommandName,
        [Parameter(Mandatory)]
        [string] `$Server,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] `$ToolArguments,
        [Parameter(Mandatory)]
        [int] `$StartOffset,
        [Parameter(Mandatory)]
        [int] `$PageSize,
        [Parameter(Mandatory)]
        [bool] `$All,
        [Parameter(Mandatory)]
        [int] `$MaxPages,
        [Parameter(Mandatory)]
        [int] `$MaxItems
    )

    `$command = `$script:CommandsByName[`$CommandName]
    `$pagination = `$command.response.pagination
    Assert-McpAdapterContract -Server `$Server -ToolName `$command.toolName

    `$seen = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal)
    `$offset = `$StartOffset
    `$pageCount = 0
    `$itemCount = 0

    while (`$true) {
        if (`$pageCount -ge `$MaxPages) {
            throw "Pagination for '`$CommandName' exceeded MaxPages (`$MaxPages)."
        }

        `$arguments = [ordered] @{}
        foreach (`$entry in `$ToolArguments.GetEnumerator()) {
            `$arguments[`$entry.Key] = `$entry.Value
        }
        `$arguments[`$pagination.offsetArgument] = `$offset
        `$arguments[`$pagination.pageSizeArgument] = `$PageSize

        `$invocationErrors = @()
        `$raw = Invoke-McpTool ``
            -Server `$Server ``
            -ToolName `$command.toolName ``
            -Arguments `$arguments ``
            -Raw ``
            -ErrorAction Continue ``
            -ErrorVariable +invocationErrors
        if (`$invocationErrors.Count -gt 0) {
            `$firstError = `$invocationErrors[0]
            throw [System.InvalidOperationException]::new(
                "MCP tool '`$(`$command.toolName)' failed: " +
                `$firstError.Exception.Message,
                `$firstError.Exception)
        }
        if (`$null -eq `$raw) {
            throw "MCP tool '`$(`$command.toolName)' returned no invocation result."
        }
        `$payload = ConvertFrom-McpAdapterPayload ``
            -Response `$raw ``
            -Steps `$command.response.unwrap
        `$items = @(Get-McpAdapterPathValues ``
            -InputObject `$payload ``
            -Path `$command.response.itemsPath)

        foreach (`$item in `$items) {
            if (-not [string]::IsNullOrWhiteSpace(
                [string] `$pagination.duplicateKeyPath)) {
                `$keyValue = Get-McpAdapterSinglePathValue ``
                    -InputObject `$item ``
                    -Path `$pagination.duplicateKeyPath
                if (`$null -eq `$keyValue) {
                    throw "Duplicate key path '`$(`$pagination.duplicateKeyPath)' returned null."
                }
                `$key = [Convert]::ToString(
                    `$keyValue,
                    [Globalization.CultureInfo]::InvariantCulture)
                if (-not `$seen.Add(`$key)) {
                    continue
                }
            }

            if (`$itemCount -ge `$MaxItems) {
                Write-Warning "Pagination stopped after reaching MaxItems (`$MaxItems)."
                return
            }
            ConvertTo-McpAdapterOutputObject ``
                -Item `$item ``
                -Properties `$command.response.outputProperties
            `$itemCount++
        }

        `$pageCount++
        if (-not `$All) {
            break
        }

        `$more = Get-McpAdapterSinglePathValue ``
            -InputObject `$payload ``
            -Path `$pagination.morePath
        if (`$more -isnot [bool]) {
            throw "Pagination path '`$(`$pagination.morePath)' did not return a Boolean."
        }
        if (-not `$more) {
            break
        }
        if (`$pageCount -ge `$MaxPages) {
            throw "Pagination for '`$CommandName' still reports more results " +
                "after MaxPages (`$MaxPages)."
        }

        `$offset += `$PageSize
    }
}

$($commandSources -join "`n")

Export-ModuleMember -Function @(
    $($exportedNames -join "`n    ")
)
"@
}

function Get-McpAdapterGeneratedManifest {
    param(
        [Parameter(Mandatory)]
        [psobject] $Specification
    )

    $functions = @($Specification.commands.name |
        ForEach-Object { ConvertTo-McpAdapterSingleQuotedLiteral $_ })
    $author = if ($Specification.module.author) {
        $Specification.module.author
    }
    else {
        'Generated by PSMCPClient.AdapterGenerator'
    }
    $company = if ($Specification.module.companyName) {
        $Specification.module.companyName
    }
    else {
        'Community'
    }
    $copyright = if ($Specification.module.copyright) {
        $Specification.module.copyright
    }
    else {
        'Generated adapter. Review repository licensing before publication.'
    }

    @"
@{
    RootModule = $(ConvertTo-McpAdapterSingleQuotedLiteral ($Specification.module.name + '.psm1'))
    ModuleVersion = $(ConvertTo-McpAdapterSingleQuotedLiteral $Specification.module.version)
    GUID = $(ConvertTo-McpAdapterSingleQuotedLiteral $Specification.module.guid)
    Author = $(ConvertTo-McpAdapterSingleQuotedLiteral $author)
    CompanyName = $(ConvertTo-McpAdapterSingleQuotedLiteral $company)
    Copyright = $(ConvertTo-McpAdapterSingleQuotedLiteral $copyright)
    Description = $(ConvertTo-McpAdapterSingleQuotedLiteral $Specification.module.description)
    PowerShellVersion = '7.6'
    CompatiblePSEditions = @('Core')
    RequiredModules = @(
        @{
            ModuleName = 'PSMCPClient'
            ModuleVersion = $(ConvertTo-McpAdapterSingleQuotedLiteral $Specification.module.minimumPSMCPClientVersion)
        }
    )
    FunctionsToExport = @(
        $($functions -join "`n        ")
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
"@
}

function Get-McpAdapterLockObject {
    param(
        [Parameter(Mandatory)]
        [psobject] $Specification
    )

    [ordered] @{
        formatVersion = '1'
        generatorVersion = '0.1.0'
        fingerprintAlgorithm =
            $Specification.catalog.fingerprintAlgorithm
        catalogFingerprint =
            $Specification.catalog.catalogFingerprint
        tools = @(
            foreach ($tool in $Specification.catalog.tools) {
                [ordered] @{
                    name = $tool.name
                    contractFingerprint = $tool.contractFingerprint
                    metadataFingerprint = $tool.metadataFingerprint
                }
            }
        )
    }
}

function Get-McpAdapterGeneratedReadme {
    param(
        [Parameter(Mandatory)]
        [psobject] $Specification
    )

    $commands = @(
        foreach ($command in $Specification.commands) {
            "- ``$($command.name)`` - $($command.synopsis)"
        }
    )

    @"
# $($Specification.module.name)

$($Specification.module.description)

This module was generated deterministically by
**PSMCPClient.AdapterGenerator** and requires PSMCPClient
$($Specification.module.minimumPSMCPClientVersion) or later.

## Commands

$($commands -join "`n")

Connect the MCP server as
**$($Specification.module.defaultServerName)** or pass **-Server** to a command.
Use **-All** for bounded pagination; **-MaxPages** and **-MaxItems** prevent
unbounded automation.

**adapter.lock.json** records the MCP contracts used to generate this module.
Regenerate the adapter when a contract fingerprint changes.
"@
}
