using PSMCPClient.Loader;

namespace PSMCPClient.Loader.Tests;

public sealed class McpSessionRegistryTests
{
    [Fact]
    public void CreateGetAndRemoveManageStdioSession()
    {
        using CoreHost host = CoreHost.Load(FindCoreAssembly());
        using McpSessionRegistry registry = new(host.Factory);

        McpSessionSnapshot created = registry.Create(new McpSessionOptions
        {
            Name = "registry-test",
            Transport = McpTransportKind.Stdio,
            Command = "dotnet",
            Arguments = [FindTestServerAssembly(), "stdio"],
            InheritEnvironment = false,
            ConnectionTimeout = TimeSpan.FromSeconds(15),
        });

        Assert.Equal(McpSessionState.Ready, created.State);
        Assert.Equal(
            McpFingerprintAlgorithms.Current,
            created.FingerprintAlgorithm);
        Assert.NotEmpty(created.CatalogFingerprint);
        Assert.Contains(created.Tools, tool => tool.Name == "echo");
        Assert.Single(registry.Get("registry-test"));
        Assert.True(registry.Remove("registry-test"));
        Assert.Empty(registry.Get());
    }

    private static string FindCoreAssembly()
    {
        return Path.Combine(
            FindRepositoryRoot(),
            "src",
            "PSMCPClient.Core",
            "bin",
            GetConfiguration(),
            "net10.0",
            "PSMCPClient.Core.dll");
    }

    private static string FindTestServerAssembly()
    {
        return Path.Combine(
            FindRepositoryRoot(),
            "tests",
            "PSMCPClient.TestServer",
            "bin",
            GetConfiguration(),
            "net10.0",
            "PSMCPClient.TestServer.dll");
    }

    private static string FindRepositoryRoot()
    {
        DirectoryInfo? directory = new(AppContext.BaseDirectory);

        while (directory is not null &&
               !File.Exists(Path.Combine(directory.FullName, "PSMCPClient.slnx")))
        {
            directory = directory.Parent;
        }

        return directory?.FullName
            ?? throw new InvalidOperationException(
                "Could not locate the repository root.");
    }

    private static string GetConfiguration()
    {
        return AppContext.BaseDirectory.Contains(
            $"{Path.DirectorySeparatorChar}Release{Path.DirectorySeparatorChar}",
            StringComparison.OrdinalIgnoreCase)
                ? "Release"
                : "Debug";
    }
}
