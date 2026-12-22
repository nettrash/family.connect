using FamilyConnect.App.Logic;
using FamilyConnect.Core;
using Xunit;

namespace FamilyConnect.App.Logic.Tests;

/// <summary>
/// Nothing a member writes reaches the model before that member has said yes (docs/protocol.md,
/// "Consenting to the assistant").
/// </summary>
/// <remarks>
/// The vectors are the ones <c>AssistantConsentTests.swift</c>,
/// <c>fc_text::assistant_consent</c>, Android's <c>AssistantConsentTest.kt</c> and the server's
/// own <c>model_surface</c> carry: a disagreement between them is either a message refused after
/// it was typed or one sent having asked nothing.
/// </remarks>
public sealed class AssistantConsentTests
{
    private const string Processor = "Microsoft — Azure OpenAI";

    [Fact]
    public void TheAssistantsOwnChatAlwaysReachesTheModel()
    {
        foreach (var body in new[] { "hello", "", "/draw a cat", "no mention here" })
        {
            Assert.True(AssistantConsent.ReachesTheModel("ai", body), body);
        }
    }

    [Fact]
    public void TheFamilyChatReachesItOnlyOnAMention()
    {
        Assert.True(AssistantConsent.ReachesTheModel("family", "@ai when is dinner?"));
        Assert.True(AssistantConsent.ReachesTheModel("family", "hey @AI"));
        // A picture request in the family chat IS a mention; a bare one asks nobody.
        Assert.True(AssistantConsent.ReachesTheModel("family", "@ai /draw a cat"));
        Assert.False(AssistantConsent.ReachesTheModel("family", "/draw a cat"));
        Assert.False(AssistantConsent.ReachesTheModel("family", "dinner at 7?"));
        Assert.False(AssistantConsent.ReachesTheModel("family", "write to anna@ai.example"));
        Assert.False(AssistantConsent.ReachesTheModel("family", "@aiden said so"));
    }

    [Fact]
    public void NowhereElseReachesIt()
    {
        foreach (var kind in new string?[] { "direct", "unknown", null })
        {
            Assert.False(AssistantConsent.ReachesTheModel(kind, "@ai hello"));
        }
    }

    [Fact]
    public void AskedOnceAndNotAgain()
    {
        Assert.True(AssistantConsent.IsRequired("ai", "hello", Processor, null));
        Assert.False(AssistantConsent.IsRequired("ai", "hello", Processor, "2026-09-19T19:34:43Z"));
        Assert.False(AssistantConsent.IsRequired("family", "dinner at 7?", Processor, null));
        Assert.False(AssistantConsent.IsRequired("direct", "@ai hello", Processor, null));
    }

    [Fact]
    public void AServerThatNamesNobodyOffersNoAssistant()
    {
        Assert.False(AssistantConsent.IsAvailable(null));
        Assert.False(AssistantConsent.IsAvailable(string.Empty));
        Assert.False(AssistantConsent.IsAvailable("   "));
        Assert.True(AssistantConsent.IsAvailable(Processor));
        Assert.False(AssistantConsent.IsRequired("ai", "hello", null, null));
    }

    /// <summary>
    /// A server that HAS an assistant but names nobody: consent cannot be asked for, so the
    /// message is held back rather than sent.
    /// </summary>
    [Fact]
    public void AnUnnamedAssistantWithholdsTheMessage()
    {
        Assert.True(AssistantConsent.IsWithheldFromAnUnnamedAssistant("ai", "hello", true, null));
        Assert.True(AssistantConsent.IsWithheldFromAnUnnamedAssistant("family", "@ai hi", true, ""));
        Assert.False(AssistantConsent.IsWithheldFromAnUnnamedAssistant("ai", "hello", true, Processor));
    }

    /// <summary>And the case that must NOT be swallowed.</summary>
    [Fact]
    public void WhereThereIsNoAssistantAtAllTheWordsAreJustWords()
    {
        Assert.False(AssistantConsent.IsWithheldFromAnUnnamedAssistant("family", "@ai hi", false, null));
    }

    [Fact]
    public void TheDisclosureNamesTheProcessorAndFollowsTheSwitches()
    {
        var say = EnglishCatalog.Instance;
        var withHistory = AssistantConsent.Disclosure(Processor, familyHistory: true, familyVision: true, say);
        Assert.Contains(withHistory, line => line.Contains(Processor, StringComparison.Ordinal));
        Assert.Contains(
            withHistory,
            line => line.Contains("30", StringComparison.Ordinal) && line.Contains("200", StringComparison.Ordinal));

        var without = AssistantConsent.Disclosure(Processor, familyHistory: false, familyVision: false, say);
        Assert.DoesNotContain(
            without,
            line => line.Contains("30", StringComparison.Ordinal) || line.Contains("200", StringComparison.Ordinal));

        // Photos are mentioned only where a photo could go.
        var withPictures = AssistantConsent.Disclosure(Processor, familyHistory: false, familyVision: true, say);
        Assert.Equal(without.Count + 1, withPictures.Count);
    }

