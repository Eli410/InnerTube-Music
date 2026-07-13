import { Innertube, Platform } from 'youtubei.js/web';

const videoId = process.argv[2] || 'b2je8uBlgFM';
const clients = (process.env.MB_PLAYBACK_CLIENTS || 'MWEB,IOS,YTMUSIC,TV,WEB,ANDROID,ANDROID_VR,YTMUSIC_ANDROID')
  .split(',');

const bridgedFetch = async (input, init = {}) => {
  const request = new Request(input, init);
  const body = await request.arrayBuffer();
  const response = await fetch(new Request(request.url, {
    method: request.method,
    headers: Object.fromEntries(request.headers.entries()),
    body: body.byteLength ? body : undefined,
    redirect: request.redirect
  }));
  if (!response.ok) {
    console.error(`${request.method} ${request.url} -> ${response.status} ${(await response.clone().text()).slice(0, 500)}`);
  }
  return response;
};

Platform.shim.eval = async data => new Function(data.output)();
const youtube = await Innertube.create({
  fetch: bridgedFetch,
  generate_session_locally: true,
  enable_session_cache: false,
  client_type: 'ANDROID_MUSIC'
});

let succeeded = false;
for (const client of clients) {
  try {
    const info = await youtube.getBasicInfo(videoId, { client });
    const hlsURL = info.streaming_data?.hls_manifest_url;
    if (hlsURL) {
      const hlsResponse = await fetch(hlsURL);
      console.log(JSON.stringify({
        client,
        delivery: 'hls',
        hlsHTTPStatus: hlsResponse.status,
        hlsContentType: hlsResponse.headers.get('content-type'),
        hlsBytes: (await hlsResponse.arrayBuffer()).byteLength
      }));
      succeeded = hlsResponse.ok;
      continue;
    }

    const format = info.chooseFormat({ type: 'audio', quality: 'best', format: 'mp4' });
    format.url = await format.decipher(youtube.session.player);
    console.log(JSON.stringify({
      client,
      delivery: 'progressive',
      status: 'ok',
      itag: format.itag,
      mimeType: format.mime_type,
      bitrate: format.bitrate,
      hasURL: Boolean(format.url)
    }));
    const mediaResponse = await fetch(format.url, {
      headers: { Range: 'bytes=0-1023' }
    });
    console.log(JSON.stringify({
      client,
      mediaStatus: mediaResponse.status,
      contentType: mediaResponse.headers.get('content-type'),
      contentRange: mediaResponse.headers.get('content-range'),
      bytes: (await mediaResponse.arrayBuffer()).byteLength
    }));
    succeeded = true;
  } catch (error) {
    console.log(JSON.stringify({
      client,
      status: 'failed',
      error: error?.message || String(error),
      detail: error?.info
    }));
  }
}

if (!succeeded) process.exitCode = 1;
