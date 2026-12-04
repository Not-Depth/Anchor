import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { validateMap, dataStatusName, lengthNote } from '../src/core/map.js';
import { planRoute, FLOOR_PLAN_WARNING } from '../src/core/routing.js';
import { guidanceSteps, moveStep, routeIntro, spokenStep } from '../src/core/guidance.js';
import { defaults, loadSettings, saveSettings, SETTINGS_KEY } from '../src/core/settings.js';
import { ProximityPolicy, proximityWarning, depthTenths } from '../src/core/proximity.js';

const mapSource = await readFile(
  new URL('../../UBAccessNavigator/Resources/campus_map.json', import.meta.url),
  'utf8',
);
const map = JSON.parse(mapSource);
const ids = (route) => route.legs.map((leg) => leg.connection.id);
// A copy of the map with some connections closed, e.g. a stairwell under repair.
const closing = (closedIDs) => ({
  ...map,
  connections: map.connections.map((c) =>
    closedIDs.includes(c.id) ? { ...c, availability: 'unavailable' } : c,
  ),
});

const floorChanges = [
  'elevators-1-2',
  'elevators-2-3',
  'elevators-1-3',
  'west-stairwell-1-2',
  'west-stairwell-2-3',
  'west-stairwell-1-3',
  'east-stairwell-1-2',
  'east-stairwell-2-3',
  'east-stairwell-1-3',
  'stairway-s103-s203a',
  'stairway-s203b-s308',
];

test('shared native map is valid and drafted from the Davis Hall floor plans', () => {
  assert.deepEqual(validateMap(map), []);
  assert.equal(map.dataStatus, 'floor_plan_unverified');
  assert.deepEqual(
    map.floors.map((floor) => floor.level),
    [1, 2, 3],
  );
  assert.ok(map.landmarks.length >= 40);
  assert.equal(dataStatusName(map.dataStatus), 'Drafted from floor plans');
  assert.equal(lengthNote(map.dataStatus), 'estimated from floor plan');
});
test('shared map carries no wheelchair-only step-free fields', () => {
  assert.equal(mapSource.includes('stepFree'), false);
  assert.equal(/step-free/i.test(mapSource), false);
});
test('north entrance to Davis 101 matches the native test scenario', () => {
  const route = planRoute(map, 'north-entrance', 'room-101');
  assert.deepEqual(ids(route), [
    'north-entrance-doors',
    'c102-north-hall',
    'c102-south-hall',
    'davis-101-back-doors',
  ]);
  assert.equal(route.recordedLengthMeters, 41);
  assert.equal(route.mapDataStatus, 'floor_plan_unverified');
  assert.deepEqual(route.warnings, [FLOOR_PLAN_WARNING]);
});
test('the third floor is one elevator ride, not two', () => {
  const route = planRoute(map, 'north-entrance', 'room-301');
  assert.deepEqual(ids(route), [
    'north-entrance-doors',
    'c102-north-hall',
    'elevators-1-3',
    'c309-south-hall',
    'c309-to-c302',
    'corridor-c302',
    'classroom-301-door',
  ]);
  assert.equal(route.legsWithUnknownLength, 1);
});
test('closed elevators reroute by the stairs', () => {
  const route = planRoute(
    closing(['elevators-1-2', 'elevators-2-3', 'elevators-1-3']),
    'north-entrance',
    'room-301',
  );
  assert.equal(route.ok, true);
  assert.equal(route.usesStairs, true);
  assert.match(route.warnings[0], /uses stairs/);
  assert.ok(route.legs.every((leg) => leg.connection.type !== 'elevator'));
});
test('closing every way upstairs explains the blocker without offering a route', () => {
  const failure = planRoute(closing(floorChanges), 'north-entrance', 'room-301');
  assert.equal(failure.ok, false);
  assert.equal(failure.reason, 'unavailable');
  assert.equal(failure.blockers.length, 1);
  assert.ok(failure.blockers.every((c) => ['stairs', 'elevator'].includes(c.type)));
  assert.match(failure.explanation, /\(unavailable\)/);
  assert.equal(failure.legs, undefined);
});
test('routes go around the Davis 101 lecture hall, never through it', () => {
  assert.deepEqual(ids(planRoute(map, 'east-entrance', 'room-205')), [
    'east-entrance-doors',
    'walkway-beside-101',
    'stair-s103-approach',
    'c102-south-hall',
    'elevators-1-2',
    'c203-south-hall',
    'c203-to-c202',
    'classroom-205-door',
  ]);
  // A room is still fine as the start or the destination.
  assert.equal(planRoute(map, 'room-101', 'east-entrance').ok, true);
});
test('every route changes floor by elevator, never by stairs', () => {
  let checked = 0;
  for (const start of map.landmarks.filter((landmark) => landmark.canStartHere))
    for (const destination of map.landmarks.filter((landmark) => landmark.isDestination)) {
      if (start.id === destination.id) continue;
      const route = planRoute(map, start.id, destination.id);
      if (!route.ok) continue;
      assert.equal(route.usesStairs, false, `${start.id} → ${destination.id}`);
      checked += 1;
    }
  assert.ok(checked > 500);
});
test('reverse travel uses the authored reverse instructions', () => {
  const route = planRoute(map, 'room-301', 'north-entrance');
  const ride = route.legs.find((leg) => leg.connection.id === 'elevators-1-3');
  assert.equal(ride.reversed, true);
  assert.match(ride.instruction, /select Floor 1/);
});
test('same location, unknown IDs and disconnected places have distinct failures', () => {
  assert.equal(planRoute(map, 'north-entrance', 'north-entrance').reason, 'same_location');
  assert.equal(planRoute(map, 'missing', 'north-entrance').reason, 'unknown_landmark');
  const disconnected = structuredClone(map);
  disconnected.connections = disconnected.connections.filter(
    (c) => ![c.from, c.to].includes('room-301'),
  );
  assert.equal(planRoute(disconnected, 'north-entrance', 'room-301').reason, 'not_connected');
});
test('routing cost, rather than physical length, decides the route', () => {
  const changed = structuredClone(map);
  changed.connections.find((c) => c.id === 'elevators-1-3').routingCost = 1000;
  assert.equal(
    ids(planRoute(changed, 'north-entrance', 'room-301')).includes('elevators-1-3'),
    false,
  );
});

