import { Innertube, Platform } from 'youtubei.js/web';
import { writeFileSync } from 'node:fs';

const query = process.argv.slice(2).join(' ') || 'Chill mix';
const requests = [];

// Mirrors the app bridge: materialize the final Request, transfer its body and
// headers across a boundary, reconstruct it, and perform the native-side fetch.
const bridgedFetch = async (input, init = {}) => {
  const request = new Request(input, init);
  const body = await request.arrayBuffer();
  const headers = Object.fromEntries(request.headers.entries());
  requests.push({
    method: request.method,
    url: request.url,
    contentType: headers['content-type'],
    bodyBytes: body.byteLength
  });

  if (process.env.MB_CAPTURE_PATH && request.url.includes('/youtubei/v1/search')) {
    writeFileSync(process.env.MB_CAPTURE_PATH, JSON.stringify({
      url: request.url,
      method: request.method,
      headers,
      body: Buffer.from(body).toString('base64')
    }));
  }

  const relayedRequest = new Request(request.url, {
    method: request.method,
    headers,
    body: body.byteLength ? body : undefined,
    redirect: request.redirect
  });
  return fetch(relayedRequest);
};

Platform.shim.eval = async data => new Function(data.output)();

const youtube = await Innertube.create({
  fetch: bridgedFetch,
  generate_session_locally: true,
  enable_session_cache: false,
  client_type: 'ANDROID_MUSIC',
  retrieve_player: false
});

const page = await youtube.music.search(query, { type: 'song' });
const songs = page.songs?.contents || [];
if (!songs.length) throw new Error('Search returned no songs.');

const searchRequest = requests.find(request => request.url.includes('/youtubei/v1/search'));
if (!searchRequest?.contentType?.startsWith('application/json') || !searchRequest.bodyBytes) {
  throw new Error(`Invalid bridged search request: ${JSON.stringify(searchRequest)}`);
}

console.log(JSON.stringify({
  query,
  count: songs.length,
  request: searchRequest,
  firstResult: {
    id: songs[0].id,
    title: songs[0].title,
    artist: songs[0].artists?.map(artist => artist.name).join(', ')
  }
}, null, 2));
