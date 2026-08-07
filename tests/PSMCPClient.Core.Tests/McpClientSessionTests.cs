using PSMCPClient.Core;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;

namespace PSMCPClient.Core.Tests;

public sealed class McpClientSessionTests
{
    [Fact]
    public async Task CreateAsyncConnectsToStdioAndDiscoversTools()
    {
        string serverAssembly = FindTestServerAssembly();
        CoreFactory factory = new();

        McpSessionOptions options = new()
        {
            Name = "test-stdio",
            Transport = McpTransportKind.Stdio,
            Command = "dotnet",
            Arguments = [serverAssembly, "stdio"],
            InheritEnvironment = false,
            ConnectionTimeout = TimeSpan.FromSeconds(15),
            ShutdownTimeout = TimeSpan.FromSeconds(5),
        };

        await using IMcpClientSession session =
            await factory.CreateSessionAsync(options, CancellationToken.None);

        Assert.Equal(McpSessionState.Ready, session.State);
        Assert.Equal("PSMCPClient.TestServer", session.ServerInfo?.Name);
        Assert.Equal(
            McpFingerprintAlgorithms.Current,
            session.FingerprintAlgorithm);
        Assert.NotEmpty(session.CatalogFingerprint);
        Assert.Contains(session.Tools, tool => tool.Name == "echo");
        Assert.Contains(session.Tools, tool => tool.Name == "add_numbers");
    }

    [Fact]
    public async Task InvokeAsyncValidatesAndCallsTool()
    {
        CoreFactory factory = new();
        await using IMcpClientSession session =
            await factory.CreateSessionAsync(
                CreateStdioOptions("invoke-test"),
                CancellationToken.None);

        McpInvocationResult result = await session.InvokeAsync(
            new McpInvocationRequest(
                "echo",
                new Dictionary<string, object?>
                {
                    ["message"] = "hello",
                },
                TimeSpan.FromSeconds(15)),
            progress: null,
            CancellationToken.None);

        Assert.False(result.IsError);
        Assert.Contains(
            result.Content,
            content => content.Kind == McpContentKind.Text &&
                       content.Text == "hello");
    }

    [Fact]
    public async Task InvokeAsyncRejectsArgumentsThatFailSchema()
    {
        CoreFactory factory = new();
        await using IMcpClientSession session =
            await factory.CreateSessionAsync(
                CreateStdioOptions("validation-test"),
                CancellationToken.None);

        ArgumentException exception = await Assert.ThrowsAsync<ArgumentException>(
            async () => await session.InvokeAsync(
                new McpInvocationRequest(
                    "echo",
                    new Dictionary<string, object?>(),
                    TimeSpan.FromSeconds(15)),
                progress: null,
                CancellationToken.None));

        Assert.Contains("JSON Schema validation", exception.Message);
    }

    [Fact]
    public async Task InvokeAsyncReportsProgressAndHonorsCancellation()
    {
        CoreFactory factory = new();
        await using IMcpClientSession session =
            await factory.CreateSessionAsync(
                CreateStdioOptions("progress-test"),
                CancellationToken.None);
        List<McpProgress> progressValues = [];
        InlineProgress progress = new(progressValues);

        McpInvocationResult result = await session.InvokeAsync(
            new McpInvocationRequest(
                "delayed_echo",
                new Dictionary<string, object?>
                {
                    ["message"] = "done",
                    ["delayMilliseconds"] = 10,
                },
                TimeSpan.FromSeconds(15)),
            progress,
            CancellationToken.None);

        Assert.False(result.IsError);
        Assert.Contains(progressValues, value => value.Message == "Waiting");
        Assert.Contains(progressValues, value => value.Message == "Complete");

        Assert.True(session.Tools.Single(
            tool => tool.Name == "task_echo").SupportsTaskExecution);
        Assert.Equal(
            McpToolTaskSupport.Required,
            session.Tools.Single(
                tool => tool.Name == "task_echo").TaskSupport);
        McpInvocationResult taskResult = await session.InvokeAsync(
            new McpInvocationRequest(
                "task_echo",
                new Dictionary<string, object?>
                {
                    ["message"] = "task done",
                    ["delayMilliseconds"] = 10,
                },
                TimeSpan.FromSeconds(15)),
            progress: null,
            CancellationToken.None);
        Assert.Equal("task done", Assert.Single(taskResult.Content).Text);

        await session.InvokeAsync(
            new McpInvocationRequest(
                "notify_tools_changed",
                new Dictionary<string, object?>
                {
                    ["message"] = "notified",
                },
                TimeSpan.FromSeconds(15)),
            progress: null,
            CancellationToken.None);
        for (int attempt = 0;
             attempt < 50 && session.State != McpSessionState.Stale;
             attempt++)
        {
            await Task.Delay(20);
        }
        Assert.Equal(McpSessionState.Stale, session.State);
        await session.RefreshToolsAsync(CancellationToken.None);
        Assert.Equal(McpSessionState.Ready, session.State);

        using CancellationTokenSource cancellation =
            new(TimeSpan.FromMilliseconds(100));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            async () => await session.InvokeAsync(
                new McpInvocationRequest(
                    "delayed_echo",
                    new Dictionary<string, object?>
                    {
                        ["message"] = "cancelled",
                        ["delayMilliseconds"] = 5000,
                    },
                    TimeSpan.FromSeconds(15)),
                progress: null,
                cancellation.Token));

