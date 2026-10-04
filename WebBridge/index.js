import { Innertube, Platform } from 'youtubei.js/web';
import { BG, buildURL, getHeaders } from 'bgutils-js';
import { resolveTrackArtists } from './artist-resolution.js';
import { AutomixSessionManager } from './automix-session.js';
import { songRadio } from './song-radio.js';
import { CatalogSearchManager } from './catalog-search.js';
import {
  albumPageMetadata,
  artistPageMetadata,
  artistPageSummary,
  playlistCreatorNames,
  playlistPageMetadata,
  playlistTrackArtistOverride,
  playlistTrackNeedsArtistEnrichment,
  playlistTrackShouldSearchArtist,
  playlistSummaries,
  rankArtistTracksByViews,
  relevantArtistSummaries,
  recommendationTracks,
  searchTracksInSourceOrder,
  topSearchTrackItems,
  trackMetadata
} from './metadata.js';
import {
  normalizeSearchSuggestionQuery,
  normalizeSearchSuggestions,
  searchSuggestionKey
} from './search-suggestions.js';
import {
  allUsableClientsReportUnavailable,
  asVideoUnavailableError,
  isVideoUnavailableError,
  selectPlaybackFallbackCandidates
} from './playback-fallback.js';
import { playbackLoudnessDb } from './playback-loudness.js';

const pendingNetwork = new Map();
const pendingCalls = new Map();
const pendingSearchSuggestionRequests = new Map();
const searchSuggestionCache = new Map();
const searchSuggestionCacheTTL = 5 * 60 * 1000;
const searchSuggestionCacheLimit = 40;
const searchCategoryTimeoutMilliseconds = 25_000;
const topSearchTrackSupplementLimit = 8;
const playbackFallbackSearchTimeoutMilliseconds = 4_000;
const playlistContinuationTimeoutMilliseconds = 15_000;
const playlistArtistSearchTimeoutMilliseconds = 10_000;
const playlistArtistSearchBatchTimeoutMilliseconds = 15_000;
const playlistArtistSearchConcurrency = 4;
const playlistArtistOverrideCacheLimit = 1_000;
const playlistDetailTrackLimit = 500;
const webPoRequestKey = 'O43z0dpjhgX20SCx4KAo';
const nativeUserAgents = Object.freeze({
  IOS: 'com.google.ios.youtube/20.11.6 (iPhone10,4; U; CPU iOS 16_7_7 like Mac OS X)',
  ANDROID_VR: 'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
  TV: 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version'
});

let sessionGeneration = 0;

function newSessionState(visitorData) {
  return {
    generation: sessionGeneration,
    visitorData,
    client: undefined,
    clientPromise: undefined,
    playbackSearchClient: undefined,
    playbackSearchClientPromise: undefined,
    pendingPoTokens: new Map(),
    poTokens: new Map(),
    poMinterContext: undefined,
    poMinterPromise: undefined,
    poMinterFailure: undefined,
    poMinterRetryAt: 0,
    poTokenQueue: Promise.resolve(),
    playlistArtistOverrides: new Map(),
    playbackAliases: new Map(),
    automixSessionManager: undefined,
    catalogSearchManager: undefined
  };
}

let sessionState = newSessionState();

class StaleSessionError extends Error {
  constructor() {
    super('Playback session was refreshed while this request was running');
    this.name = 'StaleSessionError';
  }
}

class IntegrityTokenUnavailableError extends Error {
  constructor(message) {
    super(message);
    this.name = 'IntegrityTokenUnavailableError';
  }
}

function assertCurrentSession(state) {
  if (state !== sessionState) throw new StaleSessionError();
}

function shutdownPoContext(context) {
  if (!context?.botguard) return;
  context.botguard.shutdown().catch(() => {});
}

function resetSessionState() {
  const previous = sessionState;
  const visitorData = previous.client?.session.context?.client?.visitorData ||
    previous.poMinterContext?.visitorData ||
    previous.visitorData;
  sessionGeneration += 1;
  sessionState = newSessionState(visitorData);
  shutdownPoContext(previous.poMinterContext);
  return sessionState;
}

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

function requestClientName(request, body) {
  const contentType = request.headers.get('content-type') || '';
  if (!body.byteLength || !contentType.toLowerCase().includes('json')) return undefined;
  try {
    const payload = JSON.parse(new TextDecoder().decode(body));
    const name = payload?.context?.client?.clientName;
    return typeof name === 'string' ? name : undefined;
  } catch {
    return undefined;
  }
}

function nativeUserAgent(clientName) {
  switch (clientName) {
    case 'IOS':
    case 'iOS':
      return nativeUserAgents.IOS;
    case 'ANDROID_VR':
      return nativeUserAgents.ANDROID_VR;
    case 'TVHTML5':
    case 'TV':
    case 'TVHTML5_SIMPLY':
    case 'TVHTML5_SIMPLY_EMBEDDED_PLAYER':
      return nativeUserAgents.TV;
    default:
      return undefined;
  }
}

function requestUserAgent(request, body) {
  return nativeUserAgent(requestClientName(request, body)) ||
    // Web, MWEB, WEB_REMIX (YTMUSIC), ANDROID_MUSIC, and BotGuard
    // requests must stay coherent with the actual WebKit session.
    navigator.userAgent || '';
}

function requestBodyWithUserAgent(request, body, userAgent) {
  const clientName = requestClientName(request, body);
  if (!nativeUserAgent(clientName)) return body;
  try {
    const payload = JSON.parse(new TextDecoder().decode(body));
    if (!payload?.context?.client) return body;
    payload.context.client.userAgent = userAgent;
    return new TextEncoder().encode(JSON.stringify(payload));
  } catch {
    return body;
  }
}

function nativeFetch(input, init = {}) {
  // YouTube.js deliberately passes a Request plus an init object containing its
  // finalized context, headers, and body. Rebuilding from both is essential:
  // using the input Request alone drops those overrides and YouTube returns 400.
  const request = new Request(input, init);
  return request.arrayBuffer().then(body => new Promise((resolve, reject) => {
    const userAgent = requestUserAgent(request, body);
    const coherentBody = requestBodyWithUserAgent(request, body, userAgent);
    const id = crypto.randomUUID();
    pendingNetwork.set(id, { resolve, reject });
    const headers = {};
    request.headers.forEach((value, key) => { headers[key] = value; });
    delete headers['content-length'];
    window.webkit.messageHandlers.network.postMessage({
      id,
      url: request.url,
      method: request.method,
      headers,
      body: coherentBody.byteLength ? bodyToBase64(coherentBody) : null,
      userAgent
    });
  }));
}

