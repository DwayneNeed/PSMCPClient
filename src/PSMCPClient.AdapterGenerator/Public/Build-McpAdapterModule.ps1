<#
.SYNOPSIS
Builds a deterministic PowerShell adapter module.

.DESCRIPTION
Validates an adapter specification and emits a module manifest, implementation,
catalog lock, README, and synthetic Pester tests. Repeated builds from the same
inputs produce byte-identical files.

.PARAMETER SpecificationPath
Specifies the reviewed adapter specification.

.PARAMETER OutputPath
Specifies the generated module directory.

.PARAMETER Force
Replaces files previously written by this generator. It does not overwrite an
unmarked directory.

.PARAMETER PassThru
Returns the generated module directory.
#>
function Build-McpAdapterModule {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string] $SpecificationPath,

        [Parameter(Mandatory, Position = 1)]
        [ValidateNotNullOrEmpty()]
        [string] $OutputPath,

        [Parameter()]
        [switch] $Force,

        [Parameter()]
        [switch] $PassThru
    )

    $validated = Read-McpAdapterSpecification -Path $SpecificationPath
    $specification = $validated.Specification
    $resolvedOutputPath =
        $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            $OutputPath)
    $markerPath = Join-Path $resolvedOutputPath '.psmcp-adapter-generated.json'

    if (Test-Path -LiteralPath $resolvedOutputPath -PathType Container) {
        $existingItems = @(Get-ChildItem -LiteralPath $resolvedOutputPath -Force)
        if ($existingItems.Count -gt 0 -and
            -not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
            throw [System.IO.IOException]::new(
                "Output directory '$resolvedOutputPath' is not marked as " +
                'PSMCPClient-generated and will not be overwritten.')
        }
        if ($existingItems.Count -gt 0 -and -not $Force) {
            throw [System.IO.IOException]::new(
                "Output directory '$resolvedOutputPath' already contains a " +
                'generated adapter. Use -Force to rebuild it.')
        }
    }

    if (-not $PSCmdlet.ShouldProcess(
        $resolvedOutputPath,
        "Build adapter module '$($specification.module.name)'")) {
        return
    }

    if (-not (Test-Path -LiteralPath $resolvedOutputPath -PathType Container)) {
        New-Item -ItemType Directory -Path $resolvedOutputPath -Force |
            Out-Null
    }

    if (Test-Path -LiteralPath $markerPath -PathType Leaf) {
        $oldMarker = Get-Content -LiteralPath $markerPath -Raw |
            ConvertFrom-Json -Depth 20
        foreach ($relativePath in @($oldMarker.files)) {
            if ([System.IO.Path]::IsPathRooted($relativePath) -or
                $relativePath -split '[\\/]' -contains '..') {
                throw [System.IO.InvalidDataException]::new(
                    "Generated marker contains unsafe path '$relativePath'.")
            }
            Remove-Item `
                -LiteralPath (Join-Path $resolvedOutputPath $relativePath) `
                -Force `
                -ErrorAction Ignore
        }
    }

    $moduleName = $specification.module.name
    $testAssets = Get-McpAdapterGeneratedTestAssets `
        -Specification $specification `
        -SpecificationDirectory $validated.Directory
    $files = [ordered] @{
        "$moduleName.psd1" =
            Get-McpAdapterGeneratedManifest -Specification $specification
        "$moduleName.psm1" =
            Get-McpAdapterGeneratedModuleSource -Specification $specification
        'adapter.lock.json' =
            ConvertTo-McpAdapterCanonicalJson (
                Get-McpAdapterLockObject -Specification $specification)
        'README.md' =
            Get-McpAdapterGeneratedReadme -Specification $specification
        "Tests/$moduleName.Tests.ps1" = $testAssets.TestSource
    }
    foreach ($fixture in $testAssets.Fixtures) {
        $files[$fixture.RelativePath] = $fixture.Content
    }

    foreach ($entry in $files.GetEnumerator()) {
        Write-McpAdapterTextFile `
            -Path (Join-Path $resolvedOutputPath $entry.Key) `
            -Content $entry.Value
    }

    $marker = [ordered] @{
        formatVersion = '1'
        generatorVersion = '0.1.0'
        moduleName = $moduleName
        files = @($files.Keys | Sort-Object)
    }
    Write-McpAdapterTextFile `
        -Path $markerPath `
        -Content (ConvertTo-McpAdapterCanonicalJson $marker)

    $manifestPath = Join-Path $resolvedOutputPath "$moduleName.psd1"
    # Import-PowerShellDataFile validates syntax without requiring PSMCPClient
    # to be installed on the machine performing an offline generation.
    $manifest = Import-PowerShellDataFile -Path $manifestPath
    if ($manifest.RootModule -ne "$moduleName.psm1") {
        throw [System.IO.InvalidDataException]::new(
            "Generated manifest '$manifestPath' has an unexpected root module.")
    }

    if ($PassThru) {
        Get-Item -LiteralPath $resolvedOutputPath
    }
}
