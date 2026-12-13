# omarchy-remote-workspaces

Use a second machine's desktops from your laptop without a window in the way —
built for [Omarchy](https://omarchy.org) (Arch + Hyprland, Quickshell bar).

The remote PC's screen fills its own full-screen workspace, and the remote PC's
Hyprland workspaces show up as clickable numbers in your laptop's top bar: one
click switches the PC and jumps you straight to it. It is built on `wayvnc` on
the PC, an SSH tunnel, and TigerVNC on the laptop — no extra services installed
on the PC.

This repo has two parts that work together:

1. **The PC surface.** The PC's screen (wayvnc, then an ssh tunnel, then
   TigerVNC) fills its own ThinkBook workspace named `pc`. It's full screen,
   with no borders, gaps or rounded corners, and no animation, so switching
   there looks like being on the PC. While you're on `pc`, every key goes to
   the PC, Super shortcuts included. **CTRL + ALT + ESCAPE** brings you back to
   the ThinkBook. **F8** opens TigerVNC's own menu.
2. **The bar widget** (`ewener.remote-workspaces`). It shows the PC's
   workspaces in the ThinkBook bar. One click switches the PC to that
   workspace *and* jumps the ThinkBook to `pc`. Clicking the 󰍹 glyph jumps
   to `pc` without switching anything.

```
ThinkBook bar:  [ 1 2 3 4 5 ]  󰍹 1 2 3 4 5 6 7
                 local          the PC (HDMI-A-1) -> click = switch + show
```

## Requirements

- Both machines on Omarchy (Hyprland + the Quickshell bar). Tested on Omarchy
  4.5 (the remote PC) and 4.6 (the laptop).
- Key-based SSH from the laptop to the PC that works non-interactively
  (`ssh <user>@<pc>` with no password prompt).
- On the PC: `wayvnc` running (serving the session on `127.0.0.1:5900`), plus
  `jq`, `socat` and `hyprctl`.
- On the laptop: `tigervnc` (`vncviewer`).

The PC address defaults to `ewener@192.168.5.242`. Set your own with the
`host` widget setting and the `REMOTE_PC_HOST` env var (see below) — nothing
else is hard-coded.

## Install / activate on the laptop

Clone the repo and run the steps from inside it.

```bash
git clone https://github.com/ewener-daniil131/omarchy-remote-workspaces.git
cd omarchy-remote-workspaces
S="$PWD"

# 1. Bar widget. If it's already installed, this updates it in place and it
#    hot-reloads.
cp -r $S/remote-workspaces/. ~/.config/omarchy/plugins/remote-workspaces/
omarchy plugin validate ~/.config/omarchy/plugins/remote-workspaces
#    first install only:
#    omarchy plugin enable ewener.remote-workspaces && omarchy bar put ewener.remote-workspaces --after omarchy.workspaces

# 2. Surface supervisor
install -m 755 $S/thinkbook/bin/remote-pc-surface ~/.local/bin/remote-pc-surface

# 3. Hyprland rules, escape key and pass-through submap
cp $S/thinkbook/hypr/remote-pc.lua ~/.config/hypr/remote-pc.lua
#    In ~/.config/hypr/hyprland.lua, REPLACE the old line
#        o.window("TigerVNC", { workspace = "9" })
#    with
#        require("hypr.remote-pc")
#    (The old rule never matched anyway: under XWayland the viewer's class
#    is "Vncviewer".)

# 4. Autostart: add this line to ~/.config/hypr/autostart.lua
#        o.launch_on_start("remote-pc-surface")

# 5. Check the config, then apply it without logging out
Hyprland --verify-config -c ~/.config/hypr/hyprland.lua   # should print "config ok"
hyprctl reload
pkill -f "5905:127.0.0.1:5900"; pkill -x vncviewer        # stop the old remote-pc tunnel and viewer, if running
uwsm-app -- remote-pc-surface &                            # starts in the background on workspace "pc"
```

To go there: click a PC workspace number or the 󰍹 glyph in the bar.
To leave: CTRL + ALT + ESCAPE.

To stop the surface: `pkill -f remote-pc-surface`. It closes its tunnel and
viewer. To disable it for good, remove the autostart line and the `require`
line.

### How the surface behaves

- `remote-pc-surface` keeps exactly one copy running (flock). It loops
  through these steps:
  1. One ssh checks that the PC is up and that wayvnc is listening on
     127.0.0.1:5900.
  2. It opens a tunnel, local `127.0.0.1:5907` to the PC's `127.0.0.1:5900`,
     with ExitOnForwardFailure and keepalives of 5 s × 2.
  3. It starts `vncviewer 127.0.0.1::5907 -FullScreen=1 -FullScreenMode=Current
     -FullscreenSystemKeys=1 -RemoteResize=0 -ReconnectOnError=0
     -AlertOnFatalError=0 -SecurityTypes=None -Shared=1 -MenuKey=F8`.
     The last two flags matter for quiet failures: no error dialogs ever.
  4. When the viewer or the tunnel ends, it closes both, and the loop goes
     round again.
