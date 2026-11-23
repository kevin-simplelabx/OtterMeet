'use client';
// Table picking on the phone, split from the join page so rooms without tables never download it (see lazy.tsx).
import { Dialog } from '@/components/Dialog';
import { GroupPicker } from '@/components/GroupsEditor';
import type { Group } from '@/lib/types';

export { GroupPicker };

export function TableDialog({ groups, value, onChange, onClose }: {
  groups: Group[]; value: string | null; onChange: (code: string | null) => void; onClose: () => void;
}) {
  return (
    <Dialog title="Change your table" size="sm" onClose={onClose}>
      <GroupPicker groups={groups} value={value} onChange={onChange} />
      <p className="body-sm m-0 text-ink-muted">Games that play in groups use your new table from their next round.</p>
    </Dialog>
  );
}
