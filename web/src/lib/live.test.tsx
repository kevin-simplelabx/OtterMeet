import { act, renderHook } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { stageState } from '@/test/fixtures';
import type { Tally } from './types';

// A stand-in for Action Cable: tests drive the same callbacks the real subscription would (connected,
// disconnected, received). Reconnection itself is the library's job; what we own is what the hook does with
// the connection state and with the messages that arrive after a reconnect.
type Mixin = { connected(): void; disconnected(): void; rejected(): void; received(msg: unknown): void };
const cable = vi.hoisted(() => ({
  consumers: [] as { url: string; sub: { mixin: Mixin; params: Record<string, unknown>; perform: ReturnType<typeof vi.fn>; unsubscribe: ReturnType<typeof vi.fn> }; disconnect: ReturnType<typeof vi.fn> }[],
}));

vi.mock('@rails/actioncable', () => ({
  createConsumer: (url: string) => {
    const consumer = {
      url,
      disconnect: vi.fn(),
      sub: undefined as unknown as (typeof cable.consumers)[number]['sub'],
      subscriptions: {
        create: (params: Record<string, unknown>, mixin: Mixin) => {
          consumer.sub = { mixin, params, perform: vi.fn(), unsubscribe: vi.fn() };
          return consumer.sub;
        },
      },
    };
    cable.consumers.push(consumer);
    return consumer;
  },
}));

import { useLiveRoom, useStageHint } from './live';

const last = () => cable.consumers[cable.consumers.length - 1];
const receive = (msg: Record<string, unknown>) => act(() => last().sub.mixin.received(msg));

beforeEach(() => { cable.consumers.length = 0; });

describe('useLiveRoom connection', () => {
  it('does nothing without a room code', () => {
    renderHook(() => useLiveRoom(undefined, { role: 'host' }));
    expect(cable.consumers).toHaveLength(0);
  });

  it('puts the room code on a phone socket URL, and nothing on host or stage URLs', () => {
    renderHook(() => useLiveRoom('AB CD', { role: 'participant' }));
    expect(last().url).toBe('/cable?room=AB%20CD');
    renderHook(() => useLiveRoom('ABCD', { role: 'host' }));
    expect(last().url).toBe('/cable');
    renderHook(() => useLiveRoom('ABCD', { role: 'stage' }));
    expect(last().url).toBe('/cable');
  });

  it('subscribes to the room with its role', () => {
    renderHook(() => useLiveRoom('ABCD', { role: 'stage' }));
    expect(last().sub.params).toEqual({ channel: 'LiveSessionChannel', room_code: 'ABCD', role: 'stage' });
  });

  it('follows the connection: up, dropped, back up, rejected', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'participant' }));
    expect(result.current.connected).toBe(false);
    act(() => last().sub.mixin.connected());
    expect(result.current.connected).toBe(true);
    act(() => last().sub.mixin.disconnected());
    expect(result.current.connected).toBe(false);
    act(() => last().sub.mixin.connected());
    expect(result.current.connected).toBe(true);
    act(() => last().sub.mixin.rejected());
    expect(result.current.connected).toBe(false);
  });

  it('keeps the same subscription across re-renders and tears it down on unmount', () => {
    const { rerender, unmount } = renderHook(() => useLiveRoom('ABCD', { role: 'host' }));
    rerender();
    expect(cable.consumers).toHaveLength(1);
    const { sub, disconnect } = last();
    unmount();
    expect(sub.unsubscribe).toHaveBeenCalledOnce();
    expect(disconnect).toHaveBeenCalledOnce();
  });

  it('moves to a new socket when the room changes and drops the old one', () => {
    const { rerender } = renderHook(({ code }) => useLiveRoom(code, { role: 'participant' }), { initialProps: { code: 'AAAA' } });
    const first = last();
    rerender({ code: 'BBBB' });
    expect(cable.consumers).toHaveLength(2);
    expect(first.sub.unsubscribe).toHaveBeenCalled();
    expect(first.disconnect).toHaveBeenCalled();
    expect(last().url).toBe('/cable?room=BBBB');
  });

  it('performs actions on the live subscription, and quietly ignores them before one exists', () => {
    const { result, rerender } = renderHook(({ code }: { code?: string }) => useLiveRoom(code, { role: 'participant' }), { initialProps: { code: undefined as string | undefined } });
    expect(() => result.current.perform('send_reaction', { emoji: '🔥' })).not.toThrow();
    rerender({ code: 'ABCD' });
    result.current.perform('send_reaction', { emoji: '🔥' });
    result.current.perform('go_next');
    expect(last().sub.perform).toHaveBeenNthCalledWith(1, 'send_reaction', { emoji: '🔥' });
    expect(last().sub.perform).toHaveBeenNthCalledWith(2, 'go_next', {});
  });
});