- **Backoff:** 5 s, doubling, up to 60 s. It goes back to 5 s after any
  session that lasted at least a minute. While the PC is offline it logs one
  line, not one per attempt. It sends no notifications. The log is
  `~/.local/state/remote-pc-surface.log`, wiped at start and capped at 1 MB.
- If you close the viewer through F8 → Exit, it comes back after the backoff.
  To stop it for real, use `pkill -f remote-pc-surface`.
- The window rule puts the viewer on `name:pc silent`. A reconnect never
  pulls you away from what you're doing on the ThinkBook.
- **Screen size:** the PC's HDMI-A-1 is 1920×1080 and the ThinkBook panel is
  1920×1200. With `force_zero_scaling` (Omarchy's default) the picture is
  1:1 and sharp, with a 60 px black band top and bottom. TigerVNC can't
  scale.
- **Keys:** TigerVNC runs under XWayland, and Hyprland has no XWayland
  keyboard grab, so `-FullscreenSystemKeys` on its own would let the
  ThinkBook keep Super. `remote-pc.lua` fixes this:
  - While `pc` is the active workspace *and* the viewer is on it, Hyprland
    switches to a submap `remote-pc` whose only bind is CTRL + ALT + ESCAPE.
  - Every other key falls through to the viewer, and so to the PC.
  - The submap is dropped as soon as you leave `pc`, or the viewer
    disappears. The keyboard can't get stuck on an empty workspace.
- `pc` is a *named* workspace. It doesn't take one of the ThinkBook's 1–10
  slots, and Omarchy's own workspace row and monitor-block logic ignore it.

## How the bar widget works

- `remote-workspaces/remote-ws` runs on the ThinkBook. It pipes
  `remote-ws-agent.sh` to the PC over ssh stdin (`ssh pc bash -s -- watch`).
  Nothing gets installed on the PC.
- On the PC, the agent finds `HYPRLAND_INSTANCE_SIGNATURE` itself, which plain
  `ssh pc hyprctl` does not do. It prints one JSON state line, then subscribes
  to Hyprland's `.socket2.sock` with `socat`, or `nc -U` if socat is missing.
  After every workspace, window or monitor event it prints a fresh line. Bursts
  are debounced to one line per 80 ms. With no events it sends a heartbeat
  every 20 s.
- All ssh calls share one connection (`ControlMaster=auto`,
  `ControlPath=~/.ssh/cm-remote-ws-%C`, `ControlPersist=120`). A click reuses
  that connection and takes about 40 ms.
- The widget mirrors the monitor that wayvnc captures (`wayvncctl -j output-list`,
  `captured: true`). If wayvnc isn't running, it mirrors the PC's focused monitor.
  You can also pin a monitor with the `monitor` setting. Omarchy gives each
  monitor its own block of 10 workspaces (the laptop panel has 1–10, HDMI-A-1
  has 11–20). The widget labels them 1–10 like the PC's own bar does: slots
  1–5 always show, plus any other workspace that exists. Bright numbers have
  windows, dim numbers are empty, and the highlighted number is the one shown.
- A click also focuses the local `name:pc` workspace when the viewer window
  is there (settings `localWorkspace`, default `"pc"`, and `jumpOnClick`,
  default `true`). If the viewer isn't running, the click only switches the PC.
- On the PC, a click runs `hyprctl dispatch 'o.workspaces.focus(<slot>, "<monitor>")'`
  on the PC. That's the same call the PC's own bar makes. If it fails, the
  agent tries `hl.dsp.focus({ workspace = "<id>" })` and then the legacy
  `dispatch workspace <id>`. Omarchy 4.5+ uses a Lua Hyprland config, where
  plain `hyprctl dispatch workspace N` fails with a Lua syntax error.

## When the PC is offline

- If ssh can't connect (5 s connect timeout) or the link dies (keepalive
  5 s × 2), the widget shows a dim 󰍹 glyph with the tooltip "PC offline —
  retrying". It reconnects with backoff: 3 s, doubling, up to 30 s. Clicking the
  glyph retries at once.
- To hide the widget completely while offline, set `"hideWhenOffline": true`.
- The bar never blocks. ssh runs in a Quickshell `Process`, and its stderr is
  thrown away. The widget sends no notifications and no error popups.
- If the PC is up but Hyprland isn't running, or the pinned monitor doesn't
  exist, the widget also shows the dim glyph, and its tooltip gives the reason.
- If the stream stays silent for 60 s (no heartbeat), the widget restarts it.
- When the ThinkBook disconnects, the PC side cleans up within about 20 s:
  the next heartbeat write fails, and the agent then kills its `socat`.

## Installing the bar widget alone (first time)

The laptop needs key-based `ssh <user>@<pc>` that works non-interactively
(BatchMode). The PC needs `jq`, `socat` and `hyprctl`.

