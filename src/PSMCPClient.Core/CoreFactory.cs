using System.Reflection;
using System.Runtime.Loader;
using Json.Schema;
using ModelContextProtocol.Client;

namespace PSMCPClient.Core;

public sealed class CoreFactory : IMcpCoreFactory
{
    public CoreRuntimeInfo GetRuntimeInfo()
    {
        Assembly assembly = typeof(CoreFactory).Assembly;
        AssemblyLoadContext? loadContext = AssemblyLoadContext.GetLoadContext(assembly);
        Assembly jsonSchemaAssembly = typeof(JsonSchema).Assembly;
        Assembly mcpAssembly = typeof(McpClient).Assembly;

        return new CoreRuntimeInfo(
            assembly.GetName().Name ?? "PSMCPClient.Core",
            assembly.GetName().Version?.ToString() ?? "0.0.0.0",
            loadContext?.Name ?? "Default",
            loadContext?.IsCollectible ?? false,
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                [jsonSchemaAssembly.GetName().Name!] =
                    jsonSchemaAssembly.GetName().Version?.ToString() ?? "0.0.0.0",
                [mcpAssembly.GetName().Name!] =
                    mcpAssembly.GetName().Version?.ToString() ?? "0.0.0.0",
            });
    }

    public ValueTask<IMcpClientSession> CreateSessionAsync(
        McpSessionOptions options,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(options);
        cancellationToken.ThrowIfCancellationRequested();

        return McpClientSession.CreateAsync(options, cancellationToken);
    }
}
