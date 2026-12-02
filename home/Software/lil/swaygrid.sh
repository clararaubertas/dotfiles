# Fills workspace 5 with terminal toys, then arranges them. The sway config's
# "assign [app_id=...] workspace $ws5" rule puts each window on workspace 5 no matter
# which workspace has focus when it appears, so this can run at the same time as
# comms.sh (which switches to workspace 3).

swaymsg "workspace 5"
kitty --class=weather /home/clara/Software/lil/lolhost.sh &
kitty --class=matrix tarts matrix &
kitty --class=cube tarts cube &
kitty --class=oblique -e /home/clara/Software/lil/oblique.sh &
kitty --class=jenny -e /home/clara/Software/lil/jenny.sh &
swaymsg "[app_id=matrix] focus; resize set height 300px; splith"
kitty --class=fortunes -e /home/clara/Software/lil/oblique.sh &
kitty --class=stars tarts constellation &

# The swaymsg "[app_id=...]" commands below do nothing for a window that doesn't exist
# yet, so wait until all of them are open (checking every 0.2s, giving up after 10s).
want='weather matrix cube oblique jenny fortunes stars'
tries=0
while [ "$tries" -lt 50 ]; do
  have=$(swaymsg -t get_tree | jq -r '.. | objects | .app_id? // empty')
  missing=0
  for id in $want; do
    printf '%s\n' "$have" | grep -qx "$id" || missing=1
  done
  [ "$missing" -eq 0 ] && break
  sleep 0.2
  tries=$((tries + 1))
done

swaymsg "[app_id=fortunes] focus; border pixel;  splith; move right;"
swaymsg "[app_id=jenny] focus; border pixel;  splith; move down;"
swaymsg "[app_id=stars] focus; border pixel;  splith; move right;"

swaymsg "[app_id=matrix] focus; border pixel;  splith; move right;"
swaymsg "[app_id=oblique] focus; border pixel;  splith; move right;"
swaymsg "[app_id=cube] focus; border pixel;  splith; move up;"

swaymsg "[app_id=weather] focus; move down; gaps inner current set 10; gaps outer current set 10; border pixel"

swaymsg "[title=^tarts$] focus; gaps inner current set 20; gaps outer current set 20; border pixel"


swaymsg "workspace 1"
kitty --class=stats /home/clara/Software/lil/stats.sh &

swaymsg "workspace 1"

# Emacs as a server: `emacs --daemon` returns once init has loaded, then open a window on it.
# $EDITOR (emacsclient, set in ~/.zshrc) opens files in this same Emacs.
emacs --daemon
emacsclient -c -n