```bash
# 1. Copy the plugin into place (from the cloned repo). Copy it; don't symlink
#    it — Omarchy refuses symlinks inside plugin folders.
cp -r remote-workspaces ~/.config/omarchy/plugins/remote-workspaces
omarchy plugin validate ~/.config/omarchy/plugins/remote-workspaces

# 2. Enable it, then put it on the bar after your own workspaces
omarchy plugin enable ewener.remote-workspaces
omarchy bar put ewener.remote-workspaces --after omarchy.workspaces

# 3. Optional settings (shell.json hot-reloads)
omarchy bar set ewener.remote-workspaces host ewener@192.168.5.242
omarchy bar set ewener.remote-workspaces monitor HDMI-A-1      # pin; default "" = wayvnc's output
omarchy bar set ewener.remote-workspaces hideWhenOffline true --json
omarchy bar set ewener.remote-workspaces showIcon false --json
```

The same layout entry written by hand in `~/.config/omarchy/shell.json`:

```json
"left": [
  { "id": "omarchy.menu" },
  { "id": "omarchy.workspaces" },
  { "id": "ewener.remote-workspaces", "host": "ewener@192.168.5.242", "monitor": "" }
]
```

To remove it: `omarchy plugin disable ewener.remote-workspaces`, then
`rm -r ~/.config/omarchy/plugins/remote-workspaces`.

## Manual checks from a terminal

```bash
P=~/.config/omarchy/plugins/remote-workspaces
bash $P/remote-ws state  ewener@192.168.5.242            # one JSON line
bash $P/remote-ws watch  ewener@192.168.5.242            # live stream, Ctrl-C to stop
bash $P/remote-ws switch ewener@192.168.5.242 13 HDMI-A-1  # switch PC HDMI to its slot 3
```

## Files

| File | Runs on | Purpose |
|---|---|---|
| `remote-workspaces/manifest.json` | ThinkBook | Plugin manifest (`ewener.remote-workspaces`, bar-widget) |
| `remote-workspaces/RemoteWorkspaces.qml` | ThinkBook | The bar widget |
| `remote-workspaces/remote-ws` | ThinkBook | ssh wrapper: argument validation, ControlMaster, timeouts |
| `remote-workspaces/remote-ws-agent.sh` | PC (piped via ssh) | State snapshot, event stream, switch |
| `remote-workspaces/i18n/{en,ru}.json` | ThinkBook | Tooltip strings |
| `thinkbook/bin/remote-pc-surface` | ThinkBook | Tunnel + chromeless viewer supervisor with backoff |
| `thinkbook/hypr/remote-pc.lua` | ThinkBook | Window/workspace rules, pass-through submap, CTRL+ALT+ESC escape |

## Feasibility: several PC workspaces live at once (not set up)

The idea: create headless outputs on the PC (`hyprctl output create
headless`), run one wayvnc per output (`wayvnc -o HEADLESS-n -S <sock>
127.0.0.1 590n`), and give each its own viewer on its own ThinkBook workspace.

**Verdict: technically possible on Hyprland 0.56 + wayvnc 0.10.2, but not
worth it as a permanent setup.**

- **Workspaces aren't windows.** A Hyprland workspace is shown on exactly
  one output. To see PC workspaces 3 and 5 live, they have to be *moved* to
  headless outputs. They then disappear from the PC's real monitors. In
  practice this makes the PC grow invisible extra monitors that exist only
  for the ThinkBook. It is not a live view of the PC's normal workspaces.
- **It clashes with Omarchy 4.5's per-monitor workspaces.** Each new output
  is added permanently to `~/.local/state/omarchy/monitor-workspaces` and
  gets a block of its own (21–30, 31–40, …). Every add or remove runs
  `reconcile`, which renumbers and moves workspaces between monitors. That is
  exactly the kind of permanent change to the PC this design avoids.
- **It doesn't survive.** Headless outputs vanish when Hyprland restarts or
  the PC reboots. Bringing them back would need config on the PC: monitor
  rules for `HEADLESS-*`, an `exec` to create them, and one wayvnc service
  per output, each with its own `-S` control socket and port. Without a
  serial number, Omarchy identifies a headless output only by its connector
  name, so outputs can come back in a different order and swap blocks.
- **GPU cost:** each headless output is a full extra render target on the
  PC's iGPU (AMD Vega, Cezanne), and each wayvnc adds its own capture and
  encode work. Two or three 1080p outputs are fine for desktop work. Video or
  games on them cost the same as on a real monitor.
- **Input:** the PC has one keyboard focus and one cursor. Typing in viewer B
  moves the PC's focus to output B. That works for one person moving between
  views, but there's no independent input per view. Cursor rendering on
  headless outputs needs `wayvnc -r`.
- **A cheaper alternative if two live screens are wanted:** `wayvnc -a`
  captures *all* real outputs (eDP-1 + HDMI-A-1) as one 3840×1080 desktop,
  which one viewer shows as two side-by-side screens. That needs no headless
  outputs and no Omarchy state changes, but TigerVNC can't scale it down to
  the ThinkBook's 1920 px width, so you'd scroll.

The current design (one live surface plus instant switching from the bar)
gives most of the "native desktops" feel with none of these costs.
