//! A message's photos and videos, one at a time and full size — the Mac's
//! viewer window (MacAttachmentViewer), as an overlay over the chat.
//!
//! ←/→ page and stop at the ends, Esc closes, Tab stays inside, and closing
//! gives the focus back to the tile that opened it (#236). A photo zooms
//! from 1× to 6× — double-click toggles 1× and 2×, a pinch (two fingers, or
//! a trackpad's ctrl-wheel) or the buttons go between — and pans by
//! dragging once it is bigger than the window; at 1× a finger's sideways
//! swipe pages, as the arrows do. A video plays in the browser's own player, which brings full
//! screen and picture-in-picture with it. Download (and Share… where the
//! browser can share files) hands over the ORIGINAL, never the preview a
//! bubble draws, under the name every client gives it (#187).

use fc_text::i18n::{t, t2};
use js_sys::{Array, Object, Promise, Reflect};
use wasm_bindgen::{JsCast, JsValue};
use wasm_bindgen_futures::{future_to_promise, spawn_local, JsFuture};
use web_sys::{Blob, Clipboard, ClipboardItem, HtmlElement};
use yew::prelude::*;

use crate::media::{
    download, use_media, use_media_result, use_media_state, Media, MediaLoader, Variant,
};
use crate::model::Attachment;
use crate::saving;
use crate::views::animation::AnimationView;
use crate::views::dialog::trap_tab;

/// The zoom a photo may go to.
pub const MAX_ZOOM: f64 = 6.0;

/// The next zoom after a step in `direction` (+1 in, -1 out), clamped.
pub fn zoom_step(scale: f64, direction: f64) -> f64 {
    let next = if direction > 0.0 {
        scale * 1.25
    } else {
        scale / 1.25
    };
    next.clamp(1.0, MAX_ZOOM)
}

/// The zoom a two-finger pinch has reached: the zoom it started at, scaled
/// by how far apart the fingers are now against when they came down, and
/// clamped as the buttons are.
pub fn pinch_zoom(start_scale: f64, start_gap: f64, gap: f64) -> f64 {
    if start_gap <= 0.0 {
        return start_scale;
    }
    (start_scale * gap / start_gap).clamp(1.0, MAX_ZOOM)
}

/// How far a finger must travel sideways, in CSS pixels, to page.
pub const SWIPE: f64 = 60.0;

/// Where a finger's swipe at 1× pages: 1 to the next photo (a swipe to the
/// left), -1 to the previous, nothing for a short one or one more up and
/// down than across.
pub fn swipe_step(dx: f64, dy: f64) -> Option<isize> {
    if dx.abs() < SWIPE || dx.abs() < dy.abs() * 1.5 {
        return None;
    }
    Some(if dx < 0.0 { 1 } else { -1 })
}

#[derive(Properties, PartialEq)]
pub struct ViewerProps {
    pub items: Vec<Attachment>,
    pub index: usize,
    /// When they were sent (milliseconds since the epoch): what a download
    /// is named after.
    #[prop_or_default]
    pub sent_at: Option<i64>,
    pub on_step: Callback<usize>,
    pub on_close: Callback<()>,
    /// A share that failed, said where the chat says things.
    #[prop_or_default]
    pub on_notice: Callback<String>,
    #[prop_or_default]
    pub copy_images: bool,
}

