import { expect, test } from '@playwright/test';
import { PASSWORD, createRoomWith, goLive, joinAs, phone, signUpHost, uniqueEmail } from './helpers';

test.describe.configure({ timeout: 60_000 });

test('a new host signs up, builds a timeline in the portal, goes live and ends the session', async ({ page }) => {
  await page.goto('/start');
  await page.getByLabel('Your name').fill('Portal Host');
  await page.getByLabel('Work email').fill(uniqueEmail());
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByLabel(/I agree to the/).check();
  await page.getByRole('button', { name: 'Create Account' }).click();
  await expect(page).toHaveURL(/\/portal$/);
  await expect(page.getByText('Your river is quiet.')).toBeVisible();

  await page.getByRole('button', { name: 'New Session' }).click();
  await page.getByLabel('Session title').fill('Portal Offsite');
  await page.getByRole('button', { name: 'Create Session' }).click();
  await expect(page).toHaveURL(/\/portal\/sessions\/[\w-]+$/);
  const editor = page.url();
  await expect(page.getByText('4 blocks', { exact: false })).toBeVisible(); // the default timeline

  await page.getByRole('button', { name: 'Speed Quiz', exact: true }).click();
  await page.getByLabel('Block 5 title').fill('Friday trivia');
  await page.getByRole('button', { name: 'Remove Survey & wrap' }).click();
  await expect(page.getByText('You’ve got unsaved changes.')).toBeVisible();
  await page.getByRole('button', { name: 'Save Timeline' }).click();
  await expect(page.getByRole('status')).toHaveText('Saved.');

  // Saved on the server, not just on screen.
  await page.reload();
  await expect(page.getByLabel('Block 4 title')).toHaveValue('Friday trivia');
  await expect(page.getByLabel('Block 5 title')).toHaveCount(0);

  await page.getByRole('button', { name: 'Go Live' }).click();
  await expect(page).toHaveURL(/\/host\/[\w-]+$/);
  await expect(page.getByRole('heading', { name: 'Portal Offsite' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Timeline' }).getByText('Friday trivia')).toBeVisible();
  await expect(page.getByText('Connected')).toBeVisible();

  await page.getByRole('button', { name: 'End Session' }).click();
  await expect(page.getByText('This session has wrapped. Go live again to reopen the river.')).toBeVisible();

  await page.goto('/portal');
  await expect(page.getByRole('link', { name: /Portal Offsite/ })).toBeVisible();
  await page.goto(editor);
  await expect(page.getByRole('button', { name: 'Go Live' })).toBeVisible();
});

test('the stage screen follows the cockpit: lobby head count, the game, blackout and the wrap', async ({ page, browser }) => {
  await signUpHost(page.request);
  const room = await createRoomWith(page.request, [
    { block_type: 'LOBBY', title: 'Lobby' },
    { block_type: 'THIS_OR_THAT', title: 'Debate', config: { questions: [{ prompt: 'Tea or coffee?', a: 'Tea', b: 'Coffee' }], majority_rule: true } },
  ], 'Stage Room');
  await goLive(page.request, room);
  await page.goto(`/host/${room.id}`);
  await expect(page.getByText('Connected')).toBeVisible();

  const stage = await page.context().newPage(); // same browser as the cockpit, like a second window on the projector
  await stage.goto(`/stage/${room.id}`);
  await expect(stage.getByText(room.code, { exact: true })).toBeVisible();
  await expect(stage.getByText('0 people are here')).toBeVisible();

  const { context, page: guest } = await phone(browser);
  try {
    await joinAs(guest, room.code, 'Robin');
    await expect(stage.getByText('1 person is here')).toBeVisible();

    await page.getByRole('button', { name: 'Next: Debate' }).click();
    await expect(stage.getByRole('heading', { name: 'Tea or coffee?' })).toBeVisible();
    await guest.getByRole('button', { name: /^This/ }).click();
    await expect(stage.getByText('1 vote in')).toBeVisible();

    await page.getByRole('button', { name: 'Blackout' }).click();
    await expect(page.getByText('Stage blacked out')).toBeVisible();
    await expect(stage.getByRole('heading', { name: 'Tea or coffee?' })).toHaveCount(0);
    await expect(guest.getByText('Float on your back and enjoy the talk.', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Show Stage' }).click();
    await expect(stage.getByRole('heading', { name: 'Tea or coffee?' })).toBeVisible();
    await expect(guest.getByRole('button', { name: /^This/ })).toHaveAttribute('aria-pressed', 'true');

    await page.getByRole('button', { name: 'Reveal Results' }).click();
    await expect(stage.getByText('1 vote in')).toHaveCount(0); // the header drops "in" once results are out
    await expect(stage.getByText('1 vote', { exact: true }).first()).toBeVisible();

    await page.getByRole('button', { name: 'End Session' }).click();
    await expect(stage.getByText('That’s a wrap')).toBeVisible();
    await expect(guest.getByText('That’s a wrap.')).toBeVisible();
  } finally {
    await context.close();
  }
});
