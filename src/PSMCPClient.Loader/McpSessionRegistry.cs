namespace PSMCPClient.Loader;

public sealed class McpSessionRegistry : IDisposable
{
    private readonly IMcpCoreFactory _factory;
    private readonly Dictionary<string, Entry> _entries =
        new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _pendingNames =
        new(StringComparer.OrdinalIgnoreCase);
    private readonly object _gate = new();
    private bool _disposed;

    public McpSessionRegistry(IMcpCoreFactory factory)
    {
        _factory = factory ?? throw new ArgumentNullException(nameof(factory));
    }

    public McpSessionSnapshot Create(McpSessionOptions options)
    {
        ArgumentNullException.ThrowIfNull(options);
        // Reserve before connecting because connection setup happens outside
        // the lock and two callers must not create the same named session.
        ReserveName(options.Name);

        IMcpClientSession? session = null;
        try
        {
            session = _factory
                .CreateSessionAsync(options, CancellationToken.None)
                .AsTask()
                .GetAwaiter()
                .GetResult();

            lock (_gate)
            {
                ThrowIfDisposed();
                _entries.Add(
                    options.Name,
                    new Entry(options, session));
                _pendingNames.Remove(options.Name);
            }

            return CreateSnapshot(options.Name, options, session);
        }
        catch
        {
            lock (_gate)
            {
                _pendingNames.Remove(options.Name);
            }

            if (session is not null)
            {
                session.DisposeAsync().AsTask().GetAwaiter().GetResult();
            }

            throw;
        }
    }

    public IReadOnlyList<McpSessionSnapshot> Get(string? name = null)
    {
        lock (_gate)
        {
            ThrowIfDisposed();

            if (!string.IsNullOrWhiteSpace(name))
            {
                return _entries.TryGetValue(name, out Entry? entry)
                    ? [CreateSnapshot(name, entry.Options, entry.Session)]
                    : [];
            }

            return _entries
                .Select(pair => CreateSnapshot(
                    pair.Key,
                    pair.Value.Options,
                    pair.Value.Session))
                .OrderBy(snapshot => snapshot.Name, StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
    }

    public McpSessionSnapshot Refresh(string name)
    {
        Entry entry = GetEntry(name);
        _ = entry.Session
            .RefreshToolsAsync(CancellationToken.None)
            .AsTask()
            .GetAwaiter()
            .GetResult();

        return CreateSnapshot(name, entry.Options, entry.Session);
    }

    public McpSessionSnapshot Restart(string name)
    {
        Entry current = GetEntry(name);
        // Keep the existing session usable until its replacement has connected
        // and completed tool discovery.
        IMcpClientSession replacement = _factory
            .CreateSessionAsync(current.Options, CancellationToken.None)
            .AsTask()
            .GetAwaiter()
            .GetResult();

        lock (_gate)
        {
            ThrowIfDisposed();

            if (!_entries.TryGetValue(name, out Entry? latest) ||
                !ReferenceEquals(latest.Session, current.Session))
            {
                // Another operation won the race; never replace or dispose the
                // newer session with a result based on stale options.
                replacement.DisposeAsync().AsTask().GetAwaiter().GetResult();
                throw new InvalidOperationException(
                    $"The MCP session '{name}' changed while it was restarting.");
            }

            _entries[name] = new Entry(current.Options, replacement);
        }

        current.Session.DisposeAsync().AsTask().GetAwaiter().GetResult();
        return CreateSnapshot(name, current.Options, replacement);
    }

    public bool Remove(string name)
    {
        Entry? entry;
        lock (_gate)
        {
            ThrowIfDisposed();
            if (!_entries.Remove(name, out entry))
            {
                return false;
            }
        }

        entry.Session.DisposeAsync().AsTask().GetAwaiter().GetResult();
        return true;
    }

    internal IMcpClientSession GetSession(string name)
    {
        return GetEntry(name).Session;
    }

    public void Dispose()
    {
        Entry[] entries;
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            entries = _entries.Values.ToArray();
            _entries.Clear();
            _pendingNames.Clear();
        }

        List<Exception>? failures = null;
        foreach (Entry entry in entries)
        {
            try
            {
                entry.Session.DisposeAsync().AsTask().GetAwaiter().GetResult();
            }
            catch (Exception exception)
            {
                // Attempt every cleanup even when one transport fails to stop.
                (failures ??= []).Add(exception);
            }
        }

        if (failures is not null)
        {
            throw new AggregateException(
                "One or more MCP sessions failed to dispose.",
                failures);
        }
    }

    private void ReserveName(string name)
    {
        if (string.IsNullOrWhiteSpace(name))
        {
            throw new ArgumentException(
                "An MCP session name is required.",
                nameof(name));
        }

        lock (_gate)
        {
            ThrowIfDisposed();

            if (_entries.ContainsKey(name) || !_pendingNames.Add(name))
            {
                throw new InvalidOperationException(
                    $"An MCP session named '{name}' already exists.");
            }
        }
    }

    private Entry GetEntry(string name)
    {
        if (string.IsNullOrWhiteSpace(name))
        {
            throw new ArgumentException(
                "An MCP session name is required.",
                nameof(name));
        }

        lock (_gate)
        {
            ThrowIfDisposed();
            return _entries.TryGetValue(name, out Entry? entry)
                ? entry
                : throw new KeyNotFoundException(
                    $"No MCP session named '{name}' is registered.");
        }
    }

    private static McpSessionSnapshot CreateSnapshot(
        string name,
        McpSessionOptions options,
        IMcpClientSession session)
    {
        return new McpSessionSnapshot(
            session.Id,
            name,
            options.Transport,
            options.RequestTimeout,
            session.State,
            session.ServerInfo,
            session.FingerprintAlgorithm,
            session.CatalogFingerprint,
            session.Tools.ToArray());
    }

    private void ThrowIfDisposed()
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
    }

    private sealed record Entry(
        McpSessionOptions Options,
        IMcpClientSession Session);
}
