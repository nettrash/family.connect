using System.Globalization;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;

namespace FamilyConnect.Core.Tests.Text;

/// <summary>
/// The family's own assistant (docs/protocol.md, "The family's own assistant"): the rules every client holds a fact and the
/// owner's instructions to before anything is sent — the same cases as iOS's FamilyFactsTests, Android's FamilyFactsTest
/// and the web's fc_text::facts.
/// </summary>
public class FamilyFactsTests
{
    private static readonly IStringCatalog Say = EnglishCatalog.Instance;

    [Fact]
    public void TheTextIsNormalisedAsTheServerNormalisesIt()
    {
        Assert.Equal("one\ntwo\nthree", FamilyFacts.Normalize("  one\r\ntwo\rthree \n"));
        // Unicode White_Space at the ends, not only ASCII: a no-break space and an ideographic space go; inner spacing stays.
        Assert.Equal("a  b", FamilyFacts.Normalize(" a  b　"));
        Assert.Equal(string.Empty, FamilyFacts.Normalize("\t\n "));
        Assert.Equal(string.Empty, FamilyFacts.Normalize(null));
        // U+200B is not White_Space: the server keeps it, so it is not trimmed here either.
        Assert.Equal("​x", FamilyFacts.Normalize("​x "));
        // Folding alone touches nothing but the line breaks — what a text box hands back as \r.
        Assert.Equal(" a\nb\n ", FamilyFacts.Fold(" a\r\nb\r "));
    }

    [Fact]
    public void CharactersAreCountedAsTheServerCountsThem()
    {
        // Scalars, not UTF-16 units and not bytes: an emoji outside the BMP is one, a family emoji its seven scalars.
        Assert.Equal(1, FamilyFacts.Length("ж"));
        Assert.Equal(1, FamilyFacts.Length("🙂"));
        Assert.Equal(7, FamilyFacts.Length("👨‍👩‍👧‍👦"));
    }

    [Fact]
    public void AFactFitsUpTo500AndNotOneMore()
    {
        Assert.Equal(new FactText(FactTextKind.Fits, 500), FamilyFacts.Check(new string('a', 500), FamilyFacts.MaxFactChars));
        Assert.Equal(new FactText(FactTextKind.TooLong, 501), FamilyFacts.Check(new string('a', 501), FamilyFacts.MaxFactChars));
        // Counted after the trim: 500 characters with spaces round them fit.
        Assert.True(FamilyFacts.CanAdd("  " + new string('a', 500) + "\n"));
        // 500 emoji are 1 000 UTF-16 units — and still one fact.
        Assert.True(FamilyFacts.CanAdd(string.Concat(Enumerable.Repeat("🙂", 500))));
        Assert.False(FamilyFacts.CanAdd(string.Concat(Enumerable.Repeat("🙂", 501))));
        Assert.Equal(FactTextKind.Empty, FamilyFacts.Check(" \r\n\t", FamilyFacts.MaxFactChars).Kind);
        Assert.False(FamilyFacts.CanAdd(""));
    }

    [Fact]
    public void LineBreaksAndTabsAreKeptAndNoOtherControlCharacter()
    {
        Assert.True(FamilyFacts.CanAdd("Mia:\tpeanuts\r\nLeo: none"));
        Assert.Equal(FactTextKind.ControlCharacter, FamilyFacts.Check("bell\u0007", FamilyFacts.MaxFactChars).Kind);
        Assert.Equal(FactTextKind.ControlCharacter, FamilyFacts.Check("a\u0085b", FamilyFacts.MaxFactChars).Kind);
        // A format character is not a control character: the server keeps a zero-width joiner.
        Assert.True(FamilyFacts.CanAdd("a‍b"));
        Assert.Equal("This text has a character in it that can't be saved.", FamilyFacts.Problem("a\u0000", false, Say));
    }

    [Fact]
    public void TheInstructionsSaveWithinTheirLimitAndOnlyWhenChanged()
    {
        Assert.True(FamilyFacts.CanSaveInstructions(new string('x', 2000), ""));
        Assert.False(FamilyFacts.CanSaveInstructions(new string('x', 2001), ""));
        // Empty clears them — a change while there are some, nothing to send while there are none.
        Assert.True(FamilyFacts.CanSaveInstructions("  ", "Be brief."));
        Assert.False(FamilyFacts.CanSaveInstructions("", ""));
        // The same words as stored, as a text box hands them back, are not a change.
        Assert.False(FamilyFacts.CanSaveInstructions("Be brief.\rUse metric. ", "Be brief.\nUse metric."));
        Assert.False(FamilyFacts.CanSaveInstructions("a\u0001", ""));
        Assert.Equal("Instructions can be at most 2,000 characters.", FamilyFacts.Problem(new string('x', 2001), true, Say));
        Assert.Equal("A fact can be at most 500 characters.", FamilyFacts.Problem(new string('x', 501), false, Say));
        Assert.Null(FamilyFacts.Problem("fine", false, Say));
        Assert.Null(FamilyFacts.Problem("", true, Say));
    }

