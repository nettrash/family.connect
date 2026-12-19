using System.Text.Json.Serialization;

namespace FamilyConnect.Core.Protocol;

/// <summary>
/// The bodies this client sends and the envelopes it reads back (docs/protocol.md,
/// "REST endpoints").
/// </summary>
/// <remarks>
/// Every optional field is nullable and omitted when null (<see cref="Wire.Options"/>), because
/// on this wire ABSENT and EMPTY are different answers: a PATCH that leaves a field out changes
/// nothing, and one that sends it empty clears it. A record with a default would send the default.
/// </remarks>
public sealed record SendRequest(
    [property: JsonPropertyName("client_msg_id")] string ClientMsgId,
    string Body,
    [property: JsonPropertyName("reply_to_message_id")] long? ReplyToMessageId = null,
    [property: JsonPropertyName("attachment_ids")] long[]? AttachmentIds = null,
    PollRequest? Poll = null,
    MentionDto[]? Mentions = null,
    /// <summary>
    /// <c>true</c> sends the message's one attachment as a STICKER (docs/protocol.md, "Sending
    /// one"). Absent otherwise — never <c>false</c>, which is why it is nullable: an ordinary
    /// message must go to a server that predates stickers exactly as it always went.
    /// </summary>
    bool? Sticker = null,
    /// <summary>
    /// <c>true</c> sends the message's one video as a VIDEO MESSAGE, drawn round (docs/protocol.md, "Video messages").
    /// Absent otherwise — never <c>false</c> — and never sent to a server whose <c>GET /families/mine</c> does not name
    /// <c>max_round_video_ms</c>, which would ignore it and deliver a square video.
    /// </summary>
    bool? Round = null,
    /// <summary>
    /// <c>true</c> sends the message's one video as an ANIMATION — an animated picture made into a silent looping video,
    /// drawn as a picture that plays by itself (docs/protocol.md, "Animations"). Absent otherwise — never <c>false</c>. No
    /// discovery key guards it: a server that predates it ignores it and delivers the ordinary video the file still is.
    /// </summary>
    bool? Animation = null);

public sealed record PollRequest(string[] Options);

/// <summary>
/// A new note. `kind` decides which of the rest are allowed: a photo REQUIRES
/// <see cref="AttachmentId"/>, an event requires <see cref="StartsAt"/> and may carry a backdrop,
/// a list carries <see cref="Items"/>, and a text note refuses all of them.
/// </summary>
public sealed record NoteRequest(
    string Text,
    string Color,
    double X,
    double Y,
    string? Size = null,
    string? Font = null,
    string? Kind = null,
    [property: JsonPropertyName("attachment_id")] long? AttachmentId = null,
    [property: JsonPropertyName("starts_at")] string? StartsAt = null,
    [property: JsonPropertyName("ends_at")] string? EndsAt = null,
    string? Place = null,
    MentionDto[]? Mentions = null,
    TaskLineRequest[]? Items = null);

/// <summary>
/// An edit. EVERY field is optional and only what is sent changes — except the ones that REPLACE:
/// `mentions` re-decides a note's names (sending text without them clears them) and `items`
/// replaces a list's lines, where an entry that keeps its id keeps its tick.
/// </summary>
public sealed record NotePatch(
    string? Text = null,
    string? Color = null,
    string? Size = null,
    string? Font = null,
    double? X = null,
    double? Y = null,
    [property: JsonPropertyName("starts_at")] string? StartsAt = null,
    [property: JsonPropertyName("ends_at")] string? EndsAt = null,
    string? Place = null,
    MentionDto[]? Mentions = null,
    TaskLineRequest[]? Items = null)
{
    /// <summary>Send <c>"ends_at": null</c> — take an event's end off, rather than leave it alone.</summary>
    [JsonIgnore]
    public bool ClearsEnd { get; init; }
}

/// <summary>
/// One line of a list as the author wrote it: the id where the note already holds one — which is
/// what keeps its tick — and the words. An `id` the note does not hold is `validation`, and ids
/// are the server's to invent.
/// </summary>
public sealed record TaskLineRequest(string Text, long? Id = null);

// ---- what comes back ----------------------------------------------------
//
// EVERY LIST HERE IS NULLABLE, and every reader of one takes `?? []`. Not because the server ever
// omits an array — it does not — but because a 200 is not a promise that the body is THIS body. A
// rewriting proxy, a captive portal or a path the server has since moved all answer readable JSON
// that simply has no `messages` key, and a page whose array came back null cost a whole resync a
// NullReferenceException before this was written down. An answer that is not the documented one
// carries nothing to apply, which is exactly what an empty page means.

public sealed record AuthResponse(string Token, UserDto User);

public sealed record MessageResponse(MessageDto Message);

public sealed record NoteResponse(NoteDto Note);

public sealed record AttachmentResponse(AttachmentDto Attachment);

public sealed record BoardResponse(
    NoteDto[]? Notes,
    [property: JsonPropertyName("max_board_seq")] long MaxBoardSeq);

public sealed record BoardChangesResponse(NoteDto[]? Notes);

