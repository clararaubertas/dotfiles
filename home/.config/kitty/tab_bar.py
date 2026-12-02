# Auto-colored powerline tabs for kitty (Solarized accents, see tab_palette.py).
# - Each tab gets an accent color from its tab id; the active tab is the full
#   accent, others are dark tints. `kitten @ set-tab-color` still overrides.
# - A tab that needs attention (a program in it rang the bell while you were
#   elsewhere) blinks until you visit it, instead of showing kitty's 🔔.
# Loaded at kitty startup via `tab_bar_style custom`; to load edits into a
# running kitty without restarting, run ~/.config/kitty/color-tabs.py.
import os
import sys
from time import monotonic

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import importlib  # noqa: E402

import tab_palette  # noqa: E402

# kitty caches imported modules, so a live reload (color-tabs.py) would keep
# the old palette without this
tab_palette = importlib.reload(tab_palette)

from kitty.fast_data_types import Screen, add_timer, get_boss  # noqa: E402
from kitty.tab_bar import (  # noqa: E402
    DrawData, ExtraData, TabBarData, as_rgb, draw_tab_with_powerline,
)

BLINK_INTERVAL = 0.5  # seconds per on/off phase


def blink_on() -> bool:
    return int(monotonic() / BLINK_INTERVAL) % 2 == 0


def colorize(tab: TabBarData) -> TabBarData:
    c = tab_palette.colors(tab.tab_id)
    if tab.needs_attention and not tab.is_active and blink_on():
        # flash: show the inactive tab in its full (active) colors
        c['inactive_bg'], c['inactive_fg'] = c['active_bg'], c['active_fg']
    return tab._replace(**{k: getattr(tab, k) if getattr(tab, k) is not None else v
                           for k, v in c.items()})


def draw_tab(
    draw_data: DrawData, screen: Screen, tab: TabBarData,
    before: int, max_tab_length: int, index: int, is_last: bool,
    extra_data: ExtraData,
) -> int:
    tab = colorize(tab)
    draw_data = draw_data._replace(bell_on_tab='')  # blinking replaces the 🔔
    screen.cursor.bg = as_rgb(draw_data.tab_bg(tab))
    screen.cursor.fg = as_rgb(draw_data.tab_fg(tab))
    if extra_data.next_tab is not None:
        nd = ExtraData()
        nd.prev_tab, nd.for_layout = extra_data.prev_tab, extra_data.for_layout
        nd.next_tab = colorize(extra_data.next_tab)
        extra_data = nd
    return draw_tab_with_powerline(
        draw_data, screen, tab, before, max_tab_length, index, is_last, extra_data)


_was_blinking: set = set()


def _tick(timer_id: int | None) -> None:
    boss = get_boss()
    for tm in boss.all_tab_managers:
        blinking = any(w.needs_attention for t in tm for w in t)
        key = tm.os_window_id
        if blinking or key in _was_blinking:  # one extra redraw to stop clean
            tm.mark_tab_bar_dirty()
        (_was_blinking.add if blinking else _was_blinking.discard)(key)


def start_blink_timer() -> None:
    boss = get_boss()
    if not getattr(boss, '_tab_blink_timer', None):
        boss._tab_blink_timer = add_timer(_tick, BLINK_INTERVAL, True)


start_blink_timer()
