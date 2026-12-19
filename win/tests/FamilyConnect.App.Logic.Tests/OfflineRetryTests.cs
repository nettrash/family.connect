using System.Threading.Channels;
using FamilyConnect.Core.Protocol;
using Xunit;

namespace FamilyConnect.App.Logic.Tests;

/// <summary>The offline screen's own retries at launch (#215).</summary>
public sealed class OfflineRetryTests
{
    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(10);

    private readonly Channel<(TimeSpan Delay, CancellationToken Token, TaskCompletionSource Done)> waits =
        Channel.CreateUnbounded<(TimeSpan, CancellationToken, TaskCompletionSource)>();

    private readonly Channel<(CancellationToken Token, TaskCompletionSource<bool> Answer)> attempts =
        Channel.CreateUnbounded<(CancellationToken, TaskCompletionSource<bool>)>();

    private int reached;

    /// <summary>The ceiling itself, every time: the schedule pinned without statistics.</summary>
    private OfflineRetry Retry()
    {
        var retry = new OfflineRetry(
            token =>
            {
                var answer = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                token.Register(() => answer.TrySetCanceled(token));
                attempts.Writer.TryWrite((token, answer));
                return answer.Task;
            },
            (delay, token) =>
            {
                var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                token.Register(() => done.TrySetCanceled(token));
                waits.Writer.TryWrite((delay, token, done));
                return done.Task;
            },
            new ReconnectBackoff(OfflineRetry.BaseSeconds, OfflineRetry.CapSeconds, ceiling => ceiling));
        retry.Reached += () => Interlocked.Increment(ref reached);
        return retry;
    }

    private static async Task<T> Next<T>(Channel<T> channel) =>
        await channel.Reader.ReadAsync().AsTask().WaitAsync(Patience);

    /// <summary>Nothing more asked for: given a moment, which can only let a wrong extra one through, never fail a right run.</summary>
    private static async Task AssertNone<T>(Channel<T> channel)
    {
        await Task.Delay(50);
        Assert.False(channel.Reader.TryRead(out _));
    }

    [Fact]
    public async Task WaitsFirstThenTriesOnAGrowingScheduleUntilTheServerAnswers()
    {
        var retry = Retry();
        var run = retry.RunAsync();

        var first = await Next(waits);
        Assert.Equal(TimeSpan.FromSeconds(2), first.Delay);
        await AssertNone(attempts);
        first.Done.SetResult();
        (await Next(attempts)).Answer.SetResult(false);

        var second = await Next(waits);
        Assert.Equal(TimeSpan.FromSeconds(4), second.Delay);
        second.Done.SetResult();
        (await Next(attempts)).Answer.SetResult(false);

        var third = await Next(waits);
        Assert.Equal(TimeSpan.FromSeconds(8), third.Delay);
        third.Done.SetResult();
        (await Next(attempts)).Answer.SetResult(true);

        await run.WaitAsync(Patience);
        Assert.Equal(1, reached);
        await AssertNone(waits);
    }

    [Fact]
    public async Task TheScheduleStopsGrowingAtAMinute()
    {
        var retry = Retry();
        var run = retry.RunAsync();
        var delays = new List<TimeSpan>();
        for (var index = 0; index < 8; index++)
        {
            var pause = await Next(waits);
            delays.Add(pause.Delay);
            pause.Done.SetResult();
            (await Next(attempts)).Answer.SetResult(false);
        }
        Assert.Equal(new double[] { 2, 4, 8, 16, 32, 60, 60, 60 }, delays.Select(delay => delay.TotalSeconds));
        retry.Stop();
        await run.WaitAsync(Patience);
        Assert.Equal(0, reached);
    }

    [Fact]
    public async Task ANudgeWhileWaitingTriesAtOnce()
    {
        var retry = Retry();
        var run = retry.RunAsync();
        var pause = await Next(waits);

        retry.Nudge();

        Assert.True(pause.Token.IsCancellationRequested);
        (await Next(attempts)).Answer.SetResult(true);
        await run.WaitAsync(Patience);
        Assert.Equal(1, reached);
    }

    [Fact]
    public async Task ANudgeDuringAnAttemptNeverStartsASecondOneBesideIt()
    {
        var retry = Retry();
        var changes = 0;
        retry.Changed += () => Interlocked.Increment(ref changes);
        var run = retry.RunAsync();
        await Next(waits);
        retry.Nudge();
        var attempt = await Next(attempts);
        Assert.True(retry.Busy);

        // Try Again clicked three times, the network changing, the window coming forward.
        retry.Nudge();
        retry.Nudge();
        retry.Nudge();
        await AssertNone(attempts);

        // It failed: the next one goes straight away, without a wait — once. The skipped wait does not move the schedule on.
        attempt.Answer.SetResult(false);
        var again = await Next(attempts);
        Assert.False(waits.Reader.TryRead(out _));
        again.Answer.SetResult(false);
        var pause = await Next(waits);
        Assert.Equal(TimeSpan.FromSeconds(4), pause.Delay);

        retry.Stop();
        await run.WaitAsync(Patience);
        Assert.False(retry.Busy);
        Assert.Equal(4, changes);
    }

