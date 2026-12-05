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
  property var hyprClients: []
  property var hyprMonitors: []
  property string lastFocus: ""

  visible: false
  onActiveChanged: if (active) refresh.restart()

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
  // (ln -nsf: deleted, then created again): read with its size, and again
  // whenever the link is created anew.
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
  Process {
    running: overlayState.active
    command: ["inotifywait", "-m", "-q", "-e", "create", "-e", "moved_to", "--format", "%f",
      overlayState.bar.stateHome + "/omarchy/current"]
    stdout: SplitParser {
      onRead: function(line) { if (String(line) === "background" && !background.running) background.running = true }
    }
    onRunningChanged: if (running && !background.running) background.running = true
  }

  // The windows and monitors, refreshed on any Hyprland event.
  Process {
    id: clients
    command: ["sh", "-c", "hyprctl clients -j | tr -d '\\n'; echo; hyprctl monitors -j | tr -d '\\n'; echo"]
    stdout: StdioCollector {
      onStreamFinished: {
        var lines = text.split("\n")
        try { overlayState.hyprClients = JSON.parse(lines[0]) } catch (e) {}
        try { overlayState.hyprMonitors = JSON.parse(lines[1]) } catch (e) {}
      }
    }
  }
  Timer {
    id: refresh
    interval: 60
    onTriggered: if (!clients.running) clients.running = true; else restart()
  }
  Connections {
    target: Hyprland
    enabled: overlayState.active
    function onRawEvent(event) {
      // Gaps and border colours only change with the config.
      if (event.name === "configreloaded" && !options.running) options.running = true
      // A title change moves nothing, and Hyprland re-sends the focus
      // events on every title change of the focused window: only a real
      // focus change counts.
      if (event.name === "windowtitle" || event.name === "windowtitlev2" || event.name === "activewindow") return
      if (event.name === "activewindowv2") {
        if (event.data === overlayState.lastFocus) return
        overlayState.lastFocus = event.data
      }
      refresh.restart()
    }
  }
}
