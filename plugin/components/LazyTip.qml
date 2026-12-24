import QtQuick
import qs.Ui as Ui

// The shell's tooltip (Ui.PanelToolTip), made only while it shows and
// destroyed when it hides: a page with a tooltip on every row holds no
// popups at rest. Declare it inside the hovered item, as a PanelToolTip:
//
//   LazyTip { shown: mouse.containsMouse; text: "Forget network"; maxWidth: 320 }
//
// `shown` replaces PanelToolTip's `visible` (this item itself is never
// visible, so a Row or Column it sits in leaves no gap for it); `maxWidth`
// caps the width (0: as wide as the text). The tooltip is parented to this
// item's parent, so it places itself as a PanelToolTip declared there;
// `tipX` (a function of the tooltip's width) and `tipY` move it.
Item {
  id: tip

  property bool shown: false
  property string text: ""
  property int delay: 400
  property real maxWidth: 0
  property var tipX: null
  property real tipY: NaN

  readonly property bool wanted: shown && text !== ""
  property var popup: null

  visible: false
  width: 0
  height: 0

  function sync() {
    if (wanted && !popup && parent) { popup = shape.createObject(parent); Qt.callLater(show) }
    else if (!wanted && popup) { popup.destroy(); popup = null }
  }
  // The wait for `delay` begins as the popup turns visible. Not in the
  // component, where it would begin before `delay` is set, and one pass of
  // the event loop later: `delay` can depend on what `shown` depends on.
  function show() { if (popup) popup.visible = true }
  onWantedChanged: sync()
  Component.onCompleted: sync()
  Component.onDestruction: if (popup) popup.destroy()

  Component {
    id: shape
    Ui.PanelToolTip {
      delay: tip.delay
      text: tip.text
      // Capped here, not in `width`: the tooltip centres itself by it.
      implicitWidth: {
        var w = implicitContentWidth + leftPadding + rightPadding
        return tip.maxWidth > 0 ? Math.min(w, tip.maxWidth) : w
      }
      Binding on x { when: typeof tip.tipX === "function"; value: typeof tip.tipX === "function" ? tip.tipX(width) : 0 }
      Binding on y { when: !isNaN(tip.tipY); value: tip.tipY }
    }
  }
}