    [Fact]
    public void TheCounterIsTheServersCount()
    {
        Assert.Equal("2 / 500", FamilyFacts.Counter(" 🙂🙂 \r\n", FamilyFacts.MaxFactChars, CultureInfo.InvariantCulture));
        Assert.Equal("Characters: 3 of 2000", FamilyFacts.CounterName("abc", FamilyFacts.MaxInstructionsChars, Say));
    }

    [Fact]
    public void TheFamilysSettingsReadSafelyFromAnOlderServer()
    {
        var older = new FamilyDto(3, "The Smiths");
        Assert.Equal(string.Empty, FamilyFacts.Instructions(older));
        Assert.Equal(string.Empty, FamilyFacts.Instructions(null));
        Assert.Equal(FamilyFacts.OwnerOnly, FamilyFacts.Editors(older));
        Assert.Equal(FamilyFacts.EveryMember, FamilyFacts.Editors(older with { AiFactsEditors = "members" }));
        // A value this client does not know is the owner alone — never more people than the owner chose.
        Assert.Equal(FamilyFacts.OwnerOnly, FamilyFacts.Editors(older with { AiFactsEditors = "everyone" }));
    }

    [Fact]
    public void WhoMayAddAndRemove()
    {
        Assert.True(FamilyFacts.MayAdd(serverFacts: true, owner: true, FamilyFacts.OwnerOnly));
        Assert.False(FamilyFacts.MayAdd(serverFacts: true, owner: false, FamilyFacts.OwnerOnly));
        Assert.True(FamilyFacts.MayAdd(serverFacts: true, owner: false, FamilyFacts.EveryMember));
        Assert.False(FamilyFacts.MayAdd(serverFacts: true, owner: false, null));
        // No facts on this server: nobody adds, the owner included.
        Assert.False(FamilyFacts.MayAdd(serverFacts: false, owner: true, FamilyFacts.EveryMember));

        Assert.True(FamilyFacts.MayRemove(addedBy: 7, me: 7, owner: false));
        Assert.False(FamilyFacts.MayRemove(addedBy: 8, me: 7, owner: false));
        Assert.True(FamilyFacts.MayRemove(addedBy: 8, me: 7, owner: true));
        Assert.True(FamilyFacts.MayRemoveAll(owner: true, count: 1));
        Assert.False(FamilyFacts.MayRemoveAll(owner: true, count: 0));
        Assert.False(FamilyFacts.MayRemoveAll(owner: false, count: 3));
    }

    [Fact]
    public void TheBylineNamesYouAMemberOrAFormerMemberAndTheDay()
    {
        Assert.Equal("Added by you", FamilyFacts.AddedBy(7, 7, "Anna", Say));
        Assert.Equal("Added by Bob", FamilyFacts.AddedBy(11, 7, " Bob ", Say));
        Assert.Equal("Added by a former member", FamilyFacts.AddedBy(12, 7, null, Say));
        Assert.Equal("Added by a former member", FamilyFacts.AddedBy(12, 7, "  ", Say));

        var fact = new AssistantFactDto(1, "Mia is allergic to peanuts.", 11, "2026-12-14T12:00:00Z");
        var day = DateTimeOffset.Parse("2026-12-14T12:00:00Z", CultureInfo.InvariantCulture).ToLocalTime()
            .ToString("d", CultureInfo.InvariantCulture);
        Assert.Equal($"Added by Bob · {day}", FamilyFacts.Byline(fact, 7, "Bob", Say, CultureInfo.InvariantCulture));
        // No time from the server: who added it, and nothing invented.
        Assert.Equal("Added by Bob", FamilyFacts.Byline(fact with { CreatedAt = null }, 7, "Bob", Say, CultureInfo.InvariantCulture));
    }

