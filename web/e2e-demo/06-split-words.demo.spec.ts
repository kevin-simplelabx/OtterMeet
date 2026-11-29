import { expect, test, type Page } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 400_000 });

// Lưu ý banner: tránh các cụm mà assertion tìm bằng getByText (substring, không phân biệt hoa thường).
test('DEMO 6: Split Words — ghép cặp bằng PIN, rồi theo host sang nhóm 4 và nhóm lớn', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host tạo phòng (Lobby + Split Words "Find your half"), Go Live; Ana và Ben vào phòng');
  const { phones: [ana, ben], close } = await liveRoomWithPhones(page, browser, [{ block_type: 'SPLIT_WORDS', title: 'Find your half' }], ['Ana', 'Ben']);
  try {
    await say([page, ana, ben], 'BƯỚC 1/6 — 3 cửa sổ: HOST, ANA, BEN. Split Words là trò ghép nhóm: mỗi người nhận NỬA một cụm từ và một mã PIN 4 số riêng. Phải tìm đúng người giữ nửa còn lại, gõ PIN của họ để ghép cặp. Đang ở sảnh chờ.', 9000);

    await hostNext(page, 'Next: Find your half');
    const pinOf = async (p: Page) => (await p.getByText(/Your PIN:/).innerText()).match(/\d{4}/)![0];
    const [anaPin, benPin] = [await pinOf(ana), await pinOf(ben)];
    await say([ana, ben, page], `BƯỚC 2/6 — [HOST] Bấm Next: hệ thống chia bài ngay lúc này. Mỗi điện thoại hiện nửa cụm từ và PIN riêng của mình (Ana: ${anaPin}, Ben: ${benPin}). PIN không trùng nhau, nên đoán bừa chỉ có 1/10.000 cơ hội (và chỉ được thử 5 lần mỗi phút). Ở bước này mỗi người ghép với một người.`, 10000);

    // Chỉ cần MỘT người gõ đúng PIN của người kia là cả hai được ghép (không cần Ben gõ lại).
    await ana.getByLabel('Your other half’s PIN').fill(benPin);
    await say(ana, `BƯỚC 3/6 — [ANA] Hai người tìm nhau trong phòng, Ben đọc PIN ${benPin} cho Ana. Ana gõ PIN đó vào ô nhập. Nút Match chỉ bật khi đủ 4 số.`, 4000);
    await ana.getByRole('button', { name: 'Match' }).click();

    await expect(ana.getByText('Matched', { exact: true })).toBeVisible();
    await expect(ben.getByText('Matched', { exact: true })).toBeVisible();
    await expect(ana.getByText(/You found .*Ben/)).toBeVisible();
    await say([ana, ben], 'BƯỚC 4/6 — Ana bấm Match. CẢ HAI điện thoại cùng đổi sang trạng thái đã ghép đôi, kể cả Ben dù Ben chưa gõ gì: chỉ cần một người gõ đúng PIN là xác nhận cho cả hai. Ô nhập PIN biến mất, thay bằng câu hỏi để hai người trò chuyện.', 10000);

    await hostNext(page, 'Merge Into Quads');
    await expect(ana.getByText(/^Split Words · /)).toBeVisible();
    await expect(ana.getByText('Your word')).toHaveCount(0);
    await say([page, ana], 'BƯỚC 5/6 — [HOST] Bấm Merge Into Quads: sang giai đoạn nhóm 4 người. Mỗi cặp phải đi tìm cặp còn lại cùng "bộ" của mình. Màn hình điện thoại đổi sang giao diện giai đoạn này và không còn ô nhập PIN.', 9000);

    await hostNext(page, 'Gather Tribes');
    await expect(ana.getByText('Split Words · your tribe')).toBeVisible();
    await expect(ben.getByText('Gather everyone holding:')).toBeVisible();
    await say([page, ana, ben], 'BƯỚC 6/6 — [HOST] Bấm Gather Tribes: giai đoạn cuối. Cả bộ (một tribe, tối đa 8 người) tập hợp lại. Điện thoại hiện danh sách các từ mà cả nhóm đang giữ để mọi người tìm nhau.', 10000);
  } finally {
    await close();
  }
});
