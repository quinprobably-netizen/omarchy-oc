import QtQuick

Item {
  property var bar: null
  property string text: ""
  property bool active: false
  property color activeColor: "red"
  property bool dimmed: false
  property string tooltipText: ""
  signal pressed(int b)
  implicitWidth: 24
  implicitHeight: 24
}
