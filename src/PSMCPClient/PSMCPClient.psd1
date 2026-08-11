@{
    RootModule = 'PSMCPClient.psm1'
    ModuleVersion = '0.1.0'
    GUID = 'bc05bb5d-985d-4a1d-954c-76f08bddca6a'
    Author = 'Dwayne Need'
    CompanyName = 'Community'
    Copyright = '(c) 2026 Dwayne Need. All rights reserved.'
    Description = 'Invoke MCP tools directly or project them as typed PowerShell functions.'
    PowerShellVersion = '7.6'
    CompatiblePSEditions = @('Core')
    RequiredAssemblies = @(
        'PSMCPClient.Abstractions.dll'
    )
    NestedModules = @('PSMCPClient.Loader.dll')
    FunctionsToExport = @(
        'Connect-McpServer'
        'Disconnect-McpServer'
        'Export-McpToolCatalog'
        'Get-McpServer'
        'Get-McpServerModule'
        'Import-McpServerModule'
        'Invoke-McpTool'
        'Restart-McpServer'
        'Update-McpServer'
        'Update-McpServerModule'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    PrivateData = @{
        PSData = @{
            Tags = @('MCP', 'ModelContextProtocol', 'PowerShell')
            LicenseUri = 'https://github.com/DwayneNeed/PSMCPClient/blob/main/LICENSE'
            ProjectUri = 'https://github.com/DwayneNeed/PSMCPClient'
        }
    }
}
