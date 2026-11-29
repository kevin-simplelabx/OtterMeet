import { expect, test } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 300_000 });

test('DEMO 4: Poll — khách bỏ phiếu, đổi ý, cockpit đếm lựa chọn cuối', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host đăng ký, tạo phòng (Lobby + Poll "Lunch poll": Pizza / Sushi), Go Live, mở cockpit; điện thoại Ana vào phòng');
  const { phones: [ana], close } = await liveRoomWithPhones(page, browser, [{
    block_type: 'WORD_CLOUD', title: 'Lunch poll', config: { mode: 'poll', prompt: 'What’s for lunch?', options: ['Pizza', 'Sushi'] },
  }], ['Ana']);
  try {
    await say([page, ana], 'BƯỚC 1/5 — 2 cửa sổ: HOST (cockpit) và ANA (điện thoại). Poll thực chất là block Word Cloud ở chế độ "poll": thay vì gõ từ tự do, khách chọn một trong các đáp án host đặt sẵn. Ana đang ở sảnh chờ.', 7000);

    await hostNext(page, 'Next: Lunch poll');
    await expect(ana.getByRole('heading', { name: 'What’s for lunch?' })).toBeVisible();
    await say([page, ana], 'BƯỚC 2/5 — [HOST] Bấm Next sang "Lunch poll". Điện thoại Ana hiện câu hỏi "What’s for lunch?" với hai đáp án dạng nút chọn (radio): Pizza và Sushi.', 7000);

    await ana.getByRole('radio', { name: 'Pizza' }).click();
    await say([page, ana], 'BƯỚC 3/5 — [ANA] Chọn Pizza trước.', 4000);

    await ana.getByRole('radio', { name: 'Sushi' }).click();
    await expect(ana.getByRole('radio', { name: 'Sushi' })).toHaveAttribute('aria-checked', 'true');
    await expect(ana.getByText('Got it. Watch the big screen.')).toBeVisible();
    await say([page, ana], 'BƯỚC 4/5 — [ANA] Đổi ý, chọn Sushi. Mỗi người chỉ có MỘT phiếu: phiếu mới thay phiếu cũ, không cộng dồn. Điện thoại báo đã ghi nhận và nhắc nhìn màn hình lớn.', 7000);

    const counts = page.getByRole('region', { name: 'On stage now' }).getByRole('listitem');
    await expect(counts.filter({ hasText: 'Sushi' })).toContainText('1');
    await expect(counts.filter({ hasText: 'Pizza' })).toContainText('0');
    await say(page, 'BƯỚC 5/5 — [HOST] Khung "On stage now" trên cockpit đếm theo thời gian thực: Sushi 1 phiếu, Pizza 0 phiếu. Chỉ tính lựa chọn cuối cùng của Ana.', 8000);
  } finally {
    await close();
  }
});
