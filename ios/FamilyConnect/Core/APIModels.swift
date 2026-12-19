//
//  APIModels.swift
//  FamilyConnect
//
//  Codable DTOs matching docs/protocol.md exactly. Field names on the wire
//  are snake_case; we spell out explicit CodingKeys on every type rather
//  than flipping on `.convertFromSnakeCase`, because the protocol document
//  is authoritative byte-for-byte and an explicit key table is the only
//  form a reviewer can diff against it. Unknown fields are ignored by
//  Codable's default behaviour, which is the compatibility rule the
//  protocol demands of clients.
//
//  Dates: the server emits RFC 3339 UTC with a trailing "Z" and no
//  fractional seconds (e.g. "2026-08-19T17:03:12Z"), which is precisely
//  the shape Foundation's plain `.iso8601` date strategy parses — so the
//  shared decoder below uses it directly. If the server ever grew
//  fractional seconds this would need `.custom` with two formatters; it
//  deliberately doesn't until the protocol does.
//

import Foundation

// MARK: - Shared coders

/// Factories for the one JSON dialect this app speaks. Functions rather
/// than shared instances because JSONDecoder/JSONEncoder are not Sendable
/// and both the MainActor coordinator and the socket/API actors need one.
nonisolated enum APICoding {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        // Server dates are RFC 3339 "Z" with no fractional seconds — see
        // the file header for why plain .iso8601 is exactly right.
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

// MARK: - Objects (protocol.md §Objects)

/// A day and a month, with no year — deliberately, so nobody has to
/// publish their age to be wished a happy birthday (protocol.md,
/// "Birthdays").
///
/// Two integers and NOT a `Date`: the shared decoder above is `.iso8601`,
/// and there is no year here for a calendar to anchor to. 29 February is
/// a perfectly good birthday for the same reason.
///
/// One object rather than two sibling fields on `User`/`Member`, because
/// the two halves are a single fact: a birthday is either there or it is
/// not, and "month but no day" is not a state anything should handle.
nonisolated struct BirthdayDTO: Codable, Equatable, Hashable, Sendable {
    /// 1–12.
    let month: Int
    /// A day the month actually has — 1–29 for February, since no year.
    let day: Int

    init(month: Int, day: Int) {
        self.month = month
        self.day = day
    }
}

nonisolated struct UserDTO: Codable, Equatable, Sendable {
    let id: Int64
    let username: String
    let displayName: String
    let createdAt: Date?
    /// `0` = no profile picture. Absent on a server older than the
    /// avatars release, hence the default rather than an Optional.
    var avatarVersion: Int64 = 0
    /// Present when (and only when) one is set — absence IS "unset".
    var birthday: BirthdayDTO?
    /// True when this account has been deleted (protocol.md, "Deleting an
    /// account"). ABSENT on the wire when false — never `false` — so this
    /// is a defaulted Bool rather than an Optional. Such a user has no
    /// usable username, no picture and no birthday, and `displayName` is
    /// the server's ENGLISH placeholder, which a client that understands
    /// this flag replaces with its own translation.
    var deleted: Bool = false

    enum CodingKeys: String, CodingKey {
        case id
        case username
        case displayName = "display_name"
        case createdAt = "created_at"
        case avatarVersion = "avatar_version"
        case birthday
        case deleted
    }

    init(
        id: Int64,
        username: String,
        displayName: String,
        createdAt: Date?,
        avatarVersion: Int64 = 0,
        birthday: BirthdayDTO? = nil,
        deleted: Bool = false
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.createdAt = createdAt
        self.avatarVersion = avatarVersion
        self.birthday = birthday
        self.deleted = deleted
    }

    /// Hand-written because a property default is NOT what Swift's
    /// synthesized decoder falls back to — a missing key throws. The
    /// field is absent on any server older than the avatars release, and
    /// the protocol's compatibility rule says that must still decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        username = try container.decode(String.self, forKey: .username)
        displayName = try container.decode(String.self, forKey: .displayName)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        avatarVersion = try container.decodeIfPresent(Int64.self, forKey: .avatarVersion) ?? 0
        birthday = try container.decodeIfPresent(BirthdayDTO.self, forKey: .birthday)
        deleted = try container.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

nonisolated struct MemberDTO: Codable, Equatable, Identifiable, Sendable {
    let id: Int64
    let username: String
    let displayName: String
    /// "owner" | "member" — OPTIONAL, because a deleted account carries no
    /// role at all (protocol.md, "Deleting an account"). Present on every
    /// live member.
    let role: String?
    /// `0` = no profile picture. Absent on a server older than the
    /// avatars release, hence the default rather than an Optional.
    var avatarVersion: Int64 = 0
    /// Present when (and only when) one is set — absence IS "unset".
    var birthday: BirthdayDTO?
    /// True on a tombstone: an account deleted while in this family. Such
    /// a member is never in `members`, only in `former_members`, and
    /// exists there for one reason — so a stored message, note or reaction
    /// can still be given a sender. Absent on the wire when false.
    var deleted: Bool = false
    /// Whether the reader — an owner reading their own family — may reset
    /// this member's password, which needs them to own EVERY family the
    /// member is in (docs/protocol.md, "Several families", 2026-10-22).
    /// Present in the owner's own read only; nil everywhere else, and from
    /// a server that predates several families, where an owner's reset
    /// works exactly as it always did (`FamilyRules.offersPasswordReset`).
    var passwordReset: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case username
        case displayName = "display_name"
        case role
        case avatarVersion = "avatar_version"
        case birthday
        case deleted
        case passwordReset = "password_reset"
    }

    init(
        id: Int64,
        username: String,
        displayName: String,
        role: String?,
        avatarVersion: Int64 = 0,
        birthday: BirthdayDTO? = nil,
        deleted: Bool = false,
        passwordReset: Bool? = nil
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.role = role
        self.avatarVersion = avatarVersion
        self.birthday = birthday
        self.deleted = deleted
        self.passwordReset = passwordReset
    }

    /// See UserDTO.init(from:) — a defaulted property is not a decoding
    /// fallback, and this field is absent on older servers.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        username = try container.decode(String.self, forKey: .username)
        displayName = try container.decode(String.self, forKey: .displayName)
        role = try container.decodeIfPresent(String.self, forKey: .role)
        avatarVersion = try container.decodeIfPresent(Int64.self, forKey: .avatarVersion) ?? 0
        birthday = try container.decodeIfPresent(BirthdayDTO.self, forKey: .birthday)
        deleted = try container.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        passwordReset = try container.decodeIfPresent(Bool.self, forKey: .passwordReset)
    }

    /// The same member wearing a different birthday. The roster screens
    /// patch the row they already hold after an edit rather than re-reading
    /// the whole family — a birthday raises no frame and no push
    /// (protocol.md, "Birthdays"), so the editing device is the only one
    /// that can show it before the next resync.
    func withBirthday(_ birthday: BirthdayDTO?) -> MemberDTO {
        MemberDTO(
            id: id,
            username: username,
            displayName: displayName,
            role: role,
            avatarVersion: avatarVersion,
            birthday: birthday,
            deleted: deleted,
            passwordReset: passwordReset)
    }
}

