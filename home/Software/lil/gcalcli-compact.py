#!/usr/bin/python3
"""gcalcli without blank lines in the calm/calw grids.

gcalcli starts every event title in the grid with a newline, which shows up as an
empty line above each event in a day box, and it has no option to turn that off.
This removes those newlines before the grid is drawn, then runs gcalcli as usual.

gcalcli also prints each week's events one line at a time until it has printed a line
where every day is empty, so each week ends with a blank row. That row is dropped too.

Each date in the calm grid gets its weekday ("07 Mon"), so it's readable once the
header row has scrolled out of view.

It also fixes multi-day all-day events that end on the first day of a week being drawn
in the wrong box (see _compact_week_events).

In calm, the first and last weeks show the previous and next month's days too (dimmed),
with their events. Events are coloured by calendar, in Solarized (CALENDAR_COLORS, read from ~/.config/gcalcli-compact.json).
Use it like gcalcli: gcalcli-compact.py calm --width 12
"""
import io
import json
import os
import re
import sys
from datetime import date, timedelta

from dateutil.parser import parse as parse_datetime
from gcalcli import config
from gcalcli.cli import main
from gcalcli.gcal import GoogleCalendarInterface
from gcalcli.printer import Printer

_get_week_events = GoogleCalendarInterface._get_week_events
_graph_events = GoogleCalendarInterface._GraphEvents
_cal_query = GoogleCalendarInterface.CalQuery
_search_for_events = GoogleCalendarInterface._search_for_events
_calendar_color = GoogleCalendarInterface._calendar_color

# Each calendar's event colour, by its name as `gcalcli list` shows it. Calendars not
# listed keep gcalcli's colours (by access: owner / writer / reader).
SOLARIZED = {
    'yellow': '#b58900', 'orange': '#cb4b16', 'magenta': '#d33682',
    'violet': '#6c71c4', 'blue': '#268bd2', 'cyan': '#2aa198', 'green': '#859900',
    'base01': '#586e75', 'base1': '#93a1a1',  # grey, light grey
}
# The calendar names are personal, so they live outside the dotfiles repo, in
# ~/.config/gcalcli-compact.json:
#   {"calendar_colors": {"Family": "cyan", ...},
#    "hide_recurring": {"someone@gmail.com": ["Water plants", ...]}}
# hide_recurring: repeating events not drawn in calm/calw, by calendar and exact title
# (one-off events with the same title still are). They're still in Google Calendar and
# in `gcalcli agenda`. A missing file just means gcalcli's own colours, nothing hidden.
try:
    with open(os.path.expanduser('~/.config/gcalcli-compact.json')) as _f:
        _settings = json.load(_f)
except FileNotFoundError:
    _settings = {}
CALENDAR_COLORS = _settings.get('calendar_colors', {})
HIDE_RECURRING = {cal: set(titles)
                  for cal, titles in _settings.get('hide_recurring', {}).items()}
_msg = Printer.msg

COLOR = re.compile(r'\x1b\[[0-9;]*m')
# A grid row with nothing but borders and spaces, once each border is replaced by '|'.
BLANK_ROW = re.compile(r'\|( +\|)+')
# A week's first row: each day is "07", today is "10 **", other months' days are blank
# (or just " **" when today is in the other month).
DATE_ROW = re.compile(r'\|((\d\d)?( \*\*)? *\|)+')


def _graph_without_blank_rows(self, *args, **kwargs):
    # Printer.msg's file argument defaults to the sys.stdout of import time, so
    # redirecting sys.stdout wouldn't catch it. Collect its output instead.
    buf = io.StringIO()
    Printer.msg = lambda p, msg, colorname='default', file=None: _msg(
        p, msg, colorname, buf if file in (None, sys.stdout) else file)
    if args and args[0] == 'calm' and len(args) == 4:
        # gcalcli drops events from the front of the list while they start before
        # the 1st, which would empty the previous month's days in the top week (see
        # _fill_other_months). Put the month's first event in front: it comes first
        # on its own day anyway, so no day's order changes.
        cmd, start, count, events = args
        i = next((i for i, e in enumerate(events) if e['s'] >= start), 0)
        args = (cmd, start, count, [events[i]] + events[:i] + events[i + 1:]) if i else args
    try:
        return _graph_events(self, *args, **kwargs)
    finally:
        Printer.msg = _msg
        # The border may be a terminal line-drawing escape (ESC(0 x ESC(B), not a
        # plain character, so compare against gcalcli's own border string.
        vrt = self.printer.art['vrt']
        names = _column_day_names(self)
        after_divider = False
        out = []
        date_rows = []
        for line in buf.getvalue().splitlines(keepends=True):
            plain = COLOR.sub('', line).replace(vrt, '|').rstrip('\n')
            if BLANK_ROW.fullmatch(plain):
                continue
            if after_divider and DATE_ROW.fullmatch(plain) and re.search(r'\d', plain):
                line = _label_dates(line, vrt, names)
                date_rows.append(len(out))
            # Dividers are drawn with corner/tee pieces, never the vertical border.
            after_divider = plain.strip() != '' and '|' not in plain
            out.append(line)
        if args and args[0] == 'calm' and date_rows:
            # args[1] is the 1st of the month being shown.
            prev_month_days = (args[1] - timedelta(days=1)).day
            width = self.options['cal_width']
            first, last = date_rows[0], date_rows[-1]
            out[first] = _fill_other_months(out[first], vrt, names, width,
                                            before=prev_month_days)
            out[last] = _fill_other_months(out[last], vrt, names, width)
        sys.stdout.write(''.join(out))


