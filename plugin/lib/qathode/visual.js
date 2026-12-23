.pragma library
// Shared by the plugin kit, Blackout and the Android asset generator.
var labelFamily = "Adwaita Sans"
var dataFamily = "JetBrainsMono Nerd Font"
var keyStep = 2

// Use contrasting ink for the entire selection, including icons and shortcuts.
function onAccent(c) {
  function linear(x) { return x <= 0.04045 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4) }
  var y = 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
  return y + 0.05 >= Math.sqrt(0.0525) ? "black" : "white"
}

// [viewport width, viewport height, even-odd filled paths...]
var icons = {
  "fleet": [
    24,
    24,
    "M2 3h20v4H2zM2 10h13v4H2zM18 10h4v11h-4zM2 17h8v4H2z"
  ],
  "squash": [
    36,
    36,
    "M5 2h8l3 3v8l-3 3h-2v5l4 4h5v-2l3-3h8l3 3v8l-3 3h-8l-3-3v-2h-7l-6-6v-7H5l-3-3V5zm1 4v6h6V6zm18 18v6h6v-6z",
    "M22 2h10v10h-3V7.2L19 17.3 16.7 15 26.8 5H22zM2 29h7v3H2z"
  ],
  "squeeze": [
    36,
    36,
    "M8 1h17l3 3v28l-3 3H8zm3 4v25h14V5z",
    "M0 12l6 6-6 6zm36 0v12l-6-6zM13 23l6-6h4l-6 6zm0-6 6-6h4l-6 6zM15 26h6v2h-6z"
  ],
  "squelch": [
    36,
    36,
    "M0 11l8-8h20l8 8-3 3-7-7H10l-7 7zm6 6 7-7h10l7 7-3 3-6-6h-6l-6 6zM12 23l6-6 6 6-3 3-3-3-3 3zm3 5h6v6h-6z"
  ],
  "search": [
    24,
    24,
    "M0 2h5l10 10L5 22H0l10-10zm13 17h11v3H13z"
  ],
  "sound": [
    20,
    20,
    "M0 7h3v6H0zm5-5h3v16H5zm5 3h3v10h-3zm5-5h3v20h-3z"
  ],
  "drawer": [
    20,
    20,
    "M1 1h7v7H1zm11 0h7v7h-7zM1 12h7v7H1zm11 0h7v7h-7z"
  ],
  "files": [
    36,
    36,
    "M2 6h12l4 4h16v4H2zm0 10h32v11l-4 4H2zM22 25h8v2h-8z"
  ],
  "notes": [
    36,
    36,
    "M3 2h30v28l-4 4H3zm3 3v26h20l4-4V5zM9 10h18v3H9zm0 6h18v3H9zm0 6h10v3H9z"
  ],
  "music": [
    36,
    36,
    "M11 6 32 2v23l-5 5h-6v-7l4-3h3V11L15 14v15l-5 5H3v-7l5-3h3z"
  ],
  "termux": [
    36,
    36,
    "M1 5h34v26H1zm3 3v20h28V8zm5 3h4l7 7-7 7H9l7-7zm11 11h8v3h-8z"
  ],
  "clock": [
    36,
    36,
    "M10 2h16l8 8v16l-8 8H10l-8-8V10zm1 3-6 6v14l6 6h14l6-6V11l-6-6zM16 9h3v8l7 4-2 3-8-5z"
  ],
  "gallery": [
    36,
    36,
    "M2 3h32v30H2zm3 3v24h26V6zm2 20 8-10 5 6 3-4 6 8zM22 9h5v5h-5z"
  ],
  "feed": [
    36,
    36,
    "M3 6h30v24H3zm3 3v18h24V9zm3 3h18v3H9zm0 6h6v6H9zm9 0h9v2h-9zm0 4h9v2h-9z"
  ],
  "settings": [
    36,
    36,
    "M2 7h5v3H2zm8-4h6v11h-6zm9 4h15v3H19zM2 17h18v3H2zm21-4h6v11h-6zm9 4h2v3h-2zM2 27h9v3H2zm12-4h6v11h-6zm9 4h11v3H23z"
  ],
  "phone": [
    32,
    32,
    "M1 5l4-4h6l3 8-4 4 9 9 4-4 8 3v6l-4 4C15 30 2 17 1 5z"
  ],
  "messages": [
    32,
    32,
    "M1 3h30v18l-4 4H12l-8 6v-6H1zm6 7v3h18v-3zm0 6v3h11v-3z"
  ],
  "camera": [
    32,
    32,
    "M1 7h7l3-4h10l3 4h7v22H1zm15 3a8 8 0 1 0 0 16 8 8 0 0 0 0-16zm0 3a5 5 0 1 0 0 10 5 5 0 0 0 0-10z"
  ],
  "mic": [
    24,
    24,
    "M8 1h8l2 2v10l-3 3H9l-3-3V3zM8 5v2h8V5zm0 4v2h8V9z",
    "M3 10h2v4l3 3h8l3-3v-4h2v5l-4 4h-4v2h4v2H7v-2h4v-2H7l-4-4z"
  ]
}

function icon(name, ink) {
  var paths = icons[name]
  if (!Array.isArray(paths)) return ""
  var svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + paths[0] + ' ' + paths[1] + '" fill="' + ink + '">'
  for (var i = 2; i < paths.length; i++) svg += '<path fill-rule="evenodd" d="' + paths[i] + '"/>'
  return "data:image/svg+xml," + encodeURIComponent(svg + "</svg>")
}
