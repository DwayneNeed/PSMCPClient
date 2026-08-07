using System.Collections;
using System.Globalization;
using System.Management.Automation;

namespace PSMCPClient.Loader;

public static class PowerShellValueNormalizer
{
    private const int DefaultMaximumDepth = 64;

    public static IReadOnlyDictionary<string, object?> NormalizeArguments(
        IDictionary arguments,
        int maximumDepth = DefaultMaximumDepth)
    {
        ArgumentNullException.ThrowIfNull(arguments);
        ArgumentOutOfRangeException.ThrowIfLessThan(maximumDepth, 1);

        HashSet<object> visited = new(ReferenceEqualityComparer.Instance);
        return NormalizeDictionary(
            arguments,
            "$",
            depth: 0,
            maximumDepth,
            visited);
    }

    private static object? NormalizeValue(
        object? value,
        string path,
        int depth,
        int maximumDepth,
        HashSet<object> visited)
    {
        if (depth > maximumDepth)
        {
            throw new InvalidDataException(
                $"PowerShell value at '{path}' exceeds the maximum depth of {maximumDepth}.");
        }

        if (value is null)
        {
            return null;
        }

        if (value is PSObject psObject)
        {
            // PSCustomObject is a property bag. Other PSObject instances are
            // wrappers around a CLR value and should normalize their base value
            // rather than PowerShell's extended/adapted properties.
            if (psObject.BaseObject is PSCustomObject)
            {
                return NormalizePSCustomObject(
                    psObject,
                    path,
                    depth,
                    maximumDepth,
                    visited);
            }

            return NormalizeValue(
                psObject.BaseObject,
                path,
                depth,
                maximumDepth,
                visited);
        }

        return value switch
        {
            string or bool or byte or sbyte or short or ushort or int or uint
                or long or ulong or float or double or decimal => value,
            char character => character.ToString(),
            SwitchParameter switchParameter => switchParameter.IsPresent,
            DateTime dateTime => dateTime.ToString(
                "O",
                CultureInfo.InvariantCulture),
            DateTimeOffset dateTimeOffset => dateTimeOffset.ToString(
                "O",
                CultureInfo.InvariantCulture),
            Guid guid => guid.ToString("D"),
            Uri uri => uri.OriginalString,
            Enum enumValue => enumValue.ToString(),
            // Preserve binary data before the general IEnumerable case turns it
            // into a JSON number array.
            byte[] bytes => bytes,
            IDictionary dictionary => NormalizeDictionary(
                dictionary,
                path,
                depth,
                maximumDepth,
                visited),
            IEnumerable enumerable => NormalizeEnumerable(
                enumerable,
                path,
                depth,
                maximumDepth,
                visited),
            _ => throw new InvalidDataException(
                $"PowerShell value at '{path}' has unsupported type '{value.GetType().FullName}'."),
        };
    }

    private static Dictionary<string, object?> NormalizeDictionary(
        IDictionary dictionary,
        string path,
        int depth,
        int maximumDepth,
        HashSet<object> visited)
    {
        EnterReference(dictionary, path, visited);
        try
        {
            Dictionary<string, object?> normalized =
                new(StringComparer.Ordinal);
            foreach (DictionaryEntry entry in dictionary)
            {
                if (entry.Key is not string key)
                {
                    throw new InvalidDataException(
                        $"PowerShell dictionary at '{path}' contains a non-string key.");
                }

                if (!normalized.TryAdd(
                    key,
                    NormalizeValue(
                        entry.Value,
                        AppendProperty(path, key),
                        depth + 1,
                        maximumDepth,
                        visited)))
                {
                    throw new InvalidDataException(
                        $"PowerShell dictionary at '{path}' contains duplicate key '{key}'.");
                }
            }

            return normalized;
        }
        finally
        {
            visited.Remove(dictionary);
        }
    }

    private static Dictionary<string, object?> NormalizePSCustomObject(
        PSObject value,
        string path,
        int depth,
        int maximumDepth,
        HashSet<object> visited)
    {
        EnterReference(value, path, visited);
        try
        {
            Dictionary<string, object?> normalized =
                new(StringComparer.Ordinal);
            foreach (PSPropertyInfo property in value.Properties)
            {
                if (!property.IsGettable)
                {
                    continue;
                }

                normalized[property.Name] = NormalizeValue(
                    property.Value,
                    AppendProperty(path, property.Name),
                    depth + 1,
                    maximumDepth,
                    visited);
            }

            return normalized;
        }
        finally
        {
            visited.Remove(value);
        }
    }

    private static object?[] NormalizeEnumerable(
        IEnumerable enumerable,
        string path,
        int depth,
        int maximumDepth,
        HashSet<object> visited)
    {
        EnterReference(enumerable, path, visited);
        try
        {
            List<object?> normalized = [];
            int index = 0;
            foreach (object? item in enumerable)
            {
                normalized.Add(NormalizeValue(
                    item,
                    $"{path}[{index}]",
                    depth + 1,
                    maximumDepth,
                    visited));
                index++;
            }

            return normalized.ToArray();
        }
        finally
        {
            visited.Remove(enumerable);
        }
    }

    private static void EnterReference(
        object value,
        string path,
        HashSet<object> visited)
    {
        // visited is the active recursion stack, not a global seen set. Reusing
        // an object in two branches is valid; only cycles are rejected.
        if (!value.GetType().IsValueType && !visited.Add(value))
        {
            throw new InvalidDataException(
                $"PowerShell value at '{path}' contains a reference cycle.");
        }
    }

    private static string AppendProperty(string path, string propertyName)
    {
        return propertyName.All(
            character => char.IsAsciiLetterOrDigit(character) ||
                         character == '_')
            ? $"{path}.{propertyName}"
            : $"{path}['{propertyName.Replace("'", "''", StringComparison.Ordinal)}']";
    }
}
