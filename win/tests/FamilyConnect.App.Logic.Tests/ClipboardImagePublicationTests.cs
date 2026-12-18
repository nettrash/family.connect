using FamilyConnect.App.Logic;
using Xunit;

namespace FamilyConnect.App.Logic.Tests;

public sealed class ClipboardImagePublicationTests
{
    [Fact]
    public void AcceptedPayloadStaysReadableWhenFlushFailsUntilASuccessfulReplacement()
    {
        var publication = new ClipboardImagePublication();
        var busy = new InvalidOperationException("Clipboard busy");
        var first = new MemoryStream([12]);
        Exception? flushFailure = null;

        Assert.True(publication.Publish(first, _ => true, () => throw busy, error => flushFailure = error));
        Assert.Same(busy, flushFailure);
        Assert.Equal(12, first.ReadByte());

        var rejected = new MemoryStream([24]);
        var flushCalls = 0;
        Assert.False(publication.Publish(rejected, _ => false, () => flushCalls++, _ => { }));
        Assert.Equal(0, flushCalls);
        Assert.False(rejected.CanRead);
        Assert.True(first.CanRead);

        var replacement = new MemoryStream([36]);
        Assert.True(publication.Publish(replacement, _ => true, () =>
        {
            Assert.False(first.CanRead);
            Assert.Equal(36, replacement.ReadByte());
            flushCalls++;
        }, error => flushFailure = error));
        Assert.Equal(1, flushCalls);
        Assert.False(replacement.CanRead);
    }

    [Fact]
    public void SetExceptionReleasesOnlyTheRejectedPayloadAndSkipsFlush()
    {
        var publication = new ClipboardImagePublication();
        var original = new MemoryStream([12]);
        Assert.True(publication.Publish(original, _ => true, () => throw new InvalidOperationException(), _ => { }));

        var rejected = new MemoryStream([24]);
        var busy = new InvalidOperationException("Clipboard busy");
        var flushCalls = 0;
        Assert.Same(busy, Assert.Throws<InvalidOperationException>(() =>
            publication.Publish(rejected, _ => throw busy, () => flushCalls++, _ => { })));
        Assert.Equal(0, flushCalls);
        Assert.False(rejected.CanRead);
        Assert.Equal(12, original.ReadByte());
        original.Dispose();
    }
}
