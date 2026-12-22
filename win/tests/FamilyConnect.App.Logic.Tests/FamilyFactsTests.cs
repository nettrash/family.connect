using System.Net;
using System.Text.Json;
using FamilyConnect.App.Logic;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;
using FamilyConnect.Core.Store;

namespace FamilyConnect.App.Logic.Tests;

/// <summary>
/// The family's own assistant on this client (docs/protocol.md, "The family's own assistant", #169): what is read and sent
/// for the owner's instructions and switches, the facts' list, add and removes, the one Add that the Family Facts card and
/// a message's menu share — the consent question included — and where the menu offers it.
/// </summary>
public sealed class FamilyFactsTests : IDisposable
{
    private static readonly IStringCatalog Say = EnglishCatalog.Instance;

    private readonly Database cache = Database.OpenInMemory();
    private readonly ChatStore chats;

    public FamilyFactsTests() => chats = new ChatStore(cache, () => 7);

    public void Dispose() => cache.Dispose();

    private static ApiClient Api(Server server) =>
        new(new HttpClient(server), ServerUrl.Normalise("chat.example.com")!, new MemoryTokenStore("t0ken"));

    private static readonly JsonSerializerOptions Wire = new(JsonSerializerDefaults.Web);

    private const string Facts = "/families/mine/assistant/facts";

    // ---- the wire --------------------------------------------------------------------------------

    [Fact]
    public void TheFamilyAndTheAssistantReadTheirNewKeysAndDefaultWithoutThem()
    {
        var family = JsonSerializer.Deserialize<FamilyDto>("""
            {"id": 3, "name": "The Smiths", "ai_instructions": "Be brief.", "ai_facts": true, "ai_facts_editors": "members"}
            """, Wire)!;
        Assert.Equal("Be brief.", family.AiInstructions);
        Assert.True(family.AiFacts);
        Assert.Equal("members", family.AiFactsEditors);

        // An older server says none of it: no instructions, facts off, the owner alone.
        var older = JsonSerializer.Deserialize<FamilyDto>("""{"id": 3, "name": "The Smiths"}""", Wire)!;
        Assert.Equal(string.Empty, FamilyFacts.Instructions(older));
        Assert.False(older.AiFacts);
        Assert.Equal(FamilyFacts.OwnerOnly, FamilyFacts.Editors(older));

        var assistant = JsonSerializer.Deserialize<AssistantDto>("""
            {"user_id": 1, "display_name": "Assistant", "mention": "@ai", "instructions": true, "facts": true}
            """, Wire)!;
        Assert.True(assistant.Instructions);
        Assert.True(assistant.Facts);
        var before = JsonSerializer.Deserialize<AssistantDto>("""{"user_id": 1, "display_name": "Assistant", "mention": "@ai"}""", Wire)!;
        Assert.False(before.Instructions);
        Assert.False(before.Facts);
    }

    /// <summary>One key per change, as for every switch: the instructions whole (<c>""</c> clears them), the two facts keys.</summary>
    [Fact]
    public async Task EachOwnerChangeSendsItsOneKey()
    {
        var server = new Server().On("/families/mine", """
            {"family": {"id": 3, "name": "The Smiths", "ai_instructions": "Be brief.", "ai_facts": true, "ai_facts_editors": "members"}}
            """);
        var family = new FamilyModel(Api(server), chats);
        var held = new FamilyDto(3, "The Smiths");

        var (changed, error) = await family.ChangeAsync(held, new FamilyPatch { AiInstructions = "Be brief." });
        Assert.Null(error);
        Assert.Equal("Be brief.", changed!.AiInstructions);
        await family.ChangeAsync(held, new FamilyPatch { AiInstructions = string.Empty });
        await family.ChangeAsync(held, new FamilyPatch { AiFacts = true });
        await family.ChangeAsync(held, new FamilyPatch { AiFactsEditors = FamilyFacts.EveryMember });

        Assert.Equal(
            [
                """{"ai_instructions":"Be brief."}""",
                """{"ai_instructions":""}""",
                """{"ai_facts":true}""",
                """{"ai_facts_editors":"members"}""",
            ],
            server.Bodies);
        Assert.All(server.Calls, call => Assert.Equal("PATCH /api/v1/families/mine", call));
    }

