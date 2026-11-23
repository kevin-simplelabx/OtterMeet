import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { participant, stageState } from '@/test/fixtures';

// The join page is the phone: ask the API who you are, show the form only on a definite "not found", join,
// then hand over to the live room. The API and the socket are mocked; the components are real.
const mocks = vi.hoisted(() => ({
  api: vi.fn(),
  live: vi.fn(),
  perform: vi.fn(),
}));

vi.mock('next/navigation', () => ({ useParams: () => ({ code: 'abcd' }) }));
vi.mock('@/lib/api', async (orig) => ({ ...(await orig<typeof import('@/lib/api')>()), api: mocks.api }));
vi.mock('@/lib/live', () => ({ useLiveRoom: mocks.live }));
vi.mock('@/lib/haptics', () => ({ triggerHaptic: vi.fn() }));
// The shower is a canvas animation (jsdom has no canvas or matchMedia); the page only needs its ref handle.
vi.mock('@/components/stage/EmojiShower', async () => {
  const { forwardRef, useImperativeHandle } = await import('react');
  return { EmojiShower: forwardRef((_: object, ref) => { useImperativeHandle(ref, () => ({ burst: () => {} })); return null; }) };
});

import { ApiError } from '@/lib/api';
import JoinRoom from './page';

const AVATARS = ['🦦', '🐙', '🐳'];
const notFound = () => new ApiError('Room not found', 404);

/** Route table for the mocked API: path (and method) → resolver. */
function routes(table: Record<string, () => unknown>) {
  mocks.api.mockImplementation(async (path: string, opts?: { method?: string }) => {
    const key = `${opts?.method ?? 'GET'} ${path}`;
    if (!(key in table)) throw new Error(`unexpected request ${key}`);
    const v = table[key]();
    if (v instanceof Error) throw v;
    return v;
  });
}

const joinPayload = (room = stageState({ status: 'LIVE' }), groups: { code: string; name: string }[] = []) => ({ room, avatars: AVATARS, groups });

beforeEach(() => {
  mocks.live.mockReset();
  mocks.live.mockReturnValue({ state: stageState(), connected: true, perform: mocks.perform, mine: null, qna: null, upvoted: [] });
  mocks.perform.mockReset();
});
afterEach(() => { vi.useRealTimers(); });

describe('first visit', () => {
  it('shows the join form for a room the phone has no cookie for', async () => {
    routes({ 'GET /join/ABCD/me': notFound, 'GET /join/ABCD': () => joinPayload() });
    render(<JoinRoom />);
    expect(screen.getByText('Looking for room ABCD…')).toBeTruthy();
    expect(await screen.findByRole('heading', { name: 'Friday All-Hands' })).toBeTruthy();
    expect(screen.getByLabelText('Your nickname')).toBeTruthy();
    expect(screen.getAllByRole('button', { name: /^Avatar / })).toHaveLength(AVATARS.length);
  });

  it('upper-cases the code from the URL', async () => {
    routes({ 'GET /join/ABCD/me': notFound, 'GET /join/ABCD': () => joinPayload() });
    render(<JoinRoom />);
    await screen.findByText('Room ABCD');
    expect(mocks.api).toHaveBeenCalledWith('/join/ABCD/me');
  });

  it('says so when the room does not exist', async () => {
    routes({ 'GET /join/ABCD/me': notFound, 'GET /join/ABCD': notFound });
    render(<JoinRoom />);
    expect(await screen.findByText('We can’t find room ABCD.')).toBeTruthy();
    expect(screen.getByRole('link', { name: /Try Another Code/ }).getAttribute('href')).toBe('/join');
  });

  it('warns that the room is not open yet but still lets people type a name', async () => {
    routes({ 'GET /join/ABCD/me': notFound, 'GET /join/ABCD': () => joinPayload(stageState({ status: 'DRAFT' })) });
    render(<JoinRoom />);
    expect((await screen.findByRole('alert')).textContent).toMatch(/isn’t open yet/);
  });
});

