namespace PSMCPClient;

public enum McpTransportKind
{
    Stdio,
    StreamableHttp,
}

public enum McpSessionState
{
    Created,
    Connecting,
    Ready,
    Stale,
    Faulted,
    Disposing,
    Disposed,
}

public enum McpContentKind
{
    Text,
    Image,
    Audio,
    ResourceLink,
    EmbeddedResource,
    Unknown,
}

public enum McpToolTaskSupport
{
    None,
    Optional,
    Required,
}

public enum PowerShellParameterKind
{
    Text,
    WholeNumber,
    Number,
    BooleanValue,
    TextArray,
    WholeNumberArray,
    NumberArray,
    BooleanArray,
    Dictionary,
    ComplexArray,
    AnyValue,
}

public static class McpFingerprintAlgorithms
{
    public const string Current = "psmcpclient-v1";
}

public sealed record CoreRuntimeInfo(
    string AssemblyName,
    string AssemblyVersion,
    string LoadContextName,
    bool IsCollectible,
    IReadOnlyDictionary<string, string> DependencyVersions);

public sealed record McpSessionOptions
{
    public required string Name { get; set; }

    public required McpTransportKind Transport { get; set; }

    public string? Command { get; set; }

    public IReadOnlyList<string> Arguments { get; set; } = [];

    public string? WorkingDirectory { get; set; }

    public IReadOnlyDictionary<string, string?> Environment { get; set; }
        = new Dictionary<string, string?>();

    public bool InheritEnvironment { get; set; }

    public Uri? Endpoint { get; set; }

    public IReadOnlyDictionary<string, string> Headers { get; set; }
        = new Dictionary<string, string>();

    public string? AccessToken { get; set; }

    public TimeSpan ConnectionTimeout { get; set; } = TimeSpan.FromSeconds(30);

    public TimeSpan RequestTimeout { get; set; } = TimeSpan.FromMinutes(2);

    public TimeSpan ShutdownTimeout { get; set; } = TimeSpan.FromSeconds(5);
}

public sealed record McpSessionSnapshot(
    string Id,
    string Name,
    McpTransportKind Transport,
    TimeSpan RequestTimeout,
    McpSessionState State,
    McpServerInfo? ServerInfo,
    string FingerprintAlgorithm,
    string CatalogFingerprint,
    IReadOnlyList<McpToolDescriptor> Tools);

public sealed record McpServerInfo(
    string Name,
    string? Title,
    string Version,
    string? Description,
    string? ProtocolVersion);

public sealed record McpToolDescriptor(
    string Name,
    string GeneratedCommandName,
    string? Title,
    string? Description,
    string InputSchemaJson,
    string? OutputSchemaJson,
    McpToolTaskSupport TaskSupport,
    string ContractFingerprint,
    string MetadataFingerprint,
    IReadOnlyList<McpParameterDescriptor> Parameters,
    bool AllowsAdditionalArguments)
{
    public bool SupportsTaskExecution =>
        TaskSupport is McpToolTaskSupport.Optional or
            McpToolTaskSupport.Required;
}

public sealed record McpParameterDescriptor(
    string OriginalName,
    string PowerShellName,
    PowerShellParameterKind Kind,
    bool IsRequired,
    bool AllowsNull,
    string? Description,
    IReadOnlyList<string> AllowedValues,
    double? Minimum,
    double? Maximum,
    int? MinimumLength,
    int? MaximumLength);

public sealed record McpInvocationRequest(
    string ToolName,
    IReadOnlyDictionary<string, object?> Arguments,
    TimeSpan Timeout);

public sealed record McpProgress(
    double? Progress,
    double? Total,
    string? Message);

public sealed record McpContent(
    McpContentKind Kind,
    string? Text,
    byte[]? Data,
    string? MimeType,
    string? Uri,
    string? Name,
    string? Description,
    object? Value);

public sealed record McpInvocationResult(
    IReadOnlyList<McpContent> Content,
    object? StructuredContent,
    bool IsError,
    IReadOnlyDictionary<string, object?> Metadata);

public sealed record McpToolCatalog(
    string FormatVersion,
    string FingerprintAlgorithm,
    string CatalogFingerprint,
    McpServerInfo? ServerInfo,
    IReadOnlyList<McpToolDescriptor> Tools);
