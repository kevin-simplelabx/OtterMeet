import { expect, type APIRequestContext, type Browser, type BrowserContext, type Page } from '@playwright/test';
import { devices } from '@playwright/test';

export interface Block { id: string; block_type: string; title: string; duration_estimate_sec: number; config: unknown }
export interface Room { id: string; code: string; title: string; blocks: Block[] }

export const PASSWORD = 'e2e-password-123';
export const uniqueEmail = () => `e2e-${Date.now()}-${Math.random().toString(36).slice(2, 8)}@ottermeet.test`;

async function ok<T>(res: Awaited<ReturnType<APIRequestContext['get']>>): Promise<T> {
  expect(res.ok(), `${res.url()} → ${res.status()} ${await res.text()}`).toBeTruthy();
  return res.json() as Promise<T>;
}

/** A host account with its login cookie on this request context. */
export async function signUpHost(request: APIRequestContext, email = uniqueEmail()) {
  await ok(await request.post('/api/auth/signup', { data: { name: 'E2E Host', email, password: PASSWORD } }));
  return { email, password: PASSWORD };
}

/** A draft room for the signed-in host, with This or That moved to the front of the default timeline. */
export async function createRoom(request: APIRequestContext, title = 'E2E Friday All-Hands'): Promise<Room> {
  const { live_session } = await ok<{ live_session: Room & { room_code: string } }>(await request.post('/api/live_sessions', { data: { title } }));
  const blocks = [...live_session.blocks].sort((a, b) => Number(b.block_type === 'THIS_OR_THAT') - Number(a.block_type === 'THIS_OR_THAT'));
  const saved = await ok<{ live_session: Room & { room_code: string } }>(await request.put(`/api/live_sessions/${live_session.id}/blocks`, {
    data: { blocks: blocks.map(({ id, block_type, title: t, duration_estimate_sec, config }) => ({ id, block_type, title: t, duration_estimate_sec, config })) },
  }));
  return { id: saved.live_session.id, code: saved.live_session.room_code, title, blocks: saved.live_session.blocks };
}

export async function goLive(request: APIRequestContext, room: Room) {
  await ok(await request.post(`/api/live_sessions/${room.id}/go_live`));
}

/** A separate browser profile on a phone-sized screen: its own cookies, like a real attendee's phone. */
export async function phone(browser: Browser): Promise<{ context: BrowserContext; page: Page }> {
  const context = await browser.newContext({ ...devices['Pixel 7'] });
  return { context, page: await context.newPage() };
}

export async function joinAs(page: Page, code: string, nickname: string) {
  await page.goto(`/join/${code}`);
  await page.getByLabel('Your nickname').fill(nickname);
  await page.getByRole('button', { name: 'Join Room' }).click();
}
