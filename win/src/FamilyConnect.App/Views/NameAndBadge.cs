using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace FamilyConnect.App.Views;

/// <summary>
/// A name and the badge beside it — "Owner", "Admin" — on one line (#234): the badge right after the name, and the name
/// given what the badge leaves, so a long one is trimmed with its ellipsis and the badge stays in sight. A horizontal
/// StackPanel gave the name all the width it asked for: a long name ran off the row, cut without an ellipsis, and took
/// the badge with it.
/// </summary>
/// <remarks>The first child is the name, the second (if any) the badge; both are centred on the line.</remarks>
internal sealed partial class NameAndBadge : Panel
{
    private const double Spacing = 8;

    protected override Size MeasureOverride(Size availableSize)
    {
        if (Children.Count == 0)
        {
            return new Size(0, 0);
        }
        var badge = Badge;
        var badgeSize = new Size(0, 0);
        var taken = 0.0;
        if (badge is not null)
        {
            badge.Measure(availableSize);
            badgeSize = badge.DesiredSize;
            taken = badgeSize.Width + Spacing;
        }
        var name = Children[0];
        name.Measure(new Size(Math.Max(0, availableSize.Width - taken), availableSize.Height));
        return new Size(name.DesiredSize.Width + taken, Math.Max(name.DesiredSize.Height, badgeSize.Height));
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        if (Children.Count == 0)
        {
            return finalSize;
        }
        var badge = Badge;
        var taken = badge is null ? 0 : badge.DesiredSize.Width + Spacing;
        var name = Children[0];
        var nameWidth = Math.Min(name.DesiredSize.Width, Math.Max(0, finalSize.Width - taken));
        name.Arrange(new Rect(0, (finalSize.Height - name.DesiredSize.Height) / 2, nameWidth, name.DesiredSize.Height));
        badge?.Arrange(new Rect(
            nameWidth + Spacing,
            (finalSize.Height - badge.DesiredSize.Height) / 2,
            badge.DesiredSize.Width,
            badge.DesiredSize.Height));
        return finalSize;
    }

    private UIElement? Badge => Children.Count > 1 ? Children[1] : null;
}
