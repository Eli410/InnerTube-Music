import { Innertube, Platform } from 'youtubei.js/web';

const pendingNetwork = new Map();
const pendingCalls = new Map();
let client;

function bytesFromBase64(value) {
  const binary = atob(value);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function bodyToBase64(body) {
  if (body == null) return null;
  if (typeof body === 'string') return btoa(unescape(encodeURIComponent(body)));
  const bytes = body instanceof ArrayBuffer ? new Uint8Array(body) : new Uint8Array(body.buffer);
  let binary = '';
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
  return btoa(binary);
}

function nativeFetch(input, init = {}) {
  // YouTube.js deliberately passes a Request plus an init object containing its
  // finalized context, headers, and body. Rebuilding from both is essential:
  // using the input Request alone drops those overrides and YouTube returns 400.
  const request = new Request(input, init);
  return request.arrayBuffer().then(body => new Promise((resolve, reject) => {
    const id = crypto.randomUUID();
    pendingNetwork.set(id, { resolve, reject });
    const headers = {};
    request.headers.forEach((value, key) => { headers[key] = value; });
    window.webkit.messageHandlers.network.postMessage({
      id,
      url: request.url,
      method: request.method,
      headers,
      body: body.byteLength ? bodyToBase64(body) : null
    });
  }));
}

window.__mbNetworkResponse = (id, response) => {
  const pending = pendingNetwork.get(id);
  if (!pending) return;
  pendingNetwork.delete(id);
  if (response.error) {
    pending.reject(new Error(response.error));
    return;
  }
  pending.resolve(new Response(bytesFromBase64(response.body || ''), {
    status: response.status,
    headers: response.headers
  }));
};

Platform.shim.eval = async data => new Function(data.output)();

function textValue(value) {
  if (value == null) return '';
  if (typeof value === 'string') return value;
  return value.text || value.toString?.() || '';
}

function thumbnailURL(item) {
  const images = item.thumbnails || item.thumbnail?.contents || item.thumbnail || [];
  const list = Array.isArray(images) ? images : images.contents || [];
  return list.at(-1)?.url || '';
}

function artistName(item) {
  if (item.artists?.length) return item.artists.map(artist => textValue(artist.name)).join(', ');
  return textValue(item.author?.name || item.author || item.subtitle || 'YouTube Music');
}

function durationSeconds(item) {
  return item.duration?.seconds || item.duration_seconds || 0;
}

async function ensureClient() {
  if (!client) {
    client = await Innertube.create({
      fetch: nativeFetch,
      generate_session_locally: true,
      enable_session_cache: false,
      client_type: 'ANDROID_MUSIC'
    });
  }
  return client;
}

async function search(query) {
  const yt = await ensureClient();
  const page = await yt.music.search(query, { type: 'song' });
  const items = page.songs?.contents || page.contents || [];
  return Array.from(items).map(item => ({
    id: item.id || item.video_id || item.endpoint?.payload?.videoId,
    title: textValue(item.title),
    artist: artistName(item),
    artworkURL: thumbnailURL(item),
    duration: durationSeconds(item)
  })).filter(item => item.id && item.title).slice(0, 30);
}

function playbackUserAgent(yt, client) {
  if (client === 'IOS') {
    return 'com.google.ios.youtube/20.11.6 (iPhone10,4; U; CPU iOS 16_7_7 like Mac OS X)';
  }
  return yt.session.user_agent || '';
}

async function streams(videoId) {
  const yt = await ensureClient();
  const errors = [];
  const clients = ['MWEB', 'IOS', 'YTMUSIC'];
  const infoByClient = new Map();
  const candidates = [];

  // Prefer YouTube-provided HLS manifests. AVPlayer can consume these directly,
  // so playback starts without downloading a complete MP4 file first.
  for (const client of clients) {
    try {
      const info = await yt.getBasicInfo(videoId, { client });
      infoByClient.set(client, info);
      const hlsURL = info.streaming_data?.hls_manifest_url;
      if (hlsURL) {
        candidates.push({
          url: hlsURL,
          mimeType: 'application/vnd.apple.mpegurl',
          bitrate: 0,
          delivery: 'hls',
          client,
          userAgent: playbackUserAgent(yt, client)
        });
      }
    } catch (error) {
      errors.push(`${client} HLS: ${error?.message || String(error)}`);
    }
  }

  // Ordinary on-demand videos do not always expose HLS. Stream the best MP4
  // audio URL directly as the compatibility fallback; native code no longer
  // downloads the entire file before constructing its AVPlayerItem.
  for (const client of clients) {
    try {
      const info = infoByClient.get(client) || await yt.getBasicInfo(videoId, { client });
      const format = info.chooseFormat({ type: 'audio', quality: 'best', format: 'mp4' });
      format.url = await format.decipher(yt.session.player);
      if (format?.url && format.mime_type?.startsWith('audio/mp4')) {
        candidates.push({
          url: format.url,
          mimeType: format.mime_type || '',
          bitrate: format.bitrate || 0,
          delivery: 'progressive',
          client,
          userAgent: playbackUserAgent(yt, client)
        });
        continue;
      }
      errors.push(`${client}: no AVPlayer-compatible MP4 audio stream`);
    } catch (error) {
      errors.push(`${client}: ${error?.message || String(error)}`);
    }
  }
  if (candidates.length) return candidates;
  throw new Error(`Unable to resolve audio. ${errors.join('; ')}`);
}

window.__mbInvoke = async (id, method, payload) => {
  try {
    const value = method === 'search' ? await search(payload.query) :
      method === 'streams' ? await streams(payload.videoId) :
      (() => { throw new Error(`Unknown bridge method: ${method}`); })();
    window.webkit.messageHandlers.bridge.postMessage({ id, value });
  } catch (error) {
    const detail = typeof error?.info === 'string' ? error.info :
      error?.info ? JSON.stringify(error.info) : '';
    window.webkit.messageHandlers.bridge.postMessage({
      id,
      error: [error?.message || String(error), detail].filter(Boolean).join('\n')
    });
  }
};

window.webkit.messageHandlers.bridge.postMessage({ event: 'ready' });
