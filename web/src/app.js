import { validateMap, dataStatusName, needsOnSiteCheck } from './core/map.js';
import { planRoute } from './core/routing.js';
import { guidanceSteps, moveStep, routeIntro, spokenStep } from './core/guidance.js';
import { loadSettings, saveSettings } from './core/settings.js';
import {
  ProximityPolicy,
  proximityWarning,
  depthTenths,
  BACK_UP_DISTANCE,
  DEPTH_UNAVAILABLE,
  DEPTH_RESTORED,
} from './core/proximity.js';
import { escapeHTML as html, renderMap } from './ui.js';
import { routeSummary, guidanceContent } from './views.js';

const $ = (selector) => document.querySelector(selector);
const all = (selector) => document.querySelectorAll(selector);
let storage;
try {
  storage = window.localStorage;
} catch {
  /* Storage is optional. */
}
const settings = loadSettings(storage);
const state = {
  map: null,
  startID: '',
  destinationID: '',
  route: null,
  steps: null,
  step: 0,
  screen: 'routes',
  speechPaused: false,
  introPending: false,
  simulation: null,
  policy: null,
  move: 0,
  shown: false,
};
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
// The one-tap demo route on the Routes screen, shown only if the map has both places.
const DEMO_ROUTE = { startID: 'north-entrance', destinationID: 'room-301' };
// How deep each screen sits in its navigation stack, for push and pop transitions.
const DEPTH = {
  routes: 0,
  nearby: 0,
  settings: 0,
  'pick-start': 1,
  'pick-destination': 1,
  route: 1,
  guidance: 2,
};
const TABS = ['routes', 'nearby', 'settings'];
const speechSupported = 'speechSynthesis' in window && 'SpeechSynthesisUtterance' in window;
const vibrationSupported = typeof navigator.vibrate === 'function';
const dialog = $('#end-route-dialog');

// The recorded Anchor voice: the same ElevenLabs clips the iPhone app bundles, one per
// phrase, listed in voice/voice_manifest.json. Missing clips fall back to browser speech.
const voice = { clips: null, name: '', audio: null, queue: [] };

function speechAvailable() {
  return speechSupported || Boolean(voice.clips);
}
function stopSpeech() {
  if (speechSupported) window.speechSynthesis.cancel();
  if (voice.audio) voice.audio.pause();
  voice.audio = null;
  voice.queue = [];
}
function speakWithBrowser(text) {
  if (!speechSupported) return;
  const utterance = new SpeechSynthesisUtterance(text);
  utterance.lang = 'en-US';
  window.speechSynthesis.speak(utterance);
}
function playNextClip(fallbackText) {
  const src = voice.queue.shift();
  if (!src) {
    voice.audio = null;
    return;
  }
  const audio = new Audio(src);
  voice.audio = audio;
  audio.addEventListener('ended', () => {
    if (voice.audio === audio) playNextClip(fallbackText);
  });
  audio.play().catch(() => {
    // Playback was blocked or the clip failed: say it with the browser instead.
    if (voice.audio !== audio) return;
    voice.audio = null;
    voice.queue = [];
    speakWithBrowser(fallbackText);
  });
}
/**
 * Speaks one phrase or several in order, as one message. With `recorded` false the
 * browser voice speaks even if clips exist, as for routes that aren't fully recorded.
 */
function speak(phrases, recorded = true) {
  const list = (Array.isArray(phrases) ? phrases : [phrases]).filter(Boolean);
  if (!list.length) return;
  stopSpeech();
  const files =
    recorded && settings.speechVoice === 'anchor' && voice.clips
      ? list.map((phrase) => voice.clips[phrase])
      : [];
  if (files.length && files.every(Boolean)) {
    voice.queue = files.map((file) => `./voice/${encodeURIComponent(file)}`);
    playNextClip(list.join(' '));
  } else {
    speakWithBrowser(list.join(' '));
  }
}
/** One voice per route, as on iPhone: recorded only if every phrase of it has a clip. */
function routeRecorded() {
  if (!voice.clips || !state.route?.ok) return false;
  const phrases = [routeIntro(state.map, state.route), ...state.steps.map(spokenStep)];
  return phrases.every((phrase) => voice.clips[phrase]);
}
function speakStep(intro) {
  speak([intro, spokenStep(state.steps[state.step])], routeRecorded());
}
async function loadVoice() {
  try {
    const response = await fetch('./voice/voice_manifest.json', { cache: 'no-cache' });
    if (!response.ok) return;
    const manifest = await response.json();
    if (manifest.formatVersion !== 1 || typeof manifest.clips !== 'object') return;
    voice.clips = manifest.clips;
    voice.name = String(manifest.voice?.name ?? '');
  } catch {
    // No recorded voice in this build: browser speech is used.
  }
  syncSpeechControls();
}
function syncSpeechControls() {
  all('[data-setting="spokenDirections"], [data-setting="nearbyAudioAlerts"]').forEach((input) => {
    input.disabled = !speechAvailable();
  });
  $('#test-voice').disabled = !speechAvailable();
  $('#voice-select').disabled = !voice.clips;
  $('#speech-support').textContent = voice.clips
    ? `Anchor voice is ${voice.name}, recorded with ElevenLabs. Browser voice depends on your browser and device.`
    : speechSupported
      ? 'Voice availability depends on your browser and device.'
      : 'Speech is unavailable in this browser. All directions remain visible as text.';
  $('#voice-credit').hidden = !voice.clips;
  if (voice.clips)
    $('#voice-credit').textContent = `Anchor voice: ${voice.name}, by ElevenLabs (elevenlabs.io).`;
}
function canSearch() {
  return Boolean(state.startID && state.destinationID && state.startID !== state.destinationID);
}