describe('joining', () => {
  async function formReady(groups: { code: string; name: string }[] = []) {
    routes({
      'GET /join/ABCD/me': notFound,
      'GET /join/ABCD': () => joinPayload(stageState(), groups),
      'POST /join/ABCD': () => ({ participant: participant({ nickname: 'Robin' }) }),
    });
    render(<JoinRoom />);
    await screen.findByLabelText('Your nickname');
  }
  const joinButton = () => screen.getByRole('button', { name: 'Join Room' }) as HTMLButtonElement;

  it('keeps Join disabled until there is a nickname', async () => {
    await formReady();
    expect(joinButton().disabled).toBe(true);
    fireEvent.change(screen.getByLabelText('Your nickname'), { target: { value: '   ' } });
    expect(joinButton().disabled).toBe(true);
    fireEvent.change(screen.getByLabelText('Your nickname'), { target: { value: 'Robin' } });
    expect(joinButton().disabled).toBe(false);
  });

  it('posts the nickname and the chosen avatar, then enters the room', async () => {
    await formReady();
    fireEvent.change(screen.getByLabelText('Your nickname'), { target: { value: 'Robin' } });
    fireEvent.click(screen.getByRole('button', { name: 'Avatar 🐙' }));
    fireEvent.click(joinButton());
    await screen.findByText('You’re in the raft. We’ll start soon.');
    expect(mocks.api).toHaveBeenCalledWith('/join/ABCD', { method: 'POST', body: { nickname: 'Robin', avatar: '🐙', group: null } });
    expect(screen.queryByLabelText('Your nickname')).toBeNull();
    expect(screen.getByText('Robin')).toBeTruthy();
    expect(mocks.live).toHaveBeenCalledWith('ABCD', expect.objectContaining({ role: 'participant' }));
  });

  it('shows the server’s reason and lets the person try again when joining fails', async () => {
    routes({
      'GET /join/ABCD/me': notFound,
      'GET /join/ABCD': () => joinPayload(),
      'POST /join/ABCD': () => new ApiError('That nickname is taken.', 422),
    });
    render(<JoinRoom />);
    fireEvent.change(await screen.findByLabelText('Your nickname'), { target: { value: 'Robin' } });
    fireEvent.click(joinButton());
    expect((await screen.findByRole('alert')).textContent).toBe('That nickname is taken.');
    expect(joinButton().disabled).toBe(false);
  });

  it('offers tables when the room has them and sends the pick', async () => {
    await formReady([{ code: '1', name: 'Table One' }, { code: '2', name: 'Table Two' }]);
    fireEvent.click(await screen.findByRole('button', { name: /Table Two/ }));
    fireEvent.change(screen.getByLabelText('Your nickname'), { target: { value: 'Robin' } });
    fireEvent.click(joinButton());
    await screen.findByText('You’re in the raft. We’ll start soon.');
    expect(mocks.api).toHaveBeenCalledWith('/join/ABCD', { method: 'POST', body: expect.objectContaining({ group: '2' }) });
  });

  it('does not show a table picker for rooms without tables', async () => {
    await formReady([]);
    expect(screen.queryByRole('button', { name: 'Not sure yet' })).toBeNull();
  });
});

describe('coming back', () => {
  it('goes straight into the room when the cookie still knows this phone', async () => {
    routes({ 'GET /join/ABCD/me': () => ({ participant: participant({ nickname: 'Sam K.' }), room: stageState(), groups: [] }) });
    render(<JoinRoom />);
    await screen.findByText('You’re in the raft. We’ll start soon.');
    expect(screen.getByText('Sam K.')).toBeTruthy();
    expect(screen.queryByLabelText('Your nickname')).toBeNull();
  });

  it('keeps asking through a network blip instead of showing the form (so the phone keeps its identity)', async () => {
    vi.useFakeTimers();
    let calls = 0;
    routes({
      'GET /join/ABCD/me': () => (++calls < 3 ? new Error('Failed to fetch') : { participant: participant(), room: stageState(), groups: [] }),
    });
    render(<JoinRoom />);
    await act(async () => { await vi.advanceTimersByTimeAsync(0); });
    expect(screen.getByText('Looking for room ABCD…')).toBeTruthy();
    await act(async () => { await vi.advanceTimersByTimeAsync(2000); });
    expect(screen.getByText('Looking for room ABCD…')).toBeTruthy();
    await act(async () => { await vi.advanceTimersByTimeAsync(2000); });
    expect(screen.getByText('You’re in the raft. We’ll start soon.')).toBeTruthy();
    expect(calls).toBe(3);
  });

  it('retries a failing join lookup rather than reporting the room missing', async () => {
    vi.useFakeTimers();
    let lookups = 0;
    routes({
      'GET /join/ABCD/me': notFound,
      'GET /join/ABCD': () => (++lookups < 2 ? new ApiError('Bad gateway', 502) : joinPayload()),
    });
    render(<JoinRoom />);
    await act(async () => { await vi.advanceTimersByTimeAsync(0); });
    expect(screen.queryByText(/We can’t find room/)).toBeNull();
    await act(async () => { await vi.advanceTimersByTimeAsync(2000); });
    expect(screen.getByLabelText('Your nickname')).toBeTruthy();
  });

  it('stops polling when the page goes away', async () => {
    vi.useFakeTimers();
    routes({ 'GET /join/ABCD/me': () => new Error('offline') });
    const { unmount } = render(<JoinRoom />);
    await act(async () => { await vi.advanceTimersByTimeAsync(0); });
    const before = mocks.api.mock.calls.length;
    unmount();
    await act(async () => { await vi.advanceTimersByTimeAsync(10_000); });
    expect(mocks.api.mock.calls.length).toBe(before);
  });
});

