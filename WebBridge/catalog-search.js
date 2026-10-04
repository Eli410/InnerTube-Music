import {
  artistCredits,
  artistMetadata,
  playlistMetadata,
  releaseMetadata,
  textValue,
  trackMetadata
} from './metadata.js';

const filters = Object.freeze({
  all: 'all', songs: 'song', artists: 'artist', albums: 'album', playlists: 'playlist'
});
const resultKeys = Object.freeze({
  songs: 'tracks', artists: 'artists', albums: 'albums', playlists: 'playlists'
});

function emptyPage(category) {
  return { category, tracks: [], artists: [], albums: [], playlists: [] };
}

function endpointFor(item) {
  const candidates = [
    item?.endpoint,
    item?.on_tap,
    item?.title?.endpoint,
    ...Array.from(item?.title?.runs || []).map(run => run.endpoint),
    item?.flex_columns?.[0]?.title?.endpoint,
    ...Array.from(item?.flex_columns?.[0]?.title?.runs || []).map(run => run.endpoint)
  ].filter(Boolean);
  return candidates.find(endpoint => endpoint.payload?.browseId) ||
    candidates.find(endpoint => endpoint.payload?.videoId) || candidates[0];
}

function categoryFor(item, endpoint) {
  const payload = endpoint?.payload || {};
  const pageType = payload.browseEndpointContextSupportedConfigs
    ?.browseEndpointContextMusicConfig?.pageType;
  // User-channel renderers can share both the artist item_type and UC prefix.
  // Exclude their explicit page type before either fallback can reinstate them.
  if (pageType === 'MUSIC_PAGE_TYPE_USER_CHANNEL') return undefined;
  if (pageType === 'MUSIC_PAGE_TYPE_ARTIST') return 'artists';
  if (pageType === 'MUSIC_PAGE_TYPE_ALBUM') return 'albums';
  if (pageType === 'MUSIC_PAGE_TYPE_PLAYLIST') return 'playlists';
  const typed = {
    song: 'songs', video: 'songs', artist: 'artists', album: 'albums', playlist: 'playlists'
  }[item?.item_type];
  if (typed) return typed;
  const id = textValue(payload.browseId || item?.id);
  if (id.startsWith('UC')) return 'artists';
  if (id.startsWith('MPR')) return 'albums';
  if (id.startsWith('VL')) return 'playlists';
  if (payload.videoId || item?.video_id) return 'songs';
  return undefined;
}

function albumMetadata(item) {
  const release = releaseMetadata(item);
  const byline = textValue(item.subtitle || item.flex_columns?.at(1)?.title).trim();
  const names = artistCredits(item).map(credit => credit.name);
  const year = release.year || byline.match(/\b(?:19|20)\d{2}\b/)?.[0] || null;
  const missingNames = names.filter(name => !byline.includes(name));
  return {
    ...release,
    artist: names.join(', ') || null,
    subtitle: [
      ...missingNames,
      byline,
      year && !byline.includes(year) ? year : ''
    ].filter(Boolean).join(' • '),
    year
  };
}

function songMetadata(item, category) {
  // Card shelves have a linked subtitle but no parsed duration field.
  const durationText = textValue(item.subtitle)
    .split(/[•·|]/).map(value => value.trim())
    .find(value => /^\d+:\d{2}(?::\d{2})?$/.test(value));
  const duration = durationText?.split(':')
    .reduce((seconds, value) => seconds * 60 + Number(value), 0);
  const track = trackMetadata({
    ...item,
    ...(item.duration || !duration ? {} : { duration: { seconds: duration } })
  });
  const videoType = item.endpoint?.payload?.watchEndpointMusicSupportedConfigs
    ?.watchEndpointMusicConfig?.musicVideoType;
  // Preserve the distinction even though both render in the songs category.
  const mediaType = videoType === 'MUSIC_VIDEO_TYPE_ATV' ? 'song' :
    ['MUSIC_VIDEO_TYPE_OMV', 'MUSIC_VIDEO_TYPE_UGC'].includes(videoType) ? 'video' :
    ['song', 'video'].includes(item.item_type) ? item.item_type :
    category === 'songs' ? 'song' : null;
  return { ...track, mediaType };
}

function correctionMetadata(page) {
  const automatic = page?.showing_results_for;
  const suggested = page?.did_you_mean;
  const query = textValue((automatic || suggested)?.corrected_query).trim();
  if (!query) return undefined;
  const originalQuery = textValue(automatic?.original_query).trim();
  return {
    kind: automatic ? 'automatic' : 'suggested',
    query,
    ...(originalQuery ? { originalQuery } : {})
  };
}

/** Parse structural renderer/endpoint types; shelf headings may be localized. */
export function normalizeCatalogPage(page, category = 'all') {
  const result = emptyPage(category);
  const seen = new Map(Object.keys(resultKeys).map(key => [key, new Set()]));

  function visit(item) {
    if (!item || typeof item !== 'object') return;
    const endpoint = endpointFor(item);
    const kind = categoryFor(item, endpoint);
    const isCard = item.type === 'MusicCardShelf' || Boolean(item.on_tap && item.title);
    if (kind && (category === 'all' || kind === category)) {
      const adapted = {
        ...item,
        // A card's contents are related rows, not thumbnail candidates.
        contents: undefined,
        endpoint,
        id: textValue(endpoint?.payload?.browseId || item.id ||
          item.video_id || endpoint?.payload?.videoId).trim()
      };
      const entity = kind === 'songs' ? songMetadata(adapted, category) :
        kind === 'artists' ? artistMetadata(adapted) :
        kind === 'albums' ? albumMetadata(adapted) : playlistMetadata(adapted);
      if (entity.id && (entity.name || entity.title)) {
        if (!seen.get(kind).has(entity.id)) {
          seen.get(kind).add(entity.id);
          result[resultKeys[kind]].push(entity);
        }
        if (category === 'all' && isCard && !result.topResult) {
          result.topResult = { category: kind, id: entity.id };
        }
      }
    }
    for (const child of Array.from(item.contents || [])) visit(child);
  }

  // Initial pages contain shelf arrays; continuations wrap rows in one shelf.
  const contents = page?.contents;
  const roots = Array.isArray(contents) ? contents : contents?.contents || [];
  for (const item of Array.from(roots)) visit(item);
  const correction = correctionMetadata(page);
  if (correction) result.correction = correction;
  return result;
}