    [Fact]
    public void AMessageOffersItsWordsAndNothingElse()
    {
        Assert.True(FamilyFacts.OffersFromMessage("Dinner at 7", isMine: true, isRecording: false, isCall: false, mayAdd: true));
        Assert.False(FamilyFacts.OffersFromMessage("Dinner at 7", isMine: true, isRecording: false, isCall: false, mayAdd: false));
        // Only on the reader's own message (#262): somebody else's words are not theirs to hand on.
        Assert.False(FamilyFacts.OffersFromMessage("Dinner at 7", isMine: false, isRecording: false, isCall: false, mayAdd: true));
        Assert.False(FamilyFacts.OffersFromMessage("", isMine: true, isRecording: true, isCall: false, mayAdd: true));
        Assert.False(FamilyFacts.OffersFromMessage("Missed call", isMine: true, isRecording: false, isCall: true, mayAdd: true));
        Assert.False(FamilyFacts.OffersFromMessage(" \n ", isMine: true, isRecording: false, isCall: false, mayAdd: true));
    }

    [Fact]
    public void AShortMessageIsTakenWholeAndALongOneIsCutAtAWholeCharacter()
    {
        Assert.Equal(new FactPrefill("Mia is allergic to peanuts.", false), FamilyFacts.Prefill("  Mia is allergic to peanuts.\r\n"));
        Assert.Equal(new FactPrefill(new string('a', 500), false), FamilyFacts.Prefill(new string('a', 500)));

        var cut = FamilyFacts.Prefill(new string('a', 600));
        Assert.True(cut.WasCut);
        Assert.Equal(500, FamilyFacts.Length(cut.Text));

        // A thumbs-up with its skin tone is two scalars: one that would end at 501 is left out whole, never halved.
        var toned = FamilyFacts.Prefill(new string('a', 499) + "👍🏽" + "b");
        Assert.True(toned.WasCut);
        Assert.Equal(new string('a', 499), toned.Text);

        // The cut is trimmed again: no space left at the end.
        var spaced = FamilyFacts.Prefill(new string('a', 499) + " " + new string('b', 10));
        Assert.Equal(new string('a', 499), spaced.Text);
    }

    [Fact]
    public void EachRefusalIsSaidInWords()
    {
        string? Words(string code, FactAction action, int status = 403) =>
            FamilyFacts.Failure(new ApiError(code, "x", status), action, Say).Words;

        Assert.Equal(FactFailureKind.ConsentRequired,
            FamilyFacts.Failure(new ApiError(ErrorCodes.AssistantConsentRequired, "x", 403), FactAction.Add, Say).Kind);
        Assert.Equal(FactFailureKind.AlreadyGone,
            FamilyFacts.Failure(new ApiError(ErrorCodes.FactNotFound, "x", 404), FactAction.Remove, Say).Kind);
        Assert.Equal("The family has as many facts as this server keeps. Remove one to make room.",
            Words(ErrorCodes.FactsFull, FactAction.Add, 409));
        Assert.Equal("This family has used its allowance of facts. Remove one to make room.",
            Words(ErrorCodes.FactsAllowanceUsed, FactAction.Add));
        Assert.Equal("This server can't keep new facts for the assistant right now.", Words(ErrorCodes.FactsUnavailable, FactAction.Add));
        Assert.Equal("Only whoever added a fact, or the family owner, can remove it.", Words(ErrorCodes.NotFactAuthor, FactAction.Remove));
        Assert.Equal("Only the family owner can remove every fact.", Words(ErrorCodes.NotFamilyOwner, FactAction.RemoveAll));
        Assert.Equal("Only the family owner can add facts now.", Words(ErrorCodes.NotFamilyOwner, FactAction.Add));
        Assert.Equal("A fact can't be empty, and can be at most 500 characters.", Words(ErrorCodes.Validation, FactAction.Add, 400));
        Assert.Equal("Couldn't load the family's facts.", Words(ErrorCodes.NotInFamily, FactAction.Load));
        Assert.Equal("The server refused it.", Words("something_new", FactAction.Add, 400));
        // Never arrived, or not answered: said as that, and never as a refusal.
        Assert.Equal("Can't reach the server. Try again.",
            FamilyFacts.Failure(ApiError.Transport("offline"), FactAction.Load, Say).Words);
        Assert.Equal("Can't reach the server. Try again.",
            FamilyFacts.Failure(new ApiError(ErrorCodes.Internal, "x", 500), FactAction.Add, Say).Words);

        Assert.Equal("Instructions can be at most 2,000 characters.",
            FamilyFacts.InstructionsFailure(new ApiError(ErrorCodes.Validation, "x", 400), Say));
        Assert.Equal("Only the family owner can change this.",
            FamilyFacts.InstructionsFailure(new ApiError(ErrorCodes.NotFamilyOwner, "x", 403), Say));
        Assert.Equal("Can't reach the server. Try again.", FamilyFacts.InstructionsFailure(ApiError.Transport("offline"), Say));
    }
}
