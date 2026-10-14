import { createServer } from 'node:http';
import { readFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { Resvg } from '@resvg/resvg-js';
import { parseLink, publicOrigin } from './link.mjs';

const logo = readFileSync(new URL('./logo.svg', import.meta.url), 'utf8');
const logoPaths = logo.match(/<path[^>]+\/>/g).join('');
const template = readFileSync(new URL('./index.html', import.meta.url), 'utf8');
const escape = text => String(text).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const cardFontPath = process.env.MIULU_CARD_FONT || (process.platform === 'darwin' ? '/System/Library/Fonts/STHeiti Medium.ttc' : '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
function wrap(text, width) {
  const result = [];
  for (const line of text.split('\n')) {
    let row = '', units = 0;
    for (const { segment } of graphemes.segment(line)) {
      const next = /^[\x20-\x7e]+$/.test(segment) ? .6 : 1;
      if (units + next > width) { result.push(row); row = ''; units = 0; }
      row += segment; units += next;
    }
    result.push(row);
  }
  return result;
}
export function renderCard(link) {
  // The server never fetches query-supplied artwork or embeds untrusted SVG.
  const lines = wrap(link.excerpt, 17);
  const title = wrap(link.title || '分享的歌曲', 27).slice(0, 2);
  const artist = wrap(link.subtitle || '', 32).slice(0, 2);
  const metaY = 60 + lines.length * 46;
  const height = metaY + 88 + title.length * 28 + artist.length * 23;
  const fontFamily = process.env.MIULU_CARD_FONT_FAMILY || (process.platform === 'darwin' ? 'Heiti SC' : 'Noto Sans CJK SC');
  const text = (value, y, size, weight = 400, opacity = 1) => `<text x="44" y="${y}" fill="white" opacity="${opacity}" font-size="${size}" font-weight="${weight}">${escape(value)}</text>`;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="720" height="${height}" viewBox="0 0 720 ${height}">
  <defs><linearGradient id="bg" x2="1" y2="1"><stop stop-color="#513126"/><stop offset=".55" stop-color="#472128"/><stop offset="1" stop-color="#130e17"/></linearGradient><radialGradient id="light" cx=".2" cy="0" r="1"><stop stop-color="#f3b85a" stop-opacity=".17"/><stop offset="1" stop-color="#f3b85a" stop-opacity="0"/></radialGradient><clipPath id="bounds"><rect width="720" height="${height}" rx="28"/></clipPath></defs>
  <rect width="720" height="${height}" rx="28" fill="url(#bg)"/>
  <rect width="720" height="${height}" fill="url(#light)" rx="28"/>
  <rect y="${metaY - 14}" width="720" height="${height}" fill="black" opacity=".18" clip-path="url(#bounds)"/>
  <g font-family="${escape(fontFamily)}">${lines.map((line, i) => text(line, 62 + i * 46, 34, 700)).join('')}

  ${title.map((line, i) => text(line, metaY + 23 + i * 28, 25, 700)).join('')}
  ${artist.map((line, i) => text(line, metaY + 23 + title.length * 28 + i * 23, 21, 400, .75)).join('')}
  <g fill="white" opacity=".6"><svg x="44" y="${height - 43}" width="25" height="18" viewBox="81 172 604 431">${logoPaths}</svg><text x="77" y="${height - 27}" font-size="19">Miulu</text></g>
  <circle cx="643" cy="${metaY + 45}" r="30" fill="white" opacity=".12"/><path d="M635 ${metaY + 33}L655 ${metaY + 45}L635 ${metaY + 57}Z" fill="white"/></g></svg>`;
  return new Resvg(svg, { font: { loadSystemFonts: !existsSync(cardFontPath), defaultFontFamily: fontFamily,
    ...(existsSync(cardFontPath) ? { fontFiles: [cardFontPath] } : {}) } }).render().asPng();
}
export function renderPage(link) {
  const url = publicOrigin + link.path;
  const image = link.kind === 'lyrics' ? `${publicOrigin}/card${link.path}` : link.artwork;
  const tags = [['og:type','music.song'], ['og:site_name','Miulu'], ['og:title', link.title || '在 Miulu 中聆听'],
    ['og:description', link.excerpt || link.subtitle || '在 Miulu 中聆听'], ['og:url',url], ['og:image',image],
    ['twitter:card', image ? 'summary_large_image' : 'summary']]
    .filter(([,value]) => value).map(([name,value]) => `<meta property="${name}" content="${escape(value)}">`).join('\n');
  return template.replace('<!-- SHARE_METADATA -->', tags);
}
const cache = new Map();
export function createShareServer() {
  return createServer((req, res) => {
    if (req.method !== 'GET' && req.method !== 'HEAD') { res.writeHead(405); res.end(); return; }
    try {
      const url = new URL(req.url, publicOrigin);
      let body, type = 'text/html; charset=utf-8';
      if (url.pathname === '/.well-known/apple-app-site-association') {
        body = readFileSync(new URL('./.well-known/apple-app-site-association', import.meta.url)); type = 'application/json';
      } else if (url.pathname === '/logo.svg') {
        body = logo; type = 'image/svg+xml';
      } else if (url.pathname === '/link.mjs') {
        body = readFileSync(new URL('./link.mjs', import.meta.url)); type = 'text/javascript; charset=utf-8';
      } else if (url.pathname === '/' || url.pathname === '/index.html') { body = template; }
      else {
        const card = url.pathname.startsWith('/card/v1/');
        const link = parseLink((card ? url.pathname.slice(5) : url.pathname) + url.search);
        if (!link || (card && link.kind !== 'lyrics')) { res.writeHead(404); res.end('分享链接不可用'); return; }
        if (card) {
          type = 'image/png';
          body = cache.get(link.path);
          if (!body) {
            body = renderCard(link);
            // Bounded cache for public previews. No user accounts or persistent uploads.
            if (cache.size >= 64) cache.delete(cache.keys().next().value);
            cache.set(link.path, body);
          }
        } else { body = renderPage(link); }
      }
      res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'public, max-age=3600',
        'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer' });
      res.end(req.method === 'HEAD' ? undefined : body);
    } catch { res.writeHead(400); res.end('分享链接不可用'); }
  });
}
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const port = Number(process.env.PORT || 8787);
  createShareServer().listen(port, process.env.HOST || '127.0.0.1', () => console.log(`Miulu share listening on ${port}`));
}