function landmark(id) {
  return state.map.landmarks.find((item) => item.id === id);
}
/** Swapping only makes sense if each place is allowed in its new role. */
function canSwap() {
  const start = landmark(state.startID);
  const destination = landmark(state.destinationID);
  return Boolean(start && destination && start.isDestination && destination.canStartHere);
}

function updateSelections() {
  for (const [key, title] of [
    ['start', 'Starting point'],
    ['destination', 'Destination'],
  ]) {
    const name =
      state.map.landmarks.find((landmark) => landmark.id === state[`${key}ID`])?.name ??
      'Not selected';
    $(`#${key}-value`).textContent = name;
    $(`#${key}-picker`).setAttribute('aria-label', `${title}, ${name}`);
  }
  $('#find-route').disabled = !canSearch();
  $('#swap-places').disabled = !canSwap();
  $('#search-hint').textContent =
    !state.startID || !state.destinationID
      ? 'Choose a starting point and destination first.'
      : state.startID === state.destinationID
        ? 'Starting point and destination are the same.'
        : 'Shows a summary of the route before guidance starts.';
}

function renderPicker(kind) {
  const key = kind === 'start' ? 'canStartHere' : 'isDestination';
  $('#picker-heading').textContent = kind === 'start' ? 'Starting point' : 'Destination';
  const option = (id, name) =>
    `<label class="option-row"><span>${html(name)}</span><input type="radio" name="landmark" value="${html(id)}" ${state[`${kind}ID`] === id ? 'checked' : ''}></label>`;
  $('#picker-options').innerHTML =
    `<div class="group">${option('', 'Not selected')}</div>` +
    [...state.map.floors]
      .sort((a, b) => a.level - b.level)
      .map((floor) => {
        const choices = state.map.landmarks.filter(
          (landmark) => landmark.floorID === floor.id && landmark[key],
        );
        return choices.length
          ? `<section class="form-section"><h2 class="section-label">${html(floor.name)}</h2><div class="group">${choices.map((landmark) => option(landmark.id, landmark.name)).join('')}</div></section>`
          : '';
      })
      .join('');
  $('#picker-options').setAttribute('role', 'radiogroup');
  $('#picker-options').setAttribute('aria-labelledby', 'picker-heading');
}

function renderRoute() {
  state.route = planRoute(state.map, state.startID, state.destinationID);
  $('#result').innerHTML = routeSummary(state.route);
  if (state.route.ok) renderMap($('#map'), state.map, state.route);
}

function renderGuidance(announce = true) {
  const progress = $('#guidance-progress');
  $('#guidance-heading').textContent = `Step ${state.step + 1} of ${state.steps.length}`;
  progress.setAttribute('aria-valuemax', String(state.steps.length));
  progress.setAttribute('aria-valuenow', String(state.step + 1));
  progress.setAttribute('aria-valuetext', `Step ${state.step + 1} of ${state.steps.length}`);
  $('#guidance-progress-fill').style.setProperty(
    '--progress',
    `${((state.step + 1) / state.steps.length) * 100}%`,
  );
  $('#guidance-content').dataset.direction = state.move < 0 ? 'back' : 'forward';
  $('#guidance-content').innerHTML = guidanceContent(
    state.steps,
    state.step,
    settings,
    speechAvailable(),
    state.speechPaused,
    state.map.dataStatus,
  );
  if (announce) {
    // Browser speech remains opt-in: unlike SwiftUI, browsers cannot detect VoiceOver.
    // The focused instruction includes progress and the arrival cue for screen readers.
    $('#guidance-instruction').focus();
    const intro = state.introPending ? routeIntro(state.map, state.route) : null;
    state.introPending = false;
    if (settings.spokenDirections && !state.speechPaused) speakStep(intro);
  }
}

