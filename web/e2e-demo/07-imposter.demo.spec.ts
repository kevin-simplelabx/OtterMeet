import { expect, test, type Page } from '@playwright/test';
import { hostNext, liveRoomWithPhones } from '../e2e/helpers';
import { say } from './say';

test.describe.configure({ timeout: 600_000 });

// Lưu ý banner: tránh các cụm mà assertion tìm bằng getByText/regex, ví dụ "3 votes in".
test('DEMO 7: Imposter — bàn 3 người nhận thẻ bí mật, bỏ phiếu bắt kẻ giả mạo, kẻ đó lật kèo bằng Last Breath', async ({ page, browser }) => {
  console.log('\n[Chuẩn bị] Host tạo phòng (Lobby + Imposter, chế độ "blank", 1 vòng), Go Live; Ana, Ben và Cy vào phòng');
  const { phones, close } = await liveRoomWithPhones(page, browser, [{
    block_type: 'IMPOSTER', title: 'Who’s faking', config: { pack: 'pack1', mode: 'blank', rounds: 1 },
  }], ['Ana', 'Ben', 'Cy']);
  const names = ['Ana', 'Ben', 'Cy'];
  try {
    await say([page, ...phones], 'BƯỚC 1/8 — 4 cửa sổ: HOST và 3 điện thoại Ana, Ben, Cy. Imposter là trò suy luận xã hội: cả bàn nhận cùng một từ bí mật, chỉ MỘT người là kẻ giả mạo và không biết từ đó. Mọi người lần lượt nói một gợi ý, rồi bỏ phiếu xem ai là kẻ giả mạo. Đang ở sảnh chờ.', 10000);

    await hostNext(page, 'Next: Who’s faking');
    await say([page, ...phones], 'BƯỚC 2/8 — [HOST] Bấm Next: hệ thống chia bàn và chia thẻ ngay lúc này (3 người ở cùng một bàn). Mỗi điện thoại có một thẻ bí mật đang úp. Chia thẻ chỉ xảy ra khi host bước vào hoạt động.', 8000);

    // Giữ thẻ để xem: chỉ lúc giữ mới hiện từ (hoặc vai kẻ giả mạo). Giữ yên trong lúc banner hiện.
    const cards: string[] = [];
    for (let i = 0; i < phones.length; i++) {
      const p = phones[i];
      const card = p.getByRole('button', { name: 'Press and hold to see your secret card' });
      await card.dispatchEvent('pointerdown');
      await expect(card).not.toContainText('Press and hold to peek');
      const text = (await card.textContent()) ?? '';
      cards.push(text);
      await say(p, `BƯỚC 3/8 — [${names[i].toUpperCase()}] Đang GIỮ ngón tay trên thẻ: thẻ lật ra. ${text.includes('You’re the imposter') ? 'Ana/Ben/Cy này là KẺ GIẢ MẠO: chỉ thấy vai của mình, không có từ bí mật.' : 'Đây là thành viên bình thường: thấy từ bí mật của bàn.'} Buông tay là thẻ úp lại để người bên cạnh không nhìn lén.`.replace('Ana/Ben/Cy này', names[i]), 6000);
      await card.dispatchEvent('pointerup');
      await expect(card).toContainText('Press and hold to peek');
    }
    const imposterAt = cards.findIndex((c) => c.includes('You’re the imposter'));
    expect(imposterAt, `cards: ${JSON.stringify(cards)}`).toBeGreaterThanOrEqual(0);
    const imposter = phones[imposterAt];
    const crew = phones.filter((_, i) => i !== imposterAt);
    const word = cards[(imposterAt + 1) % 3].split('Your secret word')[1].trim();
    expect(cards.filter((c) => c === `Your secret word${word}`)).toHaveLength(2);
    const imposterName = names[imposterAt];
    await say([page, ...phones], `BƯỚC 4/8 — Kết quả chia thẻ: ${imposterName} là kẻ giả mạo; hai người còn lại cùng giữ từ bí mật "${word}". Ngoài đời mọi người sẽ lần lượt nói một gợi ý về từ đó (kẻ giả mạo phải đoán mò để nghe cho giống).`, 10000);

    await hostNext(page, 'Start the Vote');
    for (const p of crew) await p.getByRole('button', { name: new RegExp(imposterName) }).click();
    await imposter.getByRole('button').filter({ hasText: 'clue #' }).first().click();
    await expect(page.getByText(/3 votes in/)).toBeVisible();
    await say([page, ...phones], `BƯỚC 5/8 — [HOST] Bấm Start the Vote: sang giai đoạn bỏ phiếu. Hai người bình thường cùng chọn ${imposterName}; kẻ giả mạo cũng phải bỏ phiếu cho một người khác. Cockpit của host đã đếm đủ phiếu của cả bàn.`, 10000);

    // Last Breath chỉ có 15 giây tính từ lúc Reveal: nhập đoán ngay, giải thích sau.
    await hostNext(page, 'Reveal Imposters');
    for (const p of crew) await expect(p.getByRole('heading', { name: 'Your table sniffed them out. +200' })).toBeVisible();
    await expect(imposter.getByRole('heading', { name: 'Busted. One last splash.' })).toBeVisible();
    await say([page, ...phones], 'BƯỚC 6/8 — [HOST] Bấm Reveal Imposters. Bàn bắt đúng kẻ giả mạo: mỗi người bình thường được cộng 200 điểm. Kẻ giả mạo bị lộ nhưng còn một cơ hội cuối "Last Breath" kéo dài 15 giây để đoán từ bí mật (đồng hồ đã chạy ngay từ lúc Reveal).', 0);

    await imposter.getByLabel('Your guess').fill(word);
    await imposter.getByRole('button', { name: 'Guess' }).click();
    await expect(imposter.getByRole('heading', { name: 'Caught, but you stole it back. +300' })).toBeVisible();
    await say([page, ...phones], `BƯỚC 7/8 — [${imposterName.toUpperCase()}] Đoán đúng từ "${word}" trong 15 giây: bị bắt nhưng "cướp lại" 300 điểm. Nếu đoán sai hoặc hết giờ thì mất cơ hội này.`, 10000);
    await say([page, ...phones], 'BƯỚC 8/8 — Tóm tắt điểm: bắt đúng kẻ giả mạo thì mỗi người bình thường +200; kẻ giả mạo thoát (không ai bắt) được +300; bị bắt nhưng đoán đúng từ cũng +300. Luật này nằm trong Imposter của backend.', 9000);
  } finally {
    await close();
  }
});
