using FamilyConnect.App.Logic;
using Xunit;

namespace FamilyConnect.App.Logic.Tests;

/// <summary>The shortcuts' tooltips (#234): the name, then the keys, as the record button's are written.</summary>
public sealed class ShortcutsTests
{
    [Fact]
    public void ATooltipNamesItsKeys()
    {
        Assert.Equal("New Group (Ctrl+N)", Shortcuts.Tooltip("New Group", Shortcuts.New));
        Assert.Equal("Einstellungen (Ctrl+,)", Shortcuts.Tooltip("Einstellungen", Shortcuts.Settings));
        Assert.Equal("Board (Ctrl+Shift+B)", Shortcuts.Tooltip("Board", Shortcuts.Board));
    }
}