for (const [name, mutate, match] of [
  ['duplicate IDs', (m) => m.landmarks.push(m.landmarks[0]), /Duplicate/],
  [
    'missing connection fields',
    (m) => {
      delete m.connections[0].id;
    },
    /id and name/,
  ],
  [
    'invalid endpoint',
    (m) => {
      m.connections[0].to = 'missing';
    },
    /unknown landmark/,
  ],
  [
    'missing cost',
    (m) => {
      delete m.connections[0].lengthMeters;
    },
    /positive routing cost/,
  ],
  [
    'negative cost',
    (m) => {
      m.connections[0].routingCost = -1;
    },
    /invalid routing cost/,
  ],
  [
    'zero cost',
    (m) => {
      m.connections[0].lengthMeters = 0;
    },
    /positive routing cost/,
  ],
  [
    'missing reverse direction',
    (m) => {
      delete m.connections[0].instructions.reverse;
    },
    /reverse instruction/,
  ],
  [
    'verified claim without a verifier',
    (m) => {
      m.connections[0].verification.status = 'verified';
    },
    /verifier and date/,
  ],
  [
    'simulated data in a real building map',
    (m) => {
      m.connections[0].verification.status = 'simulated';
    },
    /mixes simulated/,
  ],
  [
    'unknown availability',
    (m) => {
      m.connections[0].availability = 'maybe';
    },
    /invalid availability/,
  ],
  [
    'missing disclaimer',
    (m) => {
      m.disclaimer = '';
    },
    /disclaimer/,
  ],
  [
    'invalid schematic',
    (m) => {
      m.landmarks[0].schematic.x = 2;
    },
    /Invalid schematic/,
  ],
])
  test(`validation rejects ${name}`, () => {
    const changed = structuredClone(map);
    mutate(changed);
    assert.match(validateMap(changed).join(' '), match);
  });
