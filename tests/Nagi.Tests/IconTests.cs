using Nagi.Rendering.Text;

namespace Nagi.Tests;

public class IconTests
{
    [Test]
    [Arguments("\uE615", true, 2)]
    [Arguments("\U000F0219", true, 2)]
    [Arguments("\uE615", false, 1)]
    [Arguments("\uE0B0", true, 0)]
    [Arguments("│", true, 0)]
    public async Task ColumnCount(string glyph, bool spare, int expected) =>
        await Assert.That(RowRenderer.IconColumns(glyph, spare)).IsEqualTo(expected);
}
