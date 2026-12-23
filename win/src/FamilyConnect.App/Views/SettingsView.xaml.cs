using System.Globalization;
using FamilyConnect.App.Logic;
using FamilyConnect.App.Services;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;
using static FamilyConnect.App.Views.Dialogs;

namespace FamilyConnect.App.Views;

/// <summary>
/// Settings: who is signed in, their picture, birthday and password, the family they are in and the
/// way out of it, the family's numbers, notifications, and the account itself — the web client's
/// settings pane, which is the Mac's.
/// </summary>
/// <remarks>
/// <para>
/// <b>LEAVING IS BUILT FROM A FRESH READ, NEVER THE ROSTER HELD.</b> Who inherits, and whether anybody
/// is left to, may have changed since; and a read that FAILED is not a family with nobody left in it —
/// "leaving deletes the family" is said only when the server said so (<see cref="LeaveContext.For"/>).
/// A failed leave does not show the dialog again: what it said was read before the attempt.
/// </para>
/// <para>
/// <b>THE SESSION IS THE STATE.</b> A change that lands (a picture, a birthday) is followed by a
/// <c>GET /me</c>, and the screen redraws from what the session then says rather than from what this
/// screen believes it did.
/// </para>
/// </remarks>
public sealed partial class SettingsView : UserControl
{
    private const string PrivacyUrl = "https://nettrash.me/appstore/familyconnect/privacy.html";
    private const string SupportUrl = "https://nettrash.me/appstore/familyconnect/support.html";

    private static readonly string[] PictureTypes =
        [".jpg", ".jpeg", ".png", ".heic", ".heif", ".bmp", ".gif", ".tif", ".tiff", ".webp"];

    private readonly AppServices services;
    private readonly Connection connection;
    private readonly FamilyModel family;
    private readonly Action<SessionState> onSession;
    private bool pictureBusy;
    private bool leaving;
    private bool drawingSwitch;
    private bool consentBusy;
    private bool lookupsBusy;
    private StartupState? startupState;
    private string pictureShown = string.Empty;

