using FamilyConnect.App.Logic;
using FamilyConnect.Core;
using Xunit;

namespace FamilyConnect.App.Logic.Tests;

/// <summary>The names Narrator reads for a message, a chat-list row and an album's tile (#234).</summary>
public sealed class SpokenTests
{
    private static readonly IStringCatalog English = EnglishCatalog.Instance;

    [Fact]
    public void AMessageIsWhoThenWhat()
    {
        Assert.Equal("Anna: see you at six", Spoken.Message("Anna", "see you at six"));
        Assert.Equal("Ты: Фото", Spoken.Message(JsonCatalog.For("ru").Get("You"), JsonCatalog.For("ru").Get("Photo")));
        // Nothing to say beyond who: no dangling colon.
        Assert.Equal("Anna", Spoken.Message("Anna", ""));
    }

    [Fact]
    public void ARowSaysWhatItShowsInOrder()
    {
        Assert.Equal("Mum, 3 unread, Mentions you, see you at six, 17:03",
            Spoken.Row("Mum", 3, mentioned: true, "see you at six", "17:03", English));
        Assert.Equal("Family, No messages yet", Spoken.Row("Family", 0, mentioned: false, "No messages yet", "", English));
    }

    [Fact]
    public void ARowIsSaidInTheReadersLanguage()
    {
        var russian = JsonCatalog.For("ru");
        Assert.Equal("Мама, непрочитанных: 3, Упоминает тебя, привет, 17:03",
            Spoken.Row("Мама", 3, mentioned: true, "привет", "17:03", russian));
    }

    [Fact]
    public void ATileSaysWhereItStandsOnlyAmongSeveral()
    {
        Assert.Equal("Photo", Spoken.Tile("Photo", 0, 1, English));
        Assert.Equal("Photo, 2 of 5", Spoken.Tile("Photo", 1, 5, English));
        Assert.Equal("Video, 5 из 5", Spoken.Tile("Video", 4, 5, JsonCatalog.For("ru")));
    }
}