nonisolated struct FamilyDTO: Codable, Equatable, Sendable {
    let id: Int64
    let name: String
    /// "open" | "approval" | "closed"
    let joinPolicy: String
    let createdAt: Date?
    /// Present when (and only when) the caller is the owner.
    let inviteCode: String?
    /// One of the nine tags in `FamilyLanguage`, or nil for UNSET — and
    /// unset is not English (protocol.md, "The family's language"). The
    /// wire says so by omitting the key, so this must stay an Optional.
    let language: String?
    /// The most members this family admits, as set by its owner, or nil
    /// when they have never set one. Absent is NOT the operator's ceiling
    /// (`MeResponse.maxFamilyMembers`): the ceiling lives in the server's
    /// config and moves between restarts, so folding the two together
    /// would make this family's own answer change when nobody in it
    /// touched anything (protocol.md, "Families").
    let maxMembers: Int?
    /// Whether a mention of `@ai` in the family chat is shown the last
    /// month of it. ALWAYS present on the wire — a switch has no "unset" —
    /// but `true` here is the fallback for a server that predates it.
    let aiHistory: Bool
    /// Whether a photograph a member points the assistant at may be shown
    /// to the model at all: one attached to a question in their OWN
    /// assistant chat, and — since #56 — one on an `@ai` message in the
    /// family chat or on the message it replies to (protocol.md,
    /// "Pictures" and "Showing the assistant a picture from the family
    /// chat"). One switch for both surfaces, deliberately.
    ///
    /// ALWAYS present on the wire for the reason `aiHistory` is, and its
    /// default is the other one: **false**. Off unless the owner turned it
    /// on, and off for every family that existed before it — which is also
    /// the right answer for a server that predates the field, so the
    /// decoder's fallback and the protocol's default are the same value.
    ///
    /// The asymmetry with `aiHistory` is the point rather than an
    /// inconsistency: history widened what a model was already being told,
    /// while a photograph is a different kind of disclosure entirely.
    let aiVision: Bool
    /// Whether an `@ai` mention in the family chat may ALSO be shown the
    /// most recent photographs of that chat — pictures nobody pointed the
    /// assistant at, on messages the mention did not touch (protocol.md,
    /// "Recent photos from the family chat"). A THIRD switch rather than
    /// a widening of `aiVision`: every owner who turned that one on did
    /// so under a sentence ending "never from an earlier message", and
    /// widening it would make that sentence false for every family that
    /// already said yes to it.
    ///
    /// ALWAYS present on the wire, and **false** by default — for every
    /// family that predates it, and for a server that predates the field,
    /// where no such photo can travel at all. It can only be true while
    /// `aiVision` is: the server refuses to turn it on otherwise and turns
    /// it off in the same write whenever `aiVision` goes off, so a PATCH
    /// answer is the only place this client learns either.
    let aiHistoryPhotos: Bool
    /// Whether the assistant may post one unprompted good-morning message a
    /// day into this family's chat (protocol.md, "The daily greeting").
    ///
    /// ALWAYS present on the wire, and **false** by default — for every
    /// family that predates it and for a server that predates the field,
    /// where no greeting can be posted at all.
    ///
    /// INDEPENDENT of the three switches above, uniquely among them. They
    /// answer widening forms of one question — how much of what this family
    /// said and photographed may be shown to a model — which is why
    /// `aiHistoryPhotos` is bound to `aiVision`. This one answers a different
    /// question: whether the assistant SPEAKS when nobody asked. Nothing it
    /// sends is the family's own words or pictures, so no setting of the
    /// others clears it and none of them gates it.
    ///
    /// It is the family's half of a two-key arrangement. The operator's half
    /// is `MeResponse.greetingsEnabled`, and a client that shows this switch
    /// shows it as the family's answer, not as a promise that a greeting will
    /// arrive.
    let aiGreeting: Bool
    /// Whether an `@ai` mention in the family chat may ALSO be shown the
    /// profile pictures of the members whose lines are in the transcript it
    /// sends (protocol.md, "Profile pictures of members"). A FIFTH switch,
    /// and the fourth about disclosure — beside `aiHistoryPhotos`, not
    /// inside it, because that switch's sentence names "the most recent
    /// photos in the family chat" and a profile picture is not in the chat.
    ///
    /// ALWAYS present on the wire and **false** by default, for every family
    /// that predates it and for a server that predates the field, which
    /// sends no face at all. It can only be true while `aiVision` is: the
    /// server refuses to turn it on otherwise and turns it off in the same
    /// write whenever `aiVision` goes off, so a PATCH answer is where this
    /// client learns either.
    let aiFaces: Bool
    /// Whether a member may ask for the text of ANOTHER member's voice
    /// note, audio file or video in the family chat (protocol.md,
    /// "Transcripts on request"). A SIXTH switch, and bound to none of the
    /// others: it widens nothing the assistant is shown — it sends one
    /// recording's sound to a speech model when somebody asks, and brings
    /// text back. A member's OWN recordings need no switch at all.
    ///
    /// ALWAYS present on the wire and **false** by default, for every family
    /// that predates it and for a server that predates the field, where no
    /// recording can be turned into text at all.
    let aiTranscripts: Bool
    /// Whether the assistant may LOOK THINGS UP for this family — send a
    /// short query or place name it wrote from a question to the providers
    /// `assistant.lookups` names (protocol.md, "Looking things up"). A
    /// SEVENTH switch, bound to none of the others, and only the owner's
    /// half of three keys: the server must have a source, and each asking
    /// member must have given the lookup consent
    /// (`MeResponse.assistantLookupConsentAt`).
    ///
    /// ALWAYS present on the wire and **false** by default, for every family
    /// that predates it and for a server that predates the field, where
    /// nothing is ever looked up.
    let aiLookups: Bool
    /// The places — at most three, as the owner typed them and the server
    /// kept them — whose weather the daily greeting mentions (protocol.md,
    /// "Today's weather, for places the owner chose"). Not a switch: these
    /// names are the one thing it sends anywhere, to the weather provider,
    /// once a day, and only while the server says
    /// `assistant.greeting_weather`.
    ///
    /// ALWAYS present on the wire and `[]` by default; read as `[]` from a
    /// server that predates the field, and from anything that is not a list
    /// of strings, rather than failing the whole family — the Family object
    /// rides on `/me`, which the app bootstraps from.
    let greetingPlaces: [String]
    /// What the OWNER told the family's assistant to be — its tone, what it
    /// is for here, what it should not do — at most 2,000 characters
    /// (protocol.md, "The family's own assistant"). Every member reads it,
    /// because it shapes every answer they get; only the owner sets it.
    ///
    /// ALWAYS present on the wire and `""` by default; read as `""` from a
    /// server that predates the field, and from anything that is not a
    /// string, rather than failing the whole family.
    let aiInstructions: String
    /// Whether the facts the family saved for its assistant are SENT — each
    /// to the embeddings deployment once, and the few closest to a question
    /// with that question. An EIGHTH switch, bound to none of the others;
    /// off keeps the facts and sends none of them.
    ///
    /// ALWAYS present on the wire and **false** by default, for every family
    /// that predates it and for a server that predates the field.
    let aiFacts: Bool
    /// Who may ADD a fact: "owner" (the default) or "members". Whoever added
    /// one may always remove it, and the owner may remove any. Anything but
    /// "members" reads as "owner" — the narrower of the two, so a value this
    /// client does not know never offers an Add the server would refuse.
    let aiFactsEditors: String
    /// "owner" | "member" — the CALLER's role in this family, carried by
    /// each entry of `GET /me`'s `families` (docs/protocol.md, "Several
    /// families", 2026-10-22). Nil on every other read of a family, where
    /// the role arrives beside it rather than inside it.
    var role: String?
    /// "free" | "paid", present only while the server's subscriptions are
    /// on (docs/protocol.md, "Paid families", 2026-10-30). Nil is a server
    /// where payment does not apply, which is every family on one that has
    /// them off.
    var plan: String?
    /// The most members this family may have whatever its owner sets — the
    /// operator's ceiling, or a paid family's lower limit. Nil from a server
    /// that predates it, where the cap picker falls back to
    /// `MeResponse.maxFamilyMembers` (`MemberCap.ceiling`).
    let memberCeiling: Int?
    /// When the server will delete this family, present only while it is a
    /// PAID family its owner's subscription does not cover. Every member's
    /// chat list shows it as a banner; a `family_plan` frame without it
    /// clears it.
    var deleteAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case role
        case plan
        case memberCeiling = "member_ceiling"
        case deleteAt = "delete_at"
        case joinPolicy = "join_policy"
        case createdAt = "created_at"
        case inviteCode = "invite_code"
        case language
        case maxMembers = "max_members"
        case aiHistory = "ai_history"
        case aiVision = "ai_vision"
        case aiHistoryPhotos = "ai_history_photos"
        case aiGreeting = "ai_greeting"
        case aiFaces = "ai_faces"
        case aiTranscripts = "ai_transcripts"
        case aiLookups = "ai_lookups"
        case greetingPlaces = "greeting_places"
        case aiInstructions = "ai_instructions"
        case aiFacts = "ai_facts"
        case aiFactsEditors = "ai_facts_editors"
    }

    init(
        id: Int64,
        name: String,
        joinPolicy: String,
        createdAt: Date?,
        inviteCode: String?,
        language: String? = nil,
        aiHistory: Bool = true,
        // DELIBERATELY UNDEFAULTED, both of them, and last. A default here
        // compiles cleanly at every field-by-field rebuild site and then
        // silently resets the value after a policy change, a code rotation
        // or an assistant edit — the class of bug the invite-code merge
        // comment in FamilyManageView already records happening once.
        // Taking the compile errors is the point.
        //
        // `aiVision` earns it twice over: it is the switch that decides
        // whether photographs leave the server, and a rebuild that dropped
        // it would show the family a setting their server does not have.
        aiVision: Bool,
        // The third switch, undefaulted for the same reason: a rebuild
        // that dropped it would show "Recent photos" off on this device
        // while the server had it on — and it decides whether photographs
        // nobody chose leave the server.
        aiHistoryPhotos: Bool,
        // And the fourth, undefaulted for the same reason once more: a
        // rebuild that dropped it would show the good-morning message off on
        // this device while the server had it on — and the family would have
        // no way to explain the message that keeps arriving.
        aiGreeting: Bool,
        // And the fifth, undefaulted for the strongest reason on this list:
        // it decides whether a member's own FACE may leave the server, and a
        // rebuild that dropped it would show that off while the server had
        // it on.
        aiFaces: Bool,
        // And the sixth, undefaulted for the same reason as the rest: it
        // decides whether another member's VOICE may leave the server, and
        // a rebuild that dropped it would show it off while the server had
        // it on.
        aiTranscripts: Bool,
        // And the seventh, undefaulted for the same reason: it decides
        // whether words the assistant writes from a member's question may
        // reach a party that is NOT the processor, and a rebuild that
        // dropped it would show it off while the server had it on.
        aiLookups: Bool,
        // And the places, undefaulted for a reason of their own: the editor
        // saves the WHOLE list, so a rebuild that dropped it would show an
        // empty list, and the owner's next added place would replace the
        // ones the server holds.
        greetingPlaces: [String],
        // And the family's own assistant, undefaulted all three. The
        // instructions for the places' reason: the field saves the WHOLE
        // text, so a rebuild that dropped it would show an empty field and
        // the owner's next edit would replace what the server holds. The
        // switch for the switches' reason: it decides whether the family's
        // facts leave the server. And who may add, because a rebuild that
        // dropped it would take a member's Add away, or show one the server
        // refuses.
        aiInstructions: String,
        aiFacts: Bool,
        aiFactsEditors: String,
        maxMembers: Int?,
        // And the three paid-family fields, undefaulted for the reason the
        // switches are: a field-by-field rebuild that dropped `deleteAt`
        // would take the deletion banner away after an owner changed the
        // cap, while the server still meant to delete the family.
        plan: String?,
        memberCeiling: Int?,
        deleteAt: Date?,
        role: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.plan = plan
        self.memberCeiling = memberCeiling
        self.deleteAt = deleteAt
        self.joinPolicy = joinPolicy
        self.createdAt = createdAt
        self.inviteCode = inviteCode
        self.language = language
        self.maxMembers = maxMembers
        self.aiHistory = aiHistory
        self.aiVision = aiVision
        self.aiHistoryPhotos = aiHistoryPhotos
        self.aiGreeting = aiGreeting
        self.aiFaces = aiFaces
        self.aiTranscripts = aiTranscripts
        self.aiLookups = aiLookups
        self.greetingPlaces = greetingPlaces
        self.aiInstructions = aiInstructions
        self.aiFacts = aiFacts
        self.aiFactsEditors = aiFactsEditors == "members" ? "members" : "owner"
    }

    /// Hand-written for the reason UserDTO's is, and this type had no
    /// decoder at all until the two fields below arrived: Swift does NOT
    /// fall back to a property's default for a missing key, it THROWS. A
    /// synthesized decoder plus `aiHistory = true` would therefore make
    /// every response from a server that predates the setting — /me
    /// included, which is what the app bootstraps from — undecodable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        joinPolicy = try container.decode(String.self, forKey: .joinPolicy)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        inviteCode = try container.decodeIfPresent(String.self, forKey: .inviteCode)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        maxMembers = try container.decodeIfPresent(Int.self, forKey: .maxMembers)
        aiHistory = try container.decodeIfPresent(Bool.self, forKey: .aiHistory) ?? true
        // FALSE, and not for compatibility's sake — it is the protocol's
        // own default. A server that predates the field is a server where
        // no photograph can reach a model, which is exactly what `false`
        // makes this client offer.
        aiVision = try container.decodeIfPresent(Bool.self, forKey: .aiVision) ?? false
        // FALSE for the same reason, one notch further: a server that
        // predates the field never sends a photo nobody pointed at, which
        // is exactly the state `false` reports.
        aiHistoryPhotos = try container.decodeIfPresent(Bool.self, forKey: .aiHistoryPhotos) ?? false
        // FALSE again, and again the protocol's own default rather than a
        // compatibility guess: a server that predates the field posts no
        // greeting at all, which is exactly what `false` reports.
        aiGreeting = try container.decodeIfPresent(Bool.self, forKey: .aiGreeting) ?? false
        // FALSE, the protocol's own default: a server that predates the
        // field sends no face, which is exactly what `false` reports.
        aiFaces = try container.decodeIfPresent(Bool.self, forKey: .aiFaces) ?? false
        // FALSE, the protocol's own default: a server that predates the
        // field turns no recording into text, which is what `false` reports.
        aiTranscripts = try container.decodeIfPresent(Bool.self, forKey: .aiTranscripts) ?? false
        // FALSE, the protocol's own default: a server that predates the
        // field looks nothing up, which is what `false` reports.
        aiLookups = try container.decodeIfPresent(Bool.self, forKey: .aiLookups) ?? false
        // EMPTY, the protocol's own default: a server that predates the
        // field sends no place anywhere. Tolerant of a malformed value for
        // the same reason, so a bad list costs the editor, not the family.
        greetingPlaces = ((try? container.decodeIfPresent([String].self, forKey: .greetingPlaces)) ?? nil) ?? []
        // The family's own assistant (protocol.md, 2026-12-11), each read
        // as the protocol's own default when absent: a server that predates
        // them has no instructions, sends no fact, and lets only the owner
        // add one. Tolerant of a malformed value, like the places.
        aiInstructions = ((try? container.decodeIfPresent(String.self, forKey: .aiInstructions)) ?? nil) ?? ""
        aiFacts = ((try? container.decodeIfPresent(Bool.self, forKey: .aiFacts)) ?? nil) ?? false
        let editors = (try? container.decodeIfPresent(String.self, forKey: .aiFactsEditors)) ?? nil
        aiFactsEditors = editors == "members" ? "members" : "owner"
        role = try container.decodeIfPresent(String.self, forKey: .role)
        // Paid families (2026-10-30). All three absent on a server from
        // before them, or with subscriptions off — the old behaviour.
        plan = try container.decodeIfPresent(String.self, forKey: .plan)
        memberCeiling = try container.decodeIfPresent(Int.self, forKey: .memberCeiling)
        deleteAt = try container.decodeIfPresent(Date.self, forKey: .deleteAt)
    }

    /// The same family, as the caller now holds it in a different role —
    /// what a `family_owner` frame does to one entry of the family list.
    func withRole(_ role: String?) -> FamilyDTO {
        var copy = self
        copy.role = role
        return copy
    }

    /// The same family after a `family_plan` frame: its plan, and its
    /// deletion date — which the frame CLEARS by leaving it out
    /// (docs/protocol.md, "Paid families").
    func withPlan(_ plan: String?, deleteAt: Date?) -> FamilyDTO {
        var copy = self
        copy.plan = plan
        copy.deleteAt = deleteAt
        return copy
    }
}

nonisolated struct PendingJoinRequestDTO: Codable, Equatable, Sendable {
    let familyID: Int64
    let familyName: String
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case familyID = "family_id"
        case familyName = "family_name"
        case createdAt = "created_at"
    }
}

nonisolated struct JoinRequestDTO: Codable, Equatable, Sendable, Identifiable {
    let id: Int64
    let user: UserDTO
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case user
        case createdAt = "created_at"
    }
}