test('validation handles malformed map shapes without throwing', () => {
  for (const value of [
    null,
    {},
    [],
    { ...map, connections: null },
    { ...map, connections: [null] },
  ])
    assert.ok(validateMap(value).length);
});
test('guidance confirms start, every leg, and arrival without going out of bounds', () => {
  const route = planRoute(map, 'north-entrance', 'room-301');
  const steps = guidanceSteps(route);
  assert.equal(steps.length, route.legs.length + 2);
  assert.equal(steps[0].landmarkID, 'north-entrance');
  assert.equal(routeIntro(map, route), 'Route to Classroom 301.');
  assert.equal(steps.at(-1).instruction, 'You have arrived at Classroom 301.');
  assert.equal(steps[1].instruction, route.legs[0].instruction);
  assert.equal(steps[1].cue, route.legs[0].to.arrivalCue);
  assert.equal(steps.at(-1).confirm, null);
  assert.equal(moveStep(0, -1, steps), 0);
  assert.equal(moveStep(steps.length - 1, 1, steps), steps.length - 1);
});
test('settings persist independently and invalid stored types are discarded', () => {
  const store = new Map();
  const storage = {
    getItem: (key) => store.get(key),
    setItem: (key, value) => store.set(key, value),
  };
  assert.equal(
    saveSettings(storage, { ...defaults, nearbyHapticAlerts: false, nearbyAudioAlerts: false }),
    true,
  );
  assert.equal(loadSettings(storage).nearbyHapticAlerts, false);
  assert.equal(loadSettings(storage).nearbyAudioAlerts, false);
  assert.equal(loadSettings(storage).spokenDirections, false);
  store.set(SETTINGS_KEY, '{"nearbyHapticAlerts":"false","nearbyAlertDistance":-1}');
  assert.deepEqual(loadSettings(storage), defaults);
  store.set(SETTINGS_KEY, '{invalid');
  assert.deepEqual(loadSettings(storage), defaults);
});
test('step-free settings saved by older versions are ignored', () => {
  const store = new Map([
    [
      SETTINGS_KEY,
      '{"requireStepFree":true,"simulateElevatorOutage":true,"spokenDirections":true}',
    ],
  ]);
  const settings = loadSettings({ getItem: (key) => store.get(key) });
  assert.equal('requireStepFree' in settings, false);
  assert.equal('simulateElevatorOutage' in settings, false);
  assert.equal(settings.spokenDirections, true);
});
test('denied browser storage is nonfatal', () => {
  const storage = {
    getItem() {
      throw new Error('denied');
    },
    setItem() {
      throw new Error('denied');
    },
  };
  assert.deepEqual(loadSettings(storage), defaults);
  assert.equal(saveSettings(storage, defaults), false);
});
test('proximity alerts throttle repeats and use hysteresis before rearming', () => {
  const policy = new ProximityPolicy(1);
  assert.equal(policy.update(0.9, 0), 'near');
  assert.equal(policy.update(1.05, 100), null);
  assert.equal(policy.update(0.9, 2999), null);
  assert.equal(policy.update(0.9, 3000), 'near');
  assert.equal(policy.update(1.3, 3100), null);
  assert.equal(policy.update(0.9, 3200), 'near');
});
test('lost readings get a grace period, one warning and a recovery event', () => {
  const policy = new ProximityPolicy(1);
  assert.equal(policy.update(null, 0), null);
  policy.update(2, 10);
  assert.equal(policy.update(null, 20), null);
  assert.equal(policy.update(null, 1019), null);
  assert.equal(policy.update(null, 1020), 'unreliable');
  assert.equal(policy.update(null, 5000), null);
  assert.equal(policy.update(0.5, 5010), 'restored');
  assert.equal(policy.update(0.5, 5020), 'near');
});

test('every selectable route obeys constraints and never passes through a room', () => {
  // Exhaustive coverage catches interactions beyond the named examples.
  const byID = new Map(map.landmarks.map((l) => [l.id, l]));
  let routes = 0;
  for (const changed of [map, closing(['elevators-1-2', 'elevators-2-3', 'elevators-1-3'])])
    for (const start of map.landmarks.filter((l) => l.canStartHere))
      for (const end of map.landmarks.filter((l) => l.isDestination)) {
        if (start.id === end.id) continue;
        const route = planRoute(changed, start.id, end.id);
        assert.equal(route.ok, true, `${start.id} -> ${end.id}`);
        routes += 1;
        let previous = start.id;
        route.legs.forEach((leg, index) => {
          assert.equal(leg.from.id, previous);
          assert.notEqual(leg.connection.availability, 'unavailable');
          assert.ok(leg.instruction.length > 0);
          if (leg.reversed) assert.equal(leg.connection.direction, 'bidirectional');
          if (index < route.legs.length - 1)
            assert.notEqual(byID.get(leg.to.id).kind, 'room', `${start.id} -> ${end.id}`);
          previous = leg.to.id;
        });
        assert.equal(previous, end.id);
      }
  assert.ok(routes > 800);
});