window.__innerTubeMusicNetworkResponse = (id, response) => {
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

function ensureClient(state = sessionState) {
  assertCurrentSession(state);
  if (state.client) return Promise.resolve(state.client);
  if (!state.clientPromise) {
    const pending = Innertube.create({
      fetch: nativeFetch,
      generate_session_locally: true,
      enable_session_cache: false,
      client_type: 'ANDROID_MUSIC',
      user_agent: navigator.userAgent,
      ...(state.visitorData ? { visitor_data: state.visitorData } : {})
    }).then(value => {
      assertCurrentSession(state);
      state.visitorData = value.session.context?.client?.visitorData || state.visitorData;
      state.client = value;
      return value;
    });
    state.clientPromise = pending;
    const clearPending = () => {
      if (state.clientPromise === pending) state.clientPromise = undefined;
    };
    pending.then(clearPending, clearPending);
  }
  return state.clientPromise;
}

function ensurePlaybackSearchClient(state = sessionState) {
  assertCurrentSession(state);
  if (state.playbackSearchClient) return Promise.resolve(state.playbackSearchClient);
  if (!state.playbackSearchClientPromise) {
    // General video search is not accepted by an ANDROID_MUSIC session. Keep a
    // separate Web client lazy so successful playback never pays for it.
    const pending = Innertube.create({
      fetch: nativeFetch,
      generate_session_locally: true,
      enable_session_cache: false,
      client_type: 'WEB',
      user_agent: navigator.userAgent,
      retrieve_player: false
    }).then(value => {
      assertCurrentSession(state);
      state.playbackSearchClient = value;
      return value;
    });
    state.playbackSearchClientPromise = pending;
    const clearPending = () => {
      if (state.playbackSearchClientPromise === pending) {
        state.playbackSearchClientPromise = undefined;
      }
    };
    pending.then(clearPending, clearPending);
  }
  return state.playbackSearchClientPromise;
}

async function loadPoInterpreter(state, challenge) {
  assertCurrentSession(state);
  const resource = challenge.interpreter_url;
  let interpreter = resource
    ?.private_do_not_access_or_else_safe_script_wrapped_value;
  if (!interpreter) {
    let interpreterURL = resource
      ?.private_do_not_access_or_else_trusted_resource_url_wrapped_value;
    if (interpreterURL?.startsWith('//')) interpreterURL = `https:${interpreterURL}`;
    if (!interpreterURL) throw new Error('BotGuard challenge did not include its interpreter');
    const response = await nativeFetch(interpreterURL);
    assertCurrentSession(state);
    if (!response.ok) {
      throw new Error(`BotGuard interpreter returned HTTP ${response.status}`);
    }
    interpreter = await response.text();
    assertCurrentSession(state);
  }
  if (interpreter) new Function(interpreter)();
  if (!globalThis[challenge.global_name]) {
    throw new Error('BotGuard interpreter did not initialize');
  }
}

async function createPoMinterContext(state, yt) {
  assertCurrentSession(state);
  // The legacy Create RPC now returns challenges whose tokens only pass the
  // first protected media window. Use YouTube's current attestation endpoint
  // through the same Innertube session that makes the player requests.
  const attestation = await yt.actions.execute('/att/get', {
    parse: true,
    client: 'MWEB',
    engagementType: 'ENGAGEMENT_TYPE_UNBOUND'
  });
  assertCurrentSession(state);
  const challenge = attestation?.bg_challenge;
  if (!challenge?.program || !challenge.global_name) {
    throw new Error('YouTube did not return a usable BotGuard attestation challenge');
  }
  await loadPoInterpreter(state, challenge);

  const botguard = await BG.BotGuardClient.create({
    program: challenge.program,
    globalName: challenge.global_name,
    globalObj: globalThis
  });
  try {
    assertCurrentSession(state);
    const webPoSignalOutput = [];
    const snapshot = await botguard.snapshot({ webPoSignalOutput });
    assertCurrentSession(state);
    const endpointFailures = [];
    let data;
    for (const endpoint of [
      { name: 'WAA', useYouTubeAPI: false },
      { name: 'YOUTUBE', useYouTubeAPI: true }
    ]) {
      try {
        const response = await nativeFetch(buildURL('GenerateIT', endpoint.useYouTubeAPI), {
          method: 'POST',
          headers: getHeaders(),
          body: JSON.stringify([webPoRequestKey, snapshot])
        });
        assertCurrentSession(state);
        if (!response.ok) {
          endpointFailures.push(`${endpoint.name} returned HTTP ${response.status}`);
          continue;
        }

        const candidate = await response.json();
        assertCurrentSession(state);
        if (Array.isArray(candidate) && typeof candidate[0] === 'string' && candidate[0]) {
          data = candidate;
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
        assertCurrentSession(state);
        endpointFailures.push(`${endpoint.name} failed: ${safeErrorMessage(error)}`);
      }
    }
    if (!data) {
      throw new IntegrityTokenUnavailableError(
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
    assertCurrentSession(state);
    const reportedTTL = Number(integrityTokenData.estimatedTtlSecs);
    const ttlSeconds = Number.isFinite(reportedTTL) && reportedTTL > 0 ? reportedTTL : 600;
    const expirySafetySeconds = Math.min(60, Math.max(1, ttlSeconds * 0.1));
    return {
      botguard,
      minter,
      visitorData: yt.session.context?.client?.visitorData,
      expiresAt: Date.now() + Math.max(1, ttlSeconds - expirySafetySeconds) * 1000
    };
  } catch (error) {
    await botguard.shutdown().catch(() => {});
    throw error;
  }
}

function ensurePoMinter(state, yt) {
  assertCurrentSession(state);
  if (state.poMinterContext?.expiresAt > Date.now()) {
    return Promise.resolve(state.poMinterContext);
  }
  if (state.poMinterFailure && state.poMinterRetryAt > Date.now()) {
    return Promise.reject(state.poMinterFailure);
  }
  state.poMinterFailure = undefined;
  state.poMinterRetryAt = 0;
  if (state.poMinterContext) {
    shutdownPoContext(state.poMinterContext);
    state.poMinterContext = undefined;
    state.poTokens.clear();
  }
  if (!state.poMinterPromise) {
    const pending = createPoMinterContext(state, yt)
      .then(context => {
        assertCurrentSession(state);
        state.poMinterContext = context;
        return context;
      })
      .catch(error => {
        if (state === sessionState && error instanceof IntegrityTokenUnavailableError) {
          state.poMinterFailure = error;
          state.poMinterRetryAt = Date.now() + 30_000;
        }
        throw error;
      });
    state.poMinterPromise = pending;
    const clearPending = () => {
      if (state.poMinterPromise === pending) state.poMinterPromise = undefined;
    };
    pending.then(clearPending, clearPending);
  }
  return state.poMinterPromise;
}

function enqueuePoMint(state, task) {
  assertCurrentSession(state);
  const pending = state.poTokenQueue.then(async () => {
    assertCurrentSession(state);
    return task();
  });
  state.poTokenQueue = pending.catch(() => {});
  return pending;
}

async function mintCachedPoToken(state, yt, binding, cacheKey) {
  const context = await ensurePoMinter(state, yt);
  const value = await context.minter.mintAsWebsafeString(binding);
  assertCurrentSession(state);
  state.poTokens.set(cacheKey, { value, expiresAt: context.expiresAt });
  return value;
}

function poTokenFor(state, yt, binding, cacheKey = binding) {
  assertCurrentSession(state);
  const cached = state.poTokens.get(cacheKey);
  if (cached && cached.expiresAt > Date.now()) return Promise.resolve(cached.value);
  if (cached) state.poTokens.delete(cacheKey);
  if (state.pendingPoTokens.has(cacheKey)) return state.pendingPoTokens.get(cacheKey);

  const pending = enqueuePoMint(
    state,
    () => mintCachedPoToken(state, yt, binding, cacheKey)
  );
  state.pendingPoTokens.set(cacheKey, pending);
  const clearPending = () => {
    if (state.pendingPoTokens.get(cacheKey) === pending) {
      state.pendingPoTokens.delete(cacheKey);
    }
  };
  pending.then(clearPending, clearPending);
  return pending;
}

function freshPlayerPoToken(state, yt, videoId) {
  return enqueuePoMint(state, async () => {
    const context = await ensurePoMinter(state, yt);
    const value = await context.minter.mintAsWebsafeString(videoId);
    assertCurrentSession(state);
    return value;
  });
}

async function preparePlayback() {
  const state = sessionState;
  const yt = await ensureClient(state);
  const context = await ensurePoMinter(state, yt);
  assertCurrentSession(state);

  // Pre-mint the reusable visitor/session variant when the current rollout
  // accepts one. Per-video GVS and player tokens are still minted in streams().
  const visitorData = context.visitorData;
  if (visitorData) {
    await poTokenFor(state, yt, visitorData, 'gvs-session');
    assertCurrentSession(state);
  }

  return {
    generation: state.generation,
    sessionTokenReady: Boolean(visitorData)
  };
}

async function searchCatalog(payload) {
  const state = sessionState;
  const yt = await ensureClient(state);
  assertCurrentSession(state);
  state.catalogSearchManager ||= new CatalogSearchManager(yt, {
    checkState: () => assertCurrentSession(state),
    timeoutMilliseconds: searchCategoryTimeoutMilliseconds
  });
  return state.catalogSearchManager.search(payload);
}

async function search(query) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const [topResult, songResult, artistResult, playlistResult] = await Promise.allSettled([
    withDeadline(
      yt.music.search(query, { type: 'all' }),
      searchCategoryTimeoutMilliseconds,
      'Top results search'
    ),
    withDeadline(
      yt.music.search(query, { type: 'song' }),
      searchCategoryTimeoutMilliseconds,
      'Song search'
    ),
    withDeadline(
      yt.music.search(query, { type: 'artist' }),
      searchCategoryTimeoutMilliseconds,
      'Artist search'
    ),
    withDeadline(
      yt.music.search(query, { type: 'playlist' }),
      searchCategoryTimeoutMilliseconds,
      'Playlist search'
    )
  ]);
  assertCurrentSession(state);

  if (topResult.status === 'rejected') rethrowIfStale(topResult.reason);
  if (songResult.status === 'rejected') rethrowIfStale(songResult.reason);
  if (artistResult.status === 'rejected') rethrowIfStale(artistResult.reason);
  if (playlistResult.status === 'rejected') rethrowIfStale(playlistResult.reason);
  if (topResult.status === 'rejected' &&
      songResult.status === 'rejected' &&
      artistResult.status === 'rejected' &&
      playlistResult.status === 'rejected') {
    throw topResult.reason;
  }

  const topPage = topResult.status === 'fulfilled' ? topResult.value : undefined;
  const songPage = songResult.status === 'fulfilled' ? songResult.value : undefined;
  const artistPage = artistResult.status === 'fulfilled' ? artistResult.value : undefined;
  const playlistPage = playlistResult.status === 'fulfilled'
    ? playlistResult.value
    : undefined;
  const topTrackItems = topSearchTrackItems(topPage, topSearchTrackSupplementLimit);
  const songItems = filteredSearchItems(songPage, 'songs');
  const artistItems = filteredSearchItems(artistPage, 'artists');
  const playlistItems = filteredSearchItems(playlistPage, 'playlists');
  // Prefer the richer filtered-Songs metadata for duplicates, then supplement
  // it with playable top results (including videos) that Songs omits. Preserve
  // YouTube Music's result order: Siri plays the first item in this array.
  const tracks = searchTracksInSourceOrder([...songItems, ...topTrackItems]).slice(0, 30);
  return {
    tracks,
    artists: relevantArtistSummaries(artistItems, query, 3, tracks),
    playlists: playlistSummaries(playlistItems).slice(0, 12)
  };
}

function filteredSearchItems(page, sectionName) {
  const namedItems = page?.[sectionName]?.contents;
  if (namedItems?.length) return namedItems;

  // Filtered search pages contain one primary MusicShelf. Falling back to it
  // avoids relying on youtubei.js's English-only section-title getters.
  return Array.from(page?.contents || [])
    .find(section => section?.contents?.length)
    ?.contents || [];
}

function withDeadline(promise, milliseconds, label) {
  let timeout;
  const deadline = new Promise((_, reject) => {
    timeout = setTimeout(
      () => reject(new Error(`${label} timed out.`)),
      milliseconds
    );
  });

  return Promise.race([promise, deadline])
    .finally(() => clearTimeout(timeout));
}

function cachedSearchSuggestions(key) {
  const cached = searchSuggestionCache.get(key);
  if (!cached) return undefined;
  if (cached.expiresAt <= Date.now()) {
    searchSuggestionCache.delete(key);
    return undefined;
  }

  // Refresh insertion order so the bounded map behaves like an LRU cache.
  searchSuggestionCache.delete(key);
  searchSuggestionCache.set(key, cached);
  return cached.value;
}

function cacheSearchSuggestions(key, value) {
  searchSuggestionCache.delete(key);
  searchSuggestionCache.set(key, {
    value,
    expiresAt: Date.now() + searchSuggestionCacheTTL
  });
  while (searchSuggestionCache.size > searchSuggestionCacheLimit) {
    const oldestKey = searchSuggestionCache.keys().next().value;
    searchSuggestionCache.delete(oldestKey);
  }
}

async function searchSuggestions(query) {
  const normalizedQuery = normalizeSearchSuggestionQuery(query);
  if (Array.from(normalizedQuery).length < 2) return [];

  const key = searchSuggestionKey(normalizedQuery);
  const cached = cachedSearchSuggestions(key);
  if (cached) return cached;

  const pending = pendingSearchSuggestionRequests.get(key);
  if (pending) return pending;

  const request = (async () => {
    const state = sessionState;
    const yt = await ensureClient(state);
    const sections = await yt.music.getSearchSuggestions(normalizedQuery);
    assertCurrentSession(state);
    const value = normalizeSearchSuggestions(sections, normalizedQuery, 8);
    cacheSearchSuggestions(key, value);
    return value;
  })();
  pendingSearchSuggestionRequests.set(key, request);

  try {
    return await request;
  } finally {
    if (pendingSearchSuggestionRequests.get(key) === request) {
      pendingSearchSuggestionRequests.delete(key);
    }
  }
}

async function artistDetails(artistId, fallbackSubtitle) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const page = await yt.music.getArtist(artistId);
  assertCurrentSession(state);
  let expandedPopularSongs = [];
  try {
    const allSongs = await page.getAllSongs();
    assertCurrentSession(state);
    expandedPopularSongs = allSongs?.contents || [];
  } catch (error) {
    rethrowIfStale(error);
    // Some artist pages do not expose an expanded Top songs endpoint. The
    // initial artist shelf remains a useful fallback in that case.
  }
  return artistPageMetadata(page, artistId, fallbackSubtitle, expandedPopularSongs);
}

async function albumDetails(albumId, fallback) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const page = await yt.music.getAlbum(albumId);
  assertCurrentSession(state);
  return albumPageMetadata(page, albumId, fallback);
}

async function playlistDetails(playlistId, fallback) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const page = await yt.music.getPlaylist(playlistId);
  assertCurrentSession(state);
  const contents = Array.from(page?.contents || []);
  let continuationPage = page;

  while (continuationPage?.has_continuation &&
      contents.length < playlistDetailTrackLimit) {
    try {
      continuationPage = await withDeadline(
        continuationPage.getContinuation(),
        playlistContinuationTimeoutMilliseconds,
        'Playlist continuation'
      );
      assertCurrentSession(state);
      contents.push(...Array.from(continuationPage?.contents || []));
    } catch (error) {
      rethrowIfStale(error);
      // A partial playlist is still useful when a later continuation is
      // unavailable. Preserve every page that loaded successfully.
      break;
    }
  }

  const playlistPage = {
    header: page?.header,
    background: page?.background,
    contents: contents.slice(0, playlistDetailTrackLimit)
  };
  const detail = playlistPageMetadata(playlistPage, playlistId, fallback);
  const creatorNames = playlistCreatorNames(playlistPage, fallback);
  const artistOverrides = await playlistTrackArtistOverrides(
    yt,
    playlistPage.contents,
    state,
    creatorNames
  );

  if (!artistOverrides.size) return detail;
  return {
    ...detail,
    tracks: detail.tracks.map(track => ({
      ...track,
      ...(artistOverrides.get(track.id) || {})
    }))
  };
}

