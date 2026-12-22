using System.Globalization;
using System.Text;
using FamilyConnect.Core.Protocol;
using FamilyConnect.Core.Store;

namespace FamilyConnect.Core;

/// <summary>What a typed fact or instructions are, as the server would judge them (<see cref="FamilyFacts.Check"/>).</summary>
public enum FactTextKind
{
    /// <summary>Nothing once trimmed.</summary>
    Empty,

    /// <summary>Within the limit.</summary>
    Fits,

    /// <summary>Over the limit, by the server's count.</summary>
    TooLong,

    /// <summary>A control character the server refuses.</summary>
    ControlCharacter,
}

/// <summary>A judged text: what it is, and how many characters the server would count in it.</summary>
public readonly record struct FactText(FactTextKind Kind, int Count);

/// <summary>What "Add to Family Facts" puts in the field: a message's words, and whether they had to be cut.</summary>
/// <param name="Text">The words, normalised and at most <see cref="FamilyFacts.MaxFactChars"/> characters.</param>
/// <param name="WasCut">The message was longer than a fact holds. The dialog SAYS so — never cut quietly.</param>
public readonly record struct FactPrefill(string Text, bool WasCut);

/// <summary>What was being done when the server refused it.</summary>
public enum FactAction
{
    Load,
    Add,
    Remove,
    RemoveAll,
}

/// <summary>How a refusal is acted on (<see cref="FamilyFacts.Failure"/>).</summary>
public enum FactFailureKind
{
    /// <summary><c>assistant_consent_required</c>: ask the consent the app already asks.</summary>
    ConsentRequired,

    /// <summary><c>fact_not_found</c>: somebody else removed it first — read the list again, and say nothing.</summary>
    AlreadyGone,

    /// <summary>Anything else, said in <see cref="FactFailure.Words"/>.</summary>
    Message,
}

/// <summary>A refusal as the facts screens act on it; <see cref="Words"/> only for <see cref="FactFailureKind.Message"/>.</summary>
public readonly record struct FactFailure(FactFailureKind Kind, string? Words = null);

/// <summary>
/// The family's own assistant (docs/protocol.md, "The family's own assistant"): the owner's instructions, and the facts the
/// family saved for the assistant to know — held to the server's own rules before anything is sent. The same rules as
/// iOS's <c>FamilyFacts</c>, Android's <c>util/FamilyFacts</c> and the web's <c>fc_text::facts</c>.
/// </summary>
/// <remarks>
/// <para>
/// <b>COUNTED AS THE SERVER COUNTS, AFTER ITS NORMALISATION.</b> A fact is at most <see cref="MaxFactChars"/> characters and
/// the instructions at most <see cref="MaxInstructionsChars"/>, in Unicode scalar values — not UTF-16 units, which a
/// <c>TextBox</c>'s own MaxLength counts and which would stop an emoji-heavy fact the server takes — once every
/// <c>\r\n</c> and lone <c>\r</c> is one <c>\n</c> and the White_Space at both ends is gone. White_Space and "control" are
/// Rust's, the server's, through <see cref="RustChar"/>: .NET's own tables are a different Unicode version.
/// </para>
/// <para>
/// Who may do what is the protocol's: the owner adds, or every member while <c>ai_facts_editors</c> is <c>"members"</c>;
/// whoever added a fact removes it, and the owner removes any, or all.
/// </para>
/// </remarks>
public static class FamilyFacts
{
    /// <summary>The most characters one fact may hold.</summary>
    public const int MaxFactChars = 500;

    /// <summary>The most characters the family's instructions may hold.</summary>
    public const int MaxInstructionsChars = 2000;

    /// <summary><c>ai_facts_editors</c> for "Every member".</summary>
    public const string EveryMember = "members";

    /// <summary><c>ai_facts_editors</c> for "Only me", the default.</summary>
    public const string OwnerOnly = "owner";

    /// <summary>
    /// The text the server would keep: every <c>\r\n</c> and lone <c>\r</c> folded to <c>\n</c>, then the White_Space at
    /// both ends trimmed. Nothing inside is touched — a fact keeps its own line breaks and spacing.
    /// </summary>
    public static string Normalize(string? raw)
    {
        var folded = Fold(raw);
        var from = 0;
        var to = folded.Length;
        while (from < to && Rune.DecodeFromUtf16(folded.AsSpan(from), out var rune, out var used) == System.Buffers.OperationStatus.Done
               && RustChar.IsWhitespace(rune.Value))
        {
            from += used;
        }
        while (to > from && Rune.DecodeLastFromUtf16(folded.AsSpan(from, to - from), out var rune, out var used) == System.Buffers.OperationStatus.Done
               && RustChar.IsWhitespace(rune.Value))
        {
            to -= used;
        }
        return folded[from..to];
    }

