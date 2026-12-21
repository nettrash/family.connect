//! A message's menu and its "Who reacted" popover, from a keyboard and a
//! finger as well as a mouse (#236, part of #137).
//!
//! Where it opens: below the bubble by default, but UP from the ⋯ button
//! when the bubble sits in the lower half of its scrolling list, where a
//! downward menu was mostly out of sight — the newest message, the one a
//! menu is usually opened on. Either way it is no taller than the room it
//! has, and scrolls inside rather than run out of the list.
//!
//! How it is used: the attach and family menus' pattern. Opening it puts
//! the focus on its first item; the arrows walk the items, wrapping at the
//! ends; Escape or Tab closes it and gives the focus back to what opened
//! it; a click or tap outside it closes it.

use wasm_bindgen::JsCast;
use web_sys::{Element, HtmlElement};
use yew::prelude::*;

/// The least height a menu is given, however little room there is: a menu
/// squeezed to a sliver is worse than one the list scrolls under.
const LEAST_HEIGHT: f64 = 160.0;

/// Room kept between the menu and the edge of the list.
const MARGIN: f64 = 8.0;

/// Where a menu opened from `anchor` goes, in the bubble `holder`: its
/// inline style, or `None` for the stylesheet's own (below the bubble).
#[derive(Clone, Debug, PartialEq)]
pub struct Placement {
    pub up: bool,
    /// Distance from the bubble's bottom edge to the menu's — the top of the
    /// ⋯ button, for a menu that opens up.
    pub bottom: f64,
    pub max_height: f64,
}

impl Placement {
    /// The inline style that puts it there.
    pub fn style(&self) -> String {
        if self.up {
            format!(
                "top:auto;bottom:{:.0}px;max-height:{:.0}px",
                self.bottom, self.max_height
            )
        } else {
            format!("max-height:{:.0}px", self.max_height)
        }
    }
}

/// Where a menu goes, from the rectangles involved: the visible list
/// (`list_top`, `list_bottom`), the button it opens from (`anchor_top`,
/// `anchor_bottom`) and the bubble it is drawn in (`holder_bottom`).
/// Up when there is more room above the button than below the bubble.
pub fn placement(
    list_top: f64,
    list_bottom: f64,
    anchor_top: f64,
    holder_bottom: f64,
) -> Placement {
    let above = anchor_top - list_top - MARGIN;
    let below = list_bottom - holder_bottom - MARGIN;
    if above > below {
        Placement {
            up: true,
            bottom: (holder_bottom - anchor_top).max(0.0),
            max_height: above.max(LEAST_HEIGHT),
        }
    } else {
        Placement {
            up: false,
            bottom: 0.0,
            max_height: below.max(LEAST_HEIGHT),
        }
    }
}

/// Where a menu opened from `anchor` inside `holder` goes, measured now.
pub fn place(anchor: &Element, holder: &Element) -> Placement {
    let (list_top, list_bottom) = scroller(holder)
        .map(|list| {
            let rect = list.get_bounding_client_rect();
            (rect.top(), rect.bottom())
        })
        .unwrap_or_else(|| (0.0, viewport_height()));
    placement(
        list_top,
        list_bottom,
        anchor.get_bounding_client_rect().top(),
        holder.get_bounding_client_rect().bottom(),
    )
}

/// The nearest ancestor that scrolls — the chat's list, or the thread's.
fn scroller(from: &Element) -> Option<Element> {
    let window = web_sys::window()?;
    let mut at = from.parent_element();
    while let Some(element) = at {
        let scrolls = window
            .get_computed_style(&element)
            .ok()
            .flatten()
            .and_then(|style| style.get_property_value("overflow-y").ok())
            .is_some_and(|overflow| overflow == "auto" || overflow == "scroll");
        if scrolls {
            return Some(element);
        }
        at = element.parent_element();
    }
    None
}

fn viewport_height() -> f64 {
    web_sys::window()
        .and_then(|window| window.inner_height().ok())
        .and_then(|height| height.as_f64())
        .unwrap_or(800.0)
}

