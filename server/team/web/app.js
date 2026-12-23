import * as D from './dates.js';

const main = document.getElementById('main');
const top_ = document.getElementById('top');
const foot_ = document.getElementById('foot');
const macs_ = document.getElementById('macs');
const putAway_ = document.getElementById('put-away');

/** el('div.card', {title: 'x', onclick: f}, 'text', child…). Text is always set as text, never as HTML. */
function el(tag, props, ...children) {
  const [name, ...classes] = tag.split('.');
  const e = document.createElement(name);
  if (classes.length) e.className = classes.join(' ');
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'style') Object.assign(e.style, v);
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v === true ? '' : v);
  }
  e.append(...children.flat().filter((c) => c != null && c !== false));
  return e;
}

class Locked extends Error {}
async function call(path, body) {
  let r;
  try {
    r = await fetch(path, body && { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  } catch {
    throw new Error('The server can’t be reached. Check your connection and try again.');
  }
  const data = await r.json().catch(() => ({}));
  if (r.status === 401) throw new Locked();
  if (!r.ok) throw new Error(data.error || 'Something went wrong.');
  return data;
}

// Address: #/project/5?p=custom&from=…&to=…
function route() {
  const [path, query] = location.hash.replace(/^#\/?/, '').split('?');
  const [page = '', id] = path.split('/');
  return { page, id: Number(id), params: new URLSearchParams(query) };
}
/** Projects open on all time, everything else on this week. */
const inProjects = (path) => /^(project|archived)/.test(path);
const usual = (path) => (inProjects(path) ? 'all' : 'week');
function link(path, period, extra = {}) {
  const q = new URLSearchParams(extra);
  if (period.p !== usual(path)) q.set('p', period.p);
  if (period.p === 'custom') { q.set('from', period.from); q.set('to', period.to); }
  return `#/${path}${q.size ? `?${q}` : ''}`;
}
const query = (p, extra = {}) => new URLSearchParams({ from: p.from, to: p.to, ...extra });
const color = (p) => ({ background: `var(--c${p.color % 7})` });
const dot = (p) => el('span.dot', { style: color(p), 'aria-hidden': 'true' });
const sum = (list) => list.reduce((a, x) => a + x.seconds, 0);

// MARK: Period switcher

function periodPicker(period) {
  const { page, id, params } = route();
  const path = page === 'project' ? `project/${id}` : page;
  const extra = params.get('project') ? { project: params.get('project') } : {};
  const go = (p) => { location.hash = link(path, p, extra); };
  const box = el('div.period');
  const names = { week: 'This week', month: 'This month', last: 'Last month', all: 'All time', custom: 'Custom' };
  const seg = el('div.seg', { role: 'group', 'aria-label': 'Period' }, Object.entries(names).map(([p, label]) =>
    el('button', {
      type: 'button', 'aria-pressed': String(period.p === p), 'aria-haspopup': p === 'custom' && 'dialog',
      onclick: () => (p === 'custom' ? toggle() : go({ p })),
    }, label)));
  box.append(seg);

  let cal = null;
  const outside = (e) => { if (!box.contains(e.target)) close(); };
  const escape = (e) => { if (e.key === 'Escape') { close(); seg.lastChild.focus(); } };
  function close() {
    cal?.remove(); cal = null;
    document.removeEventListener('pointerdown', outside);
    document.removeEventListener('keydown', escape);
  }
  function toggle() {
    if (cal) return close();
    cal = calendar(period, (from, to) => { close(); go({ p: 'custom', from, to }); }, close);
    box.append(cal);
    document.addEventListener('pointerdown', outside);
    document.addEventListener('keydown', escape);
    cal.querySelector('input').focus();
  }
  return box;
}

function calendar(period, done, cancel) {
  const now = D.today();
  const min = (a, b) => (a < b ? a : b);
  let from = period.from || D.monday(now);
  let to = min(period.to || now, now);
  let picking = false; // true after the first click, until the second
  let month = to.slice(0, 7);
  const input = (label, value, set) => {
    const i = el('input', { type: 'date', value, max: now, onchange: () => { if (i.value) set(i.value); } });
    return [el('label.field', null, label, i), i];
  };
  const [fromField, fromInput] = input('From', from, (v) => { from = v; if (to < from) to = from; picking = false; month = from.slice(0, 7); draw(); });
  const [toField, toInput] = input('To', to, (v) => { to = v; if (from > to) from = to; picking = false; month = to.slice(0, 7); draw(); });
  const title = el('span', { 'aria-live': 'polite' });
  const move = (n) => { const d = D.day(`${month}-01`); d.setMonth(d.getMonth() + n); month = D.iso(d).slice(0, 7); draw(); };
  const next = el('button', { type: 'button', 'aria-label': 'Next month', onclick: () => move(1) }, '›');
  const grid = el('div.grid');
  const show = el('button.btn.main', { type: 'button', onclick: () => done(from, to) }, 'Show dates');

  function pick(d) {
    if (!picking) { from = to = d; picking = true; }
    else { [from, to] = d < from ? [d, from] : [from, d]; picking = false; }
    draw();
    grid.querySelector(`[data-day="${d}"]`)?.focus();
  }
  function draw() {
    fromInput.value = from; toInput.value = to;
    title.textContent = D.monthName(`${month}-01`);
    next.disabled = month >= now.slice(0, 7);
    show.disabled = from > now || to > now;
    grid.replaceChildren(...['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((d) => el('span', null, d)));
    for (let i = (D.day(`${month}-01`).getDay() + 6) % 7; i > 0; i--) grid.append(el('span'));
    for (let d = `${month}-01`; d.startsWith(month); d = D.add(d, 1)) {
      const on = d >= from && d <= to, end = d === from || d === to;
      const b = el('button', {
        type: 'button', disabled: d > now, 'data-day': d, 'aria-label': D.long(d), 'aria-pressed': String(on), onclick: () => pick(d),
      }, String(D.day(d).getDate()));
      b.className = [end ? 'end' : on ? 'in' : '', d === from ? 'first' : '', d === to ? 'last' : ''].join(' ').trim();
      grid.append(b);
    }
  }
  draw();
  return el('div.cal', { role: 'dialog', 'aria-label': 'Choose dates' },
    el('div.dates', null, fromField, toField),
    el('div.month', null, el('button', { type: 'button', 'aria-label': 'Previous month', onclick: () => move(-1) }, '‹'), title, next),
    grid,
    el('div.actions', null, el('button.btn', { type: 'button', onclick: cancel }, 'Cancel'), show));
}

// MARK: Pieces

const head = (title, detail, period, action, tool) => el('div.head', null,
  el('div', null, el('div.title', null, el('h1', null, title), action), el('p', null, detail)), tool, periodPicker(period));

/** Who worked on it: up to three initials, or two and how many more. Names only, never hours. */
function faces(people) {
  if (!people.length) return null;
  const names = people.length === 1 ? people[0] : `${people.slice(0, -1).join(', ')} and ${people.at(-1)}`;
  const shown = people.length > 3 ? people.slice(0, 2) : people;
  return el('span.faces', { role: 'img', 'aria-label': `Worked on by ${names}`, title: names },
    shown.map((n) => el('i', null, [...n][0].toUpperCase())), people.length > 3 && el('i', null, `+${people.length - 2}`));
}

/** The ⋯ button and its menu. items: [label, action]…; one that ends in "…" is the dangerous one. */
function menuButton(p, items) {
  const button = el('button.more', { type: 'button', 'aria-label': `More for ${p.name}`, 'aria-haspopup': 'menu', 'aria-expanded': 'false', onclick: () => (menu ? close() : open()) }, '⋯');
  const box = el('div.menubox', null, button);
  let menu = null;
  const outside = (e) => { if (!box.contains(e.target)) close(); };
  const keys = (e) => {
    const all = [...menu.children], at = all.indexOf(document.activeElement);
    const to = { ArrowDown: at + 1, ArrowUp: at - 1, Home: 0, End: -1 }[e.key];
    if (to != null) { e.preventDefault(); all.at(to % all.length).focus(); }
    if (e.key === 'Escape') { close(); button.focus(); }
    if (e.key === 'Tab') close();
  };
  function close() {
    menu?.remove(); menu = null;
    button.setAttribute('aria-expanded', 'false');
    document.removeEventListener('pointerdown', outside);
  }
  function open() {
    menu = el('div.menu', { role: 'menu', 'aria-label': p.name, onkeydown: keys }, items.map(([label, act]) =>
      el(label.endsWith('…') ? 'button.danger' : 'button', { type: 'button', role: 'menuitem', onclick: () => { close(); act(); } }, label)));
    box.append(menu);
    button.setAttribute('aria-expanded', 'true');
    document.addEventListener('pointerdown', outside);
    menu.firstChild.focus({ preventScroll: true });
    menu.scrollIntoView({ block: 'nearest' });
  }
  return box;
}
const empty = (period) => el('p.empty', null, period.p === 'all' ? 'Nothing here yet. Time appears once a Mac joins the team.' : `No project time ${period.phrase}.`);

function logList(entries, period, full) {
  const now = D.today();
  const days = [];
  for (const e of entries) {
    if (days.at(-1)?.day !== e.day) days.push({ day: e.day, list: [] });
    days.at(-1).list.push(e);
  }
  const name = (d) => { const r = D.relative(d, now), w = D.withWeekday(d, now); return r === w ? w : `${r}, ${w}`; };
  const item = (d) => el(d.day === now ? 'li.today' : 'li', null,
    el('div.day', null, el('b', null, name(d.day)), el('span.sub', null, `${D.time(sum(d.list))} total`)),
    el('ul', null, d.list.map((e) => el('li', null, el('span', null, `+${D.time(e.seconds)}`),
      el('a', { href: link(`project/${e.project}`, period) }, e.name)))));
  if (!full) {
    // Whole days, about as many as fit beside the project list.
    const shown = [];
    for (let i = 0, n = 0; i < days.length && (i === 0 || n + days[i].list.length <= 9); i++) { shown.push(days[i]); n += days[i].list.length; }
    return [el('ol.log', null, shown.map(item))];
  }
  const list = el('ol.log.full');
  const more = el('button.btn', { type: 'button', onclick: () => page() }, 'Show earlier days');
  let at = 0;
  function page() { list.append(...days.slice(at, at += 31).map(item)); more.hidden = at >= days.length; }
  page();
  return [list, more];
}

// MARK: Pages

async function overview(period) {
  const { projects, log } = await call(`/api/summary?${query(period)}`);
  const total = sum(projects);
  const pct = D.shares(projects.map((p) => p.seconds));
  const cardhead = (title, path, show = period) => el('div.cardhead', null, el('h2', null, title),
    el('a.btn', { href: link(path, show), 'aria-label': `View all: ${title}` }, 'View all'));
  const count = `across ${projects.length} project${projects.length === 1 ? '' : 's'}`;
  const parts = [head('Where our time goes', period.title, period)];
  if (!total) return [...parts, el('section.card.big', null, empty(period))];
  return [...parts,
    el('section.card.big', null,
      el('div.hero', null, el('strong', null, D.time(total)), el('span', null, `${count}${period.p === 'week' ? ' so far this week' : ''}`)),
      el('div.split', { role: 'img', 'aria-label': projects.map((p, i) => `${p.name} ${pct[i]}%`).join(', ') },
        projects.map((p, i) => el('div', { title: `${p.name}: ${D.time(p.seconds)}, ${pct[i]}%`, style: { ...color(p), flex: `${p.seconds} 1 0` } }, el('span', null, `${pct[i]}%`)))),
      el('div.legend', null, projects.slice(0, 8).map((p) => el('span', null, dot(p), p.name)),
        projects.length > 8 && el('span', null, `and ${projects.length - 8} more`))),
    el('div.two', null,
      el('section.card', null, cardhead('Projects', 'projects', { p: 'all' }), projects.slice(0, 6).map((p) =>
        el('a.row', { href: link(`project/${p.id}`, period) }, el('span.name', null, dot(p), el('span', null, p.name)), faces(p.people), el('span.num', null, D.time(p.seconds))))),
      el('section.card', null, cardhead('Log', 'log'), logList(log, period, false)))];
}

async function projectsPage(period) {
  const [{ projects }, { projects: archived }] = await Promise.all([call(`/api/summary?${query(period)}`), call('/api/archived')]);
  projects.sort((a, b) => b.last.localeCompare(a.last) || b.seconds - a.seconds); // most recent first
  const detail = `${period.title}: ${D.time(sum(projects))} across ${projects.length} project${projects.length === 1 ? '' : 's'}`;
  const foot = archived.length > 0 && el('a', { href: '#/archived' }, `Archived (${archived.length})`);
  if (!projects.length) return Object.assign([head('Projects', detail, period), el('section.card', null, empty(period))], { foot });

  // Boxes and their bar only exist to the eye after Select.
  const chosen = new Set();
  const count = el('span', { role: 'status' });
  const button = (label, act) => el('button.btn', { type: 'button', onclick: () => act([...chosen]) }, label);
  const merge = button('Merge', mergeSeveralDialog);
  const archive = button('Archive', (list) => setArchived(list, true));
  const remove = button('Delete…', deleteDialog);
  remove.classList.add('danger');
  const update = () => {
    count.textContent = chosen.size ? `${chosen.size} selected` : 'Select projects';
    merge.disabled = chosen.size < 2; archive.disabled = remove.disabled = !chosen.size;
  };
  const boxes = projects.map((p) => el('input', { type: 'checkbox', 'aria-label': `Select ${p.name}`, autocomplete: 'off',
    onchange: (e) => { if (e.target.checked) chosen.add(p); else chosen.delete(p); update(); } }));
  const selecting = (on) => {
    if (!on) { for (const b of boxes) b.checked = false; chosen.clear(); update(); }
    list.classList.toggle('selecting', on); bar.hidden = !on;
    select.textContent = on ? 'Done' : 'Select';
  };
  const select = el('button.btn.tool', { type: 'button', onclick: () => selecting(bar.hidden) }, 'Select');
  const bar = el('div.selection', { role: 'toolbar', 'aria-label': 'Selected projects', hidden: true },
    count, merge, archive, remove);
  const list = el('section.card.list', null, el('table', null,
    el('thead', null, el('tr', null, ['Project', 'People', 'Last worked on', 'Time'].map((h) => el('th', { scope: 'col' }, h)), el('td'))),
    el('tbody', null, projects.map((p, i) => el('tr', null,
      el('th', { scope: 'row' }, el('div.name', null, el('label.tick', null, boxes[i]), dot(p),
        // While selecting, the name ticks its box instead of leaving the page.
        el('a', { href: link(`project/${p.id}`, period), onclick: (e) => { if (!bar.hidden) { e.preventDefault(); boxes[i].click(); } } }, p.name))),
      el('td', null, faces(p.people)), el('td.sub', null, D.relative(p.last)), el('td.num', null, D.time(p.seconds)),
      el('td', null, menuButton(p, [['Rename', () => renameDialog(p)], ['Archive', () => setArchived([p], true)], ['Delete…', () => deleteDialog([p])]])))))));
  update();
  return Object.assign([head('Projects', detail, period, null, select), list, bar], { foot });
}

async function archivedPage() {
  const { projects } = await call('/api/archived');
  const all = { p: 'all' };
  return [el('a.back', { href: '#/projects' }, 'Back to projects'),
    el('div.head', null, el('div', null, el('h1', null, 'Archived'),
      el('p', null, 'Hidden from every page and total. Time still arrives, so restoring brings all of it back.'))),
    el('section.card.list', null, !projects.length ? el('p.empty', null, 'Nothing is archived.') : el('table', null,
      el('thead', null, el('tr', null, ['Project', 'People', 'Last worked on', 'Time'].map((h) => el('th', { scope: 'col' }, h)), el('td'))),
      el('tbody', null, projects.map((p) => el('tr', null,
        el('th', { scope: 'row' }, el('div.name', null, dot(p), el('a', { href: link(`project/${p.id}`, all) }, p.name))),
        el('td', null, faces(p.people)), el('td.sub', null, D.relative(p.last)), el('td.num', null, D.time(p.seconds)),
        el('td', null, menuButton(p, [['Restore', () => setArchived([p], false)], ['Delete…', () => deleteDialog([p])]])))))))];
}

async function projectPage(period, id) {
  const { project: p, log, total } = await call(`/api/projects/${id}?${query(period)}`);
  const from = period.from || p.started, to = period.to || p.last;
  const bars = from ? D.buckets(from, to).map((b) => ({ ...b, seconds: sum(log.filter((e) => e.day >= b.from && e.day <= b.to)) })) : [];
  const most = Math.max(1, ...bars.map((b) => b.seconds));
  const share = total && !p.archived ? Math.round((p.seconds / total) * 100) : 0;
  const shareText = p.archived ? 'Archived, so it’s not in the team’s totals. ' : p.seconds ? `${share < 1 ? 'Less than 1' : share}% of our time ${period.p === 'all' ? 'so far' : period.phrase}. ` : '';
  const since = p.started ? `${D.time(p.allTime)} since it started on ${D.long(p.started)}.` : 'No time left on this project.';
  return [
    el('a.back', { href: p.archived ? '#/archived' : link('projects', period) }, `Back to ${p.archived ? 'archived' : 'projects'}`),
    head(p.name, period.title, period, menuButton(p, [
      ['Rename', () => renameDialog(p)], ['Merge or split', () => mergeDialog(p)],
      [p.archived ? 'Restore' : 'Archive', () => setArchived([p], !p.archived)], ['Delete…', () => deleteDialog([p])]])),
    el('section.card.big.about', null,
      el('div', null, el('div.hero', null, el('strong', null, D.time(p.seconds))), el('p.sub', null, shareText + since)),
      p.people.length > 0 && el('div', null, el('h2', null, 'Who worked on it'),
        el('div.people', null, p.people.map((n) => el('span.person', null, el('i', { 'aria-hidden': 'true' }, [...n][0].toUpperCase()), n))))),
    el('section.card', null, el('h2', null, from ? D.bucketTitle(from, to) : 'Day by day'),
      !p.seconds ? empty(period) : bars.map((b) => el('div.bar', null, el('div', null, b.label),
        el('div.track', null, el('div.fill', { style: { ...color(p), width: `${(b.seconds / most) * 100}%` } })),
        el('div.num', null, b.seconds ? D.time(b.seconds) : '–')))),
    el('section.card', null,
      el('div.cardhead', null, el('h2', null, 'Videos in this project')),
      p.names.map((n) => el('div.video', null, el('span', null, n.label), el('span.num.sub', null, n.seconds ? D.time(n.seconds) : '–')))),
  ];
}

async function logPage(period, params) {
  const { projects, log } = await call(`/api/summary?${query(period)}`);
  const chosen = Number(params.get('project')) || 0;
  const entries = chosen ? log.filter((e) => e.project === chosen) : log;
  const select = el('select', { onchange: () => { location.hash = link('log', period, select.value ? { project: select.value } : {}); } },
    el('option', { value: '' }, 'All projects'),
    [...projects].sort((a, b) => a.name.localeCompare(b.name)).map((p) => el('option', { value: p.id, selected: p.id === chosen }, p.name)));
  return [head('Log', period.title, period),
    el('div.tools', null, el('label.field', null, 'Project', select),
      el('a.btn', { href: `/api/log.csv?${query(period, chosen ? { project: chosen } : {})}`, download: 'trimtime-log.csv' }, 'Export CSV')),
    el('section.card', null, entries.length ? logList(entries, period, true) : empty(period))];
}

// MARK: Renaming, merging, splitting, archiving

/** Sends a change that needs no dialog, then redraws. */
async function change(path, body) {
  try { await call(path, body); await render(); } catch (e) {
    if (e instanceof Locked) return render();
    const box = dialog('That didn’t work', el('p', null, e.message));
    box.d.querySelector('button').focus();
  }
}

const setArchived = (list, archived) => change('/api/projects/archive', { ids: list.map((p) => p.id), archived });

/** Deleting is for good, so it takes two steps: read what goes, then type a word. The server insists on it too. */
function deleteDialog(list) {
  const ids = list.map((p) => p.id);
  const time = D.time(list.reduce((a, p) => a + p.allTime, 0));
  const words = list.length === 1 ? 'delete' : `delete ${list.length}`;
  const typed = () => input.value.trim().replace(/\s+/g, ' ').toLowerCase() === words;
  const input = el('input', { required: true, autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false',
    oninput: () => { remove.disabled = !typed(); } });
  const remove = el('button.btn.delete', { type: 'submit', disabled: true }, 'Delete for good');
  const cancel = () => el('button.btn', { type: 'button', autofocus: true, onclick: () => box.d.close() }, 'Cancel');

  const second = el('div', { hidden: true },
    el('label.field', null, `Type “${words}” to confirm`, input), el('div.actions', null, cancel(), remove));
  const first = el('div.actions', null,
    !list[0].archived && el('button.plain.first', { type: 'button', onclick: () => { box.d.close(); setArchived(list, true); } }, 'Archive instead'),
    cancel(),
    el('button.btn', { type: 'button', onclick: () => { first.hidden = true; second.hidden = false; input.focus(); } }, 'Continue…'));

  const box = dialog(list.length === 1 ? `Delete ${list[0].name}?` : `Delete ${list.length} projects?`, el('form', { onsubmit: (e) => {
    e.preventDefault();
    if (!second.hidden && typed()) box.send('/api/projects/delete', { ids, confirm: words });
  } },
  list.length > 1 && el('ul.merging', null, list.map((p) => el('li', null, dot(p), p.name))),
  el('p', null, `${time} will be removed from the dashboard for everyone. This can’t be undone.`),
  el('p', null, 'Time on people’s own Macs isn’t touched. If someone works on it again on a later day, it comes back with only the new time.'),
  first, second));
}

function mergeSeveralDialog(list) {
  // The biggest one keeps its colour and lends its name.
  const [into] = [...list].sort((a, b) => b.seconds - a.seconds);
  const input = el('input', { value: into.name, maxlength: 200, required: true });
  const box = dialog(`Merge ${list.length} projects`, el('form', { onsubmit: (e) => {
    e.preventDefault();
    if (input.value.trim()) box.send('/api/projects/merge', { ids: list.map((p) => p.id), into: into.id, name: input.value });
  } },
  el('ul.merging', null, list.map((p) => el('li', null, dot(p), p.name))),
  el('p', null, 'They become one project. You can split videos off again from its page.'),
  el('label.field', null, 'Name', input), el('div.actions', null,
    el('button.btn', { type: 'button', onclick: () => box.d.close() }, 'Cancel'), el('button.btn.main', { type: 'submit' }, 'Merge'))));
  input.select();
}

function dialog(title, ...content) {
  const error = el('p.error', { role: 'alert', hidden: true });
  const d = el('dialog', { 'aria-label': title, onclose: () => d.remove() }, el('h2', null, title), ...content, error,
    el('div.actions', null, el('button.btn', { type: 'button', onclick: () => d.close() }, 'Close')));
  document.body.append(d);
  d.showModal();
  /** Sends a change, then shows the project it left behind. */
  const send = async (path, body) => {
    try {
      const { id } = await call(path, body);
      d.close();
      const r = route();
      if (r.page === 'project' && !id) location.hash = '#/projects'; // it was deleted
      else if (r.page === 'project' && r.id !== id) location.hash = link(`project/${id}`, D.period(r.params, usual(r.page)));
      else await render();
    } catch (e) {
      if (e instanceof Locked) { d.close(); return render(); }
      error.textContent = e.message; error.hidden = false;
    }
  };
  return { d, send };
}

function renameDialog(p) {
  const input = el('input', { value: p.name, maxlength: 200, required: true });
  const form = el('form', { onsubmit: (e) => { e.preventDefault(); if (input.value.trim()) box.send(`/api/projects/${p.id}/rename`, { name: input.value }); } },
    el('p', null, 'Changes the name for the whole team. Names on people’s Macs stay as they are.'),
    el('label.field', null, 'Name', input), el('div.actions', null,
      el('button.btn', { type: 'button', onclick: () => box.d.close() }, 'Cancel'), el('button.btn.main', { type: 'submit' }, 'Rename')));
  const box = dialog('Rename project', form);
  input.select();
}

async function mergeDialog(p) {
  let projects;
  try { ({ projects } = await call('/api/summary')); } catch (e) { return e instanceof Locked ? render() : showError(e); }
  const others = projects.filter((x) => x.id !== p.id).sort((a, b) => a.name.localeCompare(b.name));
  const select = el('select', null, others.map((x) => el('option', { value: x.id }, x.name)));
  const box = dialog('Merge or split',
    others.length > 0 && el('div', null,
      el('p', null, `Count all of ${p.name} as part of another project. You can split it again later.`),
      el('label.field', null, 'Merge into', select),
      el('div.actions', null, el('button.btn.main', { type: 'button', onclick: () => box.send(`/api/projects/${p.id}/merge`, { into: Number(select.value) }) }, 'Merge'))),
    p.names.length > 1 && el('div', null, el('hr'), el('h2', null, 'Split off a video'),
      el('p', null, 'Makes it a project of its own again.'),
      p.names.map((n) => el('div.nameline', null, n.label,
        el('button.btn', { type: 'button', 'aria-label': `Split off ${n.label}`, onclick: () => box.send(`/api/projects/${p.id}/split`, { key: n.key }) }, 'Split off')))),
    others.length === 0 && p.names.length < 2 && el('p', null, 'There’s no other project to merge with yet.'));
}

// MARK: Passcode, errors, drawing

/** One quiet line at the foot of the page: does every Mac still sync? */
async function drawMacs() {
  const { macs } = await call('/api/macs').catch(() => ({ macs: [] }));
  macs_.hidden = !macs.length;
  const quiet = macs.filter((m) => !m.syncing);
  const text = quiet.length ? `Not heard from ${quiet.map((m) => `${m.name}’s Mac`).join(', ')} in 3 days or more`
    : macs.length === 1 ? 'The Mac is syncing' : `All ${macs.length} Macs are syncing`;
  if (macs_.dataset.now === JSON.stringify(macs)) return;
  macs_.dataset.now = JSON.stringify(macs);
  macs_.replaceChildren(el('details', null,
    el('summary', null, el(quiet.length ? 'i.warn' : 'i', { 'aria-hidden': 'true' }), text),
    el('ul', null, macs.map((m) => el('li', null, `${m.name}: ${m.syncing ? 'syncing' : 'not heard from. Is Trimtime open and Tailscale connected?'}`)))));
}

function lockScreen() {
  top_.hidden = true; foot_.hidden = true;
  const input = el('input', { type: 'password', autocomplete: 'current-password', required: true });
  const error = el('p.error', { role: 'alert', hidden: true });
  main.replaceChildren(el('form.card.lock', {
    onsubmit: async (e) => {
      e.preventDefault();
      try { await call('/api/unlock', { passcode: input.value }); await render(); } catch (err) {
        error.textContent = err.message || 'That didn’t work.'; error.hidden = false; input.select();
      }
    },
  }, el('h1', null, 'Trimtime Team'), el('p', null, 'See where our time goes, by project.'),
  el('label.field', null, 'Team passcode', input), error, el('button.btn.main', { type: 'submit' }, 'Open')));
  input.focus();
}

function showError(e) {
  main.replaceChildren(el('section.card.big', null, el('h2', null, 'This page couldn’t load'), el('p.sub', null, e.message),
    el('button.btn', { type: 'button', onclick: () => render() }, 'Try again')));
}

let drawing = 0, shown = '', signature = '';
async function render(quiet = false) {
  const turn = ++drawing;
  const { page, id, params } = route();
  const period = D.period(params, usual(page));
  const pages = { '': () => overview(period), projects: () => projectsPage(period), archived: () => archivedPage(), project: () => projectPage(period, id), log: () => logPage(period, params) };
  try {
    const content = await (pages[page] || pages[''])();
    if (turn !== drawing) return;
    // A background refresh only redraws when something changed, and never under someone's hands.
    const box = el('div', null, content.flat());
    const sig = location.hash + box.textContent + (content.foot?.textContent ?? '');
    if (quiet && (sig === signature || document.querySelector('.cal, dialog, .menu, .selecting') || main.contains(document.activeElement))) return;
    signature = sig;
    top_.hidden = false; foot_.hidden = false;
    putAway_.replaceChildren(content.foot || '');
    drawMacs();
    for (const a of document.querySelectorAll('[data-nav]')) {
      const on = a.dataset.nav === (inProjects(page) ? 'projects' : page);
      if (on) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
      // Overview and Log keep each other's dates; Projects always starts afresh.
      const ownDates = inProjects(page) || a.dataset.nav === 'projects';
      a.href = link(a.dataset.nav, ownDates ? { p: usual(a.dataset.nav) } : period);
    }
    main.replaceChildren(...box.childNodes);
    document.title = `${main.querySelector('h1')?.textContent ?? 'Team'} · Trimtime`;
    if (shown !== page + id) { if (shown) scrollTo(0, 0); shown = page + id; }
  } catch (e) {
    if (turn !== drawing) return;
    if (e instanceof Locked) lockScreen(); else if (!quiet) { console.error(e); showError(e); }
  }
}

addEventListener('hashchange', () => render());
document.addEventListener('visibilitychange', () => { if (!document.hidden && !top_.hidden) render(true); });
setInterval(() => { if (!document.hidden && !top_.hidden) render(true); }, 60000);
render();
