#!/usr/bin/env bash
# The plugin's tests: the node suites, the QML tests offscreen against the
# stubs in tests/shot/imports (fails on any QML warning), then the panel in
# the shell's real KeyboardPanel (tests/realshell-check.sh).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
node --test "$here"/*.test.js || exit 1
log="$(QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 QML_XHR_ALLOW_FILE_READ=1 \
  /usr/lib/qt6/bin/qmltestrunner -import "$here/shot/imports" -input "$here/qml" 2>&1)"
code=$?
printf '%s\n' "$log"
if grep -qE '^(QWARN|QCRITICAL|QFATAL)|: (warning|Warning)' <<<"$log"; then echo "run.sh: QML logged warnings" >&2; exit 1; fi
[ "$code" -eq 0 ] || exit "$code"
"$here/realshell-check.sh"