async function playlistTrackArtistOverrides(yt, items, state, creatorNames) {
  const unresolved = [];
  const seenIDs = new Set();
  const overrides = new Map();
  const artistOptions = { playlistCreatorNames: creatorNames };

  for (const item of Array.from(items || [])) {
    const id = item?.id || item?.video_id || item?.endpoint?.payload?.videoId;
    if (!id ||
        seenIDs.has(id) ||
        !playlistTrackNeedsArtistEnrichment(item, artistOptions)) {
      continue;
    }
    seenIDs.add(id);

    const cached = state.playlistArtistOverrides.get(id);
    if (cached) {
      state.playlistArtistOverrides.delete(id);
      state.playlistArtistOverrides.set(id, cached);
      overrides.set(id, cached);
      continue;
    }
    if (!playlistTrackShouldSearchArtist(item, artistOptions)) continue;
    unresolved.push(item);
  }

  if (!unresolved.length) return overrides;

  const batchDeadline = Date.now() + playlistArtistSearchBatchTimeoutMilliseconds;
  let nextIndex = 0;
  const worker = async () => {
    while (nextIndex < unresolved.length && Date.now() < batchDeadline) {
      const index = nextIndex;
      nextIndex += 1;
      const item = unresolved[index];
      const id = item?.id || item?.video_id || item?.endpoint?.payload?.videoId;
      const title = String(item?.title || '').trim();
      if (!id || !title) continue;

      try {
        const remainingMilliseconds = batchDeadline - Date.now();
        if (remainingMilliseconds <= 0) break;
        const result = await withDeadline(
          yt.music.search(title, { type: 'song' }),
          Math.min(
            playlistArtistSearchTimeoutMilliseconds,
            remainingMilliseconds
          ),
          'Playlist track artist search'
        );
        assertCurrentSession(state);
        const override = playlistTrackArtistOverride(
          item,
          filteredSearchItems(result, 'songs'),
          artistOptions
        );
        if (override?.artist && override.artist !== 'Unknown Artist') {
          overrides.set(id, override);
          state.playlistArtistOverrides.delete(id);
          state.playlistArtistOverrides.set(id, override);
          while (state.playlistArtistOverrides.size >
              playlistArtistOverrideCacheLimit) {
            const oldestID = state.playlistArtistOverrides.keys().next().value;
            state.playlistArtistOverrides.delete(oldestID);
          }
        }
      } catch (error) {
        rethrowIfStale(error);
        // Artist enrichment is best-effort. Keep the playable playlist while
        // leaving an unresolved uploader as Unknown Artist.
      }
    }
  };

  await Promise.all(Array.from(
    {
      length: Math.min(playlistArtistSearchConcurrency, unresolved.length)
    },
    worker
  ));
  assertCurrentSession(state);
  return overrides;
}

