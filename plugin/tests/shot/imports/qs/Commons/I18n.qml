pragma Singleton
import QtQuick

QtObject {
  property bool rightToLeft: false
  function formatNumber(value, decimals) { return Number(value).toFixed(decimals || 0) }
}
