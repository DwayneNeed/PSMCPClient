using System.Reflection;
using System.Runtime.Loader;

namespace PSMCPClient.Loader;

internal sealed class IsolatedAssemblyLoadContext : AssemblyLoadContext
{
    private static readonly string ContractAssemblyName =
        typeof(IMcpCoreFactory).Assembly.GetName().Name!;

    private readonly AssemblyDependencyResolver _resolver;

    public IsolatedAssemblyLoadContext(string mainAssemblyPath)
        : base($"PSMCPClient-{Guid.NewGuid():N}", isCollectible: true)
    {
        _resolver = new AssemblyDependencyResolver(mainAssemblyPath);
    }

    protected override Assembly? Load(AssemblyName assemblyName)
    {
        // Type identity must come from the default context for casts through
        // IMcpCoreFactory and the neutral DTOs to work across load contexts.
        if (string.Equals(
            assemblyName.Name,
            ContractAssemblyName,
            StringComparison.OrdinalIgnoreCase))
        {
            return Default.LoadFromAssemblyName(assemblyName);
        }

        string? assemblyPath = _resolver.ResolveAssemblyToPath(assemblyName);
        return assemblyPath is null ? null : LoadFromAssemblyPath(assemblyPath);
    }

    protected override nint LoadUnmanagedDll(string unmanagedDllName)
    {
        string? libraryPath = _resolver.ResolveUnmanagedDllToPath(unmanagedDllName);
        return libraryPath is null ? 0 : LoadUnmanagedDllFromPath(libraryPath);
    }
}
