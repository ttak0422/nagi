using MessagePack;
using Nagi.Neovim;

namespace Nagi.Tests;

public class FloatFrameTests : IDisposable
{
    readonly Grid grid;
    bool[] dirty = [];

    public FloatFrameTests() => grid = new Grid((g, _) =>
    {
        g.Compose(16);
        dirty = g.Dirty.ToArray();
    });

    public void Dispose() => grid.Graphics.Dispose();

    void Redraw(string events)
    {
        dirty = [];
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson($"[{events},[\"flush\",[]]]"));
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
    }

    // Neovim can send margins before the float is positioned. Include a winbar,
    // a remapped border color and a title containing a literal horizontal line.
    void Open(string corners = "┌┐└┘", string group = "FloatBorder", string lines = "─│") => Redraw($$"""
        ["grid_resize",[1,40,24]],
        ["win_viewport_margins",[2,1001,2,1,1,1]],
        ["hl_attr_define",
          [7,{}, {},[{"ui_name":"NormalFloat"},{"ui_name":"{{group}}","hi_name":"CustomColor"}]],
          [8,{}, {},[{"ui_name":"FloatTitle"}]],
          [9,{}, {},[{"ui_name":"FloatFooter"}]],
          [10,{"foreground":100}, {},[{"ui_name":"FloatBorder"}]]],
        ["grid_resize",[2,7,5]],
        ["win_float_pos",[2,1001,"NW",1,3,4,true,50,1,3,4]],
        ["grid_line",
          [2,0,0,[["{{corners[0]}}",7],["{{lines[0]}}"],["T",8],["─"],["{{lines[0]}}",7,2],["{{corners[1]}}"]],false],
          [2,1,0,[["{{lines[1]}}",7],[" ",0,5],["{{lines[1]}}",7]],false],
          [2,2,0,[["{{lines[1]}}",7],[" ",0,5],["{{lines[1]}}",7]],false],
          [2,3,0,[["{{lines[1]}}",7],[" ",0,5],["{{lines[1]}}",7]],false],
          [2,4,0,[["{{corners[2]}}",7],["{{lines[0]}}",7,3],["F",9],["{{lines[0]}}",7],["{{corners[3]}}"]],false]]
        """);

    [Test]
    [Arguments("┌┐└┘", "─│", "Single")]
    [Arguments("╭╮╰╯", "─│", "Rounded")]
    [Arguments("┏┓┗┛", "━┃", "Bold")]
    [Arguments("╔╗╚╝", "═║", "Double")]
    [Arguments("    ", "  ", "Solid")]
    public async Task RecognizesStandardFramesWithoutChangingTitleCells(string corners, string lines, string expected)
    {
        Open(corners, lines: lines);
        var window = grid.Layers.Single();
        await Assert.That(window.Frame.Kind.ToString()).IsEqualTo(expected);
        await Assert.That(window.Frame.Style).IsEqualTo(7);
        await Assert.That(window[0][3]).IsEqualTo(new Cell("─", 8));
        await Assert.That(window[4][4]).IsEqualTo(new Cell("F", 9));
    }

    [Test]
    public async Task BoxCharactersAloneDoNotMakeAFrame()
    {
        Open(group: "NormalFloat");
        await Assert.That(grid.Layers.Single().Frame.Kind).IsEqualTo(FrameKind.Cells);
    }

    [Test]
    public async Task UnhighlightedTitleKeepsTheFrame()
    {
        Open();
        Redraw("""["grid_line",[2,0,2,[["H",0],["─"]],false]]""");
        await Assert.That(grid.Layers.Single().Frame.Kind).IsEqualTo(FrameKind.Single);
    }

    [Test]
    public async Task ShadowAcceptsFooterButRejectsCustomSide()
    {
        Redraw("""
            ["grid_resize",[1,40,24],[2,6,3]],
            ["win_viewport_margins",[2,1001,0,1,0,1]],
            ["win_float_pos",[2,1001,"NW",1,3,4,true,50,1,3,4]],
            ["hl_attr_define",
              [7,{"blend":46}, {},[{"hi_name":"FloatShadow","ui_name":"FloatBorder"}]],
              [8,{"blend":100}, {},[{"ui_name":"FloatBorder","hi_name":"FloatShadowThrough"}]],
              [9,{}, {},[{"ui_name":"FloatFooter"}]]],
            ["grid_line",
              [2,0,0,[[" ",0,5],[" ",8]],false],
              [2,1,0,[[" ",0,5],[" ",7]],false],
              [2,2,0,[[" ",8],[" ",7],["F",9],[" ",7,3]],false]]
            """);
        var window = grid.Layers.Single();
        await Assert.That(window.Frame).IsEqualTo(new FloatFrame(FrameKind.Shadow, 7, 8));
        await Assert.That(window.FrameOutset).IsZero();
        await Assert.That(grid.Blend(window.Frame.Style)).IsEqualTo(46);
        Redraw("""["grid_line",[2,1,5,[["│",7]],false]]""");
        await Assert.That(window.Frame.Kind).IsEqualTo(FrameKind.Cells);
    }

    [Test]
    [Arguments("""["win_viewport_margins",[2,1001,0,0,0,0]]""")]
    [Arguments("""["win_viewport_margins",[2,1001,1,1,0,1]]""")]
    [Arguments("""["win_pos",[2,1001,3,4,7,5]]""")]
    [Arguments("""["grid_line",[2,2,6,[["!",7]],false]]""")]
    [Arguments("""["grid_line",[2,0,1,[["━",7]],false]]""")]
    [Arguments("""["grid_line",[2,4,1,[["─",10,3]],false]]""")]
    public async Task LosingTheFrameRepaintsItsOldBounds(string update)
    {
        Open();
        Redraw(update);
        await Assert.That(grid.Layers.Single().Frame.Kind).IsEqualTo(FrameKind.Cells);
        await Assert.That(dirty[3..8]).DoesNotContain(false);
    }

    [Test]
    public async Task OnlyMovingTheFloatInvalidatesBothShadows()
    {
        Open();
        Redraw("""["grid_line",[2,2,2,[["x",0]],false]]""");
        await Assert.That(dirty.Count(row => row)).IsEqualTo(1);
        await Assert.That(dirty[5]).IsTrue();
        Redraw("""["win_float_pos",[2,1001,"NW",1,15,4,true,50,1,15,4]]""");
        await Assert.That(dirty[2..9]).DoesNotContain(false);
        await Assert.That(dirty[14..21]).DoesNotContain(false);
    }
}
