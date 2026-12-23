// Days are plain "YYYY-MM-DD" text everywhere; Date objects are only used for arithmetic.
export const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
export const day = (s) => { const [y, m, d] = s.split('-').map(Number); return new Date(y, m - 1, d); };
export const add = (s, n) => { const d = day(s); d.setDate(d.getDate() + n); return iso(d); };
export const monday = (s) => add(s, -((day(s).getDay() + 6) % 7));
export const today = () => iso(new Date());
export const daysBetween = (a, b) => Math.round((day(b) - day(a)) / 86400000);
const lastOfMonth = (d) => new Date(d.getFullYear(), d.getMonth() + 1, 0);

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
export const monthName = (s) => `${MONTHS[day(s).getMonth()]} ${day(s).getFullYear()}`;

const year = (s, now) => (s.slice(0, 4) === now.slice(0, 4) ? '' : ` ${s.slice(0, 4)}`);
export function short(s, now = today()) { return `${day(s).getDate()} ${MONTHS[day(s).getMonth()].slice(0, 3)}${year(s, now)}`; }
export function long(s, now = today()) { return `${day(s).getDate()} ${MONTHS[day(s).getMonth()]}${year(s, now)}`; }
export const withWeekday = (s, now = today()) => `${WEEKDAYS[day(s).getDay()].slice(0, 3)} ${short(s, now)}`;
export function relative(s, now = today()) {
  if (s === now) return 'Today';
  if (s === add(now, -1)) return 'Yesterday';
  return withWeekday(s, now);
}
/** "14 to 20 December", "30 November to 6 December". */
export function span(a, b, name = long, now = today()) {
  if (a === b) return name(a, now);
  return a.slice(0, 7) === b.slice(0, 7) ? `${day(a).getDate()} to ${name(b, now)}` : `${name(a, now)} to ${name(b, now)}`;
}

/** The period a page shows, from its address: ?p=month, ?p=custom&from=…&to=… */
export function period(params, usual = 'week', now = today()) {
  const p = params.get('p') || usual;
  const d = day(now);
  if (p === 'month') return { p, from: iso(new Date(d.getFullYear(), d.getMonth(), 1)), to: iso(lastOfMonth(d)), phrase: 'this month', title: `${MONTHS[d.getMonth()]} so far` };
  if (p === 'last') {
    const first = new Date(d.getFullYear(), d.getMonth() - 1, 1);
    return { p, from: iso(first), to: iso(lastOfMonth(first)), phrase: 'last month', title: monthName(iso(first)) };
  }
  if (p === 'all') return { p, from: '', to: '', phrase: 'in total', title: 'All time' };
  const valid = (s) => /^\d{4}-\d{2}-\d{2}$/.test(s || '') && iso(day(s)) === s;
  if (p === 'custom' && valid(params.get('from')) && valid(params.get('to')) && params.get('from') <= params.get('to')) {
    const [from, to] = [params.get('from'), params.get('to')];
    return { p, from, to, phrase: 'in these dates', title: span(from, to, long, now) };
  }
  const from = monday(now);
  return { p: 'week', from, to: add(from, 6), phrase: 'this week', title: `This week, ${span(from, add(from, 6), long, now)}` };
}

/** Splits a period into bars: days up to two weeks, weeks up to three months, then months. */
export function buckets(from, to, now = today()) {
  if (to > now) to = now;
  if (from > to) return [];
  const out = [];
  const length = daysBetween(from, to) + 1;
  for (let a = from; a <= to;) {
    let b, label;
    if (length <= 14) {
      b = a;
      label = a === now ? 'Today' : length <= 7 && monday(a) === monday(now) ? WEEKDAYS[day(a).getDay()] : withWeekday(a, now);
    } else if (length <= 92) {
      b = add(monday(a), 6);
      label = monday(a) === monday(now) ? 'This week' : span(a, b > to ? to : b, short, now);
    } else {
      b = iso(lastOfMonth(day(a)));
      label = monthName(a);
    }
    if (b > to) b = to;
    out.push({ from: a, to: b, label });
    a = add(b, 1);
  }
  return out;
}
export const bucketTitle = (from, to, now = today()) => {
  const n = daysBetween(from, to > now ? now : to) + 1;
  return n <= 14 ? 'Day by day' : n <= 92 ? 'Week by week' : 'Month by month';
};

/** "2h 30m", "45m", "<1m". */
export function time(seconds) {
  const m = Math.floor(seconds / 60);
  if (m < 1) return seconds > 0 ? '<1m' : '0m';
  if (m < 60) return `${m}m`;
  return m % 60 ? `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, '0')}m` : `${m / 60}h`;
}

/** Whole percentages that add up to 100. */
export function shares(values) {
  const total = values.reduce((a, b) => a + b, 0);
  if (!total) return values.map(() => 0);
  const exact = values.map((v) => (v / total) * 100);
  const out = exact.map(Math.floor);
  const order = exact.map((v, i) => [v - Math.floor(v), i]).sort((a, b) => b[0] - a[0]);
  for (let left = 100 - out.reduce((a, b) => a + b, 0), i = 0; left > 0; left--, i++) out[order[i][1]]++;
  return out;
}