#[function_component(Viewer)]
pub fn viewer(props: &ViewerProps) -> Html {
    let overlay = use_node_ref();
    let index = props.index.min(props.items.len().saturating_sub(1));
    let item = props.items.get(index).cloned().unwrap_or_default();
    let count = props.items.len();

    // Focus the overlay, so the keys reach it — and back, as it closes, to
    // what had it: the tile that opened it (#236), as a dialog does.
    {
        let overlay = overlay.clone();
        use_effect_with((), move |_| {
            let previous = web_sys::window()
                .and_then(|window| window.document())
                .and_then(|document| document.active_element())
                .and_then(|element| element.dyn_into::<HtmlElement>().ok());
            if let Some(element) = overlay.cast::<HtmlElement>() {
                let _ = element.focus();
            }
            move || {
                if let Some(previous) = previous.filter(|element| element.is_connected()) {
                    let _ = previous.focus();
                }
            }
        });
    }

    let on_key = {
        let on_step = props.on_step.clone();
        let on_close = props.on_close.clone();
        let overlay = overlay.clone();
        Callback::from(move |event: KeyboardEvent| match event.key().as_str() {
            "Escape" => on_close.emit(()),
            // Round the viewer, not out into the chat behind it (#236).
            "Tab" => {
                if let Some(overlay) = overlay.cast::<HtmlElement>() {
                    trap_tab(&overlay, &event);
                }
            }
            "ArrowLeft" if index > 0 => on_step.emit(index - 1),
            "ArrowRight" if index + 1 < count => on_step.emit(index + 1),
            _ => {}
        })
    };
    let close = props.on_close.reform(|_: MouseEvent| ());
    let previous = (index > 0).then(|| props.on_step.reform(move |_: MouseEvent| index - 1));
    let next = (index + 1 < count).then(|| props.on_step.reform(move |_: MouseEvent| index + 1));
    // A swipe pages as the arrows do, and stops at the ends as they do.
    let swipe = {
        let on_step = props.on_step.clone();
        Callback::from(move |by: isize| {
            let to = index as isize + by;
            if to >= 0 && (to as usize) < count {
                on_step.emit(to as usize);
            }
        })
    };
    // An animation is drawn as a picture that moves, and named as one.
    let animation = item.kind == "video" && item.animation;
    let title = if animation {
        t("GIF").to_string()
    } else {
        fc_text::media::display_name(&item.kind, item.name.as_deref()).into_owned()
    };

    html! {
        <div class="viewer" role="dialog" aria-modal="true" aria-label={title.clone()}
             tabindex="0" ref={overlay} onkeydown={on_key}>
            <header class="viewer-bar">
                <span class="viewer-title">{ title }</span>
                if count > 1 {
                    <span class="viewer-position">{ t2("%lld of %lld", &(index + 1).to_string(), &count.to_string()) }</span>
                }
                <SaveButtons key={item.id} attachment={item.clone()}
                             name={saving::save_name(&item, &props.items, props.sent_at)}
                             on_notice={props.on_notice.clone()}
                             copy_image={props.copy_images && item.id > 0 && item.kind == "photo" && !item.sticker && !item.animation} />
                <button class="link" onclick={close} aria-label={t("Close")}>{ "✕" }</button>
            </header>
            <div class="viewer-stage">
                if let Some(previous) = previous {
                    <button class="viewer-arrow is-previous" onclick={previous} aria-label={t("Previous")}>{ "‹" }</button>
                }
                if animation {
                    <AnimationView key={item.id} attachment={item.clone()} />
                } else if item.kind == "video" {
                    <VideoView key={item.id} attachment={item.clone()} />
                } else {
                    <PhotoView key={item.id} attachment={item.clone()} on_swipe={swipe} />
                }
                if let Some(next) = next {
                    <button class="viewer-arrow is-next" onclick={next} aria-label={t("Next")}>{ "›" }</button>
                }
            </div>
        </div>
    }
}

#[derive(Properties, PartialEq)]
struct ItemProps {
    attachment: Attachment,
}

#[derive(Properties, PartialEq)]
struct PhotoProps {
    attachment: Attachment,
    /// A sideways swipe at 1×: 1 for the next photo, -1 for the previous.
    on_swipe: Callback<isize>,
}

/// The fingers on a photo, and what they are doing (#236).
#[derive(Default)]
struct Touches {
    /// Where each pointer that is down is now.
    at: std::collections::HashMap<i32, (f64, f64)>,
    /// Two fingers: how far apart they came down, and the zoom then.
    pinch: Option<(f64, f64)>,
    /// One finger at 1×: where it came down.
    swipe: Option<(f64, f64)>,
}

impl Touches {
    fn gap(&self) -> f64 {
        let mut points = self.at.values();
        match (points.next(), points.next()) {
            (Some(a), Some(b)) => ((a.0 - b.0).powi(2) + (a.1 - b.1).powi(2)).sqrt(),
            _ => 0.0,
        }
    }
}

#[derive(Properties, PartialEq)]
struct SaveProps {
    attachment: Attachment,
    /// What it is saved as (`fc_text::saving::save_name`).
    name: String,
    on_notice: Callback<String>,
    copy_image: bool,
}

