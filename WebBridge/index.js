import { Innertube, Platform } from 'youtubei.js/web';
import { BG } from 'bgutils-js';

const pendingNetwork = new Map();
const pendingCalls = new Map();
const pendingPoTokens = new Map();
const poTokens = new Map();
const webPoRequestKey = 'O43z0dpjhgX20SCx4KAo';
let client;
let poChallengePromise;
let poTokenQueue = Promise.resolve();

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
      body: body.byteLength ? bodyToBase64(body) : null,
      userAgent: navigator.userAgent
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
      client_type: 'ANDROID_MUSIC',
      user_agent: navigator.userAgent
    });
  }
  return client;
}

function poConfig(identifier) {
  return {
    fetch: nativeFetch,
    globalObj: globalThis,
    identifier,
    requestKey: webPoRequestKey
  };
}

async function ensurePoChallenge() {
  if (!poChallengePromise) {
    poChallengePromise = (async () => {
      const challenge = await BG.Challenge.create(poConfig('challenge'));
      if (!challenge?.program || !challenge.globalName) {
        throw new Error('YouTube did not return a usable BotGuard challenge');
      }

      let interpreter = challenge.interpreterJavascript
        ?.privateDoNotAccessOrElseSafeScriptWrappedValue;
      if (!interpreter && !globalThis[challenge.globalName]) {
        let interpreterURL = challenge.interpreterJavascript
          ?.privateDoNotAccessOrElseTrustedResourceUrlWrappedValue;
        if (interpreterURL?.startsWith('//')) interpreterURL = `https:${interpreterURL}`;
        if (!interpreterURL) throw new Error('BotGuard challenge did not include its interpreter');
        const response = await nativeFetch(interpreterURL);
        if (!response.ok) {
          throw new Error(`BotGuard interpreter returned HTTP ${response.status}`);
        }
        interpreter = await response.text();
      }
      if (interpreter) new Function(interpreter)();

      if (!globalThis[challenge.globalName]) {
        throw new Error('BotGuard interpreter did not initialize');
      }
      return challenge;
    })().catch(error => {
      poChallengePromise = undefined;
      throw error;
    });
  }
  return poChallengePromise;
}

async function mintPoToken(videoId) {
  let lastError;
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const challenge = await ensurePoChallenge();
      const result = await BG.PoToken.generate({
        program: challenge.program,
        globalName: challenge.globalName,
        bgConfig: poConfig(videoId)
      });
      const ttlSeconds = Math.max(60, result.integrityTokenData?.estimatedTtlSecs || 600);
      poTokens.set(videoId, {
        value: result.poToken,
        expiresAt: Date.now() + Math.max(60, ttlSeconds - 60) * 1000
      });
      return result.poToken;
    } catch (error) {
      lastError = error;
      poChallengePromise = undefined;
    }
  }
  throw lastError;
}

function poTokenFor(videoId) {
  const cached = poTokens.get(videoId);
  if (cached && cached.expiresAt > Date.now()) return Promise.resolve(cached.value);
  if (pendingPoTokens.has(videoId)) return pendingPoTokens.get(videoId);

  const pending = poTokenQueue.then(() => mintPoToken(videoId));
  poTokenQueue = pending.catch(() => {});
  pendingPoTokens.set(videoId, pending);
  pending.then(
    () => pendingPoTokens.delete(videoId),
    () => pendingPoTokens.delete(videoId)
  );
  return pending;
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
  switch (client) {
    case 'IOS':
      return 'com.google.ios.youtube/20.11.6 (iPhone10,4; U; CPU iOS 16_7_7 like Mac OS X)';
    case 'ANDROID_VR':
      return 'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';
    case 'TV':
      return 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';
    default:
      return navigator.userAgent || yt.session.user_agent || '';
  }
}

function urlWithPoToken(value, poToken) {
  if (!poToken || /[?&]pot=/.test(value)) return value;
  const separator = value.includes('?') ? '&' : '?';
  return `${value}${separator}pot=${encodeURIComponent(poToken)}`;
}

async function streams(videoId) {
  const yt = await ensureClient();
  const errors = [];
  let poToken;
  try {
    poToken = await poTokenFor(videoId);
  } catch (error) {
    errors.push(`PO token: ${error?.message || String(error)}`);
  }

  const hlsClients = ['MWEB', 'IOS', 'YTMUSIC', 'ANDROID_VR', 'TV'];
  const progressiveClients = poToken ?
    ['MWEB', 'ANDROID_VR', 'TV', 'IOS', 'YTMUSIC'] :
    ['ANDROID_VR', 'TV', 'MWEB', 'IOS', 'YTMUSIC'];
  const infoByClient = new Map();
  const candidates = [];

  const infoFor = async playbackClient => {
    if (infoByClient.has(playbackClient)) return infoByClient.get(playbackClient);
    const options = playbackClient === 'MWEB' && poToken ?
      { client: playbackClient, po_token: poToken } :
      { client: playbackClient };
    const info = await yt.getBasicInfo(videoId, options);
    infoByClient.set(playbackClient, info);
    return info;
  };

  // Prefer YouTube-provided HLS manifests. AVPlayer can consume these directly,
  // so playback starts without downloading a complete MP4 file first.
  for (const client of hlsClients) {
    try {
      const info = await infoFor(client);
      const hlsURL = info.streaming_data?.hls_manifest_url;
      if (hlsURL) {
        candidates.push({
          url: client === 'MWEB' ? urlWithPoToken(hlsURL, poToken) : hlsURL,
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
  for (const client of progressiveClients) {
    try {
      const info = await infoFor(client);
      const format = info.chooseFormat({ type: 'audio', quality: 'best', format: 'mp4' });
      format.url = await format.decipher(yt.session.player);
      if (client === 'MWEB') format.url = urlWithPoToken(format.url, poToken);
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
