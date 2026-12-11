import QtQuick

QtObject {
  property string splitMarker: "\n"
  signal read(string data)
  function feed(text) {
    var lines = String(text).split(splitMarker)
    for (var i = 0; i < lines.length; i++) {
      if (lines[i] !== "") read(lines[i])
    }
  }
}
