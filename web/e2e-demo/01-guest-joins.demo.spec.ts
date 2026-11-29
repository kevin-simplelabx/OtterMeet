import { expect, test, type Page } from '@playwright/test';
import { createRoom, goLive, phone, signUpHost } from '../e2e/helpers';

// Hiện banner mô tả trên trang rồi dừng để người xem đọc kịp.
async function say(page: Page, text: string, ms = 3500) {
  console.log(`\n▶ ${text}`);
  await page.evaluate((t) => {
    let el = document.getElementById('demo-banner');
    if (!el) {
      el = document.createElement('div');
      el.id = 'demo-banner';
      el.style.cssText =
        'position:fixed;left:8px;right:8px;bottom:8px;z-index:2147483647;background:#111;color:#fff;' +
        'font:600 15px/1.4 system-ui;padding:12px 14px;border-radius:10px;box-shadow:0 4px 20px #0008;pointer-events:none';
      document.body.appendChild(el);
    }
    el.textContent = t;
  }, text);
  await page.waitForTimeout(ms + 3000);
}

test('DEMO 1: khách vào phòng từ điện thoại, trả lời, reload vẫn giữ chỗ', async ({ browser, request }) => {
  console.log('\n[Chuẩn bị] Host đăng ký + tạo phòng + Go Live qua API (không có giao diện)');
  await signUpHost(request);
  const room = await createRoom(request);
  await goLive(request, room);

  const { context, page } = await phone(browser);
  try {
    await page.goto(`/join/${room.code.toLowerCase()}`);
    await expect(page.getByRole('heading', { name: room.title })).toBeVisible();
    await say(page, `BƯỚC 1/6 — Khách mở link /join/${room.code.toLowerCase()}. Mã phòng gõ chữ thường cũng được. Trang hiện tên phòng.`);

    await page.getByLabel('Your nickname').fill('Robin');
    await say(page, 'BƯỚC 2/6 — Khách nhập nickname "Robin".');

    await page.getByRole('button', { name: 'Avatar 🐙' }).click();
    await say(page, 'BƯỚC 3/6 — Khách chọn avatar 🐙.');

    await page.getByRole('button', { name: 'Join Room' }).click();
    const sideA = page.getByRole('button', { name: /^This/ });
    await expect(sideA).toBeVisible();
    await say(page, 'BƯỚC 4/6 — Đã vào phòng. Màn hình là hoạt động "This or That": câu hỏi "Pick a riverbank." + 2 lựa chọn. Góc trên hiện tên khách.', 5000);

    await sideA.click();
    await expect(page.getByText('Locked in. You can switch sides until the reveal.')).toBeVisible();
    await say(page, 'BƯỚC 5/6 — Khách chọn phía "This". Hiện "Locked in" — vẫn đổi ý được cho tới khi host bấm Reveal.', 5000);

    await page.reload();
    await expect(page.getByText('Robin')).toBeVisible();
    await expect(page.getByLabel('Your nickname')).toHaveCount(0);
    await expect(page.getByRole('button', { name: /^This/ })).toHaveAttribute('aria-pressed', 'true');
    await say(page, 'BƯỚC 6/6 — Reload trang: KHÔNG phải nhập lại nickname, câu trả lời vẫn còn (danh tính trong cookie, đáp án lưu trên server).', 6000);
  } finally {
    await context.close();
  }
});
