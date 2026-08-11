using System.Reflection;

namespace PSMCPClient.Loader;

public sealed class CoreHost : IDisposable
{
    private IsolatedAssemblyLoadContext? _loadContext;
    private IMcpCoreFactory? _factory;
    private bool _disposed;

    private CoreHost(
        IsolatedAssemblyLoadContext loadContext,
        IMcpCoreFactory factory)
    {
        _loadContext = loadContext;
        _factory = factory;
        LoadContextWeakReference = new WeakReference(loadContext);
    }

    public IMcpCoreFactory Factory =>
        _factory ?? throw new ObjectDisposedException(nameof(CoreHost));

    public WeakReference LoadContextWeakReference { get; }

    public static CoreHost Load(string coreAssemblyPath)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(coreAssemblyPath);

        string fullPath = Path.GetFullPath(coreAssemblyPath);
        if (!File.Exists(fullPath))
        {
            throw new FileNotFoundException(
                "The PSMCPClient core assembly was not found.",
                fullPath);
        }

        IsolatedAssemblyLoadContext loadContext = new(fullPath);

        try
        {
            Assembly assembly = loadContext.LoadFromAssemblyPath(fullPath);
            // The concrete factory lives only in the collectible context.
            // Reflection avoids a loader reference to the isolated core while
            // the shared abstractions interface provides the typed boundary.
            Type factoryType = assembly.GetType(
                "PSMCPClient.Core.CoreFactory",
                throwOnError: true)!;

            if (Activator.CreateInstance(factoryType) is not IMcpCoreFactory factory)
            {
                throw new InvalidOperationException(
                    "The isolated core factory does not implement the shared contract.");
            }

            return new CoreHost(loadContext, factory);
        }
        catch
        {
            loadContext.Unload();
            throw;
        }
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        _factory = null;

        IsolatedAssemblyLoadContext? loadContext = _loadContext;
        _loadContext = null;
        loadContext?.Unload();
    }
}