describe('useLiveRoom state after (re)connecting', () => {
  it('takes the first STATE and any newer or equal one', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'participant' }));
    receive({ event: 'STATE', ...stageState({ rev: 5, title: 'Five' }) });
    expect(result.current.state?.title).toBe('Five');
    receive({ event: 'STATE', ...stageState({ rev: 6, title: 'Six' }) });
    expect(result.current.state?.title).toBe('Six');
    receive({ event: 'STATE', ...stageState({ rev: 6, title: 'Six again' }) });
    expect(result.current.state?.title).toBe('Six again');
  });

  it('ignores a stale STATE that arrives late, e.g. replayed after a reconnect', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'participant' }));
    receive({ event: 'STATE', ...stageState({ rev: 9, title: 'Nine' }) });
    act(() => last().sub.mixin.disconnected());
    act(() => last().sub.mixin.connected());
    receive({ event: 'STATE', ...stageState({ rev: 7, title: 'Seven' }) });
    expect(result.current.state?.title).toBe('Nine');
  });

  it('catches up from the server STATE after a reconnect', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'participant' }));
    receive({ event: 'STATE', ...stageState({ rev: 3, step: 0 }) });
    act(() => last().sub.mixin.disconnected());
    act(() => last().sub.mixin.connected());
    receive({ event: 'STATE', ...stageState({ rev: 8, step: 4 }) });
    expect(result.current.state).toMatchObject({ rev: 8, step: 4 });
  });

  it('starts from the server-rendered initial state, and a newer initial replaces it but an older one does not', () => {
    const { result, rerender } = renderHook(({ initial }) => useLiveRoom('ABCD', { role: 'participant', initial }), {
      initialProps: { initial: stageState({ rev: 4, title: 'Initial' }) },
    });
    expect(result.current.state?.title).toBe('Initial');
    rerender({ initial: stageState({ rev: 2, title: 'Old' }) });
    expect(result.current.state?.title).toBe('Initial');
    rerender({ initial: stageState({ rev: 5, title: 'Newer' }) });
    expect(result.current.state?.title).toBe('Newer');
  });

  it('shows a tally only while its block is the one on screen', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'host' }));
    receive({ event: 'STATE', ...stageState({ rev: 1, block: { id: 'b1', block_type: 'LOBBY', title: 'x', duration_sec: 0 } }) });
    receive({ event: 'TALLY', block_id: 'b1', total: 3 } satisfies Partial<Tally> & { event: string });
    expect(result.current.tally).toMatchObject({ block_id: 'b1' });
    receive({ event: 'STATE', ...stageState({ rev: 2, block: { id: 'b2', block_type: 'LOBBY', title: 'y', duration_sec: 0 } }) });
    expect(result.current.tally).toBeNull();
  });
});

