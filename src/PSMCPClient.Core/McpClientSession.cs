using ModelContextProtocol.Client;
using ModelContextProtocol.Protocol;
using ModelContextProtocol;
using Json.Schema;
using System.Text.Json;

namespace PSMCPClient.Core;

internal sealed class McpClientSession : IMcpClientSession
{
    private readonly McpClient _client;
    private readonly IAsyncDisposable _toolListChangedRegistration;
    private readonly SemaphoreSlim _lifecycleGate = new(1, 1);
    private IReadOnlyDictionary<string, CompiledTool> _compiledTools;
    private string _catalogFingerprint;
    private int _state = (int)McpSessionState.Ready;

    private McpClientSession(
        McpClient client,
        IAsyncDisposable toolListChangedRegistration,
        McpServerInfo serverInfo,
        IReadOnlyDictionary<string, CompiledTool> compiledTools)
    {
        _client = client;
        _toolListChangedRegistration = toolListChangedRegistration;
        ServerInfo = serverInfo;
        _compiledTools = compiledTools;
        _catalogFingerprint =
            McpContractFingerprint.ComputeCatalogFingerprint(
                serverInfo,
                compiledTools.Values.Select(tool => tool.Descriptor));
        Id = Guid.NewGuid().ToString("N");

        _ = MonitorCompletionAsync();
    }

    public string Id { get; }

    public McpSessionState State =>
        (McpSessionState)Volatile.Read(ref _state);

    public McpServerInfo? ServerInfo { get; }

    public string FingerprintAlgorithm => McpContractFingerprint.Algorithm;

    public string CatalogFingerprint =>
        Volatile.Read(ref _catalogFingerprint);

    public IReadOnlyList<McpToolDescriptor> Tools =>
        Volatile.Read(ref _compiledTools)
            .Values
            .Select(tool => tool.Descriptor)
            .OrderBy(tool => tool.Name, StringComparer.Ordinal)
            .ToArray();

    public static async ValueTask<IMcpClientSession> CreateAsync(
        McpSessionOptions options,
        CancellationToken cancellationToken)
    {
        ValidateOptions(options);

        using CancellationTokenSource connectionCancellation =
            CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        connectionCancellation.CancelAfter(options.ConnectionTimeout);

        IClientTransport transport = CreateTransport(options);
        McpClientOptions clientOptions = new()
        {
            ClientInfo = new Implementation
            {
                Name = "PSMCPClient",
                Title = "PSMCPClient",
                Version = typeof(McpClientSession).Assembly
                    .GetName()
                    .Version?
                    .ToString() ?? "0.1.0",
                Description = "Dynamic PowerShell client for MCP tools.",
            },
            Capabilities = new ClientCapabilities(),
            InitializationTimeout = options.ConnectionTimeout,
        };

        McpClient? client = null;
        IAsyncDisposable? registration = null;

        try
        {
            client = await McpClient.CreateAsync(
                transport,
                clientOptions,
                cancellationToken: connectionCancellation.Token)
                .ConfigureAwait(false);

            if (client.ServerCapabilities.Tools is null)
            {
                throw new InvalidOperationException(
                    "The MCP server did not advertise the tools capability.");
            }

            IList<McpClientTool> tools = await client
                .ListToolsAsync(cancellationToken: connectionCancellation.Token)
                .ConfigureAwait(false);

            McpClientSession? session = null;
            registration = client.RegisterNotificationHandler(
                NotificationMethods.ToolListChangedNotification,
                (_, _) =>
                {
                    // The SDK may raise notifications after registration but
                    // before construction has assigned the session closure.
                    session?.MarkStale();
                    return ValueTask.CompletedTask;
                });

            McpServerInfo serverInfo = CreateServerInfo(client);
            IReadOnlyDictionary<string, CompiledTool> compiledTools =
                CompileTools(tools);

            session = new McpClientSession(
                client,
                registration,
                serverInfo,
                compiledTools);

            client = null;
            registration = null;
            return session;
        }
        catch (OperationCanceledException exception)
            when (connectionCancellation.IsCancellationRequested &&
                  !cancellationToken.IsCancellationRequested)
        {
            throw new TimeoutException(
                $"Connecting to MCP server '{options.Name}' timed out after " +
                $"{options.ConnectionTimeout.TotalSeconds:g} seconds.",
                exception);
        }
        finally
        {
            if (registration is not null)
            {
                await registration.DisposeAsync().ConfigureAwait(false);
            }

            if (client is not null)
            {
                await client.DisposeAsync().ConfigureAwait(false);
            }
        }
    }

