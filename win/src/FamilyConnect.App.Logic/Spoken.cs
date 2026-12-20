using FamilyConnect.Core;

namespace FamilyConnect.App.Logic;

/// <summary>
/// What Narrator says for what the window draws as pictures of words (#234): a message, a chat-list row, a tile of an
/// album. Each gets a name made here from what it shows, so a screen reader hears what a sighted reader sees — and never a
/// type name ("Microsoft.UI.Xaml.Controls.Grid") or nothing at all. The parts are joined with punctuation alone, as the
/// link card's title and site are: a reader pauses on it in every language, and it needs no translation.
/// </summary>
public static class Spoken
{
    /// <summary>A message: who said it, then what it says — "Anna: see you at six", "You: Photo".</summary>
    public static string Message(string sender, string what) =>
        what.Length == 0 ? sender : $"{sender}: {what}";

    /// <summary>
    /// A chat-list row, in the order it is drawn: the chat's name with what is unread, "Mentions you", the last message and
    /// its time — "Mum, 3 unread, Mentions you, see you at six, 17:03".
    /// </summary>
    public static string Row(string title, int unread, bool mentioned, string preview, string time, IStringCatalog say)
    {
        var parts = new List<string> { unread > 0 ? say.Format("%@, %lld unread", title, (long)unread) : title };
        if (mentioned)
        {
            parts.Add(say.Get("Mentions you"));
        }
        if (preview.Length > 0)
        {
            parts.Add(preview);
        }
        if (time.Length > 0)
        {
            parts.Add(time);
        }
        return string.Join(", ", parts);
    }

    /// <summary>One tile of an album: what it is, and where it stands when there are several — "Photo, 2 of 5".</summary>
    public static string Tile(string what, int index, int count, IStringCatalog say) =>
        count > 1 ? $"{what}, {say.Format("%lld of %lld", (long)(index + 1), (long)count)}" : what;
}
