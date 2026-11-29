import { expect, test, type Page } from '@playwright/test';
import { createRoomWith, goLive, joinAs, phone, signUpHost } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 600_000 });

// Lưu ý banner: trên Stage tránh "0 people are here", "1 person is here", "1 vote in", "That’s a wrap"; trên điện thoại tránh
// "Float on your back…", "That’s a wrap."; trên cockpit tránh "Stage blacked out".
test('DEMO 11: Stage — màn hình lớn chạy theo cockpit: sảnh, trò chơi, blackout, kết thúc', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host đăng ký qua API, tạo phòng "Stage Room" (Lobby + This or That "Tea or coffee?"), Go Live, mở cockpit');
  await signUpHost(page.request);
  const room = await createRoomWith(page.request, [
    { block_type: 'LOBBY', title: 'Lobby' },
    { block_type: 'THIS_OR_THAT', title: 'Debate', config: { questions: [{ prompt: 'Tea or coffee?', a: 'Tea', b: 'Coffee' }], majority_rule: true } },
  ], 'Stage Room');
  await goLive(page.request, room);
  await page.goto(`/host/${room.id}`);
  await expect(page.getByText('Connected')).toBeVisible();
  await say(page, 'BƯỚC 1/9 — Đây là COCKPIT của host (tab này). Sắp có thêm 2 thứ: tab STAGE (màn hình lớn, trình chiếu lên máy chiếu cho cả phòng) và một cửa sổ điện thoại của khách. Playwright mở Stage thành tab thứ hai cùng cửa sổ, nên mình sẽ chuyển tab giúp bạn.', 9000);

  const stage: Page = await page.context().newPage();
  await stage.goto(`/stage/${room.id}`);
  await expect(stage.getByText(room.code, { exact: true })).toBeVisible();
  await expect(stage.getByText('0 people are here')).toBeVisible();
  await stage.bringToFront();
  await say(stage, 'BƯỚC 2/9 — [STAGE] Màn hình lớn hiện MÃ PHÒNG thật to để khách nhìn và vào, kèm bộ đếm số người đang có mặt. Lúc này chưa có ai.', 9000);

  const { context, page: guest } = await phone(browser);
  try {
    await joinAs(guest, room.code, 'Robin');
    await expect(stage.getByText('1 person is here')).toBeVisible();
    await say([stage, guest], 'BƯỚC 3/9 — Khách Robin vào bằng mã (cửa sổ điện thoại). Bộ đếm trên Stage tự tăng theo thời gian thực, không cần tải lại.', 9000);

    await page.bringToFront();
    await page.getByRole('button', { name: 'Next: Debate' }).click();
    await stage.bringToFront();
    await expect(stage.getByRole('heading', { name: 'Tea or coffee?' })).toBeVisible();
    await say([stage, guest], 'BƯỚC 4/9 — [HOST] Bấm Next: sang hoạt động This or That. Stage hiện câu hỏi "Tea or coffee?" cho cả phòng, còn điện thoại hiện hai lựa chọn.', 9000);

    await guest.getByRole('button', { name: /^This/ }).click();
    await expect(stage.getByText('1 vote in')).toBeVisible();
    await say([stage, guest], 'BƯỚC 5/9 — Robin chọn một phía trên điện thoại. Stage chỉ hiện SỐ phiếu đã có, chưa hé lộ ai chọn gì cho tới khi host Reveal.', 9000);

    await page.bringToFront();
    await page.getByRole('button', { name: 'Blackout' }).click();
    await expect(page.getByText('Stage blacked out')).toBeVisible();
    await expect(stage.getByRole('heading', { name: 'Tea or coffee?' })).toHaveCount(0);
    await expect(guest.getByText('Float on your back and enjoy the talk.', { exact: false })).toBeVisible();
    await say([page, guest], 'BƯỚC 6/9 — [HOST] Bấm Blackout: tắt màn hình lớn tạm thời (ví dụ khi diễn giả đang nói, không muốn ai nhìn màn hình). Tab Stage trở nên trống, và điện thoại khách cũng hiện thông điệp nghỉ thay vì trò chơi. (Bạn có thể bấm sang tab Stage để xem nó đang trống.)', 10000);
    await stage.bringToFront();
    await say(stage, 'BƯỚC 6b — [STAGE] Tab Stage đang tối: câu hỏi đã biến mất.', 5000);

    await page.bringToFront();
    await page.getByRole('button', { name: 'Show Stage' }).click();
    await stage.bringToFront();
    await expect(stage.getByRole('heading', { name: 'Tea or coffee?' })).toBeVisible();
    await expect(guest.getByRole('button', { name: /^This/ })).toHaveAttribute('aria-pressed', 'true');
    await say([stage, guest], 'BƯỚC 7/9 — [HOST] Bấm Show Stage: màn hình lớn sáng lại, câu hỏi hiện lại. Lựa chọn của Robin vẫn được giữ trên điện thoại: Blackout chỉ ẩn màn hình, không làm mất trạng thái trò chơi.', 10000);

    await page.bringToFront();
    await page.getByRole('button', { name: 'Reveal Results' }).click();
    await stage.bringToFront();
    await expect(stage.getByText('1 vote in')).toHaveCount(0);
    await expect(stage.getByText('1 vote', { exact: true }).first()).toBeVisible();
    await say(stage, 'BƯỚC 8/9 — [HOST] Bấm Reveal Results: Stage chuyển sang kết quả, số phiếu của từng phía hiện ra (tiêu đề không còn chữ "in" nữa vì phiếu đã được công bố).', 10000);

    await page.bringToFront();
    await page.getByRole('button', { name: 'End Session' }).click();
    await stage.bringToFront();
    await expect(stage.getByText('That’s a wrap')).toBeVisible();
    await expect(guest.getByText('That’s a wrap.')).toBeVisible();
    await say([stage, guest], 'BƯỚC 9/9 — [HOST] Bấm End Session: Stage và điện thoại cùng chuyển sang màn kết thúc buổi, tổng kết cho cả phòng.', 10000);
  } finally {
    await context.close();
  }
});