    internal SettingsView(AppServices services, Connection connection, Action close)
    {
        this.services = services;
        this.connection = connection;
        family = new FamilyModel(connection.Api, connection.Chats);
        InitializeComponent();
        var say = services.Say;

        Heading.Text = say.Get("Settings");
        DoneButton.Content = say.Get("Done");
        OwnerText.Text = say.Get("Owner");
        ProfileHeading.Text = say.Get("Profile");
        PhotoLabel.Text = say.Get("Photo");
        RemovePhotoButton.Content = say.Get("Remove Photo");
        BirthdayLabel.Text = say.Get("Birthday");
        FamilyHeading.Text = say.Get("Family");
        FamilyNameLabel.Text = say.Get("Name");
        StatisticsHeading.Text = say.Get("Statistics");
        NotificationsHeading.Text = say.Get("Notifications");
        NotifyTitle.Text = say.Get("Tell me when a message arrives");
        KeepRunningFootnote.Text = say.Get("Family Connect stays in the notification area, so messages and calls still reach you. Quit it from its icon there.");
        StartupTitle.Text = say.Get("Start when I sign in");
        AutomationProperties.SetName(StartupSwitch, StartupTitle.Text);
        PrivacyHeading.Text = say.Get("Privacy");
        ServerHeading.Text = say.Get("Server");
        ServerAddressLabel.Text = say.Get("Address");
        ServerAddressValue.Text = connection.Server.AbsoluteUri;
        LinkPreviewTitle.Text = say.Get("Link Previews");
        LinkPreviewFootnote.Text = say.Get("Shows a preview under links in messages. Building one asks the linked website for its title and image, so that site sees a request from this device.");
        MapPreviewFootnote.Text = say.Get("Shows a map on a shared location. Drawing one asks OpenStreetMap for the map around that place, so OpenStreetMap sees a request from this device. With maps off, a shared location still shows its pin and opens in a map when you click it.");
        PrivacyLink.NavigateUri = new Uri(PrivacyUrl);
        SupportLink.NavigateUri = new Uri(SupportUrl);
        // Rows drawn as a glyph, words and a chevron: the words go on the row's text, and are still the control's name to a
        // screen reader, which would otherwise read a button made of shapes as nothing.
        foreach (var (control, text, words) in new (Control, TextBlock, string)[]
        {
            (PasswordButton, PasswordText, say.Get("Change Password…")),
            (LeaveButton, LeaveText, say.Get("Leave Family")),
            (NewFamilyButton, NewFamilyText, say.Get("New Family…")),
            (JoinAnotherButton, JoinAnotherText, say.Get("Join Another Family…")),
            (StatisticsButton, StatisticsText, say.Get("Statistics…")),
            (PrivacyLink, PrivacyText, say.Get("Privacy Policy")),
            (SupportLink, SupportText, say.Get("Support")),
            (LogOutButton, LogOutText, say.Get("Log Out")),
            (DeleteButton, DeleteText, say.Get("Delete Account…")),
            (NotifySwitch, NotifyTitle, NotifyTitle.Text),
            (KeepRunningSwitch, KeepRunningTitle, say.Get("Keep running when the window is closed")),
            (HotKeySwitch, HotKeyTitle, say.Format("Open with %@", say.Get("Ctrl+Alt+Shift+F"))),
            (LinkPreviewSwitch, LinkPreviewTitle, LinkPreviewTitle.Text),
            (MapPreviewSwitch, MapPreviewTitle, say.Get("Map Previews")),
        })
        {
            text.Text = words;
            AutomationProperties.SetName(control, words);
        }
        // The product's name is the same in every language; the sentence around it is not.
        VersionText.Text = say.Format("Family Connect for Windows %@", AppVersion());

        DoneButton.Click += (_, _) => close();
        PhotoButton.Click += (_, _) => _ = PickPictureAsync();
        RemovePhotoButton.Click += (_, _) => _ = RemovePictureAsync();
        BirthdayButton.Click += (_, _) => _ = BirthdayAsync();
        PasswordButton.Click += (_, _) => _ = ChangePasswordAsync();
        LeaveButton.Click += (_, _) => _ = LeaveAsync();
        NewFamilyButton.Click += (_, _) => _ = FamilyDialogs.NewFamilyAsync(
            XamlRoot, say, new FamilyDoor(connection.Api, connection.Session, say), PaidFamilies.AnotherFamily(connection.Session.State));
        JoinAnotherButton.Click += (_, _) => _ = FamilyDialogs.JoinAnotherFamilyAsync(
            XamlRoot, say, new FamilyDoor(connection.Api, connection.Session, say));
        StatisticsButton.Click += (_, _) => _ = StatisticsAsync();
        AssistantConsentButton.Click += (_, _) => _ = AssistantConsentAsync();
        LookupsButton.Click += (_, _) => _ = LookupsAsync();
        NotifySwitch.Toggled += (_, _) =>
        {
            if (!drawingSwitch && Toasts.Available)
            {
                NotifySetting.Wanted = NotifySwitch.IsOn;
            }
        };
        LinkPreviewSwitch.Toggled += (_, _) =>
        {
            if (!drawingSwitch)
            {
                LinkPreviewSetting.Enabled = LinkPreviewSwitch.IsOn;
            }
        };
        KeepRunningSwitch.Toggled += (_, _) =>
        {
            if (!drawingSwitch)
            {
                KeepRunningSetting.Enabled = KeepRunningSwitch.IsOn;
            }
        };
        HotKeySwitch.Toggled += (_, _) =>
        {
            if (!drawingSwitch)
            {
                HotKeySetting.Enabled = HotKeySwitch.IsOn;
                GlobalHotKey.Current?.Apply(HotKeySwitch.IsOn);
                DrawHotKey();
            }
        };
        StartupSwitch.Toggled += (_, _) =>
        {
            if (!drawingSwitch)
            {
                _ = SetStartupAsync(StartupSwitch.IsOn);
            }
        };
        MapPreviewSwitch.Toggled += (_, _) =>
        {
            if (!drawingSwitch)
            {
                MapPreviewSetting.Enabled = MapPreviewSwitch.IsOn;
            }
        };
        LogOutButton.Click += (_, _) => _ = LogOutAsync();
        DeleteButton.Click += (_, _) => _ = DeleteAccountAsync();

        onSession = _ => DispatcherQueue.TryEnqueue(Draw);
        connection.Session.Changed += onSession;
        Unloaded += (_, _) => connection.Session.Changed -= onSession;
        Draw();
        // Windows owns this answer and reading it is asynchronous, so the row
        // stays collapsed until it arrives — not drawn wrongly and corrected.
        _ = LoadStartupAsync();
    }

