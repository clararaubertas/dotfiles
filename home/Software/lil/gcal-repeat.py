#!/usr/bin/python3
"""Add a repeating event to Google Calendar from the command line.

gcalcli's `add` and `quick` only make single events, so this runs gcalcli's `add`
(same login, same date parsing) and adds a repeat rule before the event is sent.

    gcal-repeat.py --calendar Family "Piano" "tuesday 4pm" 1h weekly
    gcal-repeat.py --calendar Family "Piano" "tuesday 4pm" 45m weekly --until 2027-06-01
    gcal-repeat.py --calendar Family "Trash night" "sunday 8pm" 15m weekly --every 2
    gcal-repeat.py --calendar Family "Standup" "monday 9am" 15m weekdays --times 20
    gcal-repeat.py --calendar Family "Rent" "dec 1" 1d monthly --allday

Arguments: the title (quote it if it's more than one word), then in any order,
quoted or not: when it first happens (anything gcalcli understands, e.g. tuesday
4pm, dec 3 2:30pm), how long (90m, 1h, 1.5h, or 1d with --allday; 1 hour / 1 day
if left out), and how often: daily, weekdays, weekly, monthly or yearly.
monthly repeats on the same date each month.

    gcal-repeat.py --calendar Family Piano tuesday 4pm weekly
    gcal-repeat.py --calendar Family "Ellie dance" 4:30pm-5:15pm tuesday and thursday

Weekday names mean weekly on those days (starting at the next one, today included);
a time range like 4:30pm-5:15pm or 4-5pm gives the start time and length. Days can
also go in --every: --every "tuesday and thursday".

Options:
  --calendar NAME   which calendar (asked if left out)
  --until DATE      last day it can happen (otherwise it repeats forever)
  --times N         stop after N occurrences
  --every N         every N days/weeks/months/years (default 1)
  --where PLACE     location
  --reminder MIN    popup reminder MIN minutes before
  --allday          all-day event
  --yes             don't ask before adding

It shows what it understood and asks before adding anything.
`gcal repeat ...` (gcal.sh) runs this too.
"""
import argparse
import re
import sys
from datetime import date, datetime, timedelta, timezone

from gcalcli import utils
from gcalcli.cli import main
from gcalcli.gcal import GoogleCalendarInterface

FREQS = {
    'daily': 'FREQ=DAILY',
    'weekdays': 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR',
    'weekly': 'FREQ=WEEKLY',
    'monthly': 'FREQ=MONTHLY',
    'yearly': 'FREQ=YEARLY',
}

p = argparse.ArgumentParser(prog='gcal repeat',
                            description='Add a repeating Google Calendar event.')
p.add_argument('title')
p.add_argument('rest', nargs='+', metavar='when/length/how-often',
               help='e.g. tuesday 4pm 45m weekly, in any order, quoted or not')
p.add_argument('--calendar')
stop = p.add_mutually_exclusive_group()
stop.add_argument('--until', help='last day it can happen, e.g. 2027-06-01')
stop.add_argument('--times', type=int, help='number of occurrences')
p.add_argument('--every', default='1',
               help='a number (every 2 weeks...) or days, e.g. "tuesday and thursday"')
p.add_argument('--where')
p.add_argument('--reminder')
p.add_argument('--allday', action='store_true')
p.add_argument('--yes', action='store_true')
args = p.parse_args()

# After the title, the words can come in any order and quoted however:
# - daily/weekdays/weekly/monthly/yearly says how often;
# - weekday names (tuesday, thu, fridays...) mean weekly on those days, starting at
#   the next of them (today counts);
# - 45m / 1h / 1.5h / 1d is the length (1 hour, or 1 day with --allday, if none);
# - a range like 4:30pm-5:15pm or 4-5pm gives the start time and the length;
# - the rest is when it first happens (e.g. "dec 3 4pm", or just "4pm" with days).
LENGTH = re.compile(r'\d+(?:\.\d+)?[mhd]', re.I)
CLOCK = r'\d{1,2}(?::\d\d)?\s*(?:am|pm)?'
RANGE = re.compile(rf'(?<![\w:-])({CLOCK})\s*[-–]\s*({CLOCK})(?![\w:-])', re.I)
DAYS = {
    'MO': ('monday', 'mondays', 'mon'),
    'TU': ('tuesday', 'tuesdays', 'tue', 'tues'),
    'WE': ('wednesday', 'wednesdays', 'wed'),
    'TH': ('thursday', 'thursdays', 'thu', 'thur', 'thurs'),
    'FR': ('friday', 'fridays', 'fri'),
    'SA': ('saturday', 'saturdays', 'sat'),
    'SU': ('sunday', 'sundays', 'sun'),
}
FILLER = {'and', '&', 'every', 'on', 'at'}

text = ' '.join(args.rest)
if args.every.strip().isdigit():
    args.every = int(args.every)
else:  # --every "tuesday and thursday"
    text += ' ' + args.every
    args.every = 1


def clock(s, ampm=None):
    """(hour, minute) of a time like 4, 4:30, 4:30pm; AMPM if it has none."""
    m = re.fullmatch(r'(\d{1,2})(?::(\d\d))?\s*(am|pm)?', s.strip(), re.I)
    h, mi, ap = int(m[1]), int(m[2] or 0), (m[3] or ampm or '').lower()
    if ap == 'pm' and h < 12:
        h += 12
    elif ap == 'am' and h == 12:
        h = 0
    return h, mi


