namespace PSMCPClient;

// These contracts must stay dependency-neutral. The loader shares this assembly
// with the collectible core load context so objects can cross that boundary
// without loading the MCP SDK into PowerShell's default context.
public interface IMcpCoreFactory
{
    CoreRuntimeInfo GetRuntimeInfo();

    ValueTask<IMcpClientSession> CreateSessionAsync(
        McpSessionOptions options,
        CancellationToken cancellationToken);
}

public interface IMcpClientSession : IAsyncDisposable
{
    string Id { get; }

    McpSessionState State { get; }

    McpServerInfo? ServerInfo { get; }

    string FingerprintAlgorithm { get; }

    string CatalogFingerprint { get; }

    IReadOnlyList<McpToolDescriptor> Tools { get; }

    ValueTask<McpInvocationResult> InvokeAsync(
        McpInvocationRequest request,
        IProgress<McpProgress>? progress,
        CancellationToken cancellationToken);

    ValueTask<IReadOnlyList<McpToolDescriptor>> RefreshToolsAsync(
        CancellationToken cancellationToken);
}
