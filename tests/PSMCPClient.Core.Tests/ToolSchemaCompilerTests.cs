namespace PSMCPClient.Core.Tests;

public sealed class ToolSchemaCompilerTests
{
    [Fact]
    public void CompileSchemaMapsRootPropertiesToPowerShellParameters()
    {
        const string schema =
            """
            {
              "type": "object",
              "properties": {
                "message": {
                  "type": "string",
                  "description": "Message to echo.",
                  "minLength": 1,
                  "maxLength": 20
                },
                "count": {
                  "type": "integer",
                  "minimum": 1,
                  "maximum": 5
                },
                "enabled": { "type": ["boolean", "null"] },
                "tags": {
                  "type": "array",
                  "items": { "type": "string" }
                },
                "options": { "type": "object" }
              },
              "required": ["message", "count"],
              "additionalProperties": false
            }
            """;

        SchemaCompilationResult result = ToolSchemaCompiler.CompileSchema(
            "echo",
            "Invoke-Echo",
            null,
            null,
            schema,
            null);

        Assert.False(result.Descriptor.AllowsAdditionalArguments);
        Assert.Equal(
            McpToolTaskSupport.None,
            result.Descriptor.TaskSupport);
        Assert.Equal(
            McpFingerprintAlgorithms.Current,
            McpContractFingerprint.Algorithm);
        Assert.NotEmpty(result.Descriptor.ContractFingerprint);
        Assert.NotEmpty(result.Descriptor.MetadataFingerprint);
        Assert.Collection(
            result.Descriptor.Parameters,
            parameter =>
            {
                Assert.Equal("Count", parameter.PowerShellName);
                Assert.Equal(PowerShellParameterKind.WholeNumber, parameter.Kind);
                Assert.True(parameter.IsRequired);
                Assert.Equal(1, parameter.Minimum);
                Assert.Equal(5, parameter.Maximum);
            },
            parameter =>
            {
                Assert.Equal("Enabled", parameter.PowerShellName);
                Assert.Equal(PowerShellParameterKind.BooleanValue, parameter.Kind);
                Assert.True(parameter.AllowsNull);
            },
            parameter =>
            {
                Assert.Equal("Message", parameter.PowerShellName);
                Assert.Equal(PowerShellParameterKind.Text, parameter.Kind);
                Assert.True(parameter.IsRequired);
                Assert.Equal(1, parameter.MinimumLength);
                Assert.Equal(20, parameter.MaximumLength);
            },
            parameter =>
            {
                Assert.Equal("Options", parameter.PowerShellName);
                Assert.Equal(
                    PowerShellParameterKind.Dictionary,
                    parameter.Kind);
            },
            parameter =>
            {
                Assert.Equal("Tags", parameter.PowerShellName);
                Assert.Equal(
                    PowerShellParameterKind.TextArray,
                    parameter.Kind);
            });
    }

