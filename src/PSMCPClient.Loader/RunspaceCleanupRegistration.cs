using System.Diagnostics;
using System.Management.Automation.Runspaces;

namespace PSMCPClient.Loader;

public sealed class RunspaceCleanupRegistration : IDisposable
{
    private readonly Runspace _runspace;
    private McpSessionRegistry? _registry;
    private CoreHost? _coreHost;
    private int _disposed;
    private int _resourcesDisposed;

    public RunspaceCleanupRegistration(
        Runspace runspace,
        McpSessionRegistry registry,
        CoreHost coreHost)
    {
        ArgumentNullException.ThrowIfNull(runspace);
        ArgumentNullException.ThrowIfNull(registry);
        ArgumentNullException.ThrowIfNull(coreHost);

        _runspace = runspace;
        _registry = registry;
        _coreHost = coreHost;
        _runspace.StateChanged += OnRunspaceStateChanged;
    }

    public Exception? CleanupException { get; private set; }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
        {
            return;
        }

        // Explicit module removal disposes the registry itself. This object is
        // only the fallback for hosts that tear down a runspace without running
        // the module's normal OnRemove path.
        _runspace.StateChanged -= OnRunspaceStateChanged;
    }

    private void OnRunspaceStateChanged(
        object? sender,
        RunspaceStateEventArgs eventArgs)
    {
        if (eventArgs.RunspaceStateInfo.State is not
            (RunspaceState.Closing or RunspaceState.Closed or
             RunspaceState.Broken))
        {
            return;
        }

        try
        {
            DisposeResources();
        }
        catch (Exception exception)
        {
            CleanupException = exception;
            Trace.TraceError(
                "PSMCPClient runspace cleanup failed: {0}",
                exception);
        }
        finally
        {
            Dispose();
        }
    }

    private void DisposeResources()
    {
        // Runspace state notifications can race; only one callback may own the
        // registry and collectible load-context teardown.
        if (Interlocked.Exchange(ref _resourcesDisposed, 1) != 0)
        {
            return;
        }

        McpSessionRegistry? registry =
            Interlocked.Exchange(ref _registry, null);
        CoreHost? coreHost = Interlocked.Exchange(ref _coreHost, null);

        try
        {
            registry?.Dispose();
        }
        finally
        {
            coreHost?.Dispose();
        }
    }
}
