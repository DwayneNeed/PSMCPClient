using System.Buffers;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace PSMCPClient.Core;

internal static class McpContractFingerprint
{
    private const string CatalogFormatVersion = "1";

    // Annotation-only changes should refresh generated help without making a
    // previously generated command unsafe to invoke.
    private static readonly HashSet<string> AnnotationKeywords =
        new(StringComparer.Ordinal)
        {
            "$comment",
            "contentEncoding",
            "contentMediaType",
            "default",
            "deprecated",
            "description",
            "examples",
            "readOnly",
            "title",
            "writeOnly",
        };

    // JSON Schema defines these arrays as order-insensitive for the behavior we
    // fingerprint, so equivalent schemas must hash identically.
    private static readonly HashSet<string> SetValuedArrayKeywords =
        new(StringComparer.Ordinal)
        {
            "allOf",
            "anyOf",
            "enum",
            "oneOf",
            "required",
            "type",
        };

    private static readonly JsonSerializerOptions SerializerOptions = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static string Algorithm => McpFingerprintAlgorithms.Current;

    public static string FormatVersion => CatalogFormatVersion;

    public static string CanonicalizeSchema(
        string schemaJson,
        bool includeAnnotations)
    {
        using JsonDocument document = JsonDocument.Parse(schemaJson);
        return CanonicalizeElement(
            document.RootElement,
            propertyName: null,
            includeAnnotations,
            CanonicalContext.Schema);
    }

    public static string ComputeToolContractFingerprint(
        string toolName,
        string inputSchemaJson,
        string? outputSchemaJson,
        McpToolTaskSupport taskSupport)
    {
        string inputSchema = CanonicalizeSchema(
            inputSchemaJson,
            includeAnnotations: false);
        string outputSchema = string.IsNullOrWhiteSpace(outputSchemaJson)
            ? "null"
            : CanonicalizeSchema(
                outputSchemaJson,
                includeAnnotations: false);

        string material =
            $"{{\"algorithm\":{SerializeString(Algorithm)}," +
            $"\"inputSchema\":{inputSchema}," +
            $"\"name\":{SerializeString(toolName)}," +
            $"\"outputSchema\":{outputSchema}," +
            $"\"taskSupport\":{SerializeString(taskSupport.ToString())}}}";

        return ComputeSha256(material);
    }

    public static string ComputeToolMetadataFingerprint(
        string contractFingerprint,
        string? title,
        string? description,
        string inputSchemaJson,
        string? outputSchemaJson)
    {
        string inputSchema = CanonicalizeSchema(
            inputSchemaJson,
            includeAnnotations: true);
        string outputSchema = string.IsNullOrWhiteSpace(outputSchemaJson)
            ? "null"
            : CanonicalizeSchema(
                outputSchemaJson,
                includeAnnotations: true);

        string material =
            $"{{\"algorithm\":{SerializeString(Algorithm)}," +
            $"\"contractFingerprint\":{SerializeString(contractFingerprint)}," +
            $"\"description\":{SerializeNullableString(description)}," +
            $"\"inputSchema\":{inputSchema}," +
            $"\"outputSchema\":{outputSchema}," +
            $"\"title\":{SerializeNullableString(title)}}}";

        return ComputeSha256(material);
    }

    public static string ComputeCatalogFingerprint(
        McpServerInfo? serverInfo,
        IEnumerable<McpToolDescriptor> tools)
    {
        string toolFingerprints = string.Join(
            ",",
            tools
                .Select(tool => tool.ContractFingerprint)
                .Order(StringComparer.Ordinal)
                .Select(SerializeString));

        string material =
            $"{{\"algorithm\":{SerializeString(Algorithm)}," +
            $"\"protocolVersion\":{SerializeNullableString(serverInfo?.ProtocolVersion)}," +
            $"\"serverName\":{SerializeNullableString(serverInfo?.Name)}," +
            $"\"tools\":[{toolFingerprints}]}}";

        return ComputeSha256(material);
    }

