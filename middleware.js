import { next } from '@vercel/functions';

const SUPABASE_URL = 'https://wsepbcyzwwhhfmmsjsat.supabase.co';
const SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_CjIFZ8sQSz_RESlZSBSKYQ_ayQR1B_f';
const COOKIE_NAME = 'mab-access-token';
const PRIVATE_PATHS = new Set(['/app', '/app.html', '/owner.html']);

export const config = {
  matcher: ['/', '/app', '/app.html', '/owner.html'],
};

function readCookie(request, name) {
  const cookieHeader = request.headers.get('cookie') || '';
  const item = cookieHeader.split(';').map(part => part.trim()).find(part => part.startsWith(name + '='));
  if (!item) return null;
  try { return decodeURIComponent(item.slice(name.length + 1)); }
  catch { return null; }
}

export default async function middleware(request) {
  const url = new URL(request.url);
  const headers = {
    'Referrer-Policy': 'origin-when-cross-origin',
    'X-Frame-Options': 'DENY',
    'X-Content-Type-Options': 'nosniff',
    'X-DNS-Prefetch-Control': 'on',
    'Strict-Transport-Security': 'max-age=31536000; includeSubDomains; preload',
  };

  if (PRIVATE_PATHS.has(url.pathname)) {
    const accessToken = readCookie(request, COOKIE_NAME);
    let authenticated = false;
    if (accessToken) {
      try {
        const response = await fetch(SUPABASE_URL + '/auth/v1/user', {
          headers: {
            apikey: SUPABASE_PUBLISHABLE_KEY,
            Authorization: 'Bearer ' + accessToken,
          },
        });
        authenticated = response.ok;
      } catch {
        // Fail closed if Supabase cannot confirm the session.
      }
    }

    if (!authenticated) {
      headers.Location = new URL('/?next=%2F' + encodeURIComponent(url.pathname.slice(1)), url.origin).toString();
      return new Response(null, { status: 303, headers });
    }

    if (url.pathname === '/app') {
      headers.Location = new URL('/app.html', url.origin).toString();
      return new Response(null, { status: 307, headers });
    }
  }

  return next({ headers });
}

