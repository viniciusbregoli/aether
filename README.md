<div align="center">

<img src="assets/icon.png" width="128" height="128" alt="aether icon: tiled glass panes with a glowing focused pane">

# aether

**A tiling window manager for macOS with AeroSpace's model and Hyprland's look.**

Dwindle tiling, animated windows and a glowing border around the focused one, on a stock Mac with System Integrity Protection left on.

[![CI](https://github.com/viniciusbregoli/aether/actions/workflows/ci.yml/badge.svg)](https://github.com/viniciusbregoli/aether/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

</div>

## Why

[AeroSpace](https://github.com/nikitabobko/AeroSpace) gets the model right: workspaces that live in the window manager instead of macOS Spaces, keyboard-driven everything, no SIP changes. It also deliberately does no animations or borders. [Hyprland](https://hyprland.org) on Linux has the look, but only because it is the compositor. On macOS the WindowServer is the compositor, and a normal app can't restyle another app's windows.

aether takes AeroSpace's approach and adds the Hyprland feel within that limit: every effect is either a window move through the Accessibility API or a window aether draws itself. [`docs/blueprint.md`](docs/blueprint.md) has the reverse engineering behind it: how AeroSpace works, how yabai and JankyBorders draw their effects, and which ones are possible with SIP on.

## Features

- **Dwindle tiling**, Hyprland's default layout: each new window splits the focused one along its longer side. Accordion, master and scrolling layouts too, and resizing, from the keyboard or by dragging a window's edge.
- **Workspaces in memory**, 1-9 and A-Z. Windows of hidden workspaces are parked in a screen corner, the AeroSpace way, so switching is instant and doesn't touch macOS Spaces.
- **Multiple monitors**: each monitor shows its own workspace, and windows dragged to another monitor join the workspace shown there.
- **Animations**: windows glide to their new place, and switching workspaces slides them sideways.
- **Animated gradient border** around the focused window, and optional dimming of the inactive ones.
- **Menu bar controls** to switch workspaces, focus individual windows, move the focused window and edit settings.
- **Remembers your layout**: restart aether and every window goes back to its workspace.
- **New window where you are**: opening an app whose windows are all on other workspaces gives it a new window on the current one, instead of yanking you away. Apps can opt out (Zen does by default).
- **AeroSpace-compatible config**: bindings use AeroSpace's command names, so you can copy them from `~/.aerospace.toml`.

## Install

aether builds from source with Swift 6 (Xcode 16 or later).

```sh
git clone https://github.com/viniciusbregoli/aether.git
cd aether
swift build -c release
cp .build/release/aether ~/.local/bin/
```

Quit AeroSpace or any other tiling window manager first, since they would fight over the same windows and keys. Then run `aether`. The first run asks for Accessibility access for the app that launched it (your terminal); grant it and run it again.

To quit, press `alt-shift-semicolon` then `q`, use the menu bar item, or Ctrl-C. aether moves every parked window back on screen before exiting.

## Default keys

| Keys | Action |
|---|---|
| `alt-1..9`, `alt-<letter>` | switch workspace |
| `alt-shift-1..9`, `alt-shift-<letter>` | move the focused window to that workspace |
| `alt-shift-h/j/k/l` | swap with the neighbour in that direction |
| `alt-minus` / `alt-equal` | shrink / grow the focused window |
| `alt-slash` / `alt-comma` | dwindle / accordion layout |
| `alt-f` | fullscreen: the focused window, tiled or floating, fills the monitor's visible area (menu bar and Dock stay) without gaps; again to undo |
| `alt-tab` | previous workspace |
| `alt-shift-semicolon` | service mode: `esc` reload config, `r` reset layout, `f` toggle floating, `backspace` close other windows, `q` quit |

`alt-e`, `alt-f`, `alt-q` and `alt-w` are left out of the workspace keys: `alt-e` opens Finder and `alt-q` quits the focused app.

## Using the menu bar

Open **Aether 3** (the name changes with the current workspace). The checkmark marks the current Aether workspace. Monitor names identify the workspaces on display. **Empty workspaces** lists the other available destinations.

**Focus window** lists windows by workspace, including their app, window ID, title and layout. Choosing a window switches to its workspace if needed. **Move** names the app and ID it will move and keeps you on the current workspace. If focus changes before you choose a destination, Aether cancels the move and shows a message in the menu bar.

Aether workspaces are independent of macOS Spaces. A parked window can still appear on the active Space in a computer-use tool. Focus it through Aether and wait for the window to settle before clicking. Native fullscreen windows are marked **macOS fullscreen** and focusing one can switch Spaces.

**iPhone Mirroring** controls its own size. Aether moves it as a floating window, even when a saved layout or rule requests tiling. Use the app's View menu to change its scale. If the image was already stretched, try **Actual Size** once after starting the updated Aether. Aether has no record of the original aspect ratio.

## Configuration

| Layout | Appearance |
| --- | --- |
| ![Dwindle with 10 pt gaps and a 50 percent split](docs/layout.png) | ![Focused window border, gradient colors and inactive window dimming](docs/appearance.png) |

These are the [built-in defaults](Sources/AetherCore/DefaultConfig.swift). To try wider gaps, open **Layout**, change **Between windows** and press **Cmd+S**. **Screen margins** controls the space at the edges of the display.

Open **Aether > Settings…** to edit the global layout, appearance, motion, window behavior and workspace list. **Add running app** fills in a bundle ID. It lists menu bar apps too, but aether only manages windows while their app shows as a regular app, so an entry for one that stays a menu bar app has no effect. Press **Cmd+K** to search sections, **Cmd+S** to save and apply, or **Esc** to close. Outside a text field, **1** through **5** select sections and **?** shows shortcuts.

**Apply** validates the configuration and writes only the edited options to the same TOML file used by the CLI. If another editor changed the file, **Reload** reads it again. Workspace list changes take effect on restart. Floating app preferences apply to newly detected windows. Custom key bindings, window rules, monitor assignments and per-workspace overrides remain in the file and are preserved by Settings.

aether reads `~/.config/aether/config.toml` and writes the defaults there on first run. Keys you leave out fall back to the defaults, and a `[mode.<name>.binding]` table replaces that mode's default bindings. Reload with `alt-shift-semicolon` then `esc`.

```toml
gaps-inner = 10
gaps-outer = 10
animation-duration = 0.22          # 0 makes window movement immediate
border-width = 3
border-colors = ['#64d2ff', '#bf5af2', '#64d2ff']
floating-apps = ['com.apple.finder']
reuse-window-apps = ['app.zen-browser.zen']

[mode.main.binding]
    alt-1 = 'workspace 1'
    alt-shift-1 = 'move-node-to-workspace 1'
    alt-shift-h = 'move left'
    alt-minus = 'resize smart -50'
    alt-enter = 'exec-and-forget open -n -a Ghostty'
```

Appearance and workspace controls retain the existing defaults:

| Setting | Default | Behavior |
| --- | --- | --- |
| `animations-enabled` | `true` | Enable window movement animations and border rotation. |
| `animation-curve` | `'ease-out-cubic'` | Also accepts `'linear'` and `'ease-in-out-cubic'`. |
| `border-enabled` | `true` | Show the focused-window outline. Width zero also hides it. |
| `border-animation-enabled` | `true` | Rotate the gradient; false keeps it static. |
| `smart-border` | `false` | Hide the border while the focused window is the only tiled window of its workspace. Floating windows still get it. |
| `smart-gaps` | `false` | Drop the outer gaps while a workspace has a single tiled window, so it fills the screen. Floating windows don't count. |
| `dim-inactive` | `0.0` | Opacity from `0.0` to `1.0` of a layer covering every visible window except the focused one. `0` turns dimming off. |
| `dim-color` | `'#000000'` | Color of that layer, `#rrggbb` or `#rrggbbaa` (the alpha multiplies `dim-inactive`). |
| `default-layout` | `'dwindle'` | Also accepts `'accordion'`, `'master'` and `'scrolling'`. Manual and saved workspace layouts take precedence; reset-layout returns to this default. |
| `dwindle-split-ratio` | `0.5` | First/top/left child's fraction, from `0.1` to `0.9`. Saved and manually resized splits take precedence. |
| `master-ratio` | `0.55` | Master layout: the first window's share of the width, from `0.1` to `0.9`. Saved and manually resized ratios take precedence. |
| `scrolling-column-width` | `0.5` | Scrolling layout: each column's share of the width, from `0.1` to `1.0`. Saved and manually resized widths take precedence. |
| `workspace-auto-back-and-forth` | `false` | Selecting the current workspace returns to the previous one. Focus-driven switches are unaffected. |
| `focus-follows-mouse` | `false` | Moving the pointer over a window focuses it, on any monitor, and makes its workspace the current one. Only pointer movement triggers it, and menus, the Dock or another app's popup under the pointer block it. |

`animation-duration = 0` makes window movement immediate. `animations-enabled = false` also stops border rotation. In-flight animations keep their original timing and curve; disabling motion during reload finishes their moves, including parking outgoing windows. `border-colors` accepts a single color for a solid outline; `border-radius` rounds only the overlay, not the app's window. `dim-inactive` must be between 0 and 1, and the overlay corners use `border-radius`. Duration, width and radius must be finite and nonnegative, rotation seconds must be finite and positive, and the color list must not be empty.

These controls take ideas from [Hyprland's configuration](https://wiki.hypr.land/0.56.0/Configuring/), while retaining aether's TOML syntax and defaults. The [configuration reference](docs/hyprland-config-reference.md) maps every documented option family and lists the features that need more macOS work. The [visual references](docs/hyprland-inspiration.md) link to the researched dotfiles setups.

### Window rules

`[[on-window-detected]]` tables use AeroSpace's syntax, so rules can be copied from `~/.aerospace.toml`:

```toml
[[on-window-detected]]
    if.app-id = 'com.mitchellh.ghostty'
    if.app-name-regex-substring = 'ghostty'
    if.window-title-regex-substring = 'picture-in-picture'
    if.workspace = '3'
    run = ['layout floating', 'move-node-to-workspace 5']
    check-further-callbacks = false
```

- Every `if.*` condition is optional and they are ANDed. `app-id` is an exact bundle id; the two `*-regex-substring` conditions are case-insensitive regex searches. `if.workspace` is the workspace the window is about to land on, which is the current one.
- `run` takes `layout floating`, `layout tiling` and `move-node-to-workspace <name>`. Anything else, an unknown workspace or an invalid regex makes the config fail to load, naming the culprit.
- Rules run in order and the first match applies and stops, unless it sets `check-further-callbacks = true`. `floating-apps` is applied first, so a rule can override it with `layout tiling`.
- Rules only run on windows aether sees for the first time, not on windows restored from the saved layout. A window sent to another workspace goes there without switching your workspace.
- A window's title can still be empty when it first appears, so `window-title-regex-substring` rules can miss windows that set their title late.

### Workspace settings

`[workspace.<name>]` overrides `gaps-inner`, `gaps-outer` and `default-layout` for one workspace, like Hyprland's workspace rules. Keys you leave out use the global value, an unknown workspace name is a config error, and a layout chosen by hand on that workspace still wins over `default-layout`.

```toml
[workspace.3]
    gaps-inner = 0
    gaps-outer = 0
    default-layout = 'accordion'
```

### Layouts

Switch with `layout dwindle`, `layout accordion`, `layout master` or `layout scrolling` (the default bindings cover the first two; bind the others in `[mode.main.binding]`). The layout is per workspace.

- **Master** is Hyprland's master layout: the first window fills the left `master-ratio` of the width and the others stack on the right, sharing the height equally. `resize` moves the divider (growing the master or any stack window pushes it the right way) and the ratio is saved per workspace. `move` swaps with the neighbour in that direction.
- **Scrolling** is Hyprland's scrolling layout, as in niri and PaperWM: every window is a full-height column of `scrolling-column-width`, left to right. The view scrolls only as far as needed to show the focused column entirely, and stays put while the focused column is already visible. `move left/right` swaps with the previous/next column. `resize` changes the column width of the whole workspace (not one column), from `0.1` to `1.0` of the width, and it is saved per workspace. The scroll position itself is not saved.

Columns outside the screen keep their position on the strip. macOS may refuse to put a window fully off-screen and clamp it to the screen edge, so those columns can peek in at the sides until they are scrolled to.

Apps have a minimum window size, and macOS doesn't tell other apps what it is. When a tiled window refuses to shrink into its tile, aether learns the size it stopped at and moves the dividers to make room, so the first time a window is squeezed too far it overlaps its neighbour for about half a second. Your chosen ratio is kept and applies again once that window is gone. If an app's minimum gets smaller later (a closed sidebar, say), drag the window's edge or use `reset-layout` to measure it again. In the master layout this covers the divider, not the heights in the stack, and windows whose minimums don't fit on the screen together still overlap.

### Native fullscreen

A window in macOS fullscreen (the green button, or a video gone fullscreen) keeps its place in its workspace, as in AeroSpace. aether leaves it out of the layout while it is fullscreen, and switching to its workspace focuses it, which brings its fullscreen Space back. Switching away goes to the desktop even when the target workspace is empty. When the window leaves fullscreen it goes back to its workspace, also if you switched to another one during the exit animation.

### Multiple monitors

Each monitor shows one workspace, the AeroSpace way. `workspace <name>` on a hidden workspace opens it on its pinned monitor, or on the main monitor (the one with the menu bar) when it has no pin, no matter where it was shown before. It replaces the workspace shown there and takes focus; a workspace already shown on any monitor just takes focus. A newly connected monitor shows the first empty workspace, a monitor that comes back (after sleep, say) shows what it showed before, one that goes away takes its workspace into hiding, and the monitor assignments are saved with the layout.

`[workspace-to-monitor-force-assignment]` pins workspaces to a monitor, with AeroSpace's syntax. A value is a monitor number counting left to right from 1, `'main'`, `'secondary'` (the other monitor when there are exactly two), or a case-insensitive regex searched for in the monitor's name (System Settings > Displays shows it). A list tries each in order. A pinned workspace always opens on that monitor, and a newly connected monitor never picks a workspace pinned to another one. While no pattern matches a connected monitor, the workspace behaves as if it weren't pinned. Reloading the config moves workspaces already shown on the wrong monitor.

```toml
[workspace-to-monitor-force-assignment]
    1 = 'main'
    2 = 'main'
    A = 'built-in'
    B = ['dell', 'secondary']
```

`focus-monitor` and `move-node-to-monitor` take `left`, `right`, `up`, `down`, `next` or `prev`. `next` and `prev` go through the monitors left to right and always wrap; AeroSpace's `--wrap-around` flag is accepted and ignored. They have no default bindings, for example:

```toml
[mode.main.binding]
    alt-ctrl-h = 'focus-monitor left'
    alt-ctrl-l = 'focus-monitor right'
    alt-ctrl-shift-h = 'move-node-to-monitor left'
    alt-ctrl-shift-l = 'move-node-to-monitor right'
```

Dragging a window so that its center lands on another monitor moves it to that monitor's workspace. Workspace switches slide sideways unless that would carry windows across a neighbouring monitor; then they slide vertically, or not at all.

Commands: `workspace`, `move-node-to-workspace`, `focus-monitor`, `move-node-to-monitor`, `move`, `resize`, `layout`, `fullscreen`, `workspace-back-and-forth`, `exec-and-forget`, `mode`, `toggle-floating`, `reset-layout`, `close-all-windows-but-current`, `reload-config`, `quit`.

## Command line

`aether` with no arguments runs the window manager. With arguments it talks to the running instance over a Unix socket at `/tmp/aether-<username>.sock` (readable only by you), prints the reply and exits with the server's status. It does not need Accessibility access.

```sh
aether workspace 3                  # any command a binding accepts
aether layout accordion
aether list-workspaces              # every workspace name
aether list-workspaces --focused    # the current one
aether list-workspaces --occupied   # those with windows, plus the current one
aether list-windows                 # <window id> | <workspace> | <app> | <title>
aether list-windows --workspace 2
aether list-windows --focused       # windows of the current workspace
aether list-windows --json          # any list command as JSON, with ids, apps and visibility
aether --help
```

Scripts and agents should name windows by id instead of acting on the focused one, which is whatever was clicked last. These commands reply with one line of JSON, or an error and status 1 for an unknown window or workspace:

```sh
aether open-app "Google Chrome"             # new window on an empty hidden workspace
aether open-app --workspace Y com.mitchellh.ghostty
aether move-node-to-workspace --window-id 9338 X
aether focus --window-id 9338               # switches to its workspace; prints previous_workspace
aether workspace --exact 2                  # back there, ignoring workspace-auto-back-and-forth
aether close --window-id 9338
```

`open-app` takes an app name, bundle id or `.app` path. It picks the last workspace that is empty and shown on no monitor, opens the window there and replies once it exists (up to 10 seconds), so the window never shows up on your workspace and focus stays where it is. A running app gets a new window through its New Window menu item, which works while it stays in the background; an app without one is refused.

### Agents (MCP)

`aether mcp` serves the same commands as [Model Context Protocol](https://modelcontextprotocol.io) tools over stdin and stdout: `list_workspaces`, `list_windows`, `open_app`, `move_window`, `focus_window`, `switch_workspace` and `close_window`. Its instructions tell agents the rules: open apps with `open_app`, address windows by id, never take over your workspace, switch back after `focus_window`, and close only what they opened. Register it with your agent as a stdio server, for example:

```sh
claude mcp add aether -- aether mcp
```

Unknown commands print an error and exit with status 1, and so does any call while aether is not running. Starting a second aether prints a message and exits.

## How it works

- **Windows** are found and moved with the Accessibility API. The one private call is `_AXUIElementGetWindow`, which AeroSpace uses too, to get stable window ids.
- **Animations** write a window's position every display frame (about 0.2 ms per call) and its size only halfway through and at the end, because a resize makes the app relayout. This is the approach [glide](https://github.com/tmandry/glide) and [rift](https://github.com/acsandmann/rift) take, and it needs no SIP changes.
- **The border** is a transparent click-through window that follows the focused one, like [JankyBorders](https://github.com/FelixKratz/JankyBorders). Its rotating gradient runs in Core Animation, so it costs nothing per frame.
- **Dimming** uses one click-through overlay per inactive window, at normal window level and ordered directly above its window, so dialogs and popups of other windows still show on top. Overlays follow the animation frames and are re-ordered after every layout and focus change. The focus border is ordered the same way.
- **Layout state** is saved to `~/Library/Application Support/aether/state.json` after every change and matched back to live windows by id, then by app and title.

## Limitations

- Windows found when aether starts without saved state all go to the focused workspace, whatever monitor they are on.
- Switching from a macOS fullscreen window to an empty workspace leaves its fullscreen Space only on the main monitor, where aether's anchor window lives; on another monitor the fullscreen window stays in front.
- A window that is already in macOS fullscreen when aether starts is only seen once you visit its Space, since the Accessibility API only lists windows of the Spaces on screen.
- Effects on other apps' windows (rounded corners, blur, transparency) need SIP partly disabled, so aether doesn't do them.
- A window's own child windows (sheets, attached popovers) are in the same stack group, so an inactive window's overlay is drawn over them too.
- Opening an app on a workspace where it has no windows sends it cmd-N, so Cmd-Tab to such an app also opens a window, and apps where cmd-N means something else get that action.

## Credits

Built on what [AeroSpace](https://github.com/nikitabobko/AeroSpace) figured out about macOS window management, styled after [Hyprland](https://hyprland.org), with techniques from [yabai](https://github.com/asmvik/yabai), [JankyBorders](https://github.com/FelixKratz/JankyBorders), [glide](https://github.com/tmandry/glide) and [rift](https://github.com/acsandmann/rift).
