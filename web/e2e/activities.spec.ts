import { expect, test, type Page } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from './helpers';

// One test per live activity (This or That is in host-starts-activity.spec.ts): the host drives the real cockpit,
// real phones answer over the socket, and both screens are checked at each step.
test.describe.configure({ timeout: 60_000 });

test('Word Cloud: words from two phones add up on the cockpit, and a rude word is refused', async ({ page, browser }) => {
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'WORD_CLOUD', title: 'Mood check' }], ['Ana', 'Ben']);
  try {
    await hostNext(page, 'Next: Mood check');
    for (const [p, word] of [[ana, 'Sunny'], [ben, 'sunny'], [ben, 'tired']] as const) {
      await p.getByLabel('Your word').fill(word);
      await p.getByRole('button', { name: 'Send' }).click();
      await expect(p.getByText(word.toLowerCase(), { exact: true })).toBeVisible(); // the phone's "You sent" chips
    }
    await expect(page.getByText(/Top words: sunny \(2\), tired \(1\)/)).toBeVisible();

    await ana.getByLabel('Your word').fill('sh1t');
    await ana.getByRole('button', { name: 'Send' }).click();
    await expect(ana.getByText('Let’s keep the river friendly. Try another word.')).toBeVisible();
  } finally {
    await close();
  }
});

test('Poll: a phone votes, changes its mind, and the cockpit counts the final choice', async ({ page, browser }) => {
  const { phones: [ana], close } = await liveRoomWithPhones(page, browser, [{
    block_type: 'WORD_CLOUD', title: 'Lunch poll', config: { mode: 'poll', prompt: 'What’s for lunch?', options: ['Pizza', 'Sushi'] },
  }], ['Ana']);
  try {
    await hostNext(page, 'Next: Lunch poll');
    await expect(ana.getByRole('heading', { name: 'What’s for lunch?' })).toBeVisible();
    await ana.getByRole('radio', { name: 'Pizza' }).click();
    await ana.getByRole('radio', { name: 'Sushi' }).click();
    await expect(ana.getByRole('radio', { name: 'Sushi' })).toHaveAttribute('aria-checked', 'true');
    await expect(ana.getByText('Got it. Watch the big screen.')).toBeVisible();

    const counts = page.getByRole('region', { name: 'On stage now' }).getByRole('listitem');
    await expect(counts.filter({ hasText: 'Sushi' })).toContainText('1');
    await expect(counts.filter({ hasText: 'Pizza' })).toContainText('0');
  } finally {
    await close();
  }
});

test('Speed Quiz: right and wrong answers are scored at the reveal and ranked on the leaderboard', async ({ page, browser }) => {
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{
    block_type: 'SPEED_QUIZ', title: 'Otter trivia',
    config: { questions: [{ prompt: 'What is a group of floating otters called?', options: ['A pod', 'A raft', 'A gaggle', 'A crew'], correct: 1, seconds: 20 }] },
  }], ['Ana', 'Ben']);
  try {
    await hostNext(page, 'Next: Otter trivia');
    await expect(ana.getByRole('timer')).toBeVisible();
    await ana.getByRole('button', { name: /A raft$/ }).click();
    await ben.getByRole('button', { name: /A gaggle$/ }).click();
    await expect(ana.getByText('Locked in.')).toBeVisible();
    await expect(page.getByText(/2 answered/)).toBeVisible();
    await expect(page.getByText('(hidden from the room)')).toBeVisible();

    await hostNext(page, 'Reveal Answer');
    await expect(ana.getByRole('heading', { name: /^Right on\. \+\d+$/ })).toBeVisible();
    await expect(ben.getByRole('heading', { name: 'Not this time.' })).toBeVisible();
    await expect(ben.getByText(/The answer was .* A raft\./)).toBeVisible();

    await hostNext(page, 'Show Leaderboard');
    await expect(ana.getByRole('heading', { name: 'You’re #1 of 2' })).toBeVisible();
    await expect(ana.getByText(/^[1-9][\d,]* points$/).first()).toBeVisible();
  } finally {
    await close();
  }
});

test('Split Words: a pair swaps PINs to match, then follows the host into quads and tribes', async ({ page, browser }) => {
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'SPLIT_WORDS', title: 'Find your half' }], ['Ana', 'Ben']);
  try {
    await hostNext(page, 'Next: Find your half');
    const pinOf = async (p: Page) => (await p.getByText(/Your PIN:/).innerText()).match(/\d{4}/)![0];
    const [anaPin, benPin] = [await pinOf(ana), await pinOf(ben)];

    for (const [p, theirPin] of [[ana, benPin], [ben, anaPin]] as const) {
      await p.getByLabel('Your other half’s PIN').fill(theirPin);
      await p.getByRole('button', { name: 'Match' }).click();
    }
    await expect(ana.getByText('Matched', { exact: true })).toBeVisible();
    await expect(ben.getByText('Matched', { exact: true })).toBeVisible();
    await expect(ana.getByText(/You found .*Ben/)).toBeVisible();

    await hostNext(page, 'Merge Into Quads');
    await expect(ana.getByText(/^Split Words · /)).toBeVisible();
    await expect(ana.getByText('Your word')).toHaveCount(0);

    await hostNext(page, 'Gather Tribes');
    await expect(ana.getByText('Split Words · your tribe')).toBeVisible();
    await expect(ben.getByText('Gather everyone holding:')).toBeVisible();
  } finally {
    await close();
  }
});