    [Fact]
    public async Task StoppingCancelsTheAttemptOnItsWayAndNothingIsReached()
    {
        var retry = Retry();
        var run = retry.RunAsync();
        await Next(waits);
        retry.Nudge();
        var attempt = await Next(attempts);

        retry.Stop();

        Assert.True(attempt.Token.IsCancellationRequested);
        await run.WaitAsync(Patience);
        Assert.Equal(0, reached);
        Assert.False(retry.Busy);
        await AssertNone(waits);
    }

    [Fact]
    public async Task StoppingDuringAWaitEndsTheLoop()
    {
        var retry = Retry();
        var run = retry.RunAsync();
        var pause = await Next(waits);

        retry.Stop();

        Assert.True(pause.Token.IsCancellationRequested);
        await run.WaitAsync(Patience);
        await AssertNone(attempts);
        Assert.Equal(0, reached);
    }

    [Fact]
    public async Task AnAttemptThatThrowsIsAFailureTriedAgain()
    {
        var retry = Retry();
        var run = retry.RunAsync();
        await Next(waits);
        retry.Nudge();
        (await Next(attempts)).Answer.SetException(new InvalidOperationException("boom"));

        var pause = await Next(waits);
        pause.Done.SetResult();
        (await Next(attempts)).Answer.SetResult(true);
        await run.WaitAsync(Patience);
        Assert.Equal(1, reached);
    }

    [Fact]
    public async Task ItRunsOnceAndNotAfterStop()
    {
        var retry = Retry();
        var run = retry.RunAsync();
        // A second start is the same loop, not a second one.
        await retry.RunAsync().WaitAsync(Patience);
        await Next(waits);
        await AssertNone(waits);
        retry.Stop();
        await run.WaitAsync(Patience);

        var stopped = Retry();
        stopped.Stop();
        await stopped.RunAsync().WaitAsync(Patience);
        await AssertNone(waits);
    }

    [Theory]
    [InlineData("transport", 0, Gate.SignedOut, true, true)]
    [InlineData("internal", 503, Gate.SignedOut, true, true)]
    // The server ended the session: the sign-in form, not "Offline".
    [InlineData("unauthorized", 401, Gate.SignedOut, true, false)]
    // No token left to be signed in with.
    [InlineData("transport", 0, Gate.SignedOut, false, false)]
    // Answered earlier: the screen the session is on.
    [InlineData("transport", 0, Gate.Member, true, false)]
    public void StillOfflineOnlyWhenSignedInAndNotReached(string code, int status, Gate gate, bool hasToken, bool offline) =>
        Assert.Equal(offline, LaunchCheck.StillOffline(new ApiError(code, "", status), gate, hasToken));

    [Fact]
    public void AnsweredIsNotOffline() =>
        Assert.False(LaunchCheck.StillOffline(null, Gate.SignedOut, hasToken: true));

    [Fact]
    public async Task APassedDeadlineIsATransportFailure()
    {
        CancellationToken seen = default;
        var error = await LaunchCheck.RefreshWithinAsync(
            async token =>
            {
                seen = token;
                await Task.Delay(Timeout.Infinite, token);
                return null;
            },
            TimeSpan.FromMilliseconds(20));
        Assert.True(seen.IsCancellationRequested);
        Assert.Equal(ErrorCodes.Transport, error?.Code);
    }

    [Fact]
    public async Task TheRefreshsOwnAnswerComesBackUntouched()
    {
        var refused = new ApiError("unauthorized", "", 401);
        Assert.Same(refused, await LaunchCheck.RefreshWithinAsync(_ => Task.FromResult<ApiError?>(refused), Patience));
        Assert.Null(await LaunchCheck.RefreshWithinAsync(_ => Task.FromResult<ApiError?>(null), Patience));
    }

    [Fact]
    public async Task ACancellationTheCallerAskedForPropagates()
    {
        using var stop = new CancellationTokenSource();
        var refresh = LaunchCheck.RefreshWithinAsync(
            async token =>
            {
                await Task.Delay(Timeout.Infinite, token);
                return null;
            },
            Patience,
            stop.Token);
        await stop.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => refresh);
    }
}