test('nearby warnings match the iPhone wording and say Back up within 0.5 m', () => {
  assert.equal(proximityWarning(1.2), 'Warning, object 1.2 meters away.');
  assert.equal(proximityWarning(0.56), 'Warning, object 0.6 meters away.');
  assert.equal(proximityWarning(0.54), 'Warning, object 0.5 meters away. Back up.');
  assert.equal(proximityWarning(0.3), 'Warning, object 0.3 meters away. Back up.');
  for (let millimeters = 100; millimeters <= 2250; millimeters += 1) {
    const phrase = proximityWarning(millimeters / 1000);
    const spoken = Number(phrase.split(' ')[2]);
    assert.equal(phrase.endsWith('Back up.'), spoken <= 0.5, phrase);
    assert.equal(spoken, depthTenths(millimeters / 1000));
  }
});

test('the recorded voice covers the fixed messages and has no stale clips', async () => {
  // Route phrases change with the map; any without a clip use browser speech, as on iPhone.
  const manifest = JSON.parse(
    await readFile(
      new URL('../../UBAccessNavigator/Resources/Voice/voice_manifest.json', import.meta.url),
    ),
  );
  const missing = new Set();
  const need = (phrase) => manifest.clips[phrase] || missing.add(phrase);
  need('This is how route directions will sound.');
  need('Depth readings unavailable. Alerts paused.');
  need('Depth readings restored.');
  for (let millimeters = 100; millimeters <= 2250; millimeters += 1)
    need(proximityWarning(millimeters / 1000));
  assert.deepEqual([...missing], []);

  const spoken = new Set(Object.keys(manifest.clips).filter((p) => !p.startsWith('Warning,')));
  for (const start of map.landmarks.filter((landmark) => landmark.canStartHere))
    for (const destination of map.landmarks.filter((landmark) => landmark.isDestination)) {
      if (start.id === destination.id) continue;
      const route = planRoute(map, start.id, destination.id);
      spoken.delete(routeIntro(map, route));
      for (const step of guidanceSteps(route)) spoken.delete(spokenStep(step));
    }
  // The iPhone's hands-free demo route adds direction cues the web version doesn't say
  // (UBAccessNavigator/Core/Guidance/HandsFree.swift).
  for (const cue of [
    "Once you're out of the classroom, turn left. The railing will be on your right.",
    "Keep the railing on your right. You'll go through a pair of open doors.",
    'Keep going straight. The seating area will be on your right.',
    "Keep going straight down the hallway. I'll tell you when the elevators are on your left.",
    'The elevators are on your left now. The call button is on the wall between the two elevator doors. Inside, turn around: the floor buttons are to the right of the doors.',
    'Walk straight out of the elevator to the railing, then turn left. The railing will be on your right.',
    "I'll tell you when to turn left.",
    'Keep walking along the hallway with the railing on your right. Arrival cue: The hallway meets long corridor C340. A side passage leads to the restrooms.',
    'Walk along hallway C309 to its end, where it meets long corridor C340.',
    'Turn left now, into the narrower hallway. Keep walking until the water fountains are on your left.',
    "Your destination is on your left. Men's is on the left, and women's is on the right.",
  ])
    spoken.delete(cue);
  // What is left must be a fixed message, not a phrase from an old map.
  for (const phrase of spoken)
    assert.match(
      phrase,
      /^(This is how|Depth readings|Check your floor|Floor change sensed|Camera is on|Stop\. |Person (walking toward|passing on|crossing from)|(Wall|Step|Something on the floor|Obstacle|Person) ahead, |The route is set from$|Okay\. Say where you're starting from and where you're going\.$|Where are you going\?$|Say yes to start\.$|Classroom 20[23], Floor 2,$|to Floor 3 restroom\.$)/,
      phrase,
    );
});