    public async ValueTask<McpInvocationResult> InvokeAsync(
        McpInvocationRequest request,
        IProgress<McpProgress>? progress,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        cancellationToken.ThrowIfCancellationRequested();
        ThrowIfUnavailable();

        if (!Volatile.Read(ref _compiledTools).TryGetValue(
            request.ToolName,
            out CompiledTool? tool))
        {
            throw new KeyNotFoundException(
                $"The MCP server does not expose a tool named '{request.ToolName}'.");
        }

        JsonElement argumentsElement =
            JsonSerializer.SerializeToElement(request.Arguments);
        ValidateInstance(
            tool.InputSchema,
            argumentsElement,
            request.ToolName,
            isOutput: false);

        using CancellationTokenSource invocationCancellation =
            CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        invocationCancellation.CancelAfter(request.Timeout);

        IProgress<ProgressNotificationValue>? sdkProgress =
            progress is null ? null : new ProgressAdapter(progress);

        CallToolResult result;
        if (tool.ClientTool.ProtocolTool.Execution?.TaskSupport is
            ToolTaskSupport.Required)
        {
            if (_client.ServerCapabilities.Tasks?.Requests?.Tools?.Call is null)
            {
                throw new NotSupportedException(
                    $"Tool '{request.ToolName}' requires MCP task execution, " +
                    "but the server did not advertise task-augmented tool calls.");
            }

            McpTask task = await _client
                .CallToolAsTaskAsync(
                    request.ToolName,
                    request.Arguments,
                    new McpTaskMetadata(),
                    sdkProgress,
                    cancellationToken: invocationCancellation.Token)
                .ConfigureAwait(false);

            try
            {
                JsonElement taskResult = await _client
                    .GetTaskResultAsync(
                        task.TaskId,
                        cancellationToken: invocationCancellation.Token)
                    .ConfigureAwait(false);
                result = taskResult.Deserialize<CallToolResult>(
                    McpJsonUtilities.DefaultOptions)
                    ?? throw new InvalidDataException(
                        $"Task '{task.TaskId}' returned an empty tool result.");
            }
            catch (OperationCanceledException cancellationException)
            {
                // Server-side task cancellation is best effort. Preserve the
                // original local timeout/stop exception even if cleanup fails.
                try
                {
                    using CancellationTokenSource cancelTimeout =
                        new(TimeSpan.FromSeconds(5));
                    await _client
                        .CancelTaskAsync(
                            task.TaskId,
                            cancellationToken: cancelTimeout.Token)
                        .ConfigureAwait(false);
                }
                catch (Exception cancellationFailure)
                {
                    cancellationException.Data[
                        "McpTaskCancellationFailure"] = cancellationFailure;
                    System.Diagnostics.Trace.TraceWarning(
                        "MCP task '{0}' was cancelled locally, but server-side " +
                        "task cancellation failed: {1}",
                        task.TaskId,
                        cancellationFailure);
                }

                throw;
            }
        }
        else
        {
            result = await tool.ClientTool
                .CallAsync(
                    request.Arguments,
                    sdkProgress,
                    cancellationToken: invocationCancellation.Token)
                .ConfigureAwait(false);
        }

        object? structuredContent = null;
        if (result.StructuredContent is JsonElement structuredElement)
        {
            if (tool.OutputSchema is not null)
            {
                ValidateInstance(
                    tool.OutputSchema,
                    structuredElement,
                    request.ToolName,
                    isOutput: true);
            }

            structuredContent = ConvertJsonElement(structuredElement);
        }

        McpContent[] content = result.Content
            .Select(ConvertContent)
            .ToArray();
        IReadOnlyDictionary<string, object?> metadata =
            result.Meta is null
                ? new Dictionary<string, object?>()
                : (IReadOnlyDictionary<string, object?>)
                    ConvertJsonElement(
                        JsonSerializer.SerializeToElement(result.Meta))!;

        return new McpInvocationResult(
            content,
            structuredContent,
            result.IsError is true,
            metadata);
    }