    private static string CanonicalizeElement(
        JsonElement element,
        string? propertyName,
        bool includeAnnotations,
        CanonicalContext context)
    {
        ArrayBufferWriter<byte> buffer = new();
        using (Utf8JsonWriter writer = new(
            buffer,
            new JsonWriterOptions
            {
                Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
                Indented = false,
            }))
        {
            WriteCanonical(
                writer,
                element,
                propertyName,
                includeAnnotations,
                context);
        }

        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    private static void WriteCanonical(
        Utf8JsonWriter writer,
        JsonElement element,
        string? propertyName,
        bool includeAnnotations,
        CanonicalContext context)
    {
        switch (element.ValueKind)
        {
            case JsonValueKind.Object:
                writer.WriteStartObject();
                // Context matters: an instance under const/default/examples may
                // contain a property named "description". It is not a schema
                // annotation and must remain in the contract hash.
                foreach (JsonProperty property in element
                    .EnumerateObject()
                    .Where(property =>
                        context != CanonicalContext.Schema ||
                        includeAnnotations ||
                        !AnnotationKeywords.Contains(property.Name))
                    .OrderBy(property => property.Name, StringComparer.Ordinal))
                {
                    writer.WritePropertyName(property.Name);
                    WriteCanonical(
                        writer,
                        property.Value,
                        property.Name,
                        includeAnnotations,
                        GetChildContext(context, property.Name));
                }

                writer.WriteEndObject();
                break;

            case JsonValueKind.Array:
                writer.WriteStartArray();
                if (context == CanonicalContext.SetMap ||
                    propertyName is not null &&
                    SetValuedArrayKeywords.Contains(propertyName))
                {
                    CanonicalContext itemContext =
                        GetArrayItemContext(context, propertyName);
                    string[] items = element
                        .EnumerateArray()
                        .Select(item => CanonicalizeElement(
                            item,
                            propertyName: null,
                            includeAnnotations,
                            itemContext))
                        .Distinct(StringComparer.Ordinal)
                        .Order(StringComparer.Ordinal)
                        .ToArray();

                    foreach (string item in items)
                    {
                        writer.WriteRawValue(item, skipInputValidation: true);
                    }
                }
                else
                {
                    foreach (JsonElement item in element.EnumerateArray())
                    {
                        WriteCanonical(
                            writer,
                            item,
                            propertyName: null,
                            includeAnnotations,
                            GetArrayItemContext(context, propertyName));
                    }
                }

                writer.WriteEndArray();
                break;

            case JsonValueKind.String:
                writer.WriteStringValue(element.GetString());
                break;

            case JsonValueKind.Number:
                writer.WriteRawValue(
                    NormalizeNumber(element.GetRawText()),
                    skipInputValidation: true);
                break;

            case JsonValueKind.True:
                writer.WriteBooleanValue(true);
                break;

            case JsonValueKind.False:
                writer.WriteBooleanValue(false);
                break;

            case JsonValueKind.Null:
                writer.WriteNullValue();
                break;

            default:
                throw new InvalidDataException(
                    $"Unsupported JSON value kind '{element.ValueKind}'.");
        }
    }

    private static string NormalizeNumber(string rawValue)
    {
        // JSON permits multiple spellings of the same numeric value. Prefer
        // decimal for exact normalization, then use round-trip double syntax.
        if (decimal.TryParse(
            rawValue,
            NumberStyles.Float,
            CultureInfo.InvariantCulture,
            out decimal decimalValue))
        {
            return decimalValue == 0
                ? "0"
                : decimalValue.ToString(
                    "G29",
                    CultureInfo.InvariantCulture);
        }

        if (double.TryParse(
            rawValue,
            NumberStyles.Float,
            CultureInfo.InvariantCulture,
            out double doubleValue) &&
            double.IsFinite(doubleValue))
        {
            if (doubleValue == 0)
            {
                return "0";
            }

            string normalized = doubleValue.ToString(
                "R",
                CultureInfo.InvariantCulture);
            int exponentIndex = normalized.IndexOf('E');
            if (exponentIndex < 0)
            {
                return normalized;
            }

            string mantissa = normalized[..exponentIndex];
            string exponent = normalized[(exponentIndex + 1)..];
            bool negative = exponent.StartsWith('-');
            exponent = exponent.TrimStart('+', '-').TrimStart('0');
            if (exponent.Length == 0)
            {
                exponent = "0";
            }

            return $"{mantissa}e{(negative ? "-" : string.Empty)}{exponent}";
        }

        return rawValue.Replace('E', 'e');
    }

    private static string ComputeSha256(string value)
    {
        byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(value));
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    private static string SerializeString(string value)
    {
        return JsonSerializer.Serialize(value, SerializerOptions);
    }

    private static string SerializeNullableString(string? value)
    {
        return value is null ? "null" : SerializeString(value);
    }

    private static CanonicalContext GetChildContext(
        CanonicalContext parentContext,
        string propertyName)
    {
        return parentContext switch
        {
            CanonicalContext.Literal => CanonicalContext.Literal,
            CanonicalContext.SchemaMap => CanonicalContext.Schema,
            CanonicalContext.SetMap => CanonicalContext.Literal,
            _ => propertyName switch
            {
                "$defs" or
                "definitions" or
                "dependentSchemas" or
                "patternProperties" or
                "properties" => CanonicalContext.SchemaMap,

                "dependentRequired" => CanonicalContext.SetMap,

                "const" or
                "default" or
                "enum" or
                "examples" => CanonicalContext.Literal,

                _ => CanonicalContext.Schema,
            },
        };
    }

    private static CanonicalContext GetArrayItemContext(
        CanonicalContext context,
        string? propertyName)
    {
        if (context is CanonicalContext.Literal or CanonicalContext.SetMap)
        {
            return CanonicalContext.Literal;
        }

        return propertyName switch
        {
            "enum" or "required" or "type" => CanonicalContext.Literal,
            _ => CanonicalContext.Schema,
        };
    }

    private enum CanonicalContext
    {
        Schema,
        SchemaMap,
        SetMap,
        Literal,
    }
}
