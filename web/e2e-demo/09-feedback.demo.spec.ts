import { expect, test } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 400_000 });

// Lưu ý banner trên cửa sổ HOST: không chép "More snacks", "1 response", "5 / 5 average", "The games 1" (test tìm bằng getByText trên trang host).
test('DEMO 9: Feedback — khảo sát riêng tư, kết quả chỉ host thấy', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host tạo phòng (Lobby + Feedback "Wrap survey"), Go Live; Ana vào phòng');
  const { phones: [ana], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'FEEDBACK', title: 'Wrap survey' }], ['Ana']);
  try {
    await say([page, ana], 'BƯỚC 1/6 — 2 cửa sổ: HOST (cockpit) và ANA (điện thoại). Feedback là bản khảo sát cuối buổi: khách chấm điểm, chọn phần thích nhất và viết góp ý. Khác các hoạt động trước, câu trả lời mang tính RIÊNG TƯ: không hiện lên màn hình chung, chỉ host xem được. Đang ở sảnh chờ.', 10000);

    await hostNext(page, 'Next: Wrap survey');
    await expect(ana.getByRole('button', { name: 'Send Feedback' })).toBeDisabled();
    await say([page, ana], 'BƯỚC 2/6 — [HOST] Bấm Next sang "Wrap survey". Điện thoại Ana hiện biểu mẫu khảo sát. Nút gửi đang bị khoá (mờ) vì Ana chưa chọn gì: phải trả lời trước mới gửi được.', 8000);

    await ana.getByRole('button', { name: '5 out of 5' }).click();
    await say(ana, 'BƯỚC 3/6 — [ANA] Chấm 5 trên thang 5 (nút "5 out of 5").', 5000);

    await ana.getByRole('button', { name: 'The games' }).click();
    await say(ana, 'BƯỚC 4/6 — [ANA] Chọn phần thích nhất của buổi là "The games" (các trò chơi).', 5000);

    await ana.getByLabel('One thing we should change next time?').fill('More snacks');
    await say(ana, 'BƯỚC 5/6 — [ANA] Gõ góp ý tự do vào ô "One thing we should change next time?": "More snacks" (thêm đồ ăn nhẹ). Rồi bấm Send Feedback.', 6000);

    await ana.getByRole('button', { name: 'Send Feedback' }).click();
    await expect(ana.getByRole('heading', { name: 'Thank you, that helps a lot.' })).toBeVisible();
    await expect(page.getByText('1 response · only you can see them')).toBeVisible();
    await say([page, ana], 'BƯỚC 6a — Ana gửi xong và thấy lời cảm ơn. Trên cockpit, host thấy bộ đếm 1 phản hồi kèm dòng ghi chú chỉ riêng host xem được. Nội dung thì chưa hiện ra.', 9000);

    await page.getByRole('button', { name: 'See Results' }).click();
    await expect(page.getByText(/5 \/ 5 average/)).toBeVisible();
    await expect(page.getByText(/The games 1/)).toBeVisible();
    await expect(page.getByText('More snacks')).toBeVisible();
    await say(page, 'BƯỚC 6b — [HOST] Bấm See Results: chỉ lúc này host mới xem được chi tiết. Gồm điểm trung bình trên thang 5, số người chọn từng phần thích nhất, và nguyên văn góp ý tự do của khách. Khách khác và màn hình lớn không thấy các nội dung này.', 10000);
  } finally {
    await close();
  }
});
