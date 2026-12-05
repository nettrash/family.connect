using System.Text.Json;
using FamilyConnect.Core;
using FamilyConnect.Core.Store;

namespace FamilyConnect.App.Logic.Tests;

/// <summary>
/// The reader's reaction habits (#135): the rule, held to the <c>reaction_usage</c> vectors <c>fc_text</c> printed into
/// <c>Fixtures/chat-vectors.json</c>, and the record's storage, guarded as the picker's recents are.
/// </summary>
public sealed class ReactionUsageTests
{
    private static readonly Uri Server = new("https://chat.example.test/");

    private static readonly JsonDocument Vectors = JsonDocument.Parse(
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Fixtures", "chat-vectors.json")));

    private static ReactionUse[] Usage(JsonElement pairs) =>
        [.. pairs.EnumerateArray().Select(pair => new ReactionUse(pair[0].GetString()!, pair[1].GetUInt32()))];

    private static ReactionUse[] Uses(params (string Emoji, uint Count)[] uses) =>
        [.. uses.Select(use => new ReactionUse(use.Emoji, use.Count))];

    /// <summary>Every row: the record after one more use, and what the menu adds for the record as it stood.</summary>
    [Fact]
    public void UsageCountsAndRanksAsTheOriginalDoes()
    {
        var rows = Vectors.RootElement.GetProperty("reaction_usage");
        Assert.NotEmpty(rows.EnumerateArray());
        // One count in the vectors is the largest there is: the row that proves a count never wraps.
        Assert.Contains(rows.EnumerateArray(), row => Usage(row.GetProperty("usage")).Any(use => use.Count == uint.MaxValue));
        foreach (var row in rows.EnumerateArray())
        {
            var usage = Usage(row.GetProperty("usage"));
            Assert.Equal(Usage(row.GetProperty("after")), ReactionUsage.With(usage, row.GetProperty("picked").GetString()!));
            Assert.Equal(
                row.GetProperty("extras").EnumerateArray().Select(emoji => emoji.GetString()!),
                ReactionUsage.QuickExtras(usage));
        }
    }

    [Fact]
    public void ACountNeverWrapsAndTheRecordStaysBounded()
    {
        Assert.Equal(Uses(("🔥", uint.MaxValue)), ReactionUsage.With(Uses(("🔥", uint.MaxValue)), "🔥"));

        var addable = EmojiCatalog.Categories.SelectMany(category => category.Emoji)
            .Where(emoji => !Reactions.Quick.Contains(emoji))
            .Distinct()
            .Take(ReactionUsage.Limit + 2)
            .ToArray();
        IReadOnlyList<ReactionUse> usage = [];
        foreach (var emoji in addable)
        {
            usage = ReactionUsage.With(usage, emoji);
        }

        Assert.Equal(addable.Reverse().Take(ReactionUsage.Limit), usage.Select(use => use.Emoji));
        Assert.Equal(1 + ReactionUsage.QuickFrequent, ReactionUsage.QuickExtras(usage).Count);
    }

    [Fact]
    public void UsageIsIsolatedByAccountAndServerAndRejectsAStalePicker()
    {
        using var cache = Database.OpenInMemory();
        long current = 7;
        var first = new ReactionUsage(cache, Server, () => current);
        var second = new ReactionUsage(cache, new Uri("https://other.example.test/"), () => current);
        first.Record(7, "🔥");
        Assert.Empty(second.Extras(7));
        second.Record(7, "🚀");
        Assert.Equal(["🔥"], first.Extras(7));
        Assert.Equal(["🚀"], second.Extras(7));

        current = 9;
        Assert.Empty(first.Extras(9));
        Assert.Empty(first.Extras(7));
        Assert.Empty(first.Read(7));
        first.Record(7, "🚀");
        first.Record(9, "🎉");
        Assert.Equal(["🎉"], first.Extras(9));

        current = 0;
        first.Record(0, "🎉");
        Assert.Empty(first.Extras(0));
        current = 7;
        Assert.Equal(Uses(("🔥", 1)), first.Read(7));
    }

    /// <summary>The habits and the picker's recents are two records: neither write touches the other.</summary>
    [Fact]
    public void UsageAndRecentsAreKeptApart()
    {
        using var cache = Database.OpenInMemory();
        var usage = new ReactionUsage(cache, Server, () => 7);
        var recent = new RecentReactions(cache, Server, () => 7);
        recent.Remember(7, "🎉");
        usage.Record(7, "🔥");
        usage.Record(7, "🔥");

        Assert.Equal(["🎉"], recent.Read(7));
        Assert.Equal(Uses(("🔥", 2)), usage.Read(7));
    }

    [Fact]
    public void UsageSurvivesReopeningTheCacheAndIsWipedAtSessionEnd()
    {
        var path = Path.Combine(Path.GetTempPath(), $"familyconnect-usage-{Guid.NewGuid()}.db");
        try
        {
            using (var cache = Database.Open(path))
            {
                var recorded = new ReactionUsage(cache, Server, () => 7);
                recorded.Record(7, "🔥");
                recorded.Record(7, "🚀");
                recorded.Record(7, "🔥");
            }
            using var reopened = Database.Open(path);
            var usage = new ReactionUsage(reopened, Server, () => 7);
            Assert.Equal(Uses(("🔥", 2), ("🚀", 1)), usage.Read(7));
            Assert.Equal(["🔥", "🚀"], usage.Extras(7));

            reopened.WipeAll();

            Assert.Empty(usage.Read(7));
            Assert.Empty(usage.Extras(7));
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void UsesMoveToFrontCountCanonicaliseAndSkipTheQuickSet()
    {
        using var cache = Database.OpenInMemory();
        var usage = new ReactionUsage(cache, Server, () => 7);
        usage.Record(7, "🔥");
        usage.Record(7, "☀");
        usage.Record(7, "🔥");
        // Offered anyway, or not a reaction at all: neither is a habit the menu could add.
        usage.Record(7, "👍");
        usage.Record(7, "❤");
        usage.Record(7, "not an emoji");
        usage.Record(7, "");

        Assert.Equal(Uses(("🔥", 2), ("☀️", 1)), usage.Read(7));
        Assert.Equal(["🔥", "☀️"], usage.Extras(7));
    }

    [Theory]
    [InlineData("{", new string[0])]
    [InlineData("{\"🚀\":3}", new string[0])]
    [InlineData("[\"🚀\",[\"🚀\"],[\"🎉\",\"3\"],[\"🎉\",-1],[\"🎉\",1.5],[\"🎉\",4294967296],[null,2]]", new string[0])]
    [InlineData("[[\"🚀\",3],null,[\"☀\",2],[\"🚀\",9],[\"👍\",50],[\"invalid\",4],[\"🎉\",0]]", new[] { "🚀", "☀️" })]
    public void UsageHandlesInvalidStoredData(string json, string[] expected)
    {
        using var cache = Database.OpenInMemory();
        var usage = new ReactionUsage(cache, Server, () => 7);
        usage.Record(7, "🔥");
        using var command = cache.Connection.CreateCommand();
        command.CommandText = "UPDATE meta SET value = $value";
        command.Parameters.AddWithValue("$value", json);
        Assert.Equal(1, command.ExecuteNonQuery());

        Assert.Equal(expected, usage.Read(7).Select(use => use.Emoji));
        usage.Record(7, "🔥");
        Assert.Equal(expected.Prepend("🔥"), usage.Read(7).Select(use => use.Emoji));
    }
}
