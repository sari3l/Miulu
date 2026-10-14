import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseLink, characterCount, originalURL } from './link.mjs';
import { createShareServer, renderPage, renderCard } from './server.mjs';
const path = '/v1/lyrics/qq/mid?' + new URLSearchParams({title:'分享测试',subtitle:'Miulu',excerpt:'听见风\n看见光'});
test('link validation and route', () => {
  const link = parseLink(path);
  assert.equal(link.excerpt, '听见风\n看见光');
  assert.equal(originalURL(link), 'https://y.qq.com/n/ryqq/songDetail/mid');
  assert.equal(characterCount('👩🏽‍🚀 e\u0301，\n雨'), 5);
  for (const input of [path+'&excerpt=duplicate',path+'&time=60', '/v1/lyrics/qq/mid',
    '/v1/track/qq/mid?excerpt=text', '/v1/lyrics/qq/mid?excerpt='+'字'.repeat(150),
    path+'&artwork=file:///private/test',path+'&artwork=https://user:pass@example.com/img']) assert.equal(parseLink(input),null,input);
  assert.ok(parseLink('/v1/lyrics/qq/mid?excerpt='+'字'.repeat(149)));
});
test('server metadata escapes untrusted text, PNG is real raster data', () => {
  const link = parseLink('/v1/lyrics/qq/mid?' + new URLSearchParams({title:'"/><script>x</script>',excerpt:'<img src=x>\n文字'}));
  const html = renderPage(link);
  assert.ok(html.includes('&lt;script&gt;'));
  assert.ok(!html.includes('<script>x</script>'));
  assert.ok(html.includes('https://miulu.eonsen.app/card/v1/lyrics/qq/mid'));
  const png = renderCard(link);
  assert.deepEqual([...png.subarray(0,8)], [137,80,78,71,13,10,26,10]);
  assert.equal(png.readUInt32BE(16), 720);
});
test('HTTP landing, preview, AASA and invalid paths', async () => {
  const server = createShareServer();
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  try {
    const origin = 'http://127.0.0.1:' + server.address().port;
    const html = await fetch(origin + path); assert.equal(html.status,200); assert.ok((await html.text()).includes('og:image'));
    const png = await fetch(origin + '/card' + path); assert.equal(png.headers.get('content-type'),'image/png');
    const aasa = await fetch(origin+'/.well-known/apple-app-site-association'); assert.equal(aasa.status,200); assert.ok((await aasa.json()).applinks);
    assert.equal((await fetch(origin+'/v1/lyrics/qq/mid')).status,404);
    assert.equal((await fetch(origin+'/../../etc/passwd')).status,404);
  } finally { await new Promise(resolve => server.close(resolve)); }
});
