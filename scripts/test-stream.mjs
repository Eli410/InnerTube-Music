import { Innertube, Platform } from 'youtubei.js/web';
import { BG, buildURL, getHeaders } from 'bgutils-js';

// The default is long enough to require the production end-of-file coverage
// probe and currently exposes an iOS HLS candidate as well.
const videoId = process.argv[2] || 'dQw4w9WgXcQ';
const productionClients = ['MWEB', 'IOS', 'YTMUSIC', 'ANDROID_VR', 'TV'];
const selectedClients = new Set(
  (process.env.INNERTUBE_MUSIC_PLAYBACK_CLIENTS || productionClients.join(','))
    .split(',')
    .map(client => client.trim())
    .filter(Boolean)
);
const clients = productionClients.filter(client => selectedClients.has(client));
const webPoRequestKey = 'O43z0dpjhgX20SCx4KAo';
const requirePo = process.env.INNERTUBE_MUSIC_REQUIRE_PO === '1';
const bridgeUserAgent = process.env.INNERTUBE_MUSIC_BRIDGE_USER_AGENT ||
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148';
const nativeUserAgents = Object.freeze({
  IOS: 'com.google.ios.youtube/20.11.6 (iPhone10,4; U; CPU iOS 16_7_7 like Mac OS X)',
  ANDROID_VR: 'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
  TV: 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version'
});

if (!clients.length) {
  throw new Error('INNERTUBE_MUSIC_PLAYBACK_CLIENTS did not select a production playback client');
}

function emit(value) {
  console.log(JSON.stringify(value));
}

