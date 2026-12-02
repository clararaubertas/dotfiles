#!/bin/sh
# kitty's open_url_with: web links open as a tab in Waterfox on workspace 2.
# Waterfox puts outside links in its most recently focused window, which may be on
# another workspace (Gmail on 3), so focus a workspace-2 Waterfox window first.
url=$1
case "$url" in
  http://*|https://*) ;;
  # images (e.g. Signal attachments in gurk) are shown right in the terminal
  file://*.[jJ][pP][gG]|file://*.[jJ][pP][eE][gG]|file://*.[pP][nN][gG]|file://*.[gG][iI][fF]|file://*.[wW][eE][bB][pP])
    exec "$(dirname "$0")"/show-image.sh "$url" ;;
  *) exec xdg-open "$url" ;;
esac

if swaymsg -q '[app_id="waterfox" workspace="^2$"] focus' 2>/dev/null; then
  exec /usr/bin/flatpak run net.waterfox.waterfox --new-tab "$url"
else
  swaymsg -q 'workspace 2'
  exec /usr/bin/flatpak run net.waterfox.waterfox --new-window "$url"
fi
