import type { Group } from './types';

/** "Table 4" style label for a group code; null when the person hasn't picked one. */
export const groupLabel = (groups: Group[], code: string | null | undefined) =>
  code ? groups.find((g) => g.code === code)?.name ?? `Table ${code}` : null;