function cursorExpired() {
  const error = new Error('These search results expired. Refresh this category to load more.');
  error.code = 'search_cursor_expired';
  return error;
}

function deadline(promise, milliseconds) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error('Catalog search timed out.')), milliseconds);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

/**
 * A cursor names one immutable request, not a mutable position. Late/cancelled
 * replies can safely be retried: every caller receives the same normalized page.
 * Both caches are bounded, including requests whose native caller went away.
 */
export class CatalogSearchManager {
  constructor(yt, options = {}) {
    this.yt = yt;
    this.now = options.now || (() => Date.now());
    this.makeCursor = options.makeCursor || (() => crypto.randomUUID());
    this.checkState = options.checkState || (() => {});
    this.timeoutMilliseconds = options.timeoutMilliseconds ?? 25_000;
    this.ttl = options.ttl ?? 5 * 60_000;
    this.firstPageLimit = options.firstPageLimit ?? 40;
    this.cursorLimit = options.cursorLimit ?? 160;
    this.firstPages = new Map();
    this.cursors = new Map();
  }

  async search(payload = {}) {
    this.checkState();
    const query = textValue(payload.query).normalize('NFKC').trim().replace(/\s+/g, ' ');
    const category = payload.category || 'all';
    if (!Object.hasOwn(filters, category)) throw new Error('Unknown catalog search category.');
    const key = JSON.stringify([query, category]);
    this.prune(this.firstPages);
    this.prune(this.cursors);

    let entry;
    if (payload.cursor != null) {
      entry = this.cursors.get(payload.cursor);
      if (!entry || entry.key !== key || category === 'all') throw cursorExpired();
      if (!this.hasUsableContinuationChain(entry)) {
        this.invalidateQuery(key);
        throw cursorExpired();
      }
      this.touch(this.cursors, payload.cursor, entry);
    } else {
      if (!query) return emptyPage(category);
      entry = this.firstPages.get(key);
      // A deeper cached page may point at an expired cursor while this first
      // page's immediate cursor is still alive. Refresh the whole chain rather
      // than replaying that broken descendant on every category refresh.
      if (entry && !this.hasUsableContinuationChain(entry)) {
        this.invalidateQuery(key);
        entry = undefined;
      }
      if (!entry) {
        entry = { key, query, category, updatedAt: this.now() };
        this.insert(this.firstPages, key, entry, this.firstPageLimit);
      } else {
        this.touch(this.firstPages, key, entry);
      }
    }

    if (entry.response) {
      const next = this.cursors.get(entry.response.nextCursor);
      if (next) this.touch(this.cursors, entry.response.nextCursor, next);
      return entry.response;
    }
    if (!entry.pending) {
      const pending = this.fetchPage(entry);
      entry.pending = pending;
      const clear = () => {
        if (entry.pending === pending) entry.pending = undefined;
      };
      pending.then(clear, clear);
    }
    // Timing out an observer must not consume its cursor or spawn a second
    // continuation while the original native network request is still running.
    return deadline(entry.pending, this.timeoutMilliseconds);
  }

  async fetchPage(entry) {
    const page = entry.sourcePage
      ? await entry.sourcePage.getContinuation()
      : await this.yt.music.search(entry.query, { type: filters[entry.category] });
    this.checkState();
    if (entry.invalidated) throw cursorExpired();
    const response = normalizeCatalogPage(page, entry.category);
    if (entry.category !== 'all' && page?.has_continuation) {
      const cursor = this.makeCursor();
      this.insert(this.cursors, cursor, {
        key: entry.key,
        query: entry.query,
        category: entry.category,
        sourcePage: page,
        updatedAt: this.now()
      }, this.cursorLimit);
      response.nextCursor = cursor;
    }
    entry.response = response;
    entry.updatedAt = this.now();
    return response;
  }

  touch(map, key, entry) {
    entry.updatedAt = this.now();
    map.delete(key);
    map.set(key, entry);
  }

  hasUsableContinuationChain(entry) {
    const seen = new Set();
    let current = entry;
    while (current.response?.nextCursor) {
      const cursor = current.response.nextCursor;
      const next = this.cursors.get(cursor);
      if (!next || next.invalidated || next.key !== entry.key || seen.has(cursor)) return false;
      seen.add(cursor);
      current = next;
    }
    return !current.invalidated;
  }

  invalidateQuery(key) {
    const first = this.firstPages.get(key);
    if (first) first.invalidated = true;
    this.firstPages.delete(key);
    for (const [cursor, entry] of this.cursors) {
      if (entry.key !== key) continue;
      entry.invalidated = true;
      this.cursors.delete(cursor);
    }
  }

  insert(map, key, entry, limit) {
    this.prune(map);
    this.touch(map, key, entry);
    while (map.size > limit) map.delete(map.keys().next().value);
  }

  prune(map) {
    for (const [key, entry] of map) {
      if (this.now() - entry.updatedAt >= this.ttl) map.delete(key);
    }
  }
}