    private void Draw()
    {
        var say = services.Say;
        var state = connection.Session.State;
        if (state.Me is not { } me)
        {
            return;
        }
        NameText.Text = me.DisplayName;
        UsernameText.Text = $"@{me.Username}";
        OwnerCapsule.Visibility = state.IsOwner ? Visibility.Visible : Visibility.Collapsed;

        var hasPicture = me.AvatarVersion > 0;
        PhotoButton.Content = hasPicture ? say.Get("Change Photo") : say.Get("Add Photo");
        PhotoButton.IsEnabled = !pictureBusy;
        RemovePhotoButton.Visibility = hasPicture ? Visibility.Visible : Visibility.Collapsed;
        RemovePhotoButton.IsEnabled = !pictureBusy;
        BirthdayValue.Text = BirthdayRules.Text(me.Birthday, say, services.Culture);
        BirthdayButton.Content = me.Birthday is null ? say.Get("Add Birthday…") : say.Get("Change Birthday…");

        FamilySection.Visibility = state.Family is null ? Visibility.Collapsed : Visibility.Visible;
        FamilyNameValue.Text = state.Family?.Name ?? string.Empty;
        LeaveButton.IsEnabled = !leaving;
        // With ONE family and nothing pending nothing else on screen changes — this is the way in to a second.
        NewFamilyButton.Visibility = FamilyRules.OffersNewFamily(state) ? Visibility.Visible : Visibility.Collapsed;
        JoinAnotherButton.Visibility = FamilyRules.OffersJoinAnother(state) ? Visibility.Visible : Visibility.Collapsed;

        drawingSwitch = true;
        NotifySwitch.IsEnabled = Toasts.Available;
        NotifySwitch.IsOn = Toasts.Available && NotifySetting.Wanted;
        LinkPreviewSwitch.IsOn = LinkPreviewSetting.Enabled;
        KeepRunningSwitch.IsOn = KeepRunningSetting.Enabled;
        HotKeySwitch.IsOn = HotKeySetting.Enabled;
        MapPreviewSwitch.IsOn = MapPreviewSetting.Enabled;
        drawingSwitch = false;
        NotifyFootnote.Text = Toasts.Available
            ? say.Get("While this window is not in front, a notification says who wrote — never what they wrote.")
            : say.Get("Windows is not showing notifications for Family Connect. Allow them in Windows Settings, under Notifications.");

        DrawAssistantConsent(state);
        DrawLookups(state);
        DrawStartup();
        DrawHotKey();

        Picture.DisplayName = me.DisplayName;
        _ = ShowPictureAsync(me);
    }

    /// <summary>
    /// The "start when I sign in" row, from whatever Windows last said the
    /// startup task's state is. Nothing yet said means nothing drawn.
    /// </summary>
    /// <remarks>
    /// Three of the five states are not ours to change — the person's own
    /// choice in Task Manager, or policy — so the switch is disabled and the
    /// footnote says where the real switch is, rather than springing back and
    /// looking broken (<see cref="StartupSetting"/> holds that rule, and its
    /// tests). No startup task at all means an unpackaged run: the row is
    /// collapsed rather than drawn dead.
    /// </remarks>
    /// <summary>The shortcut's note: what it does — or, when another app holds the combination, that it does nothing here.</summary>
    private void DrawHotKey()
    {
        var say = services.Say;
        var keys = say.Get("Ctrl+Alt+Shift+F");
        HotKeyFootnote.Text = HotKeySwitch.IsOn && GlobalHotKey.Current is { IsTaken: true }
            ? say.Format("Another app is using %@.", keys)
            : say.Get("Brings Family Connect forward from any app. Press it again to put it back in the notification area.");
    }

    private void DrawStartup()
    {
        if (startupState is not { } state || !StartupSetting.IsOffered(state))
        {
            StartupCard.Visibility = Visibility.Collapsed;
            return;
        }
        var say = services.Say;
        StartupCard.Visibility = Visibility.Visible;
        StartupFootnote.Text = StartupSetting.NoteFor(state) switch
        {
            StartupSetting.Note.BlockedByTaskManager =>
                say.Get("Windows is keeping this off. Turn it back on in Task Manager, under Startup apps."),
            StartupSetting.Note.DecidedByPolicy =>
                say.Get("Your organisation decides whether Family Connect starts when you sign in."),
            _ => say.Get("Family Connect opens in the notification area when you sign in to Windows, so a message or a call reaches you without opening it first."),
        };
        // Drawn, not chosen: writing IsOn raises Toggled, and the handler
        // would ask Windows for the state it has just reported.
        drawingSwitch = true;
        StartupSwitch.IsOn = StartupSetting.IsOn(state);
        StartupSwitch.IsEnabled = StartupSetting.IsChangeable(state);
        drawingSwitch = false;
    }

    private async Task LoadStartupAsync()
    {
        startupState = await StartupLaunch.StateAsync();
        DrawStartup();
    }

    /// <summary>
    /// Ask Windows to change it, then draw what Windows actually did. A
    /// request can be refused — see <see cref="StartupSetting.RequestSucceeded"/>
    /// — and a switch left sitting on "on" after a refusal is the whole
    /// reason this redraws from the answer instead of from the toggle.
    /// </summary>
    private async Task SetStartupAsync(bool wanted)
    {
        StartupSwitch.IsEnabled = false;
        startupState = await StartupLaunch.SetAsync(wanted);
        if (wanted && !StartupSetting.RequestSucceeded(startupState.Value))
        {
            Diagnostics.Write($"the startup task stayed {startupState} after a request to enable it");
        }
        DrawStartup();
    }

