import { test, expect } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';

async function choose(page, kind, name) {
  await page.locator(`#${kind}-picker`).click();
  await page.getByRole('radio', { name, exact: true }).check();
  await expect(page.locator('#routes-view')).toBeVisible();
}
async function locations(page, destination = 'Classroom 301') {
  await choose(page, 'start', 'North entrance (C100B)');
  await choose(page, 'destination', destination);
}
async function findRoute(page) {
  await page.getByRole('button', { name: 'Find route', exact: true }).click();
}
async function backToPlanner(page) {
  await page.locator('#route-view').getByRole('button', { name: 'Routes', exact: true }).click();
}

test.beforeEach(async ({ page }) => {
  await page.goto('/');
  await expect(page.getByRole('heading', { name: 'Routes', exact: true })).toBeVisible();
});

test('native-style pickers require two different places and support back navigation', async ({
  page,
}) => {
  await expect(page.locator('#find-route')).toBeDisabled();
  await expect(page.locator('#start-value')).toHaveText('Not selected');
  await expect(page.locator('#map')).toHaveCount(0);
  await page.locator('#start-picker').click();
  await expect(page.getByRole('heading', { name: 'Floor 1', exact: true })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Floor 2', exact: true })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Floor 3', exact: true })).toBeVisible();
  await page.getByRole('radio', { name: 'North entrance (C100B)', exact: true }).check();
  await expect(page.locator('#start-picker')).toBeFocused();
  await page.locator('#start-picker').click();
  await page.getByRole('radio', { name: 'North entrance (C100B)', exact: true }).click();
  await expect(page.locator('#routes-view')).toBeVisible();
  await choose(page, 'destination', 'North entrance (C100B)');
  await expect(page.locator('#find-route')).toBeDisabled();
  await expect(page.locator('#search-hint')).toHaveText(
    'Starting point and destination are the same.',
  );
  await choose(page, 'destination', 'Classroom 301');
  await findRoute(page);
  await expect(page.locator('#route-view')).toBeVisible();
  await page.goBack();
  await expect(page.locator('#routes-view')).toBeVisible();
  await expect(page.locator('#destination-value')).toHaveText('Classroom 301');
});

