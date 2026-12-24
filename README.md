# AppKit host for Crystal

`require "appkit"` exposes scoped `AppKit::MetalWindow.open(width, height, title)`. The window provides `poll_events`, `framebuffer_size`, and `present(Metal::Texture)`. It uses backing-pixel dimensions and presents through CAMetalLayer. Calls belong on the process main thread.

This macOS host depends on `metal`, with no Garnet dependency. A small Objective-C++ bridge is built during shard installation. The [Garnet example](../renderer-metal/examples/primitives.cr) demonstrates explicit renderer ownership and borrowed native texture presentation. This is not an iOS host.

## Input, focus and logical size

`poll_events` collects native input. Read it with `each_event`, which yields
`AppKit::Event` values: key down/up/repeat with the macOS virtual key code
and `Modifiers`, mouse down/up/move with button number and content-view
position in points (top-left origin), scroll deltas in lines, typed
characters, focus changes and pointer exit. Key events are consumed so
AppKit doesn't beep.

Set `window.text_input_rect = {x, y, width, height}` in top-left window
points while editing. Move it with the caret and set it to `nil` on blur.
A Text event with `preedit` replaces the visible composition. An empty
preview clears it. Only `character` commits text. The input method owns
navigation and confirmation keys while marked text is active. AppKit sees
the marked range in UTF-16 units and has no access to surrounding text.

Mouse events also carry the pointing device: `pointer_type` (`Mouse`, `Pen`
or `Eraser`), `pressure` (0 to 1), pen `tilt_x`/`tilt_y` in degrees (-90 to
90, positive right and toward the user, as in W3C Pointer Events; NSEvent's
-1..1 tilt scaled by 90 with Y flipped) and `in_range`. A tablet pen whose
pressure or tilt changes without moving reports a zero-delta `MouseMove`,
and leaving the tablet's proximity reports a `MouseMove` with `in_range`
false. `feed(ns_event)` translates a synthetic `NSEvent` (for example a
tablet sample built from a `CGEvent`, which arrives without a window) as if
the window had received it; the specs use it in place of tablet hardware.

The title-bar close button sets `close_requested?` (and `poll_events`
returns `false`) without closing the window, so the owner controls teardown.
`logical_size` reports the content size in points, `scale` the backing scale,
and `focused?`/`iconified?` the window state. `wait_events(timeout)` sleeps
until input arrives. `AppKit.clipboard` reads and writes pasteboard text.
`garnet-engine/desktop` maps these to `Garnet::Input::Devices`.