/// <summary>
/// <c>GET /families/mine/pack</c>: the WHOLE pack as it now stands, tombstones excluded, in the
/// order the items were added. <c>max_pack_seq</c> is read before the items, so it is a promise:
/// every change at or below it is in the items that came with it.
/// </summary>
public sealed record PackResponse(
    PackItemDto[]? Items,
    [property: JsonPropertyName("max_pack_seq")] long MaxPackSeq);

/// <summary>A page of the pack's catch-up, oldest sequence first, tombstones INCLUDED.</summary>
public sealed record PackChangesResponse(PackItemDto[]? Items);

public sealed record PackItemResponse(PackItemDto Item);

public sealed record MessagesResponse(MessageDto[]? Messages);

public sealed record ChatsResponse(ChatRowDto[]? Chats);

/// <summary>
/// A page of the reaction catch-up, oldest sequence first.
/// </summary>
/// <remarks>
/// The cursor advances with EVERY page, even for messages this client does not hold: states for
/// unknown messages are dropped, and history paging re-delivers them embedded on the messages
/// themselves.
/// </remarks>
public sealed record ReactionsResponse(
    [property: JsonPropertyName("message_reactions")] MessageReactionsDto[]? MessageReactions);

public sealed record MessageReactionsDto(
    [property: JsonPropertyName("message_id")] long MessageId,
    [property: JsonPropertyName("reaction_seq")] long ReactionSeq,
    ReactionDto[] Reactions);

/// <summary>
/// One STUN or TURN server for a call's peer connection, with the time-limited credentials the operator minted for this
/// caller when there are any (docs/protocol.md, "Where the servers come from").
/// </summary>
public sealed record IceServerDto(string[]? Urls = null, string? Username = null, string? Credential = null);

/// <summary><c>GET /calls/ice</c>: fetched at the start of every call, and never cached across calls.</summary>
public sealed record IceServersResponse(
    [property: JsonPropertyName("ice_servers")] IceServerDto[]? IceServers,
    [property: JsonPropertyName("ttl_secs")] long? TtlSecs = null);

/// <summary>A page of the poll catch-up, oldest sequence first.</summary>
public sealed record PollsResponse(MessagePollDto[]? Polls);

public sealed record MessagePollDto(
    [property: JsonPropertyName("message_id")] long MessageId,
    PollDto Poll);

/// <summary>One row of the chat list: the chat, its preview, and this caller's own cursors.</summary>
/// <remarks>
/// The three <c>max_*_seq</c> cursors are absent until something of that kind has ever happened in
/// the chat, and they are high-water marks that never go back down; <c>last_read_message_id</c> is
/// always present, and <c>0</c> means "never reported reading anything here", which is a real
/// answer. <c>mentioned</c> rides only when an unread message names the caller — absent, never
/// false.
/// </remarks>
public sealed record ChatRowDto(
    ChatDto Chat,
    [property: JsonPropertyName("last_message")] MessageDto? LastMessage = null,
    [property: JsonPropertyName("unread_count")] int UnreadCount = 0,
    [property: JsonPropertyName("last_read_message_id")] long LastReadMessageId = 0,
    [property: JsonPropertyName("max_reaction_seq")] long? MaxReactionSeq = null,
    [property: JsonPropertyName("max_edit_seq")] long? MaxEditSeq = null,
    [property: JsonPropertyName("max_poll_seq")] long? MaxPollSeq = null,
    bool? Mentioned = null);

