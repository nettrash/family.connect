using FamilyConnect.App.Logic;
using FamilyConnect.App.Services;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;

namespace FamilyConnect.App.Views;

/// <summary>
/// The pieces the settings and family screens are built from, and the dialogs both of them open —
/// a birthday, a password reset, a report, a yes-or-no.
/// </summary>
internal static class Dialogs
{
    public static ContentDialog Create(XamlRoot root, string title, object content)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = root,
            Title = title,
            Content = content,
            DefaultButton = ContentDialogButton.Primary,
        };
        if (Application.Current.Resources.TryGetValue("DefaultContentDialogStyle", out var style) && style is Style styled)
        {
            dialog.Style = styled;
        }
        return dialog;
    }

    /// <summary>
    /// A dialog button that does something: the dialog waits for it, and stays open to say why when
    /// it failed.
    /// </summary>
    public static async Task SettleAsync(
        ContentDialogButtonClickEventArgs args, TextBlock problem, Func<Task<ApiError?>> act, Func<ApiError, string> sentence)
    {
        var deferral = args.GetDeferral();
        try
        {
            ApiError? error;
            try
            {
                error = await act();
            }
            catch (Exception e)
            {
                Diagnostics.Write($"a dialog's action: {e.GetType().Name}");
                error = ApiError.Transport(e.GetType().Name);
            }
            if (error is not null)
            {
                args.Cancel = true;
                ShowProblem(problem, sentence(error));
            }
        }
        finally
        {
            deferral.Complete();
        }
    }

    /// <summary>Asked first: a title, perhaps a sentence, and the one button that does it. Cancel is the default.</summary>
    public static async Task<bool> ConfirmAsync(XamlRoot root, IStringCatalog say, string title, string? message, string confirm)
    {
        var dialog = Create(root, title, message is null ? string.Empty : Text(message));
        dialog.PrimaryButtonText = confirm;
        dialog.CloseButtonText = say.Get("Cancel");
        dialog.DefaultButton = ContentDialogButton.Close;
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    /// <summary>
    /// Told, with OK alone (#215): a failure has nothing to cancel, and a Cancel default made it read like a question.
    /// Another dialog already open is written down rather than thrown — the sentence is not worth a crash.
    /// </summary>
    public static async Task NoticeAsync(XamlRoot root, IStringCatalog say, string title, string what)
    {
        var dialog = Create(root, title, string.Empty);
        dialog.CloseButtonText = say.Get("OK");
        dialog.DefaultButton = ContentDialogButton.Close;
        try
        {
            await dialog.ShowAsync();
        }
        catch (Exception e)
        {
            Diagnostics.Write($"{what}: {e.GetType().Name}");
        }
    }

    /// <summary>
    /// The question before a recording of ten seconds or more is deleted (docs/audio-video-messages-2026-10-04.md, S2.5,
    /// S2.8): "Delete this recording?" [Delete] [Keep]. Keep is the default, so a reflex Enter keeps what cannot be
    /// recorded again. Handed back unshown, so whoever asks can take the question away again when something else ends it.
    /// </summary>
    public static ContentDialog DeleteRecording(XamlRoot root, IStringCatalog say)
    {
        var dialog = Create(root, say.Get("Delete this recording?"), string.Empty);
        dialog.PrimaryButtonText = say.Get("Delete");
        dialog.CloseButtonText = say.Get("Keep");
        dialog.DefaultButton = ContentDialogButton.Close;
        return dialog;
    }

    /// <summary>
    /// A birthday: a month and a day, no year. <paramref name="name"/> is null for the reader's own and
    /// names the member for an owner setting somebody else's. Answers whether anything changed.
    /// </summary>
    public static async Task<bool> BirthdayAsync(
        XamlRoot root,
        AppServices services,
        BirthdayDto? held,
        string? name,
        Func<int, int, Task<ApiError?>> save,
        Func<Task<ApiError?>> clear)
    {
        var say = services.Say;
        var (month, day) = BirthdayRules.Start(held);
        var months = new ComboBox { Header = say.Get("Month"), MinWidth = 180 };
        for (var value = 1; value <= 12; value++)
        {
            months.Items.Add(BirthdayRules.MonthName(value, services.Culture));
        }
        months.SelectedIndex = month - 1;
        var days = new ComboBox { Header = say.Get("Day"), MinWidth = 100 };
        void FillDays(int wanted)
        {
            days.Items.Clear();
            for (var value = 1; value <= BirthdayRules.DaysIn(months.SelectedIndex + 1); value++)
            {
                days.Items.Add(value.ToString(services.Culture));
            }
            // The 31st of a month with 30 is the 30th.
            days.SelectedIndex = Math.Clamp(wanted, 1, days.Items.Count) - 1;
        }
        FillDays(day);
        months.SelectionChanged += (_, _) => FillDays(days.SelectedIndex + 1);

        var fields = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        fields.Children.Add(months);
        fields.Children.Add(days);
        var problem = Problem();
        var dialog = Create(
            root,
            name is null ? say.Get("Birthday") : say.Format("Birthday for %@", name),
            Column(
                fields,
                Footnote(name is null
                    ? say.Get("A day and a month, with no year — so being wished a happy birthday never means publishing your age.")
                    : say.Get("A day and a month, with no year. Everyone in the family sees it.")),
                problem));
        dialog.PrimaryButtonText = say.Get("Save");
        dialog.CloseButtonText = say.Get("Cancel");
        if (held is not null)
        {
            dialog.SecondaryButtonText = say.Get("Remove Birthday");
        }
        dialog.PrimaryButtonClick += async (_, args) => await SettleAsync(
            args, problem,
            () => save(months.SelectedIndex + 1, days.SelectedIndex + 1),
            error => SettingsText.BirthdayFailure(error, say));
        dialog.SecondaryButtonClick += async (_, args) => await SettleAsync(
            args, problem, clear, error => SettingsText.BirthdayFailure(error, say));
        return await dialog.ShowAsync() is ContentDialogResult.Primary or ContentDialogResult.Secondary;
    }

    /// <summary>
    /// The owner's reset. The member is signed out everywhere and needs this password to come back,
    /// and the server has no way to send it to them — so the owner is told to, somewhere safe.
    /// </summary>
    /// <param name="cap">The account's family cap, for the several-families refusals (<see cref="FamilySentences"/>).</param>
    public static async Task ResetPasswordAsync(
        XamlRoot root, IStringCatalog say, string name, Func<string, Task<ApiError?>> reset, int cap = 1)
    {
        var fresh = new PasswordBox { Header = say.Get("New Password") };
        var again = new PasswordBox { Header = say.Get("Confirm New Password") };
        var problem = Problem();
        var dialog = Create(
            root,
            say.Get("Reset Password"),
            Column(
                Text(say.Format("New password for %@", name)),
                fresh,
                again,
                Footnote(say.Format(
                    "%@ will be signed out on every device and will need this password to sign back in. Tell it to them somewhere safe — the server has no way to email it.",
                    name)),
                problem));
        dialog.PrimaryButtonText = say.Get("Reset");
        dialog.CloseButtonText = say.Get("Cancel");
        dialog.DefaultButton = ContentDialogButton.Close;
        dialog.IsPrimaryButtonEnabled = false;
        fresh.PasswordChanged += (_, _) => dialog.IsPrimaryButtonEnabled = fresh.Password.Length > 0;
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            if (SettingsText.PasswordProblem(fresh.Password, again.Password, say) is { } wrong)
            {
                args.Cancel = true;
                ShowProblem(problem, wrong);
                return;
            }
            // `member_in_other_families` is said in its own words: only the member can change it, and why
            // (docs/protocol.md, "Several families", D7).
            await SettleAsync(
                args, problem, () => reset(fresh.Password),
                error => FamilySentences.For(error, cap, say) ?? say.Get("Couldn't reset that password. Try again."));
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary)
        {
            return;
        }
        var done = Create(root, say.Get("Password reset"), Text(say.Format("%@ has been signed out everywhere.", name)));
        done.CloseButtonText = say.Get("OK");
        done.DefaultButton = ContentDialogButton.Close;
        await done.ShowAsync();
    }

    /// <summary>
    /// Reporting a member, or one of their messages: the four reasons, the disclosure, and — where
    /// the operator published one — the contact for when the problem is the owner, shown verbatim.
    /// Answers the reason chosen, or null.
    /// </summary>
    public static async Task<string?> ReportAsync(XamlRoot root, IStringCatalog say, string name, bool aboutMessage, string? supportContact)
    {
        var reasons = new RadioButtons { Header = say.Format("Why are you reporting %@?", name) };
        foreach (var (code, key) in FamilyText.Reasons)
        {
            reasons.Items.Add(new RadioButton { Content = say.Get(key), Tag = code });
            if (code == FamilyText.FirstReason)
            {
                reasons.SelectedIndex = reasons.Items.Count - 1;
            }
        }
        var content = Column(reasons, Footnote(FamilyText.ReportDisclosure(aboutMessage, say)));
        if (!string.IsNullOrEmpty(supportContact))
        {
            content.Children.Add(new TextBlock { Text = say.Get("If the problem is the owner"), FontWeight = FontWeights.SemiBold });
            // Verbatim, and never made a link: an address, a URL or a whole sentence all read as sent.
            content.Children.Add(new TextBlock { Text = supportContact, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            content.Children.Add(Footnote(say.Get("This server's operator published this contact.")));
        }
        var dialog = Create(root, say.Get("Report"), content);
        dialog.PrimaryButtonText = say.Get("Report");
        dialog.CloseButtonText = say.Get("Cancel");
        return await dialog.ShowAsync() == ContentDialogResult.Primary && reasons.SelectedItem is RadioButton { Tag: string chosen }
            ? chosen
            : null;
    }

    /// <summary>
    /// Reporting an ASSISTANT reply: the same four reasons, an optional note, and a different
    /// disclosure — the people who run the server read this one, never the family owner
    /// (docs/protocol.md, "Reporting the assistant"). Answers the reason and the note, or null if
    /// the reader changed their mind.
    /// </summary>
    public static async Task<(string Reason, string? Note)?> ReportAssistantAsync(
        XamlRoot root, IStringCatalog say, string? supportContact)
    {
        var reasons = new RadioButtons { Header = say.Get("What was wrong with this reply?") };
        foreach (var (code, key) in FamilyText.Reasons)
        {
            reasons.Items.Add(new RadioButton { Content = say.Get(key), Tag = code });
            if (code == FamilyText.FirstReason)
            {
                reasons.SelectedIndex = reasons.Items.Count - 1;
            }
        }
        // Free text, which a member report does not have: the reader here is one operator rather
        // than a nine-language owner, and "it invented a person" is not any of four words. The cap
        // is the server's (1,000 characters), enforced here so nobody types past it and is refused.
        var note = new TextBox
        {
            PlaceholderText = say.Get("Say something about it (optional)"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MaxLength = 1000,
            Height = 92,
        };
        // Sentences, so capital letters at their starts (issue #97), and emoji as you type (#101).
        CapitalLetters.Attach(note);
        var content = Column(reasons, note, Footnote(FamilyText.AssistantReportDisclosure(say)));
        if (!string.IsNullOrEmpty(supportContact))
        {
            content.Children.Add(new TextBlock { Text = supportContact, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            content.Children.Add(Footnote(say.Get("This server's operator published this contact.")));
        }
        var dialog = Create(root, say.Get("Report This Reply"), content);
        dialog.PrimaryButtonText = say.Get("Report");
        dialog.CloseButtonText = say.Get("Cancel");
        return await dialog.ShowAsync() == ContentDialogResult.Primary
            && reasons.SelectedItem is RadioButton { Tag: string chosen }
            ? (chosen, string.IsNullOrWhiteSpace(note.Text) ? null : note.Text.Trim())
            : null;
    }

    /// <summary>
    /// Adding a sticker: the few words it may be given, for a screen reader (docs/protocol.md, "label"). OPTIONAL —
    /// Add with the box empty adds it with none — and fixed once the item is added, which is why it is asked here.
    /// Answers whether to add, and the label as it will be sent.
    /// </summary>
    /// <remarks>
    /// AN OVER-LONG LABEL IS REFUSED HERE, IN WORDS, with the dialog still open and nothing sent: 64 characters,
    /// counted the way the server counts them (<see cref="PackLabel"/>). The box's own MaxLength is not used for
    /// this — it counts UTF-16 units, and would stop thirty-three emoji that the server takes.
    /// </remarks>
    /// <param name="name">Which picture this is, when several were chosen at once: the file's name.</param>
    public static async Task<(bool Add, string? Label)> StickerLabelAsync(XamlRoot root, IStringCatalog say, string? name = null)
    {
        var box = new TextBox { Header = say.Get("Label (optional)") };
        var problem = Problem();
        var content = Column();
        if (!string.IsNullOrWhiteSpace(name))
        {
            content.Children.Add(Secondary(name));
        }
        content.Children.Add(box);
        content.Children.Add(Footnote(say.Get("A few words for a screen reader. They are never drawn over the picture.")));
        content.Children.Add(problem);
        var dialog = Create(root, say.Get("Add a Sticker"), content);
        dialog.PrimaryButtonText = say.Get("Add");
        dialog.CloseButtonText = say.Get("Cancel");
        void Judge()
        {
            var tooLong = PackLabel.TooLong(box.Text);
            dialog.IsPrimaryButtonEnabled = !tooLong;
            if (tooLong)
            {
                ShowProblem(problem, PackText.LabelTooLong(say));
            }
            else
            {
                problem.Visibility = Visibility.Collapsed;
            }
        }
        box.TextChanged += (_, _) => Judge();
        dialog.PrimaryButtonClick += (_, args) =>
        {
            // Enter in the box presses this whether or not the button is enabled.
            if (PackLabel.TooLong(box.Text))
            {
                args.Cancel = true;
                Judge();
            }
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary
            ? (true, PackLabel.Clean(box.Text))
            : (false, null);
    }

    /// <summary>
    /// The assistant question, asked once before anything a member writes goes to the model
    /// (docs/protocol.md, "Consenting to the assistant"). Answers what they agreed to.
    /// </summary>
    /// <remarks>
    /// Everything they need is ON THIS DIALOG and not only behind the policy link: who receives
    /// the words, what travels with them, where the answer lands, and that stopping later cannot
    /// recall what has already gone. The two family-chat lines follow the owner's own switches,
    /// because a screen promising the wrong one would be asking permission for something that
    /// does not happen.
    /// <para>
    /// Where the server can look things up (<paramref name="lookups"/>, as <see cref="Lookups.Providers"/> reads it), the
    /// screen says so in one more line naming the providers, and the yes splits in two — "Agree With Lookups" and "Agree
    /// Without Lookups" — so the second consent is asked on the same screen and never assumed (docs/protocol.md,
    /// "Looking things up").
    /// </para>
    /// </remarks>
    public static async Task<ConsentAnswer> AssistantConsentAsync(
        XamlRoot root, IStringCatalog say, string processor, bool familyHistory, bool familyVision, bool transcribe = false,
        bool facts = false, IReadOnlyList<string>? lookups = null)
    {
        var offered = lookups is { Count: > 0 };
        var content = AssistantConsentContent(say, processor, familyHistory, familyVision, transcribe, facts, lookups);
        var dialog = Create(root, say.Get("The Assistant"), content);
        dialog.PrimaryButtonText = offered ? say.Get("Agree With Lookups") : say.Get("I Agree");
        if (offered)
        {
            dialog.SecondaryButtonText = say.Get("Agree Without Lookups");
        }
        dialog.CloseButtonText = say.Get("Not Now");
        dialog.DefaultButton = ContentDialogButton.Close;
        var pressed = await dialog.ShowAsync();
        return Lookups.AnswerFor(pressed == ContentDialogResult.Primary, pressed == ContentDialogResult.Secondary, offered);
    }

    /// <summary>
    /// The lookup question alone, for a member who has ALREADY agreed to the assistant (Settings' "Review and Allow
    /// Lookups…"): the line naming the providers and the way back out, under "Looking things up". Answers whether they
    /// agreed.
    /// </summary>
    public static async Task<bool> LookupConsentAsync(
        XamlRoot root, IStringCatalog say, IReadOnlyList<string> lookups, bool familyHistory)
    {
        var content = Column();
        foreach (var line in Lookups.Disclosure(lookups, familyHistory, say))
        {
            content.Children.Add(Text(line));
        }
        content.Children.Add(PolicyLink(say));
        var dialog = Create(root, say.Get("Looking things up"), content);
        dialog.PrimaryButtonText = say.Get("I Agree");
        dialog.CloseButtonText = say.Get("Not Now");
        dialog.DefaultButton = ContentDialogButton.Close;
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    /// <summary>
    /// The same question, asked from INSIDE a dialog — the board's note sheet, whose "Draw a Backdrop" sends the event's
    /// title to the model (docs/protocol.md, "Consenting to the assistant", amended 2026-09-30). A flyout over the
    /// sheet and not a second dialog, because two cannot be open at once; everything on it is what
    /// <see cref="AssistantConsentAsync"/> shows, built by the same method, with the same answers. Dismissing it
    /// is Not Now.
    /// </summary>
    public static Task<ConsentAnswer> AssistantConsentOverAsync(
        FrameworkElement anchor, IStringCatalog say, string processor, bool familyHistory, bool familyVision,
        bool transcribe = false, bool facts = false, IReadOnlyList<string>? lookups = null)
    {
        var offered = lookups is { Count: > 0 };
        var answered = new TaskCompletionSource<ConsentAnswer>();
        var content = AssistantConsentContent(say, processor, familyHistory, familyVision, transcribe, facts, lookups);
        content.Children.Insert(0, new TextBlock
        {
            Text = say.Get("The Assistant"),
            FontSize = 20,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
        });
        var agree = new Button { Content = offered ? say.Get("Agree With Lookups") : say.Get("I Agree") };
        // Looked up rather than assumed, and applied only to what it styles: a style applied by key is not type-checked.
        if (Application.Current?.Resources is { } resources
            && resources.TryGetValue("AccentButtonStyle", out var accent)
            && accent is Style style
            && style.TargetType is { } target
            && target.IsAssignableFrom(typeof(Button)))
        {
            agree.Style = style;
        }
        var without = offered ? new Button { Content = say.Get("Agree Without Lookups") } : null;
        var notNow = new Button { Content = say.Get("Not Now") };
        var buttons = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        buttons.Children.Add(agree);
        if (without is not null)
        {
            buttons.Children.Add(without);
        }
        buttons.Children.Add(notNow);
        content.Children.Add(buttons);
        var presenter = new Style(typeof(FlyoutPresenter));
        presenter.Setters.Add(new Setter(FrameworkElement.MaxWidthProperty, 560.0));
        var flyout = new Flyout
        {
            Content = content,
            FlyoutPresenterStyle = presenter,
            Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Full,
        };
        agree.Click += (_, _) =>
        {
            answered.TrySetResult(Lookups.AnswerFor(first: true, second: false, offered));
            flyout.Hide();
        };
        if (without is not null)
        {
            without.Click += (_, _) =>
            {
                answered.TrySetResult(Lookups.AnswerFor(first: false, second: true, offered));
                flyout.Hide();
            };
        }
        notNow.Click += (_, _) => flyout.Hide();
        flyout.Closed += (_, _) => answered.TrySetResult(ConsentAnswer.NotNow);
        flyout.ShowAt(anchor);
        return answered.Task;
    }

    /// <summary>What the assistant question says, wherever it is asked: every line of it, and the policy.</summary>
    /// <remarks>
    /// <paramref name="transcribe"/> is the server's <c>assistant.transcribe</c>: where a member can ask for a recording's
    /// text, the screen says in a line of its own that its sound goes to the processor. <paramref name="facts"/> (the
    /// server's <c>assistant.facts</c>) adds the line saying the family's saved facts go too (#262).
    /// <paramref name="lookups"/> adds the line naming the lookup providers.
    /// </remarks>
    private static StackPanel AssistantConsentContent(
        IStringCatalog say, string processor, bool familyHistory, bool familyVision, bool transcribe, bool facts,
        IReadOnlyList<string>? lookups)
    {
        var content = Column(new TextBlock
        {
            Text = say.Get("Before the assistant answers"),
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            TextWrapping = TextWrapping.Wrap,
        });
        foreach (var line in AssistantConsent.Disclosure(processor, familyHistory, familyVision, say, transcribe, facts, lookups))
        {
            content.Children.Add(Text(line));
        }

        // The policy is still linked, because the guideline asks for both: the disclosure where
        // the answer is given, and a policy that holds the same promises.
        content.Children.Add(PolicyLink(say));
        return content;
    }

    private static HyperlinkButton PolicyLink(IStringCatalog say) => new()
    {
        Content = say.Get("Privacy Policy"),
        NavigateUri = new Uri("https://nettrash.me/appstore/familyconnect/privacy.html"),
    };

    public static StackPanel Column(params UIElement[] children)
    {
        var column = new StackPanel { Spacing = 12, MinWidth = 320 };
        foreach (var child in children)
        {
            column.Children.Add(child);
        }
        return column;
    }

    public static StackPanel Group(string title, params UIElement[] rows)
    {
        var group = new StackPanel { Spacing = 6 };
        group.Children.Add(new TextBlock
        {
            Text = title,
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
        });
        foreach (var row in rows)
        {
            group.Children.Add(row);
        }
        return group;
    }

    public static Grid Row(string label, string value) => Row(new TextBlock { Text = label, TextWrapping = TextWrapping.Wrap }, value);

    public static Grid Row(FrameworkElement label, string value)
    {
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(label);
        var number = new TextBlock { Text = value, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(number, 1);
        row.Children.Add(number);
        return row;
    }

    public static TextBlock Text(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap };

    public static TextBlock Secondary(string text) => new()
    {
        Text = text,
        TextWrapping = TextWrapping.Wrap,
        Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
    };

    public static TextBlock Footnote(string text) => new()
    {
        Text = text,
        TextWrapping = TextWrapping.Wrap,
        Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
        Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
    };

    public static Border Capsule(string text) => new()
    {
        Child = new TextBlock
        {
            Text = text,
            FontSize = 12,
            Foreground = (Brush)Application.Current.Resources["TextOnAccentFillColorPrimaryBrush"],
        },
        CornerRadius = new CornerRadius(8),
        Padding = new Thickness(8, 1, 8, 1),
        VerticalAlignment = VerticalAlignment.Center,
        Background = (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"],
    };

    public static TextBlock Problem() => new()
    {
        TextWrapping = TextWrapping.Wrap,
        Visibility = Visibility.Collapsed,
        Foreground = (Brush)Application.Current.Resources["SystemFillColorCriticalBrush"],
    };

    public static void ShowProblem(TextBlock problem, string sentence)
    {
        problem.Text = sentence;
        problem.Visibility = Visibility.Visible;
    }

    public static async Task<BitmapImage> BitmapAsync(byte[] bytes)
    {
        using var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream))
        {
            writer.WriteBytes(bytes);
            await writer.StoreAsync();
            writer.DetachStream();
        }
        stream.Seek(0);
        var bitmap = new BitmapImage();
        await bitmap.SetSourceAsync(stream);
        return bitmap;
    }
}