    /// <summary>
    /// Every <c>\r\n</c> and lone <c>\r</c> as one <c>\n</c>, and nothing else touched — how two texts are compared while
    /// somebody types, because a WinUI text box hands its line breaks back as <c>\r</c> whatever it was given.
    /// </summary>
    public static string Fold(string? raw) =>
        string.IsNullOrEmpty(raw) ? string.Empty : raw.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');

    /// <summary>How long the server counts a text: Unicode scalar values.</summary>
    public static int Length(string text) => text.EnumerateRunes().Count();

    /// <summary>Every Cc but a line break and a tab. A <c>\r</c> never reaches this test — <see cref="Normalize"/> folded it.</summary>
    private static bool Refused(Rune rune) => RustChar.IsControl(rune.Value) && rune.Value is not '\n' and not '\t';

    /// <summary>Judge <paramref name="raw"/> against <paramref name="limit"/>, after the server's normalisation.</summary>
    public static FactText Check(string? raw, int limit)
    {
        var text = Normalize(raw);
        if (text.EnumerateRunes().Any(Refused))
        {
            return new(FactTextKind.ControlCharacter, Length(text));
        }
        var count = Length(text);
        return count == 0 ? new(FactTextKind.Empty, 0)
            : count > limit ? new(FactTextKind.TooLong, count)
            : new(FactTextKind.Fits, count);
    }

    /// <summary>Whether Add may be pressed: a fact the server will keep.</summary>
    public static bool CanAdd(string? raw) => Check(raw, MaxFactChars).Kind == FactTextKind.Fits;

    /// <summary>
    /// Whether the instructions as typed may be saved: within the limit or empty — empty is a clear — and different from
    /// what the server holds. <paramref name="stored"/> is the server's text, already normalised by it.
    /// </summary>
    public static bool CanSaveInstructions(string? draft, string? stored) =>
        Check(draft, MaxInstructionsChars).Kind is FactTextKind.Empty or FactTextKind.Fits
        && Normalize(draft) != (stored ?? string.Empty);

    /// <summary>What is wrong with a typed text, in words — null while nothing is.</summary>
    /// <param name="raw">The text as typed.</param>
    /// <param name="instructions">The instructions' field rather than a fact's: its limit and its sentence.</param>
    /// <param name="say">The reader's language.</param>
    public static string? Problem(string? raw, bool instructions, IStringCatalog say)
    {
        ArgumentNullException.ThrowIfNull(say);
        return Check(raw, instructions ? MaxInstructionsChars : MaxFactChars).Kind switch
        {
            FactTextKind.TooLong => instructions
                ? say.Get("Instructions can be at most 2,000 characters.")
                : say.Get("A fact can be at most 500 characters."),
            FactTextKind.ControlCharacter => say.Get("This text has a character in it that can't be saved."),
            _ => null,
        };
    }

    /// <summary>The counter under a field, "n / limit" — n as the server counts it.</summary>
    public static string Counter(string? raw, int limit, CultureInfo culture) =>
        string.Create(culture, $"{Length(Normalize(raw))} / {limit}");

    /// <summary>The counter as a screen reader says it: "Characters: n of limit".</summary>
    public static string CounterName(string? raw, int limit, IStringCatalog say)
    {
        ArgumentNullException.ThrowIfNull(say);
        return say.Format("Characters: %lld of %lld", Length(Normalize(raw)), limit);
    }

    /// <summary>The family's instructions as stored: none, on a server that predates them, is <c>""</c>.</summary>
    public static string Instructions(FamilyDto? family) => family?.AiInstructions ?? string.Empty;

    /// <summary>
    /// Who may add, as this client draws it: <see cref="EveryMember"/> only when the server says exactly that — anything
    /// else, and absent, is the owner alone, the safer reading.
    /// </summary>
    public static string Editors(FamilyDto? family) =>
        family?.AiFactsEditors == EveryMember ? EveryMember : OwnerOnly;

    /// <summary>
    /// Whether this member may add a fact: the server keeps facts at all (<c>assistant.facts</c>), and the member is the
    /// owner or the owner let every member add.
    /// </summary>
    public static bool MayAdd(bool serverFacts, bool owner, string? editors) =>
        serverFacts && (owner || editors == EveryMember);

    /// <summary>Whether this member may remove the fact <paramref name="addedBy"/> added: their own, or any for the owner.</summary>
    public static bool MayRemove(long addedBy, long me, bool owner) => owner || addedBy == me;

    /// <summary>Whether "Remove All Facts…" is offered: the owner's, with something to remove.</summary>
    public static bool MayRemoveAll(bool owner, int count) => owner && count > 0;

