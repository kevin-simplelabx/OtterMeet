// Health check for kamal-proxy: a deploy only goes live once this returns 200. Prerendered at build time,
// so it proves the Next.js server is serving without touching the API.
export const dynamic = 'force-static';

export function GET() {
  return new Response('OK');
}