function goTo(screen, { replace = false, focusID } = {}) {
  if (window.location.hash !== `#${screen}`)
    history[replace ? 'replaceState' : 'pushState'](null, '', `#${screen}`);
  showScreen(true, focusID);
}

function showScreen(focus = true, focusID) {
  if (!state.map) return;
  let screen = window.location.hash.slice(1) || 'routes';
  if (
    ![
      'routes',
      'route',
      'guidance',
      'pick-start',
      'pick-destination',
      'nearby',
      'settings',
    ].includes(screen) ||
    (screen === 'route' && !canSearch()) ||
    (screen === 'guidance' && !state.steps)
  ) {
    screen = 'routes';
    history.replaceState(null, '', '#routes');
  }
  const previous = state.screen;
  const apply = () => applyScreen(screen, focus, focusID);
  // Guidance speaks as soon as it opens, and browsers only allow audio started directly
  // from a tap, so entering it isn't deferred to a transition (its step card animates).
  const animate =
    state.shown &&
    previous !== screen &&
    screen !== 'guidance' &&
    document.startViewTransition &&
    !reducedMotion.matches;
  state.shown = true;
  if (!animate) {
    apply();
    return;
  }
  const from = DEPTH[previous] ?? 0;
  const to = DEPTH[screen] ?? 0;
  document.documentElement.dataset.nav = to > from ? 'forward' : to < from ? 'back' : 'fade';
  // A transition skipped by a newer one rejects its promises; the screen still changes.
  const transition = document.startViewTransition(apply);
  transition.ready.catch(() => {});
  transition.finished.catch(() => {});
}

function applyScreen(screen, focus, focusID) {
  stopSpeech();
  if (screen !== 'nearby') stopSimulation('Simulation stopped when you left Nearby.');
  if (screen !== 'guidance' && state.steps) state.steps = null;
  if (dialog.open) dialog.close();
  state.screen = screen;
  const view = screen.startsWith('pick-') ? 'picker' : screen;
  for (const name of ['routes', 'picker', 'route', 'guidance', 'nearby', 'settings'])
    $(`#${name}-view`).hidden = name !== view;
  $('#tab-bar').hidden = screen === 'guidance';
  $('.app-shell').classList.toggle('guidance-mode', screen === 'guidance');
  $('.app-shell').classList.toggle('plain-mode', screen === 'guidance' || screen === 'nearby');
  const tab = ['settings', 'nearby'].includes(screen) ? screen : 'routes';
  $('#tab-bar').style.setProperty('--tab-index', String(TABS.indexOf(tab)));
  all('[data-tab]').forEach((link) => {
    if (link.dataset.tab === tab) link.setAttribute('aria-current', 'page');
    else link.removeAttribute('aria-current');
  });
  if (screen === 'routes') {
    state.route = null;
    updateSelections();
  }
  if (screen.startsWith('pick-')) renderPicker(screen.slice(5));
  if (screen === 'route') renderRoute();
  // Preserve the Routes navigation stack when visiting another tab, as TabView does.
  $('[data-tab="routes"]').href = state.route ? '#route' : '#routes';
  window.scrollTo(0, 0);
  if (screen === 'guidance') {
    renderGuidance();
    return;
  }
  const heading = screen === 'route' ? 'result-heading' : `${view}-heading`;
  if (focus) document.getElementById(focusID ?? heading)?.focus({ preventScroll: true });
}

function syncSettings() {
  all('[data-setting]').forEach((input) => {
    if (input.type === 'checkbox') input.checked = settings[input.dataset.setting];
    else input.value = settings[input.dataset.setting];
  });
  $('#threshold-label').textContent = `${settings.nearbyAlertDistance} m`;
  const alerts = [
    settings.nearbyAudioAlerts && 'audio',
    settings.nearbyHapticAlerts && 'haptic',
  ].filter(Boolean);
  $('#alert-summary').textContent = alerts.length
    ? `Simulated alerts on (${alerts.join(' and ')}) for surfaces closer than ${settings.nearbyAlertDistance} m. Change in Settings.`
    : 'Alerts are off. Turn on audio or haptic alerts in Settings.';
}

let toastTimer;
function showToast(message) {
  const toast = $('#settings-status');
  toast.textContent = message;
  toast.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toast.classList.remove('show'), 2400);
}