    /// <summary>What the screen draws while a change is on its way: the three keys tied to nothing else.</summary>
    [Fact]
    public void AChangeOnItsWayIsDrawnAsTheServerWillApplyIt()
    {
        var held = new FamilyDto(3, "The Smiths", AiVision: true, AiInstructions: "Old.", AiFacts: false, AiFactsEditors: "owner");
        var applied = FamilyModel.AsApplied(held, new FamilyPatch { AiInstructions = "New.", AiFacts = true, AiFactsEditors = "members" });
        Assert.Equal("New.", applied.AiInstructions);
        Assert.True(applied.AiFacts);
        Assert.Equal("members", applied.AiFactsEditors);
        // Turning vision off moves none of them; a change of one leaves the others alone.
        var visionOff = FamilyModel.AsApplied(held, new FamilyPatch { AiVision = false });
        Assert.Equal("Old.", visionOff.AiInstructions);
        Assert.Equal("owner", visionOff.AiFactsEditors);
        Assert.Equal("", FamilyModel.AsApplied(held, new FamilyPatch { AiInstructions = "" }).AiInstructions);
    }

    [Fact]
    public async Task TheListIsReadOldestFirstAndAFailureSaysSo()
    {
        var server = new Server().Then(
            Facts,
            (HttpStatusCode.OK, """
                {"facts": [{"id": 1, "text": "Mia is allergic to peanuts.", "added_by": 7, "created_at": "2026-12-14T10:00:00Z"},
                           {"id": 2, "text": "Dinner is at 7.", "added_by": 11}]}
                """),
            (HttpStatusCode.OK, "{}"),
            (HttpStatusCode.Forbidden, """{"error": {"code": "not_in_family", "message": "x"}}"""));
        var facts = new FactsModel(Api(server));

        var (read, error) = await facts.ListAsync();
        Assert.Null(error);
        Assert.Equal([1L, 2L], read.Select(fact => fact.Id));
        Assert.Equal(11, read[1].AddedBy);
        Assert.Null(read[1].CreatedAt);

        // No list at all is an empty one.
        Assert.Empty((await facts.ListAsync()).Facts);

        var (none, refused) = await facts.ListAsync();
        Assert.Empty(none);
        Assert.Equal("Couldn't load the family's facts.", FamilyFacts.Failure(refused!, FactAction.Load, Say).Words);
        Assert.All(server.Calls, call => Assert.Equal("GET /api/v1" + Facts, call));
    }

    [Fact]
    public async Task AFactIsSentNormalisedAndOneTheServerWouldRefuseIsNotSent()
    {
        var server = new Server().On(Facts, """
            {"fact": {"id": 9, "text": "Mia is allergic to peanuts.", "added_by": 7, "created_at": "2026-12-14T10:00:00Z"}}
            """, HttpStatusCode.Created);
        var facts = new FactsModel(Api(server));

        var (fact, error) = await facts.AddAsync("  Mia is allergic to peanuts.\r\n");
        Assert.Null(error);
        Assert.Equal(9, fact!.Id);
        Assert.Equal("""{"text":"Mia is allergic to peanuts."}""", Assert.Single(server.Bodies));
        Assert.Equal("POST /api/v1" + Facts, Assert.Single(server.Calls));

        // Empty, too long by the server's count, or with a control character: answered here as the server would.
        foreach (var refused in new[] { " \n ", new string('a', 501), "bell\u0007" })
        {
            var (none, why) = await facts.AddAsync(refused);
            Assert.Null(none);
            Assert.Equal(ErrorCodes.Validation, why!.Code);
        }
        Assert.Single(server.Calls);
    }

    [Fact]
    public async Task OneOrAllAreRemovedAndARefusalComesBack()
    {
        var server = new Server()
            .On(Facts + "/9", null, HttpStatusCode.NoContent)
            .On(Facts + "/10", """{"error": {"code": "not_fact_author", "message": "x"}}""", HttpStatusCode.Forbidden)
            .On(Facts + "/11", """{"error": {"code": "fact_not_found", "message": "x"}}""", HttpStatusCode.NotFound)
            .On(Facts, null, HttpStatusCode.NoContent);
        var facts = new FactsModel(Api(server));

        Assert.Null(await facts.RemoveAsync(9));
        var notTheirs = await facts.RemoveAsync(10);
        Assert.Equal("Only whoever added a fact, or the family owner, can remove it.",
            FamilyFacts.Failure(notTheirs!, FactAction.Remove, Say).Words);
        // Somebody else removed it first: nothing to say, and the list is read again.
        var gone = await facts.RemoveAsync(11);
        Assert.Equal(FactFailureKind.AlreadyGone, FamilyFacts.Failure(gone!, FactAction.Remove, Say).Kind);
        Assert.Null(await facts.RemoveAllAsync());

        Assert.Equal(
            [
                "DELETE /api/v1" + Facts + "/9",
                "DELETE /api/v1" + Facts + "/10",
                "DELETE /api/v1" + Facts + "/11",
                "DELETE /api/v1" + Facts,
            ],
            server.Calls);
    }

