//! The two ringing tones (shell-design §14.4), synthesised exactly as Windows' `call.html` and the
//! web client (`web/src/calls.rs`, `Ring`) make them with Web Audio, and played in a pipeline of
//! their own so they come and go without touching a call's.
//!
//! - **Incoming** — somebody is calling this device: two 0.4-s beeps of 660 Hz at 0.08 (at 0 and
//!   0.6 s), every 3 s.
//! - **Ringback** — what the caller hears while it rings: 425 Hz at 0.05, 1 s on, every 5 s (the
//!   European exchange's cadence; ios `RingbackTone`'s default `cept`).
//!
//! Each beep is Web Audio's envelope, ported literally: `setValueAtTime(0, at)`,
//! `linearRampToValueAtTime(volume, at + 0.02)`, `linearRampToValueAtTime(0, at + length)` — a
//! 20-ms rise, then a straight fall to nothing at the beep's end. A sine starting at phase 0 at
//! each beep, as a fresh `OscillatorNode` does.

use std::cell::RefCell;
use std::f64::consts::{FRAC_PI_2, TAU};
use std::sync::Arc;

use fc_logic::calls::RingTone;
use gst::prelude::*;

use super::pipeline;

/// The rate the tones are made at.
pub const RATE: u32 = 48_000;

/// One beep: when it starts in its cycle and how long it lasts, in seconds.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Beep {
    pub at: f64,
    pub length: f64,
}

/// A tone's shape: the pitch, the loudness (Web Audio gain), the beeps, and how often it repeats.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Shape {
    pub hertz: f64,
    pub volume: f64,
    pub beeps: &'static [Beep],
    pub every: f64,
}

/// The rise of every beep.
pub const RISE: f64 = 0.02;

const INCOMING_BEEPS: &[Beep] = &[
    Beep {
        at: 0.0,
        length: 0.4,
    },
    Beep {
        at: 0.6,
        length: 0.4,
    },
];

const RINGBACK_BEEPS: &[Beep] = &[Beep {
    at: 0.0,
    length: 1.0,
}];

/// The shape of `tone` — `Ring::incoming` and `Ring::ringback` of the web client.
pub fn shape(tone: RingTone) -> Shape {
    match tone {
        RingTone::Incoming => Shape {
            hertz: 660.0,
            volume: 0.08,
            beeps: INCOMING_BEEPS,
            every: 3.0,
        },
        RingTone::Ringback => Shape {
            hertz: 425.0,
            volume: 0.05,
            beeps: RINGBACK_BEEPS,
            every: 5.0,
        },
    }
}

/// The gain `t` seconds into a beep of `length` at `volume`: 0 → `volume` over [`RISE`], then a
/// straight fall to 0 at `length`; 0 outside the beep.
pub fn envelope(t: f64, length: f64, volume: f64) -> f64 {
    if !(0.0..length).contains(&t) {
        0.0
    } else if t < RISE {
        volume * t / RISE
    } else {
        volume * (length - t) / (length - RISE)
    }
}

/// One whole cycle of `tone` at `rate`, mono signed 16-bit — what the ringer loops.
pub fn cycle(tone: RingTone, rate: u32) -> Vec<i16> {
    let shape = shape(tone);
    let rate = f64::from(rate);
    let samples = (shape.every * rate).round() as usize;
    let mut out = vec![0i16; samples];
    for beep in shape.beeps {
        let start = (beep.at * rate).round() as usize;
        let end = ((beep.at + beep.length) * rate).round() as usize;
        for (offset, sample) in out
            .iter_mut()
            .enumerate()
            .take(end.min(samples))
            .skip(start)
        {
            let t = (offset - start) as f64 / rate;
            let level = envelope(t, beep.length, shape.volume)
                * (std::f64::consts::TAU * shape.hertz * t).sin();
            *sample = (level * f64::from(i16::MAX)).round() as i16;
        }
    }
    out
}

/// The approved G5, E5, B4 cue, without the reference WAV's leading and trailing silence.
const INTERRUPTION_MS: u32 = 530;

