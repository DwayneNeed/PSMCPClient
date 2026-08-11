using Json.Schema;
using ModelContextProtocol.Client;
using ModelContextProtocol.Protocol;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PSMCPClient.Core;

internal static class ToolSchemaCompiler
{
    private static readonly HashSet<string> ReservedParameterNames =
        new(StringComparer.OrdinalIgnoreCase)
        {
            "AdditionalArguments",
            "Confirm",
            "Debug",
            "ErrorAction",
            "ErrorVariable",
            "InformationAction",
            "InformationVariable",
            "OutBuffer",
            "OutVariable",
            "PipelineVariable",
            "ProgressAction",
            "Raw",
            "Verbose",
            "WarningAction",
            "WarningVariable",
            "WhatIf",
        };

    public static CompiledTool[] Compile(IEnumerable<McpClientTool> tools)
    {
        ArgumentNullException.ThrowIfNull(tools);

        McpClientTool[] materialized = tools.ToArray();
        string[] generatedNames = CreateUniqueNames(
            materialized.Select(tool => tool.ProtocolTool.Name),
            "Invoke-",
            fallbackName: "Tool");

        CompiledTool[] compiled = new CompiledTool[materialized.Length];
        for (int index = 0; index < materialized.Length; index++)
        {
            compiled[index] = Compile(materialized[index], generatedNames[index]);
        }

        return compiled;
    }

    internal static SchemaCompilationResult CompileSchema(
        string toolName,
        string generatedCommandName,
        string? title,
        string? description,
        string inputSchemaJson,
        string? outputSchemaJson,
        McpToolTaskSupport taskSupport = McpToolTaskSupport.None)
    {
        JsonObject inputSchemaObject = ParseSchemaObject(
            toolName,
            inputSchemaJson,
            "input");
        RejectExternalReferences(toolName, inputSchemaObject);

        JsonSchema inputSchema = JsonSchema.FromText(
            inputSchemaJson,
            new BuildOptions { Dialect = Dialect.Draft202012 });

        JsonSchema? outputSchema = null;
        if (!string.IsNullOrWhiteSpace(outputSchemaJson))
        {
            JsonObject outputSchemaObject = ParseSchemaObject(
                toolName,
                outputSchemaJson,
                "output");
            RejectExternalReferences(toolName, outputSchemaObject);
            outputSchema = JsonSchema.FromText(
                outputSchemaJson,
                new BuildOptions { Dialect = Dialect.Draft202012 });
        }

        HashSet<string> requiredNames = GetRequiredNames(inputSchemaObject);
        List<(string Name, JsonObject Schema)> properties =
            GetProperties(toolName, inputSchemaObject);
        string[] parameterNames = CreateUniqueParameterNames(
            properties.Select(property => property.Name).ToArray());

        McpParameterDescriptor[] parameters = new McpParameterDescriptor[
            properties.Count];
        for (int index = 0; index < properties.Count; index++)
        {
            (string propertyName, JsonObject propertySchema) = properties[index];
            parameters[index] = CreateParameterDescriptor(
                propertyName,
                parameterNames[index],
                propertySchema,
                requiredNames.Contains(propertyName));
        }

        bool allowsAdditionalArguments =
            AllowsAdditionalArguments(inputSchemaObject);
        string canonicalInputSchema =
            McpContractFingerprint.CanonicalizeSchema(
                inputSchemaJson,
                includeAnnotations: true);
        string? canonicalOutputSchema =
            string.IsNullOrWhiteSpace(outputSchemaJson)
                ? null
                : McpContractFingerprint.CanonicalizeSchema(
                    outputSchemaJson,
                    includeAnnotations: true);
        string contractFingerprint =
            McpContractFingerprint.ComputeToolContractFingerprint(
                toolName,
                inputSchemaJson,
                outputSchemaJson,
                taskSupport);
        string metadataFingerprint =
            McpContractFingerprint.ComputeToolMetadataFingerprint(
                contractFingerprint,
                title,
                description,
                inputSchemaJson,
                outputSchemaJson);

        McpToolDescriptor descriptor = new(
            toolName,
            generatedCommandName,
            title,
            description,
            canonicalInputSchema,
            canonicalOutputSchema,
            taskSupport,
            contractFingerprint,
            metadataFingerprint,
            parameters,
            allowsAdditionalArguments);

        return new SchemaCompilationResult(
            descriptor,
            inputSchema,
            outputSchema);
    }

