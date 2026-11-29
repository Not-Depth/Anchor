import { escapeHTML as html, typeName, connectionDetails } from './ui.js';
import { dataStatusName, lengthNote, needsOnSiteCheck, routeDataLabel } from './core/map.js';

const startIcon =
  '<span class="place-icon start" aria-hidden="true"><svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="5"/></svg></span>';
const destinationIcon =
  '<span class="place-icon destination" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M6 21V4h10l-1.5 3.5L16 11H6"/></svg></span>';

// Keep the section order and wording alongside the corresponding SwiftUI views.
// These templates do not import Swift: native changes require a deliberate port.
export function demoBanner(status) {
  const icon = needsOnSiteCheck(status)
    ? '<span class="warning-icon" aria-hidden="true">⚠</span> '
    : '';
  return `<section class="group demo-banner"><h2>${icon}${html(dataStatusName(status))}</h2></section>`;
}

export function routeSummary(route) {
  const banner = demoBanner(route.mapDataStatus);
  if (!route.ok)
    return `${banner}<section class="group padded"><h2 class="failure-title">No route found</h2><p>${html(route.explanation)}</p></section><section class="form-section"><h2 class="section-label">What you can do</h2><div class="group padded"><p>Choose a different destination, or ask building staff for another way in.</p></div></section>`;
  const uses = ['corridor', 'door', 'stairs', 'ramp', 'elevator', 'bridge']
    .map((type) => {
      const count = route.legs.filter((leg) => leg.connection.type === type).length;
      return count ? `${count} ${typeName(type).toLowerCase()}` : null;
    })
    .filter(Boolean)
    .join(', ');
  const note = lengthNote(route.mapDataStatus);
  const measured = route.mapDataStatus === 'floor_plan_unverified' ? 'estimated' : 'recorded';
  const length = `${route.recordedLengthMeters} m${note ? ` (${note})` : ''}${route.legsWithUnknownLength ? `, plus ${route.legsWithUnknownLength} without a recorded length` : ''}`;
  const floors = new Set([route.start, ...route.legs.map((leg) => leg.to)].map((l) => l.floorID))
    .size;
  const stats = [
    [route.legs.length + 1, 'landmarks to confirm'],
    [
      `${route.recordedLengthMeters} m`,
      route.legsWithUnknownLength
        ? `${measured}, plus ${route.legsWithUnknownLength} unmeasured`
        : note && measured === 'recorded'
          ? `recorded (${note})`
          : measured,
    ],
    [floors, floors === 1 ? 'floor' : 'floors'],
  ];
  // The overview card repeats the key facts at a glance; the details list stays for reading.
  const hero = `<section class="route-hero" aria-label="Route overview"><ol class="route-ends"><li>${startIcon}<span><span class="route-end-label">From</span><span class="route-end-name">${html(route.start.name)}</span></span></li><li>${destinationIcon}<span><span class="route-end-label">To</span><span class="route-end-name">${html(route.destination.name)}</span></span></li></ol><ul class="route-stats">${stats.map(([value, label]) => `<li><span class="stat-value">${html(value)}</span><span class="stat-label">${html(label)}</span></li>`).join('')}</ul></section>`;
  const rows = [
    ['Steps to confirm', route.legs.length + 1],
    [measured === 'estimated' ? 'Estimated length' : 'Recorded length', length],
    ['Uses', uses],
  ];
  return `${banner}${hero}<section class="form-section"><h2 class="section-label">Details</h2><div class="group"><dl class="labeled-list">${rows.map(([label, value]) => `<div><dt>${label}</dt><dd>${html(value)}</dd></div>`).join('')}</dl></div></section>
    ${route.warnings.length ? `<section class="form-section"><h2 class="section-label">Before you go</h2><ul class="group warning-list">${route.warnings.map((warning) => `<li>${html(warning)}</li>`).join('')}</ul></section>` : ''}
    <div class="summary-action"><button id="start-guidance" class="button primary full">Start guidance</button></div>
    <section class="form-section"><h2 class="section-label">Steps</h2><ol class="group route-steps">${route.legs.map((leg, index) => `<li><p>${index + 1}. ${html(leg.instruction)}</p><p class="arrival">Arrive at: ${html(leg.to.name)}</p><p class="secondary">${html(typeName(leg.connection.type))}: ${html(leg.connection.name)}</p></li>`).join('')}</ol></section>
    <section class="form-section"><h2 class="section-label">Schematic (not to scale)</h2><div id="map" class="group floor-maps"></div><p class="section-footer">A simplified drawing. The steps above contain all the route information.</p></section>`;
}

export function guidanceContent(steps, index, settings, speechSupported, speechPaused, status) {
  const dataLabel = routeDataLabel(status);
  const note = lengthNote(status);
  const step = steps[index];
  const preview = (title, item) =>
    item
      ? `<section class="preview-card"><h2>${title}</h2><p>${html(item.instruction)}</p></section>`
      : '';
  const arrived = !step.confirm;
  return `${dataLabel ? `<p class="guidance-notice"><span class="warning-icon" aria-hidden="true">⚠</span> ${html(dataLabel)}</p>` : ''}
    <div class="step-card${arrived ? ' arrived' : ''}">${arrived ? '<div class="arrived-badge" aria-hidden="true"><svg viewBox="0 0 52 52"><circle cx="26" cy="26" r="23"/><path d="M15 27l7 7 15-16"/></svg></div>' : ''}<h2 id="guidance-instruction" class="guidance-instruction" tabindex="-1" aria-label="${html(`Step ${index + 1} of ${steps.length}. ${step.instruction}${step.cue ? ` Arrival cue: ${step.cue}` : ''}`)}">${html(step.instruction)}</h2>
    ${step.cue ? `<p class="guidance-cue" aria-hidden="true"><span class="cue-label">Arrival cue</span>${html(step.cue)}</p>` : ''}
    ${step.connection ? `<p class="guidance-details secondary">${html(connectionDetails(step.connection, note))}</p>` : ''}</div>
    <button id="${step.confirm ? 'confirm-step' : 'finish-guidance'}" class="button primary guidance-confirm">${html(step.confirm ?? 'Finish')}</button>
    <div class="secondary-controls"><button id="previous-step" class="button" ${index === 0 ? 'disabled' : ''}>Previous step</button>
    ${settings.spokenDirections ? `<button id="repeat-step" class="button" ${speechSupported ? '' : 'disabled'}>Repeat</button><button id="pause-speech" class="button" ${speechSupported ? '' : 'disabled'}>${speechPaused ? 'Resume speech' : 'Pause speech'}</button>` : ''}</div>
    <div>${preview('Next', steps[index + 1])}${preview('Previous', steps[index - 1])}${settings.spokenDirections ? '' : '<p class="secondary guidance-note">Spoken directions are off. Turn them on in Settings.</p>'}</div>`;
}
