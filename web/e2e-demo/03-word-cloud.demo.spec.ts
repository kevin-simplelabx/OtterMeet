import { expect, test } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 300_000 });

test('DEMO 3: Word Cloud — nhiều điện thoại gửi từ, cockpit gom đếm, từ thô tục bị chặn', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host đăng ký, tạo phòng (Lobby + Word Cloud), Go Live, mở cockpit; 2 điện thoại Ana và Ben vào phòng');
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'WORD_CLOUD', title: 'Mood check' }], ['Ana', 'Ben']);
  try {
    await say([page, ana, ben], 'BƯỚC 1/6 — 3 cửa sổ: HOST (cockpit, desktop), ANA và BEN (điện thoại). Cả hai khách đang ở sảnh chờ (Lobby), host thấy "2 here" = 2 người đang kết nối.', 7000);

    await hostNext(page, 'Next: Mood check');
    await say([page, ana, ben], 'BƯỚC 2/6 — [HOST] Bấm nút Next để chuyển sang hoạt động "Mood check" (Word Cloud). Điện thoại của cả hai khách tự đổi sang ô nhập từ. Mỗi người gửi một từ mô tả tâm trạng.', 7000);

    const sends: [typeof ana, string, string][] = [
      [ana, 'Sunny', 'BƯỚC 3/6 — [ANA] Gõ từ "Sunny" và bấm Send. Từ hiện trong danh sách "đã gửi" trên điện thoại (tự chuyển thành chữ thường).'],
      [ben, 'sunny', 'BƯỚC 4/6 — [BEN] Cũng gửi "sunny" (viết thường). Hệ thống coi Sunny và sunny là MỘT từ, nên đếm cộng dồn.'],
      [ben, 'tired', 'BƯỚC 5/6 — [BEN] Gửi thêm từ "tired". Một người được gửi nhiều từ.'],
    ];
    for (const [p, word, desc] of sends) {
      await p.getByLabel('Your word').fill(word);
      await p.getByRole('button', { name: 'Send' }).click();
      await expect(p.getByText(word.toLowerCase(), { exact: true })).toBeVisible();
      await say([page, p], desc, 5000);
    }

    await expect(page.getByText(/Top words: sunny \(2\), tired \(1\)/)).toBeVisible();
    await say(page, 'BƯỚC 5b — [HOST] Cockpit đã gom kết quả theo thời gian thực: sunny được 2 lượt, tired được 1 lượt (đây là dữ liệu để vẽ "đám mây từ").', 7000);

    await ana.getByLabel('Your word').fill('sh1t');
    await ana.getByRole('button', { name: 'Send' }).click();
    await expect(ana.getByText('Let’s keep the river friendly. Try another word.')).toBeVisible();
    await say([page, ana], 'BƯỚC 6/6 — [ANA] Thử gửi một từ thô tục (viết lách "sh1t" để né lọc). Bộ lọc vẫn bắt được và điện thoại báo lịch sự bảo thử từ khác. Từ đó KHÔNG vào đám mây của host.', 8000);
  } finally {
    await close();
  }
});