async function artistPreview(artistId, fallbackName, fallbackArtworkURL) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const page = await yt.music.getArtist(artistId);
  assertCurrentSession(state);
  return artistPageSummary(page, artistId, fallbackName, fallbackArtworkURL);
}

async function trackArtists(payload) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const artists = await resolveTrackArtists(yt, {
    videoId: payload.videoId,
    albumId: payload.albumId,
    title: payload.title,
    fallbackNames: payload.fallbackNames,
    fallbackCredits: payload.fallbackCredits,
    checkState: () => assertCurrentSession(state),
    rethrowCritical: rethrowIfStale
  });
  assertCurrentSession(state);
  return artists;
}

async function recommendations(videoId) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const queue = await songRadio(yt, videoId, {
    checkState: () => assertCurrentSession(state),
    rethrowCritical: rethrowIfStale
  });
  assertCurrentSession(state);
  return recommendationTracks(queue?.contents, [videoId]).slice(0, 30);
}

async function playlistRecommendations(videoIds) {
  const state = sessionState;
  const yt = await ensureClient(state);
  const uniqueVideoIds = Array.from(new Set(
    Array.from(videoIds || []).filter(value => typeof value === 'string' && value)
  ));
  if (!uniqueVideoIds.length) return [];

  const results = new Array(uniqueVideoIds.length);
  const failures = [];
  let nextIndex = 0;
  const worker = async () => {
    while (nextIndex < uniqueVideoIds.length) {
      const index = nextIndex;
      nextIndex += 1;
      const seedID = uniqueVideoIds[index];
      try {
        const queue = await songRadio(yt, seedID, {
          checkState: () => assertCurrentSession(state),
          rethrowCritical: rethrowIfStale
        });
        assertCurrentSession(state);
        results[index] = {
          seedID,
          tracks: recommendationTracks(queue?.contents, uniqueVideoIds).slice(0, 30)
        };
      } catch (error) {
        rethrowIfStale(error);
        failures.push(safeErrorMessage(error));
      }
    }
  };

  const workerCount = Math.min(3, uniqueVideoIds.length);
  await Promise.all(Array.from({ length: workerCount }, worker));
  assertCurrentSession(state);
  const batches = results.filter(result => result?.tracks?.length);
  if (!batches.length && failures.length) {
    throw new Error(`Unable to build playlist Automix. ${failures[0]}`);
  }
  return batches;
}

