import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/qathode"

// The one place help prose lives: a small "?" in dim (root.dim, not the
// fainter dim2, so it is findable) that shows `text` on
// hover, or while the panel holds it open for the keyboard ("?" on a
// focused control; lib/focus.js helpFor picks the tip). Pages put
// explanations here instead of on screen, so what is on screen is data
// and controls. Renders nothing when `text` is empty.
Item {
  id: tip

  required property var root
  property string text: ""
  // Held open by the panel for the keyboard (Panel.toggleHelp).
  property bool keyOpen: false
  // The marker helpFor() walks a page for.
  readonly property bool isInfoTip: true

  visible: text !== ""
  implicitWidth: visible ? glyph.implicitWidth + Commons.Style.space(4) : 0
  implicitHeight: glyph.implicitHeight

  Text {
    id: glyph
    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: "?"
    color: area.containsMouse || tip.keyOpen ? tip.root.fg : tip.root.dim
    font.family: tip.root.fontFamily
    font.pixelSize: Commons.Style.font.caption
    font.bold: true
  }

  MouseArea {
    id: area
    anchors.fill: parent
    anchors.margins: -Commons.Style.space(4)
    hoverEnabled: true
    acceptedButtons: Qt.NoButton
  }

  LazyTip {
    shown: tip.visible && (area.containsMouse || tip.keyOpen)
    delay: tip.keyOpen ? 0 : 250
    text: tip.text
  }
}