function changeSetting(key, value) {
  settings[key] = value;
  syncSettings();
  showToast(
    saveSettings(storage, settings)
      ? 'Saved in this browser.'
      : 'Storage is unavailable. Your preferences will last for this session only.',
  );
  if (key === 'spokenDirections' || key === 'nearbyAudioAlerts' || key === 'speechVoice')
    stopSpeech();
  if (key === 'nearbyAlertDistance') state.policy = new ProximityPolicy(value);
}

function updateDistance() {
  const unreliable = $('#unreliable').checked;
  const distance = Number($('#distance').value);
  const hasReading = state.simulation && !unreliable;
  $('#distance-value').textContent = `${distance.toFixed(2)} m`;
  $('#distance-reading').textContent = hasReading ? distance.toFixed(2) : '—';
  $('#distance-unit').textContent = hasReading ? 'm' : '';
  const zone = !hasReading
    ? 'off'
    : depthTenths(distance) <= BACK_UP_DISTANCE
      ? 'backup'
      : distance <= settings.nearbyAlertDistance
        ? 'alert'
        : 'clear';
  $('#reading-card').dataset.zone = zone;
  $('#backup-badge').hidden = zone !== 'backup';
  $('#meter-fill').style.setProperty(
    '--closeness',
    hasReading ? String(Math.max(0, Math.min(1, 1 - distance / 5))) : '0',
  );
  $('#sensor-state').textContent = !state.simulation
    ? 'Simulation stopped'
    : unreliable
      ? 'No reliable simulated reading'
      : zone === 'backup'
        ? 'Too close: back up (simulated)'
        : zone === 'alert'
          ? 'Inside the alert distance (simulated)'
          : 'Outside the alert distance (simulated)';
}

function simulationTick() {
  updateDistance();
  const distance = $('#unreliable').checked ? null : Number($('#distance').value);
  const event = state.policy.update(distance, performance.now());
  if (!event) return;
  const message =
    event === 'near'
      ? proximityWarning(distance)
      : event === 'unreliable'
        ? DEPTH_UNAVAILABLE
        : DEPTH_RESTORED;
  $('#nearby-event').textContent = `Simulated: ${message}`;
  if (settings.nearbyAudioAlerts) speak(message);
  if (settings.nearbyHapticAlerts && vibrationSupported && event !== 'restored')
    navigator.vibrate([120, 80, 120]);
}
function stopSimulation(message = 'Simulation stopped.') {
  if (!state.simulation) return;
  clearInterval(state.simulation);
  state.simulation = null;
  stopSpeech();
  if (vibrationSupported) navigator.vibrate(0);
  $('#simulation-toggle').textContent = 'Start simulation';
  $('#nearby-event').textContent = message;
  updateDistance();
}
function finishGuidance() {
  stopSpeech();
  state.steps = null;
  if (dialog.open) dialog.close();
  goTo('route', { replace: true });
}

$('#route-form').addEventListener('submit', (event) => {
  event.preventDefault();
  if (canSearch()) goTo('route');
});
$('#demo-route').addEventListener('click', () => {
  state.startID = DEMO_ROUTE.startID;
  state.destinationID = DEMO_ROUTE.destinationID;
  state.route = null;
  state.steps = null;
  goTo('route');
});
$('#swap-places').addEventListener('click', () => {
  if (!canSwap()) return;
  [state.startID, state.destinationID] = [state.destinationID, state.startID];
  state.route = null;
  updateSelections();
  const group = $('#start-picker').parentElement;
  group.classList.remove('swapped');
  void group.offsetWidth; // restart the animation
  group.classList.add('swapped');
});
for (const kind of ['start', 'destination'])
  $(`#${kind}-picker`).addEventListener('click', () => goTo(`pick-${kind}`));