    private static CompiledTool Compile(
        McpClientTool tool,
        string generatedCommandName)
    {
        string inputSchemaJson = tool.ProtocolTool.InputSchema.GetRawText();
        string? outputSchemaJson =
            tool.ProtocolTool.OutputSchema?.GetRawText();

        SchemaCompilationResult schema = CompileSchema(
            tool.ProtocolTool.Name,
            generatedCommandName,
            tool.Title,
            tool.ProtocolTool.Description,
            inputSchemaJson,
            outputSchemaJson,
            tool.ProtocolTool.Execution?.TaskSupport switch
            {
                ToolTaskSupport.Optional => McpToolTaskSupport.Optional,
                ToolTaskSupport.Required => McpToolTaskSupport.Required,
                _ => McpToolTaskSupport.None,
            });

        return new CompiledTool(
            tool,
            schema.Descriptor,
            schema.InputSchema,
            schema.OutputSchema);
    }

    private static JsonObject ParseSchemaObject(
        string toolName,
        string schemaJson,
        string schemaRole)
    {
        JsonNode? node;
        try
        {
            node = JsonNode.Parse(schemaJson);
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException(
                $"Tool '{toolName}' has invalid {schemaRole} JSON Schema.",
                exception);
        }

        return node as JsonObject
            ?? throw new InvalidDataException(
                $"Tool '{toolName}' has a non-object {schemaRole} JSON Schema.");
    }

    private static void RejectExternalReferences(
        string toolName,
        JsonNode node)
    {
        if (node is JsonObject jsonObject)
        {
            if (jsonObject["$ref"]?.GetValue<string>() is { } reference &&
                !reference.StartsWith('#'))
            {
                throw new InvalidDataException(
                    $"Tool '{toolName}' uses unsupported external schema reference '{reference}'.");
            }

            foreach ((_, JsonNode? child) in jsonObject)
            {
                if (child is not null)
                {
                    RejectExternalReferences(toolName, child);
                }
            }
        }
        else if (node is JsonArray jsonArray)
        {
            foreach (JsonNode? child in jsonArray)
            {
                if (child is not null)
                {
                    RejectExternalReferences(toolName, child);
                }
            }
        }
    }

    private static HashSet<string> GetRequiredNames(JsonObject schema)
    {
        HashSet<string> required = new(StringComparer.Ordinal);
        if (schema["required"] is not JsonArray requiredArray)
        {
            return required;
        }

        foreach (JsonNode? node in requiredArray)
        {
            if (node?.GetValue<string>() is { } name)
            {
                required.Add(name);
            }
        }

        return required;
    }

    private static List<(string Name, JsonObject Schema)> GetProperties(
        string toolName,
        JsonObject schema)
    {
        List<(string Name, JsonObject Schema)> properties = [];
        if (schema["properties"] is not JsonObject propertiesObject)
        {
            return properties;
        }

        HashSet<string> names = new(StringComparer.Ordinal);
        foreach ((string name, JsonNode? propertyNode) in propertiesObject)
        {
            if (!names.Add(name))
            {
                throw new InvalidDataException(
                    $"Tool '{toolName}' defines duplicate property '{name}'.");
            }

            if (propertyNode is not JsonObject propertySchema)
            {
                throw new InvalidDataException(
                    $"Tool '{toolName}' property '{name}' has a non-object schema.");
            }

            properties.Add((name, propertySchema));
        }

        // Server property order must not affect generated parameter order or
        // catalogs produced from equivalent schemas.
        return properties
            .OrderBy(property => property.Name, StringComparer.Ordinal)
            .ToList();
    }

