namespace FamilyConnect.App.Logic;

/// <summary>Owns the image payload backing a successful clipboard set until it is flushed or replaced.</summary>
public sealed class ClipboardImagePublication
{
    private IDisposable? unflushed;

    /// <summary>Called on the UI thread. Takes ownership of the payload even if the clipboard rejects it.</summary>
    public bool Publish<T>(T payload, Func<T, bool> setContent, Action flush, Action<Exception> onFlushFailure)
        where T : IDisposable
    {
        var accepted = false;
        try
        {
            accepted = setContent(payload);
        }
        finally
        {
            if (!accepted)
            {
                payload.Dispose();
            }
        }
        if (!accepted)
        {
            return false;
        }

        var previous = unflushed;
        unflushed = payload;
        previous?.Dispose();
        try
        {
            flush();
        }
        catch (Exception error)
        {
            // The system has already replaced the clipboard. Keep the new data readable while the app is running.
            onFlushFailure(error);
            return true;
        }

        unflushed = null;
        payload.Dispose();
        return true;
    }
}
