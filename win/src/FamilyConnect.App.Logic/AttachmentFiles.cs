using System.Globalization;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;
using FamilyConnect.Core.Store;

namespace FamilyConnect.App.Logic;

/// <summary>One attachment of a message, as a menu lists it when there are several to pick from (#138).</summary>
public sealed record AttachmentChoice(AttachmentDto Attachment, string Label);

/// <summary>
/// What the window asks of an attachment before it draws or saves one — ported from the web client's
/// attachment view, which is where these rules were first written down, and tested with its vectors.
/// </summary>
public static class AttachmentFiles
{
    /// <summary>Which bytes a tile draws.</summary>
    public enum TileSource
    {
        /// <summary>Nothing to fetch: a video with no poster is drawn as a labelled box.</summary>
        None,

        /// <summary>The small copy the uploader made.</summary>
        Preview,

        /// <summary>The photo itself, when it has no small copy.</summary>
        Original,
    }

    /// <summary>
    /// The preview when there is one; a PHOTO's own bytes when there is not; and for a video without a
    /// poster, nothing — a tile never downloads a whole video to draw itself.
    /// </summary>
    /// <remarks>
    /// A STICKER IS ALWAYS ITS ORIGINAL, whatever <c>has_preview</c> says. A preview is a JPEG — no
    /// transparency, one frame — and the flag can be true on a sticker nobody made a preview for: an
    /// upload whose bytes the family already holds inherits it from the row it deduplicated against,
    /// and somebody may once have sent that same PNG as a photograph (docs/protocol.md, "And it has no
    /// preview").
    /// </remarks>
    public static TileSource SourceFor(AttachmentDto attachment) =>
        attachment.Sticker ? TileSource.Original
        : attachment.HasPreview ? TileSource.Preview
        : attachment.Kind == "photo" ? TileSource.Original
        : TileSource.None;

    /// <summary>
    /// Win32's device names, which are reserved in EVERY directory and with ANY extension.
    /// </summary>
    private static readonly HashSet<string> ReservedStems = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    /// <summary>
    /// A file name safe to write: never a path, never a character Windows refuses, and never one of
    /// Win32's device names.
    /// </summary>
    /// <remarks>
    /// The name comes from whoever sent the attachment, and the server does not vet it: for a file it
    /// checks that the name is 1..=MAX_NAME_LEN characters after trimming and nothing else
    /// (<c>handlers_attachment.rs</c>). So this is not a belt to the server's braces — it is the only
    /// guard there is.
    /// <para>
    /// The device names are the part that is easy to miss. Win32 resolves CON, PRN, AUX, NUL, COM1-9
    /// and LPT1-9 to a DEVICE in every directory and with any extension, so a temp path ending in
    /// "CON.txt" is the console rather than a file: the write goes to the device (or fails) and
    /// opening the saved file then cannot work, leaving the reader with "Something went wrong" and no
    /// way to rename anything. A leading underscore is enough to make it an ordinary name again.
    /// </para>
    /// </remarks>
    public static string SafeFileName(string name)
    {
        var bare = Path.GetFileName(name.Replace('\\', '/').Split('/').Last());
        var invalid = Path.GetInvalidFileNameChars();
        var cleaned = string.Concat(bare.Select(c => invalid.Contains(c) ? '_' : c)).Trim().TrimEnd('.');
        if (cleaned.Length == 0)
        {
            return "attachment.bin";
        }
        var stem = Path.GetFileNameWithoutExtension(cleaned);
        return ReservedStems.Contains(stem) ? "_" + cleaned : cleaned;
    }

    /// <summary>
    /// What a board note's attachment is saved as: its own name, or one made from its kind and type. A chat's attachments
    /// are named by <see cref="SaveName"/>, which knows when the message was sent.
    /// </summary>
    public static string FileName(AttachmentDto attachment)
    {
        if (attachment.Name is { Length: > 0 } name)
        {
            return name;
        }
        return $"{attachment.Kind}-{Math.Max(attachment.Id, 0)}.{KnownExtension(attachment.Mime) ?? "bin"}";
    }

