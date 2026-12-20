using System.Globalization;
using FamilyConnect.App.Logic;
using FamilyConnect.App.Services;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;
using FamilyConnect.Core.Store;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;
using static FamilyConnect.App.Views.Dialogs;

namespace FamilyConnect.App.Views;

/// <summary>
/// The family: who is in it, with a way to message, report or block each — and, for its owner, the
/// invite code, the join requests and the report inbox, and a birthday, a password reset and a
/// removal on each member (the web client's family pane; the house rules are the next screen's).
/// </summary>
/// <remarks>
/// <para>
/// <b>A REMOVAL IS ASKED ABOUT FIRST</b> — the iPhone asks and the Mac does not, and the web and this
/// client side with the iPhone. A member the reader has blocked is not offered "Message", which would
/// only be refused.
/// </para>
/// <para>
/// <b>A FULL FAMILY LEAVES A REQUEST WAITING.</b> <c>family_full</c> on an approval is a condition and
/// not a decision: the row stays, and the owner is told what would let it in.
/// </para>
/// <para>
/// <b>A JOIN REQUEST IS DRAWN WITH INITIALS ONLY.</b> The server shows a stranger's picture to nobody,
/// and a refusal cached now would outlive the approval.
/// </para>
/// </remarks>
public sealed partial class FamilyView : UserControl
{
    private readonly AppServices services;
    private readonly Connection connection;
    private readonly FamilyModel family;
    private readonly Action<long> openChat;
    private readonly Action onRoster;
    private readonly Action<long, bool> onBlock;
    private readonly Action<SessionState> onSession;
    private readonly Action<Resync.Report> onResync;
    private readonly Dictionary<string, BitmapImage> faces = [];

    /// <summary>
    /// The family's CHAT stickers (docs/protocol.md, "Sticker pack") — not the board's cards: the pack, what has been
    /// decoded of it, and whether an add or a removal is under way.
    /// </summary>
    /// <remarks>
    /// The grid's stickers MOVE where this machine can and Windows' animation effects are on, only while on screen ("Sticker
    /// pack", amended 2026-10-19, #96) — on a <see cref="StickerShelf{TPicture}"/> of the conversation's own budget, which
    /// makes the least recently drawn still, moved by one <see cref="StickerAnimator"/>.
    /// </remarks>
    private readonly PackModel pack;
    private readonly Action<PackItemDto> onPack;
    private readonly StickerAnimator stickers;
    private readonly StickerShelf<StickerPicture> stickerThumbs;
    private bool changingPack;
    private IReadOnlyList<JoinRequestDto> requests = [];
    private IReadOnlyList<ReportDto> reports = [];

    /// <summary>This family's pending invitations, read with the owner's other lists (docs/protocol.md, "Several families").</summary>
    private IReadOnlyList<InvitationDto> invitations = [];
    private readonly InviteModel invites;
    private long? withdrawing;
    private readonly Action<InvitationDto> onInvitation;
    private readonly Action<long> onInvitationGone;

    /// <summary>The family these lists are of — another family shown takes them away until they are read for it.</summary>
    private long? listsFamily;
    private bool busy;
    private long? deciding;
    private long? resolving;
    private int redrawQueued;

    // The house rules: what is on its way, and whether this redraw is the screen talking to itself.
    private readonly CapDraft limit;
    private string? policyAsked;
    private FamilyPatch? pending;
    private bool drawing;

    // The greeting's places (docs/protocol.md, "Today's weather, for places the owner chose"): the three fields as they
    // are being edited, and the controls that draw them.
    private readonly PlacesDraft places = new();
    private bool savingPlaces;
    private readonly Grid[] placeRows;
    private readonly TextBox[] placeBoxes;
    private readonly Button[] placeRemovers;

    // The family's own assistant (docs/protocol.md, "The family's own assistant"): the facts as last read — facts take no
    // frame, so they are read whenever this screen opens, after every change and after a reconnect, and never kept
    // anywhere else — and the owner's instructions while they are being written.
    private readonly FactsModel factsModel;
    private IReadOnlyList<AssistantFactDto> facts = [];
    private bool factsAsked;
    private bool factsLoaded;
    private bool changingFacts;
    private string? instructionsDraft;
    private string? instructionsRefusal;
    private bool savingInstructions;