    /// <summary>The family shown is the family whose facts these are (docs/protocol.md, "Several families").</summary>
    [Fact]
    public async Task TheFactsAreTheShownFamilys()
    {
        var server = new Server().On("/families/42/assistant/facts", """{"facts": []}""");
        var api = Api(server);
        api.FamilyScope = 42;
        Assert.Null((await new FactsModel(api).ListAsync()).Error);
        Assert.Equal("GET /api/v1/families/42/assistant/facts", Assert.Single(server.Calls));
    }

    // ---- one Add ------------------------------------------------------------------------------

    private sealed class Run
    {
        public List<FactDraft> Shown { get; } = [];
        public Queue<string?> Typed { get; } = new();
        public int Asked { get; set; }
        public Queue<bool> Agrees { get; } = new();
        public bool Agreed { get; set; }
        public List<string> Sent { get; } = [];
        public Queue<ApiError?> Answers { get; } = new();

        public Task<AssistantFactDto?> Start(FactPrefill start, bool consentGiven = false)
        {
            Agreed = consentGiven;
            return FactAdding.RunAsync(
                start,
                draft =>
                {
                    Shown.Add(draft);
                    return Task.FromResult(Typed.Dequeue());
                },
                () => FactAdding.AsksFirst("OpenAI", Agreed ? "2026-12-14T10:00:00Z" : null),
                () =>
                {
                    Asked++;
                    Agreed = Agrees.Dequeue();
                    return Task.FromResult(Agreed);
                },
                text =>
                {
                    Sent.Add(text);
                    var error = Answers.Count > 0 ? Answers.Dequeue() : null;
                    return Task.FromResult<(AssistantFactDto?, ApiError?)>(
                        error is null ? (new AssistantFactDto(9, FamilyFacts.Normalize(text), 7), null) : (null, error));
                },
                Say);
        }
    }

    [Fact]
    public async Task CancelSendsNothing()
    {
        var run = new Run();
        run.Typed.Enqueue(null);
        Assert.Null(await run.Start(FamilyFacts.Prefill("Dinner at 7")));
        Assert.Equal(new FactDraft("Dinner at 7", false, null), Assert.Single(run.Shown));
        Assert.Empty(run.Sent);
        Assert.Equal(0, run.Asked);
    }

    [Fact]
    public async Task AMemberWhoAgreedAlreadyIsNotAsked()
    {
        var run = new Run();
        run.Typed.Enqueue("Dinner at 7.");
        var fact = await run.Start(new FactPrefill(string.Empty, false), consentGiven: true);
        Assert.Equal("Dinner at 7.", fact!.Text);
        Assert.Equal(0, run.Asked);
        Assert.Equal(["Dinner at 7."], run.Sent);
    }

    /// <summary>
    /// A member who has not agreed is asked before anything is sent; "Not Now" sends nothing and opens Add again with the
    /// words kept; agreeing then sends them.
    /// </summary>
    [Fact]
    public async Task TheConsentQuestionComesFirstAndNotNowGoesBackToAdd()
    {
        var tooLong = new string('a', 600);
        var run = new Run();
        run.Typed.Enqueue("Mia is allergic to peanuts.");
        run.Typed.Enqueue("Mia is allergic to peanuts!");
        run.Agrees.Enqueue(false);
        run.Agrees.Enqueue(true);

        var fact = await run.Start(FamilyFacts.Prefill(tooLong));

        Assert.NotNull(fact);
        Assert.Equal(2, run.Asked);
        Assert.Equal(["Mia is allergic to peanuts!"], run.Sent);
        // The cut was said once, on the first opening; the second opening holds what was typed, and nothing to say.
        Assert.Equal(new FactDraft(new string('a', 500), true, null), run.Shown[0]);
        Assert.Equal(new FactDraft("Mia is allergic to peanuts.", false, null), run.Shown[1]);
    }

    /// <summary>The server's own "agree first" — consent withdrawn on another device — asks once, then sends again.</summary>
    [Fact]
    public async Task AConsentWithdrawnElsewhereIsAskedForAgain()
    {
        var run = new Run();
        run.Typed.Enqueue("Dinner at 7.");
        run.Answers.Enqueue(new ApiError(ErrorCodes.AssistantConsentRequired, "x", 403));
        run.Agrees.Enqueue(true);

        Assert.NotNull(await run.Start(new FactPrefill(string.Empty, false), consentGiven: true));
        Assert.Equal(1, run.Asked);
        Assert.Equal(["Dinner at 7.", "Dinner at 7."], run.Sent);
    }