    // ---- saving, sharing and opening a chat's attachments (#138, #185) ---------------------------------------------
    //
    // ONE rule on every client (docs/attachment-saving-2026-12-15.md): every attachment that is a file can be saved and
    // shared, from the viewer and from the message's menu. A location is not a file — everything it has is on the
    // attachment, and asking the server for its bytes is a 400 — so it gets neither. iOS, the Mac, Android, Linux and the
    // web carry the same rule and the same names.

    /// <summary>Whether there are bytes to save: everything but a location.</summary>
    public static bool HasFile(AttachmentDto attachment) => attachment.Kind != "location";

    /// <summary>Whether the attachment came with a name of its own — a file. An empty one is no name.</summary>
    public static bool HasOwnName(AttachmentDto attachment) => !string.IsNullOrEmpty(attachment.Name);

    /// <summary>What Share hands over: the first attachment with a file, as on every other client.</summary>
    public static AttachmentDto? ShareTarget(IEnumerable<AttachmentDto> attachments) => attachments.FirstOrDefault(HasFile);

    /// <summary>
    /// What "Save As…" lists when a message has several: each attachment with a file — a file by its own name, anything
    /// else by its kind, numbered when the kind repeats ("Photo 1", "Photo 2"). The number follows the word with a plain
    /// space, which reads in every language the app speaks without a sentence of its own.
    /// </summary>
    public static IReadOnlyList<AttachmentChoice> Choices(IEnumerable<AttachmentDto> attachments, IStringCatalog say) =>
        Listed(attachments.Where(HasFile), say);

    /// <summary>What "Open File" lists: the message's files, by their names.</summary>
    public static IReadOnlyList<AttachmentChoice> Files(IEnumerable<AttachmentDto> attachments, IStringCatalog say) =>
        Listed(attachments.Where(attachment => attachment.Kind == "file"), say);

    private static List<AttachmentChoice> Listed(IEnumerable<AttachmentDto> targets, IStringCatalog say)
    {
        var all = targets.ToList();
        var counts = all.Where(target => !HasOwnName(target))
            .GroupBy(target => KindWord(target, say))
            .ToDictionary(group => group.Key, group => group.Count());
        var seen = new Dictionary<string, int>();
        return [.. all.Select(target =>
        {
            if (HasOwnName(target))
            {
                return new AttachmentChoice(target, target.Name!);
            }
            var kind = KindWord(target, say);
            seen[kind] = seen.GetValueOrDefault(kind) + 1;
            var label = counts[kind] > 1 ? $"{kind} {seen[kind].ToString(CultureInfo.InvariantCulture)}" : kind;
            return new AttachmentChoice(target, label);
        })];
    }

    /// <summary>The kind's own word, from the catalogue every client shares.</summary>
    public static string KindWord(AttachmentDto attachment, IStringCatalog say)
    {
        ArgumentNullException.ThrowIfNull(say);
        var video = attachment.Kind == "video";
        return attachment.Sticker ? say.Get("Sticker")
            : video && attachment.Round ? say.Get("Video message")
            : video && attachment.Animation ? say.Get("GIF")
            : video ? say.Get("Video")
            : attachment.Kind == "audio" ? say.Get("Audio")
            : say.Get("Photo");
    }