    internal FamilyView(AppServices services, Connection connection, Action close, Action<long> openChat)
    {
        this.services = services;
        this.connection = connection;
        this.openChat = openChat;
        family = new FamilyModel(connection.Api, connection.Chats);
        invites = new InviteModel(connection.Api, connection.Chats);
        factsModel = new FactsModel(connection.Api);
        listsFamily = connection.Session.State.CurrentFamilyId;
        pack = connection.Stickers;
        InitializeComponent();
        stickers = new StickerAnimator(DispatcherQueue);
        stickerThumbs = new StickerShelf<StickerPicture>(
            StickerAnimation.MaxHeldBytes, StickerAnimation.MaxKept,
            stickers.IsShowing, stickers.MakeStill, stickers.Release);
        var say = services.Say;

        StickersHeading.Text = say.Get("Family Stickers");
        AddStickerButton.Content = say.Get("Add a Sticker");
        StickersFootnote.Text = say.Get("Pictures everyone in the family can send as stickers in a chat.");
        AddStickerButton.Click += (_, _) => _ = AddStickersAsync();

        InstructionsHeading.Text = say.Get("Instructions for the assistant");
        InstructionsBox.PlaceholderText = say.Get("How the assistant should answer in this family");
        InstructionsSave.Content = say.Get("Save");
        InstructionsFootnote.Text = say.Get(
            "What the assistant should be in this family — its tone, what it is for, what it should not do. They go with every question asked in this family, and everyone in the family can read them.");
        InstructionsBox.TextChanged += (_, _) => InstructionsTyped();
        // Saved when the field is left, or with Save — whichever comes first; the other finds nothing left to send.
        InstructionsBox.LostFocus += (_, _) => _ = SaveInstructionsAsync();
        InstructionsSave.Click += (_, _) => _ = SaveInstructionsAsync();
        FactsSettingsHeading.Text = say.Get("Facts for the assistant");
        FactsTitle.Text = say.Get("Use the family's facts");
        FactsFootnote.Text = say.Get(
            "With this on, each fact is sent, when it is saved, to the service your server uses to find the facts that match a question, and the few facts closest to each question then go to the assistant with it. With it off, the facts are kept and none of them is sent. It is off unless you turn it on. Whoever added a fact can always remove it, and you can remove any.");
        FactsEditorsChoice.Header = say.Get("Who can add facts");
        FactsEditorsChoice.Items.Add(say.Get("Only me"));
        FactsEditorsChoice.Items.Add(say.Get("Every member"));
        MemberInstructionsHeading.Text = say.Get("Instructions for the assistant");
        MemberInstructionsFootnote.Text = say.Get("Written by the family owner. They go with every question asked in this family.");
        FactsHeading.Text = say.Get("Family Facts");
        FactsLead.Text = say.Get("Things the family saved for the assistant to know.");
        AddFactButton.Content = say.Get("Add a Fact");
        FactsEmptyTitle.Text = say.Get("No facts yet");
        FactsExplanation.Text = say.Get(
            "With each question, the assistant is sent the few facts closest to it. Everyone in the family can read these facts, and the assistant may repeat any of them to anyone in the family.");
        RemoveAllFactsButton.Content = say.Get("Remove All Facts…");
        AddFactButton.Click += (_, _) => _ = AddFactAsync();
        RemoveAllFactsButton.Click += (_, _) => _ = RemoveAllFactsAsync();

        Heading.Text = say.Get("Family");
        DoneButton.Content = say.Get("Done");
        InviteHeading.Text = say.Get("Invite code");
        CopyButton.Content = say.Get("Copy");
        RotateButton.Content = say.Get("Rotate");
        InviteFootnote.Text = say.Get("Rotating invalidates the current code immediately.");
        RequestsHeading.Text = say.Get("Join requests");
        InvitationsHeading.Text = say.Get("Pending Invitations");
        InviteButton.Content = say.Get("Invite…");
        InviteButton.Click += (_, _) => _ = InviteAsync();
        ReportsHeading.Text = say.Get("Reports");
        ReportsEmpty.Text = say.Get("Members can report a message or a person to you.");
        MembersHeading.Text = say.Get("Members");
        PolicyHeading.Text = say.Get("Join policy");
        AutomationProperties.SetName(PolicyChoice, say.Get("New members"));
        foreach (var (_, key) in HouseRules.Policies)
        {
            PolicyChoice.Items.Add(say.Get(key));
        }
        LimitHeading.Text = say.Get("Member limit");
        LimitTitle.Text = say.Get("Limit members");
        LimitBox.Header = say.Get("Most members");
        LanguageHeading.Text = say.Get("Assistant language");
        LanguageChoice.Header = say.Get("Answers in");
        LanguageChoice.Items.Add(say.Get("Not set"));
        foreach (var (_, name) in HouseRules.FamilyLanguages)
        {
            LanguageChoice.Items.Add(name);
        }
        HistoryTitle.Text = say.Get("Sees recent history");
        PicturesHeading.Text = say.Get("Pictures");
        VisionTitle.Text = say.Get("Can be shown photos");
        RecentPhotosTitle.Text = say.Get("Recent photos");
        FacesTitle.Text = say.Get("Member faces");
        GreetingHeading.Text = say.Get("Daily greeting");
        GreetingTitle.Text = say.Get("Good morning message");
        TranscriptsTitle.Text = say.Get("Voice and video as text");
        LookupsHeading.Text = say.Get("Looking things up");
        LookupsTitle.Text = say.Get("Can look things up");
        PlacesHeading.Text = say.Get("Weather in the greeting");
        AddPlaceButton.Content = say.Get("Add place");
        PlacesFull.Text = say.Get("Up to 3 places.");
        PlacesFootnote.Text = say.Get(
            "The daily greeting will also mention today's weather in these places. Only the place names are sent to Open-Meteo to fetch the forecast. Nothing else is sent.");
        placeRows = [PlaceRow0, PlaceRow1, PlaceRow2];
        placeBoxes = [PlaceBox0, PlaceBox1, PlaceBox2];
        placeRemovers = [RemovePlace0, RemovePlace1, RemovePlace2];
        for (var index = 0; index < placeBoxes.Length; index++)
        {
            var at = index;
            var box = placeBoxes[at];
            box.PlaceholderText = say.Get("City or town");
            AutomationProperties.SetName(box, say.Get("City or town"));
            // What may be typed is what the server keeps: no control characters, at most 80 characters — counted as the
            // server counts them, which a TextBox's MaxLength (UTF-16 units) does not.
            box.TextChanging += (sender, _) =>
            {
                if (drawing)
                {
                    return;
                }
                var typed = places.Set(at, sender.Text);
                if (!string.Equals(typed, sender.Text, StringComparison.Ordinal))
                {
                    var caret = sender.SelectionStart;
                    sender.Text = typed;
                    sender.SelectionStart = Math.Min(caret, typed.Length);
                }
            };
            box.LostFocus += (_, _) => _ = SavePlacesAsync();
            box.KeyDown += (_, e) =>
            {
                if (e.Key == Windows.System.VirtualKey.Enter)
                {
                    e.Handled = true;
                    _ = SavePlacesAsync();
                }
            };
            var remove = placeRemovers[at];
            AutomationProperties.SetName(remove, say.Get("Remove place"));
            ToolTipService.SetToolTip(remove, say.Get("Remove place"));
            remove.Click += (_, _) =>
            {
                if (places.Remove(at))
                {
                    _ = SavePlacesAsync();
                }
            };
        }
        AddPlaceButton.Click += (_, _) =>
        {
            if (!places.Add())
            {
                return;
            }
            Draw();
            placeBoxes[places.Fields.Count - 1].Focus(FocusState.Programmatic);
        };
        // A switch drawn beside its words rather than under a header: the words are still its name to a screen reader.
        foreach (var (toggle, title) in new (ToggleSwitch, TextBlock)[]
        {
            (LimitSwitch, LimitTitle), (HistorySwitch, HistoryTitle), (VisionSwitch, VisionTitle),
            (RecentPhotosSwitch, RecentPhotosTitle), (FacesSwitch, FacesTitle), (GreetingSwitch, GreetingTitle),
            (TranscriptsSwitch, TranscriptsTitle), (LookupsSwitch, LookupsTitle),
        })
        {
            AutomationProperties.SetName(toggle, title.Text);
        }

        DoneButton.Click += (_, _) => close();
        CopyButton.Click += (_, _) =>
        {
            if (connection.Session.State.Family?.InviteCode is { } code)
            {
                var package = new DataPackage();
                package.SetText(code);
                Clipboard.SetContent(package);
            }
        };
        RotateButton.Click += (_, _) => _ = RotateAsync();

        limit = new CapDraft(
            to => SendFamilyAsync(to is { } cap ? new FamilyPatch { MaxMembers = cap } : new FamilyPatch { ClearsCap = true }),
            Task.Delay);
        limit.Changed += () => DispatcherQueue.TryEnqueue(Draw);
        PolicyChoice.SelectionChanged += (_, _) =>
        {
            if (!drawing && PolicyChoice.SelectedIndex >= 0)
            {
                _ = ChangePolicyAsync(HouseRules.Policies[PolicyChoice.SelectedIndex].Code);
            }
        };
        LimitSwitch.Toggled += (_, _) =>
        {
            if (!drawing)
            {
                limit.Toggle(LimitSwitch.IsOn, FamilyText.Roster(family.Present()).Count, PaidFamilies.MemberCeiling(connection.Session.State));
            }
        };
        LimitBox.ValueChanged += (_, args) =>
        {
            var held = connection.Session.State.Family?.MaxMembers;
            if (drawing || double.IsNaN(args.NewValue) || (int)Math.Round(args.NewValue) == limit.Drawn(held))
            {
                return;
            }
            limit.Typed((int)Math.Round(args.NewValue), PaidFamilies.MemberCeiling(connection.Session.State));
        };
        LanguageChoice.SelectionChanged += (_, _) =>
        {
            if (!drawing && LanguageChoice.SelectedIndex >= 0)
            {
                _ = ChangeAssistantAsync(LanguageChoice.SelectedIndex == 0
                    ? new FamilyPatch { ClearsLanguage = true }
                    : new FamilyPatch { Language = HouseRules.FamilyLanguages[LanguageChoice.SelectedIndex - 1].Tag });
            }
        };
        HistorySwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiHistory = HistorySwitch.IsOn });
        VisionSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiVision = VisionSwitch.IsOn });
        RecentPhotosSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiHistoryPhotos = RecentPhotosSwitch.IsOn });
        FacesSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiFaces = FacesSwitch.IsOn });
        GreetingSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiGreeting = GreetingSwitch.IsOn });
        TranscriptsSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiTranscripts = TranscriptsSwitch.IsOn });
        LookupsSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiLookups = LookupsSwitch.IsOn });
        FactsSwitch.Toggled += (_, _) => Switched(() => new FamilyPatch { AiFacts = FactsSwitch.IsOn });
        FactsEditorsChoice.SelectionChanged += (_, _) =>
        {
            if (!drawing && FactsEditorsChoice.SelectedIndex >= 0)
            {
                var editors = FactsEditorsChoice.SelectedIndex == 1 ? FamilyFacts.EveryMember : FamilyFacts.OwnerOnly;
                if (editors != FamilyFacts.Editors(connection.Session.State.Family))
                {
                    _ = ChangeAssistantAsync(new FamilyPatch { AiFactsEditors = editors });
                }
            }
        };

        onRoster = QueueRedraw;
        onBlock = (_, _) => QueueRedraw();
        // Another family shown: the owner's lists were the last family's, and are read again for this one.
        onSession = moved => DispatcherQueue.TryEnqueue(() =>
        {
            if (listsFamily != connection.Session.State.CurrentFamilyId)
            {
                listsFamily = connection.Session.State.CurrentFamilyId;
                requests = [];
                reports = [];
                invitations = [];
                _ = LoadOwnerListsAsync();
                // The facts and the owner's draft were the last family's: read again (Draw asks), written afresh.
                facts = [];
                factsAsked = false;
                factsLoaded = false;
                instructionsDraft = null;
                instructionsRefusal = null;
            }
            Draw();
        });
        // The owner's own connections hear their family's invitations come and go.
        onInvitation = invitation => DispatcherQueue.TryEnqueue(() =>
        {
            if (invitation.FamilyId == connection.Session.State.CurrentFamilyId && invitation.User.Id != connection.Session.State.Me?.Id)
            {
                invitations = (InvitationDto[])[.. invitations.Where(held => held.Id != invitation.Id), invitation];
                Draw();
            }
        });
        onInvitationGone = invitationId => DispatcherQueue.TryEnqueue(() =>
        {
            if (invitations.Any(held => held.Id == invitationId))
            {
                invitations = (InvitationDto[])[.. invitations.Where(held => held.Id != invitationId)];
                Draw();
            }
        });
        onResync = report => DispatcherQueue.TryEnqueue(() =>
        {
            _ = LoadOwnerListsAsync();
            // Facts take no frame: whatever changed while the socket was down is read now.
            if (factsAsked)
            {
                _ = LoadFactsAsync();
            }
            // The pass is what reads the pack and its ceilings, and a member's screen has no owner lists to redraw it.
            if (!connection.Session.State.IsOwner)
            {
                Draw();
            }
        });
        // A pack frame reaches everybody in the family, the one who caused it included — and it is never filtered by a
        // block: an item is a picture the family keeps, not something a person said.
        onPack = item =>
        {
            if (item.Deleted)
            {
                DispatcherQueue.TryEnqueue(() => stickerThumbs.Remove(item.Id));
            }
            QueueRedraw();
        };
        connection.Router.PackChanged += onPack;
        connection.Router.RosterChanged += onRoster;
        connection.Router.BlockChanged += onBlock;
        connection.Session.Changed += onSession;
        connection.Live.Resynced += onResync;
        connection.Router.InvitationChanged += onInvitation;
        connection.Router.InvitationRemoved += onInvitationGone;
        Unloaded += (_, _) =>
        {
            // Nothing moves on a screen that has gone, and every frame is given back rather than left to a finalizer.
            stickers.Stop();
            stickerThumbs.Clear();
            connection.Router.PackChanged -= onPack;
            connection.Router.RosterChanged -= onRoster;
            connection.Router.BlockChanged -= onBlock;
            connection.Session.Changed -= onSession;
            connection.Live.Resynced -= onResync;
            connection.Router.InvitationChanged -= onInvitation;
            connection.Router.InvitationRemoved -= onInvitationGone;
        };
        SizeChanged += (_, e) => Arrange(e.NewSize.Width);
        Draw();
        _ = LoadOwnerListsAsync();
    }

    /// <summary>A frame lands on the socket's thread: one redraw, on this one, however many arrive.</summary>
    private void QueueRedraw()
    {
        if (Interlocked.Exchange(ref redrawQueued, 1) == 1)
        {
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            Interlocked.Exchange(ref redrawQueued, 0);
            Draw();
        });
    }

    private void Draw()
    {
        var say = services.Say;
        var state = connection.Session.State;
        if (state.Family is not { } house || state.Me is not { } me)
        {
            return;
        }
        FamilyNameText.Text = house.Name;
        FamilyPicture.DisplayName = house.Name;
        var roster = FamilyText.Roster(family.Present());
        MembersText.Text = FamilyText.MembersLine(roster.Count, say);

        var owner = state.IsOwner;
        OwnerSections.Visibility = owner ? Visibility.Visible : Visibility.Collapsed;
        if (owner)
        {
            InviteCodeText.Text = house.InviteCode ?? "…";
            CopyButton.IsEnabled = house.InviteCode is not null;
            RotateButton.IsEnabled = !busy;
            DrawRequests();
            DrawInvitations(state);
            DrawReports();
            DrawHouseRules(state, house);
        }

        MembersList.Children.Clear();
        foreach (var member in roster)
        {
            if (MembersList.Children.Count > 0)
            {
                MembersList.Children.Add(Hairline());
            }
            MembersList.Children.Add(MemberRow(member, me.Id, owner));
        }
        DrawStickers(owner);
        DrawMemberInstructions(state, owner);
        DrawFacts(state, me.Id, owner);
        Arrange(ActualWidth);
    }

    /// <summary>Whether the members stand beside the family's rules; null until first arranged.</summary>
    private bool? sideBySide;

    /// <summary>
    /// Wide enough, an owner's window is two columns — the rules, and the people beside them — rather than one long column
    /// with the window's width left empty. Narrow, or for a member with no rules to show, it is one. Only a change of
    /// answer moves anything.
    /// </summary>
    private void Arrange(double width)
    {
        // 520 is what a member's row needs for a name, a username and its three controls without folding the username in two.
        var side = connection.Session.State.IsOwner && width >= 1280;
        // How many stickers fit across their card. Set and never rebuilt: nothing is redrawn inside a size change.
        var across = width >= 760 ? 6 : 4;
        if (StickersGrid.MaximumRowsOrColumns != across)
        {
            StickersGrid.MaximumRowsOrColumns = across;
        }
        if (sideBySide == side)
        {
            return;
        }
        sideBySide = side;
        Body.ColumnDefinitions[1].Width = side ? new GridLength(520) : new GridLength(0);
        Body.ColumnSpacing = side ? 24 : 0;
        Grid.SetColumn(SideColumn, side ? 1 : 0);
        Grid.SetRow(SideColumn, side ? 2 : 3);
    }

    /// <summary>The line between two rows of one card.</summary>
    private static Border Hairline() => new()
    {
        Height = 1,
        Margin = new Thickness(20, 0, 20, 0),
        Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"],
    };

    // ---- the family's stickers -----------------------------------------------------------------
    //
    // The CHAT sticker's pack (docs/protocol.md, "Sticker pack"). Pack management lives here, on the family's screen,
    // because the pack is the family's — like the board, and unlike a message.

    /// <summary>
    /// The pack as a grid, in the order it was added: how full it is, a way to add, and on each item this reader may
    /// remove, a way to remove it. On a server that predates packs the card is not drawn at all.
    /// </summary>
    private void DrawStickers(bool owner)
    {
        var say = services.Say;
        if (pack.Limits is not { } limits)
        {
            StickersSection.Visibility = Visibility.Collapsed;
            return;
        }
        StickersSection.Visibility = Visibility.Visible;
        var items = pack.Items();
        StickersCount.Text = PackText.Fullness(items.Count, limits, say);
        AddStickerButton.IsEnabled = !changingPack;
        StickersGrid.Children.Clear();
        StickersGrid.ItemWidth = StickerLook.ManageCell;
        StickersGrid.ItemHeight = StickerLook.ManageCell;
        StickersGrid.Visibility = items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        foreach (var item in items)
        {
            // A blocked member's items are drawn like anybody's: a block hides what a person SAID, and a pack item is
            // a picture the family keeps.
            StickersGrid.Children.Add(StickerCell(item, pack.MayRemove(item, owner)));
        }
    }

    private Grid StickerCell(PackItemDto item, bool mayRemove)
    {
        var say = services.Say;
        var cell = new Grid { Width = StickerLook.ManageCell, Height = StickerLook.ManageCell };
        var image = new Image { Stretch = Stretch.Uniform, Margin = new Thickness(8) };
        // The few words whoever added it gave, for a screen reader — never drawn over the picture.
        AutomationProperties.SetName(image, PackText.Name(item, say));
        if (item.Label is { Length: > 0 } label)
        {
            ToolTipService.SetToolTip(image, label);
        }
        // Until the picture lands — and for good where nothing on this machine decodes it (WebP without its extension)
        // — the cell says what it holds, as a sticker in a conversation does: a square with nothing in it but a remove
        // button is a thing nobody can decide about.
        var word = new TextBlock
        {
            Text = item.Label is { Length: > 0 } given ? given : say.Get("Sticker"),
            FontSize = 11,
            Opacity = 0.6,
            Margin = new Thickness(8),
            TextAlignment = TextAlignment.Center,
            TextWrapping = TextWrapping.Wrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxLines = 3,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        cell.Children.Add(word);
        cell.Children.Add(image);
        _ = ShowStickerAsync(image, word, item);
        if (mayRemove)
        {
            // Whoever added it, or the family's owner. Anybody else is not shown a control the server would refuse.
            var remove = new Button
            {
                Content = "✕",
                FontSize = 10,
                Padding = new Thickness(5, 1, 5, 2),
                MinWidth = 0,
                MinHeight = 0,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                IsEnabled = !changingPack,
            };
            ToolTipService.SetToolTip(remove, say.Get("Remove sticker"));
            AutomationProperties.SetName(remove, say.Get("Remove sticker"));
            var id = item.Id;
            remove.Click += (_, _) => _ = RemoveStickerAsync(id);
            cell.Children.Add(remove);
        }
        return cell;
    }

    /// <summary>
    /// A pack item's picture: its ORIGINAL bytes, whatever <c>has_preview</c> says — animated where this machine can, still
    /// when Windows' animation effects are off.
    /// </summary>
    private async Task ShowStickerAsync(Image image, TextBlock word, PackItemDto item)
    {
        try
        {
            if (!stickerThumbs.TryGet(item.Id, out var decoded))
            {
                var (bytes, error) = await pack.BytesAsync(item);
                if (bytes is null)
                {
                    if (error is not null)
                    {
                        Diagnostics.Write($"a pack item: {error.Code} {error.Status}");
                    }
                    return;
                }
                var scale = XamlRoot?.RasterizationScale ?? 1;
                // Asked again: the grid is redrawn on every frame about the family, and another cell of this item may have
                // decoded it while this one fetched.
                if (!stickerThumbs.TryGet(item.Id, out decoded))
                {
                    decoded = await StickerImaging.DecodeAsync(
                        bytes, StickerLook.ManageCell, scale, StickerImaging.AnimationsWanted());
                    // A null is kept: a codec that is not there is still not there.
                    stickerThumbs.Put(item.Id, decoded, decoded?.Bytes ?? 0);
                }
            }
            if (decoded is null)
            {
                // The word stays: it is what says a sticker is here.
                return;
            }
            // The item's clock carries on across a redraw.
            stickers.Show(image, decoded, stickerThumbs.Started(item.Id, stickers.Now));
            word.Visibility = Visibility.Collapsed;
        }
        catch (Exception e)
        {
            Diagnostics.Write($"drawing a pack item: {e.GetType().Name}");
        }
    }

    /// <summary>
    /// Add stickers: any still picture this machine decodes, chosen from disk. A WebP or PNG within the byte ceiling goes
    /// up AS IT IS; anything else is fitted whole into 512 × 512 and written as PNG, transparency kept — never through the
    /// photo path, which would redraw it on white as JPEG. An animated picture that is not a WebP is refused in words,
    /// never flattened; and each one is offered a label before it goes (<see cref="PackPicking"/>).
    /// </summary>
    private async Task AddStickersAsync()
    {
        if (changingPack || pack.Limits is not { } limits)
        {
            return;
        }
        var say = services.Say;
        StickersError.Visibility = Visibility.Collapsed;
        StickersNotice.Visibility = Visibility.Collapsed;
        if (pack.IsFull)
        {
            // Said before a picture is even chosen: the ceiling is the family's.
            ShowProblem(StickersError, PackText.Sentence(new ApiError(ErrorCodes.PackFull, "the pack is at its ceiling"), say));
            return;
        }
        IReadOnlyList<StorageFile> files;
        try
        {
            var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary, ViewMode = PickerViewMode.Thumbnail };
            // What Windows Imaging reads. Whether it reads THIS file is the decoder's to say (HEIC and WebP are Store
            // extensions): one it cannot is answered "Couldn't read that file.", not left out of the picker.
            foreach (var extension in StickerFileTypes)
            {
                picker.FileTypeFilter.Add(extension);
            }
            // A desktop app must name the window that owns the picker, or it throws.
            WinRT.Interop.InitializeWithWindow.Initialize(picker, services.WindowHandle);
            files = await picker.PickMultipleFilesAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"picking stickers: {e.GetType().Name}");
            ShowProblem(StickersError, say.Get("Something went wrong. Try again."));
            return;
        }
        if (files.Count == 0)
        {
            return;
        }
        changingPack = true;
        Draw();
        string? problem = null;
        PackAdded? last = null;
        try
        {
            foreach (var file in files)
            {
                var (added, error) = await AddStickerAsync(file, limits);
                if (error is not null)
                {
                    problem = error;
                    // A full pack refuses every one after it too.
                    if (pack.IsFull)
                    {
                        break;
                    }
                    continue;
                }
                last = added ?? last;
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"adding stickers: {e.GetType().Name}");
            problem = say.Get("Something went wrong. Try again.");
        }
        finally
        {
            changingPack = false;
        }
        Draw();
        if (problem is not null)
        {
            ShowProblem(StickersError, problem);
        }
        else if (last is { } outcome)
        {
            StickersNotice.Text = PackText.Sentence(outcome, say);
            StickersNotice.Visibility = Visibility.Visible;
        }
    }

    /// <summary>The still pictures somebody may make a sticker of: the two a sticker IS, and what Windows Imaging decodes besides.</summary>
    private static readonly string[] StickerFileTypes =
        [".webp", ".png", ".jpg", ".jpeg", ".heic", ".heif", ".gif", ".bmp", ".tif", ".tiff"];

    /// <summary>One chosen file: what it came to, or the sentence that says why not. Null for both when its label was cancelled.</summary>
    private async Task<(PackAdded? Added, string? Problem)> AddStickerAsync(StorageFile file, PackLimits limits)
    {
        var say = services.Say;
        byte[] bytes;
        try
        {
            var properties = await file.GetBasicPropertiesAsync();
            // Nothing this large is a sticker, shrunk or not: refused before it is read into memory.
            if (properties.Size > (ulong)MediaPrep.SizeLimit)
            {
                return (null, PackText.Sentence(new ApiError(ErrorCodes.PackItemTooLarge, "far over the ceiling"), say));
            }
            var buffer = await FileIO.ReadBufferAsync(file);
            bytes = new byte[buffer.Length];
            using var reader = DataReader.FromBuffer(buffer);
            reader.ReadBytes(bytes);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"reading a sticker file: {e.GetType().Name}");
            return (null, say.Get("Couldn't read that file."));
        }
        var plan = PackPicking.For(bytes, limits, pack.Items().Count);
        if (plan.What == PackPicking.Step.Refuse)
        {
            return (null, PackText.Sentence(plan.Refused ?? ApiError.Transport("refused"), say));
        }
        if (plan.What == PackPicking.Step.Make)
        {
            // THIS client's 512 × 512 rule, for a picture it is MAKING a sticker of. A finished sticker within the
            // ceiling never comes here, and an animated one never can.
            var made = await StickerImaging.MakeAsync(bytes);
            if (made.Animated)
            {
                return (null, PackText.Sentence(PackPicking.Animated, say));
            }
            if (made.Bytes is not { } fitted)
            {
                return (null, say.Get("Couldn't read that file."));
            }
            bytes = fitted;
            // Asked again, as the bytes it now is: a picture can come out of the box still over the ceiling.
            if (PackPicking.Refusal(bytes, limits, pack.Items().Count) is { } refused)
            {
                return (null, PackText.Sentence(refused, say));
            }
        }
        // The few words it may be given — asked once the picture is known to be one the pack will take, and before
        // anything is uploaded. Cancel leaves this picture out and goes on to the next.
        var (add, label) = await StickerLabelAsync(XamlRoot, say, file.Name);
        if (!add)
        {
            return (null, null);
        }
        var (added, error) = await pack.AddAsync(bytes, label);
        return error is null ? (added, null) : (null, PackText.Sentence(error, say));
    }

    /// <summary>Take one out — asked about first, because its picture goes with it and cannot be brought back from here.</summary>
    private async Task RemoveStickerAsync(long itemId)
    {
        if (changingPack)
        {
            return;
        }
        var say = services.Say;
        StickersError.Visibility = Visibility.Collapsed;
        StickersNotice.Visibility = Visibility.Collapsed;
        ApiError? error = null;
        try
        {
            if (!await ConfirmAsync(
                    XamlRoot, say, say.Get("Remove this sticker?"),
                    say.Get("It leaves everyone's sticker panel. Stickers already sent stay in the chat."), say.Get("Remove")))
            {
                return;
            }
            changingPack = true;
            error = await pack.RemoveAsync(itemId);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"removing a sticker: {e.GetType().Name}");
            error = ApiError.Transport(e.GetType().Name);
        }
        finally
        {
            changingPack = false;
        }
        stickerThumbs.Remove(itemId);
        Draw();
        if (error is not null)
        {
            ShowProblem(StickersError, PackText.Sentence(error, say));
        }
    }

    // ---- members -------------------------------------------------------------------------------

    private Grid MemberRow(MemberDto member, long me, bool owner)
    {
        var say = services.Say;
        var blocked = connection.Chats.IsBlocked(member.Id);
        var tools = FamilyText.ToolsFor(member, me, owner, blocked);

        var row = new Grid { ColumnSpacing = 14, Padding = new Thickness(20, 10, 16, 10) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var face = new PersonPicture { Width = 40, Height = 40, DisplayName = member.DisplayName, VerticalAlignment = VerticalAlignment.Center };
        _ = ShowFaceAsync(face, member.Id, member.AvatarVersion);
        row.Children.Add(face);

        var words = new StackPanel();
        // The badge stays beside a long name, which is trimmed to make room for it (#234).
        var name = new NameAndBadge();
        name.Children.Add(new TextBlock { Text = member.DisplayName, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
        if (member.Owner)
        {
            name.Children.Add(Capsule(say.Get("Owner")));
        }
        words.Children.Add(name);
        // One line each, cut short rather than folded: "@dashafl" over "eur" reads as two things.
        var username = Secondary($"@{member.Username}");
        username.TextWrapping = TextWrapping.NoWrap;
        username.TextTrimming = TextTrimming.CharacterEllipsis;
        words.Children.Add(username);
        if (member.Birthday is { } birthday)
        {
            var born = Secondary($"🎂 {BirthdayRules.Text(birthday, say, services.Culture)}");
            born.TextWrapping = TextWrapping.NoWrap;
            born.TextTrimming = TextTrimming.CharacterEllipsis;
            words.Children.Add(born);
        }
        Grid.SetColumn(words, 1);
        row.Children.Add(words);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        if (tools.Message)
        {
            // A verb: "Message" alone translates as the noun (#221).
            var message = new HyperlinkButton { Content = say.Get("Send Message") };
            AutomationProperties.SetName(message, say.Format("Message %@", member.DisplayName));
            message.Click += (_, _) => _ = MessageAsync(member.Id);
            actions.Children.Add(message);
        }
        if (tools.Safety)
        {
            var menu = new MenuFlyout();
            var report = new MenuFlyoutItem { Text = say.Get("Report…") };
            report.Click += (_, _) => _ = ReportAsync(member);
            menu.Items.Add(report);
            var block = new MenuFlyoutItem { Text = blocked ? say.Get("Unblock") : say.Get("Block") };
            block.Click += (_, _) => _ = BlockAsync(member.Id, !blocked);
            menu.Items.Add(block);
            var safety = new DropDownButton { Content = say.Get("Safety"), Flyout = menu };
            AutomationProperties.SetName(safety, say.Format("Safety for %@", member.DisplayName));
            actions.Children.Add(safety);
        }
        if (tools.OwnerMenu)
        {
            var menu = new MenuFlyout();
            var birthdayItem = new MenuFlyoutItem { Text = say.Get("Birthday…") };
            birthdayItem.Click += (_, _) => _ = MemberBirthdayAsync(member, me);
            menu.Items.Add(birthdayItem);
            if (tools.ResetPassword)
            {
                // Only where this owner owns every family the member is in (docs/protocol.md, "Several families", D7).
                var reset = new MenuFlyoutItem { Text = say.Get("Reset Password…") };
                reset.Click += (_, _) => _ = ResetPasswordAsync(
                    XamlRoot, say, member.DisplayName,
                    async password => (await connection.Api.ResetMemberPassword(member.Id, password)).Error,
                    connection.Session.State.MaxFamiliesPerAccount);
                menu.Items.Add(reset);
            }
            if (tools.Removable)
            {
                var remove = new MenuFlyoutItem { Text = say.Get("Remove from Family") };
                remove.Click += (_, _) => _ = RemoveAsync(member);
                menu.Items.Add(remove);
            }
            var more = new DropDownButton { Content = new SymbolIcon(Symbol.More), Flyout = menu };
            AutomationProperties.SetName(more, say.Format("More for %@", member.DisplayName));
            actions.Children.Add(more);
        }
        Grid.SetColumn(actions, 2);
        row.Children.Add(actions);
        return row;
    }

    private async Task ShowFaceAsync(PersonPicture face, long userId, int version)
    {
        if (version <= 0)
        {
            return;
        }
        var key = string.Create(CultureInfo.InvariantCulture, $"{userId}-{version}");
        try
        {
            if (!faces.TryGetValue(key, out var bitmap))
            {
                var (bytes, _) = await connection.Avatars.BytesAsync(userId, version);
                if (bytes is null)
                {
                    return;
                }
                bitmap = await BitmapAsync(bytes);
                faces[key] = bitmap;
            }
            face.ProfilePicture = bitmap;
        }
        catch (Exception e)
        {
            Diagnostics.Write($"drawing a member's picture: {e.GetType().Name}");
        }
    }

    /// <summary>Get-or-create the direct chat, put it in the list, and open it behind this screen.</summary>
    private async Task MessageAsync(long userId)
    {
        if (busy)
        {
            return;
        }
        busy = true;
        Quiet();
        try
        {
            var answer = await connection.Api.DirectChat(userId);
            if (answer is not { Ok: true, Value: { } opened })
            {
                ShowProblem(ProblemText, FamilyText.GenericFailure(answer.Error ?? ApiError.Transport("no answer"), services.Say));
                return;
            }
            // Into the list first, so the conversation opens with its title: a chat made just now is in no list yet.
            // Taken before the request, so its answer cannot undo a group changed meanwhile (ChatStore.Replace).
            var mark = connection.Chats.ListMark;
            var list = await connection.Api.Chats();
            if (list is { Ok: true, Value.Chats: { } rows })
            {
                connection.Chats.Replace(rows, mark);
            }
            openChat(opened.Chat.Id);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"opening a direct chat: {e.GetType().Name}");
            ShowProblem(ProblemText, FamilyText.GenericFailure(ApiError.Transport(e.GetType().Name), services.Say));
        }
        finally
        {
            busy = false;
        }
    }

    private async Task ReportAsync(MemberDto member)
    {
        var say = services.Say;
        Quiet();
        var reason = await Dialogs.ReportAsync(
            XamlRoot, say, member.DisplayName, aboutMessage: false, connection.Session.State.SupportContact);
        if (reason is null)
        {
            return;
        }
        try
        {
            var answer = await connection.Api.Report(member.Id, reason);
            if (answer.Ok)
            {
                NoticeText.Text = say.Get("Report sent.");
                NoticeText.Visibility = Visibility.Visible;
                return;
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"reporting a member: {e.GetType().Name}");
        }
        ShowProblem(ProblemText, say.Get("Couldn't send the report. Try again."));
    }

    private async Task BlockAsync(long userId, bool blocked)
    {
        Quiet();
        ApiError? error;
        try
        {
            error = await family.BlockAsync(userId, blocked);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"blocking a member: {e.GetType().Name}");
            error = ApiError.Transport(e.GetType().Name);
        }
        if (error is not null)
        {
            ShowProblem(ProblemText, services.Say.Get("Couldn't change that right now. Try again."));
            return;
        }
        // A blocked member's direct chat leaves the list: a pass brings the list as the server now has it.
        connection.Live.Refresh();
        Draw();
    }

    private async Task MemberBirthdayAsync(MemberDto member, long me)
    {
        var changed = await Dialogs.BirthdayAsync(
            XamlRoot, services, member.Birthday, member.DisplayName,
            async (month, day) => (await connection.Api.SetMemberBirthday(member.Id, month, day)).Error,
            async () => (await connection.Api.ClearMemberBirthday(member.Id)).Error);
        if (!changed)
        {
            return;
        }
        await family.ReadAsync();
        if (member.Id == me)
        {
            await connection.Session.RefreshAsync();
        }
        Draw();
    }

    private async Task RemoveAsync(MemberDto member)
    {
        var say = services.Say;
        Quiet();
        if (!await ConfirmAsync(XamlRoot, say, say.Format("Remove %@ from the family?", member.DisplayName), null, say.Get("Remove")))
        {
            return;
        }
        await OwnerActionAsync(async () => (await connection.Api.RemoveMember(member.Id)).Error);
    }

    private async Task RotateAsync()
    {
        var say = services.Say;
        Quiet();
        if (!await ConfirmAsync(
                XamlRoot, say, say.Get("Rotate the invite code?"),
                say.Get("Rotating invalidates the current code immediately."), say.Get("Rotate Code")))
        {
            return;
        }
        await OwnerActionAsync(async () => (await connection.Api.RotateInviteCode()).Error);
    }

    /// <summary>
    /// One change to the family at a time, said on the screen's one line when it fails — and the
    /// family read again when it lands, so what is drawn is what the server now holds.
    /// </summary>
    private async Task OwnerActionAsync(Func<Task<ApiError?>> act)
    {
        if (busy)
        {
            return;
        }
        busy = true;
        RotateButton.IsEnabled = false;
        try
        {
            if (await act() is { } error)
            {
                ShowProblem(ProblemText, FamilyText.GenericFailure(error, services.Say));
                return;
            }
            await family.ReadAsync();
            await connection.Session.RefreshFamilyAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"an owner's change: {e.GetType().Name}");
            ShowProblem(ProblemText, FamilyText.GenericFailure(ApiError.Transport(e.GetType().Name), services.Say));
        }
        finally
        {
            busy = false;
            Draw();
        }
    }

    private void Quiet()
    {
        ProblemText.Visibility = Visibility.Collapsed;
        NoticeText.Visibility = Visibility.Collapsed;
    }

    // ---- the house rules -----------------------------------------------------------------------

    /// <summary>
    /// The owner's rules, drawn into controls that STAY — rebuilding a number box on every frame would
    /// take it from under somebody typing in it — with each set only when it differs, and every event a
    /// set raises ignored while <see cref="drawing"/>.
    /// </summary>
    private void DrawHouseRules(SessionState state, FamilyDto held)
    {
        var say = services.Say;
        drawing = true;
        try
        {
            // What was chosen is drawn while its save is out: the family holds the old one until the answer.
            var policy = policyAsked ?? held.JoinPolicy ?? "open";
            var chosen = HouseRules.Policies.Select(known => known.Code).ToList().IndexOf(policy);
            if (PolicyChoice.SelectedIndex != chosen)
            {
                PolicyChoice.SelectedIndex = chosen;
            }
            PolicyChoice.IsEnabled = policyAsked is null;
            PolicyCaption.Text = HouseRules.PolicyCaption(policy, say);

            // The family's own ceiling — a paid family's is lower — or the operator's on a server that predates it.
            var ceiling = PaidFamilies.MemberCeiling(state);
            LimitSection.Visibility = ceiling > 0 ? Visibility.Visible : Visibility.Collapsed;
            if (ceiling > 0)
            {
                var drawn = limit.Drawn(held.MaxMembers);
                LimitSwitch.IsOn = drawn is not null;
                LimitBox.Visibility = drawn is null ? Visibility.Collapsed : Visibility.Visible;
                LimitBox.Maximum = Math.Max(1, ceiling);
                if (drawn is { } value && (int)Math.Round(LimitBox.Value) != value)
                {
                    LimitBox.Value = value;
                }
                LimitFooter.Text = HouseRules.CapFooter(
                    HouseRules.Cap(drawn, FamilyText.Roster(family.Present()).Count, ceiling), say);
                if (limit.Failed)
                {
                    ShowProblem(LimitError, say.Get("Couldn't change the member limit. Try again."));
                }
                else
                {
                    LimitError.Visibility = Visibility.Collapsed;
                }
            }

            AssistantSection.Visibility = state.Assistant is null ? Visibility.Collapsed : Visibility.Visible;
            if (state.Assistant is { } assistant)
            {
                DrawAssistant(state, assistant, pending is null ? held : FamilyModel.AsApplied(held, pending));
            }
        }
        finally
        {
            drawing = false;
        }
    }

    private void DrawAssistant(SessionState state, AssistantDto assistant, FamilyDto shown)
    {
        var say = services.Say;
        var token = string.IsNullOrEmpty(assistant.Mention) ? "@ai" : assistant.Mention;
        var idle = pending is null;

        var language = shown.Language is { } tag
            ? 1 + HouseRules.FamilyLanguages.Select(known => known.Tag).ToList()
                .FindIndex(known => string.Equals(known, tag, StringComparison.OrdinalIgnoreCase))
            : 0;
        LanguageChoice.SelectedIndex = Math.Max(0, language);
        LanguageChoice.IsEnabled = idle;
        LanguageFootnote.Text = say.Format(
            "The language %@ answers in when it is asked in the family chat or a group. It is not this app's language — that follows the device. With none chosen, it answers in the language of whoever asked.",
            token);
        HistorySwitch.IsOn = shown.AiHistory;
        HistorySwitch.IsEnabled = idle;
        HistoryFootnote.Text = say.Format(
            "With this on, mentioning %@ in the family chat or a group sends the last month of that chat to the assistant, so it can answer questions about what was said earlier. With it off, only the message that mentions it is sent.",
            token);

        // Offered only where this server's assistant can look at pictures at all.
        VisionRow.Visibility = assistant.Vision ? Visibility.Visible : Visibility.Collapsed;
        VisionSwitch.IsOn = shown.AiVision;
        VisionSwitch.IsEnabled = idle;
        VisionFootnote.Text = say.Format(
            "With this on, a photo is sent to the model your server is set up to use when a member attaches it to a question in their own chat with the assistant, attaches it to an %@ message in the family chat or a group, or replies to a photo with %@ — never a photo the assistant was not pointed at, never from an earlier message unless Recent photos is on, and never a video, file or place. With it off, no photo is ever sent.",
            token, token);

        // The two that ride on vision: inert-but-explained until what they draw from is there.
        var picturesOn = assistant.Vision && shown.AiVision;
        RecentPhotosSwitch.IsOn = shown.AiHistoryPhotos;
        RecentPhotosSwitch.IsEnabled = idle && picturesOn;
        RecentPhotosFootnote.Text = WithNote(
            say.Format(
                "With this on, whenever anyone mentions %@ in the family chat or a group, the most recent photos in that chat — up to %lld, from anyone, that nobody pointed the assistant at — also go to the model your server is set up to use, after any photo on the message itself or on the one it replies to. Nearly every mention then sends pictures, which costs more. It is off unless you turn it on.",
                token, HouseRules.MaxPicturesPerQuestion),
            HouseRules.PicturesNote(assistant.Vision, shown,
                say.Get("While Sees recent history is off this does nothing: the chat's history isn't sent, so no photo from it is either."), say));
        FacesSwitch.IsOn = shown.AiFaces;
        FacesSwitch.IsEnabled = idle && picturesOn;
        FacesFootnote.Text = WithNote(
            say.Format(
                "With this on, whenever anyone mentions %@ in the family chat or a group, the profile pictures of the members named in that chat's recent history — up to %lld — also go to the model your server is set up to use, so it can tell who is who. They are the pictures members chose for themselves, not photos anyone attached; never a member who has left, and never anyone outside this family. Most mentions then send pictures, which costs more. It is off unless you turn it on; with it off, no face is ever sent.",
                token, HouseRules.MaxPicturesPerQuestion),
            HouseRules.PicturesNote(assistant.Vision, shown,
                say.Get("While Sees recent history is off this does nothing: no names are sent, so no faces are either."), say));

        GreetingSwitch.IsOn = shown.AiGreeting;
        GreetingSwitch.IsEnabled = idle && state.GreetingsEnabled;
        GreetingFootnote.Text = WithNote(
            say.Get("With this on, the assistant posts one short good-morning message into the family chat each day, mentioning the star signs of the birthdays your family has set. It never sends anyone's name or birth date, only the signs; it makes no claims about the date; and it never sounds a notification — it is simply there when you next open the chat."),
            state.GreetingsEnabled ? null : say.Get("Not available here: this server doesn't post daily greetings."));

        // Other members' recordings as text: the owner's own switch, tied to no other. It names who receives the sound,
        // so it is drawn only where the server names a processor — a server that names none offers no assistant at all.
        TranscriptsCard.Visibility = AssistantConsent.IsAvailable(assistant.Processor) ? Visibility.Visible : Visibility.Collapsed;
        TranscriptsSwitch.IsOn = shown.AiTranscripts;
        TranscriptsSwitch.IsEnabled = idle && assistant.Transcribe;
        TranscriptsFootnote.Text = WithNote(
            say.Format(
                "With this on, members can ask for the text of other members' voice notes, audio and videos in the family chat, and that recording's sound is then sent to %@. It is sent only when someone asks, and only if the member who sent it has agreed to the assistant. Everyone can get the text of their own recordings without this. It is off unless you turn it on.",
                assistant.Processor ?? string.Empty),
            assistant.Transcribe ? null : say.Get("Not available here: this server can't turn recordings into text."));

        // Looking things up: offered only where the server names its providers — the array is absent on a server with no
        // source and on one that predates it — and the footnote names who would receive a query (docs/protocol.md,
        // "Looking things up").
        var lookups = Lookups.Offered(assistant) ? Lookups.Providers(assistant) : null;
        LookupsCard.Visibility = lookups is null ? Visibility.Collapsed : Visibility.Visible;
        LookupsSwitch.IsOn = shown.AiLookups;
        LookupsSwitch.IsEnabled = idle && lookups is not null;
        LookupsFootnote.Text = lookups is null ? string.Empty : Lookups.SwitchFootnote(lookups, say);

        DrawPlaces(state, idle);
        DrawInstructions(assistant, shown, idle);

        // The family's facts, the owner's half: drawn only where the server keeps facts. Who may add reads anything but
        // "members" as the owner alone.
        FactsSettingsCard.Visibility = assistant.Facts ? Visibility.Visible : Visibility.Collapsed;
        FactsSwitch.IsOn = shown.AiFacts;
        FactsSwitch.IsEnabled = idle;
        FactsEditorsChoice.SelectedIndex = FamilyFacts.Editors(shown) == FamilyFacts.EveryMember ? 1 : 0;
        FactsEditorsChoice.IsEnabled = idle;
    }

    // ---- the family's own assistant ------------------------------------------------------------
    //
    // docs/protocol.md, "The family's own assistant": the owner's instructions, and the facts the family saved for the
    // assistant to know. Nothing is trained: the server keeps the facts and sends the few closest to each question.

    /// <summary>
    /// The owner's instructions: the server's text, unless the owner is writing — what they typed is never overwritten by a
    /// redraw, and is set only when it differs, so the caret stays where it is.
    /// </summary>
    private void DrawInstructions(AssistantDto assistant, FamilyDto shown, bool idle)
    {
        InstructionsCard.Visibility = assistant.Instructions ? Visibility.Visible : Visibility.Collapsed;
        if (!assistant.Instructions)
        {
            return;
        }
        var text = instructionsDraft ?? FamilyFacts.Instructions(shown);
        if (FamilyFacts.Fold(InstructionsBox.Text) != FamilyFacts.Fold(text))
        {
            InstructionsBox.Text = text;
        }
        DrawInstructionsState(idle);
    }

    /// <summary>The counter, Save, and the one line under the field: the typed text's own problem, else a save's refusal.</summary>
    private void DrawInstructionsState(bool idle)
    {
        var say = services.Say;
        var stored = FamilyFacts.Instructions(connection.Session.State.Family);
        var typed = InstructionsBox.Text;
        FactDialogs.DrawCounter(InstructionsCounter, typed, FamilyFacts.MaxInstructionsChars, say);
        InstructionsSave.IsEnabled = idle && !savingInstructions && FamilyFacts.CanSaveInstructions(typed, stored);
        if ((FamilyFacts.Problem(typed, instructions: true, say) ?? instructionsRefusal) is { } sentence)
        {
            ShowProblem(InstructionsError, sentence);
        }
        else
        {
            InstructionsError.Visibility = Visibility.Collapsed;
        }
    }

    /// <summary>
    /// A keystroke in the instructions: a draft while it differs from the server's text — line breaks as the box hands
    /// them back aside — and the server's again once it does not.
    /// </summary>
    private void InstructionsTyped()
    {
        var stored = FamilyFacts.Instructions(connection.Session.State.Family);
        var typed = InstructionsBox.Text;
        if (FamilyFacts.Fold(typed) == stored)
        {
            instructionsDraft = null;
        }
        else if (FamilyFacts.Fold(typed) != FamilyFacts.Fold(instructionsDraft))
        {
            instructionsDraft = typed;
            // Written again: the last refusal was about other words.
            instructionsRefusal = null;
        }
        DrawInstructionsState(pending is null);
    }

    /// <summary>
    /// Send the instructions, whole and normalised as the server keeps them — <c>""</c> clears them — when they differ from
    /// what it holds and it would keep them. One family change at a time, as for every switch; the field stays editable,
    /// and what is typed meanwhile is sent when it is next left.
    /// </summary>
    /// <remarks>Never logged: the instructions are the owner's words.</remarks>
    private async Task SaveInstructionsAsync()
    {
        var stored = FamilyFacts.Instructions(connection.Session.State.Family);
        var typed = InstructionsBox.Text;
        if (savingInstructions || pending is not null || !FamilyFacts.CanSaveInstructions(typed, stored))
        {
            DrawInstructionsState(pending is null);
            return;
        }
        var patch = new FamilyPatch { AiInstructions = FamilyFacts.Normalize(typed) };
        pending = patch;
        savingInstructions = true;
        instructionsRefusal = null;
        AssistantError.Visibility = Visibility.Collapsed;
        Draw();
        var error = await SendFamilyAsync(patch);
        pending = null;
        savingInstructions = false;
        if (error is null)
        {
            // Saved: the field shows what the server kept — unless more was typed while it was on its way.
            if (FamilyFacts.Normalize(InstructionsBox.Text) == patch.AiInstructions)
            {
                instructionsDraft = null;
            }
        }
        else
        {
            instructionsRefusal = FamilyFacts.InstructionsFailure(error, services.Say);
        }
        Draw();
    }

    /// <summary>The owner's instructions as every OTHER member sees them: read-only, and only where there are some.</summary>
    private void DrawMemberInstructions(SessionState state, bool owner)
    {
        var text = FamilyFacts.Instructions(state.Family);
        var shown = !owner && text.Length > 0;
        MemberInstructionsCard.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
        if (shown && MemberInstructionsText.Text != text)
        {
            MemberInstructionsText.Text = text;
        }
    }

    /// <summary>
    /// The family's facts, everybody's card: drawn where the server keeps facts, read the first time it is drawn for a
    /// family, and drawn from the last read — who added each and when, Remove where the reader may, Add for whoever may
    /// add, and the owner's Remove All Facts….
    /// </summary>
    private void DrawFacts(SessionState state, long me, bool owner)
    {
        var say = services.Say;
        var offered = state.Assistant?.Facts == true;
        FactsSection.Visibility = offered ? Visibility.Visible : Visibility.Collapsed;
        if (!offered)
        {
            return;
        }
        if (!factsAsked)
        {
            factsAsked = true;
            _ = LoadFactsAsync();
        }
        var mayAdd = FamilyFacts.MayAdd(serverFacts: true, owner, FamilyFacts.Editors(state.Family));
        AddFactButton.Visibility = mayAdd ? Visibility.Visible : Visibility.Collapsed;
        AddFactButton.IsEnabled = !changingFacts;
        // Kept but unused: said once, to whoever can turn them on in their own words, and to everyone else in theirs.
        FactsOffNote.Visibility = state.Family?.AiFacts == true ? Visibility.Collapsed : Visibility.Visible;
        FactsOffNote.Text = owner
            ? say.Get("These facts are kept, but the assistant isn't using them until you turn on Use the family's facts.")
            : say.Get("These facts are kept, but the assistant isn't using them until the family owner turns on Use the family's facts.");
        FactsEmpty.Visibility = factsLoaded && facts.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        FactsEmptyText.Text = mayAdd
            ? say.Get("Add things the assistant should know about your family — names, birthdays, allergies, house rules.")
            : say.Get("Nobody has saved anything for the assistant to know yet.");
        // A byline names a member still in the family; anybody else is "a former member", never a number.
        var names = family.Present().ToDictionary(member => member.Id, member => member.DisplayName);
        FactsList.Children.Clear();
        foreach (var fact in facts)
        {
            if (FactsList.Children.Count > 0)
            {
                FactsList.Children.Add(new Border
                {
                    Height = 1,
                    Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"],
                });
            }
            FactsList.Children.Add(FactRow(
                fact, names.GetValueOrDefault(fact.AddedBy), me, FamilyFacts.MayRemove(fact.AddedBy, me, owner)));
        }
        RemoveAllFactsButton.Visibility = FamilyFacts.MayRemoveAll(owner, facts.Count) ? Visibility.Visible : Visibility.Collapsed;
        RemoveAllFactsButton.IsEnabled = !changingFacts;
    }

    private Grid FactRow(AssistantFactDto fact, string? name, long me, bool mayRemove)
    {
        var say = services.Say;
        var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(0, 8, 0, 8) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = new StackPanel { Spacing = 2 };
        words.Children.Add(new TextBlock { Text = fact.Text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        words.Children.Add(Secondary(FamilyFacts.Byline(fact, me, name, say, CultureInfo.CurrentCulture)));
        row.Children.Add(words);
        if (mayRemove)
        {
            // Whoever added it, or the owner. Anybody else is not shown a control the server would refuse.
            var remove = new Button
            {
                Content = new FontIcon { Glyph = "\uE74D", FontSize = 14 },
                Padding = new Thickness(8),
                VerticalAlignment = VerticalAlignment.Top,
                IsEnabled = !changingFacts,
            };
            ToolTipService.SetToolTip(remove, say.Get("Remove"));
            AutomationProperties.SetName(remove, say.Get("Remove"));
            Grid.SetColumn(remove, 1);
            var id = fact.Id;
            remove.Click += (_, _) => _ = RemoveFactAsync(id);
            row.Children.Add(remove);
        }
        return row;
    }

    /// <summary>The list as the server now has it, for the family on screen when it was asked.</summary>
    private async Task LoadFactsAsync()
    {
        var say = services.Say;
        var asked = connection.Session.State.CurrentFamilyId;
        string? problem;
        try
        {
            var (read, error) = await factsModel.ListAsync();
            if (asked != connection.Session.State.CurrentFamilyId)
            {
                // Another family on screen meanwhile: this answer was about the last one.
                return;
            }
            if (error is null)
            {
                facts = read;
                factsLoaded = true;
                problem = null;
            }
            else
            {
                problem = FamilyFacts.Failure(error, FactAction.Load, say).Words ?? say.Get("Couldn't load the family's facts.");
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"reading the family's facts: {e.GetType().Name}");
            problem = say.Get("Couldn't load the family's facts.");
        }
        if (problem is null)
        {
            FactsError.Visibility = Visibility.Collapsed;
        }
        else
        {
            ShowProblem(FactsError, problem);
        }
        Draw();
    }

    /// <summary>Add, from the card — the same dialog and consent question a message's menu opens.</summary>
    private async Task AddFactAsync()
    {
        if (changingFacts || XamlRoot is null)
        {
            return;
        }
        changingFacts = true;
        FactsError.Visibility = Visibility.Collapsed;
        Draw();
        AssistantFactDto? added = null;
        try
        {
            added = await FactDialogs.AddAsync(XamlRoot, services, connection, new FactPrefill(string.Empty, false));
        }
        catch (Exception e)
        {
            // Another dialog already open, most likely: nothing was asked, so nothing was sent.
            Diagnostics.Write($"adding a fact: {e.GetType().Name}");
        }
        changingFacts = false;
        // Saved: the list as the server now has it, somebody else's meanwhile included. Cancelled: nothing changed.
        if (added is not null)
        {
            await LoadFactsAsync();
        }
        else
        {
            Draw();
        }
    }

    /// <summary>Remove one, asked first. Gone already is not a failure: the list is read again either way.</summary>
    private async Task RemoveFactAsync(long factId)
    {
        var say = services.Say;
        if (changingFacts || XamlRoot is null)
        {
            return;
        }
        changingFacts = true;
        Draw();
        string? problem = null;
        var asked = false;
        try
        {
            if (await ConfirmAsync(XamlRoot, say, say.Get("Remove this fact?"), say.Get("The assistant will no longer know it."), say.Get("Remove")))
            {
                asked = true;
                FactsError.Visibility = Visibility.Collapsed;
                if (await factsModel.RemoveAsync(factId) is { } error)
                {
                    problem = FamilyFacts.Failure(error, FactAction.Remove, say).Words;
                }
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"removing a fact: {e.GetType().Name}");
            problem = say.Get("Something went wrong. Try again.");
        }
        changingFacts = false;
        // Sent: gone either way, or not — the list as the server now has it. Cancelled: nothing changed.
        if (asked)
        {
            await LoadFactsAsync();
        }
        else
        {
            Draw();
        }
        if (problem is not null)
        {
            ShowProblem(FactsError, problem);
        }
    }

    /// <summary>Every fact at once — the owner's, asked first, because it cannot be undone.</summary>
    private async Task RemoveAllFactsAsync()
    {
        var say = services.Say;
        if (changingFacts || XamlRoot is null)
        {
            return;
        }
        changingFacts = true;
        Draw();
        string? problem = null;
        var asked = false;
        try
        {
            if (await ConfirmAsync(
                    XamlRoot, say, say.Get("Remove all of the family's facts?"),
                    say.Get("The assistant will no longer know any of them. This can't be undone."), say.Get("Remove All Facts")))
            {
                asked = true;
                FactsError.Visibility = Visibility.Collapsed;
                if (await factsModel.RemoveAllAsync() is { } error)
                {
                    problem = FamilyFacts.Failure(error, FactAction.RemoveAll, say).Words;
                }
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"removing every fact: {e.GetType().Name}");
            problem = say.Get("Something went wrong. Try again.");
        }
        changingFacts = false;
        // Sent: gone either way, or not — the list as the server now has it. Cancelled: nothing changed.
        if (asked)
        {
            await LoadFactsAsync();
        }
        else
        {
            Draw();
        }
        if (problem is not null)
        {
            ShowProblem(FactsError, problem);
        }
    }

    /// <summary>
    /// The greeting's places, under its switch: drawn for the owner where the server can fetch weather, editable with the
    /// greeting on or off, and filled from the server's list unless the owner is in the middle of changing it.
    /// </summary>
    private void DrawPlaces(SessionState state, bool idle)
    {
        var offered = GreetingWeather.Shown(state);
        PlacesPanel.Visibility = offered ? Visibility.Visible : Visibility.Collapsed;
        if (!offered)
        {
            return;
        }
        places.Sync(GreetingWeather.Saved(state.Family));
        // Still editable while its OWN save is on its way: what is typed meanwhile is kept, and saved next.
        var editable = GreetingWeather.Editable(idle || savingPlaces);
        for (var index = 0; index < placeRows.Length; index++)
        {
            var listed = index < places.Fields.Count;
            placeRows[index].Visibility = listed ? Visibility.Visible : Visibility.Collapsed;
            var text = listed ? places.Fields[index] : string.Empty;
            // Set only when it differs, so a redraw never moves the caret of the field being typed in.
            if (!string.Equals(placeBoxes[index].Text, text, StringComparison.Ordinal))
            {
                placeBoxes[index].Text = text;
            }
            placeBoxes[index].IsEnabled = editable;
            placeRemovers[index].IsEnabled = editable;
        }
        AddPlaceButton.Visibility = places.CanAdd ? Visibility.Visible : Visibility.Collapsed;
        AddPlaceButton.IsEnabled = editable;
        PlacesFull.Visibility = places.CanAdd ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>
    /// Send the places when they ask for something new: the whole list, which REPLACES the stored one, and then the list
    /// the server KEPT, from its answer — never what was sent. One family change at a time, as for every switch.
    /// </summary>
    /// <remarks>Never logged: a place name is the owner's words, and the one thing this list sends anywhere.</remarks>
    private async Task SavePlacesAsync()
    {
        if (drawing)
        {
            return;
        }
        // Another change on its way, or nothing to change: the fields are drawn as they now stand (a removed one goes at
        // once), and a change still owed is sent when the save on its way comes back.
        if (pending is not null || connection.Session.State.Family is not { } held || places.Pending() is not { } request)
        {
            Draw();
            return;
        }
        var patch = new FamilyPatch { GreetingPlaces = request };
        pending = patch;
        savingPlaces = true;
        AssistantError.Visibility = Visibility.Collapsed;
        Draw();
        FamilyDto? answered = null;
        ApiError? error;
        try
        {
            (answered, error) = await family.ChangeAsync(held, patch);
            if (error is null)
            {
                await connection.Session.RefreshFamilyAsync();
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"changing the greeting places: {e.GetType().Name}");
            error = ApiError.Transport(e.GetType().Name);
        }
        pending = null;
        savingPlaces = false;
        if (answered is not null)
        {
            places.Adopt(request, GreetingWeather.Saved(answered));
        }
        if (error is not null)
        {
            ShowProblem(AssistantError, HouseRules.AssistantFailure(error, services.Say));
        }
        Draw();
        // A field left while this save was on its way asked for its own save and was turned away; it is sent now. One
        // still being typed in waits for the person to leave it, as always.
        if (error is null && places.Pending() is not null && placeBoxes.All(box => box.FocusState == FocusState.Unfocused))
        {
            _ = SavePlacesAsync();
        }
    }

    private static string WithNote(string sentence, string? note) => note is null ? sentence : $"{sentence} {note}";

    private void Switched(Func<FamilyPatch> patch)
    {
        if (!drawing)
        {
            _ = ChangeAssistantAsync(patch());
        }
    }

    private async Task ChangePolicyAsync(string policy)
    {
        if (policyAsked is not null || policy == (connection.Session.State.Family?.JoinPolicy ?? "open"))
        {
            return;
        }
        policyAsked = policy;
        PolicyError.Visibility = Visibility.Collapsed;
        Draw();
        var error = await SendFamilyAsync(new FamilyPatch { JoinPolicy = policy });
        policyAsked = null;
        if (error is not null)
        {
            ShowProblem(PolicyError, services.Say.Get("Couldn't change the policy. Try again."));
        }
        Draw();
    }

    /// <summary>
    /// One assistant change at a time, each sending the one key that changed, drawn over the family
    /// until it answers — and turning vision off draws its two dependent switches off with it, as the
    /// server does in the same write.
    /// </summary>
    private async Task ChangeAssistantAsync(FamilyPatch patch)
    {
        if (pending is not null)
        {
            Draw();
            return;
        }
        pending = patch;
        AssistantError.Visibility = Visibility.Collapsed;
        Draw();
        var error = await SendFamilyAsync(patch);
        pending = null;
        if (error is not null)
        {
            ShowProblem(AssistantError, HouseRules.AssistantFailure(error, services.Say));
        }
        Draw();
    }

    /// <summary>The write, and the family read back after it lands — so what is drawn next is the server's.</summary>
    private async Task<ApiError?> SendFamilyAsync(FamilyPatch patch)
    {
        if (connection.Session.State.Family is not { } held)
        {
            return ApiError.Transport("no family");
        }
        try
        {
            var (_, error) = await family.ChangeAsync(held, patch);
            if (error is null)
            {
                await connection.Session.RefreshFamilyAsync();
            }
            return error;
        }
        catch (Exception e)
        {
            Diagnostics.Write($"changing the family: {e.GetType().Name}");
            return ApiError.Transport(e.GetType().Name);
        }
    }

    // ---- the owner's lists ---------------------------------------------------------------------

    private async Task LoadOwnerListsAsync()
    {
        if (!connection.Session.State.IsOwner)
        {
            return;
        }
        try
        {
            var (waiting, error) = await family.RequestsAsync();
            if (error is null)
            {
                requests = waiting;
            }
            var inbox = await connection.Api.Reports();
            if (inbox is { Ok: true, Value: { } open })
            {
                reports = open.Reports ?? [];
            }
            if (FamilyRules.OffersInvite(connection.Session.State) && connection.Session.State.CurrentFamilyId is { } shown)
            {
                var (pending, failed) = await invites.PendingAsync(shown);
                if (failed is null && shown == connection.Session.State.CurrentFamilyId)
                {
                    invitations = pending;
                }
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"reading the owner's lists: {e.GetType().Name}");
        }
        Draw();
    }

    /// <summary>
    /// The pending invitations into this family, each with "Withdraw Invitation" — and "Invite…" over them, while the owner has
    /// another family to invite from.
    /// </summary>
    private void DrawInvitations(SessionState state)
    {
        var say = services.Say;
        InvitationsSection.Visibility = FamilyRules.OffersInvite(state) ? Visibility.Visible : Visibility.Collapsed;
        InvitationsList.Children.Clear();
        foreach (var invitation in invitations)
        {
            if (InvitationsList.Children.Count > 0)
            {
                InvitationsList.Children.Add(Hairline());
            }
            var row = new Grid { ColumnSpacing = 14, Padding = new Thickness(20, 10, 16, 10) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var face = new PersonPicture { Width = 40, Height = 40, DisplayName = invitation.User.DisplayName };
            _ = ShowFaceAsync(face, invitation.User.Id, invitation.User.AvatarVersion);
            row.Children.Add(face);
            var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            words.Children.Add(new TextBlock { Text = invitation.User.DisplayName, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
            words.Children.Add(Secondary($"@{invitation.User.Username}"));
            Grid.SetColumn(words, 1);
            row.Children.Add(words);
            var withdraw = new HyperlinkButton
            {
                Content = say.Get("Withdraw Invitation"),
                IsEnabled = withdrawing is null,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var id = invitation.Id;
            withdraw.Click += (_, _) => _ = WithdrawAsync(id);
            Grid.SetColumn(withdraw, 2);
            row.Children.Add(withdraw);
            InvitationsList.Children.Add(row);
        }
    }

    /// <summary>"Invite…": the picker, then this family's pending list read again when anybody was invited.</summary>
    private async Task InviteAsync()
    {
        try
        {
            if (await FamilyDialogs.InviteAsync(XamlRoot, services.Say, invites, connection.Session.State, invitations))
            {
                await LoadOwnerListsAsync();
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"inviting: {e.GetType().Name}");
        }
    }

    private async Task WithdrawAsync(long invitationId)
    {
        if (withdrawing is not null || connection.Session.State.CurrentFamilyId is not { } shown)
        {
            return;
        }
        withdrawing = invitationId;
        InvitationsError.Visibility = Visibility.Collapsed;
        Draw();
        try
        {
            if (await invites.WithdrawAsync(shown, invitationId) is { } error)
            {
                InvitationsError.Text = FamilyDialogs.InviteFailure(error, services.Say);
                InvitationsError.Visibility = Visibility.Visible;
            }
            else
            {
                invitations = (InvitationDto[])[.. invitations.Where(held => held.Id != invitationId)];
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"withdrawing an invitation: {e.GetType().Name}");
        }
        finally
        {
            withdrawing = null;
            Draw();
        }
    }

    private void DrawRequests()
    {
        var say = services.Say;
        RequestsSection.Visibility = requests.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        RequestsList.Children.Clear();
        foreach (var request in requests)
        {
            if (RequestsList.Children.Count > 0)
            {
                RequestsList.Children.Add(Hairline());
            }
            var row = new Grid { ColumnSpacing = 14, Padding = new Thickness(20, 10, 16, 10) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            // Initials only: a stranger's picture is shown to nobody.
            row.Children.Add(new PersonPicture { Width = 40, Height = 40, DisplayName = request.User.DisplayName });
            var words = new StackPanel();
            words.Children.Add(new TextBlock { Text = request.User.DisplayName, FontWeight = FontWeights.SemiBold });
            words.Children.Add(Secondary($"@{request.User.Username}"));
            Grid.SetColumn(words, 1);
            row.Children.Add(words);
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            var approve = new HyperlinkButton { Content = say.Get("Approve"), IsEnabled = deciding is null };
            approve.Click += (_, _) => _ = DecideAsync(request, approve: true);
            var decline = new HyperlinkButton { Content = say.Get("Decline"), IsEnabled = deciding is null };
            decline.Click += (_, _) => _ = DecideAsync(request, approve: false);
            actions.Children.Add(approve);
            actions.Children.Add(decline);
            Grid.SetColumn(actions, 2);
            row.Children.Add(actions);
            RequestsList.Children.Add(row);
        }
    }

    private async Task DecideAsync(JoinRequestDto request, bool approve)
    {
        if (deciding is not null)
        {
            return;
        }
        deciding = request.Id;
        RequestsError.Visibility = Visibility.Collapsed;
        DrawRequests();
        try
        {
            ApiError? error;
            if (approve)
            {
                (_, _, error) = await family.ApproveAsync(request.Id);
            }
            else
            {
                error = await family.RejectAsync(request.Id);
            }
            if (error is not null)
            {
                ShowProblem(RequestsError, FamilyText.RequestFailure(error, services.Say));
            }
            else if (approve)
            {
                await family.ReadAsync();
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"deciding a join request: {e.GetType().Name}");
            ShowProblem(RequestsError, FamilyText.GenericFailure(ApiError.Transport(e.GetType().Name), services.Say));
        }
        finally
        {
            deciding = null;
        }
        // The list as the server now has it: a full family's request is still there, a decided one is not.
        await LoadOwnerListsAsync();
    }

    private void DrawReports()
    {
        var say = services.Say;
        ReportsEmpty.Visibility = reports.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        ReportsList.Children.Clear();
        foreach (var report in reports)
        {
            var card = new StackPanel { Spacing = 4 };
            card.Children.Add(new TextBlock { Text = FamilyText.ReasonLabel(report.Reason, say), FontWeight = FontWeights.SemiBold });
            card.Children.Add(Secondary(FamilyText.Reported(report, say)));
            if (report.MessageExcerpt is { Length: > 0 } excerpt)
            {
                card.Children.Add(new Border
                {
                    Child = new TextBlock { Text = excerpt, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
                    Padding = new Thickness(10, 6, 10, 6),
                    CornerRadius = new CornerRadius(6),
                    Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
                });
            }
            if (FamilyText.Carried(report.MessageAttachments, say) is { } carried)
            {
                card.Children.Add(Secondary(carried));
            }
            var handled = new HyperlinkButton { Content = say.Get("Mark as Handled"), IsEnabled = resolving is null, Padding = new Thickness(0, 4, 0, 4) };
            handled.Click += (_, _) => _ = ResolveAsync(report.Id);
            card.Children.Add(handled);
            ReportsList.Children.Add(card);
        }
    }

    private async Task ResolveAsync(long reportId)
    {
        if (resolving is not null)
        {
            return;
        }
        resolving = reportId;
        ReportsError.Visibility = Visibility.Collapsed;
        DrawReports();
        try
        {
            var answer = await connection.Api.ResolveReport(reportId);
            if (!answer.Ok)
            {
                ShowProblem(ReportsError, services.Say.Get("Couldn't mark that as handled. Try again."));
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"resolving a report: {e.GetType().Name}");
            ShowProblem(ReportsError, services.Say.Get("Couldn't mark that as handled. Try again."));
        }
        finally
        {
            resolving = null;
        }
        await LoadOwnerListsAsync();
    }
}