/// A key pressed in `menu`: the arrows walk its `items`; Escape and Tab
/// close it — `true` — and the caller gives the focus back to what opened
/// it. Tab does not go on by itself: the item it would go on from is gone
/// by the time the browser moves the focus, which then starts again at the
/// top of the page; from the ⋯ button the next Tab goes on as expected.
pub fn menu_key(event: &KeyboardEvent, menu: &NodeRef, items: &str) -> bool {
    match event.key().as_str() {
        "Escape" | "Tab" => {
            event.prevent_default();
            // The thread panel and the viewer close on Escape too; this
            // one is the menu's.
            event.stop_propagation();
            true
        }
        "ArrowDown" | "ArrowUp" => {
            event.prevent_default();
            let by = if event.key() == "ArrowDown" { 1 } else { -1 };
            // The menu's own node: Yew listens at the app's root, so the
            // event's current target is that, not the menu.
            if let Some(menu) = menu.cast::<Element>() {
                step(&menu, items, by);
            }
            false
        }
        _ => false,
    }
}

/// The focus to the next (`by` 1) or previous (-1) item, round the ends.
fn step(menu: &Element, items: &str, by: isize) {
    let Ok(list) = menu.query_selector_all(items) else {
        return;
    };
    let items: Vec<HtmlElement> = (0..list.length())
        .filter_map(|index| list.item(index))
        .filter_map(|node| node.dyn_into().ok())
        .collect();
    if items.is_empty() {
        return;
    }
    let active = web_sys::window()
        .and_then(|window| window.document())
        .and_then(|document| document.active_element());
    let at = items.iter().position(|item| {
        active
            .as_ref()
            .is_some_and(|active| active == item.unchecked_ref::<Element>())
    });
    let count = items.len() as isize;
    let next = (at.map_or(if by > 0 { -1 } else { 0 }, |at| at as isize) + by).rem_euclid(count);
    let _ = items[next as usize].focus();
}

/// The focus to the first of `items` inside `root`, once it is drawn.
pub fn focus_first(root: &NodeRef, items: &str) {
    if let Some(first) = root
        .cast::<Element>()
        .and_then(|root| root.query_selector(items).ok().flatten())
        .and_then(|element| element.dyn_into::<HtmlElement>().ok())
    {
        let _ = first.focus();
    }
}

/// The focus back on `node` after this event's redraw — the menu it was
/// in is gone by then, and a focus given now would go with it.
pub fn refocus(node: NodeRef) {
    refocus_or(None, node);
}

/// The focus back on `element` after this event's redraw, or on `fallback`
/// when that is gone too.
pub fn refocus_or(element: Option<HtmlElement>, fallback: NodeRef) {
    wasm_bindgen_futures::spawn_local(async move {
        gloo_timers::future::TimeoutFuture::new(0).await;
        let target = element
            .filter(|element| element.is_connected())
            .or_else(|| fallback.cast::<HtmlElement>());
        if let Some(target) = target {
            let _ = target.focus();
        }
    });
}

/// A touch screen with no hover, where ⋯ is always shown and a long press
/// opens a message's menu.
pub fn touch_only() -> bool {
    web_sys::window()
        .and_then(|window| window.match_media("(hover: none)").ok().flatten())
        .is_some_and(|query| query.matches())
}

#[cfg(test)]
mod tests {
    use super::*;
    use wasm_bindgen_test::*;

    #[wasm_bindgen_test]
    fn the_newest_message_opens_its_menu_upward_from_the_button() {
        // A list from 100 to 700; a bubble near its foot, ⋯ at 640–660.
        let at = placement(100.0, 700.0, 640.0, 668.0);
        assert!(at.up);
        assert_eq!(at.bottom, 28.0);
        assert_eq!(at.max_height, 532.0);
        assert_eq!(at.style(), "top:auto;bottom:28px;max-height:532px");
    }

    #[wasm_bindgen_test]
    fn a_message_near_the_top_opens_its_menu_downward() {
        let at = placement(100.0, 700.0, 180.0, 200.0);
        assert!(!at.up);
        assert_eq!(at.max_height, 492.0);
        assert_eq!(at.style(), "max-height:492px");
    }

    #[wasm_bindgen_test]
    fn a_menu_is_never_squeezed_below_its_least_height() {
        // A list 200 high with the bubble filling it: little room either way.
        let at = placement(0.0, 200.0, 120.0, 190.0);
        assert!(at.up);
        assert_eq!(at.max_height, LEAST_HEIGHT);
    }
}
