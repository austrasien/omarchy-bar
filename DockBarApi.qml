import qs.Ui

// The bar surface third-party widgets get (PluginBarApi), with the bar's own
// barSizeFor: KeyboardPanel and PopupCard call it when the bar has it, so a
// third-party widget's panel opens beside the HUD while the bar is docked
// (HudDock), as a built-in widget's does.
PluginBarApi {
  property var _barSizeFor: null

  function barSizeFor(screenName) {
    return _barSizeFor ? _barSizeFor(screenName) : barSize
  }
}
