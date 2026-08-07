function ConvertTo-McpSingleQuotedLiteral {
    param(
        [AllowNull()]
        [string] $Value
    )

    if ($null -eq $Value) {
        return "''"
    }

    "'" + $Value.Replace("'", "''") + "'"
}

function ConvertTo-McpHelpText {
    param(
        [AllowNull()]
        [string] $Value,

        [Parameter(Mandatory)]
        [string] $Fallback
    )

    $text = if ([string]::IsNullOrWhiteSpace($Value)) {
        $Fallback
    }
    else {
        $Value
    }

    # Tool descriptions are untrusted server data embedded in comment-based
    # help. Break the terminator before generating PowerShell source.
    $normalized = $text.Replace('#>', '# >')
    $normalized = [regex]::Replace($normalized, '\s+', ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($normalized)) {
        $normalized = $Fallback.Replace('#>', '# >')
        $normalized = [regex]::Replace($normalized, '\s+', ' ').Trim()
    }

    $normalized
}

function Get-McpParameterTypeLiteral {
    param(
        [Parameter(Mandatory)]
        [PSMCPClient.PowerShellParameterKind] $Kind,

        [Parameter()]
        [bool] $AllowsNull
    )

    switch ($Kind) {
        Text { '[string]' }
        WholeNumber {
            if ($AllowsNull) { '[Nullable[long]]' } else { '[long]' }
        }
        Number {
            if ($AllowsNull) { '[Nullable[double]]' } else { '[double]' }
        }
        BooleanValue {
            if ($AllowsNull) { '[Nullable[bool]]' } else { '[bool]' }
        }
        TextArray { '[string[]]' }
        WholeNumberArray { '[long[]]' }
        NumberArray { '[double[]]' }
        BooleanArray { '[bool[]]' }
        ComplexArray { '[object[]]' }
        default { '[object]' }
    }
}

function Register-McpGeneratedModuleProjection {
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.PSModuleInfo] $Module,

        [Parameter(Mandatory)]
        [PSMCPClient.McpSessionSnapshot] $Session,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Prefix,

        [Parameter(Mandatory)]
        [int] $RequestTimeoutSeconds
    )

    $script:GeneratedModules.Add(
        $Module.Name,
        [pscustomobject] @{
            Name = $Module.Name
            ServerName = $Session.Name
            Prefix = $Prefix
            RequestTimeoutSeconds = $RequestTimeoutSeconds
            Module = $Module
            FingerprintAlgorithm = $Session.FingerprintAlgorithm
            CatalogFingerprint = $Session.CatalogFingerprint
            Tools = @($Session.Tools)
        })
}