/// One report, as the family OWNER reads it (protocol.md, "Reporting a
/// member").
///
/// Shaped after `JoinRequestDTO` because for the owner it IS the
/// join-request screen: a queue of things somebody raised, each decided
/// once and then off the list.
nonisolated struct ReportDTO: Codable, Equatable, Sendable, Identifiable {
    let id: Int64
    let reporter: UserDTO
    let reported: UserDTO
    /// One of `spam`, `harassment`, `inappropriate`, `other` — a fixed list
    /// so nine locales render a row from string resources rather than
    /// shipping untranslated prose to a moderator. An unrecognised value is
    /// kept as-is and drawn as "other" rather than failing the decode: a
    /// newer server must never make an owner's inbox unreadable.
    let reason: String
    /// The message reported, when one was named AND it still exists.
    /// Retention drops it; the excerpt outlives it, so a client draws the
    /// excerpt always and offers to jump to the message only while this
    /// survives.
    let messageID: Int64?
    /// The WHOLE reported body, frozen when the report was raised — the one
    /// quotation in this protocol that is stored rather than recomputed,
    /// because the author may edit it away and retention will sweep it.
    let messageExcerpt: String?
    /// What the reported message CARRIED, trimmed exactly as a chat-list
    /// preview is: kind and name, no dimensions and no coordinates. A photo
    /// sent without a caption has an EMPTY body, and "inappropriate" is very
    /// often exactly that message — then this is all the row has to say what
    /// was reported. Absent on a report that names a person, and gone once
    /// retention has swept the message, exactly as `messageID` is.
    let messageAttachments: [ReportedAttachmentDTO]?
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case reporter
        case reported
        case reason
        case messageID = "message_id"
        case messageExcerpt = "message_excerpt"
        case messageAttachments = "message_attachments"
        case createdAt = "created_at"
    }

    /// What this report's message carried, as the owner's inbox says it.
    var carried: String? { Self.carried(messageAttachments) }

    /// The same, over the trimmed set alone — the chat-list preview's own
    /// wording, and the web and Windows clients' mapping, so one family's
    /// owner reads the same row whichever app they open. Nil when the report
    /// names a PERSON, or a message that carried nothing: there the excerpt
    /// is the whole row.
    static func carried(_ attachments: [ReportedAttachmentDTO]?) -> String? {
        guard let first = attachments?.first, let count = attachments?.count else {
            return nil
        }
        switch first.kind {
        case ReportedAttachmentDTO.Kind.photo where count > 1:
            return String(localized: "\(count) Photos")
        case ReportedAttachmentDTO.Kind.photo:
            return String(localized: "Photo")
        case ReportedAttachmentDTO.Kind.video:
            return String(localized: "Video")
        case ReportedAttachmentDTO.Kind.audio:
            return String(localized: "Audio")
        case ReportedAttachmentDTO.Kind.location:
            return String(localized: "Location")
        default:
            // A file, or a kind a newer server added: its name where it has
            // one, and otherwise the one word that is true of both.
            let name = first.name?.isEmpty == false ? first.name : nil
            return name ?? String(localized: "File")
        }
    }
}

/// One attachment of a reported message, as the owner's inbox needs it: what
/// it is, and what it is called. No id, no size, no preview flag — and no
/// COORDINATES, deliberately: a moderator needs to know that a place was
/// sent, not where the sender was standing (protocol.md, "Reporting a
/// member").
nonisolated struct ReportedAttachmentDTO: Codable, Equatable, Sendable {
    /// The kinds the wire uses, spelled once.
    enum Kind {
        static let photo = "photo"
        static let video = "video"
        static let audio = "audio"
        static let file = "file"
        static let location = "location"
    }

    let kind: String
    /// A file's name, or the label on a voice note or a location — `null` on
    /// a photo, which renders itself.
    let name: String?
}

nonisolated struct ReportsResponse: Codable, Equatable, Sendable {
    let reports: [ReportDTO]
}

nonisolated struct ReportResponse: Codable, Equatable, Sendable {
    let report: ReportDTO
}

/// What a member said the ASSISTANT got wrong (docs/protocol.md, "Reporting
/// the assistant"). The OPERATOR's row: it comes back to the reporter's own
/// app so it can say the report was taken, and appears in no other read —
/// the family owner's inbox included.
nonisolated struct AssistantReportDTO: Codable, Equatable, Sendable {
    let id: Int64
    /// The reply reported, while it lasts. Retention drops it; the excerpt
    /// outlives it.
    let messageID: Int64?
    /// The WHOLE reply, frozen when the report was raised.
    let messageExcerpt: String?
    /// `"ai"` for the reporter's private thread, `"family"` for an `@ai`
    /// answer the whole family could already read.
    let chatKind: String?
    let reason: String?
    /// The reporter's own words, when they wrote any.
    let note: String?

    enum CodingKeys: String, CodingKey {
        case id
        case messageID = "message_id"
        case messageExcerpt = "message_excerpt"
        case chatKind = "chat_kind"
        case reason
        case note
    }
}

nonisolated struct AssistantReportResponse: Codable, Equatable, Sendable {
    let report: AssistantReportDTO
}

nonisolated struct ChatDTO: Codable, Equatable, Sendable {
    let id: Int64
    /// "family" | "direct" | "ai" | "group"
    let kind: String
    /// The family's name, the peer's display name, the assistant's name —
    /// or, for a group, the name its admin last gave it.
    let title: String
    let peerUserID: Int64?
    /// A GROUP's members, the caller included, in the order they joined
    /// (docs/protocol.md, "Groups", 2026-10-22). Absent on every other
    /// kind, and so nil — never an empty list, which would be a group of
    /// nobody.
    var memberIDs: [Int64]? = nil
    /// A GROUP's admin: the one member who may rename it, add and remove
    /// members, and delete it. Absent on every other kind.
    var adminUserID: Int64? = nil
    /// The families this chat is listed in (docs/protocol.md, "Several
    /// families", 2026-10-22): exactly one for a family chat, a group and
    /// an `ai` chat, and every family the two people share for a direct
    /// chat. Nil from a server that predates it, where it means the one
    /// family the account has.
    var familyIDs: [Int64]? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case title
        case peerUserID = "peer_user_id"
        case memberIDs = "member_ids"
        case adminUserID = "admin_user_id"
        case familyIDs = "family_ids"
    }
}

nonisolated struct ReactionDTO: Codable, Equatable, Sendable {
    let userID: Int64
    let emoji: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case emoji
    }
}

/// One option of a poll, carrying the FULL current list of user ids that
/// chose it (docs/protocol.md, "Polls").
///
/// The list is complete state and never a delta, which is what lets a
/// client draw who voted for what — and, more usefully in a family, who
/// has not voted at all. It has to be a list rather than a "did I vote"
/// flag because one frame is serialised once and sent to every
/// connection: a field whose value depends on who is reading it cannot
/// exist on this wire.
nonisolated struct PollOptionDTO: Codable, Equatable, Sendable, Identifiable {
    let id: Int64
    let text: String
    /// Empty is normal — nobody has chosen this one yet — and is NOT the
    /// same as absent, which never happens: a Poll is complete state.
    var votes: [Int64] = []

    init(id: Int64, text: String, votes: [Int64] = []) {
        self.id = id
        self.text = text
        self.votes = votes
    }

    /// Hand-written for the reason UserDTO's is: a property default is
    /// not a decoding fallback, and an option nobody has voted for could
    /// legitimately arrive with the key omitted by a future server.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        votes = try container.decodeIfPresent([Int64].self, forKey: .votes) ?? []
    }
}

/// What makes a message votable (docs/protocol.md, "Polls").
///
/// The QUESTION is deliberately not in here: it is the message body, which
/// is the whole reason a poll costs so little — a chat-list preview, a push
/// alert and a reply excerpt all read it already, with no new case between
/// them, and a client that has never heard of polls draws the question as
/// an ordinary message and loses only the buttons.
///
/// `pollSeq` and `closed` are ALWAYS on the wire, unlike `reaction_seq`: a
/// poll has a sequence from the moment it exists, and `closed` is a boolean
/// with a real default, so there is no "unset" for a missing key to mean.
/// They are therefore non-optional here.
nonisolated struct PollDTO: Codable, Equatable, Sendable {
    let pollSeq: Int64
    let closed: Bool
    /// 2–10, in creation order, and fixed for the life of the poll — the
    /// votes already cast were cast against the list as it was read.
    let options: [PollOptionDTO]

    enum CodingKeys: String, CodingKey {
        case pollSeq = "poll_seq"
        case closed
        case options
    }

    init(pollSeq: Int64, closed: Bool, options: [PollOptionDTO]) {
        self.pollSeq = pollSeq
        self.closed = closed
        self.options = options
    }

    /// The option this user currently holds, if any. One choice per
    /// member — there is no multiple choice — so the first hit is it.
    func optionHeld(by userID: Int64) -> PollOptionDTO? {
        options.first { $0.votes.contains(userID) }
    }
}

/// The quoted message on a reply — as much of it as a bubble needs to draw
/// the quote without holding the original. The server recomputes this on
/// every read, so it follows the quoted message rather than freezing at
/// send time (docs/protocol.md, "Replies").
nonisolated struct ReplyToDTO: Codable, Equatable, Sendable {
    let messageID: Int64
    let senderID: Int64
    let excerpt: String
    /// What the quoted message was itself answering — one level, and no
    /// more. Absent is normal: the quoted message was not a reply, or its
    /// own parent has been swept by retention.
    var parent: QuotedParentDTO?

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case senderID = "sender_id"
        case excerpt
        case parent
    }

    init(messageID: Int64, senderID: Int64, excerpt: String, parent: QuotedParentDTO? = nil) {
        self.messageID = messageID
        self.senderID = senderID
        self.excerpt = excerpt
        self.parent = parent
    }

    /// Hand-written because a defaulted property is NOT a decoding fallback:
    /// the synthesized initialiser THROWS on a missing key, so every message
    /// from a server that predates two-level quotes would fail to decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try container.decode(Int64.self, forKey: .messageID)
        senderID = try container.decode(Int64.self, forKey: .senderID)
        excerpt = try container.decode(String.self, forKey: .excerpt)
        parent = try container.decodeIfPresent(QuotedParentDTO.self, forKey: .parent)
    }
}

/// The second and LAST level of a quote (docs/protocol.md, "Replies").
///
/// Deliberately not the same type as `ReplyToDTO`: it has no `parent`, so
/// there is nothing for a third level to decode into.
nonisolated struct QuotedParentDTO: Codable, Equatable, Sendable {
    let messageID: Int64
    let senderID: Int64
    let excerpt: String

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case senderID = "sender_id"
        case excerpt
    }
}