async function automixSessionManager(state) {
  const yt = await ensureClient(state);
  assertCurrentSession(state);
  if (!state.automixSessionManager) {
    state.automixSessionManager = new AutomixSessionManager(yt, {
      checkState: () => assertCurrentSession(state),
      rethrowCritical: rethrowIfStale
    });
  }
  return state.automixSessionManager;
}

async function startAutomixSession(payload) {
  const state = sessionState;
  const manager = await automixSessionManager(state);
  return manager.startSession(payload);
}

async function continueAutomixSession(payload) {
  const state = sessionState;
  const manager = await automixSessionManager(state);
  return manager.continueSession(payload);
}

async function endAutomixSession(payload) {
  const state = sessionState;
  const manager = await automixSessionManager(state);
  return manager.endSession(payload);
}

function playbackUserAgent(yt, client) {
  return nativeUserAgents[client] || navigator.userAgent || yt.session.user_agent || '';
}

function urlWithPoToken(value, poToken) {
  if (!poToken) return value;
  const url = new URL(value);
  url.searchParams.set('pot', poToken);
  return url.toString();
}

function safeErrorMessage(error) {
  const raw = error?.message || String(error) || 'Unknown error';
  return raw
    .replace(/\b(?:response\s+|request\s+)?body\b\s*(?::|=|was)\s*[\s\S]*/gi, 'body: [REDACTED]')
    .replace(/<html\b[\s\S]*/gi, '[RESPONSE REDACTED]')
    .replace(/\{[\s\S]*\}|\[[\s\S]*\]/g, '[DETAILS REDACTED]')
    .replace(/https?:\/\/[^\s)]+/gi, '[URL]')
    .replace(/\bBearer\s+\S+/gi, 'Bearer [REDACTED]')
    .replace(/(["']?(?:po[_-]?token|pot|visitor(?:Data|[_-]data)?|x-goog-visitor-id|data[_-]?sync[_-]?id|session[_-]?id|authorization|proxy-authorization|cookie|set-cookie|api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|credential|password|sapisid|sid)["']?\s*[:=]\s*)(?:"[^"]*"|'[^']*'|[^\s,;}\]]+)/gi, '$1[REDACTED]')
    .replace(/(^|[^A-Za-z0-9_%.+/=-])[A-Za-z0-9_%.+/=-]{32,}(?=$|[^A-Za-z0-9_%.+/=-])/g, '$1[REDACTED]')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 500) || 'Unknown error';
}

function rethrowIfStale(error) {
  if (error instanceof StaleSessionError) throw error;
}

function newStreamDiagnostics(state) {
  const diagnostics = {
    generation: state.generation,
    po: [],
    players: [],
    attempts: [],
    clientPreparationMilliseconds: undefined,
    firstCandidateReadyMilliseconds: undefined,
    allPlayerRequestsSettledMilliseconds: undefined,
    completedMilliseconds: undefined
  };
  Object.defineProperty(diagnostics, '_startedAt', {
    value: Date.now(),
    enumerable: false
  });
  return diagnostics;
}

function streamDiagnosticElapsed(diagnostics) {
  return Math.max(Date.now() - diagnostics._startedAt, 0);
}

function finishStreamDiagnostics(diagnostics) {
  diagnostics.completedMilliseconds = streamDiagnosticElapsed(diagnostics);
}

function isWebPoClient(client) {
  return client === 'MWEB' || client === 'YTMUSIC';
}

function mediaTokenVariants(client, poTokens) {
  if (!isWebPoClient(client)) return [{ binding: undefined, token: undefined }];
  return [
    { binding: 'VIDEO', token: poTokens.video },
    { binding: 'SESSION', token: poTokens.session }
  ].filter(variant => variant.token);
}

