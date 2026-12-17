# Liquid Glass on iOS: the guides and Round (2026-12)

MATRIX-299. Sources, read 2026-12-16: Apple "Adopting Liquid Glass", "Applying
Liquid Glass to custom views", and the Human Interface Guidelines pages
Materials, Toolbars, Scroll views, Sheets, Search fields, Launching, Loading,
and Managing notifications.

| Guide rule | Round on iOS | Story |
|---|---|---|
| Use system bars with no custom background | The navigation bar and the bottom toolbar are system bars | ok |
| Glass is for the navigation layer, not for content | Rows and messages have no glass (hard rule 2) | ok |
| Do not put glass elements in layers | The sync line and the Undo note are plain text over the bottom toolbar | MATRIX-299 |
| A custom bar with content under it uses `safeAreaBar` | The list's message bar, the security banner, and the answers of the verification sheet | MATRIX-299 |
| Prefer the automatic scroll edge effect | No view sets a style. The timeline has a fixed fade, because `safeAreaBar` does nothing for its flipped view | ok, MATRIX-301 |
| Put a text field and its buttons on one glass layer | The composer is one glass container | MATRIX-301 |
| Corners are concentric with their container | The drawer uses `ConcentricRectangle`. Sheets have the system corners | MATRIX-299 |
| A sheet with nothing to save has Close, at the leading side | Settings and the media viewer have the system close button | MATRIX-299 |
| A resizable sheet has a grabber | The reaction picker asks for it, and the system shows it on the verification sheet | ok |
| Put search at the bottom when there is space | The search field is in the bottom toolbar on iPhone | ok, MATRIX-296 |
| The launch looks like the first screen | Placeholder rows in the chat list's bars | ok, MATRIX-297 |
| Say what loads when it takes long | "Connecting…" after 5 seconds | ok, MATRIX-297 |
| Keep text readable with Reduce Transparency | The system bars, the message bar, and the composer become opaque | ok |

Left: the line "Could not open chats" has its own glass over the launch shell.
It is not in the list's bar, because that shell takes no touch. At the largest
text size the answers of the verification sheet take most of its medium height,
and the sheet must be pulled up.
