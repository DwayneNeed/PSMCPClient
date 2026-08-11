@{
    RootModule = 'PSMCPClient.AdapterGenerator.psm1'
    ModuleVersion = '0.1.0'
    GUID = '54657690-c477-4de1-af6a-484fa98bb37e'
    Author = 'Dwayne Need'
    CompanyName = 'Community'
    Copyright = '(c) 2026 Dwayne Need. All rights reserved.'
    Description = 'Generate deterministic PowerShell adapter modules for MCP servers.'
    PowerShellVersion = '7.6'
    CompatiblePSEditions = @('Core')
    FunctionsToExport = @(
        'Build-McpAdapterModule'
        'New-McpAdapterProject'
        'Test-McpAdapterContract'
        'Test-McpAdapterSpecification'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    PrivateData = @{
        PSData = @{
            Tags = @('MCP', 'ModelContextProtocol', 'PowerShell', 'CodeGeneration')
            ProjectUri = 'https://github.com/DwayneNeed/PSMCPClient'
        }
    }
}
