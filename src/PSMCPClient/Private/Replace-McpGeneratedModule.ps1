function Replace-McpGeneratedModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [psobject] $Projection,

        [Parameter(Mandatory)]
        [PSMCPClient.McpSessionSnapshot] $Session
    )

    $currentModule = $Projection.Module
    if ($null -eq $currentModule -or
        $null -eq (Get-Module |
            Where-Object { $_ -eq $currentModule })) {
        throw [System.InvalidOperationException]::new(
            "The generated module '$($Projection.Name)' is not loaded.")
    }

    $replacementModule = New-McpGeneratedModule `
        -Name $Projection.Name `
        -Session $Session `
        -Prefix $Projection.Prefix `
        -RequestTimeoutSeconds $Projection.RequestTimeoutSeconds `
        -ReplacingModule $currentModule `
        -DeferImport

    $currentExportedNames = @($currentModule.ExportedFunctions.Keys)

    try {
        Remove-Module $currentModule -Force -ErrorAction Stop
        # The functions were imported globally. Remove any commands PowerShell
        # leaves behind before importing the replacement with the same names.
        foreach ($exportedName in $currentExportedNames) {
            Remove-Item `
                -LiteralPath "Function:\global:$exportedName" `
                -Force `
                -ErrorAction SilentlyContinue
        }

        try {
            Import-Module $replacementModule -Global -Force -ErrorAction Stop
            $importedReplacement = Get-Module -Name $Projection.Name |
                Select-Object -Last 1
            if ($null -eq $importedReplacement) {
                throw [System.InvalidOperationException]::new(
                    "Replacement module '$($Projection.Name)' was not loaded.")
            }
            Register-McpGeneratedModuleProjection `
                -Module $importedReplacement `
                -Session $Session `
                -Prefix $Projection.Prefix `
                -RequestTimeoutSeconds $Projection.RequestTimeoutSeconds
        }
        catch {
            # Replacement is transactional from the caller's perspective:
            # restore the previous module if generation or import fails.
            $replacementFailure = $_
            $partiallyImportedReplacement =
                Get-Module -Name $Projection.Name |
                    Select-Object -Last 1
            if ($null -ne $partiallyImportedReplacement) {
                Remove-Module `
                    $partiallyImportedReplacement `
                    -Force `
                    -ErrorAction SilentlyContinue
            }

            Import-Module $currentModule -Global -Force -ErrorAction Stop
            $restoredModule = Get-Module -Name $Projection.Name |
                Select-Object -Last 1
            $Projection.Module = $restoredModule
            $script:GeneratedModules[$Projection.Name] = $Projection
            throw $replacementFailure
        }
    }
    catch {
        if ($null -ne (Get-Module -Name $Projection.Name) -and
            -not $script:GeneratedModules.ContainsKey($Projection.Name)) {
            $script:GeneratedModules[$Projection.Name] = $Projection
        }
        throw
    }

    $replacementModule
}