start_clock = None
if m := RANGE.search(text):
    end_ap = re.search(r'(am|pm)\s*$', m[2], re.I)
    end_clock = clock(m[2])
    start_clock = clock(m[1], end_ap and end_ap[1])
    if start_clock >= end_clock and not re.search(r'am|pm', m[1], re.I):
        start_clock = clock(m[1], 'am')  # "11-1pm" is 11am to 1pm
    minutes = (end_clock[0] - start_clock[0]) * 60 + end_clock[1] - start_clock[1]
    if minutes <= 0:
        p.error(f'{m[0]!r} ends before it starts')
    text = text[:m.start()] + ' ' + text[m.end():]

args.freq, args.length, days, when = None, None, [], []
for word in text.replace(',', ' ').split():
    w = word.lower()
    if w in FREQS:
        args.freq = w
    elif LENGTH.fullmatch(w):
        args.length = w
    elif code := next((c for c, names in DAYS.items() if w in names), None):
        if code not in days:
            days.append(code)
    elif w not in FILLER:
        when.append(word)

if start_clock:
    if args.length:
        p.error('give either a length or a time range, not both')
    args.length = f'{minutes}m'
    when.append(f'{start_clock[0]}:{start_clock[1]:02d}')
if days:
    args.freq = args.freq or 'weekly'
    if args.freq != 'weekly':
        p.error(f'days of the week only go with weekly, not {args.freq}')
    days.sort(key=list(DAYS).index)
    # First occurrence: the next of those days, today included.
    today = date.today()
    first_day = next(today + timedelta(days=i) for i in range(7)
                     if list(DAYS)[(today + timedelta(days=i)).weekday()] in days)
    when.insert(0, first_day.isoformat())
args.when = ' '.join(when)
if not args.freq:
    p.error('say how often: daily, weekdays, weekly, monthly or yearly, '
            'or which days, e.g. "tuesday and thursday"')
if not args.when:
    p.error('say when it first happens, e.g. "tuesday 4pm"')
if not args.length:
    args.length = '1d' if args.allday else '1h'


def length_in_units(text, allday):
    # gcalcli wants minutes, or days for all-day events.
    m = re.fullmatch(r'(\d+(?:\.\d+)?)\s*([mhd]?)', text.strip().lower())
    if not m:
        sys.exit(f'Length should look like 45m, 1h or 1.5h (or 1d with --allday), '
                 f'not {text!r}')
    n, unit = float(m[1]), m[2]
    if allday:
        if unit not in ('', 'd'):
            sys.exit('With --allday, give the length in days, e.g. 1d')
        return int(n)
    return int(n * {'': 1, 'm': 1, 'h': 60, 'd': 1440}[unit])


length = length_in_units(args.length, args.allday)

rule = FREQS[args.freq]
if days:
    rule += ';BYDAY=' + ','.join(days)
if args.every > 1:
    rule += f';INTERVAL={args.every}'
if args.times:
    rule += f';COUNT={args.times}'
elif args.until:
    until = utils.get_time_from_str(args.until).date()
    if args.allday:
        rule += f';UNTIL={until:%Y%m%d}'
    else:
        # End of that day here, in UTC as Google requires, so an evening
        # occurrence on the last day still counts.
        last = datetime(until.year, until.month, until.day, 23, 59, 59).astimezone()
        rule += f';UNTIL={last.astimezone(timezone.utc):%Y%m%dT%H%M%SZ}'
rrule = 'RRULE:' + rule

# Show what gcalcli will make of the start time before touching the calendar.
start, end = utils.get_times_from_duration(args.when, duration=length,
                                           allday=args.allday)
if args.allday:
    first = date.fromisoformat(start).strftime('%a %b %-d %Y') + ' (all day)'
else:
    s, e = datetime.fromisoformat(start), datetime.fromisoformat(end)
    first = f'{s:%a %b %-d %Y, %-I:%M%p}–{e:%-I:%M%p}'.replace('AM', 'am').replace('PM', 'pm')
how = args.freq if args.every == 1 else f'{args.freq}, every {args.every}'
if days:
    how += ' on ' + ', '.join(DAYS[d][0].capitalize() for d in days)
if args.times:
    how += f', {args.times} times'
elif args.until:
    how += f', until {until:%a %b %-d %Y}'
else:
    how += ', forever'
print(f'{args.title!r}  on {args.calendar or "(calendar to pick)"}\n'
      f'  first: {first}\n  repeats: {how}')
if not args.yes:
    if input('Add it? [y/N] ').strip().lower() != 'y':
        sys.exit(0)

# gcalcli's AddEvent builds the event and calls _add_reminders on it just before
# sending it, so that's where the repeat rule goes in.
_add_reminders = GoogleCalendarInterface._add_reminders


def _add_reminders_and_repeat(self, event, reminders=None):
    event = _add_reminders(self, event, reminders)
    event['recurrence'] = [rrule]
    return event


GoogleCalendarInterface._add_reminders = _add_reminders_and_repeat

argv = ['gcalcli', '--nocolor', 'add', '--noprompt', '--details', 'url',
        '--title', args.title, '--when', args.when, '--duration', str(length)]
if args.calendar:
    argv += ['--calendar', args.calendar]  # after `add`, or gcalcli ignores it
if args.where:
    argv += ['--where', args.where]
if args.reminder:
    argv += ['--reminder', args.reminder]
if args.allday:
    argv += ['--allday']
sys.argv = argv
sys.exit(main())