    public async ValueTask<IReadOnlyList<McpToolDescriptor>> RefreshToolsAsync(
        CancellationToken cancellationToken)
    {
        ThrowIfUnavailable();

        await _lifecycleGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            ThrowIfUnavailable();

            IList<McpClientTool> tools = await _client
                .ListToolsAsync(cancellationToken: cancellationToken)
                .ConfigureAwait(false);

            IReadOnlyDictionary<string, CompiledTool> compiledTools =
                CompileTools(tools);
            string catalogFingerprint =
                McpContractFingerprint.ComputeCatalogFingerprint(
                    ServerInfo,
                    compiledTools.Values.Select(tool => tool.Descriptor));

            // Readers see either complete replacement catalogs; tool refresh
            // does not mutate the dictionary used by an active invocation.
            Volatile.Write(ref _compiledTools, compiledTools);
            Volatile.Write(ref _catalogFingerprint, catalogFingerprint);
            Volatile.Write(ref _state, (int)McpSessionState.Ready);
            return compiledTools
                .Values
                .Select(tool => tool.Descriptor)
                .ToArray();
        }
        finally
        {
            _lifecycleGate.Release();
        }
    }

    public async ValueTask DisposeAsync()
    {
        await _lifecycleGate.WaitAsync().ConfigureAwait(false);
        try
        {
            McpSessionState state = State;
            if (state is McpSessionState.Disposed or McpSessionState.Disposing)
            {
                return;
            }

            Volatile.Write(ref _state, (int)McpSessionState.Disposing);

            try
            {
                await _toolListChangedRegistration
                    .DisposeAsync()
                    .ConfigureAwait(false);
            }
            finally
            {
                await _client.DisposeAsync().ConfigureAwait(false);
                Volatile.Write(ref _state, (int)McpSessionState.Disposed);
            }
        }
        finally
        {
            _lifecycleGate.Release();
        }
    }

    private static IClientTransport CreateTransport(McpSessionOptions options)
    {
        return options.Transport switch
        {
            McpTransportKind.Stdio => CreateStdioTransport(options),
            McpTransportKind.StreamableHttp => CreateHttpTransport(options),
            _ => throw new ArgumentOutOfRangeException(
                nameof(options),
                options.Transport,
                "Unsupported MCP transport."),
        };
    }

    private static StdioClientTransport CreateStdioTransport(
        McpSessionOptions options)
    {
        // When inheritance is disabled, start with the SDK's minimal safe
        // environment (for example PATH) and overlay only explicit values.
        Dictionary<string, string?> environment = options.InheritEnvironment
            ? new Dictionary<string, string?>(options.Environment)
            : StdioClientTransportOptions.GetDefaultEnvironmentVariables();

        foreach ((string name, string? value) in options.Environment)
        {
            environment[name] = value;
        }

        return new StdioClientTransport(new StdioClientTransportOptions
        {
            Name = options.Name,
            Command = options.Command!,
            Arguments = options.Arguments.ToList(),
            WorkingDirectory = options.WorkingDirectory,
            InheritEnvironmentVariables = options.InheritEnvironment,
            EnvironmentVariables = environment,
            ShutdownTimeout = options.ShutdownTimeout,
        });
    }

    private static HttpClientTransport CreateHttpTransport(
        McpSessionOptions options)
    {
        Dictionary<string, string> headers = new(
            options.Headers,
            StringComparer.OrdinalIgnoreCase);

        if (!string.IsNullOrWhiteSpace(options.AccessToken))
        {
            if (headers.ContainsKey("Authorization"))
            {
                throw new ArgumentException(
                    "Specify either AccessToken or an Authorization header, not both.",
                    nameof(options));
            }

            headers["Authorization"] = $"Bearer {options.AccessToken}";
        }

        return new HttpClientTransport(new HttpClientTransportOptions
        {
            Name = options.Name,
            Endpoint = options.Endpoint!,
            TransportMode = HttpTransportMode.StreamableHttp,
            ConnectionTimeout = options.ConnectionTimeout,
            AdditionalHeaders = headers,
            OwnsSession = true,
        });
    }

    private static McpServerInfo CreateServerInfo(McpClient client)
    {
        Implementation serverInfo = client.ServerInfo;
        return new McpServerInfo(
            serverInfo.Name,
            serverInfo.Title,
            serverInfo.Version,
            serverInfo.Description,
            client.NegotiatedProtocolVersion);
    }

    private static Dictionary<string, CompiledTool> CompileTools(
        IEnumerable<McpClientTool> tools)
    {
        CompiledTool[] compiled = ToolSchemaCompiler.Compile(tools);
        return compiled.ToDictionary(
            tool => tool.Descriptor.Name,
            StringComparer.Ordinal);
    }

    private static void ValidateInstance(
        JsonSchema schema,
        JsonElement instance,
        string toolName,
        bool isOutput)
    {
        EvaluationResults results = schema.Evaluate(
            instance,
            new EvaluationOptions
            {
                OutputFormat = OutputFormat.List,
            });

        if (results.IsValid)
        {
            return;
        }

        string[] issues = EnumerateValidationIssues(results).ToArray();
        string role = isOutput ? "output" : "input";
        string message =
            $"Tool '{toolName}' {role} failed JSON Schema validation: " +
            string.Join("; ", issues);

        if (isOutput)
        {
            throw new InvalidDataException(message);
        }

        throw new ArgumentException(message, nameof(instance));
    }

    private static IEnumerable<string> EnumerateValidationIssues(
        EvaluationResults results)
    {
        if (results.Errors is { Count: > 0 })
        {
            foreach ((string keyword, string message) in results.Errors)
            {
                yield return
                    $"{results.InstanceLocation} [{keyword}] {message}";
            }
        }

        if (results.Details is null)
        {
            yield break;
        }

        foreach (EvaluationResults detail in results.Details)
        {
            foreach (string issue in EnumerateValidationIssues(detail))
            {
                yield return issue;
            }
        }
    }

    private static McpContent ConvertContent(ContentBlock content)
    {
        return content switch
        {
            TextContentBlock text => new McpContent(
                McpContentKind.Text,
                text.Text,
                null,
                null,
                null,
                null,
                null,
                null),

            ImageContentBlock image => new McpContent(
                McpContentKind.Image,
                null,
                image.DecodedData.ToArray(),
                image.MimeType,
                null,
                null,
                null,
                null),

            AudioContentBlock audio => new McpContent(
                McpContentKind.Audio,
                null,
                audio.DecodedData.ToArray(),
                audio.MimeType,
                null,
                null,
                null,
                null),

            ResourceLinkBlock resourceLink => new McpContent(
                McpContentKind.ResourceLink,
                null,
                null,
                resourceLink.MimeType,
                resourceLink.Uri,
                resourceLink.Name,
                resourceLink.Description,
                null),

            EmbeddedResourceBlock embeddedResource => new McpContent(
                McpContentKind.EmbeddedResource,
                null,
                null,
                null,
                null,
                null,
                null,
                ConvertJsonElement(
                    JsonSerializer.SerializeToElement(
                        embeddedResource.Resource))),

            _ => new McpContent(
                McpContentKind.Unknown,
                null,
                null,
                null,
                null,
                null,
                null,
                ConvertJsonElement(
                    JsonSerializer.SerializeToElement(
                        content,
                        content.GetType()))),
        };
    }

    private static object? ConvertJsonElement(JsonElement element)
    {
        return element.ValueKind switch
        {
            JsonValueKind.Object => element
                .EnumerateObject()
                .ToDictionary(
                    property => property.Name,
                    property => ConvertJsonElement(property.Value),
                    StringComparer.Ordinal),

            JsonValueKind.Array => element
                .EnumerateArray()
                .Select(ConvertJsonElement)
                .ToArray(),

            JsonValueKind.String => element.GetString(),
            JsonValueKind.Number when element.TryGetInt64(out long integer) =>
                integer,
            JsonValueKind.Number when element.TryGetDecimal(out decimal number) =>
                number,
            JsonValueKind.Number => element.GetDouble(),
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            JsonValueKind.Null or JsonValueKind.Undefined => null,
            _ => element.GetRawText(),
        };
    }

    private static void ValidateOptions(McpSessionOptions options)
    {
        if (string.IsNullOrWhiteSpace(options.Name))
        {
            throw new ArgumentException(
                "A session name is required.",
                nameof(options));
        }

        if (options.ConnectionTimeout <= TimeSpan.Zero)
        {
            throw new ArgumentOutOfRangeException(
                nameof(options),
                "ConnectionTimeout must be positive.");
        }

        if (options.RequestTimeout <= TimeSpan.Zero)
        {
            throw new ArgumentOutOfRangeException(
                nameof(options),
                "RequestTimeout must be positive.");
        }

        if (options.ShutdownTimeout <= TimeSpan.Zero)
        {
            throw new ArgumentOutOfRangeException(
                nameof(options),
                "ShutdownTimeout must be positive.");
        }

        switch (options.Transport)
        {
            case McpTransportKind.Stdio
                when string.IsNullOrWhiteSpace(options.Command):
                throw new ArgumentException(
                    "A command is required for stdio transport.",
                    nameof(options));

            case McpTransportKind.StreamableHttp
                when options.Endpoint is null:
                throw new ArgumentException(
                    "An endpoint is required for Streamable HTTP transport.",
                    nameof(options));

            case McpTransportKind.StreamableHttp
                when options.Endpoint.Scheme is not ("http" or "https"):
                throw new ArgumentException(
                    "The Streamable HTTP endpoint must use HTTP or HTTPS.",
                    nameof(options));
        }
    }

    private async Task MonitorCompletionAsync()
    {
        // Completion can occur independently of an invocation (process exit,
        // HTTP session loss). Surface that terminal condition in snapshots.
        await _client.Completion.ConfigureAwait(false);

        McpSessionState state = State;
        if (state is McpSessionState.Ready or McpSessionState.Stale)
        {
            Volatile.Write(ref _state, (int)McpSessionState.Faulted);
        }
    }

    private void MarkStale()
    {
        Interlocked.CompareExchange(
            ref _state,
            (int)McpSessionState.Stale,
            (int)McpSessionState.Ready);
    }

    private void ThrowIfUnavailable()
    {
        McpSessionState state = State;
        if (state is not (McpSessionState.Ready or McpSessionState.Stale))
        {
            throw new InvalidOperationException(
                $"The MCP session is not available. Current state: {state}.");
        }
    }

    private sealed class ProgressAdapter(IProgress<McpProgress> progress)
        : IProgress<ProgressNotificationValue>
    {
        public void Report(ProgressNotificationValue value)
        {
            progress.Report(new McpProgress(
                value.Progress,
                value.Total,
                value.Message));
        }
    }
}
