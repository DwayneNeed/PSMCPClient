using System.Collections;
using System.Management.Automation;
using PSMCPClient.Loader;

namespace PSMCPClient.Loader.Tests;

public sealed class PowerShellValueNormalizerTests
{
    [Fact]
    public void NormalizeArgumentsConvertsNestedPowerShellObjects()
    {
        PSObject nested = new();
        nested.Properties.Add(new PSNoteProperty("name", "sample"));
        nested.Properties.Add(new PSNoteProperty("count", 3L));
        Hashtable arguments = new()
        {
            ["options"] = nested,
            ["tags"] = new object[] { "one", "two" },
        };

        IReadOnlyDictionary<string, object?> normalized =
            PowerShellValueNormalizer.NormalizeArguments(arguments);

        IReadOnlyDictionary<string, object?> options =
            Assert.IsAssignableFrom<IReadOnlyDictionary<string, object?>>(
                normalized["options"]);
        Assert.Equal("sample", options["name"]);
        Assert.Equal(3L, options["count"]);
        Assert.Equal(
            ["one", "two"],
            Assert.IsType<object?[]>(normalized["tags"]));
    }

    [Fact]
    public void NormalizeArgumentsRejectsReferenceCycles()
    {
        Hashtable arguments = new();
        arguments["self"] = arguments;

        InvalidDataException exception = Assert.Throws<InvalidDataException>(
            () => PowerShellValueNormalizer.NormalizeArguments(arguments));

        Assert.Contains("reference cycle", exception.Message);
    }
}
