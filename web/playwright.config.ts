import { defineConfig, devices } from '@playwright/test';

// End-to-end flows against the real stack: Rails (dev env, real Redis-backed Action Cable) + the production
// Next.js build. Its own ports, database and Redis db keep it away from `rails s` / `next dev` on this machine.
//   npm run e2e          (needs Postgres and Redis running locally; CI starts both as services)
const WEB = 4310;
const API = 4311;
const DATABASE_URL = process.env.E2E_DATABASE_URL ?? 'postgresql:///ottermeet_e2e';
const REDIS_URL = process.env.E2E_REDIS_URL ?? 'redis://localhost:6379/9';

export default defineConfig({
  testDir: './e2e',
  // One room per test, but the Rails side is a single small process: keep the order predictable.
  workers: 1,
  fullyParallel: false,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  timeout: 30_000,
  expect: { timeout: 10_000 },
  reporter: process.env.CI ? [['list'], ['html', { open: 'never' }]] : 'list',
  use: {
    baseURL: `http://localhost:${WEB}`,
    trace: 'retain-on-failure',
  },
  projects: [{ name: 'chromium', use: { ...devices['Desktop Chrome'] } }],
  webServer: [
    {
      cwd: '../api',
      command: `bundle exec rails db:prepare && bundle exec rails server -p ${API}`,
      url: `http://localhost:${API}/up`,
      timeout: 180_000,
      reuseExistingServer: !process.env.CI,
      stdout: 'ignore',
      env: {
        RAILS_ENV: 'development',
        DATABASE_URL,
        REDIS_URL,
        // One browser, one IP: the login/signup/join limits would trip (WIP B2).
        RACK_ATTACK_DISABLED: '1',
      },
    },
    {
      // The socket goes to /cable on this origin and Next proxies it to Rails (API_ORIGIN), like local dev.
      command: `npm run build && npx next start -p ${WEB}`,
      url: `http://localhost:${WEB}/up`,
      timeout: 240_000,
      reuseExistingServer: !process.env.CI,
      stdout: 'ignore',
      env: {
        NEXT_DIST_DIR: '.next-e2e',
        API_ORIGIN: `http://localhost:${API}`,
        NEXT_PUBLIC_SITE_URL: `http://localhost:${WEB}`,
      },
    },
  ],
});
