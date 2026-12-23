.pragma library
// Theme roles from the active Omarchy theme's colors.toml. Nothing here is a
// colour of its own: a role missing from the theme is derived from the
// shell's foundational colours.

var ROLE_NAMES = ["phosphor", "ok", "warn", "fault", "ink", "inkDim", "track", "ground", "surface", "deep"]

// key = "#rrggbb" lines, as the shell's Color.loadColors reads them.
function parseColors(raw) {
  var named = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(/^\s*([A-Za-z0-9_-]+)\s*=\s*(?:"(#[0-9A-Fa-f]{6})"|'(#[0-9A-Fa-f]{6})'|(#[0-9A-Fa-f]{6}))(?:\s*(?:#.*)?$)/)
    if (m) named[m[1]] = (m[2] || m[3] || m[4]).toLowerCase()
  }
  return named
}

function channels(c) {
  var s = String(c || "").replace(/^#/, "")
  if (s.length === 8) s = s.slice(2)   // QColor's #aarrggbb
  var n = parseInt(s, 16)
  if (s.length !== 6 || !isFinite(n)) return [0, 0, 0]
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255]
}

function hex2(v) {
  var s = Math.max(0, Math.min(255, Math.round(v))).toString(16)
  return s.length < 2 ? "0" + s : s
}

// a blended toward b by t (0 = a, 1 = b), as "#rrggbb".
function mix(a, b, t) {
  var x = channels(a), y = channels(b)
  return "#" + hex2(x[0] + (y[0] - x[0]) * t) + hex2(x[1] + (y[1] - x[1]) * t) + hex2(x[2] + (y[2] - x[2]) * t)
}

// c taken toward black by t.
function darken(c, t) {
  var x = channels(c)
  return "#" + hex2(x[0] * (1 - t)) + hex2(x[1] * (1 - t)) + hex2(x[2] * (1 - t))
}

function rgb(c) {
  return mix(c, c, 0)
}

// named: parseColors of the theme file. base: the shell's Color, as strings
// { accent, foreground, background, urgent, warning }. The shell's colours
// win where it has them: a theme switch reaches it over IPC first.
function roles(named, base) {
  var n = named || {}
  var ground = rgb(base.background)
  var ink = rgb(base.foreground)
  return {
    phosphor: rgb(base.accent),
    ok: n.green || n.color2 || rgb(base.accent),
    warn: rgb(base.warning),
    fault: rgb(base.urgent),
    ink: ink,
    inkDim: n.dark_foreground || mix(ink, ground, 0.5),
    track: n.selection || mix(ground, ink, 0.12),
    ground: ground,
    surface: n.lighter_background || mix(ground, ink, 0.04),
    deep: n.dark_background || darken(ground, 0.3)
  }
}

// Text contrast is evaluated once per palette, never per row.
function luminance(color) {
  const [r, g, b] = channels(color).map(n => {
    const x = n / 255
    return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

function contrast(a, b) {
  const x = luminance(a), y = luminance(b)
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
}

function opposite(bg) {
  const black = rgb("000000"), white = rgb("ffffff")
  return contrast(black, bg) > contrast(white, bg) ? black : white
}

function readable(fg, bg) {
  if (contrast(fg, bg) >= 4.5) return fg
  const end = opposite(bg)
  for (let i = 1; i < 256; i++) {
    const color = mix(fg, end, i / 256)
    if (contrast(color, bg) >= 4.5) return color
  }
  return end
}

// Keep the raw signal colours for art and meters. Text needs a separate
// contrast check for each opaque background it can actually land on.
function textRoles(r) {
  const result = {
    onAccent: opposite(r.phosphor), okFillText: opposite(r.ok),
    warnFillText: opposite(r.warn), faultFillText: opposite(r.fault)
  }
  const inks = { body: r.ink, secondary: r.inkDim, accent: r.phosphor,
                 ok: r.ok, warn: r.warn, fault: r.fault }
  const faces = { "": r.ground, OnSurface: r.surface, OnTrack: r.track }
  for (const suffix in faces) {
    for (const name in inks) {
      result[name + "Text" + suffix] = readable(inks[name], faces[suffix])
    }
  }
  return result
}