    /// <summary>A refusal opens Add again with the words kept and the reason under them; Cancel then ends it.</summary>
    [Fact]
    public async Task ARefusalIsSaidUnderTheWordsKept()
    {
        var run = new Run();
        run.Typed.Enqueue("Dinner at 7.");
        run.Typed.Enqueue("Dinner at 7.");
        run.Typed.Enqueue(null);
        run.Answers.Enqueue(new ApiError(ErrorCodes.FactsFull, "x", 409));
        run.Answers.Enqueue(ApiError.Transport("offline"));

        Assert.Null(await run.Start(new FactPrefill(string.Empty, false), consentGiven: true));

        Assert.Equal(3, run.Shown.Count);
        Assert.Equal(
            new FactDraft("Dinner at 7.", false, "The family has as many facts as this server keeps. Remove one to make room."),
            run.Shown[1]);
        Assert.Equal(new FactDraft("Dinner at 7.", false, "Can't reach the server. Try again."), run.Shown[2]);
        // The server refusing consent AGAIN after a yes is not asked a third time: it is said.
        var again = new Run();
        again.Typed.Enqueue("Dinner at 7.");
        again.Typed.Enqueue(null);
        again.Answers.Enqueue(new ApiError(ErrorCodes.AssistantConsentRequired, "x", 403));
        again.Answers.Enqueue(new ApiError(ErrorCodes.AssistantConsentRequired, "x", 403));
        again.Agrees.Enqueue(true);
        Assert.Null(await again.Start(new FactPrefill(string.Empty, false), consentGiven: true));
        Assert.Equal(1, again.Asked);
        Assert.Equal("The server refused it.", again.Shown[1].Problem);
    }

    /// <summary>No assistant named to agree to: nothing is asked, and whatever the server says is said.</summary>
    [Fact]
    public void ThereIsNothingToAskWithoutAProcessor()
    {
        Assert.False(FactAdding.AsksFirst(null, null));
        Assert.False(FactAdding.AsksFirst(" ", null));
        Assert.True(FactAdding.AsksFirst("OpenAI", null));
        Assert.False(FactAdding.AsksFirst("OpenAI", "2026-12-14T10:00:00Z"));
    }

    // ---- a message's menu -----------------------------------------------------------------------

    private static MessageDto Message(string body, CallRecordDto? call = null, params AttachmentDto[] media) =>
        new(1, 42, 7, null, body, "2026-12-14T10:00:00Z", Attachments: media, Call: call);

    [Fact]
    public void TheMenuOffersItAfterCopyOnWordsForWhoeverMayAdd()
    {
        var words = Message("Mia is allergic to peanuts.");
        Assert.Equal(
            [MessageAction.Reply, MessageAction.React, MessageAction.Copy, MessageAction.AddToFacts, MessageAction.Edit],
            MessageMenu.Actions(words, mayEdit: true, inThread: false, offersText: false, mayAddFact: true, mine: true));
        Assert.DoesNotContain(MessageAction.AddToFacts, MessageMenu.Actions(words, mayEdit: true, inThread: false, offersText: false));
        // Never on somebody else's message (#262): their words are not the reader's to hand to the family and its
        // assistant.
        Assert.Equal(
            [MessageAction.Reply, MessageAction.React, MessageAction.Copy],
            MessageMenu.Actions(words, mayEdit: false, inThread: false, offersText: false, mayAddFact: true, mine: false));
        // In a thread's panel too: what may be added does not depend on where the message is read.
        Assert.Contains(MessageAction.AddToFacts, MessageMenu.Actions(words, mayEdit: false, inThread: true, offersText: false, mayAddFact: true, mine: true));
    }

    [Fact]
    public void TheMenuNeverOffersItOnARecordingOrACallsRecord()
    {
        var voice = new AttachmentDto(40, "audio", "audio/mp4", 9000, DurationMs: 4200);
        Assert.DoesNotContain(MessageAction.AddToFacts,
            MessageMenu.Actions(Message("", media: voice), mayEdit: false, inThread: false, offersText: true, mayAddFact: true, mine: true));
        Assert.DoesNotContain(MessageAction.AddToFacts,
            MessageMenu.Actions(Message("", media: new AttachmentDto(50, "photo", "image/jpeg", 1000, 600, 800)),
                mayEdit: false, inThread: false, offersText: false, mayAddFact: true, mine: true));
        Assert.DoesNotContain(MessageAction.AddToFacts,
            MessageMenu.Actions(Message("Missed call", new CallRecordDto("missed")), mayEdit: false, inThread: false, offersText: false, mayAddFact: true, mine: true));
    }
}