    /// <summary>
    /// The assistant question, as this screen shows it (docs/protocol.md, "Consenting to the
    /// assistant"): when they agreed and the way to stop, or what has not been agreed to yet and
    /// the screen that asks.
    /// </summary>
    /// <remarks>
    /// The whole group is COLLAPSED where this server named no processor — there is nothing to
    /// have agreed to, and a row about it would be a setting for a feature that does not exist
    /// here. Stopping is one press and no dialog: agreeing has a screen to read first, and
    /// stopping has nothing to say beyond what it cannot undo, which the footnote already says.
    /// </remarks>
    private void DrawAssistantConsent(SessionState state)
    {
        var say = services.Say;
        var processor = state.Assistant?.Processor;
        if (!AssistantConsent.IsAvailable(processor) || processor is null)
        {
            AssistantHeading.Visibility = Visibility.Collapsed;
            AssistantPanel.Visibility = Visibility.Collapsed;
            return;
        }
        AssistantHeading.Text = say.Get("Assistant");
        AssistantHeading.Visibility = Visibility.Visible;
        AssistantPanel.Visibility = Visibility.Visible;
        var agreed = !string.IsNullOrWhiteSpace(state.AssistantConsentAt);
        if (agreed)
        {
            AssistantConsentTitle.Text = say.Get("Agreed");
            AssistantConsentFootnote.Text = say.Format(
                "What you write to the assistant is sent to %@. Stopping takes effect at once; what has already been sent cannot be taken back.",
                processor);
            AssistantConsentAction.Text = say.Get("Stop Sending My Messages");
        }
        else
        {
            AssistantConsentTitle.Text = say.Get("The Assistant");
            AssistantConsentFootnote.Text = say.Format(
                "Until you agree, nothing you write is sent to %@ and the assistant does not answer you.",
                processor);
            AssistantConsentAction.Text = say.Get("Review and Agree…");
        }
        AutomationProperties.SetName(AssistantConsentButton, AssistantConsentAction.Text);
        AssistantConsentButton.IsEnabled = !consentBusy;
    }

    /// <summary>
    /// Answer the question, or take the answer back. The session is the state: the write is
    /// followed by a <c>GET /me</c>, and the screen redraws from what the server then says.
    /// </summary>
    private async Task AssistantConsentAsync()
    {
        var state = connection.Session.State;
        if (state.Assistant?.Processor is not { } processor || string.IsNullOrWhiteSpace(processor))
        {
            return;
        }
        var agreed = !string.IsNullOrWhiteSpace(state.AssistantConsentAt);
        var answer = ConsentAnswer.NotNow;
        if (!agreed)
        {
            answer = await Dialogs.AssistantConsentAsync(
                XamlRoot, services.Say, processor,
                state.Family?.AiHistory == true, state.Family?.AiVision == true, state.Assistant?.Transcribe == true,
                state.Assistant?.Facts == true, Lookups.Offered(state.Assistant) ? Lookups.Providers(state.Assistant) : null);
            if (answer == ConsentAnswer.NotNow)
            {
                return;
            }
        }
        consentBusy = true;
        Draw();
        // Agreeing is one or two writes (the lookups ride on the assistant); stopping is one, and the server withdraws the
        // lookup consent with it.
        var error = agreed
            ? (await connection.Api.SetAssistantConsent(false)).Error
            : await Lookups.RecordAsync(connection.Api, answer, assistantAgreed: false);
        consentBusy = false;
        // Re-read either way: a first write that landed before a second failed is the truth.
        await connection.Session.RefreshAsync();
        Draw();
        if (error is not null)
        {
            await Dialogs.NoticeAsync(
                XamlRoot, services.Say, services.Say.Get("Couldn't save your answer. Try again."), "the assistant consent's refusal");
        }
    }

    /// <summary>
    /// The member's lookup agreement, as this screen shows it (docs/protocol.md, "Consenting to the assistant", amended
    /// 2026-10-03): the providers named, and the way in or out. COLLAPSED unless <see cref="Lookups.InSettings"/> — a server
    /// that names its providers and a member who has agreed to the assistant, which the lookup consent stands on.
    /// </summary>
    private void DrawLookups(SessionState state)
    {
        var say = services.Say;
        if (!Lookups.InSettings(state) || Lookups.Providers(state.Assistant) is not { } names)
        {
            LookupsHeading.Visibility = Visibility.Collapsed;
            LookupsPanel.Visibility = Visibility.Collapsed;
            return;
        }
        LookupsHeading.Text = say.Get("Looking things up");
        LookupsHeading.Visibility = Visibility.Visible;
        LookupsPanel.Visibility = Visibility.Visible;
        var allowed = Lookups.Allowed(state);
        LookupsTitle.Text = say.Get("Agreed");
        LookupsTitle.Visibility = allowed ? Visibility.Visible : Visibility.Collapsed;
        LookupsFootnote.Text = Lookups.SettingsFootnote(names, allowed, say);
        LookupsAction.Text = allowed ? say.Get("Stop Lookups") : say.Get("Review and Allow Lookups…");
        AutomationProperties.SetName(LookupsButton, LookupsAction.Text);
        LookupsButton.IsEnabled = !lookupsBusy;
    }

