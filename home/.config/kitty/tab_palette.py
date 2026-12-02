# Shared tab palette for tab_bar.py and color-tabs.py (Solarized accents).
# Tab N gets ACCENTS[N % len(ACCENTS)]; the order alternates warm/cool so
# neighbouring tabs contrast. Active tab = accent on base03 text; inactive tabs
# = the same accent darkened (same hue, not desaturated), with base2 (warm white) text.

ACCENTS = [
    0x268bd2,  # blue
    0xcb4b16,  # orange
    0x859900,  # green
    0xd33682,  # magenta
    0x2aa198,  # cyan
    0xb58900,  # yellow
    0x6c71c4,  # violet
    # red (0xdc322f) left out: reads as an alarm and clashes with blinking
]
BASE03 = 0x002b36
BASE02 = 0x073642
BASE2 = 0xeee8d5  # warm white

INACTIVE_DARKEN = 0.45  # inactive tab = accent brightness x this (0..1)


def _mix(a: int, b: int, t: float) -> int:
    out = 0
    for shift in (16, 8, 0):
        ca, cb = (a >> shift) & 0xff, (b >> shift) & 0xff
        out |= round(cb + (ca - cb) * t) << shift
    return out


def colors(tab_id: int) -> dict:
    accent = ACCENTS[tab_id % len(ACCENTS)]
    return {
        'active_bg': accent,
        'active_fg': BASE03,
        'inactive_bg': _mix(accent, 0x000000, INACTIVE_DARKEN),
        'inactive_fg': BASE2,
    }
