$privatePath = Join-Path -Path $PSScriptRoot -ChildPath 'Private'
$publicPath = Join-Path -Path $PSScriptRoot -ChildPath 'Public'

Get-ChildItem -LiteralPath $privatePath -Filter '*.ps1' |
    Sort-Object -Property Name |
    ForEach-Object {
        . $_.FullName
    }

Get-ChildItem -LiteralPath $publicPath -Filter '*.ps1' |
    Sort-Object -Property Name |
    ForEach-Object {
        . $_.FullName
    }

Export-ModuleMember -Function @(
    'Build-McpAdapterModule'
    'New-McpAdapterProject'
    'Test-McpAdapterContract'
    'Test-McpAdapterSpecification'
)
