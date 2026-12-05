# The quick reactions and the reader's habits (issue #135)

Written 4 December 2026 against `v1.4`.

The quick row offered six fixed emoji and "More reactions…". It now also offers what this reader
actually uses: the emoji they used **last**, then up to **three** they use **most**. The six stay
first and never move. Nothing changes on the wire, and nothing leaves the device.

## The rule

Each client keeps a usage record: a list of emoji with a count, most recent first.

- **What is counted.** A reaction the reader *sets* from the quick row or from the full picker.
  Taking a reaction off is not a use. A chip tap, a double tap and "Remove reaction" are not counted.
- **Which emoji.** Only an emoji in the reaction catalogue that is not one of the six. The six are
  offered anyway, so counting them would only push other emoji out. Variants resolve to the
  catalogue's exact sequence, as the recents do.
- **One more use.** The emoji moves to the front and its count goes up by one. The record keeps 32
  emoji; the least recently used falls off the end.
- **What the row adds.** The first emoji in the record, then the three with the highest counts
  among the rest. Between two used equally often, the one used more recently comes first.
- **The row.** The six, then those (at most four), then the reader's current reaction on this
  message if it is none of them, then "More reactions…".

The recents of the full picker (#116) are a separate list and are unchanged.

## Where it lives

The reference is `fc_text::emoji_search::{usage_with, quick_extras}` and
`fc_text::emoji::capsule_emojis`. `win/tools/board-oracle` prints its vectors into the `capsule` and
`reaction_usage` sections of `chat-vectors.json`, which the Windows and Linux suites read. The Swift
and Kotlin suites carry the same cases by hand.

The record is stored beside the recents on every client, per server and account, and is cleared
whenever they are: at sign-out, on a server change and for another account.

| Client | Record | Row |
| --- | --- | --- |
| iOS | `UserDefaults` | The long-press capsule, which scrolls when it is wider than the screen |
| macOS | `UserDefaults` | The "React" submenu |
| Android | DataStore | The long-press capsule, which already scrolled |
| Windows | `meta` in the cache | The "React" submenu |
| Linux | `meta` in the cache | The row at the top of the message menu |
| Web | `localStorage`, per account | The row at the top of the message menu, which wraps |

The web client was added in #152. Its origin is its server, so its record is kept per account only.
