-- Remote PC as a native desktop on the ThinkBook.
--
-- The PC's screen (wayvnc -> ssh tunnel -> TigerVNC) lives on its own named
-- workspace, "pc", as one borderless, gapless tiled window that fills the space
-- UNDER the ThinkBook bar (not fullscreen), so the bar stays visible while the
-- PC fills the rest. A named workspace stays out of Omarchy's 1-10 row; the
-- remote-workspaces bar widget is its entry point.
--
-- While that workspace is shown with the viewer on it, Hyprland switches to a
-- submap with a single bind, so every other key (Super + 1..0, Super + Enter,
-- Alt + Tab, ...) falls through to the focused viewer and therefore the PC.
-- The submap alone routes the keys; the viewer does not grab system keys
-- itself (no -FullscreenSystemKeys), which keeps the handover clean.
--
-- Escape back to the ThinkBook: CTRL + ALT + ESCAPE (to the workspace you
-- came from). F8 opens TigerVNC's own menu (leave full screen, disconnect...).
--
-- Load from ~/.config/hypr/hyprland.lua with: require("hypr.remote-pc")

local PC_WORKSPACE = "pc"
local SUBMAP = "remote-pc"
local VIEWER = "^([Vv]ncviewer|TigerVNC)$"
local ESCAPE_KEYS = "CTRL + ALT + ESCAPE"

-- The viewer: on the PC workspace without stealing focus when it (re)connects.
-- It is a single tiled window, NOT fullscreen, so Hyprland keeps reserving room
-- for the bar and the ThinkBook bar stays visible; the viewer fills everything
-- under it. Nothing is drawn around the window.
o.window(VIEWER, {
  workspace = "name:" .. PC_WORKSPACE .. " silent",
  border_size = 0,
  rounding = 0,
  no_anim = true,
  no_blur = true,
  no_shadow = true,
  no_dim = true,
  opacity = "1 override 1 override",
})

-- Belt and braces in case the viewer ever leaves full screen (F8 menu).
hl.workspace_rule({
  workspace = "name:" .. PC_WORKSPACE,
  gaps_in = 0,
  gaps_out = 0,
  border_size = 0,
  no_border = true,
  no_rounding = true,
  no_shadow = true,
})

local function leave()
  hl.dispatch(hl.dsp.submap("reset"))
  hl.dispatch(hl.dsp.focus({ workspace = "previous_per_monitor" }))
end

hl.define_submap(SUBMAP, function()
  hl.bind(ESCAPE_KEYS, leave, { description = "Leave the remote PC" })
end)

-- Enter the pass-through submap only while the PC workspace is in front and
-- the viewer is actually on it, and drop it the moment either stops being
-- true, so the keyboard can never be stuck on an empty workspace.
local function sync()
  local workspace = hl.get_active_workspace()
  local wanted = workspace ~= nil and workspace.name == PC_WORKSPACE and (workspace.windows or 0) > 0
  local current = hl.get_current_submap()

  if wanted and current ~= SUBMAP then
    hl.dispatch(hl.dsp.submap(SUBMAP))
  elseif not wanted and current == SUBMAP then
    hl.dispatch(hl.dsp.submap("reset"))
  end
end

-- Window events fire while the window is still being set up or torn down, so
-- look again a moment later, when the workspace's window count is settled.
local function sync_soon()
  hl.timer(sync, { type = "oneshot", timeout = 50 })
end

hl.on("workspace.active", sync)
hl.on("monitor.focused", sync)
hl.on("window.open", sync_soon)
hl.on("window.destroy", sync_soon)
hl.on("window.move_to_workspace", sync_soon)