all('[data-go]').forEach((button) =>
  button.addEventListener('click', () => goTo(button.dataset.go)),
);
$('#picker-options').addEventListener('change', (event) => {
  if (!state.screen.startsWith('pick-') || !event.target.matches('input[name="landmark"]')) return;
  const kind = state.screen.slice(5);
  state[`${kind}ID`] = event.target.value;
  state.route = null;
  state.steps = null;
  goTo('routes', { focusID: `${kind}-picker` });
});
$('#picker-options').addEventListener('click', (event) => {
  if (!state.screen.startsWith('pick-') || !event.target.matches('input[name="landmark"]')) return;
  const kind = state.screen.slice(5);
  // A radio's change event does not fire when the existing selection is tapped.
  if (event.target.value === state[`${kind}ID`]) goTo('routes', { focusID: `${kind}-picker` });
});
all('[data-setting]').forEach((input) =>
  input.addEventListener('change', () =>
    changeSetting(
      input.dataset.setting,
      input.type === 'checkbox'
        ? input.checked
        : input.dataset.setting === 'speechVoice'
          ? input.value
          : Number(input.value),
    ),
  ),
);
$('#result').addEventListener('click', (event) => {
  if (event.target.closest('button')?.id !== 'start-guidance' || !state.route?.ok) return;
  state.steps = guidanceSteps(state.route);
  state.step = 0;
  state.move = 0;
  state.speechPaused = false;
  state.introPending = true;
  goTo('guidance');
});
$('#guidance-content').addEventListener('click', (event) => {
  const id = event.target.closest('button')?.id;
  if (id === 'confirm-step' || id === 'previous-step') {
    stopSpeech();
    state.move = id === 'confirm-step' ? 1 : -1;
    state.step = moveStep(state.step, state.move, state.steps);
    renderGuidance();
  } else if (id === 'repeat-step') speakStep();
  else if (id === 'pause-speech') {
    state.speechPaused = !state.speechPaused;
    if (state.speechPaused) stopSpeech();
    else speakStep();
    renderGuidance(false);
    $('#pause-speech').focus();
  } else if (id === 'finish-guidance') finishGuidance();
});
$('#end-guidance').addEventListener('click', () => {
  dialog.showModal();
  $('#keep-going').focus();
});
$('#keep-going').addEventListener('click', () => dialog.close());
$('#confirm-end-route').addEventListener('click', finishGuidance);
$('#test-voice').addEventListener('click', () => speak('This is how route directions will sound.'));
$('#simulation-toggle').addEventListener('click', () => {
  if (state.simulation) stopSimulation();
  else {
    state.policy = new ProximityPolicy(settings.nearbyAlertDistance);
    state.simulation = setInterval(simulationTick, 200);
    $('#simulation-toggle').textContent = 'Stop simulation';
    $('#nearby-event').textContent = 'Simulation running. Move the slider to test alerts.';
    simulationTick();
  }
});
$('#simulation-details').addEventListener('toggle', () => {
  if (!$('#simulation-details').open) stopSimulation();
});
$('#distance').addEventListener('input', updateDistance);
$('#unreliable').addEventListener('change', updateDistance);
$('.skip-link').addEventListener('click', (event) => {
  event.preventDefault();
  $('#main').focus();
});
window.addEventListener('hashchange', () => showScreen());
document.addEventListener('visibilitychange', () => {
  if (document.hidden) {
    stopSimulation('Simulation paused while this tab was hidden. Start it again to continue.');
    stopSpeech();
  }
});
window.addEventListener('pagehide', () => {
  stopSimulation();
  stopSpeech();
});
$('#retry').addEventListener('click', () => loadMap());

$('#vibration-support').textContent = vibrationSupported
  ? 'This browser exposes vibration. Your hardware may still ignore it.'
  : 'Haptic alerts are unavailable in this browser. Most laptops cannot vibrate.';
syncSpeechControls();
loadVoice();
$('[data-setting="nearbyHapticAlerts"]').disabled = !vibrationSupported;
syncSettings();

async function loadMap() {
  $('#loading').hidden = false;
  $('#load-error').hidden = true;
  try {
    const response = await fetch('./data/campus_map.json', { cache: 'no-cache' });
    if (!response.ok) throw new Error(`Map request failed (${response.status}).`);
    const map = await response.json();
    const errors = validateMap(map);
    if (errors.length) throw new Error(errors.join(' '));
    state.map = map;
    $('#disclaimer').textContent = map.disclaimer;
    $('#map-disclaimer').textContent = map.disclaimer;
    $('#map-name').textContent = map.name;
    $('#data-status').textContent = dataStatusName(map.dataStatus);
    $('#map-status').textContent = dataStatusName(map.dataStatus);
    $('#data-status-icon').hidden = !needsOnSiteCheck(map.dataStatus);
    const demoStart = map.landmarks.find((item) => item.id === DEMO_ROUTE.startID);
    const demoDestination = map.landmarks.find((item) => item.id === DEMO_ROUTE.destinationID);
    $('#quick-start').hidden = !(demoStart?.canStartHere && demoDestination?.isDestination);
    if (demoStart && demoDestination)
      $('#quick-start-route').textContent = `${demoStart.name} to ${demoDestination.name}`;
    $('#app').hidden = false;
    syncSettings();
    updateSelections();
    showScreen(false);
  } catch (error) {
    $('#app').hidden = true;
    $('#load-error').hidden = false;
    $('#load-error-message').textContent =
      `Start the app with npm start and check the map data. ${error.message}`;
  } finally {
    $('#loading').hidden = true;
  }
}
loadMap();