/// A photo or video carried by a message.
///
/// The bytes are never in here — they come from `GET /attachments/{id}`.
/// This is what a bubble needs to lay itself out BEFORE a single byte
/// arrives: what it is, how big, what shape, and whether a preview exists
/// yet (docs/protocol.md, "Photos, videos and files").
// Hashable so a Mac window can be keyed by the attachment it shows.
nonisolated struct AttachmentDTO: Codable, Hashable, Identifiable, Sendable {
    let id: Int64
    /// "photo" | "video" | "file".
    let kind: String
    let mime: String
    let size: Int64
    let width: Int?
    let height: Int?
    let durationMS: Int?
    let hasPreview: Bool
    /// Required on a file, where it is the attachment's whole identity — a
    /// photo renders itself, where "attachment 34" tells nobody anything.
    /// Optional on audio and on a location, where it is a label.
    let name: String?
    /// Locations only, and always both: a location IS its coordinates
    /// (docs/protocol.md, "Locations"). They ride on the attachment rather
    /// than in bytes so a bubble can draw the pin the moment the message
    /// arrives, without a download that might fail.
    let latitude: Double?
    let longitude: Double?
    /// Locations only, and only when the sending device knew one: the
    /// radius in metres it believed the fix good to. Absent means UNKNOWN,
    /// which is drawn as a plain pin — never as perfect precision.
    let accuracyM: Int?
    /// True when (and only when) the message that carries this was sent as
    /// a STICKER (docs/protocol.md, "Sticker pack"): still a `kind=photo`
    /// in every other respect, drawn without a bubble and from the original
    /// bytes. ABSENT on the wire when false — never `false` — so it is a
    /// defaulted Bool, written back out only when true. A pack item's own
    /// attachment never carries it: the flag is a message's.
    ///
    /// Not to be confused with the board's "sticker note", which is the
    /// other thing this codebase calls a sticker and has nothing to do
    /// with this field.
    let sticker: Bool
    /// True when (and only when) the message that carries this was sent as
    /// a VIDEO MESSAGE (docs/protocol.md, "Video messages", #79): still a
    /// `kind=video` in every other respect, drawn as a circle with no
    /// balloon. Absent on the wire when false — never `false` — and never
    /// beside `sticker`.
    ///
    /// `isRound`, with the coding key `round`, so nothing here shadows
    /// Swift's own `round(_:)`.
    let isRound: Bool
    /// True when (and only when) the message that carries this was sent as
    /// an ANIMATION (docs/protocol.md, "Animations", #96): an animated
    /// picture the sender made into a silent looping MP4 — still a
    /// `kind=video` in every other respect, drawn as a picture that moves.
    /// Absent on the wire when false — never `false` — and never beside
    /// `sticker` or `round`. Drawn only through `isAnimation`.
    let animation: Bool
    /// A voice note's shape (docs/protocol.md, "A voice note's waveform",
    /// #79): exactly 48 lowercase hex digits, levels 0–15 in time order,
    /// computed by the sender from its meter. Audio only, and only when the
    /// sender sent one — absent on a picked sound file, an old message and
    /// anything an old server stored. Drawn through `Waveform.
    /// levelsOrPlaceholder`, so a value a reader cannot parse is a flat row,
    /// never an error. Absent on the wire when nil, and written back so.
    let waveform: String?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case mime
        case size
        case width
        case height
        case durationMS = "duration_ms"
        case hasPreview = "has_preview"
        case name
        case latitude
        case longitude
        case accuracyM = "accuracy_m"
        case sticker
        case isRound = "round"
        case animation
        case waveform
    }

    init(
        id: Int64,
        kind: String,
        mime: String,
        size: Int64,
        width: Int?,
        height: Int?,
        durationMS: Int?,
        hasPreview: Bool,
        name: String?,
        latitude: Double?,
        longitude: Double?,
        accuracyM: Int?,
        sticker: Bool = false,
        isRound: Bool = false,
        animation: Bool = false,
        waveform: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.mime = mime
        self.size = size
        self.width = width
        self.height = height
        self.durationMS = durationMS
        self.hasPreview = hasPreview
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyM = accuracyM
        self.sticker = sticker
        self.isRound = isRound
        self.animation = animation
        self.waveform = waveform
    }

    /// Hand-written for the reason `UserDTO`'s is: a property default is
    /// not a decoding fallback, and `sticker` is absent from every
    /// attachment that is not one — which is nearly all of them, and all of
    /// them on a server that predates the pack. Every other field decodes
    /// exactly as the synthesized initialiser did.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        mime = try container.decode(String.self, forKey: .mime)
        size = try container.decode(Int64.self, forKey: .size)
        width = try container.decodeIfPresent(Int.self, forKey: .width)
        height = try container.decodeIfPresent(Int.self, forKey: .height)
        durationMS = try container.decodeIfPresent(Int.self, forKey: .durationMS)
        hasPreview = try container.decode(Bool.self, forKey: .hasPreview)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        latitude = try container.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try container.decodeIfPresent(Double.self, forKey: .longitude)
        accuracyM = try container.decodeIfPresent(Int.self, forKey: .accuracyM)
        sticker = try container.decodeIfPresent(Bool.self, forKey: .sticker) ?? false
        isRound = try container.decodeIfPresent(Bool.self, forKey: .isRound) ?? false
        animation = try container.decodeIfPresent(Bool.self, forKey: .animation) ?? false
        // `try?`: a malformed value (a number, an object) must not cost the
        // whole message — it draws as the placeholder, like an unparseable
        // string does.
        waveform = (try? container.decodeIfPresent(String.self, forKey: .waveform)) ?? nil
    }

    /// And the writing half, because MessageEntity stores the set in the
    /// wire shape: absent-not-false, like every optional field here, so a
    /// stored photo stays byte-identical to what it was before the flag.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(mime, forKey: .mime)
        try container.encode(size, forKey: .size)
        try container.encodeIfPresent(width, forKey: .width)
        try container.encodeIfPresent(height, forKey: .height)
        try container.encodeIfPresent(durationMS, forKey: .durationMS)
        try container.encode(hasPreview, forKey: .hasPreview)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(latitude, forKey: .latitude)
        try container.encodeIfPresent(longitude, forKey: .longitude)
        try container.encodeIfPresent(accuracyM, forKey: .accuracyM)
        if sticker { try container.encode(true, forKey: .sticker) }
        if isRound { try container.encode(true, forKey: .isRound) }
        if animation { try container.encode(true, forKey: .animation) }
        try container.encodeIfPresent(waveform, forKey: .waveform)
    }

    var isVideo: Bool { kind == Kind.video }
    /// Drawn as an ANIMATION (docs/protocol.md, "How it is drawn"): a video
    /// carrying the flag. The flag on anything else draws as what it is.
    /// The protocol's test is a MESSAGE's — exactly one attachment — and
    /// the server refuses the flag on any other send, so the attachment's
    /// own answer is the message's.
    var isAnimation: Bool { animation && isVideo }
    var isFile: Bool { kind == Kind.file }
    var isAudio: Bool { kind == Kind.audio }
    var isLocation: Bool { kind == Kind.location }

    /// The pin, when there is one. Both halves or neither — a location with
    /// one coordinate is not a place.
    var coordinate: (latitude: Double, longitude: Double)? {
        guard isLocation, let latitude, let longitude else { return nil }
        return (latitude, longitude)
    }

    enum Kind {
        static let photo = "photo"
        static let video = "video"
        static let audio = "audio"
        static let file = "file"
        static let location = "location"
    }

    /// The same attachment with `hasPreview` replaced — the one field a
    /// client legitimately knows better than the upload response, which
    /// was minted BEFORE the preview upload ran. Every other field is
    /// fixed at upload time, so this is a copy rather than a mutation.
    func withPreviewFlag(_ hasPreview: Bool) -> AttachmentDTO {
        AttachmentDTO(
            id: id,
            kind: kind,
            mime: mime,
            size: size,
            width: width,
            height: height,
            durationMS: durationMS,
            hasPreview: hasPreview,
            name: name,
            latitude: latitude,
            longitude: longitude,
            accuracyM: accuracyM,
            sticker: sticker,
            isRound: isRound,
            animation: animation,
            waveform: waveform)
    }

    /// The types a sticker may be (docs/protocol.md, "What a sticker is
    /// made of"): WebP, which carries transparency and animation, and PNG,
    /// which an Apple device can also WRITE.
    static let stickerMIMEs: Set<String> = ["image/webp", "image/png"]

    /// What the bubble calls it: the name for a file, a word for the rest.
    var displayName: String {
        if let name, !name.isEmpty { return name }
        if isVideo { return "Video" }
        if isAudio { return "Audio" }
        if isLocation { return "Location" }
        return isFile ? "File" : "Photo"
    }

    /// "1.2 MB" — the other half of what a file row shows.
    var displaySize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    /// Aspect ratio for the bubble, or a sane default when the uploader
    /// could not determine the dimensions.
    var aspectRatio: Double {
        guard let width, let height, width > 0, height > 0 else { return 4.0 / 3.0 }
        return Double(width) / Double(height)
    }
}

nonisolated struct AttachmentResponse: Codable, Equatable, Sendable {
    let attachment: AttachmentDTO
}

nonisolated struct MessageDTO: Codable, Equatable, Sendable {
    let id: Int64
    let chatID: Int64
    let senderID: Int64
    let clientMsgID: String?
    let body: String
    let createdAt: Date
    /// Both reaction fields are present when (and only when) the message
    /// has ever been reacted to — after clearing, `reactions` is [] with
    /// the seq still present. Optional matters: ABSENCE means "no data"
    /// and must never wipe locally-held reaction state.
    let reactions: [ReactionDTO]?
    let reactionSeq: Int64?
    /// Present when (and only when) this message is a reply. Optional, so
    /// the synthesized decoder treats a missing key as "not a reply"
    /// rather than throwing — which is also what makes a server that
    /// predates replies decode.
    let replyTo: ReplyToDTO?
    /// Present when (and only when) this message is a reply: the TOP of
    /// its chain, decided by the server at send time and never changed
    /// (docs/protocol.md, "Threads"). Absent once retention has swept that
    /// root.
    let threadRootID: Int64?
    /// Present when (and only when) this message is the root of a chain
    /// with at least one reply — how many messages name it as their root,
    /// recomputed by the server on every read. Absent, never 0, elsewhere.
    let replyCount: Int64?
    /// Both present when (and only when) the body has been edited. The
    /// seq is the guard: a body only overwrites a stored one when it is
    /// at least as new (docs/protocol.md, "Editing").
    let editedAt: Date?
    let editSeq: Int64?
    /// Present when the message carries attachments — 1 to 10 of them, in
    /// the order the sender chose, and absent (never an empty array) on a
    /// message that carries none (docs/protocol.md, "Photos, videos,
    /// audio, files and locations").
    let attachments: [AttachmentDTO]?
    /// The FIRST element of `attachments`, kept on the wire for clients
    /// that predate plurality. A client that reads `attachments` ignores
    /// it — see `attachmentList`, which is the one read rule everywhere.
    let attachment: AttachmentDTO?
    /// Present when (and only when) this message is a poll — and polls
    /// exist in the FAMILY CHAT only (docs/protocol.md, "Polls"). The
    /// body is then the question.
    ///
    /// ABSENCE never means "the poll went away": a poll dies only with
    /// its message, so an incoming copy without one says nothing about a
    /// poll already stored — exactly the rule the reaction fields follow.
    let poll: PollDTO?
    /// Present when (and only when) this message is the record of a voice
    /// call (docs/protocol.md, "Voice calls"). The body is then an English
    /// placeholder a client that knows this object never shows.
    let call: CallDTO?
    /// Present when (and only when) the message names members — decided at
    /// send time, in the sender's order, never changed by an edit
    /// (docs/protocol.md, "Mentioning a member"). Absent, never [], otherwise.
    let mentions: [MentionDTO]?

    enum CodingKeys: String, CodingKey {
        case id
        case chatID = "chat_id"
        case senderID = "sender_id"
        case clientMsgID = "client_msg_id"
        case body
        case createdAt = "created_at"
        case reactions
        case reactionSeq = "reaction_seq"
        case replyTo = "reply_to"
        case threadRootID = "thread_root_id"
        case replyCount = "reply_count"
        case editedAt = "edited_at"
        case editSeq = "edit_seq"
        case attachments
        case attachment
        case poll
        case call
        case mentions
    }

    /// THE read rule for what a message carries: prefer the plural field,
    /// fall back to the legacy singular (a one-element list), and answer
    /// [] when the message carries nothing. Every consumer goes through
    /// this — reading `attachment` beside `attachments` would double the
    /// first element somewhere eventually.
    var attachmentList: [AttachmentDTO] {
        if let attachments, !attachments.isEmpty { return attachments }
        if let attachment { return [attachment] }
        return []
    }

    /// Explicit memberwise init so the reaction fields default to absent
    /// — pre-reaction construction sites (tests included) stay valid.
    init(
        id: Int64,
        chatID: Int64,
        senderID: Int64,
        clientMsgID: String?,
        body: String,
        createdAt: Date,
        reactions: [ReactionDTO]? = nil,
        reactionSeq: Int64? = nil,
        replyTo: ReplyToDTO? = nil,
        threadRootID: Int64? = nil,
        replyCount: Int64? = nil,
        editedAt: Date? = nil,
        editSeq: Int64? = nil,
        attachments: [AttachmentDTO]? = nil,
        attachment: AttachmentDTO? = nil,
        poll: PollDTO? = nil,
        call: CallDTO? = nil,
        mentions: [MentionDTO]? = nil
    ) {
        self.id = id
        self.chatID = chatID
        self.senderID = senderID
        self.clientMsgID = clientMsgID
        self.body = body
        self.createdAt = createdAt
        self.reactions = reactions
        self.reactionSeq = reactionSeq
        self.replyTo = replyTo
        self.threadRootID = threadRootID
        self.replyCount = replyCount
        self.editedAt = editedAt
        self.editSeq = editSeq
        self.attachments = attachments
        self.attachment = attachment
        self.poll = poll
        self.call = call
        self.mentions = mentions
    }
}

/// The record of a voice call, riding on the message the server writes
/// into the direct chat afterwards (docs/protocol.md, "Voice calls").
/// `outcome` is `completed`, `missed`, `declined` or `failed`;
/// `durationSecs` is present when (and only when) the call was ever
/// answered. The record's sender is the CALLER, so which side of the call
/// the reader was on is `senderID == currentUserID`.
nonisolated struct CallDTO: Codable, Equatable, Hashable, Sendable {
    let outcome: String
    let durationSecs: Int?
    /// True when the record is of a VIDEO call (docs/protocol.md,
    /// "Video"). Present on the wire when (and only when) true — absent
    /// means voice, like every optional field there.
    let video: Bool

    enum CodingKeys: String, CodingKey {
        case outcome
        case durationSecs = "duration_secs"
        case video
    }

    init(outcome: String, durationSecs: Int? = nil, video: Bool = false) {
        self.outcome = outcome
        self.durationSecs = durationSecs
        self.video = video
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        outcome = try container.decode(String.self, forKey: .outcome)
        durationSecs = try container.decodeIfPresent(Int.self, forKey: .durationSecs)
        video = try container.decodeIfPresent(Bool.self, forKey: .video) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(outcome, forKey: .outcome)
        try container.encodeIfPresent(durationSecs, forKey: .durationSecs)
        if video { try container.encode(true, forKey: .video) }
    }

    enum Outcome {
        static let completed = "completed"
        static let missed = "missed"
        static let declined = "declined"
        static let failed = "failed"
    }
}

