import QtQuick
import Quickshell.Hyprland
import Quickshell.Io

// What the overlay pill (OverlayCut) needs from outside the bar, kept once
// for every bar surface: Hyprland's gaps and window borders, Omarchy's
// current background, and the windows and monitors. Runs only while
// `active` (the bar's `overlay`).
Item {
  id: overlayState

  required property var bar
  property bool active: false

  property int gapsOut: 10
  property int borderSize: 2
  property color activeBorder: "#7aa2f7"
  property color inactiveBorder: "#aa595959"
  property string wallpaper: ""
  property size wallpaperSize: Qt.size(0, 0)
  // OWE plays these on the desktop; the pill plays them too (WallpaperVideo).
  readonly property bool wallpaperIsVideo: /\.(mp4|webm|mkv|mov|m4v)$/i.test(wallpaper)
  // The focused window's address ("0x…"), from Hyprland's focus events:
  // a focus change moves nothing, so it needs no refresh.
  property string focusAddress: ""

  visible: false
  onActiveChanged: if (active) {
    refresh.restart()
    installPeekHook()
    if (!background.running) background.running = true
    var a = Hyprland.activeToplevel
    focusAddress = a && a.lastIpcObject && a.lastIpcObject.address ? String(a.lastIpcObject.address) : ""
  }
  Component.onCompleted: if (active) { installPeekHook(); background.running = true }

  // The piece of the wallpaper under `rect` (logical px on its screen), as
  // the screen shows it (scaled to cover, centred): the size to decode the
  // image at and the clip, both in device px. Null while the image size is
  // unknown.
  function wallpaperCrop(imageW, imageH, screenW, screenH, dpr, rect) {
    if (!(imageW > 0 && imageH > 0 && screenW > 0 && screenH > 0 && rect.width > 0 && rect.height > 0)) return null
    var sw = screenW * dpr, sh = screenH * dpr
    var s = Math.max(sw / imageW, sh / imageH)
    var w = Math.round(imageW * s), h = Math.round(imageH * s)
    var x = Math.round((w - sw) / 2 + rect.x * dpr), y = Math.round((h - sh) / 2 + rect.y * dpr)
    return {
      sourceSize: Qt.size(w, h),
      clip: Qt.rect(x, y, Math.round(rect.width * dpr), Math.round(rect.height * dpr))
    }
  }

  Process {
    id: options
    running: overlayState.active
    command: ["sh", "-c", "for o in general:gaps_out general:border_size general:col.active_border general:col.inactive_border; do hyprctl getoption \"$o\" -j | tr -d '\\n'; echo; done"]
    stdout: SplitParser {
      onRead: function(line) {
        try {
          var o = JSON.parse(line)
          if (o.option === "general:gaps_out") {
            var v = o.css !== undefined ? parseInt(String(o.css), 10) : parseInt(o.int, 10)
            if (!isNaN(v) && v >= 0) overlayState.gapsOut = v
          } else if (o.option === "general:border_size") {
            if (o.int >= 0) overlayState.borderSize = o.int
          } else if (o.gradient) {
            var hex = String(o.gradient).split(" ")[0]
            if (/^[0-9a-fA-F]{8}$/.test(hex)) {
              if (o.option === "general:col.active_border") overlayState.activeBorder = "#" + hex
              else overlayState.inactiveBorder = "#" + hex
            }
          }
        } catch (e) {}
      }
    }
  }

  // Omarchy's current background, a symlink theme switches repoint
  // (ln -nsf: deleted, then created again): read with its size when the
  // overlay starts, and again whenever the link changes.
  Process {
    id: background
    command: ["sh", "-c", "p=$(readlink -f \"$1\") && [ -f \"$p\" ] || exit 0; "
      + "case $p in *.[mM][pP]4|*.[wW][eE][bB][mM]|*.[mM][kK][vV]|*.[mM][oO][vV]|*.[mM]4[vV]) "
      + "s=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 \"$p\" 2>/dev/null | tr , ' ') || s='0 0' ;; "
      + "*) s=$(magick identify -ping -format '%w %h' \"$p[0]\" 2>/dev/null) || s='0 0' ;; esac; "
      + "echo \"${s:-0 0} $p\"",
      "sh", overlayState.bar.stateHome + "/omarchy/current/background"]
    stdout: StdioCollector {
      onStreamFinished: {
        var m = /^(\d+) (\d+) (.+)$/.exec(String(text).trim())
        if (!m) return
        overlayState.wallpaperSize = Qt.size(Number(m[1]), Number(m[2]))
        overlayState.wallpaper = "file://" + m[3]
      }
    }
  }
  // The link's directory, watched in the shell (no process): what changes
  // in it is rare, so any change reads the background again.
  FileView {
    path: overlayState.active ? overlayState.bar.stateHome + "/omarchy/current" : ""
    watchChanges: true
    printErrors: false
    onFileChanged: if (!background.running) background.running = true
  }

  // The windows and monitors, as Hyprland last described them: Quickshell's
  // own objects, refreshed over its socket on any Hyprland event that can
  // move a window (no process).
  readonly property var hyprClients: {
    var out = []
    var all = Hyprland.toplevels.values
    for (var i = 0; i < all.length; i++) {
      var c = all[i].lastIpcObject
      if (c && c.at && c.size) out.push(c)
    }
    return out
  }
  readonly property var hyprMonitors: {
    var out = []
    var all = Hyprland.monitors.values
    for (var i = 0; i < all.length; i++) if (all[i].lastIpcObject && all[i].lastIpcObject.name) out.push(all[i].lastIpcObject)
    return out
  }
  Timer {
    id: refresh
    interval: 60
    onTriggered: { Hyprland.refreshToplevels(); Hyprland.refreshMonitors() }
  }

  // Shift on the pill (OverlayCut's peek), watched inside Hyprland: its Lua
  // sees every key and the cursor, so nothing polls. A key hook raises a
  // `custom>>austrazbar>>peek,<monitor>` event when Shift goes down while
  // the pointer is on a pill, then follows the cursor in the compositor and
  // raises `unpeek` once it leaves the pill's corner. Installed once per Lua
  // state: Hyprland starts a fresh one on every config reload.
  readonly property string peekHook: `(function()
  if _G.austraz_bar_peek then return hl.dsp.no_op() end
  local p = { hover = false, peeking = false, turn = 0, mon = "", x = 0, y = 0, w = 0, h = 0 }
  _G.austraz_bar_peek = p
  local function inside()
    local c = hl.get_cursor_pos()
    local x, y = c.x - p.x, c.y - p.y
    return x >= 0 and y >= 0 and x <= p.w and y <= p.h
  end
  local function watch(turn)
    hl.timer(function()
      if not p.peeking or p.turn ~= turn then return end
      if inside() then return watch(turn) end
      p.peeking = false
      hl.dispatch(hl.dsp.event("austrazbar>>unpeek," .. p.mon))
    end, { timeout = 150, type = "oneshot" })
  end
  function p.peek()
    if p.peeking or not p.hover then return end
    p.peeking = true
    p.turn = p.turn + 1
    hl.dispatch(hl.dsp.event("austrazbar>>peek," .. p.mon))
    watch(p.turn)
  end
  hl.on("input.keyboard.key", function(code, _t, state)
    if state == 1 and (code == 50 or code == 62) then p.peek() end
  end)
  return hl.dsp.no_op()
end)()`
  function installPeekHook() { Hyprland.dispatch(peekHook) }

  // The pointer entered (`rect` in global logical px, on monitor `mon`) or
  // left a pill. Shift already down on entering peeks at once.
  function notePillHover(hovered, mon, rect) {
    if (!hovered) {
      Hyprland.dispatch("(function() local p = _G.austraz_bar_peek if p then p.hover = false end return hl.dsp.no_op() end)()")
      return
    }
    Hyprland.dispatch("(function() local p = _G.austraz_bar_peek if p and not p.peeking then"
      + " p.hover = true p.mon = " + JSON.stringify(String(mon))
      + " p.x = " + Math.round(rect.x) + " p.y = " + Math.round(rect.y)
      + " p.w = " + Math.round(rect.width) + " p.h = " + Math.round(rect.height)
      + " if hl.is_key_down(50) or hl.is_key_down(62) then p.peek() end end return hl.dsp.no_op() end)()")
  }

  signal peekEvent(bool peeking, string monitor)

  readonly property var layoutEvents: ({
    openwindow: true, closewindow: true, movewindow: true, movewindowv2: true,
    changefloatingmode: true, fullscreen: true, pin: true, minimized: true,
    togglegroup: true, moveintogroup: true, moveoutofgroup: true,
    workspace: true, workspacev2: true, focusedmon: true, focusedmonv2: true,
    activespecial: true, activespecialv2: true, moveworkspace: true, moveworkspacev2: true,
    monitoradded: true, monitoraddedv2: true, monitorremoved: true, monitorremovedv2: true,
    configreloaded: true
  })

  Connections {
    target: Hyprland
    enabled: overlayState.active
    function onRawEvent(event) {
      // Gaps and border colours only change with the config, and a reload
      // starts Hyprland's Lua afresh, without the peek hook.
      if (event.name === "configreloaded") {
        if (!options.running) options.running = true
        overlayState.installPeekHook()
      }
      if (event.name === "custom") {
        var m = /^austrazbar>>(peek|unpeek),(.*)$/.exec(String(event.data))
        if (m) overlayState.peekEvent(m[1] === "peek", m[2])
        return
      }
      if (event.name === "activewindowv2") {
        overlayState.focusAddress = event.data && event.data !== "," ? "0x" + String(event.data).replace(/^0x/, "") : ""
        return
      }
      // Only what can move a window or change the workspace shown; titles,
      // focus, urgency and the like change nothing the pill draws.
      if (!overlayState.layoutEvents[event.name]) return
      refresh.restart()
    }
  }
}
