#!/bin/bash
# mem.sh [N]: where memory is going, summed per program (all of a program's processes together).
# Shows the top N (default 12) by RAM in use now, then by memory swapped out (which top/btop
# don't count against programs), then the totals.

n=${1:-12}

echo "== In RAM (resident)"
ps -eo rss=,comm= |
  awk '{m[$2]+=$1; c[$2]++} END {for (p in m) printf "%7.0f MB  %3d× %s\n", m[p]/1024, c[p], p}' |
  sort -rn | head -"$n"

echo
echo "== In swap"
for f in /proc/[0-9]*/status; do
  awk '/^Name:/{n=$2} /^VmSwap:/{s=$2} END{if (s>0) print s, n}' "$f" 2>/dev/null
done |
  awk '{m[$2]+=$1} END {for (p in m) printf "%7.0f MB  %s\n", m[p]/1024, p}' |
  sort -rn | head -"$n"

echo
free -h
# the same figures waybar's memory module shows: used = total − available
awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} /^SwapTotal:/{st=$2} /^SwapFree:/{sf=$2}
     END {printf "waybar view: RAM %d%% used (%.1f of %.1f GB) · swap %d%% used (%.1f of %.0f GB)\n",
          (t-a)*100/t, (t-a)/1048576, t/1048576, st ? (st-sf)*100/st : 0, (st-sf)/1048576, st/1048576}' /proc/meminfo

# per-tab memory isn't visible from outside the browser (see about:processes); the count is a hint
echo
python3 -I "$(dirname "$(readlink -f "$0")")/waterfox-tabs.py"
