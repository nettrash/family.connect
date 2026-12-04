using FamilyConnect.Core;
using FamilyConnect.Core.Store;

namespace FamilyConnect.App.Logic;

/// <summary>
/// Device-local reaction habits for the active account (#135): what the React menu adds to the quick set — the emoji
/// the reader used last and the ones they use most.
/// </summary>
/// <remarks>
/// The rule is <c>fc_text::emoji_search</c>'s <c>usage_with</c> and <c>quick_extras</c>, ported exactly and held to
/// the <c>reaction_usage</c> vectors the Rust prints.
/// </remarks>
public sealed class ReactionUsage(Database cache, Uri server, Func<long> signedInAccount)
{
    /// <summary>
    /// How many emoji the record keeps. More than the menu can ever show, so an emoji that was used a lot is still
    /// counted after a run of others.
    /// </summary>
    public const int Limit = 32;

    /// <summary>How many "most used" emoji the menu adds after the last used one.</summary>
    public const int QuickFrequent = 3;

    // Compared as the catalogue spells them, so a quick emoji stored or picked without its variation selector is
    // still a quick emoji.
    private static readonly HashSet<string> Quick = Reactions.Quick
        .Select(ReactionSearch.CanonicalEmoji)
        .OfType<string>()
        .ToHashSet(StringComparer.Ordinal);

    private readonly ReactionUsageStore store = new(cache, server);

    public IReadOnlyList<ReactionUse> Read(long accountId)
    {
        using var held = cache.Hold();
        return IsCurrent(accountId) ? With(store.Read(accountId), string.Empty) : [];
    }

    /// <summary>What the React menu adds to the quick set for this reader, in the order it shows them.</summary>
    public IReadOnlyList<string> Extras(long accountId)
    {
        using var held = cache.Hold();
        return IsCurrent(accountId) ? QuickExtras(store.Read(accountId)) : [];
    }

    public void Record(long accountId, string emoji)
    {
        if (Addable(emoji) is null)
        {
            return;
        }

        // Keep the session check and update serialized with sign-out's cache wipe.
        using var held = cache.Hold();
        if (IsCurrent(accountId))
        {
            store.Update(accountId, saved => With(saved, emoji));
        }
    }

    /// <summary>
    /// The usage record after <paramref name="picked"/> was used once more: most recent first, each emoji once with
    /// its count.
    /// </summary>
    /// <remarks>
    /// Only what the menu could ADD is kept: an emoji in the catalogue that is not one of the quick set, which is
    /// offered anyway. Anything else in the stored list is dropped, and such a pick changes nothing — so an empty
    /// pick only cleans. Variants resolve to the exact catalogue bytes, a repeated entry keeps its first (most recent)
    /// count, and a count never wraps.
    /// </remarks>
    public static IReadOnlyList<ReactionUse> With(IReadOnlyList<ReactionUse> usage, string picked)
    {
        var chosen = Addable(picked);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var cleaned = new List<ReactionUse>();
        uint before = 0;
        foreach (var use in usage)
        {
            if (Addable(use.Emoji) is not { } emoji || use.Count == 0 || !seen.Add(emoji))
            {
                continue;
            }
            if (string.Equals(emoji, chosen, StringComparison.Ordinal))
            {
                before = use.Count;
            }
            else
            {
                cleaned.Add(new ReactionUse(emoji, use.Count));
            }
        }
        if (chosen is not null)
        {
            cleaned.Insert(0, new ReactionUse(chosen, before == uint.MaxValue ? before : before + 1));
        }
        return cleaned.Count > Limit ? cleaned.GetRange(0, Limit) : cleaned;
    }

    /// <summary>
    /// What the menu adds to the quick set: the emoji used last, then up to <see cref="QuickFrequent"/> others, the
    /// most used first. Between two used equally often, the one used more recently comes first.
    /// </summary>
    public static IReadOnlyList<string> QuickExtras(IReadOnlyList<ReactionUse> usage)
    {
        var cleaned = With(usage, string.Empty);
        if (cleaned.Count == 0)
        {
            return [];
        }
        // OrderByDescending is stable, so the stored order (most recent first) settles a tie.
        return cleaned.Skip(1)
            .OrderByDescending(use => use.Count)
            .Take(QuickFrequent)
            .Select(use => use.Emoji)
            .Prepend(cleaned[0].Emoji)
            .ToArray();
    }

    private bool IsCurrent(long accountId) => accountId > 0 && accountId == signedInAccount();

    /// <summary>The catalogue's spelling of an emoji the menu could add, or null: unknown, or in the quick set already.</summary>
    private static string? Addable(string emoji) =>
        ReactionSearch.CanonicalEmoji(emoji) is { } known && !Quick.Contains(known) ? known : null;
}