    private static McpParameterDescriptor CreateParameterDescriptor(
        string originalName,
        string powerShellName,
        JsonObject schema,
        bool isRequired)
    {
        (string? primaryType, bool allowsNull) = GetPrimaryType(schema);
        PowerShellParameterKind kind = GetParameterKind(primaryType, schema);
        string? description = schema["description"]?.GetValue<string>();
        string[] allowedValues = GetAllowedStringValues(schema);

        // PowerShell ValidateSet is case-insensitive while JSON Schema enum is
        // case-sensitive. Do not emit a misleading ValidateSet when two legal
        // JSON values differ only by case; schema validation still applies.
        if (allowedValues
            .GroupBy(value => value, StringComparer.OrdinalIgnoreCase)
            .Any(group => group.Count() > 1))
        {
            allowedValues = [];
        }

        return new McpParameterDescriptor(
            originalName,
            powerShellName,
            kind,
            isRequired,
            allowsNull,
            description,
            allowedValues,
            GetDouble(schema, "minimum"),
            GetDouble(schema, "maximum"),
            GetInt32(schema, "minLength"),
            GetInt32(schema, "maxLength"));
    }

    private static (string? PrimaryType, bool AllowsNull) GetPrimaryType(
        JsonObject schema)
    {
        if (schema["type"] is JsonValue typeValue &&
            typeValue.TryGetValue(out string? scalarType))
        {
            return (scalarType, false);
        }

        if (schema["type"] is JsonArray typeArray)
        {
            string[] types = typeArray
                .Select(node => node?.GetValue<string>())
                .Where(type => type is not null)
                .Cast<string>()
                .ToArray();

            string[] nonNullTypes = types
                .Where(type => !string.Equals(
                    type,
                    "null",
                    StringComparison.Ordinal))
                .ToArray();

            return (
                nonNullTypes.Length == 1 ? nonNullTypes[0] : null,
                types.Length != nonNullTypes.Length);
        }

        if (schema["enum"] is JsonArray enumArray &&
            enumArray.All(node => node is JsonValue value &&
                                  value.TryGetValue(out string? _)))
        {
            return ("string", false);
        }

        return (null, false);
    }

    private static PowerShellParameterKind GetParameterKind(
        string? primaryType,
        JsonObject schema)
    {
        return primaryType switch
        {
            "string" => PowerShellParameterKind.Text,
            "integer" => PowerShellParameterKind.WholeNumber,
            "number" => PowerShellParameterKind.Number,
            "boolean" => PowerShellParameterKind.BooleanValue,
            "object" => PowerShellParameterKind.Dictionary,
            "array" => GetArrayKind(schema["items"] as JsonObject),
            _ => PowerShellParameterKind.AnyValue,
        };
    }

    private static PowerShellParameterKind GetArrayKind(JsonObject? itemSchema)
    {
        if (itemSchema is null)
        {
            return PowerShellParameterKind.ComplexArray;
        }

        (string? itemType, _) = GetPrimaryType(itemSchema);
        return itemType switch
        {
            "string" => PowerShellParameterKind.TextArray,
            "integer" => PowerShellParameterKind.WholeNumberArray,
            "number" => PowerShellParameterKind.NumberArray,
            "boolean" => PowerShellParameterKind.BooleanArray,
            _ => PowerShellParameterKind.ComplexArray,
        };
    }

    private static string[] GetAllowedStringValues(JsonObject schema)
    {
        if (schema["enum"] is not JsonArray enumArray)
        {
            return [];
        }

        List<string> values = [];
        foreach (JsonNode? enumValue in enumArray)
        {
            if (enumValue is not JsonValue value ||
                !value.TryGetValue(out string? stringValue) ||
                stringValue is null)
            {
                return [];
            }

            values.Add(stringValue);
        }

        return values.ToArray();
    }

