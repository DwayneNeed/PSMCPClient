using System.Collections;
using System.Collections.Concurrent;
using System.Management.Automation;

namespace PSMCPClient.Loader;

[Cmdlet(VerbsLifecycle.Invoke, "McpToolInternal")]
public sealed class InvokeMcpToolInternalCommand : PSCmdlet, IDisposable
{
    private readonly CancellationTokenSource _stopping = new();
    private readonly AutoResetEvent _progressAvailable = new(false);
    private readonly object _disposeGate = new();
    private bool _disposed;

    [Parameter(Mandatory = true)]
    public McpSessionRegistry Registry { get; set; } = null!;

    [Parameter(Mandatory = true)]
    [ValidateNotNullOrEmpty]
    public string SessionName { get; set; } = string.Empty;

    [Parameter(Mandatory = true)]
    [ValidateNotNullOrEmpty]
    public string ToolName { get; set; } = string.Empty;

    [Parameter(Mandatory = true)]
    public IDictionary Arguments { get; set; } = null!;

    [Parameter]
    [ValidateRange(1, 86400)]
    public int TimeoutSeconds { get; set; } = 120;

    [Parameter]
    public SwitchParameter Raw { get; set; }

    [Parameter]
    public string? ProjectionName { get; set; }

    [Parameter]
    public string? ExpectedFingerprintAlgorithm { get; set; }

    [Parameter]
    public string? ExpectedContractFingerprint { get; set; }

    [Parameter]
    public string? ExpectedMetadataFingerprint { get; set; }

    protected override void ProcessRecord()
    {
        McpSessionSnapshot? snapshot = Registry
            .Get(SessionName)
            .SingleOrDefault();
        if (snapshot is null)
        {
            ThrowTerminatingError(new ErrorRecord(
                new ItemNotFoundException(
                    $"No MCP server named '{SessionName}' is connected."),
                "McpServerNotFound",
                ErrorCategory.ObjectNotFound,
                SessionName));
            return;
        }

        if (snapshot.State == McpSessionState.Stale)
        {
            string remediation = string.IsNullOrWhiteSpace(ProjectionName)
                ? $"Run Update-McpServer -Name '{SessionName}'."
                : $"Run Update-McpServer -Name '{SessionName}', then " +
                  $"Update-McpServerModule -Name '{ProjectionName}'.";
            WriteWarning(
                $"MCP server '{SessionName}' reported a changed tool list. " +
                remediation);
        }

        // Drift checks happen before argument normalization or network I/O so a
        // generated command can never invoke a changed server-side contract.
        ValidateProjectedContract(snapshot);

        IReadOnlyDictionary<string, object?> normalizedArguments;
        try
        {
            normalizedArguments =
                PowerShellValueNormalizer.NormalizeArguments(Arguments);
        }
        catch (InvalidDataException exception)
        {
            ThrowTerminatingError(new ErrorRecord(
                exception,
                "McpArgumentNormalizationFailed",
                ErrorCategory.InvalidData,
                Arguments));
            return;
        }

        // MCP progress callbacks may arrive on worker threads, but PSCmdlet
        // output APIs are only safe on the pipeline thread. Queue and drain
        // progress here while synchronously pumping the invocation.
        ConcurrentQueue<McpProgress> progressQueue = new();
        QueueingProgress progress = new(
            progressQueue,
            _progressAvailable);
        IMcpClientSession session = Registry.GetSession(SessionName);
        Task<McpInvocationResult> invocation = session
            .InvokeAsync(
                new McpInvocationRequest(
                    ToolName,
                    normalizedArguments,
                    TimeSpan.FromSeconds(TimeoutSeconds)),
                progress,
                _stopping.Token)
            .AsTask();

        try
        {
            while (!invocation.IsCompleted)
            {
                DrainProgress(progressQueue, completed: false);
                _progressAvailable.WaitOne(TimeSpan.FromMilliseconds(50));
            }

            DrainProgress(progressQueue, completed: true);
            WriteResult(invocation.GetAwaiter().GetResult());
        }
        catch (OperationCanceledException exception)
        {
            // StopProcessing and the per-request timeout both cancel the SDK
            // call. The cmdlet-owned token distinguishes user cancellation.
            bool stoppedByPowerShell = _stopping.IsCancellationRequested;
            ThrowTerminatingError(new ErrorRecord(
                exception,
                stoppedByPowerShell
                    ? "McpToolCallCancelled"
                    : "McpToolCallTimedOut",
                stoppedByPowerShell
                    ? ErrorCategory.OperationStopped
                    : ErrorCategory.OperationTimeout,
                ToolName));
        }
        catch (TimeoutException exception)
        {
            ThrowTerminatingError(new ErrorRecord(
                exception,
                "McpToolCallTimedOut",
                ErrorCategory.OperationTimeout,
                ToolName));
        }
        catch (ArgumentException exception)
        {
            ThrowTerminatingError(new ErrorRecord(
                exception,
                "McpToolInputValidationFailed",
                ErrorCategory.InvalidData,
                Arguments));
        }
        catch (InvalidDataException exception)
        {
            ThrowTerminatingError(new ErrorRecord(
                exception,
                "McpToolOutputValidationFailed",
                ErrorCategory.InvalidData,
                ToolName));
        }
    }

    protected override void StopProcessing()
    {
        lock (_disposeGate)
        {
            if (!_disposed)
            {
                _stopping.Cancel();
                _progressAvailable.Set();
            }
        }

        base.StopProcessing();
    }

    protected override void EndProcessing()
    {
        Dispose();
        base.EndProcessing();
    }