        using CancellationTokenSource taskCancellation =
            new(TimeSpan.FromMilliseconds(100));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            async () => await session.InvokeAsync(
                new McpInvocationRequest(
                    "task_echo",
                    new Dictionary<string, object?>
                    {
                        ["message"] = "cancelled task",
                        ["delayMilliseconds"] = 5000,
                    },
                    TimeSpan.FromSeconds(15)),
                progress: null,
                taskCancellation.Token));
    }

    [Fact]
    public async Task CreateAsyncConnectsToStreamableHttpAndDiscoversTools()
    {
        await using TestHttpServer server = await TestHttpServer.StartAsync(
            FindTestServerAssembly());
        CoreFactory factory = new();

        McpSessionOptions options = new()
        {
            Name = "test-http",
            Transport = McpTransportKind.StreamableHttp,
            Endpoint = new Uri(server.BaseAddress, "mcp"),
            ConnectionTimeout = TimeSpan.FromSeconds(15),
        };

        await using IMcpClientSession session =
            await factory.CreateSessionAsync(options, CancellationToken.None);

        Assert.Equal(McpSessionState.Ready, session.State);
        Assert.Equal("PSMCPClient.TestServer", session.ServerInfo?.Name);
        Assert.Contains(session.Tools, tool => tool.Name == "echo");
    }

    [Fact]
    public async Task CreateAsyncReportsConnectionTimeout()
    {
        CoreFactory factory = new();
        McpSessionOptions options = new()
        {
            Name = "timeout-server",
            Transport = McpTransportKind.Stdio,
            Command = "dotnet",
            Arguments = [FindTestServerAssembly(), "silent"],
            ConnectionTimeout = TimeSpan.FromMilliseconds(100),
            ShutdownTimeout = TimeSpan.FromMilliseconds(100),
        };

        TimeoutException exception = await Assert.ThrowsAsync<TimeoutException>(
            async () => await factory.CreateSessionAsync(
                options,
                CancellationToken.None));

        Assert.Contains("timeout-server", exception.Message);
        Assert.Contains("timed out", exception.Message);
    }

    [Theory]
    [InlineData(McpTransportKind.Stdio)]
    [InlineData(McpTransportKind.StreamableHttp)]
    public async Task CreateAsyncRejectsMissingTransportEndpoint(
        McpTransportKind transport)
    {
        CoreFactory factory = new();
        McpSessionOptions options = new()
        {
            Name = "invalid",
            Transport = transport,
        };

        await Assert.ThrowsAsync<ArgumentException>(
            async () => await factory.CreateSessionAsync(
                options,
                CancellationToken.None));
    }

    private static string FindTestServerAssembly()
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
            "tests",
            "PSMCPClient.TestServer",
            "bin",
            configuration,
            "net10.0",
            "PSMCPClient.TestServer.dll");
    }

    private static McpSessionOptions CreateStdioOptions(string name)
    {
        return new McpSessionOptions
        {
            Name = name,
            Transport = McpTransportKind.Stdio,
            Command = "dotnet",
            Arguments = [FindTestServerAssembly(), "stdio"],
            InheritEnvironment = false,
            ConnectionTimeout = TimeSpan.FromSeconds(15),
            ShutdownTimeout = TimeSpan.FromSeconds(5),
        };
    }

    private sealed class InlineProgress(List<McpProgress> values)
        : IProgress<McpProgress>
    {
        public void Report(McpProgress value)
        {
            values.Add(value);
        }
    }

    private sealed class TestHttpServer : IAsyncDisposable
    {
        private readonly Process _process;

        private TestHttpServer(Process process, Uri baseAddress)
        {
            _process = process;
            BaseAddress = baseAddress;
        }

        public Uri BaseAddress { get; }

        public static async Task<TestHttpServer> StartAsync(
            string serverAssembly)
        {
            int port = GetFreeTcpPort();
            Uri baseAddress = new($"http://127.0.0.1:{port}/");
            ProcessStartInfo startInfo = new()
            {
                FileName = "dotnet",
                UseShellExecute = false,
                RedirectStandardError = true,
                RedirectStandardOutput = true,
                CreateNoWindow = true,
            };
            startInfo.ArgumentList.Add(serverAssembly);
            startInfo.ArgumentList.Add("http");
            startInfo.ArgumentList.Add("--urls");
            startInfo.ArgumentList.Add(baseAddress.ToString());

            Process process = Process.Start(startInfo)
                ?? throw new InvalidOperationException(
                    "Failed to start the HTTP MCP test server.");

            process.BeginErrorReadLine();
            process.BeginOutputReadLine();

            try
            {
                using HttpClient httpClient = new();
                using CancellationTokenSource timeout =
                    new(TimeSpan.FromSeconds(15));

                while (true)
                {
                    process.Refresh();
                    if (process.HasExited)
                    {
                        throw new InvalidOperationException(
                            $"The HTTP MCP test server exited with code {process.ExitCode}.");
                    }

                    try
                    {
                        using HttpResponseMessage response = await httpClient
                            .GetAsync(baseAddress, timeout.Token);
                        break;
                    }
                    catch (HttpRequestException)
                    {
                        await Task.Delay(50, timeout.Token);
                    }
                }

                return new TestHttpServer(process, baseAddress);
            }
            catch
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                    await process.WaitForExitAsync();
                }

                process.Dispose();
                throw;
            }
        }

        public async ValueTask DisposeAsync()
        {
            if (!_process.HasExited)
            {
                _process.Kill(entireProcessTree: true);
                await _process.WaitForExitAsync();
            }

            _process.Dispose();
        }

        private static int GetFreeTcpPort()
        {
            TcpListener listener = new(IPAddress.Loopback, 0);
            listener.Start();
            try
            {
                return ((IPEndPoint)listener.LocalEndpoint).Port;
            }
            finally
            {
                listener.Stop();
            }
        }
    }
}
