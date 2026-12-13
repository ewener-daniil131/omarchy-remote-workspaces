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
-- TigerVNC can't scale, so it floats at the PC's exact resolution right under
-- the bar instead (1920x1080 / 1.5 = 1280x720), leaving a band at the bottom.
local TIGERVNC = "^([Vv]ncviewer|TigerVNC)$"
local TIGERVNC_SIZE = "1280 720"

-- The viewer: on the PC workspace without stealing focus when it (re)connects,
-- nothing drawn around it. Remmina is TILED: as the only window on a
-- workspace with no gaps it fills exactly the space under the bar, and a tiled
-- window gets no floating-window chrome. TigerVNC can't scale, so it floats
-- at a fixed 1:1 size instead.
local function viewer_rule(class, size)
  local tiled = size == nil
  o.window(class, {
    workspace = "name:" .. PC_WORKSPACE .. " silent",
    float = not tiled,
    tile = tiled or nil,
    size = size,
    move = (not tiled) and AREA_POS or nil,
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

viewer_rule(REMMINA, nil)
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

-- Screen-edge switching: the PC behaves like a monitor standing next to the
-- laptop. Push the mouse against the left edge of the screen and hold it
-- there for a moment: the PC slides in, with the cursor at its right edge.
-- Push against the PC's right edge to slide back, with the cursor at the
-- laptop's left edge. The PC sits on the LEFT because that's the side
-- Hyprland slides a named workspace in from, so the motion matches.
--
-- Nothing happens while a mouse button is held (dragging a scrollbar or a
-- window to the edge), or when the viewer isn't on the PC workspace.
-- Off by default. REMOTE_PC_EDGE: "left", "right" (motion won't match), or "off".
local EDGE_SIDE = os.getenv("REMOTE_PC_EDGE") or "off"
local EDGE_TICK_MS = 30
local EDGE_DWELL_MS = 200      -- how long to press against the edge
local EDGE_COOLDOWN_MS = 600   -- no new switch right after one
local BUTTONS = { 272, 273, 274 } -- left, right, middle (evdev codes)

local edge_held = 0

local function pc_workspace_ready()
  for _, ws in ipairs(hl.get_workspaces() or {}) do
    if ws.name == PC_WORKSPACE then return (ws.windows or 0) > 0 end
  end
  return false
end

local function button_down()
  for _, code in ipairs(BUTTONS) do
    if hl.is_key_down(code) then return true end
  end
  return false
end

local function edge_tick()
  local mon = hl.get_active_monitor()
  local pos = hl.get_cursor_pos()
  if mon == nil or pos == nil then return end
  local width = mon.width / mon.scale
  if mon.transform == 1 or mon.transform == 3 then width = mon.height / mon.scale end
  local left, right = mon.x, mon.x + width - 1

  local ws = mon.active_workspace
  local on_pc = ws ~= nil and ws.name == PC_WORKSPACE
  local at_left, at_right = pos.x <= left + 0.5, pos.x >= right - 0.5
  local toward_pc = (EDGE_SIDE == "left" and at_left) or (EDGE_SIDE == "right" and at_right)
  local back_home = (EDGE_SIDE == "left" and at_right) or (EDGE_SIDE == "right" and at_left)
  local pressing = (on_pc and back_home) or (not on_pc and toward_pc)

  if edge_held < 0 then edge_held = math.min(0, edge_held + EDGE_TICK_MS) return end
  if not pressing or button_down() then edge_held = 0 return end
  edge_held = edge_held + EDGE_TICK_MS
  if edge_held < EDGE_DWELL_MS then return end
  edge_held = -EDGE_COOLDOWN_MS

  if on_pc then
    leave()
    local x = (EDGE_SIDE == "left") and left + 2 or right - 2
    hl.dispatch(hl.dsp.cursor.move({ x = x, y = pos.y }))
  elseif pc_workspace_ready() then
    hl.dispatch(hl.dsp.focus({ workspace = "name:" .. PC_WORKSPACE }))
    local x = (EDGE_SIDE == "left") and right - 2 or left + 2
    hl.dispatch(hl.dsp.cursor.move({ x = x, y = pos.y }))
  end
end

if EDGE_SIDE == "left" or EDGE_SIDE == "right" then
  hl.timer(edge_tick, { type = "repeat", timeout = EDGE_TICK_MS })
end
