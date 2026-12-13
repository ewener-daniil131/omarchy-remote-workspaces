-- Remote PC as a native desktop on the ThinkBook.
--
-- The PC's screen (wayvnc -> ssh tunnel -> Remmina, or TigerVNC as a
-- fallback) lives on its own named workspace, "pc", as one borderless window
-- that fills the space UNDER the ThinkBook bar (not fullscreen), so the bar
-- stays visible while the PC fills the rest. A named workspace stays out of
-- Omarchy's 1-10 row; the remote-workspaces bar widget is its entry point.
--
-- While that workspace is shown with the viewer on it, Hyprland switches to a
-- submap with a single bind, so every other key (Super + 1..0, Super + Enter,
-- Alt + Tab, ...) falls through to the focused viewer and therefore the PC.
-- The submap alone routes the keys; the viewer grabs nothing itself (a
-- keyboard grab would also swallow the escape key below).
--
-- Escape back to the ThinkBook: CTRL + ALT + ESCAPE (to the workspace you
-- came from).
--
-- Load from ~/.config/hypr/hyprland.lua with: require("hypr.remote-pc")

local PC_WORKSPACE = "pc"
local SUBMAP = "remote-pc"
local ESCAPE_KEYS = "CTRL + ALT + ESCAPE"

-- Geometry, in logical pixels (ThinkBook 1920x1200 panel at scale 1.5 =
-- 1280x800; the Omarchy bar reserves 26 at the top). Check yours with:
--   hyprctl monitors -j | jq '.[] | {width, height, scale, reserved}'
-- Area under the bar = (width / scale) x (height / scale - reserved top).
local AREA_POS = "0 26"
local AREA_SIZE = "1280 774"

-- Remmina scales the PC picture to its window without keeping the aspect
-- ratio, so it fills the whole area under the bar (a 1920x1080 PC gets
-- stretched ~7% vertically to 1920x1161 physical pixels).
local REMMINA = "^org\\.remmina\\.Remmina$"
-- The PC's own bar (top 26 px at its scale 1.25 = ~33 of its 1080 rows) is
-- redundant here: the ThinkBook bar already shows the PC's workspaces. So the
-- Remmina window starts a little higher and is a little taller, which slides
-- the PC's bar under the ThinkBook bar (a layer above windows) while the
-- bottom of the picture still lands exactly on the bottom edge:
--   H = 774 * 1080 / (1080 - 33) = 799,  y = 26 + 774 - H = 1
-- Set REMMINA_POS = AREA_POS and REMMINA_SIZE = AREA_SIZE to show it again.
local REMMINA_POS = "0 1"
local REMMINA_SIZE = "1280 799"
-- TigerVNC can't scale, so it floats at the PC's exact resolution right under
-- the bar instead (1920x1080 / 1.5 = 1280x720), leaving a band at the bottom.
local TIGERVNC = "^([Vv]ncviewer|TigerVNC)$"
local TIGERVNC_SIZE = "1280 720"

-- The viewer: on the PC workspace without stealing focus when it (re)connects,
-- floating at a fixed spot, nothing drawn around it.
local function viewer_rule(class, size, pos)
  o.window(class, {
    workspace = "name:" .. PC_WORKSPACE .. " silent",
    float = true,
    size = size,
    move = pos or AREA_POS,
    border_size = 0,
    rounding = 0,
    no_anim = true,
    no_blur = true,
    no_shadow = true,
    no_dim = true,
    opacity = "1 override 1 override",
    -- Remmina runs in its own "fullscreen" view mode (the only mode where its
    -- toolbar can be switched off completely); Hyprland ignores the request,
    -- so the window stays floating here under the bar instead of covering it.
    suppress_event = "fullscreen maximize",
  })
end

viewer_rule(REMMINA, REMMINA_SIZE, REMMINA_POS)
viewer_rule(TIGERVNC, TIGERVNC_SIZE)

-- No gaps or borders on the PC workspace either.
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
