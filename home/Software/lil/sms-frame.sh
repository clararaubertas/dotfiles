#!/bin/sh
# Opens the text-message list (M-x sms, ~/.emacs.d/sms/sms.el) in an Emacs frame
# named "sms". The sway config moves that frame to workspace 3. A frame with an
# explicit name keeps that title whatever buffer it shows.
#
# swaygrid.sh starts the Emacs daemon at the same time comms.sh runs, so wait for
# the daemon to answer (it only does once ~/.emacs has loaded), up to a minute.
i=0
until emacsclient -e t >/dev/null 2>&1; do
  [ $i -ge 60 ] && exit 1
  sleep 1
  i=$((i + 1))
done

find_frame='(seq-find (lambda (f) (equal (frame-parameter f (quote name)) "sms")) (frame-list))'

# Make the frame unless one exists (comms.sh run again). A new frame shows the
# dashboard first, so the list goes in afterwards, once that has happened.
if [ "$(emacsclient -e "(and $find_frame t)")" != "t" ]; then
  emacsclient -c -n -F '((name . "sms"))' >/dev/null
  sleep 1
fi
emacsclient -e "(let ((f $find_frame)) (when f (with-selected-frame f (sms))) nil)" >/dev/null
