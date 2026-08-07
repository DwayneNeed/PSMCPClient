[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string] $Configuration = 'Release',

    [switch] $Test
)

$ErrorActionPreference = 'Stop'
$repoRoot = $PSScriptRoot
$artifactsRoot = Join-Path $repoRoot 'artifacts'
$moduleRoot = Join-Path $artifactsRoot 'PSMCPClient'
$dependenciesRoot = Join-Path $moduleRoot 'Dependencies'

Remove-Item -LiteralPath $moduleRoot -Recurse -Force -ErrorAction Ignore
New-Item -ItemType Directory -Path $dependenciesRoot -Force | Out-Null

dotnet restore (Join-Path $repoRoot 'PSMCPClient.slnx')
dotnet build (Join-Path $repoRoot 'PSMCPClient.slnx') `
    --configuration $Configuration `
    --no-restore

if ($LASTEXITCODE -ne 0) {
    throw 'The .NET build failed.'
}

dotnet publish (Join-Path $repoRoot 'src/PSMCPClient.Core/PSMCPClient.Core.csproj') `
    --configuration $Configuration `
    --no-build `
    --no-restore `
    --output $dependenciesRoot

if ($LASTEXITCODE -ne 0) {
    throw 'Publishing the isolated core failed.'
}

$abstractionsOutput = Join-Path $repoRoot "src/PSMCPClient.Abstractions/bin/$Configuration/net10.0"
$loaderOutput = Join-Path $repoRoot "src/PSMCPClient.Loader/bin/$Configuration/net10.0"
$moduleSource = Join-Path $repoRoot 'src/PSMCPClient'

Copy-Item -LiteralPath (Join-Path $abstractionsOutput 'PSMCPClient.Abstractions.dll') -Destination $moduleRoot
Copy-Item -LiteralPath (Join-Path $loaderOutput 'PSMCPClient.Loader.dll') -Destination $moduleRoot
Copy-Item -Path (Join-Path $moduleSource '*') -Destination $moduleRoot -Recurse

Remove-Item -LiteralPath (Join-Path $dependenciesRoot 'PSMCPClient.Abstractions.dll') -Force -ErrorAction Ignore
Test-ModuleManifest -Path (Join-Path $moduleRoot 'PSMCPClient.psd1') | Out-Null

if ($Test) {
    dotnet test (Join-Path $repoRoot 'PSMCPClient.slnx') `
        --configuration $Configuration `
        --no-build `
        --no-restore

    if ($LASTEXITCODE -ne 0) {
        throw 'The .NET test suite failed.'
    }

    if ($null -eq (Get-Module -ListAvailable -Name Pester | Select-Object -First 1)) {
        throw 'Pester 5 is required to run the PowerShell test suite.'
    }

    $env:PSMCPCLIENT_TEST_CONFIGURATION = $Configuration
    $env:PSMCPCLIENT_TEST_MODULE_PATH =
        Join-Path $moduleRoot 'PSMCPClient.psd1'
    $pesterResult = Invoke-Pester `
        -Path (Join-Path $repoRoot 'tests/PSMCPClient.Tests') `
        -PassThru `
        -Output Detailed

    if ($pesterResult.FailedCount -ne 0) {
        throw 'The PowerShell test suite failed.'
    }
}

Get-Item -LiteralPath $moduleRoot
