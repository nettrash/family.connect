using FamilyConnect.App.Logic;
using FamilyConnect.App.Services;
using FamilyConnect.App.Views;
using FamilyConnect.Core.Protocol;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace FamilyConnect.App;

/// <summary>
/// The one window: which screen is showing is the session's gate, and nothing else decides it.
/// </summary>
public sealed partial class MainWindow : Window
{
    private readonly AppServices services;
    private readonly DispatcherQueueTimer flushTimer;
    private readonly WindowPlacement placement;

    /// <summary>The notification area icon a closed window leaves behind, and whether a close is the app quitting.</summary>
    private readonly TrayIcon? tray;
    private bool quitting;

    /// <summary>Ctrl+Alt+Shift+F from any app (#80): the window forward, and back into the notification area.</summary>
    private readonly GlobalHotKey? hotKey;

    /// <summary>
    /// What a desktop has instead of "the app went to the background" — the session locking, the screen saver, sleep — and
    /// the window minimised: each stops a recording and keeps it as "not sent" (docs/audio-video-messages-2026-10-04.md, S4).
    /// And a real close: whether it is keeping what was recorded right now, and whether it has, so the close that follows
    /// goes through.
    /// </summary>
    private readonly SessionWatch? sessionWatch;
    private bool minimised;
    private bool keepingForClose;
    private bool keptForClose;

    /// <summary>
    /// A real close over a video message being recorded or in REVIEW (docs/audio-video-messages-2026-10-04.md, S4, S8.6): the
    /// question is up, and — once the person chose Delete — the close that follows is not asked about again.
    /// </summary>
    private bool askingOverClip;
    private bool askedOverClip;

    /// <summary>A share waiting for the chats to exist, and whether the reader is choosing where one goes right now.</summary>
    private bool sharePending;
    private bool choosingShare;
    private Connection? connection;

    /// <summary>Calls: the media page and the card are the window's, kept across servers; the engine and its frames are the connection's.</summary>
    private readonly Services.WebViewCallMedia callMedia;
    private readonly Views.CallCardView callCard;
    private FamilyConnect.App.Logic.CallEngine? calls;
    private Action<FamilyConnect.Core.Protocol.ServerFrame>? onCall;
    private string? toastedCall;
    private Attention? attention;
    private int attentionQueued;
    private ChatsView? chats;
    private Gate? shown;

    /// <summary>The offline screen's own retries, while it is up (#215).</summary>
    private OfflineRetry? offlineRetry;
    private NavigationViewItem chatsItem = null!;
    private NavigationViewItem boardItem = null!;
    private NavigationViewItem familyItem = null!;
    private NavigationViewItem settingsItem = null!;
    private bool selecting;