describe('useLiveRoom messages', () => {
  it('stores roster, mine, and the Q&A feed with this phone’s upvotes', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'participant' }));
    receive({ event: 'ROSTER', count: 2 });
    receive({ event: 'MINE', block_id: 'b1' });
    receive({ event: 'QNA_FEED', questions: [], upvoted: ['q1'] });
    receive({ event: 'QNA_QUEUE', questions: [{ id: 'q9' }] });
    expect(result.current.roster).toMatchObject({ count: 2 });
    expect(result.current.mine).toMatchObject({ block_id: 'b1' });
    expect(result.current.upvoted).toEqual(['q1']);
    expect(result.current.qnaQueue).toEqual([{ id: 'q9' }]);
  });

  it('routes bursts and crowd to their handlers, and everything else to onEvent', () => {
    const onBurst = vi.fn(); const onCrowd = vi.fn(); const onEvent = vi.fn();
    renderHook(() => useLiveRoom('ABCD', { role: 'stage', onBurst, onCrowd, onEvent }));
    receive({ event: 'EMOJI_BURST', particles: [{ emoji: '🔥' }] });
    receive({ event: 'CROWD', count: 4, avatars: [] });
    receive({ event: 'ERROR', message: 'Slow down' });
    receive({ event: 'QNA_UPVOTED', upvoted: ['q2'] });
    expect(onBurst).toHaveBeenCalledWith([{ emoji: '🔥' }]);
    expect(onCrowd).toHaveBeenCalledWith({ event: 'CROWD', count: 4, avatars: [] });
    expect(onEvent).toHaveBeenCalledWith({ event: 'ERROR', message: 'Slow down' });
    expect(onEvent).toHaveBeenCalledWith({ event: 'QNA_UPVOTED', upvoted: ['q2'] });
  });

  it('calls the latest handler without resubscribing when a callback changes', () => {
    const first = vi.fn(); const second = vi.fn();
    const { rerender } = renderHook(({ onEvent }) => useLiveRoom('ABCD', { role: 'host', onEvent }), { initialProps: { onEvent: first } });
    rerender({ onEvent: second });
    receive({ event: 'ERROR', message: 'x' });
    expect(cable.consumers).toHaveLength(1);
    expect(first).not.toHaveBeenCalled();
    expect(second).toHaveBeenCalledOnce();
  });
});

describe('stage window local sync', () => {
  class FakeChannel {
    static all: FakeChannel[] = [];
    onmessage: ((e: MessageEvent) => void) | null = null;
    closed = false;
    posted: unknown[] = [];
    constructor(public name: string) { FakeChannel.all.push(this); }
    postMessage(m: unknown) { this.posted.push(m); }
    close() { this.closed = true; }
  }
  beforeEach(() => { FakeChannel.all = []; vi.stubGlobal('BroadcastChannel', FakeChannel); });

  it('shows the cockpit’s hint right away but keeps the server’s revision', () => {
    const { result } = renderHook(() => useLiveRoom('ABCD', { role: 'stage' }));
    receive({ event: 'STATE', ...stageState({ rev: 12, title: 'Server' }) });
    const channel = FakeChannel.all.find((c) => c.name === 'ottermeet:ABCD')!;
    act(() => channel.onmessage?.({ data: { type: 'HINT', state: stageState({ rev: 1, title: 'Hint' }) } } as MessageEvent));
    expect(result.current.state).toMatchObject({ title: 'Hint', rev: 12 });
  });

  it('phones and the cockpit never listen for hints, and the listener is closed on unmount', () => {
    renderHook(() => useLiveRoom('ABCD', { role: 'participant' }));
    expect(FakeChannel.all).toHaveLength(0);
    const { unmount } = renderHook(() => useLiveRoom('ABCD', { role: 'stage' }));
    unmount();
    expect(FakeChannel.all[0].closed).toBe(true);
  });

  it('useStageHint posts the state to the room’s channel', () => {
    const { result } = renderHook(() => useStageHint('ABCD'));
    const s = stageState({ rev: 2 });
    result.current(s);
    expect(FakeChannel.all[0].posted).toEqual([{ type: 'HINT', state: s }]);
  });
});