    /// <summary>
    /// Who added a fact, in a byline: "you", their name, or — once they are gone from the family — "a former member", never
    /// a number. <paramref name="name"/> is the member's name while they are still in the family, else null.
    /// </summary>
    public static string AddedBy(long addedBy, long me, string? name, IStringCatalog say)
    {
        ArgumentNullException.ThrowIfNull(say);
        if (addedBy == me)
        {
            return say.Get("Added by you");
        }
        return string.IsNullOrWhiteSpace(name)
            ? say.Get("Added by a former member")
            : say.Format("Added by %@", name.Trim());
    }

    /// <summary>
    /// The byline under a fact: who added it, then the day, where the server said when — "Added by Anna · 12/14/2026" in the
    /// reader's own date format.
    /// </summary>
    public static string Byline(AssistantFactDto fact, long me, string? name, IStringCatalog say, CultureInfo culture)
    {
        ArgumentNullException.ThrowIfNull(fact);
        var who = AddedBy(fact.AddedBy, me, name, say);
        return Times.Instant(fact.CreatedAt) is { } at
            ? $"{who} · {DateTimeOffset.FromUnixTimeMilliseconds(at).ToLocalTime().ToString("d", culture)}"
            : who;
    }

    /// <summary>
    /// Whether a message's menu offers "Add to Family Facts": for somebody who may add, on their OWN message (#262) —
    /// somebody else's words, maybe from a chat the rest of the family cannot see, are not theirs to hand to the family
    /// and its assistant, and a fact about anyone can still be typed on Family Facts — and on words: never a recording,
    /// whose words are not its body, and never a call's record, whose body is a placeholder.
    /// </summary>
    public static bool OffersFromMessage(string? body, bool isMine, bool isRecording, bool isCall, bool mayAdd) =>
        mayAdd && isMine && !isRecording && !isCall && Normalize(body).Length > 0;

    /// <summary>
    /// A message's words as a fact to edit before it is saved: normalised, and cut to <see cref="MaxFactChars"/> characters
    /// at a whole character — never halfway through an emoji or before its accent — then trimmed again.
    /// </summary>
    public static FactPrefill Prefill(string? body)
    {
        var text = Normalize(body);
        if (Length(text) <= MaxFactChars)
        {
            return new(text, false);
        }
        var kept = new StringBuilder();
        var count = 0;
        var elements = StringInfo.GetTextElementEnumerator(text);
        while (elements.MoveNext())
        {
            var grapheme = elements.GetTextElement();
            var scalars = Length(grapheme);
            if (count + scalars > MaxFactChars)
            {
                break;
            }
            kept.Append(grapheme);
            count += scalars;
        }
        return new(Normalize(kept.ToString()), true);
    }

    /// <summary>
    /// A refusal, for <paramref name="action"/>, in this client's words. A request that never arrived says so; an unknown
    /// code reads as a refusal, or as a list that did not load.
    /// </summary>
    public static FactFailure Failure(ApiError error, FactAction action, IStringCatalog say)
    {
        ArgumentNullException.ThrowIfNull(error);
        ArgumentNullException.ThrowIfNull(say);
        if (error.Transient)
        {
            return new(FactFailureKind.Message, say.Get("Can't reach the server. Try again."));
        }
        return error.Code switch
        {
            ErrorCodes.AssistantConsentRequired => new(FactFailureKind.ConsentRequired),
            ErrorCodes.FactNotFound => new(FactFailureKind.AlreadyGone),
            _ => new(FactFailureKind.Message, error.Code switch
            {
                ErrorCodes.FactsFull => say.Get("The family has as many facts as this server keeps. Remove one to make room."),
                ErrorCodes.FactsAllowanceUsed => say.Get("This family has used its allowance of facts. Remove one to make room."),
                ErrorCodes.FactsUnavailable => say.Get("This server can't keep new facts for the assistant right now."),
                ErrorCodes.NotFactAuthor => say.Get("Only whoever added a fact, or the family owner, can remove it."),
                ErrorCodes.NotFamilyOwner when action == FactAction.RemoveAll => say.Get("Only the family owner can remove every fact."),
                ErrorCodes.NotFamilyOwner => say.Get("Only the family owner can add facts now."),
                ErrorCodes.Validation => say.Get("A fact can't be empty, and can be at most 500 characters."),
                _ when action == FactAction.Load => say.Get("Couldn't load the family's facts."),
                _ => say.Get("The server refused it."),
            }),
        };
    }

    /// <summary>
    /// The owner's instructions refused, in words: never arrived, too long by the server's count, or anything else as the
    /// other assistant settings say it.
    /// </summary>
    public static string InstructionsFailure(ApiError error, IStringCatalog say)
    {
        ArgumentNullException.ThrowIfNull(error);
        ArgumentNullException.ThrowIfNull(say);
        return error.Transient ? say.Get("Can't reach the server. Try again.")
            : error.Code == ErrorCodes.Validation ? say.Get("Instructions can be at most 2,000 characters.")
            : HouseRules.AssistantFailure(error, say);
    }
}