async function prepareGvsPoTokens(state, yt, videoId, diagnostics) {
  const tokens = { video: undefined, session: undefined };
  let context;
  let startedAt = Date.now();
  try {
    context = await ensurePoMinter(state, yt);
    diagnostics.po.push({
      stage: 'minter',
      status: 'ready',
      startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0),
      durationMilliseconds: Math.max(Date.now() - startedAt, 0)
    });
  } catch (error) {
    rethrowIfStale(error);
    diagnostics.po.push({
      stage: 'minter',
      status: 'failed',
      startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0),
      durationMilliseconds: Math.max(Date.now() - startedAt, 0),
      error: safeErrorMessage(error)
    });
    return tokens;
  }

  startedAt = Date.now();
  try {
    tokens.video = await poTokenFor(state, yt, videoId, `gvs-video:${videoId}`);
    diagnostics.po.push({
      stage: 'gvs',
      binding: 'VIDEO',
      status: 'ready',
      startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0),
      durationMilliseconds: Math.max(Date.now() - startedAt, 0)
    });
  } catch (error) {
    rethrowIfStale(error);
    diagnostics.po.push({
      stage: 'gvs',
      binding: 'VIDEO',
      status: 'failed',
      startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0),
      durationMilliseconds: Math.max(Date.now() - startedAt, 0),
      error: safeErrorMessage(error)
    });
  }

  const visitorData = context.visitorData;
  if (!visitorData || visitorData === videoId) {
    diagnostics.po.push({
      stage: 'gvs',
      binding: 'SESSION',
      status: 'unavailable',
      reason: 'Session binding is unavailable'
    });
    return tokens;
  }

  startedAt = Date.now();
  try {
    // This cache is scoped to the generation, so the visitor identifier never
    // needs to be exposed in a cache key or diagnostic.
    tokens.session = await poTokenFor(state, yt, visitorData, 'gvs-session');
    diagnostics.po.push({
      stage: 'gvs',
      binding: 'SESSION',
      status: 'ready',
      startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0),
      durationMilliseconds: Math.max(Date.now() - startedAt, 0)
    });
  } catch (error) {
    rethrowIfStale(error);
    diagnostics.po.push({
      stage: 'gvs',
      binding: 'SESSION',
      status: 'failed',
      startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0),
      durationMilliseconds: Math.max(Date.now() - startedAt, 0),
      error: safeErrorMessage(error)
    });
  }
  return tokens;
}

function appendCandidate(candidates, diagnostics, candidate, binding) {
  const candidateIndex = candidates.length;
  const readyOffsetMilliseconds = streamDiagnosticElapsed(diagnostics);
  candidates.push(candidate);
  diagnostics.attempts.push({
    client: candidate.client.split('-')[0],
    delivery: candidate.delivery,
    status: 'candidate',
    candidateIndex,
    readyOffsetMilliseconds,
    ...(binding ? { tokenBinding: binding } : {})
  });
  diagnostics.firstCandidateReadyMilliseconds ??= readyOffsetMilliseconds;
}

function playbackDuration(info, format) {
  const formatMilliseconds = Number(format?.approx_duration_ms);
  if (Number.isFinite(formatMilliseconds) && formatMilliseconds > 0) {
    return formatMilliseconds / 1000;
  }
  const infoSeconds = Number(info?.basic_info?.duration);
  return Number.isFinite(infoSeconds) && infoSeconds > 0 ? infoSeconds : 0;
}

function aggregateStreamError(diagnostics) {
  const details = [];
  for (const item of diagnostics.po) {
    if (item.status === 'failed') {
      const scope = item.binding || item.client;
      details.push(`PO ${item.stage}${scope ? ` ${scope}` : ''}: ${item.error}`);
    }
  }
  for (const item of diagnostics.attempts) {
    if (item.status === 'failed') {
      details.push(`${item.client} ${item.delivery}: ${item.error}`);
    } else if (item.status === 'skipped' || item.status === 'unavailable') {
      details.push(`${item.client} ${item.delivery}: ${item.reason}`);
    }
  }
  const unique = Array.from(new Set(details)).slice(0, 10);
  return new Error(`Unable to resolve audio${unique.length ? `. ${unique.join('; ')}` : ''}`);
}