/// <summary>
/// Step 1 of the resync: who I am, whether I have a family, and what this SERVER can do.
/// </summary>
/// <remarks>
/// The capability flags are here rather than discovered as errors — a shut door is shown shut
/// rather than met as a 403 after somebody has typed a name. <c>BlockedUserIds</c> is the one read
/// where absence is not allowed to mean "leave what you hold alone": it is complete state, and
/// <c>[]</c> is the answer when nobody is blocked.
/// </remarks>
public sealed record MeResponse(
    UserDto User,
    FamilyDto? Family = null,
    string? Role = null,
    [property: JsonPropertyName("pending_join_request")] PendingJoinDto? PendingJoinRequest = null,
    [property: JsonPropertyName("calls_enabled")] bool CallsEnabled = false,
    [property: JsonPropertyName("video_calls_enabled")] bool VideoCallsEnabled = false,
    [property: JsonPropertyName("max_family_members")] int MaxFamilyMembers = 0,
    [property: JsonPropertyName("blocked_user_ids")] long[]? BlockedUserIds = null,
    [property: JsonPropertyName("support_contact")] string? SupportContact = null,
    [property: JsonPropertyName("family_registration_enabled")] bool FamilyRegistrationEnabled = true,
    [property: JsonPropertyName("familyless_account_ttl_days")] int FamilylessAccountTtlDays = 0,
    [property: JsonPropertyName("greetings_enabled")] bool GreetingsEnabled = false,
    /// <summary>
    /// When this caller agreed that their words may go to the model, or null until they have —
    /// and null on a server with no assistant, which a client never has to tell apart because
    /// such a server offers no <c>ai</c> chat (docs/protocol.md, "Consenting to the assistant").
    /// </summary>
    /// <remarks>
    /// Read at step 1 of the resync, so the composer knows before it is drawn whether the next
    /// thing to show is the consent screen rather than a send.
    /// </remarks>
    [property: JsonPropertyName("assistant_consent_at")] string? AssistantConsentAt = null,
    /// <summary>
    /// When this caller agreed that the assistant may send a query or place name it writes from their words to the
    /// lookup providers, or null until they have — and null on a server with no lookup source (docs/protocol.md,
    /// "Consenting to the assistant", amended 2026-10-03). Absent on an older server, which reads as null: no lookups.
    /// </summary>
    [property: JsonPropertyName("assistant_lookup_consent_at")] string? AssistantLookupConsentAt = null,
    /// <summary>
    /// Every family the caller is in, the HOME family first and then in the order they were joined, each with its own
    /// <c>role</c> (docs/protocol.md, "Several families", 2026-10-22). ALWAYS present on a server that knows several
    /// families, so null is an older server — read through <see cref="AllFamilies"/>, which falls back to <see cref="Family"/>.
    /// </summary>
    FamilyDto[]? Families = null,
    /// <summary>Every join request still waiting, oldest first; null from an older server (<see cref="AllPending"/>).</summary>
    [property: JsonPropertyName("pending_join_requests")] PendingJoinDto[]? PendingJoinRequests = null,
    /// <summary>The caller's own pending invitations into other families, oldest first.</summary>
    InvitationDto[]? Invitations = null,
    /// <summary>
    /// The operator's <c>[families] member_families</c>: whether a member may start another family in the app. False is
    /// what an older server's silence means — it has no such door.
    /// </summary>
    [property: JsonPropertyName("member_families_enabled")] bool MemberFamiliesEnabled = false,
    /// <summary>How many families one account may be in; 0 from an older server, which allows one (<see cref="FamilyCap"/>).</summary>
    [property: JsonPropertyName("max_families_per_account")] int MaxFamiliesPerAccount = 0,
    /// <summary>
    /// Whether this server charges for a NEW family (docs/protocol.md, "Paid families", 2026-10-30). ALWAYS present on a server
    /// that knows it; absent is an older server, which is <c>false</c> — and with it false nothing about paid families applies.
    /// </summary>
    [property: JsonPropertyName("subscriptions_enabled")] bool SubscriptionsEnabled = false,
    /// <summary>
    /// The caller's own App Store subscription — the active one, or else the one that ended last — or null. Present only while
    /// <see cref="SubscriptionsEnabled"/>; this client cannot sell one, and reads it for one thing: whether the caller may start
    /// a family here (<c>active</c>).
    /// </summary>
    SubscriptionDto? Subscription = null,
    /// <summary>What a paid family gets — each limit present only while the operator has it on. A purchase screen's words.</summary>
    [property: JsonPropertyName("paid_family_limits")] PaidFamilyLimitsDto? PaidFamilyLimits = null,
    /// <summary>How many days an unpaid family has before it is deleted (14 by default); 0 when the server did not say.</summary>
    [property: JsonPropertyName("unpaid_days")] int UnpaidDays = 0)
{
    /// <summary>Whether the caller owns the HOME family — what <c>role</c> is about.</summary>
    public bool IsOwner => Role == "owner";

    /// <summary>
    /// The families, whatever the server's age: <see cref="Families"/> when it is there, and otherwise the one
    /// <see cref="Family"/> an older server describes, carrying the <see cref="Role"/> that came beside it.
    /// </summary>
    public IReadOnlyList<FamilyDto> AllFamilies =>
        Families ?? (Family is { } home ? [home with { Role = home.Role ?? Role }] : []);

    /// <summary>The waiting join requests, whatever the server's age.</summary>
    public IReadOnlyList<PendingJoinDto> AllPending =>
        PendingJoinRequests ?? (PendingJoinRequest is { } pending ? [pending] : []);

    /// <summary>The cap on families per account, never below one.</summary>
    public int FamilyCap => Math.Max(1, MaxFamiliesPerAccount);
}

/// <summary>
/// An account's App Store subscription as the server holds it (docs/protocol.md, "Paid families"). <see cref="ExpiresAt"/> is
/// when it stops covering anything — the expiry, or Apple's grace-period end when that is later; <see cref="Renews"/> only
/// when the server knows.
/// </summary>
public sealed record SubscriptionDto(
    [property: JsonPropertyName("product_id")] string? ProductId = null,
    string? Environment = null,
    [property: JsonPropertyName("expires_at")] string? ExpiresAt = null,
    bool Active = false,
    bool? Renews = null);

/// <summary>A paid family's limits from <c>GET /me</c>, each key present only while the operator has that one on.</summary>
public sealed record PaidFamilyLimitsDto(
    int? Members = null,
    [property: JsonPropertyName("storage_bytes")] long? StorageBytes = null,
    [property: JsonPropertyName("ai_tokens")] long? AiTokens = null,
    int? Images = null,
    [property: JsonPropertyName("transcript_ms")] long? TranscriptMs = null);

/// <summary>
/// An owner's invitation into their family (docs/protocol.md, "Several families"): pending until the invited person accepts
/// or declines it. <see cref="User"/> is the invited person.
/// </summary>
public sealed record InvitationDto(
    long Id,
    [property: JsonPropertyName("family_id")] long FamilyId,
    [property: JsonPropertyName("family_name")] string FamilyName,
    [property: JsonPropertyName("invited_by")] UserDto InvitedBy,
    UserDto User,
    [property: JsonPropertyName("created_at")] string? CreatedAt = null);