function New-McpGeneratedModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSMCPClient.McpSessionSnapshot] $Session,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Name,

        [Parameter()]
        [string] $Prefix,

        [Parameter(Mandatory)]
        [int] $RequestTimeoutSeconds,

        [Parameter()]
        [System.Management.Automation.PSModuleInfo] $ReplacingModule,

        [Parameter()]
        [switch] $DeferImport
    )

    # Prefix text becomes part of a function identifier, not a quoted value.
    # Restrict it before assembling source from server-provided metadata.
    $safePrefix = $Prefix -replace '[^A-Za-z0-9]', ''
    if ($safePrefix.Length -gt 0) {
        $safePrefix =
            $safePrefix.Substring(0, 1).ToUpperInvariant() +
            $safePrefix.Substring(1)
    }

    $functionSources = [System.Collections.Generic.List[string]]::new()
    $exportedNames = [System.Collections.Generic.List[string]]::new()

    foreach ($tool in $Session.Tools) {
        $baseName = $tool.GeneratedCommandName.Substring('Invoke-'.Length)
        $commandName = "Invoke-$safePrefix$baseName"
        $existingCommand = Get-Command -Name $commandName -ErrorAction SilentlyContinue
        $isReplacementCommand =
            $null -ne $ReplacingModule -and
            $existingCommand.CommandType -eq 'Function' -and
            $existingCommand.ModuleName -eq $ReplacingModule.Name
        if ($null -ne $existingCommand -and -not $isReplacementCommand) {
            throw [System.InvalidOperationException]::new(
                "Command '$commandName' already exists. Use -Prefix to avoid the collision.")
        }

        $parameterBlocks = [System.Collections.Generic.List[string]]::new()
        $argumentLines = [System.Collections.Generic.List[string]]::new()
        $helpLines = [System.Collections.Generic.List[string]]::new()
        $helpLines.Add('<#')
        $helpLines.Add('.SYNOPSIS')
        $helpLines.Add((ConvertTo-McpHelpText `
            -Value $tool.Description `
            -Fallback "Invokes the MCP tool '$($tool.Name)'."))
        $helpLines.Add('.DESCRIPTION')
        $helpLines.Add((ConvertTo-McpHelpText `
            -Value $tool.Description `
            -Fallback "Invokes the MCP tool '$($tool.Name)' on the connected MCP server."))

        foreach ($parameter in $tool.Parameters) {
            $attributes = [System.Collections.Generic.List[string]]::new()
            $mandatory = if ($parameter.IsRequired) { '$true' } else { '$false' }
            $attributes.Add("[Parameter(Mandatory = $mandatory)]")

            if ($parameter.AllowsNull) {
                $attributes.Add('[AllowNull()]')
            }
            if ($parameter.Kind -eq 'Text' -and $parameter.MinimumLength -ne $null) {
                $maximumLength =
                    if ($parameter.MaximumLength -eq $null) {
                        [int]::MaxValue
                    }
                    else {
                        $parameter.MaximumLength
                    }
                $attributes.Add(
                    "[ValidateLength($($parameter.MinimumLength), $maximumLength)]")
            }
            if ($parameter.AllowedValues.Count -gt 0) {
                $allowedValueLiterals = $parameter.AllowedValues |
                    ForEach-Object { ConvertTo-McpSingleQuotedLiteral $_ }
                $attributes.Add(
                    "[ValidateSet($($allowedValueLiterals -join ', '))]")
            }
            if ($parameter.Kind -in @(
                'TextArray',
                'WholeNumberArray',
                'NumberArray',
                'BooleanArray',
                'ComplexArray')) {
                $attributes.Add('[AllowEmptyCollection()]')
            }

            $typeLiteral = Get-McpParameterTypeLiteral `
                -Kind $parameter.Kind `
                -AllowsNull $parameter.AllowsNull
            $parameterBlocks.Add(
                (($attributes + "$typeLiteral `$$($parameter.PowerShellName)") -join "`n        "))

            $powerShellNameLiteral =
                ConvertTo-McpSingleQuotedLiteral $parameter.PowerShellName
            $originalNameLiteral =
                ConvertTo-McpSingleQuotedLiteral $parameter.OriginalName

            if ($parameter.AllowedValues.Count -gt 0) {
                $allowedArray = $parameter.AllowedValues |
                    ForEach-Object { ConvertTo-McpSingleQuotedLiteral $_ }
                # ValidateSet accepts values case-insensitively. Restore the
                # schema's exact spelling before JSON Schema validation and
                # transmission to a case-sensitive server.
                $argumentLines.Add(
                    @"
        if (`$PSBoundParameters.ContainsKey($powerShellNameLiteral)) {
            `$value = `$$($parameter.PowerShellName)
            foreach (`$allowedValue in @($($allowedArray -join ', '))) {
                if (`$allowedValue -ieq `$value) {
                    `$value = `$allowedValue
                    break
                }
            }
            `$arguments[$originalNameLiteral] = `$value
        }
"@)
            }
            else {
                $argumentLines.Add(
                    @"
        if (`$PSBoundParameters.ContainsKey($powerShellNameLiteral)) {
            `$arguments[$originalNameLiteral] = `$$($parameter.PowerShellName)
        }
"@)
            }

            $helpLines.Add(".PARAMETER $($parameter.PowerShellName)")
            $parameterFallback =
                "Supplies the '$($parameter.OriginalName)' MCP argument."
            $parameterHelp = ConvertTo-McpHelpText `
                -Value $parameter.Description `
                -Fallback $parameterFallback
            if ($parameter.PowerShellName -ne $parameter.OriginalName) {
                $parameterHelp +=
                    " Maps to the '$($parameter.OriginalName)' JSON property."
            }
            $helpLines.Add((ConvertTo-McpHelpText `
                -Value $parameterHelp `
                -Fallback $parameterFallback))
        }

        if ($tool.AllowsAdditionalArguments) {
            $parameterBlocks.Add(
                "[Parameter()]`n        [hashtable] `$AdditionalArguments")
            $helpLines.Add('.PARAMETER AdditionalArguments')
            $helpLines.Add(
                'Supplies additional JSON properties allowed by the tool schema.')
        }
        $parameterBlocks.Add("[Parameter()]`n        [switch] `$Raw")
        $helpLines.Add('.PARAMETER Raw')
        $helpLines.Add(
            'Returns the complete neutral MCP invocation result.')
        $helpLines.Add('#>')

        $additionalArgumentsCode =
            if ($tool.AllowsAdditionalArguments) {
                @'
        if ($null -ne $AdditionalArguments) {
            foreach ($entry in $AdditionalArguments.GetEnumerator()) {
                $key = [string] $entry.Key
                if ($arguments.Contains($key)) {
                    throw "Additional argument '$key' duplicates a declared parameter."
                }
                $arguments[$key] = $entry.Value
            }
        }
'@
            }
            else {
                ''
            }

        $toolNameLiteral = ConvertTo-McpSingleQuotedLiteral $tool.Name
        $functionSources.Add(
            @"
$($helpLines -join "`n")
function $commandName {
    [CmdletBinding()]
    param(
        $($parameterBlocks -join ",`n`n        ")
    )

    process {
        `$arguments = [ordered]@{}
$($argumentLines -join "`n")
$additionalArgumentsCode
        `$invokeParameters = @{
            Registry = `$script:Registry
            SessionName = `$script:SessionName
            ToolName = $toolNameLiteral
            Arguments = `$arguments
            TimeoutSeconds = `$script:RequestTimeoutSeconds
            Raw = [bool] `$Raw
            ProjectionName = `$script:ModuleName
            ExpectedFingerprintAlgorithm = `$script:FingerprintAlgorithm
            ExpectedContractFingerprint = $(ConvertTo-McpSingleQuotedLiteral $tool.ContractFingerprint)
            ExpectedMetadataFingerprint = $(ConvertTo-McpSingleQuotedLiteral $tool.MetadataFingerprint)
        }
        & `$script:Invoker @invokeParameters
    }
}
"@)
        $exportedNames.Add($commandName)
    }

    # Generated modules capture the registry and private invoker, not the
    # session object. They are non-owning projections and survive session
    # catalog refresh until drift checks require regeneration.
    $moduleBody =
        @"
param(
    `$Registry,
    `$Invoker,
    `$ProjectionRegistry,
    [string] `$ModuleName,
    [string] `$SessionName,
    [int] `$RequestTimeoutSeconds,
    [string] `$Prefix,
    [string] `$FingerprintAlgorithm,
    [string] `$CatalogFingerprint
)

`$script:Registry = `$Registry
`$script:Invoker = `$Invoker
`$script:ProjectionRegistry = `$ProjectionRegistry
`$script:ModuleName = `$ModuleName
`$script:SessionName = `$SessionName
`$script:RequestTimeoutSeconds = `$RequestTimeoutSeconds
`$script:Prefix = `$Prefix
`$script:FingerprintAlgorithm = `$FingerprintAlgorithm
`$script:CatalogFingerprint = `$CatalogFingerprint
`$script:ExportedNames = @(
    $((($exportedNames | ForEach-Object { ConvertTo-McpSingleQuotedLiteral $_ }) -join ",`n    "))
)

$($functionSources -join "`n")

Export-ModuleMember -Function `$script:ExportedNames

`$ExecutionContext.SessionState.Module.OnRemove = {
    foreach (`$exportedName in `$script:ExportedNames) {
        `$command = Get-Command -Name `$exportedName -CommandType Function -ErrorAction SilentlyContinue
        # A replacement may already own this global name. Only delete functions
        # that still belong to the module being removed.
        if (`$null -ne `$command -and
            `$command.ModuleName -eq `$ExecutionContext.SessionState.Module.Name) {
            Remove-Item -LiteralPath "Function:\global:`$exportedName" -Force -ErrorAction SilentlyContinue
        }
    }

    if (`$null -ne `$script:ProjectionRegistry) {
        `$script:ProjectionRegistry.Remove(`$script:ModuleName) | Out-Null
    }
}
"@

    $moduleScript = [scriptblock]::Create($moduleBody)
    $module = New-Module `
        -Name $Name `
        -ScriptBlock $moduleScript `
        -ArgumentList @(
            $script:SessionRegistry
            $script:InvokerCommand
            $script:GeneratedModules
            $Name
            $Session.Name
            $RequestTimeoutSeconds
            $Prefix
            $Session.FingerprintAlgorithm
            $Session.CatalogFingerprint
        )

    if ($DeferImport) {
        # Update-McpServerModule imports only after the current projection is
        # removed, allowing it to roll back atomically on failure.
        return $module
    }

    try {
        Import-Module $module -Global -Force -ErrorAction Stop
        # New-Module and Import-Module can yield different PSModuleInfo objects.
        # Track the imported instance because Remove-Module identity matters.
        $importedModule = Get-Module -Name $Name |
            Select-Object -Last 1
        if ($null -eq $importedModule) {
            throw [System.InvalidOperationException]::new(
                "Generated module '$Name' was not loaded after import.")
        }
    }
    catch {
        $importedModule = Get-Module -Name $Name |
            Select-Object -Last 1
        if ($null -ne $importedModule) {
            Remove-Module $importedModule -Force -ErrorAction SilentlyContinue
        }
        throw
    }

    Register-McpGeneratedModuleProjection `
        -Module $importedModule `
        -Session $Session `
        -Prefix $safePrefix `
        -RequestTimeoutSeconds $RequestTimeoutSeconds
    $importedModule
}
