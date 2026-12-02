#!/bin/sh
# Calendar window for comms.sh: shows this month's calendar grid (without gcalcli's
# blank line between events). Whenever it draws a calendar, the window title becomes
# today's date and stays current: it changes at midnight, without rerunning anything.
#
# Any arguments pick another month, in any form gcalcli understands:
#   gcal.sh next month
#   gcal.sh march 2027
#   gcal.sh 2027-01-01
#
# If the first argument is a gcalcli command or option, it's passed straight to the compact
# gcalcli instead. calm and calw still set the date title; the others leave the title alone:
#   gcal.sh calw 2
#   gcal.sh calm --width 12
#   gcal.sh agenda
#
# -m, anywhere in the arguments, leaves out the Music Together classes (the "Class
# Schedule" calendar) from the calm/calw grids:
#   gcal.sh -m
#   gcal.sh next month -m

compact="$(dirname "$0")/gcalcli-compact.py"

# Take -m out of the arguments, wherever it is.
for a; do
  shift
  if [ "$a" = "-m" ]; then
    export GCAL_HIDE_CALENDARS="Class Schedule"
  else
    set -- "$@" "$a"
  fi
done

today() { date '+%a, %b %-d' | tr '[:upper:]' '[:lower:]'; }

# Sets the title to today's date and keeps it current.
#
# In kitty, "kitty @ set-window-title" sets a fixed title. The escape-code title would be
# overwritten as soon as this script exits, because kitty --hold then starts zsh, whose
# prompt sets its own title. A fixed title also can't be changed by zsh, so a background
# helper checks the date once a minute and resets the title when the day changes. It exits
# when the title can no longer be set, i.e. the window is gone. The lock (one per kitty
# window) means running gcal again in the same window doesn't start a second helper.
#
# Outside kitty there is no helper: the title is set once with the escape code.
#
# Only the calendar window itself (kitty --class=gcal, as comms.sh starts it) gets the date
# title. Running gcal in any other kitty tab leaves that tab's title alone: a pinned title
# there used to stick for good (until the tab closed) and hide titles set by whatever ran
# in the tab later, e.g. Claude Code sessions (fixed 2026-12-01).
in_calendar_window() {
  [ -n "$KITTY_PID" ] && ps -o args= -p "$KITTY_PID" 2>/dev/null | grep -q -- '--class[= ]gcal'
}
date_title() {
  t=$(today)
  if [ -n "$KITTY_WINDOW_ID" ] && ! in_calendar_window; then
    return
  fi
  if [ -n "$KITTY_WINDOW_ID" ] &&
     kitty @ set-window-title --match "id:$KITTY_WINDOW_ID" "$t" >/dev/null 2>&1; then
    lock="${XDG_RUNTIME_DIR:-/tmp}/gcal-title-${KITTY_PID:-0}-$KITTY_WINDOW_ID.lock"
    (
      flock -n 9 || exit 0
      last=$t
      while sleep 60; do
        now=$(today)
        [ "$now" = "$last" ] && continue
        kitty @ set-window-title --match "id:$KITTY_WINDOW_ID" "$now" || exit 0
        last=$now
      done
    ) 9>"$lock" </dev/null >/dev/null 2>&1 &
    return
  fi
  printf '\033]2;%s\007' "$t"
}

case "$1" in
  move)
    # gcal.sh move --to Family "piano": see gcal-move.py
    shift
    exec "$(dirname "$0")/gcal-move.py" "$@" ;;
  oneoff)
    # Agenda of one-off events only (no repeating ones, no weather), by default for the
    # next 3 months; or give a start and end like agenda: gcal.sh oneoff today "june 2027"
    shift
    export GCAL_ONEOFF=1
    [ $# -eq 0 ] && set -- "$(date +%Y-%m-%d)" "$(date -d '+3 months' +%Y-%m-%d)"
    exec "$compact" agenda "$@" ;;
  repeat)
    # gcal.sh repeat --calendar Family "Piano" "tuesday 4pm" 1h weekly: see gcal-repeat.py
    shift
    exec "$(dirname "$0")/gcal-repeat.py" "$@" ;;
  calm|calw)
    date_title
    exec "$compact" "$@" ;;
  -*|list|search|edit|delete|agenda|agendaupdate|updates|conflicts|quick|add|import|remind|init|config|util)
    exec "$compact" "$@" ;;
esac

date_title

# A range of months, one after the other, to scroll through:
#   gcal.sh jan-june 2027      gcal.sh nov-feb      gcal.sh dec 2026-mar 2027
# Without a year, the first month is this year's; the range wraps into the next year
# if the last month comes before the first.
case "$*" in
  *[A-Za-z]*-*[A-Za-z]*)
    all="$*"
    first=${all%%-*} last=${all#*-}
    year=$(printf '%s\n' "$last" | grep -o '[0-9]\{4\}')
    case "$first" in *[0-9][0-9][0-9][0-9]*) ;; *) first="$first ${year:-$(date +%Y)}" ;; esac
    case "$last" in *[0-9][0-9][0-9][0-9]*) ;; *) last="$last $(date +%Y)" ;; esac
    if ! start=$(date -d "1 $first" +%Y-%m-01 2>/dev/null) ||
       ! end=$(date -d "1 $last" +%Y-%m-01 2>/dev/null); then
      echo "gcal: can't read the months in '$*' (try e.g. jan-june 2027)" >&2
      exit 1
    fi
    # "nov-feb 2027": a year only on the last month belongs to it, so start a year earlier.
    [ "$start" \> "$end" ] && [ -n "$year" ] && start=$(date -d "$start -1 year" +%Y-%m-01)
    [ "$start" \> "$end" ] && end=$(date -d "$end +1 year" +%Y-%m-01)

    # Draw the months at the same time (each takes a few seconds), then print in order.
    # Output goes to files, so tell gcalcli the window's width.
    COLUMNS=$(stty size </dev/tty 2>/dev/null | cut -d' ' -f2)
    export COLUMNS
    dir=$(mktemp -d) || exit 1
    m=$start i=0
    while [ ! "$m" \> "$end" ]; do
      i=$((i + 1))
      "$compact" calm "$m" >"$dir/$(printf %03d $i)" 2>&1 &
      m=$(date -d "$m +1 month" +%Y-%m-01)
    done
    wait
    cat "$dir"/*
    rm -r "$dir"
    exit 0 ;;
esac

if [ $# -gt 0 ]; then
  # Run by hand for another month: the window is already its final width.
  exec "$compact" calm "$*"
fi

# The grid's columns stretch to fill the window's width, which is read once when it's
# drawn. At login the window starts out narrow, sharing workspace 3 with the other comms
# windows, and widens only when sway applies "layout tabbed". So wait until the width
# has stayed the same for 1.5 seconds (giving up after 15) before drawing.
cols=$(stty size </dev/tty 2>/dev/null | cut -d' ' -f2)
stable=0 waited=0
while [ "$stable" -lt 3 ] && [ "$waited" -lt 30 ]; do
  sleep 0.5
  now=$(stty size </dev/tty 2>/dev/null | cut -d' ' -f2)
  if [ "$now" = "$cols" ]; then stable=$((stable + 1)); else stable=0 cols=$now; fi
  waited=$((waited + 1))
done

"$compact" calm