function safeError(error) {
  return (error?.message || String(error))
    .replace(/https?:\/\/[^\s"'<>]+/gi, '[url]')
    .replace(/((?:po_?token|pot|integrityToken|access_token|refresh_token)\s*[=:]\s*)[^\s,;}]+/gi, '$1[redacted]')
    .slice(0, 500);
}

function requestUserAgent(request, body) {
  let clientName;
  const contentType = request.headers.get('content-type') || '';
  if (body.byteLength && contentType.toLowerCase().includes('json')) {
    try {
      clientName = JSON.parse(new TextDecoder().decode(body))
        ?.context?.client?.clientName;
    } catch {
      // Non-JSON protobuf payloads use the bridge runtime's WebKit identity.
    }
  }
  if (clientName === 'IOS' || clientName === 'iOS') return nativeUserAgents.IOS;
  if (clientName === 'ANDROID_VR') return nativeUserAgents.ANDROID_VR;
  if (['TV', 'TVHTML5', 'TVHTML5_SIMPLY', 'TVHTML5_SIMPLY_EMBEDDED_PLAYER'].includes(clientName)) {
    return nativeUserAgents.TV;
  }
  return bridgeUserAgent;
}

function requestBodyWithUserAgent(request, body, userAgent) {
  const contentType = request.headers.get('content-type') || '';
  if (!body.byteLength || !contentType.toLowerCase().includes('json')) return body;
  try {
    const payload = JSON.parse(new TextDecoder().decode(body));
    const clientName = payload?.context?.client?.clientName;
    const isNativeClient = clientName === 'IOS' || clientName === 'iOS' ||
      clientName === 'ANDROID_VR' ||
      ['TV', 'TVHTML5', 'TVHTML5_SIMPLY', 'TVHTML5_SIMPLY_EMBEDDED_PLAYER'].includes(clientName);
    if (!isNativeClient || !payload?.context?.client) return body;
    payload.context.client.userAgent = userAgent;
    return new TextEncoder().encode(JSON.stringify(payload));
  } catch {
    return body;
  }
}

const bridgedFetch = async (input, init = {}) => {
  // Match the Request reconstruction performed by the WKWebView bridge. In
  // particular, YouTube.js may pass finalized headers/body in `init` even when
  // `input` is already a Request.
  const request = new Request(input, init);
  const body = await request.arrayBuffer();
  const userAgent = requestUserAgent(request, body);
  const coherentBody = requestBodyWithUserAgent(request, body, userAgent);
  const headers = new Headers(request.headers);
  headers.delete('Content-Length');
  headers.set('User-Agent', userAgent);
  return fetch(new Request(request.url, {
    method: request.method,
    headers,
    body: coherentBody.byteLength ? coherentBody : undefined,
    redirect: request.redirect
  }));
};

Platform.shim.eval = async data => new Function(data.output)();
const youtube = await Innertube.create({
  fetch: bridgedFetch,
  generate_session_locally: true,
  enable_session_cache: false,
  client_type: 'ANDROID_MUSIC',
  user_agent: bridgeUserAgent
});

let poMinterContext;

async function loadPoInterpreter(challenge) {
  const resource = challenge.interpreter_url;
  let interpreter = resource
    ?.private_do_not_access_or_else_safe_script_wrapped_value;
  if (!interpreter) {
    let interpreterURL = resource
      ?.private_do_not_access_or_else_trusted_resource_url_wrapped_value;
    if (interpreterURL?.startsWith('//')) interpreterURL = `https:${interpreterURL}`;
    if (!interpreterURL) throw new Error('BotGuard challenge did not include its interpreter');
    const response = await bridgedFetch(interpreterURL);
    if (!response.ok) {
      await response.body?.cancel();
      throw new Error(`BotGuard interpreter returned HTTP ${response.status}`);
    }
    interpreter = await response.text();
  }
  // BotGuard's browser interpreter references `window`. This alias lets the
  // live flow execute in Node without pretending that Node supplies WKWebView's
  // DOM or browser signals; that remaining gap is reported in every run.
  if (typeof globalThis.window === 'undefined') globalThis.window = globalThis;
  if (interpreter) new Function(interpreter)();
  if (!globalThis[challenge.global_name]) {
    throw new Error('BotGuard interpreter did not initialize');
  }
}

async function createPoMinterContext(yt) {
  // This intentionally mirrors WebBridge/index.js: same att/get client and
  // engagement type, same BotGuard snapshot, and same GenerateIT request. The
  // remaining unavoidable gap is that BotGuard observes Node rather than the
  // app's WKWebView environment; the summary reports that distinction.
  const attestation = await yt.actions.execute('/att/get', {
    parse: true,
    client: 'MWEB',
    engagementType: 'ENGAGEMENT_TYPE_UNBOUND'
  });
  const challenge = attestation?.bg_challenge;
  if (!challenge?.program || !challenge.global_name) {
    throw new Error('YouTube did not return a usable BotGuard attestation challenge');
  }
  await loadPoInterpreter(challenge);

  const botguard = await BG.BotGuardClient.create({
    program: challenge.program,
    globalName: challenge.global_name,
    globalObj: globalThis
  });
  const webPoSignalOutput = [];
  const snapshot = await botguard.snapshot({ webPoSignalOutput });
  const endpointFailures = [];
  let data;
  let integrityEndpoint;
  for (const endpoint of [
    { name: 'WAA', useYouTubeAPI: false },
    { name: 'YOUTUBE', useYouTubeAPI: true }
  ]) {
    try {
      const response = await bridgedFetch(buildURL('GenerateIT', endpoint.useYouTubeAPI), {
        method: 'POST',
        headers: getHeaders(),
        body: JSON.stringify([webPoRequestKey, snapshot])
      });
      if (!response.ok) {
        await response.body?.cancel();
        endpointFailures.push(`${endpoint.name} returned HTTP ${response.status}`);
        continue;
      }
      const candidate = await response.json();
      if (Array.isArray(candidate) && typeof candidate[0] === 'string' && candidate[0]) {
        data = candidate;
        integrityEndpoint = endpoint.name;
        break;
      }
      const shape = Array.isArray(candidate) ?
        `array; length=${candidate.length}; types=${candidate.slice(0, 6).map(value => {
          if (value === null) return 'null';
          if (Array.isArray(value)) return 'array';
          return typeof value;
        }).join(',')}` :
        (candidate === null ? 'null' : typeof candidate);
      endpointFailures.push(`${endpoint.name} response shape=${shape}`);
    } catch (error) {
      endpointFailures.push(`${endpoint.name} failed: ${safeError(error)}`);
    }
  }
  if (!data) {
    await botguard.shutdown().catch(() => {});
    throw new Error(
      `BotGuard integrity response did not contain a token; ${endpointFailures.join('; ')}`
    );
  }

  const integrityTokenData = {
    integrityToken: data[0],
    estimatedTtlSecs: data[1],
    mintRefreshThreshold: data[2],
    websafeFallbackToken: data[3]
  };
  const minter = await BG.WebPoMinter.create(integrityTokenData, webPoSignalOutput);
  return {
    botguard,
    minter,
    visitorData: yt.session.context?.client?.visitorData,
    integrityEndpoint
  };
}

function playbackUserAgent(client) {
  switch (client) {
    case 'IOS':
      return nativeUserAgents.IOS;
    case 'ANDROID_VR':
      return nativeUserAgents.ANDROID_VR;
    case 'TV':
      return nativeUserAgents.TV;
    default:
      return youtube.session.user_agent || bridgeUserAgent;
  }
}

function playbackHeaders(client, range) {
  const headers = {
    'User-Agent': playbackUserAgent(client),
    Origin: 'https://www.youtube.com',
    Referer: 'https://www.youtube.com/',
    'Accept-Encoding': 'identity'
  };
  if (range) headers.Range = range;
  return headers;
}

function urlWithPoToken(value, poToken) {
  if (!poToken) return value;
  const url = new URL(value);
  url.searchParams.set('pot', poToken);
  return url.toString();
}

function mediaTokenVariants(client, videoPoToken, visitorPoToken) {
  if (client !== 'MWEB' && client !== 'YTMUSIC') {
    return [{ binding: 'NONE', token: undefined }];
  }
  const variants = [];
  if (videoPoToken) variants.push({ binding: 'VIDEO', token: videoPoToken });
  if (visitorPoToken) variants.push({ binding: 'SESSION', token: visitorPoToken });
  return variants;
}

async function readAtMost(response, limit) {
  if (!response.body) return { bytes: 0, complete: true, truncated: false };
  const reader = response.body.getReader();
  let bytes = 0;
  let complete = false;
  try {
    while (bytes <= limit) {
      const chunk = await reader.read();
      if (chunk.done) {
        complete = true;
        break;
      }
      bytes += chunk.value?.byteLength || 0;
      if (bytes > limit) break;
    }
  } finally {
    if (!complete) await reader.cancel().catch(() => {});
  }
  return {
    bytes: Math.min(bytes, limit),
    complete,
    truncated: !complete
  };
}

function parseContentRange(value) {
  const match = /^bytes (\d+)-(\d+)\/(\d+)$/i.exec(value || '');
  if (!match) return undefined;
  return {
    start: Number(match[1]),
    end: Number(match[2]),
    total: Number(match[3])
  };
}

async function fetchRange(url, client, start, end) {
  const response = await fetch(url, {
    headers: playbackHeaders(client, `bytes=${start}-${end}`)
  });
  const expectedBytes = end - start + 1;
  const body = await readAtMost(response, expectedBytes + 1);
  return {
    status: response.status,
    contentType: response.headers.get('content-type'),
    contentRange: response.headers.get('content-range'),
    bytes: body.bytes,
    complete: body.complete,
    truncated: body.truncated
  };
}

function resolvedContentLength(url, declaredLength, firstRange) {
  const range = parseContentRange(firstRange.contentRange);
  if (range?.total > 0) return range.total;
  const declared = Number(declaredLength);
  if (Number.isSafeInteger(declared) && declared > 0) return declared;
  const queryLength = Number(new URL(url).searchParams.get('clen'));
  return Number.isSafeInteger(queryLength) && queryLength > 0 ? queryLength : 0;
}

function exactRange(result, start, end, total) {
  const parsed = parseContentRange(result.contentRange);
  return result.status === 206 &&
    parsed?.start === start &&
    parsed?.end === end &&
    parsed?.total === total &&
    result.complete &&
    result.bytes === end - start + 1;
}

async function validateProgressive(url, client, declaredLength) {
  const initialStart = 0;
  const initialEnd = 1_023;
  const initial = await fetchRange(url, client, initialStart, initialEnd);
  const contentLength = resolvedContentLength(url, declaredLength, initial);
  const initialValid = contentLength > initialEnd &&
    exactRange(initial, initialStart, initialEnd, contentLength);

  let far;
  let farValid = true;
  if (contentLength > 1_048_576) {
    const end = contentLength - 1;
    const start = Math.max(1_048_576, end - 1_023);
    const result = await fetchRange(url, client, start, end);
    farValid = exactRange(result, start, end, contentLength);
    far = {
      required: true,
      start,
      end,
      status: result.status,
      contentType: result.contentType,
      contentRange: result.contentRange,
      bytes: result.bytes,
      valid: farValid
    };
  } else {
    far = { required: false, valid: contentLength > 0 };
    farValid = far.valid;
  }

  return {
    ok: initialValid && farValid,
    contentLength,
    initial: {
      status: initial.status,
      contentType: initial.contentType,
      contentRange: initial.contentRange,
      bytes: initial.bytes,
      valid: initialValid
    },
    far
  };
}

function attributeValue(line, name) {
  const match = new RegExp(`(?:^|,)${name}=(?:"([^"]*)"|([^,]*))`, 'i').exec(
    line.slice(line.indexOf(':') + 1)
  );
  return match?.[1] ?? match?.[2];
}

function nextURI(lines, index) {
  for (let i = index + 1; i < lines.length; i += 1) {
    if (lines[i] && !lines[i].startsWith('#')) return lines[i];
  }
  return undefined;
}

function playlistTarget(text) {
  const lines = text.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  if (lines[0] !== '#EXTM3U') throw new Error('HLS response was not an M3U8 playlist');

  const completeSegments = [];
  let expectsSegment = false;
  let gap = false;
  for (const line of lines) {
    if (line.startsWith('#EXTINF')) {
      expectsSegment = true;
    } else if (line === '#EXT-X-GAP') {
      gap = true;
    } else if (!line.startsWith('#') && expectsSegment) {
      if (!gap) completeSegments.push(line);
      expectsSegment = false;
      gap = false;
    }
  }
  if (completeSegments.length) {
    // Mirror the app's coverage check by validating later timeline media, not
    // only the first segment that may sit inside a GVS grace window.
    return { kind: 'segment', uri: completeSegments.at(-1) };
  }

  const partialSegments = [];
  for (const line of lines) {
    if (line.startsWith('#EXT-X-PART:')) {
      const uri = attributeValue(line, 'URI');
      if (uri && attributeValue(line, 'GAP') !== 'YES') partialSegments.push(uri);
    }
  }
  if (partialSegments.length) return { kind: 'segment', uri: partialSegments.at(-1) };
  for (const line of lines) {
    if (line.startsWith('#EXT-X-MEDIA:') && attributeValue(line, 'TYPE') === 'AUDIO') {
      const uri = attributeValue(line, 'URI');
      if (uri) return { kind: 'playlist', uri };
    }
  }
  for (let i = 0; i < lines.length; i += 1) {
    if (lines[i].startsWith('#EXT-X-STREAM-INF:')) {
      const uri = nextURI(lines, i);
      if (uri) return { kind: 'playlist', uri };
    }
  }

  const firstURI = lines.find(line => !line.startsWith('#'));
  if (firstURI && lines.some(line => line.startsWith('#EXT-X-TARGETDURATION:'))) {
    return { kind: 'segment', uri: firstURI };
  }
  if (firstURI) return { kind: 'playlist', uri: firstURI };
  throw new Error('HLS playlist did not contain a media playlist or segment');
}

async function validateHls(url, client) {
  let manifestURL = url;
  const manifests = [];
  for (let depth = 0; depth < 4; depth += 1) {
    // Unlike the old probe, manifests are fetched normally. Only the selected
    // media segment below receives a bounded byte-range request.
    const response = await fetch(manifestURL, {
      headers: playbackHeaders(client)
    });
    const contentType = response.headers.get('content-type');
    if (!response.ok) {
      await response.body?.cancel();
      return {
        ok: false,
        manifests: [...manifests, { status: response.status, contentType, bytes: 0 }],
        error: `HLS manifest returned HTTP ${response.status}`
      };
    }
    const text = await response.text();
    manifests.push({
      status: response.status,
      contentType,
      bytes: Buffer.byteLength(text)
    });
    const target = playlistTarget(text);
    const targetURL = new URL(target.uri, response.url || manifestURL).toString();
    if (target.kind === 'playlist') {
      manifestURL = targetURL;
      continue;
    }

    const segment = await fetchRange(targetURL, client, 0, 1_023);
    const parsedRange = parseContentRange(segment.contentRange);
    const segmentRangeValid = segment.status === 200 || (
      segment.status === 206 &&
      parsedRange?.start === 0 &&
      parsedRange?.end === 1_023 &&
      segment.complete &&
      segment.bytes === 1_024
    );
    const normalizedType = (segment.contentType || '').toLowerCase();
    const mediaTypeValid = !normalizedType.includes('mpegurl') &&
      !normalizedType.includes('text/html') &&
      !normalizedType.includes('application/json');
    return {
      ok: segment.status >= 200 && segment.status < 300 &&
        segment.bytes > 0 && segmentRangeValid && mediaTypeValid,
      manifests,
      segment: {
        status: segment.status,
        contentType: segment.contentType,
        contentRange: segment.contentRange,
        bytes: segment.bytes,
        truncated: segment.truncated,
        rangeValid: segmentRangeValid,
        mediaTypeValid
      }
    };
  }
  return {
    ok: false,
    manifests,
    error: 'HLS playlist nesting exceeded the test limit'
  };
}

emit({
  event: 'configuration',
  videoId,
  clients,
  requirePo,
  poRuntime: {
    flowMatchesProduction: true,
    browserSignalsMatchProduction: false,
    environment: 'node'
  }
});

let videoPoToken;
let visitorPoToken;
let poError;
let visitorBindingApplicable = false;
try {
  poMinterContext = await createPoMinterContext(youtube);
  videoPoToken = await poMinterContext.minter.mintAsWebsafeString(videoId);
  const visitorData = poMinterContext.visitorData;
  visitorBindingApplicable = Boolean(visitorData && visitorData !== videoId);
  if (visitorBindingApplicable) {
    visitorPoToken = await poMinterContext.minter.mintAsWebsafeString(visitorData);
  }
} catch (error) {
  poError = safeError(error);
}

emit({
  event: 'po',
  status: videoPoToken && (!visitorBindingApplicable || visitorPoToken) ? 'ready' :
    videoPoToken ? 'partial' : 'unavailable',
  videoBindingMinted: Boolean(videoPoToken),
  sessionBindingApplicable: visitorBindingApplicable,
  sessionBindingMinted: Boolean(visitorPoToken),
  integrityEndpoint: poMinterContext?.integrityEndpoint,
  error: poError
});

const hlsClients = clients;
const progressiveClients = (videoPoToken ?
  ['MWEB', 'IOS', 'YTMUSIC', 'ANDROID_VR', 'TV'] :
  ['IOS', 'YTMUSIC', 'MWEB', 'ANDROID_VR', 'TV'])
  .filter(client => selectedClients.has(client));
const infoByClient = new Map();

async function infoFor(client) {
  if (infoByClient.has(client)) return infoByClient.get(client);
  const isWebClient = client === 'MWEB' || client === 'YTMUSIC';
  let playerPoToken;
  if (isWebClient && videoPoToken) {
    playerPoToken = await poMinterContext.minter.mintAsWebsafeString(videoId);
  }
  const info = await youtube.getBasicInfo(videoId, playerPoToken ? {
    client,
    po_token: playerPoToken
  } : { client });
  infoByClient.set(client, info);
  return info;
}

let testedCandidates = 0;
let passedCandidates = 0;
const bindingStats = {
  VIDEO: { tested: 0, passed: 0 },
  SESSION: { tested: 0, passed: 0 }
};

function recordCandidate(binding, passed) {
  testedCandidates += 1;
  if (passed) passedCandidates += 1;
  if (bindingStats[binding]) {
    bindingStats[binding].tested += 1;
    if (passed) bindingStats[binding].passed += 1;
  }
}

for (const client of hlsClients) {
  const variants = mediaTokenVariants(client, videoPoToken, visitorPoToken);
  if (!variants.length) {
    emit({
      event: 'resolution',
      client,
      delivery: 'hls',
      status: 'skipped',
      reason: 'no-usable-gvs-po-token'
    });
    continue;
  }
  try {
    const info = await infoFor(client);
    const hlsURL = info.streaming_data?.hls_manifest_url;
    if (!hlsURL) {
      emit({ event: 'resolution', client, delivery: 'hls', status: 'unavailable' });
      continue;
    }
    for (const { binding, token } of variants) {
      const candidate = binding === 'NONE' ? client : `${client}-${binding}`;
      try {
        const result = await validateHls(urlWithPoToken(hlsURL, token), client);
        recordCandidate(binding, result.ok);
        emit({
          event: 'candidate',
          candidate,
          client,
          binding,
          delivery: 'hls',
          status: result.ok ? 'passed' : 'failed',
          ...result
        });
      } catch (error) {
        recordCandidate(binding, false);
        emit({
          event: 'candidate',
          candidate,
          client,
          binding,
          delivery: 'hls',
          status: 'failed',
          error: safeError(error)
        });
      }
    }
  } catch (error) {
    emit({
      event: 'resolution',
      client,
      delivery: 'hls',
      status: 'failed',
      error: safeError(error)
    });
  }
}

for (const client of progressiveClients) {
  const variants = mediaTokenVariants(client, videoPoToken, visitorPoToken);
  if (!variants.length) {
    emit({
      event: 'resolution',
      client,
      delivery: 'progressive',
      status: 'skipped',
      reason: 'no-usable-gvs-po-token'
    });
    continue;
  }
  try {
    const info = await infoFor(client);
    const format = info.chooseFormat({ type: 'audio', quality: 'best', format: 'mp4' });
    format.url = await format.decipher(youtube.session.player);
    if (!format?.url || !format.mime_type?.startsWith('audio/mp4')) {
      emit({ event: 'resolution', client, delivery: 'progressive', status: 'unavailable' });
      continue;
    }
    for (const { binding, token } of variants) {
      const candidate = binding === 'NONE' ? client : `${client}-${binding}`;
      try {
        const result = await validateProgressive(
          urlWithPoToken(format.url, token),
          client,
          format.content_length
        );
        recordCandidate(binding, result.ok);
        emit({
          event: 'candidate',
          candidate,
          client,
          binding,
          delivery: 'progressive',
          status: result.ok ? 'passed' : 'failed',
          itag: format.itag,
          mimeType: format.mime_type,
          bitrate: format.bitrate,
          ...result
        });
      } catch (error) {
        recordCandidate(binding, false);
        emit({
          event: 'candidate',
          candidate,
          client,
          binding,
          delivery: 'progressive',
          status: 'failed',
          error: safeError(error)
        });
      }
    }
  } catch (error) {
    emit({
      event: 'resolution',
      client,
      delivery: 'progressive',
      status: 'failed',
      error: safeError(error)
    });
  }
}

const poRequirementPassed = Boolean(videoPoToken) &&
  (!visitorBindingApplicable || Boolean(visitorPoToken));
const passed = passedCandidates > 0 && (!requirePo || poRequirementPassed);
const summaryStatus = passed ?
  (poRequirementPassed ? 'passed' : 'playback-passed-po-unverified') :
  'failed';
emit({
  event: 'summary',
  status: summaryStatus,
  testedCandidates,
  passedCandidates,
  poRequirementPassed,
  bindingStats,
  limitations: [
    'BotGuard sees Node runtime signals, not the production WKWebView environment.',
    'A successful live candidate validates this session only; YouTube can vary protection by video, account, region, and time.'
  ]
});

try {
  await poMinterContext?.botguard?.shutdown();
} catch {
  // Shutdown is cleanup only and must not change the test result.
}

if (!passed) process.exitCode = 1;
