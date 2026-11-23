import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

// Browser Sentry loads on the first error, not at page load (phones: ~120 kB). The SDK is mocked here.
const sentry = vi.hoisted(() => ({ init: vi.fn(), captureException: vi.fn(), loaded: vi.fn() }));

async function boot(dsn?: string) {
  vi.resetModules();
  vi.stubEnv('NEXT_PUBLIC_SENTRY_DSN', dsn ?? '');
  vi.doMock('@sentry/nextjs', () => { sentry.loaded(); return { init: sentry.init, captureException: sentry.captureException }; });
  await import('./instrumentation-client');
}
const settle = () => new Promise((r) => setTimeout(r, 0));
const fail = (error: unknown) => window.dispatchEvent(new ErrorEvent('error', { error, message: String(error) }));

// The test's own errors are meant to go unhandled by the page; keep vitest from reporting them as failures.
const swallow = (e: Event) => e.preventDefault();

beforeEach(() => {
  sentry.init.mockReset(); sentry.captureException.mockReset(); sentry.loaded.mockReset();
  window.addEventListener('error', swallow);
});
afterEach(() => { window.removeEventListener('error', swallow); vi.unstubAllEnvs(); vi.doUnmock('@sentry/nextjs'); });

describe('instrumentation-client', () => {
  it('without a DSN does nothing: no listeners, SDK never loaded', async () => {
    const add = vi.spyOn(window, 'addEventListener');
    await boot();
    fail(new Error('boom'));
    await settle();
    expect(add).not.toHaveBeenCalledWith('error', expect.anything());
    expect(sentry.loaded).not.toHaveBeenCalled();
  });

  it('with a DSN still does not load the SDK until something breaks', async () => {
    await boot('https://k@o0.ingest.sentry.io/1');
    await settle();
    expect(sentry.loaded).not.toHaveBeenCalled();
  });

  it('loads and starts the SDK on the first error and reports that error', async () => {
    await boot('https://k@o0.ingest.sentry.io/1');
    const error = new Error('boom');
    fail(error);
    await settle();
    expect(sentry.init).toHaveBeenCalledWith(expect.objectContaining({ dsn: 'https://k@o0.ingest.sentry.io/1', tracesSampleRate: 0 }));
    expect(sentry.captureException).toHaveBeenCalledWith(error);
  });

  it('reports an unhandled promise rejection too', async () => {
    await boot('https://k@o0.ingest.sentry.io/1');
    const reason = new Error('rejected');
    window.dispatchEvent(Object.assign(new Event('unhandledrejection'), { reason }));
    await settle();
    expect(sentry.captureException).toHaveBeenCalledWith(reason);
  });

  it('loads the SDK once for a burst of errors, and hands over to its own handlers afterwards', async () => {
    await boot('https://k@o0.ingest.sentry.io/1');
    fail(new Error('one'));
    fail(new Error('two'));
    await settle();
    expect(sentry.init).toHaveBeenCalledOnce();
    expect(sentry.captureException).toHaveBeenCalledTimes(2);
    fail(new Error('three')); // the SDK's own handler covers this one; ours is gone, so no double report
    await settle();
    expect(sentry.captureException).toHaveBeenCalledTimes(2);
  });
});
