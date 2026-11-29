import { expect, test } from '@playwright/test';
import { PASSWORD, uniqueEmail } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 600_000 });

// Lưu ý banner: tránh "4 blocks", "Your river is quiet", "unsaved changes", "This session has wrapped" (test tìm bằng getByText).
test('DEMO 10: Portal — host đăng ký, dựng timeline, Go Live và kết thúc session', async ({ page }) => {
  await page.goto('/start');
  await say(page, 'BƯỚC 1/9 — Trang đăng ký /start dành cho host mới: tên, email công việc, mật khẩu và ô đồng ý điều khoản.', 7000);

  await page.getByLabel('Your name').fill('Portal Host');
  await page.getByLabel('Work email').fill(uniqueEmail());
  await page.getByLabel('Password').fill(PASSWORD);
  await page.getByLabel(/I agree to the/).check();
  await say(page, 'BƯỚC 2/9 — Điền thông tin và tick đồng ý điều khoản, rồi bấm Create Account.', 5000);
  await page.getByRole('button', { name: 'Create Account' }).click();
  await expect(page).toHaveURL(/\/portal$/);
  await expect(page.getByText('Your river is quiet.')).toBeVisible();
  await say(page, 'BƯỚC 3/9 — Đăng ký xong, vào /portal: trang quản lý các session của host. Chưa có session nào nên màn hình ở trạng thái trống, kèm nút New Session.', 8000);

  await page.getByRole('button', { name: 'New Session' }).click();
  await page.getByLabel('Session title').fill('Portal Offsite');
  await say(page, 'BƯỚC 4/9 — Bấm New Session, đặt tên session là "Portal Offsite", rồi bấm Create Session.', 5000);
  await page.getByRole('button', { name: 'Create Session' }).click();
  await expect(page).toHaveURL(/\/portal\/sessions\/[\w-]+$/);
  const editor = page.url();
  await expect(page.getByText('4 blocks', { exact: false })).toBeVisible();
  await say(page, 'BƯỚC 5/9 — Vào trình soạn timeline của session. Timeline là danh sách các "block" (hoạt động) sẽ chạy lần lượt trong buổi. Session mới có sẵn một timeline mặc định gồm vài block, trong đó có block cuối "Survey & wrap".', 9000);

  await page.getByRole('button', { name: 'Speed Quiz', exact: true }).click();
  await page.getByLabel('Block 5 title').fill('Friday trivia');
  await say(page, 'BƯỚC 6/9 — Bấm nút Speed Quiz để THÊM một block mới vào cuối timeline, rồi đổi tên block đó thành "Friday trivia".', 7000);

  await page.getByRole('button', { name: 'Remove Survey & wrap' }).click();
  await expect(page.getByText('You’ve got unsaved changes.')).toBeVisible();
  await say(page, 'BƯỚC 7/9 — Bấm Remove để XOÁ block "Survey & wrap". Trang hiện cảnh báo bạn đang có thay đổi chưa lưu: các chỉnh sửa chưa gửi lên server.', 8000);

  await page.getByRole('button', { name: 'Save Timeline' }).click();
  await expect(page.getByRole('status')).toHaveText('Saved.');
  await say(page, 'BƯỚC 8a — Bấm Save Timeline: trang báo đã lưu.', 5000);

  await page.reload();
  await expect(page.getByLabel('Block 4 title')).toHaveValue('Friday trivia');
  await expect(page.getByLabel('Block 5 title')).toHaveCount(0);
  await say(page, 'BƯỚC 8b — Tải lại trang để kiểm chứng: timeline đã lưu thật trên server, không chỉ trên màn hình. "Friday trivia" nằm ở vị trí 4 và block "Survey & wrap" đã mất.', 9000);

  await page.getByRole('button', { name: 'Go Live' }).click();
  await expect(page).toHaveURL(/\/host\/[\w-]+$/);
  await expect(page.getByRole('heading', { name: 'Portal Offsite' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Timeline' }).getByText('Friday trivia')).toBeVisible();
  await expect(page.getByText('Connected')).toBeVisible();
  await say(page, 'BƯỚC 9a — Bấm Go Live: chuyển sang cockpit /host/<id>, phòng mở cho khách. Khung Timeline của cockpit liệt kê đúng các block vừa dựng, kể cả block "Friday trivia". "Connected" nghĩa là kết nối realtime đã sẵn sàng.', 10000);

  await page.getByRole('button', { name: 'End Session' }).click();
  await expect(page.getByText('This session has wrapped. Go live again to reopen the river.')).toBeVisible();
  await say(page, 'BƯỚC 9b — Bấm End Session: buổi kết thúc. Màn hình báo đã khép lại và cho biết có thể Go Live lại để mở lại phòng.', 8000);

  await page.goto('/portal');
  await expect(page.getByRole('link', { name: /Portal Offsite/ })).toBeVisible();
  await say(page, 'BƯỚC 9c — Quay lại /portal: session "Portal Offsite" nằm trong danh sách của host.', 6000);
  await page.goto(editor);
  await expect(page.getByRole('button', { name: 'Go Live' })).toBeVisible();
  await say(page, 'BƯỚC 9d — Mở lại trình soạn của session đó: nút Go Live xuất hiện lại, nghĩa là session đã kết thúc vẫn mở lại được.', 8000);
});