    [Fact]
    public void CompileSchemaDeconflictsReservedAndCaseInsensitiveNames()
    {
        const string schema =
            """
            {
              "type": "object",
              "properties": {
                "raw": { "type": "string" },
                "foo-bar": { "type": "string" },
                "foo_bar": { "type": "string" }
              }
            }
            """;

        SchemaCompilationResult result = ToolSchemaCompiler.CompileSchema(
            "collisions",
            "Invoke-Collisions",
            null,
            null,
            schema,
            null);

        string[] names = result.Descriptor.Parameters
            .Select(parameter => parameter.PowerShellName)
            .ToArray();

        Assert.All(names, name => Assert.NotEqual("Raw", name));
        Assert.Equal(
            names.Length,
            names.Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.All(names, name => Assert.Matches("^[A-Za-z][A-Za-z0-9]*$", name));
    }

    [Fact]
    public void CompileSchemaRejectsExternalReferences()
    {
        const string schema =
            """
            {
              "type": "object",
              "properties": {
                "value": {
                  "$ref": "https://example.com/schema.json"
                }
              }
            }
            """;

        InvalidDataException exception = Assert.Throws<InvalidDataException>(
            () => ToolSchemaCompiler.CompileSchema(
                "external",
                "Invoke-External",
                null,
                null,
                schema,
                null));

        Assert.Contains("external schema reference", exception.Message);
    }

    [Fact]
    public void CompileSchemaAvoidsValidateSetForCaseCollidingEnum()
    {
        const string schema =
            """
            {
              "type": "object",
              "properties": {
                "mode": {
                  "type": "string",
                  "enum": ["Fast", "fast"]
                }
              }
            }
            """;

        SchemaCompilationResult result = ToolSchemaCompiler.CompileSchema(
            "enum",
            "Invoke-Enum",
            null,
            null,
            schema,
            null);

        Assert.Empty(result.Descriptor.Parameters[0].AllowedValues);
    }

    [Fact]
    public void CompileSchemaProducesStableVersionedFingerprints()
    {
        const string firstSchema =
            """
            {
              "type": "object",
              "required": ["message", "count"],
              "properties": {
                "message": {
                  "description": "Message text.",
                  "type": ["string", "null"]
                },
                "count": {
                  "minimum": 1.0,
                  "type": "integer"
                }
              }
            }
            """;
        const string reorderedSchema =
            """
            {
              "properties": {
                "count": {
                  "type": "integer",
                  "minimum": 1
                },
                "message": {
                  "type": ["null", "string"],
                  "description": "Message text."
                }
              },
              "required": ["count", "message"],
              "type": "object"
            }
            """;

        SchemaCompilationResult first = ToolSchemaCompiler.CompileSchema(
            "stable",
            "Invoke-StableOne",
            "Stable",
            "Description",
            firstSchema,
            null);
        SchemaCompilationResult reordered = ToolSchemaCompiler.CompileSchema(
            "stable",
            "Invoke-StableTwo",
            "Stable",
            "Description",
            reorderedSchema,
            null);
        SchemaCompilationResult changedMetadata =
            ToolSchemaCompiler.CompileSchema(
                "stable",
                "Invoke-StableThree",
                "Stable",
                "Changed description",
                reorderedSchema,
                null);
        SchemaCompilationResult changedContract =
            ToolSchemaCompiler.CompileSchema(
                "stable",
                "Invoke-StableFour",
                "Stable",
                "Description",
                reorderedSchema.Replace(
                    "\"minimum\": 1",
                    "\"minimum\": 2",
                    StringComparison.Ordinal),
                null);

        Assert.Equal(
            first.Descriptor.ContractFingerprint,
            reordered.Descriptor.ContractFingerprint);
        Assert.Equal(
            first.Descriptor.MetadataFingerprint,
            reordered.Descriptor.MetadataFingerprint);
        Assert.Equal(
            "ec405fde056119f855b84feac2df4814faea01e48adb93949ffaf72bf083bd3c",
            first.Descriptor.ContractFingerprint);
        Assert.Equal(
            "2778e7a83e9cd78041d8f94cb01b5702608bc5bcf013d79cc7208c16be2094ff",
            first.Descriptor.MetadataFingerprint);
        Assert.Equal(
            first.Descriptor.ContractFingerprint,
            changedMetadata.Descriptor.ContractFingerprint);
        Assert.NotEqual(
            first.Descriptor.MetadataFingerprint,
            changedMetadata.Descriptor.MetadataFingerprint);
        Assert.NotEqual(
            first.Descriptor.ContractFingerprint,
            changedContract.Descriptor.ContractFingerprint);
        Assert.Equal(
            ["Count", "Message"],
            first.Descriptor.Parameters
                .Select(parameter => parameter.PowerShellName)
                .ToArray());
    }

    [Fact]
    public void CompileSchemaIncludesTaskRequirementInContractFingerprint()
    {
        const string schema = """{"type":"object"}""";

        SchemaCompilationResult optional = ToolSchemaCompiler.CompileSchema(
            "task",
            "Invoke-Task",
            null,
            null,
            schema,
            null,
            McpToolTaskSupport.Optional);
        SchemaCompilationResult required = ToolSchemaCompiler.CompileSchema(
            "task",
            "Invoke-Task",
            null,
            null,
            schema,
            null,
            McpToolTaskSupport.Required);

        Assert.NotEqual(
            optional.Descriptor.ContractFingerprint,
            required.Descriptor.ContractFingerprint);
    }

    [Fact]
    public void CompileSchemaFingerprintsAnnotationNamedProperties()
    {
        const string textProperties =
            """
            {
              "type": "object",
              "properties": {
                "title": { "type": "string" },
                "description": { "type": "string" }
              },
              "required": ["title"]
            }
            """;
        const string numericProperties =
            """
            {
              "type": "object",
              "properties": {
                "title": { "type": "integer" },
                "description": { "type": "string" }
              },
              "required": ["title"]
            }
            """;

        SchemaCompilationResult text = ToolSchemaCompiler.CompileSchema(
            "annotations",
            "Invoke-Annotations",
            null,
            null,
            textProperties,
            null);
        SchemaCompilationResult numeric = ToolSchemaCompiler.CompileSchema(
            "annotations",
            "Invoke-Annotations",
            null,
            null,
            numericProperties,
            null);

        Assert.NotEqual(
            text.Descriptor.ContractFingerprint,
            numeric.Descriptor.ContractFingerprint);
    }
}
