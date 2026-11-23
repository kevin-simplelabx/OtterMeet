// Browser error tracking. NEXT_PUBLIC_SENTRY_DSN is inlined at build time; without it this file does nothing.
//
// The SDK is ~120 kB gzip, more than all of /join/:code's own code, and phones on venue Wi-Fi are the constrained
// device. So it is not loaded up front: the first uncaught error or unhandled rejection fetches it, starts it, and
// reports that error. Costs nothing until something breaks. Trade-off: no breadcrumbs from before the first error.
// Server-side tracking is separate (instrumentation.ts).
export {}; // a module, so its top-level names stay private

const dsn = process.env.NEXT_PUBLIC_SENTRY_DSN;

if (dsn) {
  type Sentry = typeof import('@sentry/nextjs');
  let loading: Promise<Sentry> | undefined;

  const onError = (e: ErrorEvent) => report(e.error ?? e.message);
  const onRejection = (e: PromiseRejectionEvent) => report(e.reason);

  const load = () => (loading ??= import('@sentry/nextjs').then((Sentry) => {
    // Once the SDK runs it installs its own handlers; ours would report every later error twice.
    window.removeEventListener('error', onError);
    window.removeEventListener('unhandledrejection', onRejection);
    Sentry.init({ dsn, environment: process.env.NEXT_PUBLIC_SENTRY_ENVIRONMENT, tracesSampleRate: 0 });
    return Sentry;
  }));
  const report = (error: unknown) => { void load().then((Sentry) => Sentry.captureException(error)).catch(() => {}); };

  window.addEventListener('error', onError);
  window.addEventListener('unhandledrejection', onRejection);
}
