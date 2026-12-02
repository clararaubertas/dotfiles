#!/usr/bin/python3
"""Move Google Calendar events to another calendar, from the command line.

gcalcli has no command for this, so this reuses gcalcli's `delete` search (same
login, same calendars, same ignore list) but asks to MOVE each match instead.

    gcal-move.py --to Family "piano"
    gcal-move.py --to Family "dance class" 2026-12-01 2027-01-01

Usage is `gcalcli delete`'s: some text from the title, then optionally a start and
end date to search between. For each match it asks:

    Move to Family? [N]o [y]es [q]uit

Only events that haven't started yet are shown. Repeating events move as a whole
series, past occurrences included (Google can't move a single occurrence to another
calendar), so each series is asked about once, at its next occurrence. Events
already on the target calendar are skipped.
`gcal move ...` (gcal.sh) runs this too.
"""
import sys

from gcalcli.cli import main
from gcalcli.gcal import GoogleCalendarInterface

USAGE = 'usage: gcal-move.py --to CALENDAR "search text" [start [end]]'

args = sys.argv[1:]
if len(args) < 3 or args[0] != '--to':
    sys.exit(USAGE)
target_name = args[1]
search_args = args[2:]

moved_series = set()


def _move_event(self, event):
    target = next((c for c in self.all_cals if c['summary'] == target_name), None)
    if target is None:
        self.printer.err_msg(f'No calendar called {target_name!r}. '
                             'See `gcalcli list` for the names.\n')
        sys.exit(1)
    cal = event['gcalcli_cal']
    series = event.get('recurringEventId')
    if cal['id'] == target['id']:
        self.printer.msg(f'Already on {target_name}.\n', 'yellow')
        return
    if series and series in moved_series:
        self.printer.msg(f'Moved with its series already.\n', 'yellow')
        return

    what = 'this whole repeating series' if series else 'this'
    self.printer.msg(f'Move {what} from {cal["summary"]} to {target_name}? '
                     '[N]o [y]es [q]uit: ', 'magenta')
    val = input().strip().lower()
    if val == 'q':
        sys.stdout.write('\n')
        sys.exit(0)
    if val != 'y':
        return

    self._retry_with_backoff(
        self.get_events().move(calendarId=cal['id'],
                               eventId=series or event['id'],
                               destination=target['id']))
    if series:
        moved_series.add(series)
    self.printer.msg(f'Moved to {target_name}!\n', 'green')


_iterate_events = GoogleCalendarInterface._iterate_events


def _upcoming_once(self, start_datetime, event_list, *args, **kwargs):
    # Only ask about events that haven't started yet, and only once per repeating
    # series (at its next occurrence), since a yes moves the whole series anyway.
    # Leave out calendars you can't move events off (only an owner can).
    self.options['ignore_started'] = True
    seen, events = set(), []
    for e in event_list:
        series = e.get('recurringEventId')
        if (e['s'] < self.now or (series and series in seen)
                or e['gcalcli_cal']['accessRole'] != 'owner'):
            continue
        seen.add(series)
        events.append(e)
    return _iterate_events(self, start_datetime, events, *args, **kwargs)


GoogleCalendarInterface._delete_event = _move_event
GoogleCalendarInterface._iterate_events = _upcoming_once

if __name__ == '__main__':
    sys.argv = ['gcalcli', 'delete'] + search_args
    sys.exit(main())
