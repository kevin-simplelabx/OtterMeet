import type { Page } from '@playwright/test';

/** Banner mô tả ở ĐỈNH trang (trên một hoặc nhiều cửa sổ), rồi dừng để người xem đọc kịp. */
const EXTRA_MS = 3000; // thêm cho đọc chậm hơn

export async function say(pages: Page | Page[], text: string, ms = 4000) {
  console.log(`\n▶ ${text}`);
  for (const page of Array.isArray(pages) ? pages : [pages]) {
    await page.evaluate((t) => {
      let el = document.getElementById('demo-banner');
      if (!el) {
        el = document.createElement('div');
        el.id = 'demo-banner';
        el.style.cssText =
          'position:fixed;left:8px;right:8px;top:8px;z-index:2147483647;background:#111;color:#fff;' +
          'font:600 15px/1.4 system-ui;padding:12px 14px;border-radius:10px;box-shadow:0 4px 20px #0008;pointer-events:none';
        document.body.appendChild(el);
      }
      el.textContent = t;
    }, text);
  }
  await pages_wait(Array.isArray(pages) ? pages[0] : pages, ms + EXTRA_MS);
}

const pages_wait = (page: Page, ms: number) => page.waitForTimeout(ms);
