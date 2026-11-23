import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vitest/config';

// Component and unit tests (src/**/*.test.ts[x]). End-to-end flows live in e2e/ and run under Playwright.
export default defineConfig({
  // Next.js compiles JSX itself ("jsx": "preserve" in tsconfig); here esbuild does it, with the modern transform.
  esbuild: { jsx: 'automatic' },
  // Tests render no CSS; an inline config stops Vite loading the Tailwind PostCSS plugin.
  css: { postcss: {} },
  resolve: { alias: { '@': path.resolve(path.dirname(fileURLToPath(import.meta.url)), 'src') } },
  test: {
    environment: 'jsdom',
    include: ['src/**/*.test.{ts,tsx}'],
    setupFiles: ['src/test/setup.ts'],
    restoreMocks: true,
  },
});
