import QtQuick
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/qathode"

// The dyno trace under the glance's headline (Model.dynoTrace): CPU
// package power over the last two minutes as eighth blocks, scaled to the
// power limit in force (Model.dynoLimit) so the height is the headroom
// used, the newest sample lit at the right next to the reading and the
// limit:
//
//   PKG ▁▁▂▂▁▁▁▃▅▇▅▃▂▁▁▁▁▂▂▁▁▁▁▁▂▃▂▁▃  19 W/110
//
// Text only (one shared trace string and one lit cell), redrawn with each
// status push while the panel is open; nothing animates.
Item {
  id: dyno

  required property var root

  readonly property real gap: Commons.Style.spacing.md
  readonly property real cell: metrics.advanceWidth
  readonly property int columns: cell > 0
    ? Math.max(0, Math.floor((width - label.implicitWidth - readout.implicitWidth - 2 * gap) / cell)) : 0
  readonly property var view: Model.dynoTrace(root.status, columns)
  readonly property alias traceItem: trace

  visible: view.head !== ""
  implicitHeight: visible ? Math.max(label.implicitHeight, trace.implicitHeight) : 0

  TextMetrics {
    id: metrics
    font.family: Commons.Style.font.family
    font.pixelSize: Commons.Style.font.body
    text: "█"
  }

  Caps {
    id: label
    anchors.verticalCenter: parent.verticalCenter
    text: dyno.root.t("dyno.label")
  }

  Row {
    anchors.right: readout.left
    anchors.rightMargin: dyno.gap
    anchors.verticalCenter: parent.verticalCenter

    Text {
      id: trace
      textFormat: Text.PlainText
      text: dyno.view.trace
      color: Phos.mix(Phos.track, Phos.phosphor, 0.55)
      font.family: Commons.Style.font.family
      font.pixelSize: Commons.Style.font.body
    }
    Text {
      textFormat: Text.PlainText
      text: dyno.view.head
      color: Phos.phosphor
      font.family: Commons.Style.font.family
      font.pixelSize: Commons.Style.font.body
    }
  }

  Row {
    id: readout
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    Txt { text: dyno.view.watts }
    Txt {
      visible: dyno.view.limit !== null
      text: "/" + Math.round(dyno.view.limit)
      color: Phos.inkDim
    }
  }
}