    /// <summary>
    /// Where the family can keep facts for its assistant, the person is told the saved facts go too while the owner has
    /// them on, and to whom (#262) — after the recordings' lines, before the lookups, the answer and how to stop; where it
    /// cannot, nothing is said about facts.
    /// </summary>
    [Fact]
    public void TheFamilysFactsAreSaidWhereTheServerKeepsThem()
    {
        var say = EnglishCatalog.Instance;
        var line =
            $"While the family owner has Use the family's facts turned on, the facts your family saved are also sent to {Processor}, and the ones closest to your question go with it.";
        string[] lookups = ["Wikipedia"];
        var with = AssistantConsent.Disclosure(
            Processor, familyHistory: true, familyVision: false, say, transcribe: true, facts: true, lookups: lookups).ToList();
        var without = AssistantConsent.Disclosure(
            Processor, familyHistory: true, familyVision: false, say, transcribe: true, lookups: lookups).ToList();
        Assert.Equal(without.Count + 1, with.Count);
        var at = with.IndexOf(line);
        Assert.True(at > 0, string.Join("\n", with));
        Assert.Contains("their sound is then sent to", with[at - 1], StringComparison.Ordinal);
        Assert.Contains("Wikipedia", with[at + 1], StringComparison.Ordinal);
        Assert.DoesNotContain(without, said => said.Contains("facts", StringComparison.Ordinal));
    }

    /// <summary>
    /// A RECORDING'S SOUND is a new kind of thing leaving the server, so it is a line of its own — said only where this
    /// server can turn recordings into text, naming who receives it (docs/protocol.md, "What a client must say before it
    /// asks", amended 2026-10-02).
    /// </summary>
    [Fact]
    public void TheSoundOfARecordingIsSaidWhereItCanGo()
    {
        var say = EnglishCatalog.Instance;
        var without = AssistantConsent.Disclosure(Processor, familyHistory: false, familyVision: false, say);
        var with = AssistantConsent.Disclosure(Processor, familyHistory: false, familyVision: false, say, transcribe: true);
        Assert.Equal(without.Count + 2, with.Count);
        Assert.Contains(
            $"If you ask for the text of a voice note, audio file or video, its sound is sent to {Processor}.", with);
        // And, since 2026-10-21, what a direct-chat partner may ask of the member's own recordings.
        Assert.Contains(
            $"In a direct chat or a group, the others in it can ask for the text of your voice notes, audio files and videos, and their sound is then sent to {Processor}.",
            with);
        Assert.DoesNotContain(without, line => line.Contains("voice note", StringComparison.Ordinal));
        // Its own line, after what a photo does and before where the answer lands and how to stop.
        var both = AssistantConsent.Disclosure(Processor, familyHistory: true, familyVision: true, say, transcribe: true);
        var photo = both.ToList().FindIndex(line => line.StartsWith("A photo", StringComparison.Ordinal));
        var sound = both.ToList().FindIndex(line => line.Contains("its sound is sent", StringComparison.Ordinal));
        var partner = both.ToList().FindIndex(line => line.StartsWith("In a direct chat or a group", StringComparison.Ordinal));
        Assert.Equal(photo + 1, sound);
        Assert.Equal(sound + 1, partner);
        Assert.Equal(both.Count - 3, partner);
    }

    /// <summary>
    /// A GROUP IS THE FAMILY CHAT'S SURFACE (docs/protocol.md, "Groups"): only an <c>@ai</c> there reaches the model, so only
    /// that asks — and the disclosure says "the family chat or a group" in both of its family-chat lines.
    /// </summary>
    [Fact]
    public void AGroupReachesTheModelOnlyByAMention()
    {
        Assert.True(AssistantConsent.ReachesTheModel("group", "@ai when is dinner?"));
        Assert.False(AssistantConsent.ReachesTheModel("group", "when is dinner?"));
        Assert.True(AssistantConsent.IsRequired("group", "@ai hi", Processor, null));
        Assert.False(AssistantConsent.IsRequired("group", "hi", Processor, null));
        Assert.True(AssistantConsent.IsWithheldFromAnUnnamedAssistant("group", "@ai hi", hasAssistant: true, processor: null));

        var say = EnglishCatalog.Instance;
        Assert.Contains(AssistantConsent.Disclosure(Processor, familyHistory: true, familyVision: false, say),
            line => line.StartsWith("In the family chat or a group, only a message that says @ai is sent — and with it", StringComparison.Ordinal));
        Assert.Contains(AssistantConsent.Disclosure(Processor, familyHistory: false, familyVision: false, say),
            line => line.StartsWith("In the family chat or a group, only a message that says @ai is sent, and nothing else", StringComparison.Ordinal));
    }
}