/// One STUN or TURN server from `GET /calls/ice`. `username` and
/// `credential` on a TURN server only, and only when the operator
/// configured credentials.
nonisolated struct IceServerDTO: Codable, Equatable, Sendable {
    let urls: [String]
    let username: String?
    let credential: String?

    init(urls: [String], username: String? = nil, credential: String? = nil) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }
}

/// `GET /calls/ice` reply. Fetched at the start of every call, never
/// cached across calls: a TURN credential is minted for the caller and
/// expires, and a stale one is a call that silently cannot relay.
nonisolated struct IceServersResponse: Codable, Equatable, Sendable {
    let iceServers: [IceServerDTO]
    let ttlSecs: Int

    enum CodingKeys: String, CodingKey {
        case iceServers = "ice_servers"
        case ttlSecs = "ttl_secs"
    }
}

// MARK: - Endpoint envelopes

nonisolated struct AuthResponse: Codable, Equatable, Sendable {
    let token: String
    let user: UserDTO
}

/// `PUT /me/avatar` reply — the caller with their new `avatar_version`.
nonisolated struct AvatarResponse: Codable, Equatable, Sendable {
    let user: UserDTO
}

/// `PUT /me/birthday` reply — the caller with the birthday they just set.
/// The same shape as AvatarResponse and deliberately not the same type:
/// this file's rule is one named envelope per endpoint, so a reviewer can
/// diff it against the protocol table line by line.
nonisolated struct UserResponse: Codable, Equatable, Sendable {
    let user: UserDTO
}

nonisolated struct MeResponse: Codable, Equatable, Sendable {
    let user: UserDTO
    let family: FamilyDTO?
    /// "owner" | "member" | nil
    let role: String?
    let pendingJoinRequest: PendingJoinRequestDTO?
    /// Whether this server signals voice calls at all (docs/protocol.md,
    /// "Voice calls"). ALWAYS present on a current server; defaulted to
    /// false for one that predates calls, which is also the right answer
    /// there — it has no `call_offer` to accept.
    var callsEnabled: Bool = false
    /// Whether this server accepts VIDEO calls (`[calls] video_enabled`,
    /// docs/protocol.md, "Video"). ALWAYS present on a current server,
    /// like `calls_enabled`; defaulted to false for one that predates
    /// video — which is also the right answer there, it would refuse the
    /// offer with `video_calls_disabled`.
    var videoCallsEnabled: Bool = false
    /// Everyone this caller has blocked. ALWAYS present on the wire and
    /// `[]` when empty — the one read in this protocol where absence is
    /// not allowed to mean "leave what you hold alone", because a list
    /// that vanished when it emptied would never tell a second device
    /// about the last unblock. It is a complete state-set, so a client
    /// REPLACES what it stores with this (protocol.md, "Blocking a
    /// member"). Defaulted to `[]` for a server that predates blocking,
    /// which is also the right answer there.
    var blockedUserIDs: [Int64] = []
    /// The operator's ceiling on a family's size. ALWAYS present on a
    /// current server, and the range an owner's cap picker draws itself
    /// from rather than discovering a `validation` error when somebody
    /// saves. Nil for a server that predates the cap, where there is no
    /// ceiling to draw.
    var maxFamilyMembers: Int?
    /// How to reach the operator, absent when they published nothing. The
    /// escalation path for when the family's own moderator is the problem
    /// — a report naming the owner never reaches them (protocol.md,
    /// "Reporting a member").
    var supportContact: String?
    /// Whether this server takes NEW families at all (`[families]
    /// registration`, docs/protocol.md "Starting a family"). ALWAYS present
    /// on a current server; defaulted to TRUE for one that predates the
    /// switch, which is also the right answer there — such a server has
    /// no door to shut.
    var familyRegistrationEnabled: Bool = true
    /// How many days an account may go without a family before this server
    /// removes it; 0 when it never does, which is also the answer on a
    /// server that predates the sweep (docs/protocol.md, "Accounts without
    /// a family"). The gate says so, so the deadline is known before it is met.
    var familylessAccountTTLDays: Int = 0
    /// Whether this server posts the assistant's daily greeting at all —
    /// `[greetings]` on AND a usable assistant, since the greeting is written
    /// by that deployment (protocol.md, "The daily greeting"). ALWAYS present
    /// on a current server; defaulted to FALSE for one that predates it,
    /// which is also the right answer there.
    ///
    /// It exists for the reason `callsEnabled` does. `ai_greeting` is only
    /// the family's half, so without this an owner who turned their half on
    /// and saw nothing all week could not tell a server that never posts from
    /// a switch that did not save.
    var greetingsEnabled: Bool = false
    /// When this caller agreed that their words may go to the model, or
    /// nil if they have not — and nil on a server with no assistant, which
    /// a client never has to tell apart because such a server offers no
    /// `ai` chat (protocol.md, "Consenting to the assistant"). Read at
    /// step 1 of the resync, so the composer knows before it is drawn.
    var assistantConsentAt: Date?
    /// When this caller agreed that the assistant may send a query or place
    /// name it wrote from their question to the lookup providers, or nil
    /// (protocol.md, "Consenting to the assistant", amended 2026-10-03).
    /// Null both when they have not agreed and when the server has no
    /// lookup source; absent — nil — on a server that predates it.
    var assistantLookupConsentAt: Date?
    /// Every family the caller is in, home family first, each with its own
    /// `role` (docs/protocol.md, "Several families", 2026-10-22). NIL — not
    /// empty — from a server that predates several families: that is how
    /// this client knows to speak to it about `family` alone, by the old
    /// paths (`FamilyRules.families(from:)`). `[]` is an account in none.
    var families: [FamilyDTO]?
    /// The caller's pending join requests, to any number of families.
    /// Always present beside `families`; `[]` from an older server, which
    /// carries its one request in `pendingJoinRequest`.
    var pendingJoinRequests: [PendingJoinRequestDTO] = []
    /// Invitations waiting on the caller, oldest first.
    var invitations: [InvitationDTO] = []
    /// `[families] member_families`: whether a member may start another
    /// family in the app. False from a server that predates it, which has
    /// no such door.
    var memberFamiliesEnabled: Bool = false
    /// The most families one account may be in; 1 from a server that
    /// predates several families, which is the truth there.
    var maxFamiliesPerAccount: Int = 1
    /// `[subscriptions] enabled`: whether a NEW family on this server needs
    /// its owner's App Store subscription (docs/protocol.md, "Paid
    /// families", 2026-10-30). ALWAYS present on a current server; false
    /// for one that predates it, which is also the truth there. Everything
    /// below is meaningful only while this is true.
    var subscriptionsEnabled: Bool = false
    /// The operator's product ids, in the order given — what the
    /// subscription screen sells.
    var subscriptionProducts: [String] = []
    /// The random UUID this server keeps for the account, which a purchase
    /// carries as `appAccountToken` so Apple learns nothing about who it is.
    var appAccountToken: String?
    /// Days an unpaid family has before it is deleted.
    var unpaidDays: Int?
    /// What a paid family gets, each limit present only while it is on.
    var paidFamilyLimits: PaidFamilyLimitsDTO?
    /// The caller's own subscription — the active one, else the one that
    /// ended last — or nil when they never had one.
    var subscription: SubscriptionDTO?

    enum CodingKeys: String, CodingKey {
        case user
        case family
        case role
        case subscriptionsEnabled = "subscriptions_enabled"
        case subscriptionProducts = "subscription_products"
        case appAccountToken = "app_account_token"
        case unpaidDays = "unpaid_days"
        case paidFamilyLimits = "paid_family_limits"
        case subscription
        case pendingJoinRequest = "pending_join_request"
        case families
        case pendingJoinRequests = "pending_join_requests"
        case invitations
        case memberFamiliesEnabled = "member_families_enabled"
        case maxFamiliesPerAccount = "max_families_per_account"
        case callsEnabled = "calls_enabled"
        case videoCallsEnabled = "video_calls_enabled"
        case blockedUserIDs = "blocked_user_ids"
        case maxFamilyMembers = "max_family_members"
        case supportContact = "support_contact"
        case familyRegistrationEnabled = "family_registration_enabled"
        case familylessAccountTTLDays = "familyless_account_ttl_days"
        case greetingsEnabled = "greetings_enabled"
        case assistantConsentAt = "assistant_consent_at"
        case assistantLookupConsentAt = "assistant_lookup_consent_at"
    }

    init(
        user: UserDTO,
        family: FamilyDTO?,
        role: String?,
        pendingJoinRequest: PendingJoinRequestDTO?,
        callsEnabled: Bool = false,
        videoCallsEnabled: Bool = false,
        blockedUserIDs: [Int64] = [],
        maxFamilyMembers: Int? = nil,
        supportContact: String? = nil,
        familyRegistrationEnabled: Bool = true,
        familylessAccountTTLDays: Int = 0,
        greetingsEnabled: Bool = false,
        assistantConsentAt: Date? = nil,
        assistantLookupConsentAt: Date? = nil,
        families: [FamilyDTO]? = nil,
        pendingJoinRequests: [PendingJoinRequestDTO] = [],
        invitations: [InvitationDTO] = [],
        memberFamiliesEnabled: Bool = false,
        maxFamiliesPerAccount: Int = 1,
        subscriptionsEnabled: Bool = false,
        subscriptionProducts: [String] = [],
        appAccountToken: String? = nil,
        unpaidDays: Int? = nil,
        paidFamilyLimits: PaidFamilyLimitsDTO? = nil,
        subscription: SubscriptionDTO? = nil
    ) {
        self.subscriptionsEnabled = subscriptionsEnabled
        self.subscriptionProducts = subscriptionProducts
        self.appAccountToken = appAccountToken
        self.unpaidDays = unpaidDays
        self.paidFamilyLimits = paidFamilyLimits
        self.subscription = subscription
        self.families = families
        self.pendingJoinRequests = pendingJoinRequests
        self.invitations = invitations
        self.memberFamiliesEnabled = memberFamiliesEnabled
        self.maxFamiliesPerAccount = maxFamiliesPerAccount
        self.user = user
        self.family = family
        self.role = role
        self.pendingJoinRequest = pendingJoinRequest
        self.callsEnabled = callsEnabled
        self.videoCallsEnabled = videoCallsEnabled
        self.blockedUserIDs = blockedUserIDs
        self.maxFamilyMembers = maxFamilyMembers
        self.supportContact = supportContact
        self.familyRegistrationEnabled = familyRegistrationEnabled
        self.familylessAccountTTLDays = familylessAccountTTLDays
        self.greetingsEnabled = greetingsEnabled
        self.assistantConsentAt = assistantConsentAt
        self.assistantLookupConsentAt = assistantLookupConsentAt
    }

    /// Hand-written for the reason every other defaulted field on this
    /// wire is: a property default is not a decoding fallback.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = try container.decode(UserDTO.self, forKey: .user)
        family = try container.decodeIfPresent(FamilyDTO.self, forKey: .family)
        role = try container.decodeIfPresent(String.self, forKey: .role)
        pendingJoinRequest = try container.decodeIfPresent(PendingJoinRequestDTO.self, forKey: .pendingJoinRequest)
        callsEnabled = try container.decodeIfPresent(Bool.self, forKey: .callsEnabled) ?? false
        videoCallsEnabled = try container.decodeIfPresent(Bool.self, forKey: .videoCallsEnabled) ?? false
        blockedUserIDs = try container.decodeIfPresent([Int64].self, forKey: .blockedUserIDs) ?? []
        maxFamilyMembers = try container.decodeIfPresent(Int.self, forKey: .maxFamilyMembers)
        supportContact = try container.decodeIfPresent(String.self, forKey: .supportContact)
        // Absent on a server from before the switch, which has no door to
        // shut — so absence reads as open (docs/protocol.md, `GET /me`).
        familyRegistrationEnabled = try container.decodeIfPresent(Bool.self, forKey: .familyRegistrationEnabled) ?? true
        // Absent on a server from before the sweep, which removes nothing.
        familylessAccountTTLDays = try container.decodeIfPresent(Int.self, forKey: .familylessAccountTTLDays) ?? 0
        // Absent on a server from before the greeting, which posts none.
        greetingsEnabled = try container.decodeIfPresent(Bool.self, forKey: .greetingsEnabled) ?? false
        // Absent on a server from before the assistant was asked about,
        // and null for anybody who has not answered — both of which mean
        // "has not agreed", which is what nil says here.
        assistantConsentAt = try container.decodeIfPresent(Date.self, forKey: .assistantConsentAt)
        // Absent on a server from before lookups, which looks nothing up —
        // the same answer as null.
        assistantLookupConsentAt = try container.decodeIfPresent(
            Date.self, forKey: .assistantLookupConsentAt)
        // Several families (2026-10-22). Absent on a server from before
        // them — `families` stays nil, which is the one signal that this
        // server must be spoken to about the home family alone.
        families = try container.decodeIfPresent([FamilyDTO].self, forKey: .families)
        pendingJoinRequests = try container.decodeIfPresent(
            [PendingJoinRequestDTO].self, forKey: .pendingJoinRequests) ?? []
        invitations = try container.decodeIfPresent([InvitationDTO].self, forKey: .invitations) ?? []
        memberFamiliesEnabled = try container.decodeIfPresent(Bool.self, forKey: .memberFamiliesEnabled) ?? false
        maxFamiliesPerAccount = try container.decodeIfPresent(Int.self, forKey: .maxFamiliesPerAccount) ?? 1
        // Paid families (2026-10-30). Absent on a server from before them,
        // which charges for nothing — so absence reads as off, and the rest
        // is read only for a server that says on.
        subscriptionsEnabled = try container.decodeIfPresent(Bool.self, forKey: .subscriptionsEnabled) ?? false
        subscriptionProducts = try container.decodeIfPresent([String].self, forKey: .subscriptionProducts) ?? []
        appAccountToken = try container.decodeIfPresent(String.self, forKey: .appAccountToken)
        unpaidDays = try container.decodeIfPresent(Int.self, forKey: .unpaidDays)
        paidFamilyLimits = try container.decodeIfPresent(PaidFamilyLimitsDTO.self, forKey: .paidFamilyLimits)
        subscription = try container.decodeIfPresent(SubscriptionDTO.self, forKey: .subscription)
    }
}