    internal MainWindow(AppServices services)
    {
        this.services = services;
        InitializeComponent();
        Startup.Step("window XAML loaded");
        services.WindowHandle = WinRT.Interop.WindowNative.GetWindowHandle(this);

        // The product's name, which is the same in every language.
        Title = "Family Connect";
        TitleText.Text = "Family Connect";
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);
        SystemBackdrop = new MicaBackdrop();
        // Where it was left, or a first size scaled for this screen — never a pixel count, which at 200% is half a window.
        placement = WindowPlacement.Apply(AppWindow, services.WindowHandle);
        // Closing the window hides it while the app goes on listening — as a Mac app stays in the Dock — and the icon in
        // the notification area brings it back or quits. Without the icon a close is a quit, never a window nobody can reach.
        try
        {
            tray = new TrayIcon(
                "Family Connect", services.Say.Get("Open Family Connect"), services.Say.Get("Quit Family Connect"), BringForward, Quit);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"the notification area icon: {e.GetType().Name}");
        }
        // The Mac's ⌃⌥⌘F, here (#80): the window from any app, one chord away as well as one click. Never fatal — a
        // shortcut another app holds is said in Settings, and the icon still opens the window.
        try
        {
            hotKey = new GlobalHotKey(HotKeyPressed);
            hotKey.Apply(HotKeySetting.Enabled);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"the global shortcut: {e.GetType().Name}");
        }
        AppWindow.Closing += OnClosing;
        AppWindow.Changed += OnWindowChanged;
        // Which API a packaged app hears a lock through is trial T7's to settle; without it a lock simply goes unheard.
        try
        {
            sessionWatch = new SessionWatch();
            sessionWatch.Away += () => _ = chats?.Interrupt(RecordingEnd.SessionLocked);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"the session watch: {e.GetType().Name}");
        }
        WindowIcon.Apply(AppWindow);
        BuildRail();
        callMedia = new Services.WebViewCallMedia(CallMediaView);
        // Formulas, diagrams and graphs (issue #97): the drawing page is the window's, started only when a bubble first needs it.
        services.Rich = new Services.RichRenderer(RichStage);
        callCard = new Views.CallCardView(services, CallCard, CallFace, CallName, CallStatus, CallPicture, CallActions, DispatcherQueue);
        Startup.Step("call card ready");

        // The outbox retries on its own schedule (SendRules); something has to ask it to.
        flushTimer = DispatcherQueue.CreateTimer();
        flushTimer.Interval = TimeSpan.FromSeconds(5);
        flushTimer.Tick += (_, _) => Flush(SendRules.FlushTrigger.Timer);
        flushTimer.Start();

        Activated += OnActivated;
        Closed += OnClosed;

        if (services.SavedServer is { } server)
        {
            _ = Logged(UseServerAsync(server), "opening the saved server");
        }
        else
        {
            ShowServer(prefill: null);
        }
    }

    private async Task UseServerAsync(Uri server)
    {
        Detach();
        var next = await services.UseAsync(server);
        connection = next;
        next.Session.Changed += OnSessionChanged;
        // The calls of this server: its frames in, on this thread, and the card and the chats told of every change.
        var engine = new FamilyConnect.App.Logic.CallEngine(next.Socket, ct => next.Api.IceServers(ct), callMedia);
        calls = engine;
        onCall = frame => DispatcherQueue.TryEnqueue(() =>
        {
            if (calls == engine)
            {
                engine.Hear(frame);
            }
        });
        next.Router.Call += onCall;
        engine.Changed += () => DispatcherQueue.TryEnqueue(() => ShowCall(engine));
        callCard.Attach(next, engine);
        attention = new Attention(services, next, QueueAttention);
        RefreshAttention();
        if (!next.HasToken)
        {
            Show(Gate.SignedOut);
            return;
        }
        // Not a blank window while the server is asked who this is (#215).
        Screen.Content = Connecting();
        await RefreshAsync(next);
    }

    /// <summary>What the window shows while the launch's <c>GET /me</c> is on its way: a spinner, and what it is waiting for.</summary>
    private FrameworkElement Connecting()
    {
        var words = services.Say.Get("Connecting…");
        var ring = new ProgressRing { IsActive = true, Width = 32, Height = 32 };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(ring, words);
        var panel = new StackPanel
        {
            Spacing = 12,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        panel.Children.Add(ring);
        panel.Children.Add(new TextBlock
        {
            Text = words,
            HorizontalAlignment = HorizontalAlignment.Center,
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        });
        return panel;
    }

    /// <summary>
    /// A stored token is not a session: `GET /me` decides. But A FLAKY NETWORK IS NOT A SIGN-OUT —
    /// a launch that cannot reach the server shows that, and goes on trying, rather than a
    /// sign-in form for somebody who is signed in.
    /// </summary>
    private async Task RefreshAsync(Connection current)
    {
        var reached = await ReachedAsync(current, CancellationToken.None);
        if (current != connection)
        {
            return;
        }
        if (!reached)
        {
            ShowOffline(current);
            return;
        }
        Show(current.Session.State.Gate);
    }

    /// <summary>One launch check, under its own deadline (#215): whether the server answered, whatever it said.</summary>
    private static async Task<bool> ReachedAsync(Connection current, CancellationToken ct)
    {
        var error = await LaunchCheck.RefreshWithinAsync(current.Session.RefreshAsync, LaunchCheck.Deadline, ct);
        return !LaunchCheck.StillOffline(error, current.Session.State.Gate, current.HasToken);
    }

    /// <summary>
    /// Offline at launch (#215): the screen that says so, trying again by itself — on a growing schedule, at once when the
    /// network changes or the window comes forward — with a spinner while each attempt runs, and Try Again for the impatient.
    /// The session's own change puts up the screen it lands on; the retries end with this screen.
    /// </summary>
    private void ShowOffline(Connection current)
    {
        StopOfflineRetry();
        shown = null;
        Nav.IsPaneVisible = false;
        var retry = new OfflineRetry(ct => ReachedAsync(current, ct), Task.Delay);
        var view = new OfflineView(
            services,
            retry: retry.Nudge,
            changeServer: () => ShowServer(current.Server));
        retry.Changed += () => DispatcherQueue.TryEnqueue(() => view.ShowBusy(retry.Busy));
        retry.Reached += () => DispatcherQueue.TryEnqueue(() =>
        {
            if (offlineRetry == retry && connection == current)
            {
                StopOfflineRetry();
                Show(current.Session.State.Gate);
            }
        });
        offlineRetry = retry;
        Windows.Networking.Connectivity.NetworkInformation.NetworkStatusChanged += OnNetworkChanged;
        Screen.Content = view;
        retry.Start();
    }

    private void StopOfflineRetry()
    {
        if (offlineRetry is not { } retry)
        {
            return;
        }
        offlineRetry = null;
        Windows.Networking.Connectivity.NetworkInformation.NetworkStatusChanged -= OnNetworkChanged;
        retry.Stop();
    }

    /// <summary>Windows says the network changed — raised on a thread of its own, and several times for one change.</summary>
    private void OnNetworkChanged(object sender) =>
        DispatcherQueue.TryEnqueue(() => offlineRetry?.Nudge());

    private void OnSessionChanged(SessionState state) =>
        DispatcherQueue.TryEnqueue(() =>
        {
            Show(state.Gate);
            FamilyMoved();
            RefreshAttention();
        });

    /// <summary>The family whose places the rail's screens were opened for.</summary>
    private long? familyShown;

    /// <summary>
    /// Another family shown (docs/protocol.md, "Several families"): the wall and the family screen are a family's, so one open
    /// over the chats is opened again for the family now shown — the chats follow on their own, and Settings redraws itself.
    /// </summary>
    private void FamilyMoved()
    {
        var now = connection?.Session.State.CurrentFamilyId;
        if (now == familyShown)
        {
            return;
        }
        familyShown = now;
        switch (Screen.Content)
        {
            case BoardView:
                ShowBoard();
                break;
            case FamilyView:
                ShowFamily();
                break;
        }
    }

    /// <summary>The unread count may have moved, on whatever thread noticed: one refresh, on this one.</summary>
    private void QueueAttention()
    {
        if (Interlocked.Exchange(ref attentionQueued, 1) == 1)
        {
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            Interlocked.Exchange(ref attentionQueued, 0);
            RefreshAttention();
        });
    }

    /// <summary>The count in the title and on the taskbar icon — and neither while nobody is chatting.</summary>
    private void RefreshAttention()
    {
        var chatting = connection?.Session.State.CanChat == true && attention is not null;
        var title = chatting ? attention!.Title : "Family Connect";
        Title = title;
        TitleText.Text = title;
        if (tray is not null)
        {
            tray.Tip = title;
        }
        Toasts.Badge(chatting ? attention!.Unread : 0);
        Badge(chatsItem, chatting ? attention!.Unread : 0);
        Badge(boardItem, chatting && connection is { } live ? live.Board.Unread() : 0);
    }

    /// <summary>A clicked notification: to the front, and to the chat it was about.</summary>
    internal void OpenFromToast(IReadOnlyDictionary<string, string> arguments)
    {
        BringForward();
        var target = ToastArguments.Parse(arguments);
        // A notification opens the app in ITS family (docs/protocol.md, "Several families"): the wall's names it; a chat's is
        // the one shown when it lists the chat, else the first that does.
        if (connection is { } current)
        {
            var family = target switch
            {
                { ChatId: { } chat } when current.Chats.Chat(chat)?.Chat is { } held =>
                    FamilyRules.FamilyToOpen(held, current.Session.State.CurrentFamilyId, current.Session.State.HomeFamilyId),
                { FamilyId: { } named } => named,
                _ => null,
            };
            if (family is { } switchTo)
            {
                _ = current.Session.SwitchFamilyAsync(switchTo);
            }
        }
        if (target is { ChatId: { } chatId })
        {
            ShowChats();
            chats?.OpenChat(chatId);
        }
    }

    private void Show(Gate gate)
    {
        if (connection is not { } current || gate == shown)
        {
            return;
        }
        shown = gate;
        StopOfflineRetry();
        Startup.Step($"screen {gate}");
        var member = gate is Gate.Member or Gate.Owner;
        if (!member)
        {
            // The session ended — or the family did: what was recorded and not sent goes with it (S4).
            chats?.Detach(keep: false);
            chats = null;
        }
        // The rail's places are a family's: before there is one, the door or the sign-in fills the window.
        Nav.IsPaneVisible = member;
        if (member)
        {
            Select(chatsItem);
        }
        Screen.Content = gate switch
        {
            Gate.NoFamily => new DoorView(services, current),
            Gate.Pending => new PendingView(services, current),
            Gate.Member or Gate.Owner => chats ??= NewChats(current),
            _ => new SignInView(services, current, changeServer: () => ShowServer(current.Server)),
        };
        if (member && sharePending)
        {
            // Something was shared in before there were chats to put it in: now there are.
            DispatcherQueue.TryEnqueue(ReceiveShared);
        }
    }

    /// <summary>
    /// Settings, over the chats: they go on listening underneath, and Done puts them back — unless
    /// the gate moved meanwhile (a family left, an account deleted), which has already replaced both.
    /// </summary>
    private void ShowSettings() => OpenOverChats(
        "settings",
        current => new SettingsView(services, current, close: () =>
        {
            if (connection == current)
            {
                BackToChats();
            }
        }));

    /// <summary>
    /// The family, over the chats as Settings is. "Message" on a member puts the chats back and opens
    /// that conversation in them.
    /// </summary>
    private void ShowFamily() => OpenOverChats("the family", current =>
    {
        void Back()
        {
            if (connection == current)
            {
                BackToChats();
            }
        }
        return new FamilyView(services, current, close: Back, openChat: chatId =>
        {
            Back();
            chats?.OpenChat(chatId);
        });
    });

    /// <summary>
    /// The wall, over the chats as Settings is. Drawn, it moves the board's marks, and the badge follows. A name in an
    /// opened note puts the chats back and opens that conversation, as "Message" in the family does.
    /// </summary>
    private void ShowBoard() => OpenOverChats("the board", current =>
    {
        void Back()
        {
            if (connection == current)
            {
                BackToChats();
            }
        }
        return new BoardView(services, current, close: Back, shown: RefreshAttention, openChat: chatId =>
        {
            Back();
            chats?.OpenChat(chatId);
        });
    });

    /// <summary>
    /// The rail: the chats, the board, the family, and settings at its foot — each drawn with its Segoe Fluent glyph
    /// and named by the catalogue, the name doubling as the tooltip a compact rail needs.
    /// </summary>
    private void BuildRail()
    {
        var say = services.Say;
        NavigationViewItem Item(string tag, string words, int glyph)
        {
            var item = new NavigationViewItem { Content = words, Tag = tag, Icon = new FontIcon { Glyph = ((char)glyph).ToString() } };
            ToolTipService.SetToolTip(item, words);
            return item;
        }
        chatsItem = Item("chats", say.Get("Chats"), 0xE8BD);
        boardItem = Item("board", say.Get("Board"), 0xE840);
        familyItem = Item("family", say.Get("Family"), 0xE716);
        settingsItem = Item("settings", say.Get("Settings"), 0xE713);
        Nav.MenuItems.Add(chatsItem);
        Nav.MenuItems.Add(boardItem);
        Nav.MenuItems.Add(familyItem);
        Nav.FooterMenuItems.Add(settingsItem);
        // The Mac's ⌘, and ⇧⌘B (#234), from anywhere in the window — but only where the rail is: not on the sign-in, door
        // or waiting screens, which have nowhere to go.
        void Shortcut(NavigationViewItem item, Windows.System.VirtualKey key, Windows.System.VirtualKeyModifiers modifiers, string keys, string words)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            accelerator.Invoked += (_, args) =>
            {
                if (!Nav.IsPaneVisible)
                {
                    return;
                }
                args.Handled = true;
                Nav.SelectedItem = item;
            };
            Nav.KeyboardAccelerators.Add(accelerator);
            ToolTipService.SetToolTip(item, Shortcuts.Tooltip(words, keys));
        }
        Nav.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        // 0xBC is the comma key (VK_OEM_COMMA), which VirtualKey has no name for.
        Shortcut(settingsItem, (Windows.System.VirtualKey)0xBC, Windows.System.VirtualKeyModifiers.Control, Shortcuts.Settings, say.Get("Settings"));
        Shortcut(boardItem, Windows.System.VirtualKey.B, Windows.System.VirtualKeyModifiers.Control | Windows.System.VirtualKeyModifiers.Shift, Shortcuts.Board, say.Get("Board"));
        Nav.SelectionChanged += (_, args) =>
        {
            if (selecting)
            {
                return;
            }
            switch ((args.SelectedItem as NavigationViewItem)?.Tag as string)
            {
                case "chats":
                    ShowChats();
                    break;
                case "board":
                    ShowBoard();
                    break;
                case "family":
                    ShowFamily();
                    break;
                case "settings":
                    ShowSettings();
                    break;
            }
        };
    }

    /// <summary>The rail's selection, moved without being taken for a click on it.</summary>
    private void Select(NavigationViewItem item)
    {
        selecting = true;
        try
        {
            Nav.SelectedItem = item;
        }
        finally
        {
            selecting = false;
        }
    }

    /// <summary>
    /// A rail item's count. <b>THE BADGE IS MADE ONCE AND ONLY ITS NUMBER CHANGES</b>: a new InfoBadge on every refresh — every
    /// message, every resync, every activation — swapped the NavigationView's native parts under it many times a minute, and
    /// a failure in there is a fail-fast no managed handler ever sees.
    /// </summary>
    private static void Badge(NavigationViewItem item, int count)
    {
        if (item.InfoBadge is not { } badge)
        {
            if (count <= 0)
            {
                return;
            }
            badge = new InfoBadge();
            item.InfoBadge = badge;
        }
        var visibility = count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (badge.Visibility != visibility)
        {
            badge.Visibility = visibility;
        }
        if (count > 0 && badge.Value != count)
        {
            badge.Value = count;
        }
    }

    /// <summary>Back to the chats, which went on listening while another place was in front.</summary>
    private void ShowChats() => BackToChats();

    /// <summary>
    /// The chats, and the rail's selection with them. The way back from every screen that opens
    /// over them, and where a screen that could not open leaves the reader.
    /// </summary>
    private void BackToChats()
    {
        if (connection is not null && chats is { } open && shown is Gate.Member or Gate.Owner)
        {
            Select(chatsItem);
            Screen.Content = open;
        }
    }

    /// <summary>
    /// Open one of the rail's screens over the chats, or leave the reader where they can try again.
    /// </summary>
    /// <remarks>
    /// <b>A CLICK THAT DOES NOTHING MUST NOT BE THE END OF IT.</b> The rail has already moved to
    /// the item by the time this runs, and <c>NavigationView</c> raises nothing for a click on the
    /// item that is already selected — so a screen that refuses to open, or whose constructor
    /// throws (caught by the App's own handler, which marks it handled), leaves the old content on
    /// screen and every later click on that item doing NOTHING AT ALL. That reads as a dead menu
    /// and cannot be retried. So: the reason is written down, and the selection goes back to the
    /// chats, where the same click can be made again.
    /// </remarks>
    private void OpenOverChats(string what, Func<Connection, UIElement> build)
    {
        if (connection is not { } current || chats is null)
        {
            Diagnostics.Write($"opening {what}: no connection or no chats to open it over");
            BackToChats();
            return;
        }
        // The rail is leaving the chat: what is being recorded stops and waits there as "not sent", and so does a voice note
        // still in review (S4).
        _ = chats.Interrupt(RecordingEnd.LeftChat);
        try
        {
            Screen.Content = build(current);
        }
        catch (Exception e)
        {
            Diagnostics.Write($"opening {what}: {e.GetType().FullName} 0x{e.HResult:X8} {e.StackTrace}");
            BackToChats();
        }
    }

    private void ShowServer(Uri? prefill)
    {
        StopOfflineRetry();
        shown = null;
        Nav.IsPaneVisible = false;
        Screen.Content = new ServerView(services, prefill, UseServerAsync);
    }

    private void Detach()
    {
        StopOfflineRetry();
        if (calls is { } engine)
        {
            // A window leaving its server leaves its call: the far side is told, and the microphone goes out.
            _ = engine.LeaveAsync();
            engine.Detach();
            calls = null;
        }
        callCard.Attach(null, null);
        chats?.Detach(keep: true);
        chats = null;
        shown = null;
        attention?.Dispose();
        attention = null;
        if (connection is { } old)
        {
            old.Session.Changed -= OnSessionChanged;
            if (onCall is not null)
            {
                old.Router.Call -= onCall;
            }
        }
        onCall = null;
        connection = null;
    }

    /// <summary>The chats, with their call buttons wired to this window's calls — and told whether one is on.</summary>
    private ChatsView NewChats(Connection current)
    {
        var view = new ChatsView(services, current);
        // The video-message recorder lies over the rail and the page, and while it does the window under it takes nothing:
        // no pointer, no Tab (S3.3). A share that arrived meanwhile is asked about once it has gone (S4).
        view.UseRecorderHost(RecorderHost, covered => Nav.IsEnabled = !covered, () =>
        {
            if (sharePending)
            {
                ReceiveShared();
            }
        });
        view.CallRequested += (chatId, peerUserId, video) => _ = calls?.PlaceAsync(chatId, peerUserId, video);
        view.ShowCallBusy(calls?.Busy == true);
        return view;
    }

    /// <summary>
    /// A call changed: the card, the chats' buttons — and, for a call ringing while the window is behind others, a
    /// notification that brings it forward, taken away again once the ringing stops.
    /// </summary>
    private void ShowCall(FamilyConnect.App.Logic.CallEngine engine)
    {
        if (engine != calls)
        {
            return;
        }
        callCard.Draw();
        chats?.ShowCallBusy(engine.Busy);
        var call = engine.Call;
        if (toastedCall is { } toasted && (call is null || call.CallId != toasted || call.Stage != FamilyConnect.App.Logic.CallStage.Incoming))
        {
            Toasts.Clear(CallTag(toasted));
            toastedCall = null;
        }
        if (call is { Stage: FamilyConnect.App.Logic.CallStage.Incoming } ringing && toastedCall is null && !services.Foreground && connection is { } current)
        {
            toastedCall = ringing.CallId;
            var say = services.Say;
            var who = current.Chats.Member(ringing.PeerUserId)?.DisplayName is { Length: > 0 } display ? display : say.Get("Someone");
            Toasts.Show(new FamilyConnect.App.Logic.Toast(
                CallTag(ringing.CallId), who, ringing.Video ? say.Get("Incoming video call") : say.Get("Incoming call"), ringing.ChatId));
        }
    }

    private static string CallTag(string callId) => $"call-{callId}";

    /// <summary>Whether there is an icon in the notification area to reach this window from.</summary>
    internal bool HasNotificationAreaIcon => tray is { Shown: true };

    /// <summary>Whether a close — or the shortcut — may leave the window in the notification area rather than quit.</summary>
    private bool CanHideToTray => tray is { Shown: true } && KeepRunningSetting.Enabled;

    /// <summary>
    /// Into the notification area: the window hidden while the app goes on listening, and a recording stopped and kept as
    /// "not sent", as a hidden window records nobody (S4).
    /// </summary>
    private void HideToTray()
    {
        services.WindowAway = true;
        _ = chats?.Interrupt(RecordingEnd.WindowHidden);
        placement.Save();
        AppWindow.Hide();
    }

    /// <summary>
    /// The shortcut (<see cref="GlobalHotKeyRules.Action"/>): from anywhere — the notification area, behind other apps,
    /// minimised — the window in front; pressed while it is already in front, back into the notification area.
    /// </summary>
    private void HotKeyPressed()
    {
        var inFront = AppWindow.IsVisible && !minimised && GlobalHotKey.IsForeground(services.WindowHandle);
        if (GlobalHotKeyRules.Action(inFront, CanHideToTray) == HotKeyAction.Hide)
        {
            HideToTray();
        }
        else
        {
            ShowForQuestion();
        }
    }

    /// <summary>To the front — out of the notification area first, when that is where the window went.</summary>
    internal void BringForward()
    {
        if (!AppWindow.IsVisible)
        {
            AppWindow.Show();
        }
        services.WindowAway = minimised;
        Activate();
    }

    /// <summary>
    /// Files shared into the app (<see cref="ShareInbox"/>): to the front, asked which chat, and staged there. Before there are
    /// chats to choose from — signed out, or still asking the server who is signed in — it waits for them.
    /// </summary>
    internal void ReceiveShared()
    {
        if (ShareInbox.Peek() is null)
        {
            return;
        }
        if (connection is null || chats is null || shown is not (Gate.Member or Gate.Owner) || chats.RecorderOpen)
        {
            sharePending = true;
            return;
        }
        sharePending = false;
        _ = Logged(ReceiveSharedAsync(), "receiving a share");
    }

    /// <summary>
    /// "Send To": every chat a file may land in, in the list's own order — the family first, and never the assistant's chat,
    /// which takes no attachments (ios ShareTargetPicker). Choosing one opens it with the files staged; nothing is sent.
    /// </summary>
    private async Task ReceiveSharedAsync()
    {
        if (choosingShare || connection is not { } current || chats is not { } view || ShareInbox.Peek() is not { } share)
        {
            return;
        }
        choosingShare = true;
        try
        {
            BringForward();
            ShowChats();
            var say = services.Say;
            var rows = new ChatListModel(current.Chats, () => current.Session.State.Me?.Id ?? 0, say)
                .Rows(DateTimeOffset.Now)
                .Where(row => !row.IsAssistant)
                .ToList();
            if (rows.Count == 0)
            {
                ShareInbox.Discard(share.Folder);
                return;
            }
            long? chosen = null;
            ContentDialog? dialog = null;
            var list = new ListView { SelectionMode = ListViewSelectionMode.None, IsItemClickEnabled = true, MaxHeight = 420, MinWidth = 340 };
            foreach (var row in rows)
            {
                var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Padding = new Thickness(0, 6, 0, 6), Tag = row.Chat.Id };
                line.Children.Add(new PersonPicture { Width = 32, Height = 32, DisplayName = row.Title });
                line.Children.Add(new TextBlock { Text = row.Title, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 260 });
                list.Items.Add(line);
            }
            list.ItemClick += (_, e) =>
            {
                if (e.ClickedItem is FrameworkElement { Tag: long id })
                {
                    chosen = id;
                    dialog?.Hide();
                }
            };
            dialog = Dialogs.Create(Content.XamlRoot, say.Get("Send To"), list);
            dialog.CloseButtonText = say.Get("Cancel");
            dialog.DefaultButton = ContentDialogButton.Close;
            await dialog.ShowAsync();
            if (chosen is not { } chatId || chats != view)
            {
                // Sent nowhere: the copies go, as the Mac's Cancel drops its parked files.
                ShareInbox.Discard(share.Folder);
                return;
            }
            var files = new List<Windows.Storage.StorageFile>();
            foreach (var path in share.Files)
            {
                files.Add(await Windows.Storage.StorageFile.GetFileFromPathAsync(path));
            }
            // Staging reads each file into memory as it goes (ComposerStaging), so the copies are not needed afterwards.
            await view.StageSharedAsync(chatId, files);
            ShareInbox.Discard(share.Folder);
        }
        finally
        {
            choosingShare = false;
        }
        // Another share may have arrived while this one was being placed.
        if (!Directory.Exists(share.Folder) && ShareInbox.Peek() is not null)
        {
            DispatcherQueue.TryEnqueue(ReceiveShared);
        }
    }

    /// <summary>The icon's Quit: the one close that really closes.</summary>
    private void Quit()
    {
        quitting = true;
        Close();
    }

    /// <summary>
    /// The title bar's close, Alt+F4, the taskbar's Close window: hidden, still listening — unless the reader turned that
    /// off, or there is no icon to come back from.
    /// </summary>
    /// <remarks>
    /// Either way a recording stops (S4). Hidden, it waits as "not sent" and a note in review stays where it is. A REAL
    /// close takes the app with it, and nothing awaited after the window goes would finish — so the close is held back
    /// while what is being recorded, and any voice note still in review, is kept as "not sent", and then made again.
    /// </remarks>
    private void OnClosing(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowClosingEventArgs args)
    {
        if (!quitting && CanHideToTray)
        {
            args.Cancel = true;
            HideToTray();
            return;
        }
        if (keepingForClose)
        {
            // Already on its way out, once what was recorded is kept: a second click must not cut that short.
            args.Cancel = true;
            return;
        }
        if (!askedOverClip && chats is { HoldsRoundClip: true } recording)
        {
            // Over a video message being recorded or waiting in REVIEW: "Delete video message?" — Keep cancels the close.
            args.Cancel = true;
            _ = AskOverClipAsync(recording);
            return;
        }
        if (!keptForClose && chats is { HoldsRecordings: true })
        {
            args.Cancel = true;
            _ = CloseAfterKeepingAsync();
        }
    }

    /// <summary>
    /// The question over a video message before a real close (S4): Delete closes after all; Keep leaves the window — and the
    /// app — where they were, a Quit from the notification area included.
    /// </summary>
    private async Task AskOverClipAsync(ChatsView view)
    {
        // Asked in this window, so this window comes forward first: a Quit from the notification area over a window hidden
        // there — or a close of a minimised one — would otherwise put the question where nobody can see it, and every
        // later Quit would seem to do nothing. A second Quit while it is up only brings it forward again.
        ShowForQuestion();
        if (askingOverClip)
        {
            return;
        }
        askingOverClip = true;
        var close = false;
        try
        {
            close = await view.AskBeforeClosingAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"asking about a video message before closing: {e.GetType().Name}");
        }
        finally
        {
            askingOverClip = false;
        }
        if (!close)
        {
            quitting = false;
            return;
        }
        askedOverClip = true;
        Close();
    }

    /// <summary>Out of the notification area, up from the taskbar, and in front — for a question that must be seen.</summary>
    private void ShowForQuestion()
    {
        try
        {
            if (AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter
                {
                    State: Microsoft.UI.Windowing.OverlappedPresenterState.Minimized,
                } presenter)
            {
                presenter.Restore();
            }
            BringForward();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"bringing the window forward to ask: {e.GetType().Name}");
        }
    }

    /// <summary>
    /// The real close, once what was recorded is kept — bounded, because a recorder that never answers must not leave a
    /// close button that does nothing.
    /// </summary>
    private async Task CloseAfterKeepingAsync()
    {
        keepingForClose = true;
        try
        {
            if (chats is { } view)
            {
                await Task.WhenAny(view.Interrupt(RecordingEnd.WindowClosed), Task.Delay(TimeSpan.FromSeconds(5)));
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"keeping recordings before closing: {e.GetType().Name}");
        }
        keepingForClose = false;
        keptForClose = true;
        quitting = true;
        Close();
    }

    /// <summary>
    /// Minimised is not running in front: a recording stops and waits as "not sent" (S4) — once, as the window goes down,
    /// not on every change while it is down.
    /// </summary>
    private void OnWindowChanged(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowChangedEventArgs args)
    {
        var down = sender.Presenter is Microsoft.UI.Windowing.OverlappedPresenter
        {
            State: Microsoft.UI.Windowing.OverlappedPresenterState.Minimized,
        };
        if (down && !minimised)
        {
            _ = chats?.Interrupt(RecordingEnd.WindowHidden);
        }
        minimised = down;
        services.WindowAway = down || !sender.IsVisible;
    }

    /// <summary>A step nobody awaits, whose failure is written down rather than lost with its task.</summary>
    private static async Task Logged(Task work, string what)
    {
        try
        {
            await work;
        }
        catch (Exception e)
        {
            Diagnostics.Write($"{what}: {e.GetType().Name} 0x{e.HResult:X8}");
        }
    }

    private void Flush(SendRules.FlushTrigger trigger)
    {
        if (connection is { } current && current.Session.State.CanChat)
        {
            _ = current.Live.FlushAsync(trigger);
        }
    }

    private void OnActivated(object sender, WindowActivatedEventArgs args)
    {
        services.Foreground = args.WindowActivationState != WindowActivationState.Deactivated;
        if (!services.Foreground)
        {
            // Still visible, only not in front: the video recorder's PREVIEW closes, a take goes on (S4).
            chats?.WindowDeactivated();
        }
        if (services.Foreground)
        {
            // Offline at launch: coming back to the window is a moment to look again (#215).
            offlineRetry?.Nudge();
            Flush(SendRules.FlushTrigger.WindowActivated);
            chats?.ReaderReturned();
            (Screen.Content as BoardView)?.ReaderReturned();
            RefreshAttention();
        }
    }

    private void OnClosed(object sender, WindowEventArgs args)
    {
        placement.Save();
        tray?.Dispose();
        hotKey?.Dispose();
        sessionWatch?.Dispose();
        flushTimer.Stop();
        Detach();
        Toasts.Badge(0);
        Toasts.Unregister();
        _ = services.DisposeAsync().AsTask();
    }
}