fn interruption_samples(rate: u32) -> Vec<i16> {
    let samples_at = |millis| (rate * millis / 1_000) as usize;
    let mut samples = vec![0; samples_at(INTERRUPTION_MS)];
    for (at, length, hertz, gain, decay, release) in [
        (0, 125, 783.99, 0.28, 0.18, 0.040),
        (145, 140, 659.26, 0.25, 0.21, 0.045),
        (305, 225, 493.88, 0.22, 0.32, 0.080),
    ] {
        let duration = f64::from(length) / 1_000.0;
        for (index, sample) in samples[samples_at(at)..samples_at(at + length)]
            .iter_mut()
            .enumerate()
        {
            let t = index as f64 / f64::from(rate);
            let attack = ((t / 0.020).min(1.0) * FRAC_PI_2).sin().powi(2);
            let fade = (((duration - t) / release).clamp(0.0, 1.0) * FRAC_PI_2)
                .sin()
                .powi(2);
            let phase = TAU * hertz * t;
            let voice = phase.sin() + 0.22 * (2.0 * phase).sin() + 0.055 * (3.0 * phase).sin();
            let amplitude = gain * attack * fade * (-t / decay).exp();
            *sample = (voice * amplitude * f64::from(i16::MAX)).round() as i16;
        }
    }
    samples
}

/// Little-endian PCM for the buffers the ringer pushes.
fn pcm_bytes(samples: Vec<i16>) -> Arc<[u8]> {
    samples
        .into_iter()
        .flat_map(i16::to_le_bytes)
        .collect::<Vec<u8>>()
        .into()
}

/// Shared bytes a `gst::Buffer` can wrap without a copy per cycle.
struct Bytes(Arc<[u8]>);

impl AsRef<[u8]> for Bytes {
    fn as_ref(&self) -> &[u8] {
        &self.0
    }
}

/// The current tone owns its output until it is replaced or stopped. A finite cue drains
/// through EOS before its pipeline releases the audio route.
struct Playback {
    ring: Option<RingTone>,
    pipeline: gst::Pipeline,
    _watch: Option<gst::bus::BusWatchGuard>,
}

pub struct Ringer {
    sink: String,
    playing: RefCell<Option<Playback>>,
}

impl Ringer {
    /// A ringer into `sink` (a `gst-launch` description: `pulsesink` on the desktop).
    pub fn new(sink: impl Into<String>) -> Self {
        Ringer {
            sink: sink.into(),
            playing: RefCell::new(None),
        }
    }

    /// The ring now sounding, if any.
    pub fn tone(&self) -> Option<RingTone> {
        self.playing
            .borrow()
            .as_ref()
            .and_then(|playing| playing.ring)
    }

    /// The exact interruption pipeline, kept by the GTK self-test across a new call.
    #[allow(dead_code, reason = "the GTK self-test's")]
    pub fn interruption_pipeline(&self) -> Option<gst::Pipeline> {
        self.playing
            .borrow()
            .as_ref()
            .filter(|playing| playing.ring.is_none())
            .map(|playing| playing.pipeline.clone())
    }

    /// Sound `tone`, in place of whatever sounds now.
    pub fn ring(&self, tone: RingTone) {
        self.play(Some(tone), None);
    }

    /// Play the finite cue on the call's current PulseAudio device, when one was found.
    pub fn interrupt(&self, device: Option<&str>) {
        self.play(None, device);
    }

    fn play(&self, ring: Option<RingTone>, device: Option<&str>) {
        self.stop();
        match self.start(ring, device) {
            Ok(playing) => *self.playing.borrow_mut() = Some(playing),
            Err(why) => glib::g_warning!("family-connect", "the call tone did not start: {why}"),
        }
    }

    pub fn stop_ringing(&self) {
        if self.tone().is_some() {
            self.stop();
        }
    }

    pub fn stop_interruption(&self) {
        if self.tone().is_none() {
            self.stop();
        }
    }

    fn stop(&self) {
        let playing = self.playing.borrow_mut().take();
        if let Some(playing) = playing {
            let _ = playing.pipeline.set_state(gst::State::Null);
        }
    }