async function resolveStreams(state, videoId) {
  const diagnostics = newStreamDiagnostics(state);
  const clientStartedAt = Date.now();
  const yt = await ensureClient(state);
  diagnostics.clientPreparationMilliseconds = Math.max(Date.now() - clientStartedAt, 0);
  const poTokens = await prepareGvsPoTokens(state, yt, videoId, diagnostics);
  assertCurrentSession(state);

  // This client is currently the first candidate that passes complete-file
  // verification in production diagnostics. Starting it first preserves all
  // fallbacks while avoiding serial probes of known-losing candidates.
  const hlsClients = ['YTMUSIC', 'MWEB', 'IOS', 'ANDROID_VR', 'TV'];
  const progressiveClients = poTokens.video || poTokens.session ?
    ['YTMUSIC', 'MWEB', 'IOS', 'ANDROID_VR', 'TV'] :
    ['IOS', 'YTMUSIC', 'MWEB', 'ANDROID_VR', 'TV'];
  const infoByClient = new Map();
  const unavailableClients = new Set();
  let unavailableError;
  const candidates = [];

  const recordUnavailableClient = (client, error) => {
    unavailableClients.add(client);
    unavailableError ||= asVideoUnavailableError(error);
  };

  const infoFor = playbackClient => {
    if (infoByClient.has(playbackClient)) return infoByClient.get(playbackClient);
    const pending = (async () => {
      const startedAt = Date.now();
      const playerFetch = {
        requestIndex: diagnostics.players.length,
        client: playbackClient,
        status: 'started',
        startOffsetMilliseconds: Math.max(startedAt - diagnostics._startedAt, 0)
      };
      diagnostics.players.push(playerFetch);
      try {
        let playerPoToken;
        if (isWebPoClient(playbackClient)) {
          const poStartedAt = Date.now();
          try {
            // Player tokens are content-bound and deliberately never cached. Every
            // actual player request receives a newly minted token.
            playerPoToken = await freshPlayerPoToken(state, yt, videoId);
            playerFetch.poTokenMilliseconds = Math.max(Date.now() - poStartedAt, 0);
            diagnostics.po.push({
              stage: 'player',
              client: playbackClient,
              status: 'ready',
              startOffsetMilliseconds: Math.max(poStartedAt - diagnostics._startedAt, 0),
              durationMilliseconds: playerFetch.poTokenMilliseconds
            });
          } catch (error) {
            rethrowIfStale(error);
            const safeError = safeErrorMessage(error);
            playerFetch.poTokenMilliseconds = Math.max(Date.now() - poStartedAt, 0);
            diagnostics.po.push({
              stage: 'player',
              client: playbackClient,
              status: 'failed',
              startOffsetMilliseconds: Math.max(poStartedAt - diagnostics._startedAt, 0),
              durationMilliseconds: playerFetch.poTokenMilliseconds,
              error: safeError
            });
            throw new Error(`Player PO token failed: ${safeError}`);
          }
        }
        const options = playerPoToken ?
          { client: playbackClient, po_token: playerPoToken } :
          { client: playbackClient };
        assertCurrentSession(state);
        const infoStartedAt = Date.now();
        playerFetch.infoStartOffsetMilliseconds = Math.max(
          infoStartedAt - diagnostics._startedAt,
          0
        );
        let info;
        try {
          info = await yt.getBasicInfo(videoId, options);
        } finally {
          playerFetch.infoDurationMilliseconds = Math.max(Date.now() - infoStartedAt, 0);
        }
        assertCurrentSession(state);
        playerFetch.status = 'succeeded';
        return info;
      } catch (error) {
        playerFetch.status = 'failed';
        playerFetch.error = safeErrorMessage(error);
        if (isVideoUnavailableError(error)) {
          throw asVideoUnavailableError(error);
        }
        throw error;
      } finally {
        playerFetch.durationMilliseconds = Math.max(Date.now() - startedAt, 0);
        playerFetch.completionOffsetMilliseconds = streamDiagnosticElapsed(diagnostics);
      }
    })();
    // Cache the in-flight promise as well as its eventual result. The old code
    // retried a failed getBasicInfo call once for HLS and again for progressive
    // delivery, and processed all five clients serially.
    infoByClient.set(playbackClient, pending);
    return pending;
  };

  // Start independent client lookups together. allSettled owns every rejection;
  // the ordered loops below still decide candidate preference deterministically.
  const usableClients = Array.from(new Set([...hlsClients, ...progressiveClients]))
    .filter(client => mediaTokenVariants(client, poTokens).length);
  const allPlayerRequests = Promise.allSettled(
    usableClients.map(infoFor)
  ).then(results => {
    diagnostics.allPlayerRequestsSettledMilliseconds ??=
      streamDiagnosticElapsed(diagnostics);
    return results;
  });

  // Prefer YouTube-provided HLS manifests. AVPlayer can consume these directly,
  // so playback starts without downloading a complete MP4 file first.
  for (const client of hlsClients) {
    const variants = mediaTokenVariants(client, poTokens);
    if (!variants.length) {
      diagnostics.attempts.push({
        client,
        delivery: 'hls',
        status: 'skipped',
        reason: 'No usable GVS PO token'
      });
      continue;
    }
    try {
      const info = await infoFor(client);
      const hlsURL = info.streaming_data?.hls_manifest_url;
      if (hlsURL) {
        const loudnessDb = playbackLoudnessDb(info);
        for (const { binding, token } of variants) {
          appendCandidate(candidates, diagnostics, {
            url: urlWithPoToken(hlsURL, token),
            mimeType: 'application/vnd.apple.mpegurl',
            bitrate: 0,
            delivery: 'hls',
            client: binding ? `${client}-${binding}` : client,
            userAgent: playbackUserAgent(yt, client),
            duration: playbackDuration(info),
            ...(loudnessDb === undefined ? {} : { loudnessDb })
          }, binding);
        }
      } else {
        diagnostics.attempts.push({
          client,
          delivery: 'hls',
          status: 'unavailable',
          reason: 'No HLS manifest'
        });
      }
    } catch (error) {
      rethrowIfStale(error);
      if (isVideoUnavailableError(error)) {
        recordUnavailableClient(client, error);
        diagnostics.attempts.push({
          client,
          delivery: 'hls',
          status: 'unavailable',
          reason: safeErrorMessage(error)
        });
        continue;
      }
      diagnostics.attempts.push({
        client,
        delivery: 'hls',
        status: 'failed',
        error: safeErrorMessage(error)
      });
    }
  }

  // Ordinary on-demand videos do not always expose HLS. Stream the best MP4
  // audio URL directly as the compatibility fallback; native code no longer
  // downloads the entire file before constructing its AVPlayerItem.
  for (const client of progressiveClients) {
    const variants = mediaTokenVariants(client, poTokens);
    if (!variants.length) {
      diagnostics.attempts.push({
        client,
        delivery: 'progressive',
        status: 'skipped',
        reason: 'No usable GVS PO token'
      });
      continue;
    }
    try {
      const info = await infoFor(client);
      const format = info.chooseFormat({ type: 'audio', quality: 'best', format: 'mp4' });
      const formatURL = format ? await format.decipher(yt.session.player) : undefined;
      assertCurrentSession(state);
      if (formatURL && format.mime_type?.startsWith('audio/mp4')) {
        const loudnessDb = playbackLoudnessDb(info, format);
        for (const { binding, token } of variants) {
          appendCandidate(candidates, diagnostics, {
            url: urlWithPoToken(formatURL, token),
            mimeType: format.mime_type || '',
            bitrate: format.bitrate || 0,
            delivery: 'progressive',
            client: binding ? `${client}-${binding}` : client,
            userAgent: playbackUserAgent(yt, client),
            duration: playbackDuration(info, format),
            ...(loudnessDb === undefined ? {} : { loudnessDb })
          }, binding);
        }
        continue;
      }
      diagnostics.attempts.push({
        client,
        delivery: 'progressive',
        status: 'unavailable',
        reason: 'No AVPlayer-compatible MP4 audio stream'
      });
    } catch (error) {
      rethrowIfStale(error);
      if (isVideoUnavailableError(error)) {
        recordUnavailableClient(client, error);
        diagnostics.attempts.push({
          client,
          delivery: 'progressive',
          status: 'unavailable',
          reason: safeErrorMessage(error)
        });
        continue;
      }
      diagnostics.attempts.push({
        client,
        delivery: 'progressive',
        status: 'failed',
        error: safeErrorMessage(error)
      });
    }
  }
  assertCurrentSession(state);
  await allPlayerRequests;
  if (candidates.length) {
    finishStreamDiagnostics(diagnostics);
    return { streams: candidates, diagnostics, resolvedVideoID: videoId };
  }
  finishStreamDiagnostics(diagnostics);
  // Playability can differ by client. Treat the catalog ID as permanently
  // unavailable only when every client we could actually use reports the same
  // terminal state; otherwise retain the ordinary retry/fallback behavior.
  if (allUsableClientsReportUnavailable(usableClients, unavailableClients)) {
    throw unavailableError;
  }
  throw aggregateStreamError(diagnostics);
}