/// An App Store subscription as the server holds it (docs/protocol.md,
/// "Paid families", 2026-10-30) — the caller's own, on `GET /me` and as the
/// answer to `PUT /me/subscription`.
nonisolated struct SubscriptionDTO: Codable, Equatable, Sendable {
    let productID: String
    /// "Production" | "Sandbox"
    let environment: String
    /// When it stops covering anything: the expiry, or Apple's grace-period
    /// end when that is later.
    let expiresAt: Date
    /// Not revoked or refunded, and `expiresAt` still ahead.
    let active: Bool
    /// Whether it will renew, when the server knows; nil when it does not.
    var renews: Bool?

    enum CodingKeys: String, CodingKey {
        case productID = "product_id"
        case environment
        case expiresAt = "expires_at"
        case active
        case renews
    }
}

/// What a paid family gets (`paid_family_limits` on `GET /me`). Each limit
/// is present only while the operator has it on, so the subscription screen
/// says only what is true on this server.
nonisolated struct PaidFamilyLimitsDTO: Codable, Equatable, Sendable {
    var members: Int?
    var storageBytes: Int64?
    var aiTokens: Int64?
    var images: Int?
    var transcriptMS: Int64?

    enum CodingKeys: String, CodingKey {
        case members
        case storageBytes = "storage_bytes"
        case aiTokens = "ai_tokens"
        case images
        case transcriptMS = "transcript_ms"
    }

    /// Any of the assistant's three monthly limits.
    var limitsAssistant: Bool {
        aiTokens != nil || images != nil || transcriptMS != nil
    }
}

/// `PUT /me/subscription` reply — the caller's resulting subscription,
/// which is not necessarily the one just sent.
nonisolated struct SubscriptionResponse: Codable, Equatable, Sendable {
    let subscription: SubscriptionDTO?
}

/// An owner's invitation into their family, pending until the invited
/// person accepts or declines (docs/protocol.md, "Several families",
/// 2026-10-22). `user` is the invited person; the owner's own list and the
/// invited person's list carry the same object.
nonisolated struct InvitationDTO: Codable, Equatable, Identifiable, Sendable {
    let id: Int64
    let familyID: Int64
    let familyName: String
    let invitedBy: UserDTO
    let user: UserDTO
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case familyID = "family_id"
        case familyName = "family_name"
        case invitedBy = "invited_by"
        case user
        case createdAt = "created_at"
    }
}

nonisolated struct InvitationResponse: Codable, Equatable, Sendable {
    let invitation: InvitationDTO
}

nonisolated struct InvitationsResponse: Codable, Equatable, Sendable {
    let invitations: [InvitationDTO]
}

/// The body of a `POST /families/leave` that handed the family on. Absent
/// entirely when the answer was `204` — an ordinary member leaving, or the
/// last one, which deletes the family instead of passing it.
nonisolated struct LeaveFamilyResponse: Codable, Equatable, Sendable {
    let newOwnerUserID: Int64?

    enum CodingKeys: String, CodingKey {
        case newOwnerUserID = "new_owner_user_id"
    }
}

nonisolated struct FamilyResponse: Codable, Equatable, Sendable {
    let family: FamilyDTO
}

nonisolated struct JoinResponse: Codable, Equatable, Sendable {
    /// "joined" | "pending"
    let status: String
    /// The family the code belongs to — the one joined, or waited on
    /// (docs/protocol.md, `POST /families/join`, 2026-10-22). Nil from a
    /// server that predates it.
    var familyID: Int64? = nil

    enum CodingKeys: String, CodingKey {
        case status
        case familyID = "family_id"
    }
}

/// The assistant, as `GET /families/mine` reports it.
///
/// Not a `MemberDTO` and deliberately not in `members`: it belongs to no
/// family, cannot be messaged one-to-one, removed, made owner or given a
/// password, and every screen that lists people would need a special case
/// for it. What it IS good for is naming its messages in the family chat —
/// its reserved account is absent from the roster on purpose, so a lookup
/// there finds nothing — and telling the composer the feature exists.
nonisolated struct AssistantDTO: Codable, Equatable, Sendable {
    let userID: Int64
    let displayName: String
    /// The token that summons it, from the server rather than hard-coded:
    /// the grammar is shared (AssistantMention) but the spelling belongs to
    /// the protocol, and a client inventing its own would be unanswerable.
    let mention: String
    /// The picture token, alongside `mention` and for the same reason. Its
    /// value is fixed and this client still mirrors the grammar by value;
    /// the field is here so it can be CERTAIN the server it is talking to
    /// means the same five characters by it (protocol.md, "Pictures").
    /// Absent on a server that predates pictures, where `images` is false
    /// too and nothing is offered anyway.
    let draw: String?
    /// This SERVER has a deployment that can look at a picture. It says
    /// nothing about whether THIS family has allowed it — that is
    /// `ai_vision` on the Family object, and a client needs both to be true
    /// before it offers to attach a picture in an `ai` chat. Since #56 the
    /// same pair decides whether a photo on an `@ai` message, or on the
    /// message it replies to, travels with the mention (protocol.md,
    /// "Showing the assistant a picture from the family chat").
    let vision: Bool
    /// This server can generate one. A client offers the `/draw`
    /// affordance only when this is true, for the reason the whole
    /// `assistant` object exists: an affordance that silently does nothing
    /// is worse than one that is not there. Since #56 it also means the
    /// assistant may draw unasked; the reply is the picture message a
    /// `/draw` already produces, so nothing is offered or drawn differently
    /// for it (protocol.md, "Drawing without being told to").
    let images: Bool
    /// WHO ANSWERS, in the operator's own words — "Microsoft — Azure
    /// OpenAI (Sweden Central)", or whoever their deployment belongs to.
    /// Shown VERBATIM on the consent screen, because a person cannot weigh
    /// "some third party" (protocol.md, "Consenting to the assistant").
    ///
    /// Absent on a server that predates the field. A client that cannot
    /// name the recipient cannot ask the question honestly, so it offers
    /// no assistant at all there — see `AssistantConsent.isAvailable`.
    let processor: String?
    /// This SERVER has a transcription deployment (protocol.md,
    /// "Transcripts on request"). A client offers "Show Text" only when it
    /// is true. Absent — false — on a server that predates it.
    let transcribe: Bool
    /// The most bytes of sound one transcript request may send, present
    /// only when `transcribe` is true: 25 MiB by default and never more.
    let transcribeMaxBytes: Int64?
    /// The providers the assistant may look things up in, by name, in the
    /// server's order — web search, then "Open-Meteo", then "Wikipedia"
    /// (protocol.md, "Looking things up"). Named on the consent screen and
    /// under the owner's switch, the way `processor` is. ABSENT — nil —
    /// when the server has no source, and on a server that predates it;
    /// the server never sends `[]`, and this client reads one as absent.
    let lookups: [String]?
    /// This server posts the daily greeting AND may fetch the weather for
    /// it (protocol.md, "Today's weather, for places the owner chose"). The
    /// owner's place list is offered only when it is true; absent — false —
    /// on a server that predates it. It does not depend on the family's
    /// `ai_lookups` switch.
    let greetingWeather: Bool
    /// This SERVER takes the owner's instructions for the family's
    /// assistant (protocol.md, "The family's own assistant"). A client
    /// offers the instructions field only when it is true. Absent — false —
    /// on a server that predates it.
    let instructions: Bool
    /// This SERVER has an embeddings deployment, so a family's saved facts
    /// can go with its questions. A client offers Add and the owner's
    /// switch only when it is true. Absent — false — on a server that
    /// predates it.
    let facts: Bool

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
        case mention
        case draw
        case vision
        case images
        case processor
        case transcribe
        case transcribeMaxBytes = "transcribe_max_bytes"
        case lookups
        case greetingWeather = "greeting_weather"
        case instructions
        case facts
    }

    init(
        userID: Int64,
        displayName: String,
        mention: String,
        draw: String? = nil,
        vision: Bool = false,
        images: Bool = false,
        processor: String? = nil,
        transcribe: Bool = false,
        transcribeMaxBytes: Int64? = nil,
        lookups: [String]? = nil,
        greetingWeather: Bool = false,
        instructions: Bool = false,
        facts: Bool = false
    ) {
        self.userID = userID
        self.displayName = displayName
        self.mention = mention
        self.draw = draw
        self.vision = vision
        self.images = images
        self.processor = processor
        self.transcribe = transcribe
        self.transcribeMaxBytes = transcribeMaxBytes
        self.lookups = lookups
        self.greetingWeather = greetingWeather
        self.instructions = instructions
        self.facts = facts
    }

    /// Hand-written for the reason `UserDTO`'s is: a property default is
    /// not a decoding fallback, and all three keys below are absent on
    /// every server that predates pictures. FALSE is the honest answer
    /// there — such a server can neither see nor draw — so an old server
    /// and a server with no vision/images deployment configured produce
    /// exactly the same client, which is the point of the flags.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        userID = try container.decode(Int64.self, forKey: .userID)
        displayName = try container.decode(String.self, forKey: .displayName)
        mention = try container.decode(String.self, forKey: .mention)
        draw = try container.decodeIfPresent(String.self, forKey: .draw)
        vision = try container.decodeIfPresent(Bool.self, forKey: .vision) ?? false
        images = try container.decodeIfPresent(Bool.self, forKey: .images) ?? false
        processor = try container.decodeIfPresent(String.self, forKey: .processor)
        // FALSE for a server that predates transcripts, which can turn no
        // recording into text — the same answer as one with no deployment.
        transcribe = try container.decodeIfPresent(Bool.self, forKey: .transcribe) ?? false
        transcribeMaxBytes = try container.decodeIfPresent(Int64.self, forKey: .transcribeMaxBytes)
        // Tolerant: anything that is not a list of names reads as "no
        // source" rather than failing the whole roster, and so do blank
        // names and an empty list — a footnote naming nobody is the hole
        // the consent screen exists to avoid.
        let names = ((try? container.decodeIfPresent([String].self, forKey: .lookups)) ?? nil)?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        lookups = (names?.isEmpty ?? true) ? nil : names
        // FALSE when absent or malformed: a server that predates the field
        // fetches no weather for a greeting, and the place editor is absent.
        greetingWeather = ((try? container.decodeIfPresent(Bool.self, forKey: .greetingWeather)) ?? nil) ?? false
        // FALSE when absent or malformed: a server that predates the family's
        // own assistant takes no instructions and keeps no facts, and the
        // owner's field and the facts screen are absent.
        instructions = ((try? container.decodeIfPresent(Bool.self, forKey: .instructions)) ?? nil) ?? false
        facts = ((try? container.decodeIfPresent(Bool.self, forKey: .facts)) ?? nil) ?? false
    }
}