def _column_day_names(self):
    # Same order as gcalcli's header row (see GoogleCalendarInterface._GraphEvents).
    days = 7 if self.options['cal_weekend'] else 5
    names = [date(2001, 1, i + 1).strftime('%a') for i in range(days)]  # 2001-01-01: Mon
    if (self.options['week_start'] != config.WeekStart.MONDAY
            or not self.options['cal_weekend']):
        names = names[6:] + names[:6]
    return names


def _label_dates(line, vrt, names):
    # Turn "07" into "07 Mon" (and today's "10 **" into "10 Tue **") in a week's date
    # row, so the weekday shows even when the header has scrolled away. The label takes
    # the place of the cell's trailing padding, so it's left out of a cell too narrow
    # for it.
    cells = line.split(vrt)
    for j, cell in enumerate(cells[1:1 + len(names)], start=1):
        name = names[j - 1]
        cells[j] = re.sub(r'(\d\d)((?: \*\*)?) {%d}' % (len(name) + 1),
                          lambda m: f'{m[1]} {name}{m[2]}', cell, count=1)
    return vrt.join(cells)


DIM, UNDIM = '\x1b[2m', '\x1b[22m'


def _fill_other_months(line, vrt, names, width, before=None):
    # gcalcli leaves the days of the first and last weeks that fall in the previous or
    # next month blank. Number them (dimmed, with the weekday like the other dates) so
    # those weeks are complete. Their events are drawn too, since _calm_query fetches
    # them. With BEFORE (the number of days in the previous month), fill the blanks
    # before the 1st; without it, fill the blanks after the month's last day, from 01.
    cells = line.split(vrt)
    day_cells = cells[1:1 + len(names)]
    plain = [COLOR.sub('', c) for c in day_cells]
    numbered = [j for j, p in enumerate(plain) if re.match(r'\d\d', p)]
    if not numbered:
        return line
    if before is None:
        days = {j: n for n, j in enumerate(range(numbered[-1] + 1, len(day_cells)), 1)}
    else:
        days = {j: before - numbered[0] + 1 + j for j in range(numbered[0])}
    for j, n in days.items():
        today = ' **' if plain[j].startswith(' **') else ''
        text = f'{n:02d}'
        if len(text) + 1 + len(names[j]) + len(today) <= width:
            text += ' ' + names[j]
        cells[j + 1] = re.sub(r'^((?:\x1b\[[0-9;]*m)*)(?: \*\*)? {%d}' % len(text),
                              lambda m: m[1] + DIM + text + today + UNDIM,
                              day_cells[j], count=1)
    return vrt.join(cells)


# Calendars left out of calm/calw entirely, comma-separated (gcal.sh -m sets it).
HIDE_CALENDARS = {c.strip() for c in os.environ.get('GCAL_HIDE_CALENDARS', '').split(',')
                  if c.strip()}


# `gcal oneoff` (GCAL_ONEOFF set): only events that don't repeat, and none from these
# calendars (one event a day each, so they'd swamp the list). From
# ~/.config/gcalcli-compact.json: "oneoff_skip_calendars": ["Weather for ...", ...]
ONEOFF_SKIP_CALENDARS = set(_settings.get('oneoff_skip_calendars', []))


def _oneoff_search(self, start, end, text):
    return [e for e in _search_for_events(self, start, end, text)
            if not e.get('recurringEventId')
            and (e.get('gcalcli_cal') or {}).get('summary') not in ONEOFF_SKIP_CALENDARS
            and (e.get('gcalcli_cal') or {}).get('summary') not in HIDE_CALENDARS]


def _hidden(event):
    cal = (event.get('gcalcli_cal') or {}).get('summary')
    return (cal in HIDE_CALENDARS
            or (event.get('recurringEventId')
                and event.get('summary') in HIDE_RECURRING.get(cal, ())))


