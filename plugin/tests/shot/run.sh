#!/usr/bin/env bash
# Offscreen shot or memory reading of the oc panel (see Shot.qml).
#   tests/shot/run.sh <state> <out.png|-> [theme dir] [ms]
# Exits 1 when QML logged a warning. Prints the MEM line.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
plugin="$(cd "$here/../.." && pwd)"
theme="$(realpath -- "${3:-$HOME/.config/omarchy/themes/grey-hour}")"
out="${2:--}"
[ "$out" != "-" ] && out="$(realpath -m -- "$out")" && mkdir -p "$(dirname "$out")"
log="$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QML_XHR_ALLOW_FILE_READ=1 \
  QT_FORCE_STDERR_LOGGING=1 QT_MESSAGE_PATTERN='[%{type}] %{message}' \
  timeout 60 /usr/bin/qml6 -I "$here/imports" "$here/Shot.qml" -- "$plugin" "$theme" "$1" "$out" "${4:-2600}" 2>&1)"
code=$?
printf '%s\n' "$log"
if grep -qE '^\[(warning|critical|fatal)\]' <<<"$log"; then echo "shot: QML logged warnings" >&2; exit 1; fi
exit "$code"