public sealed record InvitationResponse(InvitationDto Invitation);

public sealed record InvitationsResponse(InvitationDto[]? Invitations);

public sealed record PendingJoinDto(
    [property: JsonPropertyName("family_id")] long FamilyId,
    [property: JsonPropertyName("family_name")] string FamilyName,
    [property: JsonPropertyName("created_at")] string? CreatedAt = null);

public sealed record FamilyDto(
    long Id,
    string Name,
    [property: JsonPropertyName("join_policy")] string? JoinPolicy = null,
    [property: JsonPropertyName("created_at")] string? CreatedAt = null,
    [property: JsonPropertyName("invite_code")] string? InviteCode = null,
    /// <summary>
    /// The owner's own cap, ABSENT when they never set one — which is not the same as "equal to
    /// the operator's ceiling", because the ceiling moves. A client holds both numbers and the
    /// door takes the lower.
    /// </summary>
    [property: JsonPropertyName("max_members")] int? MaxMembers = null,
    [property: JsonPropertyName("ai_history")] bool AiHistory = false,
    [property: JsonPropertyName("ai_vision")] bool AiVision = false,
    [property: JsonPropertyName("ai_history_photos")] bool AiHistoryPhotos = false,
    [property: JsonPropertyName("ai_greeting")] bool AiGreeting = false,
    [property: JsonPropertyName("ai_faces")] bool AiFaces = false,
    string? Language = null,
    /// <summary>
    /// The owner's switch for OTHER members' recordings (docs/protocol.md, "Transcripts on request"): with it on, a
    /// member may ask for the text of somebody else's voice note or audio in the family chat. Off by default, tied to no
    /// other switch, and never needed for a member's OWN recordings.
    /// </summary>
    [property: JsonPropertyName("ai_transcripts")] bool AiTranscripts = false,
    /// <summary>
    /// The owner's switch for looking things up (docs/protocol.md, "Looking things up"): with it on — and only where the
    /// server has a source and the asking member has given the lookup consent — the assistant may send a query or place
    /// name it wrote to the providers <c>assistant.lookups</c> names. Off by default, tied to no other switch; an older
    /// server omits it, which reads as false.
    /// </summary>
    [property: JsonPropertyName("ai_lookups")] bool AiLookups = false,
    /// <summary>
    /// The places the daily greeting gives today's weather for (docs/protocol.md, "Today's weather, for places the owner
    /// chose"), in the owner's order and spelt as the server KEPT them: at most three, every member reads them, only the
    /// owner sets them. <c>[]</c> by default; ABSENT on a server that predates them, which reads as none — read through
    /// <c>GreetingWeather.Saved</c>, which treats null and a null inside as nothing.
    /// </summary>
    [property: JsonPropertyName("greeting_places")] string[]? GreetingPlaces = null,
    /// <summary>
    /// The caller's own role in this family, <c>"owner"</c> or <c>"member"</c> — on each of <c>GET /me</c>'s
    /// <c>families</c> (docs/protocol.md, "Several families"); absent on every other read of a family.
    /// </summary>
    string? Role = null,
    /// <summary>
    /// The most members this family may have whatever its owner sets (docs/protocol.md, <c>Family</c>, 2026-10-30): the
    /// operator's ceiling, or a paid family's lower limit. The owner's cap picker draws its range from it; absent on an older
    /// server, which falls back to <c>max_family_members</c> on <c>GET /me</c>.
    /// </summary>
    [property: JsonPropertyName("member_ceiling")] int? MemberCeiling = null,
    /// <summary><c>"free"</c> or <c>"paid"</c>, only while the server's subscriptions are on; absent means payment does not apply.</summary>
    string? Plan = null,
    /// <summary>
    /// When the server will DELETE this family, present only while a paid family is not covered by its owner's subscription
    /// (docs/protocol.md, "Paid families"). Every member's app shows it as a banner; its absence on a read, or on a
    /// <c>family_plan</c> frame, is the deadline gone.
    /// </summary>
    [property: JsonPropertyName("delete_at")] string? DeleteAt = null,
    /// <summary>
    /// The owner's instructions for the assistant (docs/protocol.md, "The family's own assistant"): at most 2 000
    /// characters, sent with every question asked in this family, and read by every member. <c>""</c> when none; absent on
    /// an older server, which reads as none too — through <see cref="FamilyConnect.Core.FamilyFacts.Instructions"/>.
    /// </summary>
    [property: JsonPropertyName("ai_instructions")] string? AiInstructions = null,
    /// <summary>
    /// The owner's switch for the family's facts: with it on, the facts closest to each question go to the assistant with
    /// it. Off by default; with it off the facts are kept and none is sent. Absent on an older server, which reads as false.
    /// </summary>
    [property: JsonPropertyName("ai_facts")] bool AiFacts = false,
    /// <summary>
    /// Who may add a fact: <c>"owner"</c> (the default) or <c>"members"</c>. Anything else, and absent, is the owner alone
    /// (<see cref="FamilyConnect.Core.FamilyFacts.Editors"/>).
    /// </summary>
    [property: JsonPropertyName("ai_facts_editors")] string? AiFactsEditors = null)
{
    /// <summary>Whether the caller owns this family, as <c>GET /me</c>'s <c>families</c> says.</summary>
    public bool IsOwner => Role == "owner";
}