async function exactPlaybackAlternatives(state, source) {
  const yt = await ensureClient(state);
  // Search by the two canonical identity fields. Including album text can make
  // YouTube Music return no shelf even when the exact replacement exists; the
  // evidence matchers below enforce album or verified-artist identity.
  const query = [source?.title, source?.artist]
    .map(value => String(value || '').trim())
    .filter(Boolean)
    .join(' ');
  if (!query) return [];

  const [songResult, videoResult] = await Promise.allSettled([
    withDeadline(
      yt.music.search(query, { type: 'song' }),
      playbackFallbackSearchTimeoutMilliseconds,
      'Music playback fallback search'
    ),
    withDeadline(
      ensurePlaybackSearchClient(state)
        .then(searchClient => searchClient.search(query, { type: 'video' })),
      playbackFallbackSearchTimeoutMilliseconds,
      'Video playback fallback search'
    )
  ]);
  assertCurrentSession(state);

  if (songResult.status === 'rejected') rethrowIfStale(songResult.reason);
  if (videoResult.status === 'rejected') rethrowIfStale(videoResult.reason);
  if (songResult.status === 'rejected' && videoResult.status === 'rejected') {
    throw songResult.reason;
  }

  const songPage = songResult.status === 'fulfilled' ? songResult.value : undefined;
  const videoPage = videoResult.status === 'fulfilled' ? videoResult.value : undefined;
  const tracks = Array.from(filteredSearchItems(songPage, 'songs'))
    .map(trackMetadata)
    .filter(track => track.id && track.title);
  const videos = Array.from(videoPage?.results || [])
    .map(item => ({
      ...trackMetadata(item),
      isOfficialArtist: item?.author?.is_verified_artist === true
    }))
    .filter(track => track.id && track.title);
  return selectPlaybackFallbackCandidates(
    source,
    tracks,
    videos,
    source?.excludedVideoIDs
  ).slice(0, 3);
}

async function streams(videoId, forceRefresh = false, fallbackSource) {
  const state = forceRefresh ? resetSessionState() : sessionState;
  const excludedVideoIDs = new Set(fallbackSource?.excludedVideoIDs || []);
  let aliasedVideoID = state.playbackAliases.get(videoId);
  if (aliasedVideoID && excludedVideoIDs.has(aliasedVideoID)) {
    state.playbackAliases.delete(videoId);
    aliasedVideoID = undefined;
  }
  if (aliasedVideoID) {
    try {
      return await resolveStreams(state, aliasedVideoID);
    } catch (error) {
      if (!isVideoUnavailableError(error)) throw error;
      state.playbackAliases.delete(videoId);
      // The alias went stale. Continue below and perform at most one fresh,
      // evidence-backed search for the original catalog track.
    }
  }

  try {
    return await resolveStreams(state, videoId);
  } catch (error) {
    if (!isVideoUnavailableError(error) || !fallbackSource) throw error;
    const originalError = asVideoUnavailableError(error);
    let alternatives;
    try {
      alternatives = await exactPlaybackAlternatives(state, fallbackSource);
    } catch (fallbackSearchError) {
      rethrowIfStale(fallbackSearchError);
      // The catalog source is already known to be permanently unavailable.
      // A best-effort rescue search must not turn that into a generic error
      // that native code retries three times.
      throw originalError;
    }
    for (const alternative of alternatives) {
      try {
        const resolution = await resolveStreams(state, alternative.id);
        assertCurrentSession(state);
        return resolution;
      } catch (fallbackError) {
        rethrowIfStale(fallbackError);
        // An exact result can itself be unavailable or lack a usable delivery
        // for this device. Try the remaining evidence-backed matches once.
      }
    }
    throw originalError;
  }
}

function confirmPlaybackAlias(videoId, resolvedVideoId) {
  const original = String(videoId || '');
  const replacement = String(resolvedVideoId || '');
  if (!original || !replacement || original === replacement) return false;
  sessionState.playbackAliases.set(original, replacement);
  return true;
}

window.__innerTubeMusicCancel = id => {
  const call = pendingCalls.get(id);
  if (call) call.cancelled = true;
};

window.__innerTubeMusicInvoke = async (id, method, payload) => {
  const call = { cancelled: false };
  pendingCalls.set(id, call);
  try {
    const value = method === 'searchSuggestions' ? await searchSuggestions(payload.query) :
      method === 'searchCatalog' ? await searchCatalog(payload) :
      method === 'search' ? await search(payload.query) :
      method === 'artistPreview' ? await artistPreview(
        payload.artistId,
        payload.fallbackName,
        payload.fallbackArtworkURL
      ) :
      method === 'artistDetails' ? await artistDetails(payload.artistId, payload.fallbackSubtitle) :
      method === 'trackArtists' ? await trackArtists(payload) :
      method === 'albumDetails' ? await albumDetails(payload.albumId, payload.fallback) :
      method === 'playlistDetails' ? await playlistDetails(payload.playlistId, payload.fallback) :
      method === 'recommendations' ? await recommendations(payload.videoId) :
      method === 'playlistRecommendations' ? await playlistRecommendations(payload.videoIds) :
      method === 'startAutomixSession' ? await startAutomixSession(payload) :
      method === 'continueAutomixSession' ? await continueAutomixSession(payload) :
      method === 'endAutomixSession' ? await endAutomixSession(payload) :
      method === 'preparePlayback' ? await preparePlayback() :
      method === 'confirmPlaybackAlias' ? confirmPlaybackAlias(
        payload.videoId,
        payload.resolvedVideoId
      ) :
      method === 'streams' ? await streams(
        payload.videoId,
        payload.forceRefresh === true,
        payload.fallback
      ) :
      (() => { throw new Error(`Unknown bridge method: ${method}`); })();
    if (call.cancelled &&
        (method === 'startAutomixSession' || method === 'continueAutomixSession') &&
        typeof value?.sessionID === 'string') {
      // Automix continuation consumption is stateful. A canceled native call
      // must not silently advance a session that Swift can still reuse, and a
      // canceled start must not leave an unreachable session until its TTL.
      await endAutomixSession({ sessionID: value.sessionID });
    } else if (!call.cancelled) {
      window.webkit.messageHandlers.bridge.postMessage({ id, value });
    }
  } catch (error) {
    if (!call.cancelled) {
      window.webkit.messageHandlers.bridge.postMessage({
        id,
        error: safeErrorMessage(error),
        ...(typeof error?.code === 'string' ? { errorCode: error.code } : {})
      });
    }
  } finally {
    if (pendingCalls.get(id) === call) pendingCalls.delete(id);
  }
};

let referrerOrigin = '';
try {
  referrerOrigin = document.referrer ? new URL(document.referrer).origin : '';
} catch {
  referrerOrigin = '';
}
window.webkit.messageHandlers.bridge.postMessage({
  event: 'ready',
  origin: globalThis.location?.origin || '',
  referrerOrigin,
  secureContext: globalThis.isSecureContext === true
});
