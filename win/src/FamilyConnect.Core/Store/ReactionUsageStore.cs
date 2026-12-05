using System.Globalization;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace FamilyConnect.Core.Store;

/// <summary>One emoji the reader has reacted with, and how many times (#135).</summary>
public readonly record struct ReactionUse(string Emoji, uint Count);

/// <summary>
/// Device-local reaction habits (#135) — what the reader reacted with, most recent first, and how often — scoped to the
/// server and account and wiped at sign-out, beside the picker's recents and under a key of its own.
/// </summary>
public sealed class ReactionUsageStore(Database cache, Uri server)
{
    public IReadOnlyList<ReactionUse> Read(long accountId)
    {
        using var held = cache.Hold();
        return ReadSaved(Key(accountId));
    }

    /// <summary>Apply the usage rule in the same cache operation as the read, so two uses cannot both count from one record.</summary>
    public void Update(long accountId, Func<IReadOnlyList<ReactionUse>, IReadOnlyList<ReactionUse>> update)
    {
        using var held = cache.Hold();
        var key = Key(accountId);
        var usage = update(ReadSaved(key));
        try
        {
            using var command = cache.Connection.CreateCommand();
            command.CommandText = """
                INSERT INTO meta (key, value) VALUES ($key, $value)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """;
            command.Parameters.AddWithValue("$key", key);
            // [[emoji, count], …]: the shape the oracle's vectors write a record in.
            command.Parameters.AddWithValue(
                "$value", JsonSerializer.Serialize(usage.Select(use => new object[] { use.Emoji, use.Count })));
            command.ExecuteNonQuery();
        }
        catch (SqliteException)
        {
            // A failed local habit write must never prevent the reaction action.
        }
    }

    private string Key(long accountId) =>
        $"reaction-usage:{server.AbsoluteUri}\n{accountId.ToString(CultureInfo.InvariantCulture)}";

    private IReadOnlyList<ReactionUse> ReadSaved(string key)
    {
        try
        {
            using var command = cache.Connection.CreateCommand();
            command.CommandText = "SELECT value FROM meta WHERE key = $key";
            command.Parameters.AddWithValue("$key", key);
            if (command.ExecuteScalar() is not string json)
            {
                return [];
            }
            using var saved = JsonDocument.Parse(json);
            if (saved.RootElement.ValueKind != JsonValueKind.Array)
            {
                return [];
            }
            // Entry by entry: one pair that is not an emoji and a count costs that pair, not the whole record.
            var usage = new List<ReactionUse>();
            foreach (var pair in saved.RootElement.EnumerateArray())
            {
                if (pair.ValueKind == JsonValueKind.Array && pair.GetArrayLength() == 2
                    && pair[0].ValueKind == JsonValueKind.String && pair[1].ValueKind == JsonValueKind.Number
                    && pair[1].TryGetUInt32(out var count))
                {
                    usage.Add(new ReactionUse(pair[0].GetString()!, count));
                }
            }
            return usage;
        }
        catch (Exception error) when (error is JsonException or SqliteException)
        {
            return [];
        }
    }
}
