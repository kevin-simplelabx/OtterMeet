import { expect, test } from '@playwright/test';
import { PASSWORD, createRoom, joinAs, phone, signUpHost } from '../e2e/helpers';
import { say } from './say';

test('DEMO 2: host đăng nhập, Go Live, bắt đầu hoạt động; điện thoại khách chạy theo', async ({ page, browser, request }) => {
  console.log('\n[Chuẩn bị] Tạo tài khoản host + phòng nháp (block 1 = This or That) qua API, rồi đăng xuất');
  const { email } = await signUpHost(request);
  const room = await createRoom(request);
  await request.post('/api/auth/logout');

  await page.goto('/login');
  await say(page, 'BƯỚC 1/8 — [HOST] Trang đăng nhập. Host là người điều khiển buổi họp/hoạt động.');
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(PASSWORD);
  await say(page, 'BƯỚC 2/8 — [HOST] Nhập email + mật khẩu rồi bấm Log In.', 2500);
  await page.getByRole('button', { name: 'Log In' }).click();
  await expect(page).toHaveURL(/\/portal/);
  await say(page, 'BƯỚC 3/8 — [HOST] Vào /portal: danh sách các session của host. Giờ mở phòng vừa tạo.', 3500);

  await page.goto(`/host/${room.id}`);
  await expect(page.getByText('You’re not live yet, so nobody can hop in.')).toBeVisible();
  await expect(page.getByText('Connected')).toBeVisible();
  await say(page, 'BƯỚC 4/8 — [HOST] Đây là COCKPIT (bảng điều khiển). Dòng cảnh báo vàng "chưa live" = phòng đang nháp, khách chưa vào được. "Connected" = socket realtime đã nối.', 6000);

  await page.getByRole('button', { name: 'Go Live' }).click();
  await expect(page.getByText('You’re not live yet')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'End Session' })).toBeVisible();
  await say(page, 'BƯỚC 5/8 — [HOST] Bấm Go Live: phòng mở cho khách. Cảnh báo chưa-live biến mất, xuất hiện nút End Session.', 4500);

  const { context, page: guest } = await phone(browser);
  try {
    await joinAs(guest, room.code, 'Robin');
    await expect(guest.getByRole('button', { name: /^This/ })).toBeVisible();
    await expect(page.getByText('Robin')).toBeVisible();
    await say([page, guest], 'BƯỚC 6/8 — [KHÁCH + HOST] Một cửa sổ điện thoại mới: khách "Robin" vào phòng bằng mã. Ngay lập tức cockpit của host thấy Robin xuất hiện (danh sách người tham gia chạy qua socket).', 7000);

    await expect(page.getByRole('heading', { name: room.blocks[0].title })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Reveal Results' })).toBeVisible();
    await guest.getByRole('button', { name: /^This/ }).click();
    await expect(guest.getByText('Locked in.')).toBeVisible();
    await say([page, guest], 'BƯỚC 7/8 — [KHÁCH] Robin chọn "This" → "Locked in". Host đang ở block 1 (This or That) và có nút Reveal Results.', 6000);

    await page.getByRole('button', { name: 'Reveal Results' }).click();
    await expect(page.getByRole('button', { name: 'Next Question' })).toBeVisible();
    await expect(guest.getByText(/majority|swam against|sat on the log|Dead heat/)).toBeVisible();
    await say([page, guest], 'BƯỚC 8/8 — [HOST] Bấm Reveal Results: CẢ HAI màn hình cùng chuyển sang kết quả (khách thấy mình thuộc phe đa số hay không). Host có nút Next Question để sang câu tiếp.', 8000);
  } finally {
    await context.close();
  }
});
