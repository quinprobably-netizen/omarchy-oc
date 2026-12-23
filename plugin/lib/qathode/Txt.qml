import QtQuick
import qs.Commons as Commons

// Body text: the shared label font at body size in ink, plain text, one line, elided.
// Set wrapMode and maximumLineCount for a sentence that may wrap.
Text {
  textFormat: Text.PlainText
  color: Phos.ink
  font.family: Phos.labelFamily
  font.pixelSize: Commons.Style.font.body
  elide: Text.ElideRight
  maximumLineCount: 1
}