/// Download — and Share… where the browser can share files — once this tab
/// has the original's bytes: Share… must be called inside the click, so it
/// is drawn only when there is nothing left to fetch.
#[function_component(SaveButtons)]
fn save_buttons(props: &SaveProps) -> Html {
    let loader = use_context::<MediaLoader>();
    let (url, unavailable) = use_media_result(props.attachment.id, Variant::Original, true);
    let mime = props.attachment.mime.clone().unwrap_or_default();
    let can_share = *use_memo(mime.clone(), |mime| saving::can_share_files(mime));
    let download = url.clone().map(|url| {
        let name = props.name.clone();
        Callback::from(move |_: MouseEvent| download(&url, &name))
    });
    let share = loader.filter(|_| url.is_some() && can_share).map(|loader| {
        let (id, name, on_notice) = (
            props.attachment.id,
            props.name.clone(),
            props.on_notice.clone(),
        );
        Callback::from(
            move |_: MouseEvent| match saving::held_original(&loader, id) {
                Some(blob) => saving::share(&blob, &name, &mime, on_notice.clone()),
                None => on_notice.emit(t("Couldn't share that file.").to_string()),
            },
        )
    });
    html! {
        <div class="viewer-actions">
            if let Some(share) = share {
                <button class="secondary" onclick={share}>{ t("Share…") }</button>
            }
            if props.copy_image {
                <CopyImageButton id={props.attachment.id} available={url.is_some()} unavailable={unavailable} />
            }
            <button class="secondary" onclick={download.clone().unwrap_or_default()} disabled={download.is_none()}>
                { t("Download") }
            </button>
        </div>
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum CopyImageState {
    Idle,
    Writing,
    Copied,
    Failed,
}

fn image_clipboard() -> Option<Clipboard> {
    let window = web_sys::window()?;
    if !window.is_secure_context()
        || !Reflect::get(window.as_ref(), &"ClipboardItem".into())
            .ok()?
            .is_function()
    {
        return None;
    }
    let clipboard = Reflect::get(window.navigator().as_ref(), &"clipboard".into()).ok()?;
    if !Reflect::get(&clipboard, &"write".into())
        .ok()?
        .is_function()
    {
        return None;
    }
    clipboard.dyn_into().ok()
}

fn write_image(clipboard: &Clipboard, original: Blob) -> Result<Promise, JsValue> {
    // Start the clipboard write in the click handler. Safari can lose the
    // gesture if we await decoding first. The promise owns the bytes even
    // if the viewer closes or the cache revokes its URL.
    let png = future_to_promise(async move {
        crate::prep::full_png(&original)
            .await
            .map(JsValue::from)
            .ok_or_else(|| JsValue::from_str("Could not encode PNG"))
    });
    let formats = Object::new();
    Reflect::set(&formats, &"image/png".into(), &png)?;
    let item = ClipboardItem::new_with_record_from_str_to_blob_promise(&formats)?;
    Ok(clipboard.write(&Array::of1(&item)))
}

#[derive(Properties, PartialEq)]
struct CopyImageProps {
    id: i64,
    available: bool,
    unavailable: bool,
}

#[derive(Clone)]
struct CopyImageSource {
    id: i64,
    blob: Blob,
}

impl PartialEq for CopyImageSource {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id && Object::is(self.blob.as_ref(), other.blob.as_ref())
    }
}

#[function_component(CopyImageButton)]
fn copy_image_button(props: &CopyImageProps) -> Html {
    // Own the feedback in a child with no media-loading hook. Updating this
    // state must not restart Save or the viewer's normal load after eviction.
    let id = props.id;
    let loader = use_context::<MediaLoader>();
    let state = use_state(|| CopyImageState::Idle);
    let clipboard = image_clipboard();
    let source = props
        .available
        .then(|| {
            loader
                .as_ref()
                .and_then(|media| media.held(id, Variant::Original))
                .filter(|blob| blob.size() > 0.0)
                .map(|blob| CopyImageSource { id, blob })
        })
        .flatten();
    let checked = use_state(|| None::<(CopyImageSource, bool)>);
    {
        let checked = checked.clone();
        let loader = loader.clone();
        let source = source.clone();
        use_effect_with(source.clone(), move |source| {
            checked.set(None);
            if let Some(source) = source.clone() {
                spawn_local(async move {
                    let animated = crate::prep::image_is_animated(&source.blob).await;
                    let still_current = loader
                        .as_ref()
                        .and_then(|media| media.held(source.id, Variant::Original))
                        .is_some_and(|held| Object::is(held.as_ref(), source.blob.as_ref()));
                    if still_current {
                        checked.set(Some((source, animated)));
                    }
                });
            }
            || ()
        });
    }
    let checked_still = source.as_ref().and_then(|source| {
        checked
            .as_ref()
            .as_ref()
            .filter(|(current, _)| current == source)
            .map(|(_, animated)| !animated)
    });
    if source.is_some() && checked_still.is_none() {
        // Do not briefly offer Copy while a GIF/APNG/WebP is being inspected.
        return Html::default();
    }
    if checked_still == Some(false) {
        return Html::default();
    }
    let available = source.is_some() && checked_still == Some(true);
    let writing = *state == CopyImageState::Writing;

    let copy = clipboard.as_ref().map(|clipboard| {
        let clipboard = clipboard.clone();
        let state = state.clone();
        let source = source.clone();
        Callback::from(move |_: MouseEvent| {
            let Some(source) = source.as_ref() else {
                state.set(CopyImageState::Idle);
                return;
            };
            let Some(original) = loader
                .as_ref()
                .and_then(|media| media.held(source.id, Variant::Original))
                .filter(|held| Object::is(held.as_ref(), source.blob.as_ref()))
            else {
                // An earlier render may still have an enabled button after eviction.
                state.set(CopyImageState::Idle);
                return;
            };
            let Ok(done) = write_image(&clipboard, original) else {
                state.set(CopyImageState::Failed);
                return;
            };
            state.set(CopyImageState::Writing);
            let state = state.clone();
            spawn_local(async move {
                state.set(if JsFuture::from(done).await.is_ok() {
                    CopyImageState::Copied
                } else {
                    CopyImageState::Failed
                });
            });
        })
    });
    let status = match (*state, props.unavailable) {
        (CopyImageState::Writing, _) => "",
        (CopyImageState::Idle, true) => t("Full image unavailable"),
        (CopyImageState::Copied, _) => t("Image copied"),
        (CopyImageState::Failed, _) => t("Couldn't copy the image."),
        (CopyImageState::Idle, _) => "",
    };

    let Some(copy) = copy else {
        return Html::default();
    };
    html! {
        <>
            <button class="secondary" onclick={copy} disabled={!available || writing}
                aria-describedby="viewer-copy-status">
                { t("Copy Image") }
            </button>
            <span id="viewer-copy-status" class="viewer-copy-status" role="status">{ status }</span>
        </>
    }
}

/// What stands where the bytes will be: `waiting` while they are on their
/// way, and once the tries ran out, the reason with the way to try again
/// (#254). It said "Loading…" for ever.
pub(crate) fn waiting_or_failed(bytes: &Media, waiting: &'static str) -> Html {
    if bytes.failed {
        html! {
            <button type="button" class="secondary viewer-retry"
                    onclick={bytes.retry.reform(|_: MouseEvent| ())}>
                { Media::failure_words() }
            </button>
        }
    } else {
        html! { <p class="viewer-loading is-over">{ waiting }</p> }
    }
}

#[function_component(PhotoView)]
fn photo_view(props: &PhotoProps) -> Html {
    let attachment = &props.attachment;
    let whole = use_media_state(attachment.id, Variant::Original, true);
    let full = whole.url.clone();
    let preview = use_media(attachment.id, Variant::Preview, attachment.has_preview);
    let scale = use_state(|| 1.0_f64);
    let pan = use_state(|| (0.0_f64, 0.0_f64));
    let drag = use_mut_ref(|| Option::<(f64, f64, f64, f64)>::None);
    let touches = use_mut_ref(Touches::default);

    let set_scale = {
        let scale = scale.clone();
        let pan = pan.clone();
        Callback::from(move |next: f64| {
            if next <= 1.0 {
                pan.set((0.0, 0.0));
            }
            scale.set(next);
        })
    };
    let on_double = {
        let set_scale = set_scale.clone();
        let current = *scale;
        Callback::from(move |_: MouseEvent| set_scale.emit(if current > 1.0 { 1.0 } else { 2.0 }))
    };
    let on_wheel = {
        let set_scale = set_scale.clone();
        let current = *scale;
        Callback::from(move |event: WheelEvent| {
            // A trackpad pinch reaches a page as a wheel with ctrl held.
            if event.ctrl_key() || event.meta_key() {
                event.prevent_default();
                set_scale.emit(zoom_step(current, -event.delta_y().signum()));
            }
        })
    };
    let on_down = {
        let drag = drag.clone();
        let touches = touches.clone();
        let pan = pan.clone();
        let current = *scale;
        Callback::from(move |event: PointerEvent| {
            let point = (f64::from(event.client_x()), f64::from(event.client_y()));
            let fingers = {
                let mut touches = touches.borrow_mut();
                touches.at.insert(event.pointer_id(), point);
                touches.at.len()
            };
            if fingers == 2 {
                // A second finger: a pinch, from the zoom it is at.
                let mut touches = touches.borrow_mut();
                touches.pinch = Some((touches.gap(), current));
                touches.swipe = None;
                *drag.borrow_mut() = None;
                if let Some(target) = event
                    .target()
                    .and_then(|target| target.dyn_into::<web_sys::Element>().ok())
                {
                    let _ = target.set_pointer_capture(event.pointer_id());
                }
                return;
            }
            if fingers > 2 {
                return;
            }
            if current <= 1.0 && event.pointer_type() != "mouse" {
                touches.borrow_mut().swipe = Some(point);
                if let Some(target) = event
                    .target()
                    .and_then(|target| target.dyn_into::<web_sys::Element>().ok())
                {
                    let _ = target.set_pointer_capture(event.pointer_id());
                }
            }
            if current > 1.0 {
                *drag.borrow_mut() = Some((
                    f64::from(event.client_x()),
                    f64::from(event.client_y()),
                    pan.0,
                    pan.1,
                ));
                if let Some(target) = event
                    .target()
                    .and_then(|target| target.dyn_into::<web_sys::Element>().ok())
                {
                    let _ = target.set_pointer_capture(event.pointer_id());
                }
            }
        })
    };
    let on_move = {
        let drag = drag.clone();
        let touches = touches.clone();
        let pan = pan.clone();
        let set_scale = set_scale.clone();
        let current = *scale;
        Callback::from(move |event: PointerEvent| {
            let pinched = {
                let mut touches = touches.borrow_mut();
                if let Some(point) = touches.at.get_mut(&event.pointer_id()) {
                    *point = (f64::from(event.client_x()), f64::from(event.client_y()));
                }
                touches
                    .pinch
                    .filter(|_| touches.at.len() >= 2)
                    .map(|(gap, from)| pinch_zoom(from, gap, touches.gap()))
            };
            if let Some(next) = pinched {
                if (next - current).abs() > 1e-3 {
                    set_scale.emit(next);
                }
                return;
            }
            if let Some((x, y, from_x, from_y)) = *drag.borrow() {
                let dx = (f64::from(event.client_x()) - x) / current;
                let dy = (f64::from(event.client_y()) - y) / current;
                pan.set((from_x + dx, from_y + dy));
            }
        })
    };
    let on_up = {
        let drag = drag.clone();
        let touches = touches.clone();
        let on_swipe = props.on_swipe.clone();
        Callback::from(move |event: PointerEvent| {
            *drag.borrow_mut() = None;
            let mut touches = touches.borrow_mut();
            touches.at.remove(&event.pointer_id());
            if touches.at.len() < 2 {
                touches.pinch = None;
            }
            // A lifted finger that went far enough sideways pages; a
            // cancelled one (the browser took the gesture) does not.
            if let Some((x, y)) = touches.swipe.take() {
                if event.type_() == "pointerup" {
                    let dx = f64::from(event.client_x()) - x;
                    let dy = f64::from(event.client_y()) - y;
                    if let Some(by) = swipe_step(dx, dy) {
                        on_swipe.emit(by);
                    }
                }
            }
        })
    };
    let zoom_in = {
        let set_scale = set_scale.clone();
        let current = *scale;
        Callback::from(move |_: MouseEvent| set_scale.emit(zoom_step(current, 1.0)))
    };
    let zoom_out = {
        let current = *scale;
        Callback::from(move |_: MouseEvent| set_scale.emit(zoom_step(current, -1.0)))
    };
    let shown = full.clone().or(preview);
    html! {
        <div class="viewer-photo" onwheel={on_wheel}>
            if let Some(url) = shown {
                <img
                    src={url}
                    alt={fc_text::media::display_name(&attachment.kind, attachment.name.as_deref()).into_owned()}
                    draggable="false"
                    class={classes!((*scale > 1.0).then_some("is-zoomed"))}
                    style={format!("transform:scale({:.3}) translate({:.1}px,{:.1}px)", *scale, pan.0, pan.1)}
                    ondblclick={on_double}
                    onpointerdown={on_down}
                    onpointermove={on_move}
                    onpointerup={on_up.clone()}
                    onpointercancel={on_up}
                />
            } else if !whole.failed {
                <p class="viewer-loading">{ t("Loading…") }</p>
            }
            if full.is_none() {
                { waiting_or_failed(&whole, t("Loading…")) }
            }
            <div class="viewer-zoom">
                <button class="secondary" onclick={zoom_out} disabled={*scale <= 1.0} aria-label={t("Zoom out")}>{ "−" }</button>
                <span>{ format!("{:.0}%", *scale * 100.0) }</span>
                <button class="secondary" onclick={zoom_in} disabled={*scale >= MAX_ZOOM} aria-label={t("Zoom in")}>{ "+" }</button>
            </div>
        </div>
    }
}

/// A video, in the browser's own player — once its bytes are here, which
/// for a long clip is a wait the poster fills.
#[function_component(VideoView)]
fn video_view(props: &ItemProps) -> Html {
    let attachment = &props.attachment;
    let whole = use_media_state(attachment.id, Variant::Original, true);
    let poster = use_media(attachment.id, Variant::Preview, attachment.has_preview);
    html! {
        <div class="viewer-video">
            if let Some(url) = whole.url.clone() {
                <video src={url} poster={poster.unwrap_or_default()} controls=true autoplay=true playsinline=true
                       data-playback="true" />
            } else {
                if let Some(poster) = poster {
                    <img src={poster} alt="" draggable="false" />
                }
                { waiting_or_failed(&whole, t("Loading video…")) }
            }
        </div>
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wasm_bindgen_test::*;

    use std::cell::RefCell;
    use std::rc::Rc;

    use gloo_timers::future::TimeoutFuture;
    use wasm_bindgen::closure::Closure;
    use web_sys::{BlobPropertyBag, CanvasRenderingContext2d, HtmlCanvasElement, ImageBitmap};

    use crate::fake_server::{Answer, FakeServer};
    use crate::live::{AppState, Live};

    #[derive(Properties, PartialEq)]
    struct TestViewerProps {
        loader: MediaLoader,
        items: Vec<Attachment>,
    }

    #[function_component(TestViewer)]
    fn test_viewer(props: &TestViewerProps) -> Html {
        let index = use_state(|| 0);
        let on_step = {
            let index = index.clone();
            Callback::from(move |next| index.set(next))
        };
        html! {
            <ContextProvider<MediaLoader> context={props.loader.clone()}>
                <Viewer items={props.items.clone()} index={*index} {on_step}
                    on_close={Callback::noop()} copy_images={true} />
            </ContextProvider<MediaLoader>>
        }
    }

    struct ClipboardWrite {
        clipboard: Clipboard,
        _write: Closure<dyn FnMut(Array) -> Promise>,
        payloads: Rc<RefCell<Vec<Promise>>>,
    }

    impl ClipboardWrite {
        fn record() -> Self {
            let clipboard = image_clipboard().expect("test browser has an image clipboard");
            let payloads = Rc::new(RefCell::new(Vec::new()));
            let captured = payloads.clone();
            let write = Closure::<dyn FnMut(Array) -> Promise>::new(move |items: Array| {
                let item: ClipboardItem = items.get(0).dyn_into().unwrap();
                let payload = item.get_type("image/png");
                captured.borrow_mut().push(payload.clone());
                payload
            });
            assert!(Reflect::set(clipboard.as_ref(), &"write".into(), write.as_ref()).unwrap());
            Self {
                clipboard,
                _write: write,
                payloads,
            }
        }
    }

    impl Drop for ClipboardWrite {
        fn drop(&mut self) {
            let _ =
                Reflect::delete_property::<Object>(self.clipboard.unchecked_ref(), &"write".into());
        }
    }

    fn mount_viewer(
        photos: &[(i64, bool)],
        loader: &MediaLoader,
    ) -> (HtmlElement, yew::AppHandle<TestViewer>) {
        let document = web_sys::window().unwrap().document().unwrap();
        let root: HtmlElement = document.create_element("div").unwrap().dyn_into().unwrap();
        document.body().unwrap().append_child(&root).unwrap();
        let items = photos
            .iter()
            .map(|&(id, has_preview)| Attachment {
                id,
                has_preview,
                kind: "photo".into(),
                ..Default::default()
            })
            .collect();
        let viewer = yew::Renderer::<TestViewer>::with_root_and_props(
            root.clone().into(),
            TestViewerProps {
                loader: loader.clone(),
                items,
            },
        )
        .render();
        (root, viewer)
    }

    fn loader() -> MediaLoader {
        MediaLoader::new(Live::new(
            AppState {
                token: Some("test".into()),
                ..Default::default()
            },
            Rc::new(|| {}),
        ))
    }

    fn blob(bytes: &[u8], mime: &str) -> Blob {
        let parts = Array::of1(&js_sys::Uint8Array::from(bytes));
        let options = BlobPropertyBag::new();
        options.set_type(mime);
        Blob::new_with_u8_array_sequence_and_options(&parts, &options).unwrap()
    }

    fn png(width: u32, height: u32) -> Blob {
        let window = web_sys::window().unwrap();
        let canvas: HtmlCanvasElement = window
            .document()
            .unwrap()
            .create_element("canvas")
            .unwrap()
            .dyn_into()
            .unwrap();
        canvas.set_width(width);
        canvas.set_height(height);
        let context: CanvasRenderingContext2d = canvas
            .get_context("2d")
            .unwrap()
            .unwrap()
            .dyn_into()
            .unwrap();
        context.set_fill_style_str("#c32756");
        context.fill_rect(
            1.0,
            1.0,
            f64::from(width.saturating_sub(1)),
            f64::from(height.saturating_sub(1)),
        );
        let url = canvas.to_data_url_with_type("image/png").unwrap();
        let base64 = url.split_once(',').unwrap().1;
        let bytes: Vec<u8> = window
            .atob(base64)
            .unwrap()
            .chars()
            .map(|byte| byte as u8)
            .collect();
        blob(&bytes, "image/png")
    }

    fn copy_button(root: &HtmlElement) -> HtmlElement {
        root.query_selector("button[aria-describedby=viewer-copy-status]")
            .unwrap()
            .unwrap()
            .dyn_into()
            .unwrap()
    }

    #[wasm_bindgen_test]
    async fn a_preview_cannot_write_to_the_clipboard() {
        let server = FakeServer::answering(|_| Answer::Hang);
        let clipboard = ClipboardWrite::record();
        let loader = loader();
        loader.seed(9711, Variant::Preview, png(2, 1));
        let (root, viewer) = mount_viewer(&[(9711, true)], &loader);
        TimeoutFuture::new(60).await;

        let button = copy_button(&root);
        assert!(button.has_attribute("disabled"));
        assert!(!root
            .text_content()
            .unwrap()
            .contains(t("Full image unavailable")));
        button.click();
        TimeoutFuture::new(50).await;
        assert!(clipboard.payloads.borrow().is_empty());
        assert_eq!(
            server.lines(&["/attachments/9711"]),
            ["GET /attachments/9711"]
        );
        viewer.destroy();
        root.remove();
    }

    #[wasm_bindgen_test]
    async fn an_animated_photo_has_no_copy_control() {
        use crate::encode::animation::testing::animated_png;

        let server = FakeServer::answering(|_| Answer::Hang);
        let loader = loader();
        let bytes = animated_png(8, 6, &[10, 20]);
        assert!(fc_text::pack::is_animated(&bytes));
        loader.seed(9715, Variant::Original, blob(&bytes, "image/png"));
        let (root, viewer) = mount_viewer(&[(9715, false)], &loader);
        TimeoutFuture::new(100).await;
        assert!(root
            .query_selector("button[aria-describedby=viewer-copy-status]")
            .unwrap()
            .is_none());
        assert!(server.lines(&["/attachments/9715"]).is_empty());
        viewer.destroy();
        root.remove();
    }

    #[wasm_bindgen_test]
    async fn an_evicted_original_cannot_write_or_restart_the_download() {
        let server = FakeServer::answering(|_| Answer::Hang);
        let clipboard = ClipboardWrite::record();
        let loader = loader();
        loader.seed(9712, Variant::Original, png(4, 3));
        let (root, viewer) = mount_viewer(&[(9712, false)], &loader);
        TimeoutFuture::new(60).await;

        let button = copy_button(&root);
        assert!(!button.has_attribute("disabled"));
        loader.clear();
        button.click();
        TimeoutFuture::new(60).await;
        assert!(copy_button(&root).has_attribute("disabled"));
        assert!(!root
            .text_content()
            .unwrap()
            .contains(t("Full image unavailable")));
        assert!(clipboard.payloads.borrow().is_empty());
        assert!(server.lines(&["/attachments/9712"]).is_empty());
        viewer.destroy();
        root.remove();
    }

    #[wasm_bindgen_test]
    async fn copy_captures_the_current_album_photo_until_the_payload_is_read() {
        let server = FakeServer::answering(|_| Answer::Hang);
        let clipboard = ClipboardWrite::record();
        let loader = loader();
        loader.seed(9713, Variant::Original, png(4, 3));
        loader.seed(9714, Variant::Original, png(9, 5));
        let (root, viewer) = mount_viewer(&[(9713, false), (9714, false)], &loader);
        TimeoutFuture::new(60).await;
        root.query_selector(".viewer-arrow.is-next")
            .unwrap()
            .unwrap()
            .dyn_into::<HtmlElement>()
            .unwrap()
            .click();
        TimeoutFuture::new(60).await;

        let button = copy_button(&root);
        assert!(!button.has_attribute("disabled"));
        button.click();
        assert_eq!(
            clipboard.payloads.borrow().len(),
            1,
            "write starts in the click"
        );
        let payload = clipboard.payloads.borrow()[0].clone();
        viewer.destroy();
        root.remove();
        loader.clear();

        let blob: Blob = JsFuture::from(payload).await.unwrap().dyn_into().unwrap();
        assert_eq!(blob.type_(), "image/png");
        let bitmap: ImageBitmap = JsFuture::from(
            web_sys::window()
                .unwrap()
                .create_image_bitmap_with_blob(&blob)
                .unwrap(),
        )
        .await
        .unwrap()
        .dyn_into()
        .unwrap();
        assert_eq!((bitmap.width(), bitmap.height()), (9, 5));
        let canvas: HtmlCanvasElement = web_sys::window()
            .unwrap()
            .document()
            .unwrap()
            .create_element("canvas")
            .unwrap()
            .dyn_into()
            .unwrap();
        canvas.set_width(bitmap.width());
        canvas.set_height(bitmap.height());
        let context: CanvasRenderingContext2d = canvas
            .get_context("2d")
            .unwrap()
            .unwrap()
            .dyn_into()
            .unwrap();
        context
            .draw_image_with_image_bitmap(&bitmap, 0.0, 0.0)
            .unwrap();
        assert_eq!(
            context.get_image_data(0.0, 0.0, 1.0, 1.0).unwrap().data().0[3],
            0
        );
        assert_eq!(
            context.get_image_data(1.0, 1.0, 1.0, 1.0).unwrap().data().0[3],
            255
        );
        bitmap.close();
        assert!(server
            .lines(&["/attachments/9713", "/attachments/9714"])
            .is_empty());
    }

    #[wasm_bindgen_test]
    fn a_pinch_scales_from_where_it_started_within_one_to_six() {
        assert_eq!(pinch_zoom(1.0, 100.0, 200.0), 2.0);
        assert_eq!(pinch_zoom(2.0, 100.0, 50.0), 1.0);
        assert_eq!(
            pinch_zoom(1.0, 100.0, 50.0),
            1.0,
            "never smaller than the window"
        );
        assert_eq!(pinch_zoom(3.0, 100.0, 900.0), MAX_ZOOM);
        assert_eq!(pinch_zoom(1.5, 0.0, 80.0), 1.5, "two fingers on one spot");
    }

    #[wasm_bindgen_test]
    fn a_sideways_swipe_pages_and_a_short_or_steep_one_does_not() {
        assert_eq!(swipe_step(-120.0, 10.0), Some(1), "to the left: the next");
        assert_eq!(
            swipe_step(120.0, -10.0),
            Some(-1),
            "to the right: the previous"
        );
        assert_eq!(swipe_step(-40.0, 0.0), None, "too short");
        assert_eq!(swipe_step(-100.0, 90.0), None, "more down than across");
    }

    #[wasm_bindgen_test]
    async fn tab_stays_in_the_viewer_and_closing_gives_the_focus_back() {
        let _server = FakeServer::answering(|_| Answer::Hang);
        let document = web_sys::window().unwrap().document().unwrap();
        let tile: HtmlElement = document
            .create_element("button")
            .unwrap()
            .dyn_into()
            .unwrap();
        document.body().unwrap().append_child(&tile).unwrap();
        tile.focus().unwrap();
        let loader = loader();
        loader.seed(9801, Variant::Preview, png(2, 1));
        let (root, viewer) = mount_viewer(&[(9801, true), (9802, false)], &loader);
        TimeoutFuture::new(60).await;

        let overlay: HtmlElement = root
            .query_selector(".viewer")
            .unwrap()
            .unwrap()
            .dyn_into()
            .unwrap();
        let active = || document.active_element().unwrap();
        assert_eq!(
            active(),
            *overlay.unchecked_ref::<web_sys::Element>(),
            "the viewer has it"
        );

        let focusable = overlay
            .query_selector_all("button:not([disabled])")
            .unwrap();
        let last: HtmlElement = focusable
            .item(focusable.length() - 1)
            .unwrap()
            .dyn_into()
            .unwrap();
        let first: HtmlElement = focusable.item(0).unwrap().dyn_into().unwrap();
        last.focus().unwrap();
        let tab = |shift: bool| {
            let init = web_sys::KeyboardEventInit::new();
            init.set_key("Tab");
            init.set_shift_key(shift);
            init.set_bubbles(true);
            init.set_cancelable(true);
            let event = web_sys::KeyboardEvent::new_with_keyboard_event_init_dict("keydown", &init)
                .unwrap();
            document
                .active_element()
                .unwrap()
                .dispatch_event(&event)
                .unwrap();
        };
        tab(false);
        assert_eq!(
            active(),
            *first.unchecked_ref::<web_sys::Element>(),
            "from the last, round to the first"
        );
        tab(true);
        assert_eq!(
            active(),
            *last.unchecked_ref::<web_sys::Element>(),
            "and back"
        );

        viewer.destroy();
        TimeoutFuture::new(0).await;
        assert_eq!(
            active(),
            *tile.unchecked_ref::<web_sys::Element>(),
            "back on the tile"
        );
        tile.remove();
        root.remove();
    }

    #[wasm_bindgen_test]
    fn zoom_goes_from_one_to_six_and_no_further() {
        assert_eq!(zoom_step(1.0, -1.0), 1.0, "never smaller than the window");
        assert!((zoom_step(1.0, 1.0) - 1.25).abs() < 1e-9);
        assert_eq!(zoom_step(5.5, 1.0), MAX_ZOOM);
        assert_eq!(zoom_step(MAX_ZOOM, 1.0), MAX_ZOOM);
        assert!((zoom_step(2.0, -1.0) - 1.6).abs() < 1e-9);
    }

    /// A photo the viewer cannot get says so where "Loading…" stood, with a
    /// button that asks once more (#254). It said "Loading…" for ever.
    #[wasm_bindgen_test]
    async fn a_photo_that_will_not_load_says_so_and_offers_another_try() {
        use crate::media::testing::QuickRetries;
        use std::cell::Cell;

        let _quick = QuickRetries::new(&[10, 10]);
        let serving = Rc::new(Cell::new(false));
        let server = {
            let serving = serving.clone();
            FakeServer::answering(move |_| {
                if serving.get() {
                    Answer::Bytes(200, vec![0x89, b'P', b'N', b'G'], "image/png")
                } else {
                    Answer::Nothing
                }
            })
        };
        let loader = loader();
        let (root, viewer) = mount_viewer(&[(9802, false)], &loader);
        let retry = || root.query_selector(".viewer-retry").unwrap();
        for _ in 0..200 {
            if retry().is_some() {
                break;
            }
            TimeoutFuture::new(10).await;
        }
        let button: HtmlElement = retry().expect("it gave up").dyn_into().unwrap();
        assert_eq!(
            button.text_content().unwrap_or_default(),
            Media::failure_words()
        );
        assert!(
            !root.text_content().unwrap().contains(t("Loading…")),
            "no longer says it is loading"
        );
        // The picture and Download each ran their own three tries.
        let before = server.lines(&["/attachments/9802"]).len();
        assert!(before >= 3, "{before}");
        let download = || -> HtmlElement {
            root.query_selector_all(".viewer-actions button")
                .unwrap()
                .values()
                .into_iter()
                .filter_map(|node| node.ok()?.dyn_into::<HtmlElement>().ok())
                .find(|button| button.text_content().as_deref() == Some(t("Download")))
                .expect("a Download button")
        };
        assert!(download().has_attribute("disabled"));

        serving.set(true);
        button.click();
        for _ in 0..200 {
            if root.query_selector(".viewer-photo img").unwrap().is_some() {
                break;
            }
            TimeoutFuture::new(10).await;
        }
        assert!(
            root.query_selector(".viewer-photo img").unwrap().is_some(),
            "drawn"
        );
        assert!(retry().is_none());
        assert_eq!(
            server.lines(&["/attachments/9802"]).len(),
            before + 1,
            "one request for the picture and Download together"
        );
        for _ in 0..100 {
            if !download().has_attribute("disabled") {
                break;
            }
            TimeoutFuture::new(10).await;
        }
        assert!(
            !download().has_attribute("disabled"),
            "Download came back with the picture"
        );
        viewer.destroy();
        root.remove();
    }
}