    public void Dispose()
    {
        lock (_disposeGate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _progressAvailable.Dispose();
            _stopping.Dispose();
        }
    }

    private void DrainProgress(
        ConcurrentQueue<McpProgress> progressQueue,
        bool completed)
    {
        McpProgress? latest = null;
        while (progressQueue.TryDequeue(out McpProgress? progress))
        {
            latest = progress;
        }

        if (latest is null && !completed)
        {
            return;
        }

        ProgressRecord progressRecord = new(
            GetProgressActivityId(),
            $"MCP tool: {ToolName}",
            latest?.Message ?? (completed ? "Completed" : "Running"));

        if (completed)
        {
            progressRecord.RecordType = ProgressRecordType.Completed;
        }
        else if (latest?.Total is > 0 && latest.Progress is { } current)
        {
            progressRecord.PercentComplete = (int)Math.Clamp(
                current / latest.Total.Value * 100,
                0,
                100);
        }

        WriteProgress(progressRecord);
    }

    private void WriteResult(McpInvocationResult result)
    {
        if (result.IsError)
        {
            string message = string.Join(
                Environment.NewLine,
                result.Content
                    .Where(content => content.Kind == McpContentKind.Text)
                    .Select(content => content.Text)
                    .Where(text => !string.IsNullOrWhiteSpace(text)));

            if (string.IsNullOrWhiteSpace(message))
            {
                message = $"MCP tool '{ToolName}' reported an execution error.";
            }

            WriteError(new ErrorRecord(
                new InvalidOperationException(message),
                "McpToolExecutionError",
                ErrorCategory.NotSpecified,
                ToolName));

            if (Raw)
            {
                WriteObject(result);
            }

            return;
        }

        if (Raw)
        {
            WriteObject(result);
            return;
        }

        if (result.StructuredContent is not null)
        {
            // Prefer schema-shaped content for normal PowerShell composition;
            // callers can use -Raw when MCP content blocks or metadata matter.
            WriteObject(ConvertOutputValue(result.StructuredContent));
            return;
        }

        if (result.Content.Count == 1 &&
            result.Content[0].Kind == McpContentKind.Text)
        {
            WriteObject(result.Content[0].Text);
            return;
        }

        WriteObject(result.Content, enumerateCollection: true);
    }

    private static object? ConvertOutputValue(object? value)
    {
        if (value is IReadOnlyDictionary<string, object?> dictionary)
        {
            PSObject output = new();
            foreach ((string name, object? item) in dictionary)
            {
                output.Properties.Add(new PSNoteProperty(
                    name,
                    ConvertOutputValue(item)));
            }

            return output;
        }

        if (value is object?[] array)
        {
            return array.Select(ConvertOutputValue).ToArray();
        }

        return value;
    }

    private int GetProgressActivityId()
    {
        return HashCode.Combine(SessionName, ToolName) & int.MaxValue;
    }

    private void ValidateProjectedContract(McpSessionSnapshot snapshot)
    {
        if (string.IsNullOrWhiteSpace(ExpectedContractFingerprint))
        {
            return;
        }

        McpToolDescriptor? tool = snapshot.Tools.SingleOrDefault(
            tool => string.Equals(
                tool.Name,
                ToolName,
                StringComparison.Ordinal));
        if (tool is null)
        {
            ThrowTerminatingError(new ErrorRecord(
                new InvalidOperationException(
                    $"Generated module '{ProjectionName}' references MCP tool " +
                    $"'{ToolName}', but server '{SessionName}' no longer exposes it. " +
                    "Regenerate the module before invoking this command."),
                "McpProjectedToolMissing",
                ErrorCategory.InvalidData,
                ToolName));
            return;
        }

        if (!string.Equals(
            snapshot.FingerprintAlgorithm,
            ExpectedFingerprintAlgorithm,
            StringComparison.Ordinal))
        {
            ThrowTerminatingError(new ErrorRecord(
                new InvalidOperationException(
                    $"Generated module '{ProjectionName}' uses fingerprint " +
                    $"algorithm '{ExpectedFingerprintAlgorithm}', but server " +
                    $"'{SessionName}' reports '{snapshot.FingerprintAlgorithm}'. " +
                    "Regenerate the module."),
                "McpFingerprintAlgorithmMismatch",
                ErrorCategory.InvalidData,
                ToolName));
            return;
        }

        if (!string.Equals(
            tool.ContractFingerprint,
            ExpectedContractFingerprint,
            StringComparison.Ordinal))
        {
            ThrowTerminatingError(new ErrorRecord(
                new InvalidOperationException(
                    $"MCP tool '{ToolName}' changed after generated module " +
                    $"'{ProjectionName}' was created. Regenerate the module " +
                    "before invoking this command."),
                "McpProjectedToolContractChanged",
                ErrorCategory.InvalidData,
                ToolName));
            return;
        }

        if (!string.IsNullOrWhiteSpace(ExpectedMetadataFingerprint) &&
            !string.Equals(
                tool.MetadataFingerprint,
                ExpectedMetadataFingerprint,
                StringComparison.Ordinal))
        {
            WriteWarning(
                $"MCP tool '{ToolName}' documentation changed after generated " +
                $"module '{ProjectionName}' was created. Run " +
                $"Update-McpServerModule -Name '{ProjectionName}' to refresh help.");
        }
    }

    private sealed class QueueingProgress(
        ConcurrentQueue<McpProgress> queue,
        EventWaitHandle signal)
        : IProgress<McpProgress>
    {
        public void Report(McpProgress value)
        {
            queue.Enqueue(value);
            signal.Set();
        }
    }
}