/// <summary>
/// The family as the family screen needs it, with the assistant's capabilities.
/// </summary>
public sealed record FamilyResponse(
    FamilyDto Family,
    MemberDto[]? Members = null,
    [property: JsonPropertyName("former_members")] MemberDto[]? FormerMembers = null,
    [property: JsonPropertyName("blocked_user_ids")] long[]? BlockedUserIds = null,
    AssistantDto? Assistant = null,
    /// <summary>
    /// The wall's high-water mark, and the ONLY place it is published. ABSENT while the board is
    /// empty and untouched, which is what it is for: a client reads it to know whether a board
    /// catch-up is worth a request at all.
    /// </summary>
    [property: JsonPropertyName("max_board_seq")] long? MaxBoardSeq = null,
    /// <summary>
    /// The sticker pack's high-water mark, the board's mark one table over: ABSENT while the pack
    /// is empty and untouched, and never lower than it was.
    /// </summary>
    [property: JsonPropertyName("max_pack_seq")] long? MaxPackSeq = null,
    /// <summary>
    /// The pack's two ceilings. ALWAYS present on a server that has packs — so their ABSENCE is
    /// how a client knows this server predates them, and offers no sticker button and no pack
    /// management rather than discovering a 404 when somebody taps one (docs/protocol.md, "What
    /// old clients and old servers do").
    /// </summary>
    [property: JsonPropertyName("max_pack_items")] int? MaxPackItems = null,
    [property: JsonPropertyName("max_pack_item_bytes")] long? MaxPackItemBytes = null,
    /// <summary>
    /// Who would inherit the family if the owner left RIGHT NOW — the owner's answer only, and a
    /// PREDICTION with no frame of its own. Any join or leave changes it, so it is re-read
    /// immediately before the leave dialog and never named from a cached value; absent on a fresh
    /// read means the owner is the last member and leaving DELETES the family.
    /// </summary>
    [property: JsonPropertyName("next_owner_user_id")] long? NextOwnerUserId = null,
    /// <summary>
    /// The two limits of a VIDEO MESSAGE (docs/protocol.md, "Video messages", 2026-10-05): its length, fixed at 60 000,
    /// and the byte ceiling in force. ALWAYS present on a server that has video messages, so their ABSENCE is how a
    /// client knows to offer no way of recording one and never to send <c>round</c> (<see cref="RoundVideoLimits.Of"/>).
    /// </summary>
    [property: JsonPropertyName("max_round_video_ms")] long? MaxRoundVideoMs = null,
    [property: JsonPropertyName("max_round_video_bytes")] long? MaxRoundVideoBytes = null)
{
    /// <summary>
    /// Whether this server can draw at all — the whole of the capability check for the board's
    /// backdrop and the assistant's `/draw` (docs/protocol.md, "Pictures").
    /// </summary>
    public bool CanDrawPictures => Assistant?.Images == true;

    /// <summary>
    /// ABSENT means no assistant: a client with none must not offer `@ai` in the composer,
    /// because typing it would produce nothing.
    /// </summary>
    public bool HasAssistant => Assistant is not null;
}

/// <summary>
/// What a server that has video messages says about them on <c>GET /families/mine</c>: how long one may be and how many
/// bytes (docs/protocol.md, "Video messages"). A client records to <see cref="MaxMs"/> − 500 and sends the flag only on a
/// clip within <see cref="MaxBytes"/>.
/// </summary>
public sealed record RoundVideoLimits(long MaxMs, long MaxBytes)
{
    /// <summary>
    /// Both keys, or nothing: one missing — or a number no server sends — is a server this client cannot record for, and
    /// a video entry that leads to a refusal is worse than none.
    /// </summary>
    public static RoundVideoLimits? Of(FamilyResponse family) =>
        family is { MaxRoundVideoMs: { } ms and > 0, MaxRoundVideoBytes: { } bytes and > 0 } ? new(ms, bytes) : null;
}

