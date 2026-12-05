import QtQuick
import Quickshell.Io
import qs.Commons

// Docking to the HUD wallpaper (austraz.hudwall). The HUD shows the bar's
// icons while the bar is hidden, and asks for the widgets' panels to open
// beside its widget: `spec` = { right, top } in logical pixels (or { left, top }
// for a widget on the right: panels then open left of it), plus an optional
// `gap`. Set with `omarchy-shell omarchy.bar hudDock '{"right":470,"top":45}'`,
// '' to undock.
//
// While docked, the hidden top bar claims to end just above the HUD widget
// (barSizeFor), so every panel's top lands on the widget's top from its first
// frame; and each slot shifts its widget along the hidden bar (dockDXFor) so
// that the panel, centred on its icon, starts right of the widget. Each
// panel's width, and where its icon sits in its widget, are remembered on
// disk once seen, so the shift is right before the panel ever opens.
Item {
  id: dock

  required property var bar
  property var spec: null
  readonly property bool docked: bar.barHidden && spec !== null && bar.position === "top"
  // moduleName -> { w, off }
  property var cache: ({})

  visible: false
  onDockedChanged: if (docked) { Qt.callLater(align); settle.restart() }

  function set(json) {
    try { dock.spec = json ? JSON.parse(json) : null } catch (e) { dock.spec = null }
  }

  // The thickness a panel clears, while docked.
  function barSize() {
    return Math.max(0, dock.spec.top - Style.gapsOut)
  }

  // The shift for a slot at `slotX` on screen (unshifted by itself). The
  // other arguments are there for the binding to follow them.
  function dockDXFor(name, slotX, cache, dockSpec) {
    if (!docked || !dockSpec) return 0
    var c = cache[name] || { w: Style.space(280), off: 16 }
    var gap = dockSpec.gap !== undefined ? dockSpec.gap : Style.gapsOut
    if (dockSpec.left !== undefined) return dockSpec.left - gap - c.w / 2 - c.off - slotX
    return dockSpec.right + gap + c.w / 2 - c.off - slotX
  }

  // The panel under a widget, if any (KeyboardPanel or alike: it has a
  // drawnHeight and a cardOrigin), looked for down the widget's objects.
  function findPanel(obj, depth, anyState) {
    if (!obj || depth > 7) return null
    if (obj.drawnHeight !== undefined && obj.cardOrigin !== undefined && (obj.open || anyState)) return obj
    if (obj.item && obj.item !== obj) {
      var viaLoader = findPanel(obj.item, depth + 1, anyState)
      if (viaLoader) return viaLoader
    }
    var kids = obj.data || []
    for (var i = 0; i < kids.length; i++) {
      var found = findPanel(kids[i], depth + 1, anyState)
      if (found) return found
    }
    return null
  }

  // Measures each panel's width and where its icon sits in its widget, for
  // the next time; never moves anything itself.
  function align() {
    if (!docked) return
    var changed = false
    var slots = bar.moduleSlots
    for (var i = 0; i < slots.length; i++) {
      var slot = slots[i]
      if (!slot || !slot.activeItem) continue
      var panel = findPanel(slot.activeItem, 0, true)
      if (!panel || !panel.anchorItem) continue
      var a = panel.anchorItem.mapToItem(slot.activeItem, 0, 0)
      var seen = { w: Math.round(panel.contentWidth), off: Math.round(a.x + panel.anchorItem.width / 2) }
      var old = cache[slot.moduleName]
      if (!old || old.w !== seen.w || old.off !== seen.off) {
        cache[slot.moduleName] = seen
        changed = true
      }
    }
    if (changed) {
      cache = Object.assign({}, cache)
      cacheFile.setText(JSON.stringify(cache))
    }
  }

  FileView {
    id: cacheFile
    path: dock.bar.stateHome + "/omarchy/bar-dock-cache.json"
    printErrors: false
    onLoaded: { try { dock.cache = JSON.parse(text()) || {} } catch (e) { dock.cache = {} } }
  }

  // Measured when docking, and whenever a panel opens: once at once, and
  // again a moment later, for a panel that grows to fit content arriving
  // late. Nothing runs while no panel opens.
  Connections {
    target: dock.bar
    enabled: dock.docked
    function onActivePopoutChanged() {
      if (!dock.bar.activePopout) return
      Qt.callLater(dock.align)
      settle.restart()
    }
  }
  Timer { id: settle; interval: 450; onTriggered: dock.align() }
}