nonisolated struct FamilyMineResponse: Codable, Equatable, Sendable {
    let family: FamilyDTO
    let members: [MemberDTO]
    /// The accounts deleted while in this family, each with `deleted: true`
    /// and no role. Omitted by the server when there are none, hence the
    /// hand-written decoder below rather than an Optional nobody wants to
    /// unwrap at every call site.
    ///
    /// They are NOT members: they hold no role, are offered to nobody as
    /// somebody to chat with, and count towards nothing. A client stores
    /// both arrays in one place — that is what lets a stored message still
    /// name its sender — and draws only `members`.
    let formerMembers: [MemberDTO]
    /// Absent when the server has no assistant configured — which is the
    /// whole of the capability check.
    let assistant: AssistantDTO?
    /// Everyone this caller has blocked. ALWAYS present on the wire and
    /// `[]` when empty — the one read in this protocol where absence is
    /// not allowed to mean "leave what you hold alone", because a list
    /// that vanished when it emptied would never tell a second device
    /// about the last unblock. It is a complete state-set, so a client
    /// REPLACES what it stores with this (protocol.md, "Blocking a
    /// member"). Defaulted to `[]` for a server that predates blocking,
    /// which is also the right answer there.
    let blockedUserIDs: [Int64]
    /// Who would inherit this family if the owner left right now — present
    /// for the OWNER only, and absent when they are the last member, which
    /// is a DIFFERENT dialog: leaving then deletes the family.
    ///
    /// A PREDICTION, not a fact. Any join or leave changes the answer and
    /// none of them raises a frame for it, so a client re-reads
    /// `GET /families/mine` immediately before it shows the leave dialog
    /// and never names a successor from a cached value (protocol.md,
    /// `GET /families/mine`).
    let nextOwnerUserID: Int64?
    /// The board cursor, omitted while the board has never been written to.
    /// It rides along on the call every client already makes on resync, so
    /// learning whether a board catch-up is needed costs no extra request.
    let maxBoardSeq: Int64?
    /// The sticker pack's cursor, omitted while the pack has never been
    /// written to — the board's arrangement, on the same call
    /// (docs/protocol.md, "Sticker pack").
    let maxPackSeq: Int64?
    /// How many stickers one family's pack may hold, and how many bytes one
    /// of them may be. ALWAYS present on a server that has packs, so their
    /// ABSENCE is the capability check: a server that predates the pack
    /// sends neither, and this client then offers no sticker button and no
    /// pack management rather than discovering a 404 when somebody taps.
    let maxPackItems: Int?
    let maxPackItemBytes: Int?
    /// Video messages (#79; docs/protocol.md, "Video messages"): the longest
    /// one, and the most bytes one may be. ALWAYS present on a server that
    /// has them, so their absence is the capability check — a server that
    /// predates them is offered no video entry and never sent `round`.
    let maxRoundVideoMS: UInt64?
    let maxRoundVideoBytes: Int?

    enum CodingKeys: String, CodingKey {
        case family
        case members
        case formerMembers = "former_members"
        case assistant
        case maxBoardSeq = "max_board_seq"
        case maxPackSeq = "max_pack_seq"
        case maxPackItems = "max_pack_items"
        case maxPackItemBytes = "max_pack_item_bytes"
        case maxRoundVideoMS = "max_round_video_ms"
        case maxRoundVideoBytes = "max_round_video_bytes"
        case blockedUserIDs = "blocked_user_ids"
        case nextOwnerUserID = "next_owner_user_id"
    }

    init(
        family: FamilyDTO,
        members: [MemberDTO],
        formerMembers: [MemberDTO] = [],
        assistant: AssistantDTO? = nil,
        maxBoardSeq: Int64? = nil,
        blockedUserIDs: [Int64] = [],
        nextOwnerUserID: Int64? = nil,
        maxPackSeq: Int64? = nil,
        maxPackItems: Int? = nil,
        maxPackItemBytes: Int? = nil,
        maxRoundVideoMS: UInt64? = nil,
        maxRoundVideoBytes: Int? = nil
    ) {
        self.maxRoundVideoMS = maxRoundVideoMS
        self.maxRoundVideoBytes = maxRoundVideoBytes
        self.blockedUserIDs = blockedUserIDs
        self.nextOwnerUserID = nextOwnerUserID
        self.family = family
        self.members = members
        self.formerMembers = formerMembers
        self.assistant = assistant
        self.maxBoardSeq = maxBoardSeq
        self.maxPackSeq = maxPackSeq
        self.maxPackItems = maxPackItems
        self.maxPackItemBytes = maxPackItemBytes
    }

    /// Hand-written for the reason UserDTO's is: a property default is not
    /// a decoding fallback, and `former_members` is absent from every
    /// response of a family that has never lost anybody — which is most of
    /// them, and all of them on a server that predates account deletion.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        family = try container.decode(FamilyDTO.self, forKey: .family)
        members = try container.decode([MemberDTO].self, forKey: .members)
        formerMembers = try container.decodeIfPresent([MemberDTO].self, forKey: .formerMembers) ?? []
        assistant = try container.decodeIfPresent(AssistantDTO.self, forKey: .assistant)
        maxBoardSeq = try container.decodeIfPresent(Int64.self, forKey: .maxBoardSeq)
        maxPackSeq = try container.decodeIfPresent(Int64.self, forKey: .maxPackSeq)
        maxPackItems = try container.decodeIfPresent(Int.self, forKey: .maxPackItems)
        maxPackItemBytes = try container.decodeIfPresent(Int.self, forKey: .maxPackItemBytes)
        // Lenient: a malformed value reads as absent — no video entry —
        // rather than failing the whole roster.
        maxRoundVideoMS = (try? container.decodeIfPresent(UInt64.self, forKey: .maxRoundVideoMS)) ?? nil
        maxRoundVideoBytes = (try? container.decodeIfPresent(Int.self, forKey: .maxRoundVideoBytes)) ?? nil
        blockedUserIDs = try container.decodeIfPresent([Int64].self, forKey: .blockedUserIDs) ?? []
        nextOwnerUserID = try container.decodeIfPresent(Int64.self, forKey: .nextOwnerUserID)
    }
}

nonisolated struct InviteCodeResponse: Codable, Equatable, Sendable {
    let inviteCode: String

    enum CodingKeys: String, CodingKey {
        case inviteCode = "invite_code"
    }
}

nonisolated struct JoinRequestsResponse: Codable, Equatable, Sendable {
    let requests: [JoinRequestDTO]
}

nonisolated struct MemberResponse: Codable, Equatable, Sendable {
    let member: MemberDTO
}

/// One sticker note on the family board.
///
/// A TOMBSTONE is the same object with `deleted: true` and no content: the
/// change feed has to be able to say "this note is gone", and an absent row
/// cannot say anything (docs/protocol.md, "Board"). Every content field is
/// therefore optional — a tombstone carries only `id`, `deleted` and
/// `boardSeq`.
///
/// `size` is optional for a second reason: a server from before the field
/// existed never sends it, and such a note is `medium` — the one size every
/// note had then — rather than a decode failure.
nonisolated struct NoteDTO: Codable, Equatable, Sendable {
    let id: Int64
    let authorID: Int64?
    let text: String?
    let color: String?
    let size: String?
    /// One of plain/serif/mono/casual — an INTENT each client draws with a
    /// system face of its own. Nil on a tombstone, and nil from a server
    /// that predates the field, which reads as `plain` (docs/protocol.md,
    /// "Board").
    let font: String?
    /// `text` or `photo`. Nil on a tombstone, and nil from a server that
    /// predates the field, which reads as `text` (docs/protocol.md,
    /// "Board").
    let kind: String?
    /// The picture: the content of a `photo` note, the backdrop of an
    /// `event`, and absent on a text one.
    let attachment: AttachmentDTO?
    /// An `event` and nowhere else (docs/protocol.md, "Board").
    let startsAt: Date?
    let endsAt: Date?
    let place: String?
    /// Who is planning to come. `[]` on an event nobody has answered,
    /// nil on every other kind — the difference is the point.
    let rsvps: [RsvpDTO]?
    /// The things to do, in the author's order. `[]` on a task list
    /// nothing has been written into yet, nil on every other kind — the
    /// difference is the point, as with `rsvps` (docs/protocol.md,
    /// "Board").
    let items: [TaskItemDTO]?
    /// The members this note NAMES, in the author's order
    /// (docs/protocol.md, "Board"). Absent when it names nobody.
    let mentions: [MentionDTO]?
    let x: Double?
    let y: Double?
    let createdAt: Date?
    let updatedAt: Date?
    let boardSeq: Int64
    /// The `board_seq` of the last change to what the note SAYS — nil on a
    /// tombstone, and nil from a server that predates the field, which is
    /// why it is optional and not merely 0 (docs/protocol.md, "Board").
    /// A move, a resize and a recolour leave it where it was; that is what
    /// makes it, and not `boardSeq`, the number a badge may count.
    let contentSeq: Int64?
    let deleted: Bool?
    /// The family whose board the note is on (docs/protocol.md, "Several
    /// families", 2026-10-22). Nil from a server that predates it, where
    /// the board is the one family's.
    var familyID: Int64? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case authorID = "author_id"
        case text
        case color
        case size
        case font
        case kind
        case attachment
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case place
        case rsvps
        case items
        case mentions
        case x
        case y
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case boardSeq = "board_seq"
        case contentSeq = "content_seq"
        case deleted
        case familyID = "family_id"
    }

    var isTombstone: Bool { deleted == true }
}

/// One member's answer to an event: `going`, `maybe` or `no`, one per
/// member (docs/protocol.md, "Board").
nonisolated struct RsvpDTO: Codable, Equatable, Hashable, Sendable {
    let userID: Int64
    let answer: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case answer
    }
}

/// One line of a task list (docs/protocol.md, "Board").
///
/// `id` is the server's and stable for the life of the line: it is what a
/// tick refers to, and what carries a tick through the author's rewrite.
nonisolated struct TaskItemDTO: Codable, Equatable, Hashable, Sendable {
    let id: Int64
    let text: String
    let done: Bool
    /// Who ticked it — nil while it is not done, and nil on a tick whose
    /// account has since been deleted.
    let doneBy: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case done
        case doneBy = "done_by"
    }
}

nonisolated struct BoardResponse: Codable, Equatable, Sendable {
    let notes: [NoteDTO]
    let maxBoardSeq: Int64

    enum CodingKeys: String, CodingKey {
        case notes
        case maxBoardSeq = "max_board_seq"
    }
}

nonisolated struct BoardChangesResponse: Codable, Equatable, Sendable {
    let notes: [NoteDTO]
}

nonisolated struct NoteResponse: Codable, Equatable, Sendable {
    let note: NoteDTO
}

/// One sticker of the family's pack (docs/protocol.md, "Sticker pack").
///
/// "Pack" on the wire, "sticker" to people — and NOT the board's sticker
/// note, which is `NoteDTO` above. The vocabulary is split on purpose so no
/// type has to be read twice to know which is meant.
///
/// A TOMBSTONE is the same object with `deleted: true` and nothing else but
/// `id` and `pack_seq`, for the reason a note's is: the change feed has to
/// be able to say "this one is gone". Every content field is therefore
/// optional.
nonisolated struct PackItemDTO: Codable, Equatable, Sendable {
    let id: Int64
    /// Who added it. Still names them after they have left or deleted their
    /// account — the item is the family's, and stays.
    let addedBy: Int64?
    /// An ordinary `kind=photo` attachment whose bytes ARE the sticker. It
    /// never carries `sticker: true`; that flag is a message's.
    let attachment: AttachmentDTO?
    /// A few words for a screen reader, present when (and only when)
    /// whoever added it gave some. Never drawn over the picture.
    let label: String?
    let createdAt: Date?
    let packSeq: Int64
    let deleted: Bool?
    /// Whose pack it is in (docs/protocol.md, "Several families",
    /// 2026-10-22). Nil from a server that predates it.
    var familyID: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case addedBy = "added_by"
        case attachment
        case label
        case createdAt = "created_at"
        case packSeq = "pack_seq"
        case deleted
        case familyID = "family_id"
    }

    var isTombstone: Bool { deleted == true }

    init(
        id: Int64,
        addedBy: Int64? = nil,
        attachment: AttachmentDTO? = nil,
        label: String? = nil,
        createdAt: Date? = nil,
        packSeq: Int64,
        deleted: Bool? = nil,
        familyID: Int64? = nil
    ) {
        self.id = id
        self.addedBy = addedBy
        self.attachment = attachment
        self.label = label
        self.createdAt = createdAt
        self.packSeq = packSeq
        self.deleted = deleted
        self.familyID = familyID
    }
}

