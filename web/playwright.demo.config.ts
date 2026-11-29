import { defineConfig } from '@playwright/test';
import base from './playwright.config';

// Demo chạy chậm để học tính năng (không commit).
export default defineConfig({
  ...base,
  testDir: './e2e-demo',
  timeout: 300_000,
  use: { ...base.use, headless: false, actionTimeout: 20_000, launchOptions: { slowMo: 700 } },
});
