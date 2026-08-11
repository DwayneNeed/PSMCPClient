using System.Runtime.Loader;
using PSMCPClient.Core;

namespace PSMCPClient.Core.Tests;

public sealed class CoreFactoryTests
{
    [Fact]
    public void GetRuntimeInfoReportsCurrentLoadContext()
    {
        CoreFactory factory = new();

        CoreRuntimeInfo runtimeInfo = factory.GetRuntimeInfo();

        Assert.Equal("PSMCPClient.Core", runtimeInfo.AssemblyName);
        Assert.Equal(
            AssemblyLoadContext.GetLoadContext(typeof(CoreFactory).Assembly)?.Name ?? "Default",
            runtimeInfo.LoadContextName);
    }
}