    /// <summary>
    /// Allow lookups — after reading the line that names the providers — or stop them, which is one press: what it
    /// cannot undo the footnote already says. The write is followed by a <c>GET /me</c>, and the screen redraws from it.
    /// </summary>
    private async Task LookupsAsync()
    {
        var state = connection.Session.State;
        if (!Lookups.InSettings(state) || Lookups.Providers(state.Assistant) is not { } names)
        {
            return;
        }
        var allowed = Lookups.Allowed(state);
        if (!allowed && !await Dialogs.LookupConsentAsync(XamlRoot, services.Say, names, state.Family?.AiHistory == true))
        {
            return;
        }
        lookupsBusy = true;
        Draw();
        var error = allowed
            ? (await connection.Api.SetAssistantLookupConsent(false)).Error
            : await Lookups.RecordAsync(connection.Api, ConsentAnswer.AgreeWithLookups, assistantAgreed: true);
        lookupsBusy = false;
        await connection.Session.RefreshAsync();
        Draw();
        if (error is not null)
        {
            await Dialogs.NoticeAsync(
                XamlRoot, services.Say, services.Say.Get("Couldn't save your answer. Try again."), "the lookup consent's refusal");
        }
    }

    // ---- the picture ---------------------------------------------------------------------------

    private async Task ShowPictureAsync(UserDto me)
    {
        var key = string.Create(CultureInfo.InvariantCulture, $"{me.Id}-{me.AvatarVersion}");
        if (key == pictureShown)
        {
            return;
        }
        pictureShown = key;
        if (me.AvatarVersion <= 0)
        {
            Picture.ProfilePicture = null;
            return;
        }
        try
        {
            var (bytes, _) = await connection.Avatars.BytesAsync(me.Id, me.AvatarVersion);
            if (bytes is null)
            {
                // Nothing to draw yet: the next redraw asks again.
                pictureShown = string.Empty;
                return;
            }
            if (pictureShown == key)
            {
                Picture.ProfilePicture = await BitmapAsync(bytes);
            }
        }
        catch (Exception e)
        {
            Diagnostics.Write($"drawing the profile picture: {e.GetType().Name}");
            pictureShown = string.Empty;
        }
    }

