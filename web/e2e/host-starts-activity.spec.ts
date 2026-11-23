import { expect, test } from '@playwright/test';
import { PASSWORD, createRoom, joinAs, phone, signUpHost } from './helpers';

test('a host logs in, goes live, starts the first activity, and a guest’s phone follows', async ({ page, browser, request }) => {
  const { email } = await signUpHost(request);
  const room = await createRoom(request); // draft; This or That is block 1
  await request.post('/api/auth/logout'); // the host now logs in like a person would

  await page.goto('/login');
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByRole('button', { name: 'Log In' }).click();
  await expect(page).toHaveURL(/\/portal/);

  await page.goto(`/host/${room.id}`);
  await expect(page.getByText('You’re not live yet, so nobody can hop in.')).toBeVisible();
  await expect(page.getByText('Connected')).toBeVisible(); // the cockpit's socket is up

  await page.getByRole('button', { name: 'Go Live' }).click();
  await expect(page.getByText('You’re not live yet')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'End Session' })).toBeVisible();

  // The phone joins a live room and sits on block 1.
  const { context, page: guest } = await phone(browser);
  try {
    await joinAs(guest, room.code, 'Robin');
    await expect(guest.getByRole('button', { name: /^This/ })).toBeVisible();

    // The cockpit sees the guest arrive (roster travels over the socket).
    await expect(page.getByText('Robin')).toBeVisible();

    // Block 1 is the activity itself: the host's on-stage card names it and offers the next step of the game.
    await expect(page.getByRole('heading', { name: room.blocks[0].title })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Reveal Results' })).toBeVisible();

    // The guest votes; the host reveals; both screens move to the reveal.
    await guest.getByRole('button', { name: /^This/ }).click();
    await expect(guest.getByText('Locked in.')).toBeVisible();
    await page.getByRole('button', { name: 'Reveal Results' }).click();
    await expect(page.getByRole('button', { name: 'Next Question' })).toBeVisible();
    await expect(guest.getByText(/majority|swam against|sat on the log|Dead heat/)).toBeVisible();

  } finally {
    await context.close();
  }
});
