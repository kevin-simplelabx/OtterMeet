import { expect, test } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 400_000 });

// Lưu ý banner: không chép nguyên văn câu hỏi hay các câu thông báo mà test tìm bằng getByText.
test('DEMO 8: Q&A — câu hỏi chờ host duyệt, rồi cả phòng mới thấy và upvote', async ({ page, browser }) => {
  const question = 'When do we get the new office?';
  console.log('\n[Chuẩn bị] Host tạo phòng (Lobby + Q&A "Town hall"), Go Live; Ana và Ben vào phòng');
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'QNA', title: 'Town hall' }], ['Ana', 'Ben']);
  try {
    await say([page, ana, ben], 'BƯỚC 1/7 — 3 cửa sổ: HOST (cockpit), ANA và BEN (điện thoại). Q&A là phần hỏi đáp với diễn giả: khách gửi câu hỏi từ điện thoại, host duyệt trước, câu được duyệt mới hiện cho cả phòng và mọi người bình chọn (upvote) câu muốn nghe nhất. Đang ở sảnh chờ.', 9000);

    await hostNext(page, 'Next: Town hall');
    await say([page, ana, ben], 'BƯỚC 2/7 — [HOST] Bấm Next sang "Town hall". Điện thoại của cả hai khách hiện ô để đặt câu hỏi cho diễn giả.', 6000);

    await ana.getByLabel('Ask the speakers').fill(question);
    await ana.getByRole('button', { name: 'Ask', exact: true }).click();
    await expect(ana.getByText('Sent. Your question is swimming over to the host.')).toBeVisible();
    await expect(ben.getByText(question)).toHaveCount(0);
    await say([ana, ben, page], 'BƯỚC 3/7 — [ANA] Gõ một câu hỏi về văn phòng mới và bấm Ask. Điện thoại Ana báo đã gửi và đang chờ host. Quan trọng: câu hỏi CHƯA công khai, Ben (và cả phòng) chưa thấy gì.', 9000);

    await page.getByRole('button', { name: /Q&A Queue \(1\)/ }).click();
    const drawer = page.getByRole('complementary', { name: 'Q&A moderation' });
    await expect(drawer.getByText(question)).toBeVisible();
    await say(page, 'BƯỚC 4/7 — [HOST] Nút hàng chờ Q&A trên cockpit hiện số 1: có một câu đang chờ duyệt. Host mở ngăn kiểm duyệt (Q&A moderation) và thấy câu hỏi của Ana, có nút Approve để duyệt.', 8000);

    await drawer.getByRole('button', { name: 'Approve' }).click();
    const upvote = ben.getByRole('button', { name: `Upvote: ${question}` });
    await expect(upvote).toBeVisible();
    await say([page, ana, ben], 'BƯỚC 5/7 — [HOST] Bấm Approve: câu hỏi lập tức xuất hiện trên điện thoại của Ben (và Ana) dưới dạng một nút upvote. Host lọc câu hỏi trước nên phòng không bị spam hay câu không phù hợp.', 9000);

    await upvote.click();
    await expect(upvote).toHaveAttribute('aria-pressed', 'true');
    await expect(upvote).toContainText('1');
    await say([ben, ana], 'BƯỚC 6/7 — [BEN] Bấm upvote cho câu hỏi: nút chuyển sang trạng thái đã chọn và hiện số 1 phiếu.', 8000);

    await expect(ana.getByRole('button', { name: `Upvote: ${question}` })).toContainText('1');
    await say([ana, ben, page], 'BƯỚC 7/7 — Điện thoại của Ana (người hỏi) cũng thấy số phiếu là 1 theo thời gian thực. Câu nào nhiều phiếu thì diễn giả trả lời trước.', 9000);
  } finally {
    await close();
  }
});
