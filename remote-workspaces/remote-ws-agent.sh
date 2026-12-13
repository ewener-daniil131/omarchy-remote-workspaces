#!/bin/bash
# remote-ws-agent.sh — runs ON THE REMOTE PC, fed over ssh stdin:
#
#   ssh pc bash -s -- watch  [monitor]       < remote-ws-agent.sh
#   ssh pc bash -s -- switch <id> [monitor]  < remote-ws-agent.sh
#   ssh pc bash -s -- state  [monitor]       < remote-ws-agent.sh
#
# Nothing is installed on the PC. Needs hyprctl + jq there (both ship with
# Omarchy); socat or `nc -U` for the live event stream.
#
# watch: prints one JSON line with the workspace state of the mirrored monitor,
#        then a fresh line after every relevant Hyprland event (debounced),
#        until Hyprland's event socket closes. Exit codes: 2 = Hyprland not
#        running, 3 = no socket reader, 0 = stream ended.
# switch: shows workspace <id> on the mirrored monitor.
#
# The mirrored monitor is: the [monitor] argument if given, else the output
# wayvnc is capturing, else the focused monitor.

main() {
  exec </dev/null   # never let a child eat the rest of the piped script
  set -o pipefail

  local runtime="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  # Newest Hyprland instance that still has its sockets.
  local sig="" dir
  for dir in $(ls -1dt "$runtime"/hypr/*/ 2>/dev/null); do
    if [[ -S "$dir/.socket.sock" ]]; then sig=$(basename "$dir"); break; fi
  done
  if [[ -z $sig ]]; then
    echo '{"ok":false,"error":"hyprland-not-running"}'
    exit 2
  fi
  export HYPRLAND_INSTANCE_SIGNATURE="$sig"
  SOCKET2="$runtime/hypr/$sig/.socket2.sock"

  local mode="${1:-state}"
  shift || true
  case "$mode" in
    state)  snapshot "${1:-}" ;;
    watch)  watch "${1:-}" ;;
    switch) switch_to "${1:-}" "${2:-}" ;;
    *) echo "usage: watch|state|switch" >&2; exit 64 ;;
  esac
}

valid_monitor() { [[ $1 =~ ^[A-Za-z0-9._-]{1,32}$ ]]; }

# The monitor to mirror.
target_monitor() {
  local wanted="$1" name=""
  if [[ -n $wanted ]] && valid_monitor "$wanted"; then echo "$wanted"; return; fi
  if command -v wayvncctl >/dev/null 2>&1; then
    name=$(timeout 2 wayvncctl -j output-list 2>/dev/null | jq -r 'first(.[] | select(.captured) | .name) // empty' 2>/dev/null)
  fi
  if [[ -z $name ]]; then
    name=$(hyprctl -j monitors 2>/dev/null | jq -r 'first(.[] | select(.focused) | .name) // empty')
  fi
  echo "$name"
}

snapshot() {
  local mon monitors workspaces
  mon=$(target_monitor "$1")
  monitors=$(hyprctl -j monitors 2>/dev/null) || monitors='[]'
  workspaces=$(hyprctl -j workspaces 2>/dev/null) || workspaces='[]'
  jq -cn --arg mon "$mon" --argjson monitors "$monitors" --argjson ws "$workspaces" '
    def blockof: ((. - 1) / 10 | floor);
    ($monitors | map(select(.name == $mon)) | first) as $m
    | if $m == null then {ok: false, error: "monitor-not-found", monitor: $mon}
      else
        ($m.activeWorkspace.id) as $active
        | ($active | blockof) as $block
        | ($ws | map(select(.id > 0))) as $reg
        | ([range(1; 6) | . + $block * 10]
           + [$reg[] | select((.id | blockof) == $block) | .id]
           | unique) as $own
        | ([$reg[] | select((.id | blockof) != $block and .monitor == $mon) | .id] | unique) as $guests
        | {
            ok: true,
            monitor: $mon,
            focused: $m.focused,
            block: $block,
            active: $active,
            workspaces: [
              ($own[] | {id: ., guest: false}),
              ($guests[] | {id: ., guest: true})
            ] | map(. as $e | $e + {windows: (($reg | map(select(.id == $e.id)) | first | .windows) // 0)})
          }
      end'
}

watch() {
  local wanted="$1" reader line
  if command -v socat >/dev/null 2>&1; then
    reader=(socat -u "UNIX-CONNECT:$SOCKET2" STDOUT)
  elif command -v nc >/dev/null 2>&1; then
    reader=(nc -U "$SOCKET2")
  else
    echo '{"ok":false,"error":"no-socat-or-nc"}'
    exit 3
  fi

  # The reader runs as a coprocess so it can be killed when we exit: without
  # that, a dropped ssh would leave socat behind until the next event.
  coproc READER { exec "${reader[@]}" 2>/dev/null; }
  local reader_pid=$READER_PID reader_fd=${READER[0]}
  trap 'kill "$reader_pid" 2>/dev/null' EXIT
  # A vanished client makes writes fail (EPIPE) instead of killing bash
  # outright, so the EXIT trap still runs.
  trap '' PIPE
  trap 'exit 1' HUP TERM INT

  snapshot "$wanted" || exit 1

  # Bursts (a switch emits workspace, workspacev2, activewindow, focusedmon...)
  # collapse into one snapshot: after a relevant event, drain whatever else
  # arrives within 80 ms, then report once. Every 20 s of silence a heartbeat
  # line goes out, which is also how a dead client is noticed.
  # Heartbeats are timed by the clock, not by read timeouts: other events
  # (window focus, titles) arrive constantly and would keep postponing them.
  local rc last=$SECONDS
  while true; do
    if IFS= read -r -t 20 -u "$reader_fd" line; then
      if relevant "$line"; then
        while IFS= read -r -t 0.08 -u "$reader_fd" line; do :; done
        snapshot "$wanted" || exit 1
        last=$SECONDS
      fi
    else
      rc=$?
      (( rc > 128 )) || exit 0          # EOF: Hyprland went away
    fi
    if (( SECONDS - last >= 20 )); then
      echo '{"hb":true}' || exit 1
      last=$SECONDS
    fi
  done
}

relevant() {
  case "${1%%>>*}" in
    workspace|workspacev2|createworkspace|createworkspacev2|destroyworkspace|destroyworkspacev2|\
    moveworkspace|moveworkspacev2|renameworkspace|changeworkspaceid|focusedmon|focusedmonv2|\
    openwindow|closewindow|movewindow|movewindowv2|monitoradded|monitoraddedv2|monitorremoved|\
    monitorremovedv2|configreloaded)
      return 0 ;;
  esac
  return 1
}

# Show workspace <id> on the mirrored monitor, the same way the PC's own bar
# does (Omarchy's per-monitor o.workspaces.focus), falling back to the plain
# Lua dispatcher and finally to the legacy hyprctl syntax.
switch_to() {
  local id="$1" mon slot block out
  [[ $id =~ ^[0-9]{1,3}$ ]] && (( id >= 1 )) || { echo "bad workspace id" >&2; exit 64; }
  mon=$(target_monitor "$2")
  block=$(hyprctl -j monitors | jq -r --arg m "$mon" 'first(.[] | select(.name == $m) | ((.activeWorkspace.id - 1) / 10 | floor)) // empty')

  if [[ -n $mon && -n $block ]] && (( (id - 1) / 10 == block )); then
    slot=$(( (id - 1) % 10 + 1 ))
    out=$(hyprctl dispatch "o.workspaces.focus($slot, \"$mon\")" 2>&1)
    [[ $out == ok* ]] && exit 0
  fi
  out=$(hyprctl dispatch "hl.dsp.focus({ workspace = \"$id\" })" 2>&1)
  [[ $out == ok* ]] && exit 0
  out=$(hyprctl dispatch workspace "$id" 2>&1)
  [[ $out == ok* ]] && exit 0
  echo "switch failed: $out" >&2
  exit 1
}

main "$@"
