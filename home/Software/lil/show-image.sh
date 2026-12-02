#!/bin/sh
# Show an image (a path or a file:// URL). Inside kitty it's drawn right in the terminal,
# in an overlay over the current window (e.g. gurk); press any key to close it. Outside
# kitty, it opens in imv.
#
# Used by open-url.sh (clicked file:// links in kitty) and, through show-image.desktop, as
# the default app for images (xdg-open, and gurk's Enter on a message with an attachment).

f=$1
case "$f" in
  file://*)
    f=${f#file://}
    f=${f#localhost}
    # decode %XX escapes (e.g. %20 for a space)
    f=$(printf '%s' "$f" | python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.stdin.read()), end="")')
    ;;
esac

# kitty's remote-control socket. Programs in a kitty window get $KITTY_LISTEN_ON, but kitty
# starts its open_url_with handler (open-url.sh, which execs this) without it, so then use
# kitty.conf's "listen_on unix:${XDG_RUNTIME_DIR}/kitty-{kitty_pid}" with the pid of the
# kitty we were started from (the nearest ancestor process that has a socket). Each kitty
# window here is its own kitty process, so guessing another socket would be wrong.
sock=$KITTY_LISTEN_ON
pid=$PPID
while [ -z "$sock" ] && [ "${pid:-1}" -gt 1 ]; do
  if [ -S "$XDG_RUNTIME_DIR/kitty-$pid" ]; then
    sock=unix:$XDG_RUNTIME_DIR/kitty-$pid
  else
    # parent pid: the field after ") <state>" in /proc/<pid>/stat
    pid=$(sed 's/.*) [A-Za-z] \([0-9]*\).*/\1/' "/proc/$pid/stat" 2>/dev/null)
  fi
done

if [ -n "$sock" ] &&
   kitty @ --to "$sock" launch --type=overlay --title "${f##*/}" \
     kitten icat --hold --align center "$f" >/dev/null 2>&1; then
  exit 0
fi
exec imv "$f"
