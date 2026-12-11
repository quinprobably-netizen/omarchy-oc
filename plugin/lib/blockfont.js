.pragma library
.import "qathode/glyphs.js" as Glyphs
// The block letters oc needs beyond the kit's (qathode lib/glyphs.js has
// digits, A C E I K N O P R S T U, / . and space): profile names are free
// text, so the headline needs the rest of the alphabet and the hyphen.
// Same rules as the kit's: three rows of █ ▀ ▄ (or space) per character.
// Kit candidate: these letters, and a way for a plugin to add glyphs.
//
// Loading this script adds them to the kit's map (one shared library copy
// per plugin), before any BlockText reads it: Panel.qml imports it.

var EXTRA = {
  "B": ["█▀▄", "█▀▄", "▀▀ "],
  "D": ["█▀▄", "█ █", "▀▀ "],
  "F": ["█▀▀", "█▀▀", "▀  "],
  "G": ["█▀▀", "█ ▄", "▀▀▀"],
  "H": ["█ █", "█▀█", "▀ ▀"],
  "J": ["  █", "▄ █", "▀▀▀"],
  "L": ["█  ", "█  ", "▀▀▀"],
  "M": ["█▄█", "█ █", "▀ ▀"],
  "Q": ["█▀█", "█ █", "▀▀█"],
  "V": ["█ █", "█ █", " ▀ "],
  "W": ["█ █", "█▄█", "▀ ▀"],
  "X": ["▀▄▀", "▄▀▄", "▀ ▀"],
  "Y": ["█ █", "▀█▀", " ▀ "],
  "Z": ["▀▀█", "▄▀ ", "▀▀▀"],
  "-": ["  ", "▀▀", "  "]
}

// Adds the letters the kit lacks to its map; one the kit has stays the kit's.
function install(glyphs) {
  for (var k in EXTRA) if (!glyphs.has(k)) glyphs.GLYPHS[k] = EXTRA[k]
}

if (typeof Glyphs !== "undefined") install(Glyphs)
if (typeof module !== "undefined") module.exports = { EXTRA: EXTRA, install: install }
