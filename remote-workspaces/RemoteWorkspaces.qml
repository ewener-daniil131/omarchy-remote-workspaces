import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Mirrors the Hyprland workspaces of a remote PC (the monitor wayvnc is
// capturing, by default) and switches them on click.
//
// One long-lived ssh streams state lines from the PC's Hyprland event socket
// (see remote-ws-agent.sh); clicks reuse that ssh connection. When the PC is
// unreachable the widget shows a dim monitor glyph (or hides, with
// "hideWhenOffline": true) and retries with backoff; it never notifies.
//
// Settings (shell.json layout entry):
//   host            "ewener@vivobook.lan"   ssh destination
//   monitor         ""                       remote connector; "" = wayvnc's output, else focused
//   hideWhenOffline false
//   showIcon        true                     monitor glyph in front of the numbers
//   localWorkspace  "pc"                     local named workspace holding the VNC surface
//   jumpOnClick     true                     a click also brings that workspace up
//   modeCommand     "~/.local/bin/remote-pc-mode"  right-click on the glyph runs "<it> toggle"
//   displayOutput   "RDISP"                  the PC's virtual output in display mode
//
// Modes (thinkbook/bin/remote-pc-mode), right-click the glyph to switch:
// "mirror" (default) shows the PC's own screen on the "pc" workspace;
// "shared" is for when the machines sit side by side: one mouse, keyboard and
// clipboard for both, cursor crosses the screen edge (shared-desk).
// "display" (not on the toggle) makes this laptop an extra monitor of the PC;
// the numbers are then the workspaces of the PC's virtual output.
//
// One click = the PC switches workspace AND the ThinkBook jumps to the local
// workspace showing the PC (only when the viewer window is actually there).
BarWidget {
  id: root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string host: {
    var value = String(root.setting("host", "ewener@vivobook.lan"))
    return /^[A-Za-z0-9_][A-Za-z0-9._@-]{0,127}$/.test(value) ? value : ""
  }
  readonly property string wantedMonitor: {
    var value = String(root.setting("monitor", ""))
    return /^[A-Za-z0-9._-]{0,32}$/.test(value) ? value : ""
  }
  readonly property bool hideWhenOffline: root.setting("hideWhenOffline", false) === true
  readonly property bool showIcon: root.setting("showIcon", true) !== false
  readonly property string localWorkspace: {
    var value = String(root.setting("localWorkspace", "pc"))
    return /^[A-Za-z0-9_-]{1,32}$/.test(value) ? value : ""
  }
  readonly property bool jumpOnClick: root.setting("jumpOnClick", true) !== false
  readonly property string modeCommand: {
    var value = String(root.setting("modeCommand", Quickshell.env("HOME") + "/.local/bin/remote-pc-mode"))
    return /^\/[A-Za-z0-9._\/-]{1,255}$/.test(value) ? value : ""
  }
  readonly property string displayOutput: {
    var value = String(root.setting("displayOutput", "RDISP"))
    return /^[A-Za-z0-9_-]{1,16}$/.test(value) ? value : "RDISP"
  }

  // ------------------------------------------------------------------- mode
  property string mode: "mirror"
  readonly property bool displayMode: root.mode === "display"
  readonly property bool sharedMode: root.mode === "shared"
  readonly property string watchedMonitor: root.displayMode ? root.displayOutput : root.wantedMonitor

  FileView {
    id: modeFile
    property bool missing: true
    path: Quickshell.env("HOME") + "/.local/state/remote-pc-mode"
    watchChanges: true
    printErrors: false
    onLoaded: { missing = false; var m = String(text()).trim(); root.mode = (m === "display" || m === "shared") ? m : "mirror" }
    onLoadFailed: { missing = true; root.mode = "mirror" }
    onFileChanged: reload()
  }

  // A file that doesn't exist yet can't be watched: poll until it appears.
  Timer {
    interval: 5000
    repeat: true
    running: modeFile.missing
    onTriggered: modeFile.reload()
  }

  Process {
    id: modeToggler
    stdout: StdioCollector {}
    stderr: StdioCollector {}
    onExited: modeFile.reload()
  }

  function toggleMode() {
    if (!root.modeCommand || modeToggler.running) return
    root.mode = root.mode === "mirror" ? "shared" : "mirror"   // optimistic; the file confirms
    modeToggler.command = [root.modeCommand, "toggle"]
    modeToggler.running = true
  }

  // The local workspace with the VNC surface, if it exists and holds a window.
  function surfaceWorkspace() {
    if (!root.localWorkspace) return null
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var workspace = values[i]
      if (workspace.name === root.localWorkspace && workspace.toplevels && workspace.toplevels.values.length > 0)
        return workspace
    }
    return null
  }

  function jumpToSurface() {
    if (!root.jumpOnClick || root.surfaceWorkspace() === null) return
    Hyprland.dispatch("hl.dsp.focus({ workspace = \"name:" + root.localWorkspace + "\" })")
  }

  readonly property string script: decodeURIComponent(String(Qt.resolvedUrl("remote-ws")).replace(/^file:\/\//, ""))

  // ------------------------------------------------------------------ state
  property bool online: false
  property string problem: ""          // last error tag from the agent, if any
  property string remoteMonitor: ""
  property int active: -1
  property var entries: []              // [{ id, slot, windows, guest }]
  property int pendingActive: -1        // optimistic highlight after a click

  // ---------------------------------------------------------------- parsing
  function safeName(value) {
    var text = String(value || "")
    return /^[A-Za-z0-9._-]{1,32}$/.test(text) ? text : ""
  }

  function handleLine(line) {
    if (!line || line.length > 16384) return
    var data
    try { data = JSON.parse(line) } catch (e) { return }
    if (!Util.isPlainObject(data)) return
    root.lastLine = Date.now()
    if (data.hb === true) return

    if (data.ok !== true) {
      root.online = false
      root.problem = root.safeName(data.error)
      return
    }

    var list = Array.isArray(data.workspaces) ? data.workspaces.slice(0, 40) : []
    var next = []
    for (var i = 0; i < list.length; i++) {
      var item = list[i]
      var id = Util.isPlainObject(item) ? Number(item.id) : NaN
      if (!Number.isInteger(id) || id < 1 || id > 999) continue
      next.push({
        id: id,
        slot: (id - 1) % 10 + 1,
        windows: Math.max(0, Math.min(999, Number(item.windows) || 0)),
        guest: item.guest === true
      })
    }

    var activeId = Number(data.active)
    root.entries = next
    root.active = Number.isInteger(activeId) ? activeId : -1
    root.pendingActive = -1
    root.remoteMonitor = root.safeName(data.monitor)
    root.problem = ""
    root.online = true
    root.retryDelay = root.minRetry
  }

  // ---------------------------------------------------------------- watcher
  readonly property int minRetry: 3000
  readonly property int maxRetry: 30000
  property int retryDelay: minRetry
  property double lastLine: 0
  property bool stopping: false
  property bool reconnectNow: false

  function startWatch() {
    if (!root.host || watcher.running) return
    root.lastLine = Date.now()
    watcher.command = ["bash", root.script, "watch", root.host, root.watchedMonitor]
    watcher.running = true
  }

  function restartWatch() {
    retryTimer.stop()
    if (watcher.running) {
      root.reconnectNow = true
      watcher.running = false    // onExited reconnects
    } else {
      root.retryDelay = root.minRetry
      root.startWatch()
    }
  }

  Process {
    id: watcher
    stdout: SplitParser { onRead: function(line) { root.handleLine(line) } }
    stderr: StdioCollector {}     // swallowed: ssh errors never reach the user
    onExited: {
      root.online = false
      if (root.stopping) return
      if (root.reconnectNow) {
        root.reconnectNow = false
        root.retryDelay = root.minRetry
        Qt.callLater(root.startWatch)
        return
      }
      retryTimer.interval = root.retryDelay
      retryTimer.start()
      root.retryDelay = Math.min(root.maxRetry, root.retryDelay * 2)
    }
  }

  Timer {
    id: retryTimer
    repeat: false
    onTriggered: root.startWatch()
  }

  // The agent sends a heartbeat every 20 s; a stream silent for 60 s is
  // stuck (ssh keepalives should catch it first) and gets restarted.
  Timer {
    interval: 15000
    repeat: true
    running: watcher.running
    onTriggered: if (Date.now() - root.lastLine > 60000) root.restartWatch()
  }

  onHostChanged: root.restartWatch()
  onWatchedMonitorChanged: root.restartWatch()
  Component.onCompleted: root.startWatch()
  Component.onDestruction: {
    root.stopping = true
    retryTimer.stop()
    if (watcher.running) watcher.running = false
  }

  // --------------------------------------------------------------- switching
  property int queuedSwitch: -1

  function switchTo(id) {
    if (!root.online || !root.host) return
    root.pendingActive = id
    if (switcher.running) {
      root.queuedSwitch = id
      return
    }
    switcher.command = ["bash", root.script, "switch", root.host, String(id), root.remoteMonitor || root.watchedMonitor]
    switcher.running = true
  }

  Process {
    id: switcher
    stdout: StdioCollector {}
    stderr: StdioCollector {}
    onExited: function(exitCode) {
      if (exitCode !== 0) root.pendingActive = -1
      if (root.queuedSwitch > 0) {
        var next = root.queuedSwitch
        root.queuedSwitch = -1
        Qt.callLater(function() { root.switchTo(next) })
      }
    }
  }

  // ------------------------------------------------------------------- view
  readonly property int shownActive: root.pendingActive > 0 ? root.pendingActive : root.active
  readonly property bool hidden: !root.online && root.hideWhenOffline

  function iconTooltip() {
    var hint = "\n" + strings.t(root.sharedMode ? "tooltip.modeShared" : (root.displayMode ? "tooltip.modeDisplay" : "tooltip.modeMirror"))
    if (root.online) return strings.t("tooltip.online").arg(root.remoteMonitor || "?") + hint
    if (root.displayMode && root.problem === "monitor-not-found") return strings.t("tooltip.displayStarting") + hint
    if (root.problem === "hyprland-not-running") return strings.t("tooltip.noHyprland")
    if (root.problem === "monitor-not-found") return strings.t("tooltip.noMonitor").arg(root.wantedMonitor || "?")
    return strings.t("tooltip.offline")
  }

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  visible: !root.hidden
  implicitWidth: root.hidden ? 0 : grid.implicitWidth + trailingGap
  implicitHeight: root.hidden ? 0 : grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : (root.online ? root.entries.length : 0) + 1
    columnSpacing: root.vertical ? 0 : Style.space(1)
    rowSpacing: root.vertical ? Style.space(2) : 0

    // Monitor glyph: marks the group as the PC's, dims when offline, and
    // forces a reconnect when clicked.
    WidgetButton {
      bar: root.bar
      visible: root.showIcon || !root.online
      text: root.sharedMode ? "󰍽" : (root.displayMode ? "󰍺" : "󰍹")
      active: root.sharedMode
      dimmed: !root.online
      fixedWidth: root.vertical ? root.barSize : -1
      fixedHeight: root.barSize
      tooltipText: root.iconTooltip()
      onPressed: function(button) {
        if (button === Qt.RightButton) { root.toggleMode(); return }
        if (root.online) root.jumpToSurface()
        else root.restartWatch()
      }
    }

    Repeater {
      model: root.online ? root.entries : []

      WidgetButton {
        required property var modelData
        required property int index

        readonly property bool shown: modelData.id === root.shownActive
        readonly property bool occupied: modelData.windows > 0
        readonly property bool firstGuest: modelData.guest && index > 0 && !root.entries[index - 1].guest

        Layout.leftMargin: firstGuest && !root.vertical ? Style.space(6) : 0
        Layout.topMargin: firstGuest && root.vertical ? Style.space(6) : 0

        bar: root.bar
        text: modelData.guest ? String(modelData.id) : (modelData.slot === 10 ? "0" : String(modelData.slot))
        active: shown
        opacity: occupied || shown ? 1 : 0.5
        horizontalMargin: 6
        verticalPadding: 6
        fixedWidth: root.vertical ? root.barSize : Style.space(20)
        fixedHeight: root.barSize
        tooltipText: strings.t("tooltip.workspace").arg(text)
        onPressed: function() {
          if (!shown) root.switchTo(modelData.id)
          root.jumpToSurface()
        }
      }
    }
  }
}