public sealed record AssistantDto(
    [property: JsonPropertyName("user_id")] long UserId,
    [property: JsonPropertyName("display_name")] string DisplayName,
    string Mention,
    string? Draw = null,
    bool Vision = false,
    bool Images = false,
    /// <summary>
    /// WHO ANSWERS, in the operator's own words — shown VERBATIM on the consent screen, because
    /// a person cannot weigh "some third party" (docs/protocol.md, "Consenting to the
    /// assistant"). Absent on a server that predates the field, and a client that cannot name
    /// the recipient offers no assistant there at all.
    /// </summary>
    string? Processor = null,
    /// <summary>
    /// Whether this server can turn a recording into text — the whole of the capability check for "Show Text"
    /// (docs/protocol.md, "Transcripts on request"). Absent on an older server, which reads as false.
    /// </summary>
    bool Transcribe = false,
    /// <summary>
    /// The most bytes of sound one transcript request may send; present only while <see cref="Transcribe"/> is true.
    /// 25 MiB by default and never more.
    /// </summary>
    [property: JsonPropertyName("transcribe_max_bytes")] long? TranscribeMaxBytes = null,
    /// <summary>
    /// The providers the assistant may look things up in, by NAME, in the server's order (web search, then
    /// <c>"Open-Meteo"</c>, then <c>"Wikipedia"</c>) — named on the consent screen and beside the owner's
    /// <c>ai_lookups</c> switch. ABSENT, never <c>[]</c>, on a server with no source, and on one that predates it
    /// (docs/protocol.md, "Looking things up"); read through <c>Lookups.Providers</c>, which treats an empty or blank
    /// list as absent too.
    /// </summary>
    string[]? Lookups = null,
    /// <summary>
    /// Whether the daily greeting can carry today's forecast for the family's <c>greeting_places</c>: true exactly when
    /// this server posts greetings and has its weather source on (docs/protocol.md, "Today's weather, for places the owner
    /// chose"). ALWAYS present on a server that knows it; absent on an older one, which reads as false — no places field.
    /// Bound to no family switch, <c>ai_lookups</c> included.
    /// </summary>
    [property: JsonPropertyName("greeting_weather")] bool GreetingWeather = false,
    /// <summary>
    /// Whether this server takes the family's own instructions (<c>ai_instructions</c>) — the owner's field is drawn only
    /// where it does (docs/protocol.md, "The family's own assistant"). Absent on an older server, which reads as false.
    /// </summary>
    bool Instructions = false,
    /// <summary>
    /// Whether this server keeps the family's facts: the switch, who may add, the Family Facts list and "Add to Family
    /// Facts" are all drawn only where it does. Absent on an older server, which reads as false — and has none of the
    /// <c>…/assistant/facts</c> endpoints.
    /// </summary>
    bool Facts = false);

/// <summary>
/// One of the family's facts (docs/protocol.md, <c>AssistantFact</c>): at most 500 characters, already normalised by the
/// server, with who added it — an id that may be a member who has since left — and when.
/// </summary>
public sealed record AssistantFactDto(
    long Id,
    string Text,
    [property: JsonPropertyName("added_by")] long AddedBy,
    [property: JsonPropertyName("created_at")] string? CreatedAt = null);

/// <summary><c>GET /families/mine/assistant/facts</c>: every fact, oldest first, never paged.</summary>
public sealed record AssistantFactsResponse(AssistantFactDto[]? Facts = null);

/// <summary><c>POST /families/mine/assistant/facts</c>'s <c>201</c>: the fact as the server kept it.</summary>
public sealed record AssistantFactResponse(AssistantFactDto Fact);

/// <summary>
/// <c>POST /me/assistant-consent</c> — this member's own answer to the assistant question, and
/// nobody else's: there is no shape of this request that names another member (docs/protocol.md,
/// "Consenting to the assistant").
/// </summary>
public sealed record AssistantConsentRequest(bool Granted);

/// <summary>What the server now holds: a stamp when granted, null when withdrawn.</summary>
public sealed record AssistantConsentResponse(
    [property: JsonPropertyName("assistant_consent_at")] string? AssistantConsentAt = null);

/// <summary>
/// <c>POST /me/assistant-lookup-consent</c>'s answer: the lookup stamp the server now holds, null when withdrawn
/// (docs/protocol.md, "Consenting to the assistant", amended 2026-10-03).
/// </summary>
public sealed record AssistantLookupConsentResponse(
    [property: JsonPropertyName("assistant_lookup_consent_at")] string? AssistantLookupConsentAt = null);

// ---- the family's own console --------------------------------------------

/// <summary>
/// A change to the family, by its owner. EVERY field is optional and which fields are PRESENT
/// decides what changes — sending none of them is a valid no-op.
/// </summary>
/// <remarks>
/// <b>TWO OF THESE ARE THE ONLY PLACES ON THIS WIRE WHERE `null` MEANS SOMETHING A MISSING KEY
/// DOES NOT.</b> <c>"language": null</c> CLEARS the family's language and
/// <c>"max_members": null</c> CLEARS the cap, while leaving either key out leaves it alone. The
/// booleans are not such places: each has a real default, absent leaves it alone, and there is
/// nothing for a null to mean — which is why they are <c>bool?</c> and the two clearable fields
/// need <see cref="ClearsCap"/> and <see cref="ClearsLanguage"/> to say "send the null".
/// </remarks>
public sealed record FamilyPatch
{
    [JsonPropertyName("join_policy")]
    public string? JoinPolicy { get; init; }

    [JsonPropertyName("max_members")]
    public int? MaxMembers { get; init; }

    public string? Language { get; init; }

    [JsonPropertyName("ai_history")]
    public bool? AiHistory { get; init; }

    [JsonPropertyName("ai_vision")]
    public bool? AiVision { get; init; }

    [JsonPropertyName("ai_history_photos")]
    public bool? AiHistoryPhotos { get; init; }

    [JsonPropertyName("ai_greeting")]
    public bool? AiGreeting { get; init; }

    [JsonPropertyName("ai_faces")]
    public bool? AiFaces { get; init; }

    [JsonPropertyName("ai_transcripts")]
    public bool? AiTranscripts { get; init; }

    [JsonPropertyName("ai_lookups")]
    public bool? AiLookups { get; init; }