test('Imposter: a table of three gets secret cards, catches the imposter, who then steals it back with the word', async ({ page, browser }) => {
  const { phones, close } = await liveRoomWithPhones(page, browser, [{
    block_type: 'IMPOSTER', title: 'Who’s faking', config: { pack: 'pack1', mode: 'blank', rounds: 1 },
  }], ['Ana', 'Ben', 'Cy']);
  try {
    await hostNext(page, 'Next: Who’s faking');

    // Press and hold the card: only then does it show the word (or "You're the imposter").
    const peek = async (p: Page) => {
      const card = p.getByRole('button', { name: 'Press and hold to see your secret card' });
      await card.dispatchEvent('pointerdown');
      await expect(card).not.toContainText('Press and hold to peek');
      const text = (await card.textContent()) ?? '';
      await card.dispatchEvent('pointerup');
      await expect(card).toContainText('Press and hold to peek');
      return text;
    };
    const cards = [];
    for (const p of phones) cards.push(await peek(p));
    const imposterAt = cards.findIndex((c) => c.includes('You’re the imposter'));
    expect(imposterAt, `cards: ${JSON.stringify(cards)}`).toBeGreaterThanOrEqual(0);
    const imposter = phones[imposterAt];
    const crew = phones.filter((_, i) => i !== imposterAt);
    const word = cards[(imposterAt + 1) % 3].split('Your secret word')[1].trim();
    expect(cards.filter((c) => c === `Your secret word${word}`)).toHaveLength(2); // both crew members hold the same word
    const imposterName = ['Ana', 'Ben', 'Cy'][imposterAt];

    await hostNext(page, 'Start the Vote');
    for (const p of crew) await p.getByRole('button', { name: new RegExp(imposterName) }).click();
    await imposter.getByRole('button').filter({ hasText: 'clue #' }).first().click();
    await expect(page.getByText(/3 votes in/)).toBeVisible();

    await hostNext(page, 'Reveal Imposters');
    for (const p of crew) await expect(p.getByRole('heading', { name: 'Your table sniffed them out. +200' })).toBeVisible();
    await expect(imposter.getByRole('heading', { name: 'Busted. One last splash.' })).toBeVisible();

    await imposter.getByLabel('Your guess').fill(word);
    await imposter.getByRole('button', { name: 'Guess' }).click();
    await expect(imposter.getByRole('heading', { name: 'Caught, but you stole it back. +300' })).toBeVisible();
  } finally {
    await close();
  }
});

test('Q&A: a question waits for the host’s approval, then the room sees and upvotes it', async ({ page, browser }) => {
  const question = 'When do we get the new office?';
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'QNA', title: 'Town hall' }], ['Ana', 'Ben']);
  try {
    await hostNext(page, 'Next: Town hall');
    await ana.getByLabel('Ask the speakers').fill(question);
    await ana.getByRole('button', { name: 'Ask', exact: true }).click();
    await expect(ana.getByText('Sent. Your question is swimming over to the host.')).toBeVisible();
    await expect(ben.getByText(question)).toHaveCount(0); // not public until approved

    await page.getByRole('button', { name: /Q&A Queue \(1\)/ }).click();
    const drawer = page.getByRole('complementary', { name: 'Q&A moderation' });
    await expect(drawer.getByText(question)).toBeVisible();
    await drawer.getByRole('button', { name: 'Approve' }).click();

    const upvote = ben.getByRole('button', { name: `Upvote: ${question}` });
    await expect(upvote).toBeVisible();
    await upvote.click();
    await expect(upvote).toHaveAttribute('aria-pressed', 'true');
    await expect(upvote).toContainText('1');
    await expect(ana.getByRole('button', { name: `Upvote: ${question}` })).toContainText('1');
  } finally {
    await close();
  }
});

test('Feedback: a private survey answer reaches only the host’s results', async ({ page, browser }) => {
  const { phones: [ana], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'FEEDBACK', title: 'Wrap survey' }], ['Ana']);
  try {
    await hostNext(page, 'Next: Wrap survey');
    await expect(ana.getByRole('button', { name: 'Send Feedback' })).toBeDisabled();
    await ana.getByRole('button', { name: '5 out of 5' }).click();
    await ana.getByRole('button', { name: 'The games' }).click();
    await ana.getByLabel('One thing we should change next time?').fill('More snacks');
    await ana.getByRole('button', { name: 'Send Feedback' }).click();
    await expect(ana.getByRole('heading', { name: 'Thank you, that helps a lot.' })).toBeVisible();

    await expect(page.getByText('1 response · only you can see them')).toBeVisible();
    await page.getByRole('button', { name: 'See Results' }).click();
    await expect(page.getByText(/5 \/ 5 average/)).toBeVisible();
    await expect(page.getByText(/The games 1/)).toBeVisible();
    await expect(page.getByText('More snacks')).toBeVisible();
  } finally {
    await close();
  }
});
