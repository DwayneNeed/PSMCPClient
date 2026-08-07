using System.ComponentModel;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;

string mode = args.FirstOrDefault() ?? "stdio";
string? processIdPath =
    Environment.GetEnvironmentVariable("PSMCPCLIENT_TEST_PID_PATH");
if (!string.IsNullOrWhiteSpace(processIdPath))
{
    await File.WriteAllTextAsync(
        processIdPath,
        Environment.ProcessId.ToString(
            System.Globalization.CultureInfo.InvariantCulture));
}

if (string.Equals(mode, "stdio", StringComparison.OrdinalIgnoreCase))
{
    HostApplicationBuilder builder = Host.CreateApplicationBuilder(args);
    builder.Services.AddSingleton<IMcpTaskStore>(
        new InMemoryMcpTaskStore(
            pollInterval: TimeSpan.FromMilliseconds(10)));
    builder.Services
        .AddMcpServer(options =>
        {
            options.Capabilities ??= new ServerCapabilities();
            options.Capabilities.Tools ??= new ToolsCapability();
            options.Capabilities.Tools.ListChanged = true;
        })
        .WithStdioServerTransport()
        .WithTools<TestTools>();

    await builder.Build().RunAsync();
    return;
}

if (string.Equals(mode, "silent", StringComparison.OrdinalIgnoreCase))
{
    await Task.Delay(Timeout.InfiniteTimeSpan);
    return;
}

if (string.Equals(mode, "http", StringComparison.OrdinalIgnoreCase))
{
    string? requiredBearerToken = GetOption(args, "--require-bearer");
    string? requiredHeaderValue = GetOption(args, "--require-header");
    string? requiredHeaderName = null;
    if (!string.IsNullOrWhiteSpace(requiredHeaderValue))
    {
        int separatorIndex = requiredHeaderValue.IndexOf('=');
        if (separatorIndex <= 0)
        {
            throw new ArgumentException(
                "--require-header must use the form Name=Value.");
        }

        requiredHeaderName = requiredHeaderValue[..separatorIndex];
        requiredHeaderValue = requiredHeaderValue[(separatorIndex + 1)..];
    }

    WebApplicationBuilder builder = WebApplication.CreateBuilder(args);
    builder.Services.AddSingleton<IMcpTaskStore>(
        new InMemoryMcpTaskStore(
            pollInterval: TimeSpan.FromMilliseconds(10)));
    builder.Services
        .AddMcpServer(options =>
        {
            options.Capabilities ??= new ServerCapabilities();
            options.Capabilities.Tools ??= new ToolsCapability();
            options.Capabilities.Tools.ListChanged = true;
        })
        .WithHttpTransport(options => options.Stateless = false)
        .WithTools<TestTools>();

    WebApplication app = builder.Build();
    app.Use(async (context, next) =>
    {
        if (!string.IsNullOrWhiteSpace(requiredBearerToken) &&
            !string.Equals(
                context.Request.Headers.Authorization,
                $"Bearer {requiredBearerToken}",
                StringComparison.Ordinal))
        {
            context.Response.StatusCode = StatusCodes.Status401Unauthorized;
            return;
        }

        if (!string.IsNullOrWhiteSpace(requiredHeaderName) &&
            !string.Equals(
                context.Request.Headers[requiredHeaderName],
                requiredHeaderValue,
                StringComparison.Ordinal))
        {
            context.Response.StatusCode = StatusCodes.Status401Unauthorized;
            return;
        }

        await next(context);
    });
    app.MapMcp("/mcp");
    await app.RunAsync();
    return;
}

throw new ArgumentException(
    $"Unknown test server mode '{mode}'. Expected 'stdio' or 'http'.");

static string? GetOption(string[] arguments, string name)
{
    for (int index = 0; index < arguments.Length - 1; index++)
    {
        if (string.Equals(arguments[index], name, StringComparison.Ordinal))
        {
            return arguments[index + 1];
        }
    }

    return null;
}

[McpServerToolType]
internal sealed class TestTools
{
    [McpServerTool(Name = "echo")]
    [Description("Returns the supplied message.")]
    public static string Echo(
        [Description("The message to return.")] string message)
    {
        return message;
    }

    [McpServerTool(Name = "add_numbers")]
    [Description("Adds two whole numbers.")]
    public static long AddNumbers(
        [Description("The first number.")] long left,
        [Description("The second number.")] long right)
    {
        return checked(left + right);
    }

    [McpServerTool(Name = "describe_options")]
    [Description("Describes a nested options object.")]
    public static string DescribeOptions(
        [Description("Options to describe.")] TestOptions options)
    {
        return $"{options.Name}:{options.Count}";
    }

    [McpServerTool(Name = "fail_tool")]
    [Description("Returns a tool execution error.")]
    public static string FailTool()
    {
        throw new McpException("Expected test tool failure.");
    }

    [McpServerTool(Name = "delayed_echo")]
    [Description("Returns a message after reporting progress and waiting.")]
    public static async Task<string> DelayedEcho(
        [Description("The message to return.")] string message,
        [Description("Delay in milliseconds.")] int delayMilliseconds,
        IProgress<ProgressNotificationValue> progress,
        CancellationToken cancellationToken)
    {
        progress.Report(new ProgressNotificationValue
        {
            Progress = 0,
            Total = 1,
            Message = "Waiting",
        });
        await Task.Delay(delayMilliseconds, cancellationToken);
        progress.Report(new ProgressNotificationValue
        {
            Progress = 1,
            Total = 1,
            Message = "Complete",
        });
        return message;
    }

    [McpServerTool(Name = "unsafe_help")]
    [Description("Returns text while safely documenting a #> terminator and .PARAMETER directive.")]
    public static string UnsafeHelp(
        [Description("Text containing source-sensitive documentation such as #>.")]
        string text)
    {
        return text;
    }

    [McpServerTool(
        Name = "task_echo",
        TaskSupport = ToolTaskSupport.Required)]
    [Description("Returns a message through required MCP task execution.")]
    public static async Task<string> TaskEcho(
        [Description("The message to return.")] string message,
        [Description("Delay in milliseconds.")] int delayMilliseconds,
        CancellationToken cancellationToken)
    {
        await Task.Delay(delayMilliseconds, cancellationToken);
        return message;
    }

    [McpServerTool(Name = "notify_tools_changed")]
    [Description("Sends a tools/list_changed notification to the client.")]
    public static async Task<string> NotifyToolsChanged(
        [Description("The message to return.")] string message,
        McpServer server,
        CancellationToken cancellationToken)
    {
        await server.SendNotificationAsync(
            NotificationMethods.ToolListChangedNotification,
            cancellationToken);
        return message;
    }
}

internal sealed class TestOptions
{
    [Description("Display name.")]
    public required string Name { get; init; }

    [Description("Item count.")]
    public long Count { get; init; }
}
