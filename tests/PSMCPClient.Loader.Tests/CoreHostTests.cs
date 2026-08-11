using PSMCPClient.Loader;
using System.Runtime.Loader;

namespace PSMCPClient.Loader.Tests;

public sealed class CoreHostTests
{
    [Fact]
    public void LoadCreatesFactoryInCollectibleContext()
    {
        string coreAssemblyPath = FindCoreAssembly();

        using CoreHost host = CoreHost.Load(coreAssemblyPath);
        CoreRuntimeInfo runtimeInfo = host.Factory.GetRuntimeInfo();

        Assert.True(runtimeInfo.IsCollectible);
        Assert.StartsWith("PSMCPClient-", runtimeInfo.LoadContextName);
        Assert.Contains("JsonSchema.Net", runtimeInfo.DependencyVersions.Keys);
        Assert.Contains("ModelContextProtocol.Core", runtimeInfo.DependencyVersions.Keys);
        Assert.DoesNotContain(
            AssemblyLoadContext.Default.Assemblies,
            assembly => string.Equals(
                assembly.GetName().Name,
                "ModelContextProtocol.Core",
                StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public void DisposeReleasesCollectibleContext()
    {
        WeakReference loadContextReference = LoadAndDisposeCore();

        for (int attempt = 0;
             attempt < 10 && loadContextReference.IsAlive;
             attempt++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            GC.Collect();
        }

        Assert.False(loadContextReference.IsAlive);
    }

    private static string FindCoreAssembly()
    {
        DirectoryInfo? directory = new(AppContext.BaseDirectory);

        while (directory is not null &&
               !File.Exists(Path.Combine(directory.FullName, "PSMCPClient.slnx")))
        {
            directory = directory.Parent;
        }

        if (directory is null)
        {
            throw new InvalidOperationException("Could not locate the repository root.");
        }

        string configuration = AppContext.BaseDirectory.Contains(
            $"{Path.DirectorySeparatorChar}Release{Path.DirectorySeparatorChar}",
            StringComparison.OrdinalIgnoreCase)
                ? "Release"
                : "Debug";

        return Path.Combine(
            directory.FullName,
            "src",
            "PSMCPClient.Core",
            "bin",
            configuration,
            "net10.0",
            "PSMCPClient.Core.dll");
    }

    private static WeakReference LoadAndDisposeCore()
    {
        using CoreHost host = CoreHost.Load(FindCoreAssembly());
        _ = host.Factory.GetRuntimeInfo();
        return host.LoadContextWeakReference;
    }
}