    /// <summary>
    /// What a chat's attachment is saved and shared as (#138): a file keeps its own name, cleaned; anything else is
    /// <c>&lt;kind&gt; yyyy-MM-dd HH.mm.ss[ (n)].&lt;ext&gt;</c> — its kind's word, when the message was sent in this device's
    /// zone, and from the second of a kind in one message on, its place among them.
    /// </summary>
    /// <param name="attachment">The one being saved.</param>
    /// <param name="attachments">
    /// Everything it was sent with — the message's attachments, or the viewer's album of its photos and videos. Counted per
    /// kind, so the two count the same.
    /// </param>
    /// <param name="sentAt">When the message was sent.</param>
    /// <param name="zone">The zone the time is written in: the device's, except under test.</param>
    /// <param name="say">The catalogue the kind's word comes from.</param>
    public static string SaveName(
        AttachmentDto attachment, IEnumerable<AttachmentDto> attachments, DateTimeOffset sentAt, TimeZoneInfo zone,
        IStringCatalog say)
    {
        if (HasOwnName(attachment))
        {
            return SafeFileName(attachment.Name!);
        }
        var kind = KindWord(attachment, say);
        var siblings = attachments.Where(other => !HasOwnName(other) && KindWord(other, say) == kind).ToList();
        var position = siblings.FindIndex(other => other.Id == attachment.Id) + 1;
        var suffix = position > 1 ? $" ({position.ToString(CultureInfo.InvariantCulture)})" : string.Empty;
        return SafeFileName($"{kind} {Timestamp(sentAt, zone)}{suffix}.{Extension(attachment)}");
    }

    /// <summary>When a message was sent, from its wire stamp — or now, for a stamp that is not one.</summary>
    public static DateTimeOffset SentAt(MessageDto message) =>
        Times.Instant(message.CreatedAt) is { } milliseconds
            ? DateTimeOffset.FromUnixTimeMilliseconds(milliseconds)
            : DateTimeOffset.UtcNow;

    /// <summary>
    /// <c>yyyy-MM-dd HH.mm.ss</c> in <paramref name="zone"/>: Gregorian, ASCII digits, and DOTS — <c>:</c> is not allowed in a
    /// Windows file name. Every separator is quoted: in a custom format <c>:</c> and <c>/</c> are the culture's, and even
    /// the invariant culture is not asked.
    /// </summary>
    public static string Timestamp(DateTimeOffset instant, TimeZoneInfo zone) =>
        TimeZoneInfo.ConvertTime(instant, zone)
            .ToString("yyyy'-'MM'-'dd' 'HH'.'mm'.'ss", CultureInfo.InvariantCulture);

    /// <summary>
    /// The extension for an attachment's type: every type the server accepts (<c>server/src/models.rs</c>, <c>ACCEPTED</c>),
    /// so nothing is saved as something else; for a type it does not, the kind's usual one.
    /// </summary>
    public static string Extension(AttachmentDto attachment) =>
        KnownExtension(attachment.Mime)
        ?? (attachment.Kind == "video" ? "mp4" : attachment.Kind == "audio" ? "m4a" : "jpg");

    private static string? KnownExtension(string? mime) =>
        mime?.Split(';')[0].Trim().ToLowerInvariant() switch
        {
            "image/jpeg" => "jpg",
            "image/png" => "png",
            "image/heic" => "heic",
            "image/heif" => "heif",
            "image/webp" => "webp",
            "video/mp4" => "mp4",
            "video/quicktime" => "mov",
            "audio/mp4" or "audio/m4a" or "audio/x-m4a" => "m4a",
            "audio/mpeg" => "mp3",
            "audio/ogg" => "ogg",
            "audio/aac" => "aac",
            "audio/wav" or "audio/x-wav" => "wav",
            _ => null,
        };

    /// <summary>
    /// A long name with its middle given up, so its start AND its extension stay readable. Counted in
    /// scalars, so a cut never splits an emoji's surrogate pair.
    /// </summary>
    public static string MiddleTruncate(string name, int room)
    {
        var scalars = name.EnumerateRunes().Select(rune => rune.ToString()).ToList();
        if (scalars.Count <= room || room < 5)
        {
            return name;
        }
        var tail = (room - 1) / 3;
        var head = room - 1 - tail;
        return string.Concat(scalars.Take(head)) + "…" + string.Concat(scalars.Skip(scalars.Count - tail));
    }
}
