import path from 'node:path';
import type { NextConfig } from 'next';
import bundleAnalyzer from '@next/bundle-analyzer';

// The Rails API runs on :3001 (in WSL). Proxying /api keeps the host's login cookie first-party.
const API_ORIGIN = process.env.API_ORIGIN ?? 'http://localhost:3001';

const nextConfig: NextConfig = {
  // Self-contained server (.next/standalone/server.js) for the Docker image (web/Dockerfile).
  // (Playwright's build sets NEXT_DIST_DIR and runs `next start`, which doesn't support standalone output.)
  output: process.env.NEXT_DIST_DIR ? undefined : 'standalone',
  // The Playwright run builds into its own folder so it never fights a `next dev` for .next (playwright.config.ts).
  distDir: process.env.NEXT_DIST_DIR || '.next',
  outputFileTracingRoot: path.join(__dirname),
  async redirects() {
    // Old sign-up address, and the QR target from the tech spec (3.1). Query strings like ?next= carry over.
    return [
      { source: '/signup', destination: '/start', permanent: true },
      { source: '/j/:code', destination: '/join/:code', permanent: false },
    ];
  },
  async rewrites() {
    // /cable is the Action Cable socket: Next proxies the WebSocket upgrade too, so local dev needs no
    // NEXT_PUBLIC_CABLE_URL. In staging/production kamal-proxy routes both paths to Rails before Next sees them.
    return [
      { source: '/api/:path*', destination: `${API_ORIGIN}/api/:path*` },
      { source: '/cable', destination: `${API_ORIGIN}/cable` },
    ];
  },
};

// `npm run analyze` writes treemaps to .next/analyze/ (client.html is the one that matters for phones).
const withBundleAnalyzer = bundleAnalyzer({ enabled: process.env.ANALYZE === 'true', openAnalyzer: false });

export default withBundleAnalyzer(nextConfig);