test('summary and full-screen manual guidance match the native screen flow', async ({ page }) => {
  const failures = [];
  page.on('pageerror', (error) => failures.push(error.message));
  await locations(page);
  await findRoute(page);
  await expect(page.locator('#routes-view')).toBeHidden();
  await expect(page.locator('#result')).toContainText('4 corridor, 2 door, 1 elevator');
  await expect(page.locator('#result')).toContainText(
    '59 m (estimated from floor plan), plus 1 without a recorded length',
  );
  await expect(page.locator('#result')).toContainText('Drafted from floor plans');
  await expect(page.locator('dt', { hasText: 'Steps to confirm' }).locator('..')).toContainText(
    '8',
  );
  await expect(page.locator('.route-steps li')).toHaveCount(7);
  await expect(page.locator('.route-steps')).toContainText('select Floor 3');
  await expect(page.locator('#map .floor')).toHaveCount(2);
  await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
  await expect(page.locator('#tab-bar')).toBeHidden();
  await expect(page.getByRole('button', { name: 'Previous step', exact: true })).toBeDisabled();
  await expect(page.getByRole('heading', { name: 'Next', exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Repeat', exact: true })).toHaveCount(0);
  await page.locator('#confirm-step').click();
  await expect(page.locator('#guidance-instruction')).toContainText('inner pair of double doors');
  await expect(page.locator('.guidance-notice')).toHaveText(/Route drafted from floor plans/);
  await expect(page.locator('.guidance-details')).toContainText('(estimated from floor plan)');
  await expect(page.getByRole('heading', { name: 'Previous', exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Previous step', exact: true }).click();
  for (let index = 0; index < 8; index++) await page.locator('#confirm-step').click();
  await expect(page.locator('#guidance-instruction')).toContainText(
    'You have arrived at Classroom 301',
  );
  await page.getByRole('button', { name: 'Finish', exact: true }).click();
  await expect(page.getByRole('button', { name: 'Start guidance', exact: true })).toBeVisible();
  await expect(page.locator('#tab-bar')).toBeVisible();
  expect(failures).toEqual([]);
});

test('ending guidance requires confirmation and can be cancelled', async ({ page }) => {
  await locations(page);
  await findRoute(page);
  await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
  await page.getByRole('button', { name: 'End route', exact: true }).click();
  await expect(page.getByRole('dialog', { name: 'End this route?' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Keep going', exact: true })).toBeFocused();
  await page.getByRole('button', { name: 'Keep going', exact: true }).click();
  await expect(page.locator('#guidance-view')).toBeVisible();
  await page.getByRole('button', { name: 'End route', exact: true }).click();
  await page.locator('#confirm-end-route').click();
  await expect(page.locator('#route-view')).toBeVisible();
  await expect(page.locator('#guidance-view')).toBeHidden();
});

test('settings persist independently and no step-free controls remain', async ({ page }) => {
  await expect(page.getByRole('switch', { name: /step-free/i })).toHaveCount(0);
  await page.getByRole('link', { name: 'Settings', exact: true }).click();
  await expect(page.getByRole('switch', { name: /step-free/i })).toHaveCount(0);
  await expect(page.getByRole('switch', { name: /elevator outage/i })).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'About Anchor', exact: true })).toBeVisible();
  // Nearby alerts start on; each switch is saved on its own.
  await expect(page.getByRole('switch', { name: 'Audio alerts', exact: true })).toBeChecked();
  await expect(page.getByRole('switch', { name: 'Haptic alerts', exact: true })).toBeChecked();
  await page.getByRole('switch', { name: 'Speak directions', exact: true }).check();
  await page.getByRole('switch', { name: 'Audio alerts', exact: true }).uncheck();
  await page.reload();
  await page.getByRole('link', { name: 'Settings', exact: true }).click();
  await expect(page.getByRole('switch', { name: 'Speak directions', exact: true })).toBeChecked();
  await expect(page.getByRole('switch', { name: 'Audio alerts', exact: true })).not.toBeChecked();
  await expect(page.getByRole('switch', { name: 'Haptic alerts', exact: true })).toBeChecked();
});

test('the floor-plan warning appears once in the native summary layout', async ({ page }) => {
  await locations(page, 'Davis 101 lecture hall');
  await findRoute(page);
  await expect(page.locator('.warning-list li')).toHaveCount(1);
  await expect(page.locator('.warning-list')).toContainText(
    'Drafted from floor plans and not yet checked on site.',
  );
  await expect(page.locator('#result')).not.toContainText('step-free');
  await page.getByRole('link', { name: 'Settings', exact: true }).click();
  await expect(page.locator('#map-status')).toHaveText('Drafted from floor plans');
});

test('voice testing, repeat and pause controls work without speaking during automation', async ({
  page,
}) => {
  await page.addInitScript(() => {
    window.testSpeech = [];
    window.speechSynthesis.speak = (utterance) => window.testSpeech.push(utterance.text);
    window.speechSynthesis.cancel = () => {};
  });
  await page.reload();
  await page.getByRole('link', { name: 'Settings', exact: true }).click();
  await page.locator('#voice-select').selectOption('browser');
  await page.getByRole('button', { name: 'Test voice', exact: true }).click();
  expect(await page.evaluate(() => window.testSpeech)).toEqual([
    'This is how route directions will sound.',
  ]);
  await page.getByRole('switch', { name: 'Speak directions', exact: true }).check();
  await page.getByRole('link', { name: 'Routes', exact: true }).click();
  await locations(page);
  await findRoute(page);
  await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
  expect(await page.evaluate(() => window.testSpeech.length)).toBe(2);
  await page.getByRole('button', { name: 'Pause speech', exact: true }).click();
  await page.locator('#confirm-step').click();
  expect(await page.evaluate(() => window.testSpeech.length)).toBe(2);
  await page.getByRole('button', { name: 'Repeat', exact: true }).click();
  expect(await page.evaluate(() => window.testSpeech.length)).toBe(3);
  await page.getByRole('button', { name: 'Resume speech', exact: true }).click();
  expect(await page.evaluate(() => window.testSpeech.length)).toBe(4);
});

test('Nearby shows unsupported hardware first and explicitly opts into simulation', async ({
  page,
}) => {
  await page.getByRole('link', { name: 'Nearby', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Not available on this device' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Start simulation' })).toBeHidden();
  await page.getByText('Try simulated readings', { exact: true }).click();
  await expect(page.getByText('Simulation only.', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Start simulation' }).click();
  await page.locator('#distance').fill('0.5');
  await expect(page.locator('#nearby-event')).toContainText(
    'Warning, object 0.5 meters away. Back up.',
  );
  await page.getByRole('switch', { name: 'Simulate lost readings' }).check();
  await expect(page.locator('#nearby-event')).toContainText('Depth readings unavailable');
  await page.getByRole('switch', { name: 'Simulate lost readings' }).uncheck();
  await expect(page.locator('#sensor-state')).toContainText('Too close: back up');
  await expect(page.locator('#backup-badge')).toBeVisible();
  await page.locator('#distance').fill('1');
  await expect(page.locator('#sensor-state')).toContainText('Inside the alert distance');
  await expect(page.locator('#backup-badge')).toBeHidden();
  await page.getByText('Try simulated readings', { exact: true }).click();
  await page.getByText('Try simulated readings', { exact: true }).click();
  await expect(page.getByRole('button', { name: 'Start simulation' })).toBeVisible();
  await page.getByRole('button', { name: 'Start simulation' }).click();
  await page.getByRole('link', { name: 'Routes', exact: true }).click();
  await page.getByRole('link', { name: 'Nearby', exact: true }).click();
  await expect(page.locator('#sensor-state')).toHaveText('Simulation stopped');
  await expect(page.locator('#distance-reading')).toHaveText('—');
});

test('malformed maps fail closed and can be retried', async ({ page }) => {
  await page.route('**/data/campus_map.json', (route) =>
    route.fulfill({ status: 200, json: { schemaVersion: 1 } }),
  );
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Map could not be loaded' })).toBeVisible();
  await expect(page.locator('#app')).toBeHidden();
  await page.unroute('**/data/campus_map.json');
  await page.getByRole('button', { name: 'Try again' }).click();
  await expect(page.getByRole('heading', { name: 'Routes', exact: true })).toBeVisible();
});

test('denied storage and unavailable speech do not prevent routing', async ({ page }) => {
  await page.addInitScript(() => {
    Object.defineProperty(window, 'localStorage', {
      get() {
        throw new Error('Storage denied');
      },
    });
    delete window.speechSynthesis;
    delete window.SpeechSynthesisUtterance;
  });
  await page.reload();
  await locations(page);
  await findRoute(page);
  await expect(page.locator('#result')).toContainText('59 m (estimated from floor plan)');
  await page.getByRole('link', { name: 'Settings', exact: true }).click();
  await page.locator('#alert-distance').selectOption('2');
  await expect(page.locator('#settings-status')).toContainText('Storage is unavailable');
  // The recorded Anchor voice still works without browser speech.
  await expect(page.getByRole('button', { name: 'Test voice', exact: true })).toBeEnabled();
});

test('a fully recorded route uses the Anchor voice; others use the browser voice throughout', async ({
  page,
}) => {
  await page.addInitScript(() => {
    window.testSpeech = [];
    window.speechSynthesis.speak = (utterance) => window.testSpeech.push(utterance.text);
    window.speechSynthesis.cancel = () => {};
    window.played = [];
    HTMLMediaElement.prototype.play = function () {
      window.played.push(new URL(this.src).pathname);
      setTimeout(() => this.dispatchEvent(new Event('ended')), 0);
      return Promise.resolve();
    };
  });
  await page.reload();
  await page.getByRole('link', { name: 'Settings', exact: true }).click();
  await expect(page.locator('#voice-credit')).toContainText('by ElevenLabs');
  await page.getByRole('button', { name: 'Test voice', exact: true }).click();
  await expect.poll(() => page.evaluate(() => window.played.length)).toBe(1);
  expect(await page.evaluate(() => window.played[0])).toMatch(
    /\/voice\/anchor-voice-[0-9a-f]{16}\.mp3$/,
  );
  await page.getByRole('switch', { name: 'Speak directions', exact: true }).check();
  await page.getByRole('link', { name: 'Routes', exact: true }).click();

  // North entrance -> Classroom 301 is fully recorded: route intro, then the first step.
  await locations(page);
  await findRoute(page);
  await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
  await expect.poll(() => page.evaluate(() => window.played.length)).toBe(3);
  expect(await page.evaluate(() => window.testSpeech)).toEqual([]);
  await page.getByRole('button', { name: 'End route', exact: true }).click();
  await page.locator('#confirm-end-route').click();
  await backToPlanner(page);

  // East entrance -> Classroom 301 isn't fully recorded, so the whole route uses the
  // browser voice instead of switching voice halfway.
  await choose(page, 'start', 'East entrance (C100)');
  await findRoute(page);
  await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
  await expect.poll(() => page.evaluate(() => window.testSpeech.length)).toBe(1);
  expect(await page.evaluate(() => window.testSpeech[0])).toMatch(
    /^Route to Classroom 301\. Start at East entrance \(C100\)\. Arrival cue: /,
  );
  expect(await page.evaluate(() => window.played.length)).toBe(3);
});

// Waits for one-off animations (screen changes, cards fading in) to finish, so checks
// measure the settled screen. Endless ones, like the Nearby radar, are skipped.
async function settled(page) {
  await page.evaluate(async () => {
    const frame = () => new Promise((resolve) => requestAnimationFrame(resolve));
    for (let round = 0; round < 6; round++) {
      // A screen change starts on a later frame, so look again after it has begun.
      await frame();
      await frame();
      const running = document
        .getAnimations()
        .filter(
          (animation) =>
            animation.effect?.getTiming().iterations !== Infinity &&
            animation.playState !== 'finished',
        );
      if (!running.length) return;
      await Promise.all(running.map((animation) => animation.finished.catch(() => {})));
    }
  });
}

test('keyboard skip link and 320px reflow work in all screens', async ({ page }) => {
  await page.keyboard.press('Tab');
  await expect(page.getByRole('link', { name: 'Skip to main content' })).toBeFocused();
  await page.keyboard.press('Enter');
  await expect(page.locator('#main')).toBeFocused();
  await page.setViewportSize({ width: 320, height: 800 });
  const fits = async () => {
    await settled(page);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
  };
  for (const tab of ['routes', 'nearby', 'settings']) {
    await page.goto(`/#${tab}`);
    await expect(page.locator(`#${tab}-view`)).toBeVisible();
    await fits();
  }
  await page.getByRole('link', { name: 'Routes', exact: true }).click();
  await locations(page);
  await findRoute(page);
  await fits();
  await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
  await fits();
  await page.locator('#confirm-step').click();
  await fits();
});

test('light and dark screens pass automated WCAG accessibility checks', async ({ page }) => {
  async function check() {
    await settled(page);
    const report = await new AxeBuilder({ page })
      .withTags(['wcag2a', 'wcag2aa', 'wcag21aa'])
      .analyze();
    expect(report.violations).toEqual([]);
  }
  for (const colorScheme of ['light', 'dark']) {
    await page.emulateMedia({ colorScheme });
    await page.goto('/');
    await expect(page.locator('#app')).toBeVisible();
    await check();
    await page.locator('#start-picker').click();
    await check();
    await page.getByRole('radio', { name: 'North entrance (C100B)', exact: true }).check();
    await choose(page, 'destination', 'Classroom 301');
    await findRoute(page);
    await check();
    await page.getByRole('button', { name: 'Start guidance', exact: true }).click();
    await check();
    await page.getByRole('button', { name: 'End route', exact: true }).click();
    await check();
    await page.locator('#confirm-end-route').click();
    await page.getByRole('link', { name: 'Nearby', exact: true }).click();
    await check();
    await page.getByText('Try simulated readings', { exact: true }).click();
    await check();
    await page.getByRole('link', { name: 'Settings', exact: true }).click();
    await check();
  }
});
