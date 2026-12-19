using FamilyConnect.Core.Protocol;

namespace FamilyConnect.App.Logic;

/// <summary>
/// The offline screen at launch, trying again on its own (#215): signed in, the server not reached, and nobody should have to
/// keep clicking Try Again until the network comes back.
/// </summary>
/// <remarks>
/// <para>
/// <b>A WAIT, THEN AN ATTEMPT, AGAIN AND AGAIN.</b> The screen goes up after an attempt has just failed, so the loop starts
/// by waiting — full-jitter backoff from <see cref="BaseSeconds"/> up to <see cref="CapSeconds"/>, because a family's
/// devices lose the same server at the same moment and would otherwise all come back in step.
/// </para>
/// <para>
/// <b>A NUDGE CUTS THE WAIT SHORT.</b> Try Again, a network change and the window coming to the front all
/// <see cref="Nudge"/>: waiting, it tries now; with an attempt on its way, it tries once more straight after a failed one,
/// because the attempt running may have started on the network that just went away.
/// </para>
/// <para>
/// <b>ONE ATTEMPT AT A TIME.</b> A nudge never starts a second request beside the first, which is what clicking Try Again
/// several times used to do. <see cref="Busy"/> says when one is on its way, for the spinner and the disabled button.
/// </para>
/// </remarks>
/// <param name="attempt">One try: whether the server answered. Cancelled by <see cref="Stop"/>.</param>
/// <param name="wait">The pause: <see cref="Task.Delay(TimeSpan, CancellationToken)"/> in the app, a gate in a test.</param>
/// <param name="backoff">The schedule; <see cref="BaseSeconds"/> to <see cref="CapSeconds"/> unless a test pins it.</param>
public sealed class OfflineRetry(
    Func<CancellationToken, Task<bool>> attempt,
    Func<TimeSpan, CancellationToken, Task> wait,
    ReconnectBackoff? backoff = null)
{
    public const double BaseSeconds = 2;
    public const double CapSeconds = 60;

    private readonly ReconnectBackoff backoff = backoff ?? new ReconnectBackoff(BaseSeconds, CapSeconds);
    private readonly CancellationTokenSource life = new();
    private readonly object gate = new();
    private CancellationTokenSource? sleeping;
    private bool started;
    private bool stopped;
    private bool nudged;
    private bool busy;

    /// <summary>Whether an attempt is on its way.</summary>
    public bool Busy
    {
        get
        {
            lock (gate)
            {
                return busy;
            }
        }
    }

    /// <summary><see cref="Busy"/> changed: raised on whatever thread the attempt started or ended on.</summary>
    public event Action? Changed;

    /// <summary>The server answered: the screen can go. Raised once, and never after <see cref="Stop"/>.</summary>
    public event Action? Reached;

    /// <summary>Start trying. Once: a second call does nothing.</summary>
    public void Start() => _ = RunAsync();

    /// <summary>Try now, or straight after the attempt on its way.</summary>
    public void Nudge()
    {
        CancellationTokenSource? wake = null;
        lock (gate)
        {
            if (busy || sleeping is null)
            {
                // On its way, or between a failed attempt and the next wait: that wait is skipped.
                nudged = true;
            }
            else
            {
                wake = sleeping;
            }
        }
        // Outside the gate: a cancellation runs whatever was registered on the token.
        try
        {
            wake?.Cancel();
        }
        catch (ObjectDisposedException)
        {
            // The wait ended on its own meanwhile, and the attempt is starting anyway.
        }
    }

    /// <summary>Stop for good: the wait and any attempt on its way are cancelled, and <see cref="Reached"/> never comes.</summary>
    public void Stop()
    {
        lock (gate)
        {
            if (stopped)
            {
                return;
            }
            stopped = true;
        }
        life.Cancel();
    }

    /// <summary>The loop <see cref="Start"/> runs, awaitable for a test. Returns at <see cref="Reached"/> or <see cref="Stop"/>.</summary>
    public async Task RunAsync()
    {
        CancellationToken ct;
        lock (gate)
        {
            if (started || stopped)
            {
                return;
            }
            started = true;
            ct = life.Token;
        }
        while (true)
        {
            if (!await PauseAsync(ct).ConfigureAwait(true))
            {
                return;
            }
            SetBusy(true);
            bool answered;
            try
            {
                answered = await attempt(ct).ConfigureAwait(true);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                return;
            }
            catch (Exception)
            {
                // An attempt that threw reached nothing: tried again like any other failure.
                answered = false;
            }
            finally
            {
                SetBusy(false);
            }
            if (ct.IsCancellationRequested)
            {
                return;
            }
            if (answered)
            {
                Reached?.Invoke();
                return;
            }
        }
    }

    /// <summary>The wait before the next attempt — none after a nudge. False once stopped.</summary>
    private async Task<bool> PauseAsync(CancellationToken ct)
    {
        CancellationTokenSource nap;
        lock (gate)
        {
            if (ct.IsCancellationRequested)
            {
                return false;
            }
            if (nudged)
            {
                nudged = false;
                return true;
            }
            nap = CancellationTokenSource.CreateLinkedTokenSource(ct);
            sleeping = nap;
        }
        try
        {
            // Drawn only for a wait that happens: a skipped one does not move the schedule on.
            await wait(backoff.NextDelay(), nap.Token).ConfigureAwait(true);
        }
        catch (OperationCanceledException)
        {
            // Stopped, or nudged: a nudge goes on to the attempt.
        }
        finally
        {
            lock (gate)
            {
                sleeping = null;
                nap.Dispose();
            }
        }
        return !ct.IsCancellationRequested;
    }

    private void SetBusy(bool now)
    {
        lock (gate)
        {
            busy = now;
        }
        Changed?.Invoke();
    }
}

/// <summary>The launch's <c>GET /me</c>, read for the offline screen (#215).</summary>
public static class LaunchCheck
{
    /// <summary>
    /// How long the launch check may take, its one retry included, before the offline screen says so: the ordinary 100 s
    /// (twice, with the retry) left a blank window for minutes on a connection that swallows packets.
    /// </summary>
    public static readonly TimeSpan Deadline = TimeSpan.FromSeconds(30);

    /// <summary>
    /// Signed in and not reached: the offline screen rather than the sign-in form — A FLAKY NETWORK IS NOT A SIGN-OUT. A
    /// session the server ended is not this, and neither is one it answered.
    /// </summary>
    public static bool StillOffline(ApiError? error, Gate gate, bool hasToken) =>
        error is { SessionGone: false } && gate == Gate.SignedOut && hasToken;

    /// <summary>
    /// One refresh under <paramref name="deadline"/>: a deadline that passes is a transport failure, as the client's own
    /// timeout is. A cancellation the caller asked for is left to propagate.
    /// </summary>
    public static async Task<ApiError?> RefreshWithinAsync(
        Func<CancellationToken, Task<ApiError?>> refresh, TimeSpan deadline, CancellationToken ct = default)
    {
        using var timer = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timer.CancelAfter(deadline);
        try
        {
            return await refresh(timer.Token).ConfigureAwait(true);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return ApiError.Transport("deadline");
        }
    }
}
