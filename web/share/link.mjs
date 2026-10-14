export const publicOrigin = 'https://miulu.eonsen.app';
const kinds = new Set(['track', 'album', 'artist', 'playlist', 'lyrics']);
const sources = new Set(['netease', 'qq', 'joox', 'spotify', 'appleMusic']);
const allowed = new Set(['title', 'subtitle', 'playback', 'type', 'lyric', 'album', 'albumTitle', 'artwork', 'excerpt']);
const bytes = value => new TextEncoder().encode(value).length;
const segments = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
export const characterCount = text => [...segments.segment(text.replace(/\r\n|[\n\r\u0085\u2028\u2029]/g, ''))].length;
export function parseLink(input) {
  let url; try { url = new URL(input, publicOrigin); } catch { return null; }
  const parts = url.pathname.split('/');
  if (parts.length !== 5 || parts[1] !== 'v1' || !kinds.has(parts[2]) || !sources.has(parts[3]) || url.hash || bytes(url.href) > 8192) return null;
  let id; try { id = decodeURIComponent(parts[4]); } catch { return null; }
  if (!id || bytes(id) > 512 || id.startsWith('display:') || id.startsWith('search-track:') || /[\x00-\x1f\x7f-\x9f]/.test(id)) return null;
  const values = {};
  for (const [key, value] of url.searchParams) {
    if (!allowed.has(key) || key in values || !value) return null;
    if (key === 'excerpt') {
      if (!value.trim() || bytes(value) > 4096 || characterCount(value) > 149 || /[\x00-\x09\x0b-\x1f\x7f-\x9f]/.test(value)) return null;
    } else if (bytes(value) > (key === 'artwork' ? 2048 : 512) || /[\x00-\x1f\x7f-\x9f]/.test(value)) return null;
    values[key] = value;
  }
  if ((parts[2] === 'lyrics') !== ('excerpt' in values)) return null;
  if (values.type && (!/^\d+$/.test(values.type) || Number(values.type) > 2147483647)) return null;
  if (values.artwork) {
    try { const image = new URL(values.artwork); if (image.protocol !== 'https:' || image.username || image.password) return null; }
    catch { return null; }
  }
  return { kind: parts[2], source: parts[3], id, ...values, path: url.pathname + url.search };
}
export function originalURL(link) {
  const kind = link.kind === 'lyrics' ? 'track' : link.kind, id = encodeURIComponent(link.id);
  if (link.source === 'netease' && /^\d+$/.test(link.id)) return `https://music.163.com/#/${kind === 'track' ? 'song' : kind}?id=${id}`;
  if (link.source === 'spotify') return `https://open.spotify.com/${kind}/${id}`;
  if (link.source === 'appleMusic' && /^\d+$/.test(link.id)) return `https://music.apple.com/${kind === 'track' ? 'song' : kind}/${id}`;
  if (link.source === 'qq') return `https://y.qq.com/n/ryqq/${{track:'songDetail',album:'albumDetail',artist:'singer',playlist:'playlist'}[kind]}/${id}`;
  return null;
}
