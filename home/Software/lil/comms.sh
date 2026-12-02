#!/bin/sh
# Opens the comms apps on workspace 3 without switching you there: "assign" rules in
# ~/.config/sway/config send each window to ws3 (Waterfox to ws2) as it opens.

# Right after boot the Wi-Fi often isn't up yet, and the comms apps don't retry:
# wee-slack gives up without joining the workspace, gcalcli/TickTick print errors,
# Gmail tabs show error pages. So wait until the internet is reachable (checked
# every 3s), but give up after 2 minutes and launch anyway.
i=0
until curl -s -o /dev/null --max-time 5 https://www.google.com/generate_204 || [ $i -ge 40 ]; do
  sleep 3
  i=$((i + 1))
done

# Slack via WeeChat + wee-slack, which live in the default toolbox container
# (the host is Fedora Atomic). Replaces the com.slack.Slack flatpak. The toolbox has
# no terminfo entry for kitty's TERM (xterm-kitty), so ncurses refuses to start;
# xterm-256color is one it has.
# Closing the kitty window doesn't stop a "toolbox run" process (the container keeps
# it alive), and a leftover WeeChat holds the lock on its config dir, which makes a new
# one exit immediately. So stop any leftover first; SIGTERM makes WeeChat quit cleanly.
if pkill -x weechat; then
  i=0
  while pgrep -x weechat >/dev/null && [ $i -lt 20 ]; do sleep 0.25; i=$((i + 1)); done
fi
# No --title: kitty would then ignore titles set by the program. WeeChat's
# kitty_title.py script sets "<workspace> (<channel>) (<unread>)".
swaymsg exec 'kitty --class=slack env TERM=xterm-256color toolbox run weechat'

# --hold keeps the window open after a command that prints and exits.
# gcal.sh shows this month's calendar with today's date in the window title. -o font_size
# applies only to this window; other kitty windows keep kitty.conf's size.
swaymsg exec "kitty --hold --class=gcal -o font_size=8 $(dirname "$0")/gcal.sh"
# today is a function in ~/.zshrc, so it needs an interactive zsh to load it.
# TT_REDRAW=1 (kitty's env option reaches the --hold shell too) makes tdone, hdone, tdue, tmove
# and tadd in this window redraw `today` afterwards.
swaymsg exec 'kitty --hold --class=ticktick -o env=TT_REDRAW=1 zsh -ic today'
swaymsg exec 'kitty --class=signal gurk'
# Text messages: the Emacs "sms" frame (replaces the Google Messages tab in Waterfox).
# It waits for the Emacs daemon, so run it in the background.
"$(dirname "$0")"/sms-frame.sh &

# Waterfox: two Gmail accounts, but only tabs that aren't already open
# or about to come back from session restore. Waterfox restores the last session on
# every start, so when it isn't running it is still launched (that does the restore),
# with any missing tabs added. This comes last because it may wait (see below).
#
# When sway restarts, the old Waterfox loses its display and takes a few seconds to
# die, so it can still be in "flatpak ps" when this runs. A Waterfox with no window
# in this sway is one of those: wait (up to 20s) for it to exit, or it is taken for
# a live one and no new one is launched.
waterfox_running() { flatpak ps --columns=application | grep -qx net.waterfox.waterfox; }
waterfox_has_window() { swaymsg -t get_tree | grep -q '"app_id": "waterfox"'; }
i=0
while waterfox_running && ! waterfox_has_window && [ $i -lt 40 ]; do
  sleep 0.5
  i=$((i + 1))
done

missing=$("$(dirname "$0")"/waterfox-missing-tabs.py \
  https://mail.google.com/mail/u/0/ \
  https://mail.google.com/mail/u/1/)
tabs=$(for url in $missing; do printf ' --new-tab %s' "$url"; done)
if [ -n "$tabs" ] || ! waterfox_running; then
  swaymsg exec "/usr/bin/flatpak run net.waterfox.waterfox$tabs"
fi
