# Custom kitten: load tab_bar.py into an already-running kitty (no restart).
# Run via ~/.config/kitty/color-tabs.py, or: kitten @ kitten live_tab_bar.py
import os
import runpy

from kittens.tui.handler import result_handler


def main(args: list[str]) -> str:
    return ''


@result_handler(no_ui=True)
def handle_result(args: list[str], answer: str, target_window_id: int, boss) -> None:
    from kitty.constants import config_dir  # kittens run without __file__
    path = os.path.join(config_dir, 'tab_bar.py')
    m = runpy.run_path(path)
    # replace an earlier live load's timer so the new code's tick runs
    old = getattr(boss, '_tab_blink_timer', None)
    if old:
        from kitty.fast_data_types import remove_timer
        remove_timer(old)
        boss._tab_blink_timer = None
    m['start_blink_timer']()
    for tm in boss.all_tab_managers:
        for tab in tm:
            # drop colors set earlier by set-tab-color so the palette applies
            tab.active_fg = tab.active_bg = tab.inactive_fg = tab.inactive_bg = None
        tm.tab_bar.draw_func = m['draw_tab']
        tm.mark_tab_bar_dirty()