    /// <summary>
    /// The greeting's places, REPLACING the stored list: <c>[]</c> clears it and null (the default) leaves it alone. Not a
    /// third place where <c>null</c> means something — the server refuses <c>"greeting_places": null</c>, so null here is
    /// never sent at all (docs/protocol.md, "Today's weather, for places the owner chose").
    /// </summary>
    [JsonPropertyName("greeting_places")]
    public IReadOnlyList<string>? GreetingPlaces { get; init; }

    /// <summary>
    /// The family's instructions for the assistant, REPLACING what is stored, whole: <c>""</c> clears them and null (the
    /// default) leaves them alone. Not a place where <c>null</c> means something — it is never sent.
    /// </summary>
    [JsonPropertyName("ai_instructions")]
    public string? AiInstructions { get; init; }

    [JsonPropertyName("ai_facts")]
    public bool? AiFacts { get; init; }

    /// <summary><c>"owner"</c> or <c>"members"</c>; null leaves it alone.</summary>
    [JsonPropertyName("ai_facts_editors")]
    public string? AiFactsEditors { get; init; }

    /// <summary>Send <c>"max_members": null</c> — clear the cap, rather than leave it alone.</summary>
    [JsonIgnore]
    public bool ClearsCap { get; init; }

    /// <summary>Send <c>"language": null</c> — clear it, rather than leave it alone.</summary>
    [JsonIgnore]
    public bool ClearsLanguage { get; init; }
}

public sealed record FamilyOnlyResponse(FamilyDto Family);

public sealed record MemberResponse(MemberDto Member);

public sealed record ChatResponse(ChatDto Chat);

/// <summary>
/// What <c>DELETE /chats/{id}/members/{user_id}</c> answers (docs/protocol.md, "Groups"): the group as it now stands when
/// its admin removed somebody else, and — <see cref="Chat"/> null — nothing at all when the caller LEFT, which is a
/// <c>204</c> and not "the answer could not be read".
/// </summary>
public sealed record GroupMemberAnswer(ChatDto? Chat = null)
{
    /// <summary>The caller left: the group is no longer theirs to hold.</summary>
    public bool Left => Chat is null;
}

public sealed record UserResponse(UserDto User);

public sealed record InviteCodeResponse(
    [property: JsonPropertyName("invite_code")] string InviteCode);

/// <param name="Status"><c>joined</c> or <c>pending</c>.</param>
/// <param name="FamilyId">
/// The family the code belongs to — joined, or waited on (docs/protocol.md, <c>POST /families/join</c>, 2026-10-22). Absent
/// from a server that predates several families.
/// </param>
public sealed record JoinAnswer(
    string Status,
    [property: JsonPropertyName("family_id")] long? FamilyId = null)
{
    /// <summary>Membership was immediate: the family's policy is <c>open</c>.</summary>
    public bool Joined => Status == "joined";

    /// <summary>A request was created and an owner has to answer it.</summary>
    public bool Pending => Status == "pending";
}

public sealed record JoinRequestDto(
    long Id,
    UserDto User,
    [property: JsonPropertyName("created_at")] string? CreatedAt = null);

public sealed record JoinRequestsResponse(JoinRequestDto[]? Requests);

/// <summary>
/// Who left, when an OWNER did. Absent means nobody remained and the family went with them —
/// which is a different dialog and a different confirmation.
/// </summary>
public sealed record LeftAnswer(
    [property: JsonPropertyName("new_owner_user_id")] long? NewOwnerUserId = null);

public sealed record ReportDto(
    long Id,
    UserDto Reporter,
    UserDto Reported,
    string Reason,
    [property: JsonPropertyName("created_at")] string? CreatedAt = null,
    /// <summary>Dropped once retention has swept that message; the excerpt stays.</summary>
    [property: JsonPropertyName("message_id")] long? MessageId = null,
    /// <summary>
    /// The WHOLE body, frozen when the report was raised and never cut — a moderator judging a
    /// message has to see all of it. The one quotation in this protocol that is STORED.
    /// </summary>
    [property: JsonPropertyName("message_excerpt")] string? MessageExcerpt = null,
    [property: JsonPropertyName("message_attachments")] AttachmentDto[]? MessageAttachments = null);

public sealed record ReportResponse(ReportDto Report);

/// <summary>
/// What a member said the ASSISTANT got wrong (docs/protocol.md, "Reporting the assistant"). The
/// OPERATOR's row: it is returned to the reporter's own app so it can show the report was taken,
/// and appears in no other read — the family owner's inbox included.
/// </summary>
public sealed record AssistantReportDto(
    [property: JsonPropertyName("id")] long Id,
    /// <summary>The reply reported, while it lasts. Retention drops it; the excerpt outlives it.</summary>
    [property: JsonPropertyName("message_id")] long? MessageId = null,
    /// <summary>The WHOLE reply, frozen when the report was raised.</summary>
    [property: JsonPropertyName("message_excerpt")] string? MessageExcerpt = null,
    /// <summary>`ai` for the reporter's private thread, `family` for an `@ai` answer.</summary>
    [property: JsonPropertyName("chat_kind")] string? ChatKind = null,
    [property: JsonPropertyName("reason")] string? Reason = null,
    /// <summary>The reporter's own words, when they wrote any.</summary>
    [property: JsonPropertyName("note")] string? Note = null);

