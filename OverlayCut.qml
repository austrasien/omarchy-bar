import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import qs.Commons

// The overlay pill, drawn on one bar surface (`overlay` in shell.json's bar).
// Only the left section shows, floating over the windows: it is cut out of
// the window under it, like the minimap's disc. The wallpaper shows through
// the pill, with as much room right of and under the icons as left of and
// above them, and that window's border runs along the cut, in the active
// colour while it has focus.
//
// Shift while hovering the pill hides it (input passes straight through, the
// pill fades out) so what is under it can be clicked. It comes back once the
// pointer leaves the pill's corner; with no input the surface cannot see
// that, so the cursor is polled meanwhile.
Item {
  id: cut

  required property var bar
  required property var shared
  required property var window
  // The left section's own item (see Bar.qml): the input region, and what
  // the cut is drawn around.
  property Item pillItem: null
  property bool pillHovered: false
  property bool peeking: false
  readonly property bool active: bar.overlay && !bar.vertical

  // While peeking, nothing takes input.
  readonly property alias inputRegion: region
  Region { id: region; item: cut.peeking ? null : cut.pillItem }

  anchors.fill: parent

  property real veil: peeking ? 0 : 1
  Behavior on veil { NumberAnimation { duration: Style.duration(320); easing.type: Easing.InOutCubic } }
  Binding { when: cut.active; target: cut.window.contentItem; property: "opacity"; value: cut.veil }

  function peek() {
    cut.bar.tooltipShown = false
    cut.peeking = true
  }

  // The bar has no keyboard focus, so Qt never sees Shift: ask Hyprland
  // (xkb keycodes 50 and 62, the two Shifts) while the pointer is on the pill.
  Timer {
    interval: 120
    running: cut.active && cut.pillHovered && !cut.peeking
    repeat: true
    onTriggered: if (!shiftQuery.running) shiftQuery.running = true
  }
  Process {
    id: shiftQuery
    command: ["hyprctl", "repl", "return hl.is_key_down(50) or hl.is_key_down(62)"]
    stdout: StdioCollector {
      onStreamFinished: if (String(text).trim() === "true" && cut.pillHovered) cut.peek()
    }
  }

  Timer {
    interval: 150
    running: cut.peeking
    repeat: true
    onTriggered: if (!peekCursor.running) peekCursor.running = true
  }
  Process {
    id: peekCursor
    command: ["hyprctl", "cursorpos", "-j"]
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          var c = JSON.parse(String(text || "{}"))
          var m = cut.monitor
          var ox = m ? m.x : (cut.window.screen ? cut.window.screen.x : 0)
          var oy = m ? m.y : (cut.window.screen ? cut.window.screen.y : 0)
          var x = c.x - ox, y = c.y - oy
          var w = cut.cutW + cut.shared.borderSize + 2, h = cut.cutH + cut.shared.borderSize + 2
          if (x < 0 || y < 0 || x > w || y > h) cut.peeking = false
        } catch (e) {}
      }
    }
  }

  readonly property var monitor: {
    var name = cut.window.screen ? cut.window.screen.name : ""
    var monitors = cut.shared.hyprMonitors
    for (var i = 0; i < monitors.length; i++) if (monitors[i].name === name) return monitors[i]
    return null
  }
  // As much room right of and under the icons as left of and above them.
  readonly property real cutW: pillItem ? pillItem.x + pillItem.width : 0
  readonly property real cutH: pillItem ? pillItem.y + pillItem.height : 0
  readonly property real cutR: pillItem ? pillItem.height / 2 : 0
  // The window the pill sits on: on this monitor's workspace, covering the
  // point just past the cut's corner; the focused one first. A special
  // workspace shown on the monitor (scratchpad) covers the regular one, so
  // its windows are the ones under the pill.
  readonly property var underWindow: {
    var m = cut.monitor
    if (!cut.active || !m || !m.activeWorkspace) return null
    // By name: Hyprland 0.57 sends no id for an empty specialWorkspace.
    var special = m.specialWorkspace && m.specialWorkspace.name ? String(m.specialWorkspace.name) : ""
    var px = m.x + cut.cutW + cut.shared.borderSize + 2, py = m.y + cut.cutH + cut.shared.borderSize + 2
    var best = null
    var clients = cut.shared.hyprClients
    for (var i = 0; i < clients.length; i++) {
      var c = clients[i]
      if (!c.mapped || c.hidden || !c.workspace) continue
      if (special ? c.workspace.name !== special : c.workspace.id !== m.activeWorkspace.id) continue
      if (px < c.at[0] || py < c.at[1] || px > c.at[0] + c.size[0] || py > c.at[1] + c.size[1]) continue
      if (!best || c.focusHistoryID === 0) best = c
    }
    return best
  }

  // The wallpaper through the pill and its gap, from the screen's corner.
  Item {
    id: cutWallpaper
    visible: cut.active && cut.shared.wallpaper !== ""
    width: cut.cutW
    height: cut.cutH
    clip: true
    layer.enabled: visible
    layer.effect: MultiEffect {
      maskEnabled: true
      maskSource: cutMask
      maskThresholdMin: 0.5
      maskSpreadAtMin: 1.0
    }
    // Only a strip along the top of the screen, cut once by
    // bin/wallpaper-corner and cached on disk: the whole width, so the pill
    // can grow without a new cut, and the pill's height rounded up. The
    // shell never decodes the full wallpaper.
    readonly property real screenW: cut.window.screen ? cut.window.screen.width : 0
    readonly property real screenH: cut.window.screen ? cut.window.screen.height : 0
    readonly property real dpr: cut.window.screen ? cut.window.screen.devicePixelRatio : 1
    readonly property real stripH: Math.min(screenH, Math.ceil(cut.cutH / 32) * 32)
    readonly property var crop: cut.shared.wallpaperCrop(cut.shared.wallpaperSize.width, cut.shared.wallpaperSize.height,
      screenW, screenH, dpr, Qt.rect(0, 0, screenW, stripH))
    readonly property string cropKey: crop ? [cut.shared.wallpaper, crop.sourceSize.width, crop.sourceSize.height,
      crop.clip.x, crop.clip.y, crop.clip.width, crop.clip.height].join(" ") : ""
    property string piece: ""
    onCropKeyChanged: if (!cut.shared.wallpaperIsVideo) wallpaperCut.start()

    Process {
      id: wallpaperCut
      property bool again: false
      function start() {
        var c = cutWallpaper.crop
        if (!c) return
        if (running) { again = true; return }
        command = [Qt.resolvedUrl("bin/wallpaper-corner").toString().replace(/^[a-z]+:\/\//, ""),
          String(cut.shared.wallpaper).replace(/^file:\/\//, ""),
          c.sourceSize.width, c.sourceSize.height, c.clip.x, c.clip.y, c.clip.width, c.clip.height].map(String)
        running = true
      }
      stdout: StdioCollector { onStreamFinished: { var p = text.trim(); if (p) cutWallpaper.piece = "file://" + p } }
      onExited: if (again) { again = false; start() }
    }

    Image {
      visible: !cut.shared.wallpaperIsVideo
      width: cutWallpaper.screenW
      height: cutWallpaper.stripH
      source: visible ? cutWallpaper.piece : ""
      asynchronous: true
      cache: false
      smooth: true
    }

    // A video background plays here too, on OWE's clock.
    WallpaperVideo {
      width: cutWallpaper.screenW
      height: cutWallpaper.stripH
      active: cutWallpaper.visible && cut.shared.wallpaperIsVideo
      source: active ? cut.shared.wallpaper : ""
      crop: cutWallpaper.crop
      dpr: cutWallpaper.dpr
    }
  }

  // Square at the screen's edges, rounded at the inner corner.
  Item {
    id: cutMask
    width: cutWallpaper.width
    height: cutWallpaper.height
    layer.enabled: true
    visible: false
    Rectangle { width: parent.width - cut.cutR; height: parent.height; color: "black" }
    Rectangle { width: parent.width; height: parent.height - cut.cutR; color: "black" }
    Rectangle {
      x: parent.width - 2 * cut.cutR; y: parent.height - 2 * cut.cutR
      width: 2 * cut.cutR; height: width; radius: cut.cutR
      color: "black"
    }
  }

  // That window's border along the cut, only where the window is.
  Item {
    id: cutBorder
    readonly property var w: cut.underWindow
    readonly property var m: cut.monitor
    readonly property int size: cut.shared.borderSize
    visible: cutWallpaper.visible && w !== null && m !== null
    x: w && m ? w.at[0] - m.x - size : 0
    y: w && m ? w.at[1] - m.y - size : 0
    width: w ? w.size[0] + 2 * size : 0
    height: w ? w.size[1] + 2 * size : 0
    clip: true

    Shape {
      x: -cutBorder.x; y: -cutBorder.y
      width: cut.width; height: cut.height
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        readonly property real h: cutBorder.size / 2
        strokeColor: cutBorder.w && cutBorder.w.focusHistoryID === 0 ? cut.shared.activeBorder : cut.shared.inactiveBorder
        strokeWidth: cutBorder.size
        fillColor: "transparent"
        capStyle: ShapePath.FlatCap
        startX: cut.cutW + h; startY: 0
        PathLine { x: cut.cutW + cutBorder.size / 2; y: cut.cutH - cut.cutR }
        PathArc {
          x: cut.cutW - cut.cutR; y: cut.cutH + cutBorder.size / 2
          radiusX: cut.cutR + cutBorder.size / 2; radiusY: radiusX
          direction: PathArc.Clockwise
        }
        PathLine { x: 0; y: cut.cutH + cutBorder.size / 2 }
      }
    }
  }
}
