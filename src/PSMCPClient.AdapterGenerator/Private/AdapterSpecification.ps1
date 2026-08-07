function Get-McpAdapterSchemaPath {
    Join-Path `
        -Path $PSScriptRoot `
        -ChildPath '..\Schemas\mcp-adapter-spec-v1.schema.json' `
        -Resolve
}

function Test-McpAdapterHasProperty {
    param(
        [Parameter(Mandatory)]
        [psobject] $InputObject,

        [Parameter(Mandatory)]
        [string] $Name
    )

    $null -ne $InputObject.PSObject.Properties[$Name]
}

function Assert-McpAdapterUniqueValues {
    param(
        [Parameter(Mandatory)]
        [object[]] $Values,

        [Parameter(Mandatory)]
        [string] $Description,

        [switch] $CaseSensitive
    )

    $comparer =
        if ($CaseSensitive) {
            [System.StringComparer]::Ordinal
        }
        else {
            [System.StringComparer]::OrdinalIgnoreCase
        }
    $seen = [System.Collections.Generic.HashSet[string]]::new($comparer)
    foreach ($value in $Values) {
        if (-not $seen.Add([string] $value)) {
            throw [System.IO.InvalidDataException]::new(
                "Adapter specification contains duplicate $Description '$value'.")
        }
    }
}

function Assert-McpAdapterDefaultValue {
    param(
        [Parameter(Mandatory)]
        [psobject] $Parameter
    )

    if (-not (Test-McpAdapterHasProperty -InputObject $Parameter -Name 'default')) {
        return
    }
    if ($Parameter.mandatory) {
        throw [System.IO.InvalidDataException]::new(
            "Mandatory adapter parameter '$($Parameter.name)' cannot define a default.")
    }

    $value = $Parameter.default
    $isValid =
        switch ($Parameter.type) {
            'string' { $value -is [string]; break }
            'int64' {
                $value -is [sbyte] -or
                $value -is [byte] -or
                $value -is [short] -or
                $value -is [ushort] -or
                $value -is [int] -or
                $value -is [uint] -or
                $value -is [long]
                break
            }
            'double' {
                $value -is [byte] -or
                $value -is [sbyte] -or
                $value -is [short] -or
                $value -is [ushort] -or
                $value -is [int] -or
                $value -is [uint] -or
                $value -is [long] -or
                $value -is [float] -or
                $value -is [double] -or
                $value -is [decimal]
                break
            }
            'boolean' { $value -is [bool]; break }
            'datetime' {
                $parsedDate = [datetimeoffset]::MinValue
                $value -is [string] -and
                [datetimeoffset]::TryParse(
                    $value,
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::RoundtripKind,
                    [ref] $parsedDate)
                break
            }
            'stringArray' {
                $value -is [array] -and
                @($value).Where({ $_ -isnot [string] }).Count -eq 0
                break
            }
            'object' { $true; break }
            default { $false }
        }

    if (-not $isValid) {
        throw [System.IO.InvalidDataException]::new(
            "Default for adapter parameter '$($Parameter.name)' does not match " +
            "declared type '$($Parameter.type)'.")
    }
}

function Assert-McpAdapterRelativeFixturePath {
    param(
        [Parameter(Mandatory)]
        [string] $SpecificationDirectory,

        [Parameter(Mandatory)]
        [string] $Fixture
    )

    if ([System.IO.Path]::IsPathRooted($Fixture) -or
        $Fixture -split '[\\/]' -contains '..') {
        throw [System.IO.InvalidDataException]::new(
            "Fixture path '$Fixture' must be relative and cannot traverse parent directories.")
    }

    $fixturePath = Join-Path -Path $SpecificationDirectory -ChildPath $Fixture
    if (-not (Test-Path -LiteralPath $fixturePath -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new(
            "Adapter fixture '$Fixture' was not found relative to the specification.",
            $fixturePath)
    }
}

function Assert-McpAdapterSpecificationSemantics {
    param(
        [Parameter(Mandatory)]
        [psobject] $Specification,

        [Parameter(Mandatory)]
        [string] $SpecificationDirectory
    )

    Assert-McpAdapterUniqueValues `
        -Values @($Specification.catalog.tools.name) `
        -Description 'catalog tool name' `
        -CaseSensitive
    Assert-McpAdapterUniqueValues `
        -Values @($Specification.commands.name) `
        -Description 'command name'

    $toolLocks =
        [System.Collections.Generic.Dictionary[string, object]]::new(
            [System.StringComparer]::Ordinal)
    foreach ($tool in $Specification.catalog.tools) {
        $toolLocks[$tool.name] = $tool
    }

    $reservedParameterNames = @(
        'All'
        'MaxItems'
        'MaxPages'
        'PageSize'
        'Server'
        'StartOffset'
    )

    foreach ($command in $Specification.commands) {
        if (-not $toolLocks.ContainsKey($command.toolName)) {
            throw [System.IO.InvalidDataException]::new(
                "Command '$($command.name)' references tool '$($command.toolName)', " +
                'which is absent from the catalog lock.')
        }

        Assert-McpAdapterUniqueValues `
            -Values @($command.parameters.name) `
            -Description "parameter name in command '$($command.name)'"
        Assert-McpAdapterUniqueValues `
            -Values @($command.parameters.toolArgument) `
            -Description "tool argument in command '$($command.name)'" `
            -CaseSensitive

        foreach ($parameter in $command.parameters) {
            if ($reservedParameterNames -icontains $parameter.name) {
                throw [System.IO.InvalidDataException]::new(
                    "Command '$($command.name)' parameter '$($parameter.name)' " +
                    'conflicts with a generated pagination parameter.')
            }
            Assert-McpAdapterDefaultValue -Parameter $parameter
        }

        $pagination = $command.response.pagination
        if ($pagination.offsetArgument -ceq $pagination.pageSizeArgument) {
            throw [System.IO.InvalidDataException]::new(
                "Command '$($command.name)' uses the same tool argument for " +
                'offset and page size.')
        }
        if (@($command.parameters.toolArgument) -ccontains
            $pagination.offsetArgument -or
            @($command.parameters.toolArgument) -ccontains
            $pagination.pageSizeArgument) {
            throw [System.IO.InvalidDataException]::new(
                "Command '$($command.name)' declares pagination arguments as " +
                'ordinary parameters. Use generated StartOffset and PageSize parameters.')
        }

        if ($command.response.unwrap[0].operation -ne 'selectContent' -or
            @($command.response.unwrap |
                Where-Object operation -eq 'selectContent').Count -ne 1) {
            throw [System.IO.InvalidDataException]::new(
                "Command '$($command.name)' must begin with exactly one " +
                'selectContent operation.')
        }
        if (@($command.response.unwrap |
                Where-Object operation -eq 'parseJson').Count -eq 0) {
            throw [System.IO.InvalidDataException]::new(
                "Command '$($command.name)' must parse at least one JSON layer.")
        }

        if ($null -ne $command.response.outputProperties) {
            Assert-McpAdapterUniqueValues `
                -Values @($command.response.outputProperties.name) `
                -Description "output property in command '$($command.name)'"
        }
    }

    if ($null -eq $Specification.tests) {
        return
    }

    Assert-McpAdapterUniqueValues `
        -Values @($Specification.tests.name) `
        -Description 'test name'
    $commandsByName = @{}
    foreach ($command in $Specification.commands) {
        $commandsByName[$command.name] = $command
    }

    foreach ($test in $Specification.tests) {
        if (-not $commandsByName.ContainsKey($test.commandName)) {
            throw [System.IO.InvalidDataException]::new(
                "Test '$($test.name)' references unknown command '$($test.commandName)'.")
        }

        $command = $commandsByName[$test.commandName]
        $allowedArguments = @(
            @($command.parameters.name)
            'PageSize'
            'StartOffset'
        )
        foreach ($argumentName in $test.arguments.PSObject.Properties.Name) {
            if ($allowedArguments -inotcontains $argumentName) {
                throw [System.IO.InvalidDataException]::new(
                    "Test '$($test.name)' supplies unknown argument '$argumentName'.")
            }
        }

        Assert-McpAdapterUniqueValues `
            -Values @($test.pages.offset) `
            -Description "page offset in test '$($test.name)'" `
            -CaseSensitive
        foreach ($page in $test.pages) {
            Assert-McpAdapterRelativeFixturePath `
                -SpecificationDirectory $SpecificationDirectory `
                -Fixture $page.fixture
        }
    }
}

function Read-McpAdapterSpecification {
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    $resolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
        $Path)
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new(
            "Adapter specification '$resolvedPath' was not found.",
            $resolvedPath)
    }

    $json = Get-Content -LiteralPath $resolvedPath -Raw
    $schema = Get-Content -LiteralPath (Get-McpAdapterSchemaPath) -Raw
    $schemaErrors = @()
    $isValid = Test-Json `
        -Json $json `
        -Schema $schema `
        -ErrorAction SilentlyContinue `
        -ErrorVariable +schemaErrors
    if (-not $isValid) {
        $details = $schemaErrors.Exception.Message -join '; '
        throw [System.IO.InvalidDataException]::new(
            "Adapter specification '$resolvedPath' failed JSON Schema validation. " +
            $details)
    }

    $specification = $json | ConvertFrom-Json -Depth 100
    Assert-McpAdapterSpecificationSemantics `
        -Specification $specification `
        -SpecificationDirectory (Split-Path -Parent $resolvedPath)

    [pscustomobject] @{
        Path = $resolvedPath
        Directory = Split-Path -Parent $resolvedPath
        Json = $json
        Specification = $specification
    }
}