    private static double? GetDouble(JsonObject schema, string propertyName)
    {
        return schema[propertyName] is JsonValue value &&
               value.TryGetValue(out double number)
            ? number
            : null;
    }

    private static int? GetInt32(JsonObject schema, string propertyName)
    {
        return schema[propertyName] is JsonValue value &&
               value.TryGetValue(out int number)
            ? number
            : null;
    }

    private static bool AllowsAdditionalArguments(JsonObject schema)
    {
        if (schema["patternProperties"] is JsonObject patternProperties &&
            patternProperties.Count > 0)
        {
            return true;
        }

        return schema["additionalProperties"] switch
        {
            JsonValue value when value.TryGetValue(out bool allowed) => allowed,
            JsonObject => true,
            null => true,
            _ => false,
        };
    }

    private static string[] CreateUniqueParameterNames(string[] originalNames)
    {
        string[] baseNames = originalNames
            .Select(name => SanitizeIdentifier(name, "Value"))
            .ToArray();
        HashSet<string> collisions = baseNames
            .GroupBy(name => name, StringComparer.OrdinalIgnoreCase)
            .Where(group => group.Count() > 1)
            .Select(group => group.Key)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        string[] uniqueNames = new string[originalNames.Length];
        for (int index = 0; index < originalNames.Length; index++)
        {
            string baseName = baseNames[index];
            uniqueNames[index] =
                ReservedParameterNames.Contains(baseName) ||
                collisions.Contains(baseName)
                    ? $"{baseName}{CreateStableSuffix(originalNames[index])}"
                    : baseName;
        }

        return uniqueNames;
    }

    private static string[] CreateUniqueNames(
        IEnumerable<string> originalNames,
        string prefix,
        string fallbackName)
    {
        string[] originals = originalNames.ToArray();
        string[] baseNames = originals
            .Select(name => $"{prefix}{SanitizeIdentifier(name, fallbackName)}")
            .ToArray();
        HashSet<string> collisions = baseNames
            .GroupBy(name => name, StringComparer.OrdinalIgnoreCase)
            .Where(group => group.Count() > 1)
            .Select(group => group.Key)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        string[] uniqueNames = new string[originals.Length];
        for (int index = 0; index < originals.Length; index++)
        {
            uniqueNames[index] = collisions.Contains(baseNames[index])
                ? $"{baseNames[index]}{CreateStableSuffix(originals[index])}"
                : baseNames[index];
        }

        return uniqueNames;
    }

    private static string SanitizeIdentifier(
        string value,
        string fallbackName)
    {
        StringBuilder builder = new();
        bool capitalizeNext = true;

        foreach (char character in value)
        {
            if (!char.IsAsciiLetterOrDigit(character))
            {
                capitalizeNext = true;
                continue;
            }

            builder.Append(
                capitalizeNext
                    ? char.ToUpperInvariant(character)
                    : character);
            capitalizeNext = false;
        }

        if (builder.Length == 0)
        {
            builder.Append(fallbackName);
        }
        else if (char.IsDigit(builder[0]))
        {
            builder.Insert(0, fallbackName);
        }

        return builder.ToString();
    }

    private static string CreateStableSuffix(string value)
    {
        // Use the original case-sensitive MCP name so collision resolution is
        // deterministic across discovery order and client processes.
        byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(value));
        return Convert.ToHexString(hash.AsSpan(0, 4));
    }
}

internal sealed record CompiledTool(
    McpClientTool ClientTool,
    McpToolDescriptor Descriptor,
    JsonSchema InputSchema,
    JsonSchema? OutputSchema);

internal sealed record SchemaCompilationResult(
    McpToolDescriptor Descriptor,
    JsonSchema InputSchema,
    JsonSchema? OutputSchema);
