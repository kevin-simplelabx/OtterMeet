'use client';
// The phone controllers load on demand. A phone opens /join/:code to type a nickname; the seven activity UIs
// (two files, ~25 kB raw) are not needed until the host starts one, and any given room uses only a few. The
// table picker and its dialog matter only to rooms with tables. Keeping them out of the route's first load is
// what holds the budget in scripts/bundle-size.mjs.
//
// React.lazy rather than next/dynamic: same result, ~1 kB less runtime. The page is client-only (it asks the
// API who you are before rendering anything), so there is no server markup to match. preloadPhones() fetches
// every chunk when the browser is idle after joining, so the first activity doesn't wait on the network at the
// moment it starts.
import { Suspense, lazy, type ComponentProps, type ComponentType } from 'react';

// eslint-disable-next-line @typescript-eslint/no-explicit-any
function onDemand<C extends ComponentType<any>>(load: () => Promise<{ default: C }>) {
  const Inner = lazy(load);
  return function OnDemand(props: ComponentProps<C>) {
    return <Suspense fallback={null}><Inner {...props} /></Suspense>;
  };
}

const party = () => import('./PartyPhones');
const game = () => import('./GamePhones');
const table = () => import('./TablePicker');

export const SpeedQuizPhone = onDemand(() => party().then((m) => ({ default: m.SpeedQuizPhone })));
export const SplitWordsPhone = onDemand(() => party().then((m) => ({ default: m.SplitWordsPhone })));
export const ImposterPhone = onDemand(() => party().then((m) => ({ default: m.ImposterPhone })));
export const ThisOrThatPhone = onDemand(() => game().then((m) => ({ default: m.ThisOrThatPhone })));
export const WordCloudPhone = onDemand(() => game().then((m) => ({ default: m.WordCloudPhone })));
export const FeedbackPhone = onDemand(() => game().then((m) => ({ default: m.FeedbackPhone })));
export const QnaPhone = onDemand(() => game().then((m) => ({ default: m.QnaPhone })));
export const FeedbackToast = onDemand(() => game().then((m) => ({ default: m.FeedbackToast })));
export const GroupPicker = onDemand(() => table().then((m) => ({ default: m.GroupPicker })));
export const TableDialog = onDemand(() => table().then((m) => ({ default: m.TableDialog })));

/** Fetch every chunk without rendering anything. Safe to call more than once. */
export function preloadPhones() {
  const run = () => { void party(); void game(); void table(); };
  if (typeof requestIdleCallback === 'function') requestIdleCallback(run, { timeout: 5000 });
  else setTimeout(run, 2000);
}
