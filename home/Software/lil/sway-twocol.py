#!/usr/bin/env python3
"""Keep sway workspaces as two side-by-side *tabbed* columns.

A new window opens in the column you are NOT in, covering the less recently
used of the two visible windows; the covered window stays as a tab behind it
(click it to swap back). So the two most recently used windows are in front.

The script also repairs the structure when it breaks:
  - a bare top-level window gets wrapped in its own tabbed column
    (or, if two columns already exist, pushed into the neighbouring one);
  - if only one column is left and it has several tabs, the visible one is
    moved out to form the second column again.

Toggle one-column mode (all windows as tabs filling the workspace) with:
    swaymsg -t send_tick twocol-toggle
Toggling back moves the window that was visible in the other column out
again, on the side it came from.

Move the focused window to the front of the other column with:
    swaymsg -t send_tick twocol-move
(the tab behind it shows in its old column; if it was alone there, it swaps
places with the window visible on the other side instead).

Usage: sway-twocol.py [WORKSPACE_NAME ...]   (default: 1)
"""
import sys

import i3ipc

WORKSPACES = sys.argv[1:] or ["1"]
SINGLE = {}  # ws name -> (window id to restore, "left"/"right") while collapsed


def find_ws(i3, name):
    for ws in i3.get_tree().workspaces():
        if ws.name == name:
            return ws
    return None


def mru_child(col):
    by_id = {n.id: n for n in col.nodes}
    for cid in col.focus:  # most recently focused first
        if cid in by_id:
            return by_id[cid]
    return col.nodes[-1]


def step(i3, name):
    """Apply one fix to the workspace. Return True if anything changed."""
    ws = find_ws(i3, name)
    if ws is None or not ws.nodes:
        return False
    cols = ws.nodes

    # 1. Bare windows directly on the workspace.
    for idx, c in enumerate(cols):
        if c.nodes:
            continue
        if len(cols) == 1:
            # Sole child: `layout tabbed` wraps it. (splitv here would flip
            # the whole workspace to vertical.)
            i3.command(f"[con_id={c.id}] layout tabbed")
        elif sum(1 for x in cols if x.nodes) >= 2:
            i3.command(f"[con_id={c.id}] move {'left' if idx > 0 else 'right'}")
        else:
            # Must splitv first, or `layout tabbed` wraps the whole workspace.
            i3.command(f"[con_id={c.id}] splitv; [con_id={c.id}] layout tabbed")
        return True

    # 2. Columns that aren't tabbed (e.g. someone pressed $mod+e).
    for c in cols:
        if c.layout != "tabbed" and not c.nodes[0].nodes:
            i3.command(f"[con_id={c.nodes[0].id}] layout tabbed")
            return True

    # 3. Only one column but several windows: split the visible one out.
    if len(cols) == 1 and len(cols[0].nodes) >= 2 and name not in SINGLE:
        split_out(i3, name, mru_child(cols[0]).id, "right")
        return True

    return False


def split_out(i3, name, wid, direction):
    for _ in range(30):
        i3.command(f"[con_id={wid}] move {direction}")
        ws = find_ws(i3, name)
        if ws is None or any(c.id == wid for c in ws.nodes):
            break


def toggle(i3, name, focused):
    ws = find_ws(i3, name)
    if name in SINGLE:
        restore, side = SINGLE.pop(name)
        if ws is not None and len(ws.nodes) == 1 and len(ws.nodes[0].nodes) >= 2:
            col = ws.nodes[0]
            ids = [n.id for n in col.nodes]
            if restore not in ids or restore == focused.id:
                # second most recently used tab
                restore = next((i for i in col.focus
                                if i in ids and i != focused.id), None)
            if restore is not None:
                split_out(i3, name, restore, side)
    else:
        restore, side = None, "right"
        if ws is not None and len(ws.nodes) == 2:
            mine = next((c for c in ws.nodes
                         if c.find_by_id(focused.id)), None)
            if mine is not None:
                other = ws.nodes[1] if mine.id == ws.nodes[0].id else ws.nodes[0]
                side = "right" if other.id == ws.nodes[1].id else "left"
                restore = mru_child(other).id if other.nodes else None
                cmds = [f"[con_id={focused.id}] mark --add _twocol"]
                cmds += [f"[con_id={n.id}] move container to mark _twocol"
                         for n in other.nodes]
                cmds.append(f"[con_id={focused.id}] unmark _twocol")
                SINGLE[name] = (restore, side)  # before the move events fire
                i3.command("; ".join(cmds))
        SINGLE[name] = (restore, side)
    i3.command(f"[con_id={focused.id}] focus")


def move_across(i3, name, focused):
    ws = find_ws(i3, name)
    if ws is None or name in SINGLE or len(ws.nodes) != 2:
        return
    mine = next((c for c in ws.nodes if c.find_by_id(focused.id)), None)
    if mine is None or not all(c.nodes for c in ws.nodes):
        return
    other = ws.nodes[1] if mine.id == ws.nodes[0].id else ws.nodes[0]
    target = mru_child(other).id
    if len(mine.nodes) == 1:
        i3.command(f"[con_id={focused.id}] swap container with con_id {target}")
    else:
        i3.command(f"[con_id={target}] mark --add _twocol; "
                   f"[con_id={focused.id}] move container to mark _twocol; "
                   f"[con_id={target}] unmark _twocol")
    i3.command(f"[con_id={focused.id}] focus")


def on_tick(i3, e):
    actions = {"twocol-toggle": toggle, "twocol-move": move_across}
    if e.payload not in actions:
        return
    focused = i3.get_tree().find_focused()
    ws = focused.workspace() if focused else None
    if ws is not None and ws.name in WORKSPACES:
        actions[e.payload](i3, ws.name, focused)
    normalize(i3)


def normalize(i3, *_):
    focused = i3.get_tree().find_focused()
    changed = False
    for name in WORKSPACES:
        for _ in range(20):  # bounded: never spin forever
            if not step(i3, name):
                break
            changed = True
    if changed and focused is not None and i3.get_tree().find_by_id(focused.id):
        i3.command(f"[con_id={focused.id}] focus")


def on_new(i3, e):
    """Sway puts a new window in the focused column; move it to the other
    one, so it covers the less recently used of the two visible windows."""
    tree = i3.get_tree()
    win = tree.find_by_id(e.container.id)
    ws = win.workspace() if win else None
    if ws is not None and ws.name in WORKSPACES and len(ws.nodes) == 2:
        col = next((c for c in ws.nodes
                    if any(n.id == e.container.id for n in c.nodes)), None)
        if col is not None and len(col.nodes) > 1:
            other = ws.nodes[1] if col.id == ws.nodes[0].id else ws.nodes[0]
            target = mru_child(other).id
            focused = tree.find_focused()
            refocus = (f'; [con_id={e.container.id}] focus'
                       if focused is not None and focused.id == e.container.id
                       else '')
            i3.command(f'[con_id={target}] mark --add _twocol; '
                       f'[con_id={e.container.id}] move container to mark _twocol; '
                       f'[con_id={target}] unmark _twocol' + refocus)
    normalize(i3)


def main():
    i3 = i3ipc.Connection()
    normalize(i3)
    i3.on(i3ipc.Event.WINDOW_NEW, on_new)
    i3.on(i3ipc.Event.TICK, on_tick)
    for ev in (i3ipc.Event.WINDOW_CLOSE,
               i3ipc.Event.WINDOW_MOVE, i3ipc.Event.WINDOW_FLOATING):
        i3.on(ev, normalize)
    i3.main()


if __name__ == "__main__":
    main()
