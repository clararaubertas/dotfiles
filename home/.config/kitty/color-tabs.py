#!/usr/bin/env python3
# Load tab_bar.py (palette + blinking) into already-running kitty instances,
# since kitty itself only reads tab_bar.py at startup. Re-run after editing
# tab_bar.py or tab_palette.py.
# Usage: color-tabs.py            -> every kitty socket in $XDG_RUNTIME_DIR
#        color-tabs.py SOCKET...  -> just those (unix:/run/user/1000/kitty-NNNN)
import glob, os, subprocess, sys

here = os.path.dirname(os.path.abspath(__file__))
rundir = os.environ.get('XDG_RUNTIME_DIR', '/run/user/%d' % os.getuid())
sockets = sys.argv[1:] or ['unix:' + p for p in sorted(glob.glob(os.path.join(rundir, 'kitty-*')))]
for to in sockets:
    try:
        r = subprocess.run(['kitten', '@', '--to', to, 'kitten', os.path.join(here, 'live_tab_bar.py')],
                           capture_output=True, text=True, timeout=5)
        ok, msg = r.returncode == 0, (r.stderr or r.stdout).strip()
    except subprocess.TimeoutExpired:
        ok, msg = False, 'timed out'
    print(f'{to}: ' + ('loaded' if ok else f'skipped ({msg})'))