    fn start(&self, ring: Option<RingTone>, device: Option<&str>) -> Result<Playback, String> {
        let description = pipeline::ringer(&self.sink, RATE);
        let bin = gst::parse::bin_from_description(&description, false)
            .map_err(|error| format!("parse: {}", error.message()))?;
        super::media::set_phone_role(bin.upcast_ref());
        if let Some(device) = device
            && let Some(sink) = super::media::pulse_sink(&bin)
        {
            sink.set_property("device", device);
        }
        let pipeline = gst::Pipeline::with_name("fc-call-tone");
        pipeline
            .add(&bin)
            .map_err(|_| "the tone's bin was refused".to_string())?;
        let source = bin
            .by_name("tone")
            .and_then(|element| element.downcast::<gst_app::AppSrc>().ok())
            .ok_or_else(|| "no appsrc".to_string())?;
        let samples = ring.map_or_else(|| interruption_samples(RATE), |tone| cycle(tone, RATE));
        let duration =
            gst::ClockTime::from_nseconds(samples.len() as u64 * 1_000_000_000 / u64::from(RATE));
        let bytes = pcm_bytes(samples);
        let mut next = gst::ClockTime::ZERO;
        source.set_callbacks(
            gst_app::AppSrcCallbacks::builder()
                .need_data(move |source, _| {
                    if ring.is_none() && next != gst::ClockTime::ZERO {
                        return;
                    }
                    let mut buffer = gst::Buffer::from_slice(Bytes(bytes.clone()));
                    if let Some(buffer) = buffer.get_mut() {
                        buffer.set_pts(next);
                        buffer.set_duration(duration);
                    }
                    next += duration;
                    let _ = source.push_buffer(buffer);
                    if ring.is_none() {
                        let _ = source.end_of_stream();
                    }
                })
                .build(),
        );
        let watch = if ring.is_none() {
            let weak = pipeline.downgrade();
            let bus = pipeline.bus().ok_or_else(|| "no tone bus".to_string())?;
            Some(
                bus.add_watch_local(move |_, message| {
                    match message.view() {
                        gst::MessageView::Eos(_) => {}
                        gst::MessageView::Error(error) => glib::g_warning!(
                            "family-connect",
                            "call interruption output failed: {}",
                            error.error().message()
                        ),
                        _ => return glib::ControlFlow::Continue,
                    }
                    if let Some(pipeline) = weak.upgrade() {
                        let _ = pipeline.set_state(gst::State::Null);
                    }
                    glib::ControlFlow::Continue
                })
                .map_err(|why| why.to_string())?,
            )
        } else {
            None
        };
        if pipeline.set_state(gst::State::Playing).is_err() {
            let _ = pipeline.set_state(gst::State::Null);
            return Err("the output did not open".into());
        }
        Ok(Playback {
            ring,
            pipeline,
            _watch: watch,
        })
    }
}

