const list = document.querySelector('#sessions');
const status = document.querySelector('#status');
const refresh = document.querySelector('#refresh');
const closeAll = document.querySelector('#close-all');
const closeAndStop = document.querySelector('#close-and-stop');
const dateFormat = new Intl.DateTimeFormat(undefined, {dateStyle: 'medium', timeStyle: 'short'});
let busy = false;
let refreshRequest;
let stopped = false;
let signature;
let sessionCount = 0;
let refreshFailed = false;

function element(tag, text, className) {
  const node = document.createElement(tag);
  node.textContent = text;
  if (className) node.className = className;
  return node;
}

function sessionRow(session) {
  const row = element('li', '');
  row.dataset.session = session.id;
  const heading = element('div', '', 'row-heading');
  const title = element('h2', '');
  const link = element('a', session.slug, 'project');
  link.href = session.browser;
  link.target = '_blank';
  link.rel = 'noopener noreferrer';
  title.append(link);
  const actions = element('div', '', 'actions');
  for (const action of ['close', 'restart']) {
    const label = action === 'close' ? 'Close' : 'Restart';
    const button = element('button', label);
    button.dataset.action = action;
    button.setAttribute('aria-label', `${label} ${session.slug}`);
    button.addEventListener('click', () => changeSession(`/${action}/${session.id}`, `Save edits in ${session.slug} before continuing.`, action === 'close' ? 'Session closed.' : 'Session restarted.'));
    actions.append(button);
  }
  heading.append(title, actions);
  const timing = element('div', '', 'timing');
  const started = new Date(session.started_at * 1000);
  const date = element('time', `Started ${dateFormat.format(started)}`);
  date.dateTime = started.toISOString();
  const elapsed = element('span', '');
  elapsed.dataset.started = session.started_at;
  timing.append(element('span', `Port ${session.port}`), date, elapsed);
  row.append(heading, timing, element('p', session.project, 'path'));
  return row;
}

function updateElapsed() {
  for (const node of list.querySelectorAll('[data-started]')) {
    const seconds = Math.max(0, Math.floor(Date.now() / 1000 - Number(node.dataset.started)));
    const duration = seconds < 60 ? `${seconds}s` : `${Math.floor(seconds / 3600)}h ${Math.floor(seconds / 60) % 60}m`;
    node.textContent = `Running for ${duration}`;
  }
}

function updateButtons() {
  refresh.disabled = busy || stopped;
  closeAll.disabled = busy || stopped || !sessionCount;
  closeAndStop.disabled = busy || stopped;
  for (const button of list.querySelectorAll('button')) button.disabled = busy || stopped;
}

async function loadSessions(message) {
  const response = await fetch('/sessions.json', {cache: 'no-store'});
  if (response.status === 403) throw new Error('Open the Dashboard from the owning account or its SSH tunnel.');
  if (!response.ok) throw new Error('Could not refresh sessions.');
  const sessions = await response.json();
  sessionCount = sessions.length;
  const nextSignature = JSON.stringify(sessions);
  if (signature !== nextSignature) {
    list.replaceChildren(...sessions.map(sessionRow));
    signature = nextSignature;
    updateElapsed();
  }
  if (message !== undefined || refreshFailed || !status.textContent || status.textContent === 'Loading sessions…') {
    status.textContent = message || (sessions.length ? '' : 'No running sessions.');
  } else if (status.textContent === 'No running sessions.' && sessions.length) {
    status.textContent = '';
  }
  refreshFailed = false;
}

async function refreshSessions(manual = false) {
  if (busy || stopped || refreshRequest) return refreshRequest;
  if (manual) status.textContent = 'Refreshing…';
  refreshRequest = loadSessions(manual ? '' : undefined)
    .catch(error => {
      refreshFailed = true;
      status.textContent = error.message;
    })
    .finally(() => {
      refreshRequest = undefined;
      updateButtons();
    });
  return refreshRequest;
}

async function changeSession(route, prompt, message) {
  if (busy || stopped || !window.confirm(prompt)) return;
  busy = true;
  updateButtons();
  try {
    await refreshRequest;
    status.textContent = 'Working…';
    const response = await fetch(route, {method: 'POST'});
    if (!response.ok) throw new Error(await response.text() || 'The session action failed.');
    if (response.status === 200) {
      const result = await response.json();
      message = `Sessions closed: ${result.stopped}. Failed: ${result.failed}.`;
      if (result.dashboard_stopped) {
        stopped = true;
        list.replaceChildren();
        status.textContent = `${message} Dashboard stopped. You can close this tab.`;
        return;
      }
    }
    await loadSessions(message);
  } catch (error) {
    refreshFailed = true;
    status.textContent = error.message;
  } finally {
    busy = false;
    updateButtons();
  }
}

refresh.addEventListener('click', () => refreshSessions(true));
closeAll.addEventListener('click', () => changeSession('/close-all', 'Save edits before closing all managed sessions on this host.'));
closeAndStop.addEventListener('click', () => changeSession('/close-and-stop', 'Save edits before closing all managed sessions and stopping the Dashboard.'));
setInterval(updateElapsed, 1000);
setInterval(refreshSessions, 5000);
refreshSessions();
