# Synthetic Teams adapter

This credential-free example models the response shape observed from a Teams
search MCP tool:

1. MCP text content contains JSON.
2. The first JSON object contains a `rawResponse` JSON string.
3. Messages are nested under search hit containers.
4. Pagination uses `from`, `size`, and `moreResultsAvailable`.
5. A message repeated across page boundaries is suppressed by `id`.

Build it with:

```powershell
Import-Module ../../src/PSMCPClient.AdapterGenerator
Build-McpAdapterModule ./adapter.json ./out
```