impl Drop for Ringer {
    fn drop(&mut self) {
        self.stop();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn peak(samples: &[i16]) -> i16 {
        samples
            .iter()
            .map(|s| s.saturating_abs())
            .max()
            .unwrap_or(0)
    }

    /// Sign changes from negative to non-negative: one per period of a sine.
    fn rising_crossings(samples: &[i16]) -> usize {
        samples
            .windows(2)
            .filter(|pair| pair[0] < 0 && pair[1] >= 0)
            .count()
    }

    #[test]
    fn interruption_has_three_soft_descending_notes_in_530_ms() {
        let samples = interruption_samples(24_000);
        assert_eq!(samples.len(), 12_720);
        let mut previous_peak = i16::MAX;
        for (start, end, frequency) in [(0, 125, 783.99), (145, 285, 659.26), (305, 530, 493.88)] {
            let note = &samples[start * 24..end * 24];
            let level = peak(note);
            assert!((6_000..10_000).contains(&level));
            assert!(level < previous_peak);
            assert_eq!(note[0], 0);
            assert!(peak(&note[..48]) < level / 10);
            assert!(peak(&note[note.len() - 48..]) < level / 10);
            let expected = frequency * (end - start) as f64 / 1_000.0;
            assert!((rising_crossings(note) as f64 - expected).abs() < 3.0);
            previous_peak = level;
        }
        assert!(
            samples[125 * 24..145 * 24]
                .iter()
                .all(|&sample| sample == 0)
        );
        assert!(
            samples[285 * 24..305 * 24]
                .iter()
                .all(|&sample| sample == 0)
        );
    }

    #[test]
    fn interruption_drains_and_a_new_tone_cancels_it() {
        gst::init().unwrap();
        let context = glib::MainContext::new();
        context
            .with_thread_default(|| {
                let ringer = Ringer::new("fakesink sync=true");
                ringer.interrupt(None);
                let pipeline = ringer.playing.borrow().as_ref().unwrap().pipeline.clone();
                ringer.stop_ringing();
                assert!(ringer.playing.borrow().is_some());

                let started = std::time::Instant::now();
                while pipeline.current_state() != gst::State::Null
                    || pipeline.pending_state() != gst::State::VoidPending
                {
                    assert!(started.elapsed() < std::time::Duration::from_secs(3));
                    context.iteration(false);
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
                assert!(started.elapsed() >= std::time::Duration::from_millis(480));

                ringer.interrupt(None);
                let old = ringer.playing.borrow().as_ref().unwrap().pipeline.clone();
                ringer.stop_interruption();
                assert_eq!(old.current_state(), gst::State::Null);
                assert!(ringer.playing.borrow().is_none());

                ringer.interrupt(None);
                let old = ringer.playing.borrow().as_ref().unwrap().pipeline.clone();
                ringer.ring(RingTone::Incoming);
                assert_eq!(old.current_state(), gst::State::Null);
                assert_eq!(ringer.tone(), Some(RingTone::Incoming));
                ringer.stop_interruption();
                assert_eq!(ringer.tone(), Some(RingTone::Incoming));
            })
            .unwrap();
    }

    #[test]
    fn the_shapes_are_the_web_clients() {
        let incoming = shape(RingTone::Incoming);
        assert_eq!(incoming.hertz, 660.0);
        assert_eq!(incoming.volume, 0.08);
        assert_eq!(incoming.every, 3.0);
        assert_eq!(
            incoming.beeps,
            &[
                Beep {
                    at: 0.0,
                    length: 0.4
                },
                Beep {
                    at: 0.6,
                    length: 0.4
                }
            ]
        );
        let ringback = shape(RingTone::Ringback);
        assert_eq!(ringback.hertz, 425.0);
        assert_eq!(ringback.volume, 0.05);
        assert_eq!(ringback.every, 5.0);
        assert_eq!(
            ringback.beeps,
            &[Beep {
                at: 0.0,
                length: 1.0
            }]
        );
    }

    #[test]
    fn the_envelope_rises_in_20_ms_and_falls_straight_to_the_end() {
        assert_eq!(envelope(0.0, 0.4, 0.08), 0.0);
        assert!((envelope(0.01, 0.4, 0.08) - 0.04).abs() < 1e-12);
        assert!((envelope(0.02, 0.4, 0.08) - 0.08).abs() < 1e-12);
        // Halfway down the fall: (0.02 + 0.4) / 2.
        assert!((envelope(0.21, 0.4, 0.08) - 0.04).abs() < 1e-12);
        assert_eq!(envelope(0.4, 0.4, 0.08), 0.0);
        assert_eq!(envelope(-0.001, 0.4, 0.08), 0.0);
        assert_eq!(envelope(0.5, 0.4, 0.08), 0.0);
    }

    #[test]
    fn an_incoming_cycle_is_three_seconds_with_two_beeps_and_silence_between() {
        let samples = cycle(RingTone::Incoming, 48_000);
        assert_eq!(samples.len(), 144_000);
        let at = |seconds: f64| (seconds * 48_000.0) as usize;
        assert!(peak(&samples[at(0.0)..at(0.4)]) > 0);
        assert_eq!(peak(&samples[at(0.4)..at(0.6)]), 0);
        assert!(peak(&samples[at(0.6)..at(1.0)]) > 0);
        assert_eq!(peak(&samples[at(1.0)..]), 0);
        // The loudest a beep gets is its volume, at the end of the rise.
        let loudest = f64::from(peak(&samples));
        let expected = 0.08 * f64::from(i16::MAX);
        assert!(
            loudest <= expected.ceil() && loudest > expected * 0.98,
            "{loudest}"
        );
        // 660 Hz: 264 periods in each 0.4-s beep, give or take the edge.
        let crossings = rising_crossings(&samples[at(0.0)..at(0.4)]);
        assert!((262..=265).contains(&crossings), "{crossings}");
    }

    #[test]
    fn a_ringback_cycle_is_one_second_of_425_hz_in_five() {
        let samples = cycle(RingTone::Ringback, 48_000);
        assert_eq!(samples.len(), 240_000);
        assert!(peak(&samples[..48_000]) > 0);
        assert_eq!(peak(&samples[48_000..]), 0);
        let crossings = rising_crossings(&samples[..48_000]);
        assert!((423..=426).contains(&crossings), "{crossings}");
        let loudest = f64::from(peak(&samples));
        assert!(loudest <= (0.05 * f64::from(i16::MAX)).ceil(), "{loudest}");
    }

    #[test]
    fn every_beep_starts_and_ends_at_silence() {
        for tone in [RingTone::Incoming, RingTone::Ringback] {
            let samples = cycle(tone, 48_000);
            for beep in shape(tone).beeps {
                let start = (beep.at * 48_000.0) as usize;
                let end = ((beep.at + beep.length) * 48_000.0) as usize;
                assert_eq!(samples[start], 0, "{tone:?} starts at silence");
                assert!(samples[end - 1].abs() < 40, "{tone:?} ends near silence");
                // Within the 20-ms rise the level only grows: the first millisecond is quiet.
                assert!(
                    peak(&samples[start..start + 48]) < 200,
                    "{tone:?} rises softly"
                );
            }
        }
    }

    #[test]
    fn the_cycle_follows_the_rate() {
        assert_eq!(cycle(RingTone::Incoming, 16_000).len(), 48_000);
        assert_eq!(cycle(RingTone::Ringback, 8_000).len(), 40_000);
        assert_eq!(
            pcm_bytes(cycle(RingTone::Ringback, RATE)).len(),
            2 * 240_000
        );
    }
}
