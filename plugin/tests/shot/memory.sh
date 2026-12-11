#!/usr/bin/env bash
# Median VmRSS (kB) of N offscreen runs per state, against the no-plugin
# baseline, with the software renderer (VRAM is counted as RAM here).
#   tests/shot/memory.sh [runs] [states...]
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
runs="${1:-7}"; shift || true
states=("$@"); [ "${#states[@]}" -eq 0 ] && states=(closed glance cpu fans)
median() { sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }
measure() {
  for _ in $(seq "$runs"); do "$here/run.sh" "$1" - 2>/dev/null | sed -n 's/.*MEM rss_kb=\([0-9]*\).*/\1/p'; done | median
}
base="$(measure none)"
printf '%-10s %7s kB\n' none "$base"
for s in "${states[@]}"; do
  m="$(measure "$s")"
  printf '%-10s %7s kB  %+6d kB\n' "$s" "$m" "$((m - base))"
done
