namespace FamilyConnect.App.Logic;

/// <summary>
/// The window's keyboard shortcuts (#234) — the Mac's ⌘N, ⌘, and ⇧⌘B in Windows' keys — as tooltips write them, the
/// way <see cref="ComposerButton.RecordShortcut"/> is written.
/// </summary>
public static class Shortcuts
{
    /// <summary>New Group in the chats, Add Note on the board: whichever is on screen.</summary>
    public const string New = "Ctrl+N";

    public const string Settings = "Ctrl+,";

    public const string Board = "Ctrl+Shift+B";

    /// <summary>A tooltip that names its shortcut: "New Group (Ctrl+N)".</summary>
    public static string Tooltip(string name, string keys) => $"{name} ({keys})";
}
