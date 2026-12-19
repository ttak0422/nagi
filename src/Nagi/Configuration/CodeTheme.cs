using System.Text;
using Tomlyn.Serialization;

namespace Nagi.Configuration;

class CodePalette
{
    [TomlPropertyName("background")] public string? Background { get; init; }
    [TomlPropertyName("tab_background")] public string? TabBackground { get; init; }
    [TomlPropertyName("tab_foreground")] public string? TabForeground { get; init; }

    internal void AppendColors(StringBuilder output, string section)
    {
        // Only fixed keys and verified RGB digits may enter the startup command.
        void Add(string name, string? value)
        {
            if (value is null) return;
            if (value.Length != 7 || value[0] != '#' || value.AsSpan(1).ContainsAnyExcept("0123456789abcdefABCDEF"))
                throw new FormatException($"{section}.{name} must be a #RRGGBB color");
            output.Append("['").Append(name).Append("']=0x").Append(value.AsSpan(1)).Append(',');
        }

        Add("background", Background);
        Add("tab_background", TabBackground);
        Add("tab_foreground", TabForeground);
    }
}

sealed class CodeTheme : CodePalette
{
    [TomlPropertyName("dark")] public CodePalette? Dark { get; init; }
    [TomlPropertyName("light")] public CodePalette? Light { get; init; }

    internal string ToLua()
    {
        var result = new StringBuilder("{common={");
        AppendColors(result, "markdown.code");
        result.Append("},dark={");
        Dark?.AppendColors(result, "markdown.code.dark");
        result.Append("},light={");
        Light?.AppendColors(result, "markdown.code.light");
        return result.Append("}}").ToString();
    }
}
