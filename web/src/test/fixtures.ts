import type { Participant, StageState } from '@/lib/types';

export function stageState(over: Partial<StageState> = {}): StageState {
  return {
    code: 'ABCD', title: 'Friday All-Hands', status: 'LIVE', rev: 1, blackout: false,
    block_index: 0, block_count: 3, block: { id: 'b1', block_type: 'LOBBY', title: 'Lobby', duration_sec: 0 },
    step: 0, step_count: 1, activity: null, allow_emoji_shower: true, ...over,
  };
}

export function participant(over: Partial<Participant> = {}): Participant {
  return { id: 'p1', nickname: 'Sam K.', avatar: '🦦', total_score: 0, is_connected: true, group: null, ...over };
}
