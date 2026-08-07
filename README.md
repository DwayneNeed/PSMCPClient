# PSMCPClient

PSMCPClient is a PowerShell 7.6 module for connecting to Model Context
Protocol servers. It supports two complementary invocation models:

- Invoke tools directly by their original MCP names.
- Project a connected server's tool catalog into an in-memory PowerShell
  module containing strongly typed advanced functions.

The module reads each tool's JSON Schema, maps its root properties to
PowerShell parameters, performs complete recursive validation, and forwards
calls to the live MCP session.

## Requirements

- PowerShell 7.6 or later on Windows, Linux, or macOS
- .NET 10 SDK to build from source
- An MCP server using stdio or Streamable HTTP

The packaged module loads the MCP SDK, JSON Schema implementation, and their
dependencies in a collectible private .NET load context so they do not alter
PowerShell's default dependency graph.

## Build

```powershell
./build.ps1 -Configuration Release -Test
Import-Module ./artifacts/PSMCPClient/PSMCPClient.psd1
```

The test switch requires Pester 5. The staged
`artifacts/PSMCPClient` and `artifacts/PSMCPClient.AdapterGenerator`
directories are PowerShell Gallery-compatible.

## Connect and invoke directly

Connect to a stdio server:

```powershell
Connect-McpServer `
    -Name LocalTools `
    -Command node `
    -ArgumentList ./server.js
```

Inspect the server and invoke a tool by its original case-sensitive MCP name:

```powershell
Get-McpServer LocalTools

Invoke-McpTool `
    -Server LocalTools `
    -ToolName some_tool `
    -Arguments @{
        requiredText = 'value'
        optionalCount = 3
    }
```

`-Raw` returns the complete neutral `McpInvocationResult`. Without `-Raw`,
structured content becomes PowerShell objects, one text content item becomes a
string, and other content is returned as typed records.

## Generate typed PowerShell functions

Dynamic modules are non-owning projections over an existing connection:

```powershell
Import-McpServerModule `
    -Server LocalTools `
    -Name LocalTools.Commands `
    -Prefix Local

Get-Command -Module LocalTools.Commands
Get-Help Invoke-LocalSomeTool -Full
Invoke-LocalSomeTool -RequiredText 'value' -OptionalCount 3
```

Removing a generated module removes only its commands:

```powershell
Remove-Module LocalTools.Commands
Get-McpServer LocalTools       # The connection remains ready.
```

Disconnect after removing all projections:

```powershell
Disconnect-McpServer LocalTools
```

## Streamable HTTP

```powershell
$token = Read-Host 'Access token' -AsSecureString

Connect-McpServer `
    -Name RemoteTools `
    -Uri https://example.test/mcp `
    -Headers @{ 'X-Tenant' = 'example' } `
    -AccessToken $token

Invoke-McpTool `
    -Server RemoteTools `
    -ToolName some_tool `
    -Arguments @{ requiredText = 'value' }
```

`-AccessToken` sends a bearer token. It cannot be combined with an explicit
`Authorization` header.

## Generated parameter behavior

- Root schema properties become typed PowerShell parameters.
- Required properties become mandatory parameters.
- Compatible string enums use `ValidateSet`.
- Nested objects accept hashtables, dictionaries, or `PSCustomObject` values
  and are recursively validated.
- Open object schemas expose `-AdditionalArguments`.
- Omitted optional values are not transmitted.
- Explicitly bound `$null` remains distinct from omission.
- Every generated function supports `-Raw`.

Complex, union, and conditional schemas use safe PowerShell types such as
`[object]` while retaining complete JSON Schema validation before invocation.

## Lifecycle

Named sessions own MCP connections and stdio server processes:

```powershell
Get-McpServer LocalTools
Update-McpServer LocalTools
Restart-McpServer LocalTools
Disconnect-McpServer LocalTools
```

Stateful servers can send `tools/list_changed`. Direct calls warn until
`Update-McpServer` refreshes the catalog. Regenerate a dynamic projection when
its captured catalog differs:

```powershell
Update-McpServer LocalTools
Update-McpServerModule LocalTools.Commands
```

Generated functions carry the fingerprint of the tool contract they were
created from. Invocation stops before transmitting arguments if that contract
has changed. Documentation-only drift produces a warning.

Remove generated modules before unloading PSMCPClient. Removing PSMCPClient,
disposing the owning runspace, or exiting PowerShell disposes registered
sessions. Required MCP Task execution and server-side task cancellation are
handled transparently.

## Catalog export

Export deterministic metadata for static adapter generation or source-control
review:

```powershell
Export-McpToolCatalog `
    -Name LocalTools `
    -Path ./LocalTools.mcp-catalog.json
```

Catalogs contain:

- Server and protocol identity
- Tool and parameter descriptors
- Canonical input/output schemas
- Task support
- Versioned contract, metadata, and catalog fingerprints

Catalogs do not include commands, environment values, HTTP headers, access
tokens, session IDs, or endpoints.

## Generate reusable adapter modules

`PSMCPClient.AdapterGenerator` compiles a reviewed, versioned JSON
specification into a standalone PowerShell module that depends on PSMCPClient:

```powershell
Import-Module ./artifacts/PSMCPClient.AdapterGenerator

Test-McpAdapterSpecification `
    ./examples/SyntheticTeamsAdapter/adapter.json

Build-McpAdapterModule `
    -SpecificationPath ./examples/SyntheticTeamsAdapter/adapter.json `
    -OutputPath ./artifacts/SyntheticTeamsAdapter
```

Specification version 1 supports direct argument mappings, JSON nested inside
MCP text, restricted property/index/wildcard paths, bounded offset pagination,
duplicate suppression, projected output objects, and catalog fingerprint
locks. It cannot contain arbitrary PowerShell.

Generated output includes a manifest, module, catalog lock, README, synthetic
fixtures, and Pester tests. Repeated generation from the same specification and
fixtures is byte-identical.

## Schema and security behavior

- JSON Schema Draft 2020-12 validation is applied recursively.
- External/network `$ref` resolution is rejected.
- Tool, property, and common-parameter collisions are handled deterministically.
- Server descriptions are treated as untrusted data when generating help.
- Unsupported CLR values, cycles, non-string keys, and excessive nesting fail
  with path-qualified errors.
- Credentials are never included in session snapshots or catalogs.

Current non-goals are legacy HTTP+SSE, interactive OAuth, generated runtime
classes, automatic semantic pagination inference, and MCP resources/prompts.