describe('in the room', () => {
  async function joined(live: Record<string, unknown>) {
    mocks.live.mockReturnValue({ connected: true, perform: mocks.perform, mine: null, qna: null, upvoted: [], ...live });
    routes({ 'GET /join/ABCD/me': () => ({ participant: participant(), room: stageState(), groups: [] }) });
    render(<JoinRoom />);
  }

  it('shows a reconnecting notice while the socket is down', async () => {
    await joined({ state: stageState(), connected: false });
    expect((await screen.findByRole('status')).textContent).toBe('Paddling back online…');
  });

  it('shows the closing screen when the session is over', async () => {
    await joined({ state: stageState({ status: 'COMPLETED' }) });
    expect(await screen.findByText('That’s a wrap.')).toBeTruthy();
  });

  it('loads the activity screen on demand and sends answers with the block id', async () => {
    const block = { id: 'blk-7', block_type: 'THIS_OR_THAT' as const, title: 'Pick', duration_sec: 0 };
    await joined({
      state: stageState({ block, activity: { kind: 'THIS_OR_THAT', index: 0, total: 2, prompt: 'Coffee or tea?', a: 'Coffee', b: 'Tea', revealed: false, majority_rule: false } }),
    });
    const coffee = await screen.findByRole('button', { name: /Coffee/ });
    fireEvent.click(coffee);
    expect(mocks.perform).toHaveBeenCalledWith('respond', { block_id: 'blk-7', choice: 'A' });
  });

  it('ignores a stale answer that belongs to another block', async () => {
    const block = { id: 'blk-7', block_type: 'THIS_OR_THAT' as const, title: 'Pick', duration_sec: 0 };
    await joined({
      state: stageState({ block, activity: { kind: 'THIS_OR_THAT', index: 0, total: 2, prompt: 'Q', a: 'Coffee', b: 'Tea', revealed: false, majority_rule: false } }),
      mine: { block_id: 'old-block', answers: { q0: 'B' }, score: 0 },
    });
    const tea = await screen.findByRole('button', { name: /Tea/ });
    await waitFor(() => expect(tea.getAttribute('aria-pressed')).toBe('false'));
  });

  it('hides the activity during a blackout', async () => {
    const block = { id: 'b', block_type: 'THIS_OR_THAT' as const, title: 'Pick', duration_sec: 0 };
    await joined({
      state: stageState({ block, blackout: true, activity: { kind: 'THIS_OR_THAT', index: 0, total: 1, prompt: 'Q', a: 'Coffee', b: 'Tea', revealed: false, majority_rule: false } }),
    });
    expect(await screen.findByText(/Float on your back/)).toBeTruthy();
    expect(screen.queryByRole('button', { name: /Coffee/ })).toBeNull();
  });

  it('throttles reactions to six a second and sends the emoji', async () => {
    let now = 1000;
    vi.spyOn(performance, 'now').mockImplementation(() => now);
    await joined({ state: stageState() });
    const fire = await screen.findByRole('button', { name: 'React 🔥' });
    fireEvent.click(fire);
    now += 50; fireEvent.click(fire); // 50 ms later: inside the 1/6 s window, dropped
    now += 250; fireEvent.click(fire); // 300 ms after the first: allowed
    const sent = mocks.perform.mock.calls.filter(([a]) => a === 'send_reaction');
    expect(sent).toHaveLength(2);
    expect(sent[0][1]).toEqual({ emoji: '🔥' });
  });
});
