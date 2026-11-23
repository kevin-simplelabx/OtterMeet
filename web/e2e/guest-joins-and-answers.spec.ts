import { expect, test } from '@playwright/test';
import { createRoom, goLive, phone, signUpHost } from './helpers';

test('a guest joins from their phone, answers, and keeps their answer after a reload', async ({ browser, request }) => {
  // Host side, through the API: a live room whose first block is This or That.
  await signUpHost(request);
  const room = await createRoom(request);
  await goLive(request, room);

  const { context, page } = await phone(browser);
  try {
    await page.goto(`/join/${room.code.toLowerCase()}`); // codes are shown upper-case but typed any way
    await expect(page.getByRole('heading', { name: room.title })).toBeVisible();

    await page.getByLabel('Your nickname').fill('Robin');
    await page.getByRole('button', { name: 'Avatar 🐙' }).click();
    await page.getByRole('button', { name: 'Join Room' }).click();

    // In the room: the This or That question is on the phone, and the header shows who we are.
    const sideA = page.getByRole('button', { name: /^This/ });
    await expect(sideA).toBeVisible();
    await expect(page.getByText('Pick a riverbank.')).toBeVisible();
    await expect(page.getByText('Robin')).toBeVisible();

    await sideA.click();
    await expect(page.getByText('Locked in. You can switch sides until the reveal.')).toBeVisible();
    await expect(sideA).toHaveAttribute('aria-pressed', 'true');

    // The room cookie lives on the phone and the answer on the server: a reload lands back in the same seat.
    await page.reload();
    await expect(page.getByText('Robin')).toBeVisible();
    await expect(page.getByLabel('Your nickname')).toHaveCount(0);
    await expect(page.getByRole('button', { name: /^This/ })).toHaveAttribute('aria-pressed', 'true');
  } finally {
    await context.close();
  }
});

test('a guest sees a clear message for a room that does not exist', async ({ browser }) => {
  const { context, page } = await phone(browser);
  try {
    await page.goto('/join/ZZZZ');
    await expect(page.getByText('We can’t find room ZZZZ.')).toBeVisible();
  } finally {
    await context.close();
  }
});

test('a draft room turns the guest away politely, and lets them in once the host goes live', async ({ browser, request }) => {
  await signUpHost(request);
  const room = await createRoom(request); // left as a draft
  const { context, page } = await phone(browser);
  try {
    await page.goto(`/join/${room.code}`);
    await expect(page.getByText('The river isn’t open yet. Hang tight and try again')).toBeVisible();
    await page.getByLabel('Your nickname').fill('Early Bird');
    await page.getByRole('button', { name: 'Join Room' }).click();
    await expect(page.getByText('Hang tight until your host says go.')).toBeVisible();
    await expect(page.getByLabel('Your nickname')).toHaveValue('Early Bird'); // nothing typed is lost

    await goLive(request, room);
    await page.getByRole('button', { name: 'Join Room' }).click();
    await expect(page.getByRole('button', { name: /^This/ })).toBeVisible();
  } finally {
    await context.close();
  }
});