/// `GET /families/mine/pack` — the WHOLE pack as it now stands, in the
/// order the items were added, with no tombstones. `maxPackSeq` is 0 for a
/// pack nobody has ever written to.
nonisolated struct PackResponse: Codable, Equatable, Sendable {
    let items: [PackItemDTO]
    let maxPackSeq: Int64

    enum CodingKeys: String, CodingKey {
        case items
        case maxPackSeq = "max_pack_seq"
    }
}

/// `GET /families/mine/pack/changes` — one catch-up page, tombstones
/// included, ascending by `pack_seq`.
nonisolated struct PackChangesResponse: Codable, Equatable, Sendable {
    let items: [PackItemDTO]
}

/// `POST /families/mine/pack` — the item, new (201) or already there (200).
nonisolated struct PackItemResponse: Codable, Equatable, Sendable {
    let item: PackItemDTO
}

/// One thing the family wants its assistant to know (protocol.md, "The
/// family's own assistant", 2026-12-11). Every member reads them; whoever
/// added one, and the owner, may remove it.
///
/// No sequence and no frame: a client re-reads the list each time it shows
/// it, so nothing here is stored.
nonisolated struct AssistantFactDTO: Codable, Equatable, Identifiable, Sendable {
    let id: Int64
    let text: String
    /// Who added it — possibly somebody who has since left the family, whose
    /// name the roster no longer has.
    let addedBy: Int64
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case addedBy = "added_by"
        case createdAt = "created_at"
    }
}

nonisolated struct AssistantFactsResponse: Codable, Equatable, Sendable {
    let facts: [AssistantFactDTO]
}

nonisolated struct AssistantFactResponse: Codable, Equatable, Sendable {
    let fact: AssistantFactDTO
}

nonisolated struct ChatListItemDTO: Codable, Equatable, Sendable {
    let chat: ChatDTO
    let lastMessage: MessageDTO?
    let unreadCount: Int
    /// Max reaction_seq over the chat's messages; omitted by the server
    /// while no message in the chat has ever been reacted to (treat as 0).
    let maxReactionSeq: Int64?
    /// Max edit_seq over the chat's messages; omitted while nothing in the
    /// chat has been edited (treat as 0). The twin of maxReactionSeq, and
    /// the reason a client knows whether an edit catch-up is worth a
    /// request at all.
    let maxEditSeq: Int64?
    /// Max poll_seq over the chat's messages; omitted while the chat
    /// holds no poll at all (treat as 0). The third of the same shape,
    /// and what tells a client whether a poll catch-up is worth a
    /// request — a family that has never run a poll costs none.
    let maxPollSeq: Int64?
    /// The CALLER'S OWN read marker for this chat — the value `POST
    /// /chats/{id}/read` and the `read` frame maintain, monotonic and
    /// shared across every device this person owns. The other half of
    /// `unread_count`, off the same row of the same query, so the two
    /// always describe one instant.
    ///
    /// Unlike the three `max_*_seq` cursors it is ALWAYS present and `0`
    /// is a real answer — "has never reported reading anything here" —
    /// rather than an absent one. It is Optional here for exactly one
    /// reason: a server binary older than the field omits it, and this
    /// client must go on reading its chat list. Nothing else has to care,
    /// because the marker is applied monotonically (`max(stored,
    /// received)`) and absent therefore lands in the same place as 0 — on
    /// the stored value, unchanged.
    ///
    /// It is an id THRESHOLD and never a reference: retention may already
    /// have swept the message it names, so nothing may try to fetch it.
    let lastReadMessageID: Int64?
    /// `true` when (and only when) an unread message in the chat names the
    /// caller — a filter over the rows `unread_count` counts, never a
    /// second definition of unread. Absent otherwise, never `false`
    /// (docs/protocol.md, "Mentioning a member").
    let mentioned: Bool?

    enum CodingKeys: String, CodingKey {
        case chat
        case lastMessage = "last_message"
        case unreadCount = "unread_count"
        case maxReactionSeq = "max_reaction_seq"
        case maxEditSeq = "max_edit_seq"
        case maxPollSeq = "max_poll_seq"
        case lastReadMessageID = "last_read_message_id"
        case mentioned
    }

    /// Explicit memberwise init so the seq fields default to absent —
    /// construction sites that predate them stay valid.
    init(
        chat: ChatDTO,
        lastMessage: MessageDTO?,
        unreadCount: Int,
        maxReactionSeq: Int64? = nil,
        maxEditSeq: Int64? = nil,
        maxPollSeq: Int64? = nil,
        lastReadMessageID: Int64? = nil,
        mentioned: Bool? = nil
    ) {
        self.chat = chat
        self.lastMessage = lastMessage
        self.unreadCount = unreadCount
        self.maxReactionSeq = maxReactionSeq
        self.maxEditSeq = maxEditSeq
        self.maxPollSeq = maxPollSeq
        self.lastReadMessageID = lastReadMessageID
        self.mentioned = mentioned
    }
}

nonisolated struct ChatsResponse: Codable, Equatable, Sendable {
    let chats: [ChatListItemDTO]
}

nonisolated struct ChatResponse: Codable, Equatable, Sendable {
    let chat: ChatDTO
}

nonisolated struct MessagesResponse: Codable, Equatable, Sendable {
    let messages: [MessageDTO]
}

nonisolated struct MessageResponse: Codable, Equatable, Sendable {
    let message: MessageDTO
}

/// One message's full reaction state: the body of the PUT/DELETE
/// reaction endpoints and the page entry of GET /chats/{id}/reactions.
nonisolated struct ReactionStateDTO: Codable, Equatable, Sendable {
    let messageID: Int64
    let reactionSeq: Int64
    let reactions: [ReactionDTO]

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case reactionSeq = "reaction_seq"
        case reactions
    }
}

nonisolated struct MessageReactionsResponse: Codable, Equatable, Sendable {
    let messageReactions: [ReactionStateDTO]

    enum CodingKeys: String, CodingKey {
        case messageReactions = "message_reactions"
    }
}

/// One message's full poll state: the body of the vote / retract / close
/// endpoints and the page entry of GET /chats/{id}/polls.
///
/// The seq lives INSIDE the poll here, unlike the reaction shape where it
/// is a sibling of the array — the protocol puts it there because a poll
/// always has one, so there is no state without a sequence to guard it.
nonisolated struct PollStateDTO: Codable, Equatable, Sendable {
    let messageID: Int64
    let poll: PollDTO

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case poll
    }
}

nonisolated struct ChatPollsResponse: Codable, Equatable, Sendable {
    let polls: [PollStateDTO]
}

nonisolated struct DeviceResponse: Codable, Equatable, Sendable {
    let deviceID: Int64

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
    }
}

// MARK: - Error shape (protocol.md §Error shape)

nonisolated struct APIErrorBody: Codable, Equatable, Sendable {
    struct Payload: Codable, Equatable, Sendable {
        let code: String
        let message: String?
    }
    let error: Payload
}

// MARK: - Family statistics

/// What the family has actually sent (docs/protocol.md, "Family
/// statistics"). Every member sees the same numbers.
nonisolated struct FamilyStatsDTO: Codable, Equatable, Sendable {
    let totals: StatsTotalsDTO
    let members: [MemberStatsDTO]
    /// What a PAID family has used of its limits, and when the monthly ones
    /// start again (docs/protocol.md, "Family statistics", amended
    /// 2026-10-30). Absent for a free family and on a server with
    /// subscriptions off — and then no section is drawn.
    var allowance: AllowanceDTO?
}

/// A paid family's allowance. Each limit is absent when the operator turned
/// that one off.
nonisolated struct AllowanceDTO: Codable, Equatable, Sendable {
    /// The start of the next UTC month, when the monthly limits renew.
    let renewsAt: Date
    var storageBytes: AllowanceUsageDTO?
    var aiTokens: AllowanceUsageDTO?
    var images: AllowanceUsageDTO?
    var transcriptMS: AllowanceUsageDTO?

    enum CodingKeys: String, CodingKey {
        case renewsAt = "renews_at"
        case storageBytes = "storage_bytes"
        case aiTokens = "ai_tokens"
        case images
        case transcriptMS = "transcript_ms"
    }
}

nonisolated struct AllowanceUsageDTO: Codable, Equatable, Sendable {
    let used: Int64
    let limit: Int64
}

nonisolated struct StatsTotalsDTO: Codable, Equatable, Sendable {
    let members: Int
    let messages: Int
    let boardNotes: Int
    let attachments: AttachmentStatsDTO
    let ai: AiStatsDTO

    enum CodingKeys: String, CodingKey {
        case members
        case messages
        case boardNotes = "board_notes"
        case attachments
        case ai
    }
}

nonisolated struct MemberStatsDTO: Codable, Equatable, Sendable, Identifiable {
    var id: Int64 { userID }
    let userID: Int64
    let displayName: String
    let messages: Int
    let attachments: AttachmentStatsDTO
    let ai: AiStatsDTO

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
        case messages
        case attachments
        case ai
    }
}

nonisolated struct AttachmentStatsDTO: Codable, Equatable, Sendable {
    let count: Int
    let bytes: Int64
    let photo: Int
    let video: Int
    let audio: Int
    let file: Int
    /// Each distinct file counted once. Family totals only — a file two
    /// members both sent belongs to neither alone, so there is no
    /// per-member share of it.
    var storedBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case count, bytes, photo, video, audio, file
        case storedBytes = "stored_bytes"
    }
}

nonisolated struct AiStatsDTO: Codable, Equatable, Sendable {
    let questions: Int
    let promptTokens: Int
    let completionTokens: Int
    /// The pictures the assistant GENERATED, and its own number rather
    /// than a share of `questions`, because it is the only one of these
    /// that maps to a per-picture bill: an image model reports no tokens,
    /// so a picture answer is one question, zero prompt tokens, zero
    /// completion tokens and one image (protocol.md, "Family statistics").
    ///
    /// A family shown only the token counts would therefore see the
    /// expensive half of their assistant as free, which is the whole
    /// reason this field is on the wire and the whole reason a client
    /// draws it.
    let images: Int
    /// Recordings turned into text by a provider call, charged to the
    /// member who ASKED (protocol.md, "Transcripts on request"). A kept
    /// answer handed out again counts nothing. Its own number because a
    /// speech model is billed by audio length, not tokens.
    let transcripts: Int
    /// The total length of those recordings, in milliseconds — the bill.
    let transcriptDurationMS: Int64
    /// Paid WEB SEARCHES that came back with an answer, charged to the
    /// member who asked (protocol.md, "Family statistics"). Weather and
    /// Wikipedia are free and not counted. Its own number for the reason
    /// `images` is: it maps to a per-search bill no token count shows.
    let searches: Int

    enum CodingKeys: String, CodingKey {
        case questions
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case images
        case transcripts
        case transcriptDurationMS = "transcript_duration_ms"
        case searches
    }

    init(
        questions: Int, promptTokens: Int, completionTokens: Int, images: Int = 0,
        transcripts: Int = 0, transcriptDurationMS: Int64 = 0, searches: Int = 0
    ) {
        self.questions = questions
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.images = images
        self.transcripts = transcripts
        self.transcriptDurationMS = transcriptDurationMS
        self.searches = searches
    }

    /// Hand-written for the reason `UserDTO`'s is: a property default is
    /// not a decoding fallback, and `images` is absent from every response
    /// of a server that predates pictures. Zero is the honest answer
    /// there — such a server has generated none and can generate none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        questions = try container.decode(Int.self, forKey: .questions)
        promptTokens = try container.decode(Int.self, forKey: .promptTokens)
        completionTokens = try container.decode(Int.self, forKey: .completionTokens)
        images = try container.decodeIfPresent(Int.self, forKey: .images) ?? 0
        // Zero for a server that predates transcripts, for the reason
        // `images` is: it has made none and can make none.
        transcripts = try container.decodeIfPresent(Int.self, forKey: .transcripts) ?? 0
        transcriptDurationMS = try container.decodeIfPresent(
            Int64.self, forKey: .transcriptDurationMS) ?? 0
        // Zero for a server that predates lookups: it has searched nothing.
        searches = try container.decodeIfPresent(Int.self, forKey: .searches) ?? 0
    }
}

/// The answer to `POST …/attachments/{id}/transcript` (protocol.md,
/// "Transcripts on request"). `text` is always present, and EMPTY means
/// the recording had no speech in it — an answer, drawn as "No speech",
/// never an error. `language` only when the provider named one, spelled
/// as the provider spells it; shown at most, never depended on.
nonisolated struct TranscriptDTO: Codable, Equatable, Sendable {
    let text: String
    let language: String?
}

nonisolated struct TranscriptResponse: Codable, Equatable, Sendable {
    let transcript: TranscriptDTO
}
