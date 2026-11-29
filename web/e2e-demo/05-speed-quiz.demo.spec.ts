import { expect, test } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 400_000 });

test('DEMO 5: Speed Quiz — đúng/sai được chấm lúc Reveal, xếp hạng trên bảng điểm', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host tạo phòng (Lobby + Speed Quiz 1 câu về rái cá, đáp án đúng "A raft"), Go Live; Ana và Ben vào phòng');
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{
    block_type: 'SPEED_QUIZ', title: 'Otter trivia',
    // 120 s thay vì 20 s để demo chậm không bị hết giờ
    config: { questions: [{ prompt: 'What is a group of floating otters called?', options: ['A pod', 'A raft', 'A gaggle', 'A crew'], correct: 1, seconds: 120 }] },
  }], ['Ana', 'Ben']);
  try {
    await say([page, ana, ben], 'BƯỚC 1/5 — 3 cửa sổ: HOST (cockpit), ANA và BEN (điện thoại). Speed Quiz: câu hỏi trắc nghiệm có đáp án đúng, có đồng hồ đếm ngược; trả lời đúng và nhanh thì điểm cao hơn. Cả hai đang ở sảnh chờ.', 8000);

    await hostNext(page, 'Next: Otter trivia');
    await expect(ana.getByRole('timer')).toBeVisible();
    await say([page, ana, ben], 'BƯỚC 2/5 — [HOST] Bấm Next sang "Otter trivia". Điện thoại hiện câu hỏi "What is a group of floating otters called?" với 4 đáp án và một đồng hồ đếm ngược (demo đặt 120 giây, bản thật là 20 giây).', 8000);

    await ana.getByRole('button', { name: /A raft$/ }).click();
    await ben.getByRole('button', { name: /A gaggle$/ }).click();
    await expect(ana.getByText('Locked in.')).toBeVisible();
    await expect(page.getByText(/2 answered/)).toBeVisible();
    await expect(page.getByText('(hidden from the room)')).toBeVisible();
    await say([page, ana, ben], 'BƯỚC 3/5 — [ANA + BEN] Ana chọn đáp án đúng, Ben chọn đáp án sai. Điện thoại chỉ báo đã khoá đáp án, KHÔNG cho biết đúng hay sai. Cockpit của host đếm có 2 người đã trả lời, và ghi chú rằng đáp án đúng đang bị ẩn khỏi cả phòng.', 9000);

    await hostNext(page, 'Reveal Answer');
    await expect(ana.getByRole('heading', { name: /^Right on\. \+\d+$/ })).toBeVisible();
    await expect(ben.getByRole('heading', { name: 'Not this time.' })).toBeVisible();
    await expect(ben.getByText(/The answer was .* A raft\./)).toBeVisible();
    await say([page, ana, ben], 'BƯỚC 4/5 — [HOST] Bấm Reveal Answer: chốt câu hỏi và chấm điểm. Ana thấy tiêu đề chúc mừng kèm số điểm cộng (dựa vào tốc độ). Ben thấy thông báo chưa đúng và được cho biết đáp án đúng.', 9000);

    await hostNext(page, 'Show Leaderboard');
    await expect(ana.getByRole('heading', { name: 'You’re #1 of 2' })).toBeVisible();
    await expect(ana.getByText(/^[1-9][\d,]* points$/).first()).toBeVisible();
    await say([page, ana, ben], 'BƯỚC 5/5 — [HOST] Bấm Show Leaderboard: hiện bảng xếp hạng. Ana đứng hạng nhất trong 2 người và thấy tổng điểm của mình. Ben (không có điểm) đứng sau.', 9000);
  } finally {
    await close();
  }
});