def _calm_query(self, cmd, start_text='', count=1):
    # Leave out hidden events (HIDE_RECURRING_FROM) in calm and calw.
    # calm only fetches events within the month. Fetch a week more on each side, so the
    # other months' days in the top and bottom weeks (see _fill_other_months) show
    # their events.
    pad = timedelta(days=7 if cmd == 'calm' else 0)
    search = self._search_for_events
    self._search_for_events = lambda start, end, text: [
        e for e in search(start - pad, end + pad, text) if not _hidden(e)]
    try:
        return _cal_query(self, cmd, start_text, count)
    finally:
        del self._search_for_events


def _solarized_calendar_color(self, event, override_color=False):
    # Colour events by calendar using CALENDAR_COLORS. gcalcli only knows 16 named
    # terminal colours, so each Solarized colour is added to its colour table under a
    # new name, as an exact (24-bit) colour.
    name = CALENDAR_COLORS.get((event.get('gcalcli_cal') or {}).get('summary'))
    if name is None or override_color:
        return _calendar_color(self, event, override_color)
    key = 'solarized-' + name
    if key not in self.printer.colors:
        r, g, b = (int(SOLARIZED[name][i:i + 2], 16) for i in (1, 3, 5))
        self.printer.colors[key] = f'\033[0;38;2;{r};{g};{b}m'
    return key


_set_event_start_end = GoogleCalendarInterface._SetEventStartEnd


def _set_event_start_end_fixed(self, start, end, event):
    # gcalcli 4.5.1 has a typo here (`event['e'] - parse(end)` instead of `=`), so
    # after [w]hen in `gcalcli edit` the event keeps its old end time. Changing the
    # time a second time then works out a negative length from the old end, and
    # saving fails with "The specified time range is empty".
    event = _set_event_start_end(self, start, end, event)
    event['e'] = parse_datetime(end)
    return event


_edit_event = GoogleCalendarInterface._edit_event


def _ask(self, question, choices):
    self.printer.msg(question, 'magenta')
    val = input().strip().lower()
    if val == 'q':
        sys.stdout.write('\n')
        sys.exit(0)
    return val if val in choices else ''


class _SeriesPatcher:
    """Stands in for gcalcli's events() service while editing a whole series: sends
    the patch to the series instead of the one occurrence, with any change of time
    applied to the series' own start (its first occurrence)."""

    def __init__(self, events, series, instance):
        self.events, self.series, self.instance = events, series, instance

    def __getattr__(self, name):
        return getattr(self.events, name)

    def patch(self, calendarId, eventId, body):
        body = dict(body)
        old_s, new_s = self.instance['start'], body.get('start')
        if new_s == old_s and body.get('end') == self.instance['end']:
            body.pop('start', None)  # time unchanged: leave the series' times alone
            body.pop('end', None)
        else:
            key = 'date' if old_s.get('date') else 'dateTime'
            o, n = parse_datetime(old_s[key]), parse_datetime(new_s[key])
            if o.date() != n.date():
                raise _SeriesDayChange
            length = parse_datetime(body['end'][key]) - n
            first = parse_datetime(self.series['start'][key]) + (n - o)
            fmt = (lambda d: d.date().isoformat()) if key == 'date' else (
                lambda d: d.isoformat())
            tz = self.series['start'].get('timeZone')
            body['start'] = {key: fmt(first), **({'timeZone': tz} if tz else {})}
            body['end'] = {key: fmt(first + length), **({'timeZone': tz} if tz else {})}
        return self.events.patch(calendarId=calendarId, eventId=self.series['id'],
                                 body=body)


class _SeriesDayChange(Exception):
    pass


def _edit_event_explained(self, event):
    # For a repeating event, ask first whether to edit just this occurrence or the
    # whole series (gcalcli only ever edits the one occurrence).
    #
    # Events Gmail makes from emails (flights, hotels, ...) can't have their title,
    # time, place or description changed; Google answers a bare "Bad Request". Say
    # why instead of crashing, and go on to the next match.
    from googleapiclient.errors import HttpError
    get_events = self.get_events
    series_id = event.get('recurringEventId')
    if series_id:
        scope = _ask(self, 'This repeats. Edit [o]nly this one, [a]ll of them, '
                           'or [N]either / [q]uit: ', ('o', 'a'))
        if not scope:
            return
        if scope == 'a':
            cal_id = event['gcalcli_cal']['id']
            series = get_events().get(calendarId=cal_id, eventId=series_id).execute()
            instance = {'start': dict(event['start']), 'end': dict(event['end'])}
            self.get_events = lambda: _SeriesPatcher(get_events(), series, instance)
            self.printer.msg('Editing the whole series. A new time changes every '
                             'occurrence\'s time (same day of the week).\n', 'yellow')
    try:
        return _edit_event(self, event)
    except _SeriesDayChange:
        self.printer.err_msg(
            'Not saved: moving a whole series to a different day isn\'t supported here\n'
            '(its repeat rule names the days). Change the time only, or change the day\n'
            'on the web or your phone.\n')
    except HttpError as exc:
        if event.get('eventType') != 'fromGmail':
            raise
        self.printer.err_msg(
            'Not saved: Gmail made this event from an email, and Google only lets you\n'
            'change its colour and reminders. To change anything else, delete it\n'
            '(gcal delete) and add your own, or fix it at the source (e.g. the airline).\n')
    finally:
        self.get_events = get_events