public sealed record AssistantReportResponse(AssistantReportDto Report);

public sealed record ReportsResponse(ReportDto[]? Reports);

/// <summary>
/// What the family has actually sent — the same numbers for everybody, except that a member the
/// CALLER has blocked is left out of the rows.
/// </summary>
/// <remarks>
/// <b>THE ROWS DO NOT ADD UP TO THE TOTALS, AND THE GAP IS THE BLOCK.</b> The totals are the
/// family's numbers and are not projected per caller; the rows are what this caller may see of
/// them. A client must never derive a total by summing the rows, nor a member's share by dividing
/// into that sum (docs/protocol.md, "Family statistics").
/// </remarks>
public sealed record StatsResponse(
    [property: JsonPropertyName("generated_at")] string? GeneratedAt,
    StatsTotalsDto Totals,
    StatsMemberDto[]? Members,
    /// <summary>
    /// What a PAID family has used of its limits, and when the monthly ones start again (docs/protocol.md, "Family statistics",
    /// amended 2026-10-30). Absent for a free family and on a server with subscriptions off — and then no section is drawn.
    /// </summary>
    AllowanceDto? Allowance = null);

/// <summary>
/// A paid family's allowance: each limit absent when the operator turned that one off. The monthly numbers count from the 1st,
/// UTC, where the rest of the statistics count everything still here — so the two can differ, and neither is wrong.
/// </summary>
public sealed record AllowanceDto(
    [property: JsonPropertyName("renews_at")] string? RenewsAt = null,
    [property: JsonPropertyName("storage_bytes")] AllowanceUseDto? StorageBytes = null,
    [property: JsonPropertyName("ai_tokens")] AllowanceUseDto? AiTokens = null,
    AllowanceUseDto? Images = null,
    [property: JsonPropertyName("transcript_ms")] AllowanceUseDto? TranscriptMs = null);

/// <summary>One limit: how much is used, and of how much.</summary>
public sealed record AllowanceUseDto(long Used = 0, long Limit = 0);

public sealed record StatsTotalsDto(
    int Members,
    long Messages,
    [property: JsonPropertyName("board_notes")] long BoardNotes,
    StatsMediaDto? Attachments = null,
    StatsAiDto? Ai = null);

public sealed record StatsMemberDto(
    [property: JsonPropertyName("user_id")] long UserId,
    [property: JsonPropertyName("display_name")] string DisplayName,
    long Messages,
    StatsMediaDto? Attachments = null,
    StatsAiDto? Ai = null);

/// <summary>
/// <c>bytes</c> adds up what was SENT; <c>stored_bytes</c> counts each distinct file once, because
/// identical bytes are stored once per family — the difference is what dedup saved, and it is a
/// family total only.
/// </summary>
public sealed record StatsMediaDto(
    int Count,
    int Photo = 0,
    int Video = 0,
    int Audio = 0,
    int File = 0,
    int Location = 0,
    long Bytes = 0,
    [property: JsonPropertyName("stored_bytes")] long? StoredBytes = null);

/// <summary>
/// <c>images</c> counts the pictures the assistant GENERATED and is its own number rather than a
/// share of <c>questions</c>: an image model reports no tokens, so a family reading only the token
/// counts would see the expensive half of the assistant as free.
/// </summary>
/// <remarks>
/// <c>transcripts</c> and <c>transcript_duration_ms</c> are the recordings turned into text and their length: billed by
/// audio length, not tokens, and charged to the member who ASKED. A kept answer handed out again counts nothing.
/// <para>
/// <c>searches</c> counts the PAID web searches the assistant made that came back with an answer, charged to the member
/// who asked (docs/protocol.md, "Family statistics", amended 2026-10-03). Weather and Wikipedia are free and not counted;
/// an older server omits it, which reads as 0.
/// </para>
/// </remarks>
public sealed record StatsAiDto(
    int Questions,
    [property: JsonPropertyName("prompt_tokens")] long PromptTokens = 0,
    [property: JsonPropertyName("completion_tokens")] long CompletionTokens = 0,
    int Images = 0,
    int Transcripts = 0,
    [property: JsonPropertyName("transcript_duration_ms")] long TranscriptDurationMs = 0,
    int Searches = 0);

/// <summary>
/// <c>POST /chats/{id}/messages/{mid}/attachments/{aid}/transcript</c>'s answer (docs/protocol.md, "Transcripts on
/// request"). <c>text</c> is always present and <c>""</c> is SILENCE — an answer, drawn as "No speech", never an error;
/// <c>language</c> only when the provider named one, spelled as the provider spells it.
/// </summary>
/// <remarks>
/// <c>Text</c> is nullable because the DECODER can produce null — <see cref="Wire.Options"/> fills a missing key and a
/// <c>"text": null</c> alike with null, and does not respect nullable annotations — not because the protocol allows it.
/// The one reader (<c>TranscriptModel</c>) refuses such an answer as a failure; it is never read as <c>""</c>, which
/// would keep a malformed answer on this device for ever and draw it as "No speech".
/// </remarks>
public sealed record TranscriptDto(string? Text = null, string? Language = null);

public sealed record TranscriptResponse(TranscriptDto? Transcript = null);