    private async Task PickPictureAsync()
    {
        if (pictureBusy)
        {
            return;
        }
        var say = services.Say;
        Windows.Storage.StorageFile? file;
        try
        {
            var picker = new FileOpenPicker
            {
                SuggestedStartLocation = PickerLocationId.PicturesLibrary,
                ViewMode = PickerViewMode.Thumbnail,
            };
            foreach (var type in PictureTypes)
            {
                picker.FileTypeFilter.Add(type);
            }
            WinRT.Interop.InitializeWithWindow.Initialize(picker, services.WindowHandle);
            file = await picker.PickSingleFileAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"picking a profile picture: {e.GetType().Name}");
            ShowProblem(PhotoError, say.Get("Something went wrong. Try again."));
            return;
        }
        if (file is null)
        {
            return;
        }
        await PictureWorkAsync(uploading: true, async () =>
        {
            if (await MediaPreparing.AvatarAsync(file) is not { } jpeg)
            {
                return say.Get("Couldn't read that photo.");
            }
            var answer = await connection.Api.PutAvatar(jpeg, AvatarRules.SendAs);
            return answer.Ok ? null : SettingsText.PictureFailure(answer.Error ?? ApiError.Transport("no answer"), true, say);
        });
    }

    private Task RemovePictureAsync() =>
        PictureWorkAsync(uploading: false, async () =>
        {
            var answer = await connection.Api.DeleteAvatar();
            return answer.Ok
                ? null
                : SettingsText.PictureFailure(answer.Error ?? ApiError.Transport("no answer"), false, services.Say);
        });

    /// <summary>One change to the picture at a time; the session is read again after one that landed.</summary>
    private async Task PictureWorkAsync(bool uploading, Func<Task<string?>> work)
    {
        if (pictureBusy)
        {
            return;
        }
        pictureBusy = true;
        PhotoError.Visibility = Visibility.Collapsed;
        Draw();
        try
        {
            if (await work() is { } problem)
            {
                ShowProblem(PhotoError, problem);
                return;
            }
            await connection.Session.RefreshAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"changing the profile picture: {e.GetType().Name}");
            ShowProblem(PhotoError, SettingsText.PictureFailure(ApiError.Transport(e.GetType().Name), uploading, services.Say));
        }
        finally
        {
            pictureBusy = false;
            Draw();
        }
    }

    // ---- birthday and password -----------------------------------------------------------------

    private async Task BirthdayAsync()
    {
        var changed = await Dialogs.BirthdayAsync(
            XamlRoot, services, connection.Session.State.Me?.Birthday, name: null,
            async (month, day) => (await connection.Api.SetMyBirthday(month, day)).Error,
            async () => (await connection.Api.ClearMyBirthday()).Error);
        if (changed)
        {
            await connection.Session.RefreshAsync();
        }
    }

    private async Task ChangePasswordAsync()
    {
        var say = services.Say;
        var current = new PasswordBox { Header = say.Get("Current Password") };
        var fresh = new PasswordBox { Header = say.Get("New Password") };
        var again = new PasswordBox { Header = say.Get("Confirm New Password") };
        var problem = Problem();
        var dialog = Dialogs.Create(XamlRoot, 
            say.Get("Change Password"),
            Column(
                current,
                Footnote(say.Get("Your other devices will be signed out. This one stays signed in.")),
                fresh,
                again,
                problem));
        dialog.PrimaryButtonText = say.Get("Save");
        dialog.CloseButtonText = say.Get("Cancel");
        dialog.IsPrimaryButtonEnabled = false;
        void Enable() => dialog.IsPrimaryButtonEnabled = current.Password.Length > 0 && fresh.Password.Length > 0;
        current.PasswordChanged += (_, _) => Enable();
        fresh.PasswordChanged += (_, _) => Enable();
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            if (SettingsText.PasswordProblem(fresh.Password, again.Password, say) is { } wrong)
            {
                args.Cancel = true;
                ShowProblem(problem, wrong);
                return;
            }
            await SettleAsync(
                args, problem,
                () => connection.Session.ChangePasswordAsync(current.Password, fresh.Password),
                error => SettingsText.PasswordChangeFailure(error, say));
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary)
        {
            return;
        }
        var done = Dialogs.Create(XamlRoot, say.Get("Password changed"), Text(say.Get("Your other devices have been signed out.")));
        done.CloseButtonText = say.Get("OK");
        done.DefaultButton = ContentDialogButton.Close;
        await done.ShowAsync();
    }

    // ---- the family ----------------------------------------------------------------------------

    private async Task LeaveAsync()
    {
        if (leaving)
        {
            return;
        }
        var say = services.Say;
        leaving = true;
        LeaveButton.IsEnabled = false;
        LeaveError.Visibility = Visibility.Collapsed;
        try
        {
            // The family SHOWN is the one left; with several, the dialog names it (docs/protocol.md, "Several families").
            var state = connection.Session.State;
            var leavingFamily = state.CurrentFamilyId;
            var (deletes, successor, error) = await family.LeaveWouldAsync();
            var context = error is null
                ? LeaveContext.For(state.IsOwner, deletes, successor)
                : null;
            if (context is not null && state.AllFamilies.Count > 1)
            {
                context = context with { FamilyName = state.Family?.Name };
            }
            if (context is null)
            {
                ShowProblem(LeaveError, SettingsText.LeaveFailed(say));
                return;
            }
            var dialog = Dialogs.Create(XamlRoot, SettingsText.LeaveTitle(context, say), Text(SettingsText.LeaveMessage(context, say)));
            dialog.PrimaryButtonText = SettingsText.LeaveButton(context, say);
            dialog.CloseButtonText = say.Get("Cancel");
            dialog.DefaultButton = ContentDialogButton.Close;
            if (await dialog.ShowAsync() != ContentDialogResult.Primary)
            {
                return;
            }
            var (chosen, failed) = await family.LeaveAsync(state.NamesFamilies ? leavingFamily : null);
            if (failed is not null)
            {
                ShowProblem(LeaveError, SettingsText.LeaveFailed(say));
                return;
            }
            // Who inherits is named from the roster as it stood BEFORE the gate moves — afterwards there is none to read.
            if (chosen is { } heirId && connection.Chats.Member(heirId)?.DisplayName is { Length: > 0 } heir)
            {
                var (title, message) = SettingsText.OwnershipPassed(heir, say);
                var notice = Dialogs.Create(XamlRoot, title, Text(message));
                notice.CloseButtonText = say.Get("OK");
                notice.DefaultButton = ContentDialogButton.Close;
                await notice.ShowAsync();
            }
            // The gate moves on what `GET /me` now says: no family, and the window follows it — or, with several, the family
            // left goes with its rows and the first that remains is shown.
            await connection.Session.RefreshAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"leaving the family: {e.GetType().Name}");
            ShowProblem(LeaveError, SettingsText.LeaveFailed(say));
        }
        finally
        {
            leaving = false;
            LeaveButton.IsEnabled = true;
        }
    }

    /// <summary>The family's numbers, read afresh on every opening — and the rows never added up into the totals.</summary>
    private async Task StatisticsAsync()
    {
        var say = services.Say;
        var body = new StackPanel { Spacing = 16, MinWidth = 380 };
        var dialog = Dialogs.Create(XamlRoot, 
            say.Get("Statistics"),
            new ScrollViewer { Content = body, MaxHeight = 560, Padding = new Thickness(0, 0, 16, 0) });
        dialog.CloseButtonText = say.Get("Done");
        dialog.DefaultButton = ContentDialogButton.Close;
        _ = LoadStatisticsAsync(body);
        await dialog.ShowAsync();
    }

    private async Task LoadStatisticsAsync(StackPanel body)
    {
        var say = services.Say;
        var culture = services.Culture;
        body.Children.Clear();
        body.Children.Add(new ProgressRing { IsActive = true, HorizontalAlignment = HorizontalAlignment.Center });
        StatsResponse? stats;
        try
        {
            (stats, _) = await family.StatsAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"reading statistics: {e.GetType().Name}");
            stats = null;
        }
        body.Children.Clear();
        if (stats is null)
        {
            body.Children.Add(new TextBlock { Text = say.Get("Couldn't load statistics"), FontWeight = FontWeights.SemiBold });
            body.Children.Add(Footnote(say.Get("Check your connection and try again.")));
            var retry = new Button { Content = say.Get("Retry") };
            retry.Click += (_, _) => _ = LoadStatisticsAsync(body);
            body.Children.Add(retry);
            return;
        }
        string Number(long value) => value.ToString("N0", culture);
        var totals = stats.Totals;
        body.Children.Add(Group(
            say.Get("The family"),
            Row(say.Get("Members"), Number(totals.Members)),
            Row(say.Get("Messages"), Number(totals.Messages)),
            Row(say.Get("Board notes"), Number(totals.BoardNotes))));

        var files = totals.Attachments;
        var sent = Math.Max(0, files?.Bytes ?? 0);
        var rows = new List<UIElement>
        {
            Row(say.Get("Photos"), Number(files?.Photo ?? 0)),
            Row(say.Get("Videos"), Number(files?.Video ?? 0)),
            Row(say.Get("Audio"), Number(files?.Audio ?? 0)),
            Row(say.Get("Files"), Number(files?.File ?? 0)),
            Row(say.Get("Locations"), Number(files?.Location ?? 0)),
            Row(say.Get("Sent"), MediaText.DisplaySize(sent, say, culture)),
        };
        if (files?.StoredBytes is { } stored)
        {
            rows.Add(Row(say.Get("On disk"), MediaText.DisplaySize(Math.Max(0, stored), say, culture)));
        }
        if (SettingsText.Saved(files) is { } saved)
        {
            rows.Add(Footnote(say.Format("%@ saved by storing one copy of identical files.", MediaText.DisplaySize(saved, say, culture))));
        }
        body.Children.Add(Group(say.Get("Attachments"), [.. rows]));

        if (totals.Ai is { } ai && SettingsText.AssistantUsed(ai))
        {
            var assistant = new List<UIElement>
            {
                Row(say.Get("Questions"), Number(ai.Questions)),
                Row(say.Get("Tokens"), Number(ai.PromptTokens + ai.CompletionTokens)),
            };
            if (ai.Images > 0)
            {
                assistant.Add(Row(say.Get("Pictures"), Number(ai.Images)));
            }
            if (ai.Transcripts > 0)
            {
                // Billed by the length of the sound, not by tokens: the count and the time, both.
                assistant.Add(Row(say.Get("Recordings as text"), Number(ai.Transcripts)));
                assistant.Add(Row(say.Get("Recording time"), CallRecordText.Duration(Math.Max(0, ai.TranscriptDurationMs) / 1000)));
            }
            if (ai.Searches > 0)
            {
                // The paid web searches, the number that maps to the operator's per-search bill (docs/protocol.md,
                // "Family statistics", amended 2026-10-03). Absent on an older server, which reads as none.
                assistant.Add(Row(say.Get("Web searches"), Number(ai.Searches)));
            }
            body.Children.Add(Group(say.Get("Assistant"), [.. assistant]));
        }

        // A PAID family's allowance (docs/protocol.md, "Family statistics", amended 2026-10-30): a row per limit the operator
        // has on, and when the monthly ones renew. Nothing for a free family.
        if (PaidFamilies.Allowance(stats.Allowance, say, culture, DateTimeOffset.UtcNow) is { } allowance)
        {
            var limits = new List<UIElement>(allowance.Rows.Select(row => Row(row.Label, row.Value)));
            if (allowance.Renews is { } renews)
            {
                limits.Add(Footnote(renews));
            }
            body.Children.Add(Group(allowance.Title, [.. limits]));
        }

        var who = new List<UIElement>();
        foreach (var member in stats.Members ?? [])
        {
            var words = new StackPanel();
            words.Children.Add(new TextBlock { Text = member.DisplayName, FontWeight = FontWeights.SemiBold });
            words.Children.Add(Footnote(SettingsText.MemberLine(member, say, culture)));
            who.Add(Row(words, Number(member.Messages)));
        }
        body.Children.Add(Group(say.Get("Who sends what"), [.. who]));
    }

    // ---- the account ---------------------------------------------------------------------------

    private async Task LogOutAsync()
    {
        var say = services.Say;
        var message = say.Get("Messages stay on the family server; this device forgets its session.");
        if (connection.Outbox.All().Any())
        {
            // Two sentences, each its own key: the second is only ever added to the first.
            message = $"{message} {say.Get("What hasn't been sent yet is lost.")}";
        }
        var dialog = Dialogs.Create(XamlRoot, say.Get("Log Out?"), Text(message));
        dialog.PrimaryButtonText = say.Get("Log Out");
        dialog.CloseButtonText = say.Get("Cancel");
        dialog.DefaultButton = ContentDialogButton.Close;
        if (await dialog.ShowAsync() == ContentDialogResult.Primary)
        {
            await connection.Session.SignOutAsync();
        }
    }

    /// <summary>
    /// Deleting the account: what happens, said before it does; the password, because being signed
    /// in is not proof; and one last question. Cancelling that question goes back to the form.
    /// </summary>
    private async Task DeleteAccountAsync()
    {
        var say = services.Say;
        var password = new PasswordBox { Header = say.Get("Password") };
        var problem = Problem();
        var content = new StackPanel { Spacing = 8, MaxWidth = 480 };
        content.Children.Add(new TextBlock { Text = say.Get("What happens"), FontWeight = FontWeights.SemiBold });
        var consequences = new List<string>
        {
            say.Get("Your account, password, profile picture and birthday are deleted, and every device you are signed in on is signed out."),
            say.Get("Your direct chats are deleted — for the other person too. So is your private chat with the assistant."),
            say.Get("Your messages in the family chat, your board notes and your reactions stay. They are shown from then on as “Deleted account”."),
        };
        if (connection.Session.State.IsOwner)
        {
            consequences.Add(say.Get("You own this family: ownership passes to the longest-standing remaining member. If you are its last member, the family is deleted with you — its chat, its board and its invite code."));
        }
        foreach (var consequence in consequences)
        {
            content.Children.Add(Text($"• {consequence}"));
        }
        content.Children.Add(Footnote(say.Get("There is no grace period and no way to cancel afterwards.")));
        content.Children.Add(password);
        content.Children.Add(Footnote(say.Get("Type your password to confirm it is you. Being signed in is not proof.")));
        content.Children.Add(problem);

        var dialog = Dialogs.Create(XamlRoot, say.Get("Delete Account"), new ScrollViewer { Content = content, MaxHeight = 560 });
        dialog.PrimaryButtonText = say.Get("Delete");
        dialog.CloseButtonText = say.Get("Cancel");
        dialog.DefaultButton = ContentDialogButton.Close;
        dialog.IsPrimaryButtonEnabled = false;
        password.PasswordChanged += (_, _) => dialog.IsPrimaryButtonEnabled = password.Password.Length > 0;

        while (await dialog.ShowAsync() == ContentDialogResult.Primary)
        {
            var sure = Dialogs.Create(XamlRoot, say.Get("Delete your account?"), Text(say.Get("This happens immediately and cannot be undone.")));
            sure.PrimaryButtonText = say.Get("Delete Account");
            sure.CloseButtonText = say.Get("Cancel");
            sure.DefaultButton = ContentDialogButton.Close;
            if (await sure.ShowAsync() != ContentDialogResult.Primary)
            {
                continue;
            }
            ApiError? error;
            try
            {
                error = await connection.Session.DeleteAccountAsync(password.Password);
            }
            catch (Exception e)
            {
                Diagnostics.Write($"deleting the account: {e.GetType().Name}");
                error = ApiError.Transport(e.GetType().Name);
            }
            if (error is null)
            {
                // The session has ended, and the window has already moved to the sign-in screen.
                return;
            }
            ShowProblem(problem, SettingsText.DeleteFailure(error, say));
        }
    }

    /// <summary>The package's version, or the assembly's when the app runs unpackaged.</summary>
    /// <summary>
    /// "1.1 (437)", or "1.1" for a build nobody stamped — the shape and the rule live in
    /// <see cref="AppVersionText"/>, with the reasons and the tests.
    /// </summary>
    /// <remarks>
    /// The package's own identity first, because that is what Windows installed and what Partner
    /// Center shows; the assembly version is the fallback for an unpackaged run, where
    /// <c>Package.Current</c> throws.
    /// </remarks>
    private static string AppVersion()
    {
        try
        {
            var version = Windows.ApplicationModel.Package.Current.Id.Version;
            return AppVersionText.For(version.Major, version.Minor, version.Build);
        }
        catch (Exception)
        {
            var assembly = typeof(SettingsView).Assembly.GetName().Version;
            return assembly is null
                ? "1.4"
                : AppVersionText.For(assembly.Major, assembly.Minor, assembly.Build);
        }
    }
}
