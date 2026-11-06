// Interaction tokens shared by every clickable surface in the panel. No
// QML types and no imports, so node can load it; Panel.qml exposes them as
// root.restFill / root.hoverFill / root.pressScale / root.disabledOpacity
// and the components read them here (they get a foreground, not root).
//
//   REST_FILL         foreground alpha of a clickable surface at rest
//   HOVER_FILL        foreground alpha while the pointer is over it
//   PRESS_SCALE       scale while it is pressed (one press rule)
//   DISABLED_OPACITY  the one opacity for a disabled control

var REST_FILL = 0.06
var HOVER_FILL = 0.12
var PRESS_SCALE = 0.97
var DISABLED_OPACITY = 0.45

// The fill alpha for a surface: hover wins over rest.
function fillAlpha(hot) { return hot ? HOVER_FILL : REST_FILL }

if (typeof module !== "undefined") {
  module.exports = {
    REST_FILL: REST_FILL, HOVER_FILL: HOVER_FILL, PRESS_SCALE: PRESS_SCALE,
    DISABLED_OPACITY: DISABLED_OPACITY, fillAlpha: fillAlpha
  }
}
