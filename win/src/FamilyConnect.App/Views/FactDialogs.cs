using System.Globalization;
using FamilyConnect.App.Logic;
using FamilyConnect.App.Services;
using FamilyConnect.Core;
using FamilyConnect.Core.Protocol;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static FamilyConnect.App.Views.Dialogs;

namespace FamilyConnect.App.Views;

/// <summary>
/// Adding one of the family's facts (docs/protocol.md, "The family's own assistant") — from the Family Facts card and from
/// a message's menu alike, so the two cannot differ: the Add dialog, and the consent question where it is needed, in
/// <see cref="FactAdding"/>'s order.
/// </summary>
internal static class FactDialogs
{
    /// <summary>
    /// One Add, start to end: the dialog, the consent question for a member who has not agreed, the request, and Add again
    /// with the words kept and the reason under them for whatever did not save. Answers the fact the server kept.
    /// </summary>
    /// <param name="root">Where the dialogs open.</param>
    /// <param name="services">The reader's language.</param>
    /// <param name="connection">The session and the server.</param>
    /// <param name="start">Empty, or a message's words (<see cref="FamilyFacts.Prefill"/>).</param>
    /// <param name="answered">Called after a consent answer was recorded — for a screen that draws the member's consent.</param>
    public static async Task<AssistantFactDto?> AddAsync(
        XamlRoot root, AppServices services, Connection connection, FactPrefill start, Action? answered = null)
    {
        var say = services.Say;
        var facts = new FactsModel(connection.Api);
        // Why the last consent question saved nothing — said under the field when Add opens again, never swallowed.
        string? agreeProblem = null;
        return await FactAdding.RunAsync(
            start,
            draft =>
            {
                var shown = agreeProblem is { } problem ? draft with { Problem = problem } : draft;
                agreeProblem = null;
                return AskAsync(root, say, shown);
            },
            () => FactAdding.AsksFirst(connection.Session.State.Assistant?.Processor, connection.Session.State.AssistantConsentAt),
            async () =>
            {
                var (agreed, problem) = await AgreeAsync(root, say, connection);
                agreeProblem = problem;
                answered?.Invoke();
                return agreed;
            },
            text => facts.AddAsync(text),
            say);
    }

    /// <summary>
    /// The Add dialog, once: a field of at most 500 characters with a counter, the note when a message's words were cut,
    /// who reads a fact, and the reason the last Add saved nothing. Add is pressable only on a fact the server will keep.
    /// Answers what was typed, or null on Cancel.
    /// </summary>
    /// <remarks>
    /// Enter starts a new line — a fact may hold several — so Add is pressed, never reached by a reflex. The counter is
    /// the server's count (<see cref="FamilyFacts.Counter"/>), not the box's MaxLength, which counts UTF-16 units.
    /// </remarks>
    private static async Task<string?> AskAsync(XamlRoot root, IStringCatalog say, FactDraft draft)
    {
        var box = new TextBox
        {
            Text = draft.Text,
            PlaceholderText = say.Get("Something the assistant should know"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 120,
            MaxHeight = 240,
        };
        ScrollViewer.SetVerticalScrollBarVisibility(box, ScrollBarVisibility.Auto);
        var counter = new TextBlock
        {
            FontFamily = new FontFamily("Consolas"),
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        var problem = Problem();
        var content = Column(box, counter);
        if (draft.WasCut)
        {
            content.Children.Add(Footnote(say.Get("The message was cut to 500 characters, the most one fact can hold.")));
        }
        content.Children.Add(problem);
        content.Children.Add(Footnote(say.Get("Everyone in the family can read it, and the assistant may repeat it to anyone in the family.")));
        var dialog = Create(root, say.Get("Add a Fact"), content);
        dialog.PrimaryButtonText = say.Get("Add");
        dialog.CloseButtonText = say.Get("Cancel");
        // The reason the last Add saved nothing stays until the words change; then only the words' own problem is said.
        var edited = false;
        void Judge()
        {
            dialog.IsPrimaryButtonEnabled = FamilyFacts.CanAdd(box.Text);
            DrawCounter(counter, box.Text, FamilyFacts.MaxFactChars, say);
            if ((FamilyFacts.Problem(box.Text, instructions: false, say) ?? (edited ? null : draft.Problem)) is { } sentence)
            {
                ShowProblem(problem, sentence);
            }
            else
            {
                problem.Visibility = Visibility.Collapsed;
            }
        }
        box.TextChanged += (_, _) =>
        {
            // The box hands its line breaks back as \r: setting the text it was given is not an edit.
            edited |= FamilyFacts.Fold(box.Text) != FamilyFacts.Fold(draft.Text);
            Judge();
        };
        dialog.PrimaryButtonClick += (_, args) =>
        {
            if (!FamilyFacts.CanAdd(box.Text))
            {
                args.Cancel = true;
                Judge();
            }
        };
        dialog.Opened += (_, _) =>
        {
            box.Focus(FocusState.Programmatic);
            box.SelectionStart = box.Text.Length;
        };
        Judge();
        return await dialog.ShowAsync() == ContentDialogResult.Primary ? box.Text : null;
    }

    /// <summary>
    /// "n / limit" under a field — red past the limit or on a character the server refuses — and read aloud as
    /// "Characters: n of limit".
    /// </summary>
    public static void DrawCounter(TextBlock counter, string text, int limit, IStringCatalog say)
    {
        counter.Text = FamilyFacts.Counter(text, limit, CultureInfo.CurrentCulture);
        AutomationProperties.SetName(counter, FamilyFacts.CounterName(text, limit, say));
        var refused = FamilyFacts.Check(text, limit).Kind is FactTextKind.TooLong or FactTextKind.ControlCharacter;
        counter.Foreground = (Brush)Application.Current.Resources[
            refused ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush"];
    }

    /// <summary>
    /// The assistant question, asked before a member's first fact, with the disclosure the composer shows: the answer
    /// written to the server and <c>/me</c> read again. True only on a yes the server kept; the sentence is why nothing
    /// was kept after a yes, null after "Not Now".
    /// </summary>
    private static async Task<(bool Agreed, string? Problem)> AgreeAsync(XamlRoot root, IStringCatalog say, Connection connection)
    {
        var state = connection.Session.State;
        if (state.Assistant?.Processor is not { } processor || !AssistantConsent.IsAvailable(processor))
        {
            // Nobody named to agree to: nothing can be asked, so nothing is sent — said, not swallowed.
            return (false, say.Get("The server refused it."));
        }
        ConsentAnswer agreed;
        try
        {
            agreed = await AssistantConsentAsync(
                root, say, processor,
                state.Family?.AiHistory == true, state.Family?.AiVision == true, state.Assistant?.Transcribe == true,
                state.Assistant?.Facts == true, Lookups.Offered(state.Assistant) ? Lookups.Providers(state.Assistant) : null);
        }
        catch (Exception e)
        {
            // Another dialog already open: nothing was asked, so nothing is sent.
            Diagnostics.Write($"asking about the assistant: {e.GetType().Name}");
            return (false, null);
        }
        if (agreed == ConsentAnswer.NotNow)
        {
            return (false, null);
        }
        var error = await Lookups.RecordAsync(connection.Api, agreed, assistantAgreed: false);
        await connection.Session.RefreshAsync();
        var kept = !string.IsNullOrWhiteSpace(connection.Session.State.AssistantConsentAt);
        return (kept, kept && error is null ? null : say.Get("Couldn't save your answer. Try again."));
    }
}