_delete_event = GoogleCalendarInterface._delete_event
_deleted_series = set()


def _delete_event_series(self, event):
    # For a repeating event, offer to delete just this occurrence or the whole series
    # (gcalcli only ever deletes the one occurrence).
    series_id = event.get('recurringEventId')
    if not series_id or self.expert:
        return _delete_event(self, event)
    if series_id in _deleted_series:
        self.printer.msg('(Already deleted with its series.)\n', 'yellow')
        return
    val = _ask(self, 'This repeats. Delete [N]o, [y]es this one, [a]ll of them '
                     '(past ones too), [q]uit: ', ('y', 'a'))
    cal_id = event['gcalcli_cal']['id']
    if val == 'y':
        self.delete(cal_id, event['id'])
        self.printer.msg('Deleted!\n', 'red')
    elif val == 'a':
        self.delete(cal_id, series_id)
        _deleted_series.add(series_id)
        self.printer.msg('Deleted the whole series!\n', 'red')


_modify_events = GoogleCalendarInterface.ModifyEvents


def _modify_events_upcoming(self, work, search_text, start=None, end=None,
                            expert=False):
    # `gcalcli edit/delete "piano"` lists every match ever, oldest first, so a
    # repeating event means saying no to years of past ones first. Without a start
    # date, start from now, so the next upcoming match comes first. (Give a start date
    # for past events: gcal edit "piano" 2026-01-01.)
    if start is None:
        start = self.now
    return _modify_events(self, work, search_text, start=start, end=end, expert=expert)


_print_event = GoogleCalendarInterface._PrintEvent
# A timed agenda line without an end time: "  2:30pm" padded to 7, 3 spaces, an empty
# 7-wide end-time column, 2 spaces, then the title.
_TIMED_LINE = re.compile(r'  (.{7}) {12}(?=\S)')


def _print_event_aligned(self, event, prefix):
    # In agenda, start timed events' titles in the same column as all-day ones, with
    # the time just to their left (right-aligned, so 9:30am and 10:00am line up).
    printer = self.printer
    msg = printer.msg

    def aligned(text, *args, **kwargs):
        text = _TIMED_LINE.sub(lambda m: '  ' + m[1].strip().rjust(7) + '  ', text,
                               count=1)
        return msg(text, *args, **kwargs)

    printer.msg = aligned
    try:
        return _print_event(self, event, prefix)
    finally:
        printer.msg = msg


def _compact_week_events(self, start_dt, end_dt, event_list):
    # end_dt is the start of the next week. gcalcli checks whether a multi-day all-day
    # event's last day is after it with ">" instead of ">=", so an event whose last day is
    # the next week's first day (e.g. Wed-Sun when weeks start on Sunday) is drawn only in
    # this week's first box. Ending the week 1 microsecond earlier makes that check
    # inclusive; gcalcli's other uses of end_dt ("starts before end_dt", "is now before
    # end_dt") come out the same.
    week_events = _get_week_events(self, start_dt, end_dt - timedelta(microseconds=1),
                                   event_list)
    for day in week_events.values() if isinstance(week_events, dict) else week_events:
        day[:] = [e._replace(title=e.title.lstrip('\n')) for e in day]
    return week_events


GoogleCalendarInterface._get_week_events = _compact_week_events
GoogleCalendarInterface._GraphEvents = _graph_without_blank_rows
GoogleCalendarInterface.CalQuery = _calm_query
GoogleCalendarInterface._calendar_color = _solarized_calendar_color
GoogleCalendarInterface._SetEventStartEnd = _set_event_start_end_fixed
GoogleCalendarInterface._edit_event = _edit_event_explained
GoogleCalendarInterface._PrintEvent = _print_event_aligned
GoogleCalendarInterface.ModifyEvents = _modify_events_upcoming
GoogleCalendarInterface._delete_event = _delete_event_series
if os.environ.get('GCAL_ONEOFF'):
    GoogleCalendarInterface._search_for_events = _oneoff_search

if __name__ == '__main__':
    sys.argv[0] = 'gcalcli'
    sys.exit(main())
