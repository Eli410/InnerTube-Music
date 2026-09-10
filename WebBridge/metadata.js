export function textValue(value) {
  if (value == null) return '';
  if (typeof value === 'string') return value;
  return value.text || value.toString?.() || '';
}

export function thumbnailURL(item) {
  const candidates = [
    item.thumbnails,
    item.contents,
    item.thumbnail?.contents,
    item.thumbnail,
    item.foreground_thumbnail
  ];
  let list = [];
  for (const candidate of candidates) {
    const images = Array.isArray(candidate) ? candidate : candidate?.contents;
    if (images?.length) {
      list = images;
      break;
    }
  }
  return Array.from(list).reduce((largest, image) => {
    const area = (image.width || 0) * (image.height || 0);
    const largestArea = (largest?.width || 0) * (largest?.height || 0);
    return !largest || area >= largestArea ? image : largest;
  }, undefined)?.url || '';
}

function creditMetadata(credit) {
  const name = textValue(credit?.name || credit?.text || credit).trim();
  const rawID = textValue(
    credit?.channel_id ||
    credit?.endpoint?.payload?.browseId
  ).trim();
  return {
    id: rawID.startsWith('UC') ? rawID : null,
    name,
    artworkURL: thumbnailURL(credit || {}) || null
  };
}

function creditMatchKey(name) {
  // Some renderers attach a spaced collaboration ampersand to the following
  // credit. Ignore that separator for identity matching while preserving
  // canonical names such as "&TEAM", where the ampersand is not followed by
  // whitespace.
  const comparableName = textValue(name).replace(/^(?:,\s*|&\s+)/, '').trim();
  return normalizedWords(comparableName).join(' ');
}

// Preserve artist names and browse IDs as pairs. Building separate arrays made
// it possible for de-duplication or an uploader-channel fallback to shift IDs
// away from the collaborator whose name was displayed.
export function artistCredits(
  item,
  { allowSingularAuthorFallback = true } = {}
) {
  const runs = item.flex_columns?.at(1)?.title?.runs || item.subtitle?.runs || [];
  const linkedRunCredits = Array.from(runs)
    .filter(run => run.endpoint?.payload?.browseId?.startsWith('UC'))
    .map(creditMetadata)
    .filter(credit => credit.name);
  const parsedCreditValues = item.artists?.length
    ? item.artists
    : item.authors?.length
      ? item.authors
      : [];
  const parsedCredits = Array.from(parsedCreditValues)
    .map(creditMetadata)
    .filter(credit => credit.name);

  const sourceCredits = (parsedCredits.length
    ? parsedCredits.map(credit => {
        const normalizedName = creditMatchKey(credit.name);
        const linkedCredit = credit.id
          ? linkedRunCredits.find(candidate => candidate.id === credit.id)
          : linkedRunCredits.find(candidate =>
              creditMatchKey(candidate.name) === normalizedName
            );
        return linkedCredit
          ? {
              ...credit,
              id: credit.id || linkedCredit.id,
              name: linkedCredit.name || credit.name,
              artworkURL: credit.artworkURL || linkedCredit.artworkURL
            }
          : credit;
      })
    : linkedRunCredits.length
      ? linkedRunCredits
      : allowSingularAuthorFallback
        ? [item.author].map(creditMetadata).filter(credit => credit.name)
        : [])
    .map((credit, index) => ({
      ...credit,
      // A few response variants attach the preceding byline ampersand to the
      // next parsed name. It is punctuation between credits, not part of that
      // artist's identity. Internal ampersands and commas remain untouched.
      name: index > 0
        ? credit.name.replace(/^(?:,\s*|&\s+)/, '').trim()
        : credit.name
    }))
    .filter(credit => credit.name);

  const credits = [];
  const seenIDs = new Set();
  for (const credit of sourceCredits) {
    const normalizedName = normalizedWords(credit.name).join(' ');
    if (!normalizedName) continue;

    if (credit.id) {
      if (seenIDs.has(credit.id)) continue;
      seenIDs.add(credit.id);
      const nameOnlyIndex = credits.findIndex(candidate =>
        !candidate.id && normalizedWords(candidate.name).join(' ') === normalizedName
      );
      if (nameOnlyIndex >= 0) {
        credits[nameOnlyIndex] = {
          ...credit,
          artworkURL: credit.artworkURL || credits[nameOnlyIndex].artworkURL
        };
      } else {
        credits.push(credit);
      }
      continue;
    }

    if (credits.some(candidate =>
      normalizedWords(candidate.name).join(' ') === normalizedName
    )) continue;
    credits.push(credit);
  }
  return credits;
}

export function artistName(item, options) {
  const credits = artistCredits(item, options);
  if (credits.length) return credits.map(credit => credit.name).join(', ');

  // As a final fallback, the first meaningful byline value is normally the
  // artist. Avoid substituting the service name, which made every result look
  // as though it was authored by YouTube Music.
  const runs = item.flex_columns?.at(1)?.title?.runs || item.subtitle?.runs || [];
  const albumName = textValue(item.album?.name).trim();
  const bylineCredit = Array.from(runs)
    .map(run => textValue(run).trim())
    .find(value => value &&
      !/^[•·|]+$/.test(value) &&
      !/^\d{1,2}:\d{2}(?::\d{2})?$/.test(value) &&
      !/^(song|video|episode)$/i.test(value) &&
      value !== albumName);
  return bylineCredit || 'Unknown Artist';
}

export function durationSeconds(item) {
  return item.duration?.seconds || item.duration_seconds || 0;
}

function artistCreditPageType(credit) {
  return textValue(
    credit?.endpoint?.payload
      ?.browseEndpointContextSupportedConfigs
      ?.browseEndpointContextMusicConfig
      ?.pageType
  ).trim();
}

function sourceArtistCredits(item) {
  const runs = item?.flex_columns?.at(1)?.title?.runs ||
    item?.subtitle?.runs ||
    [];
  return [
    ...Array.from(item?.artists || []),
    ...Array.from(item?.authors || []),
    item?.author,
    ...Array.from(runs).filter(run =>
      textValue(run?.endpoint?.payload?.browseId).startsWith('UC')
    )
  ].filter(Boolean);
}

function playlistWeakCreatorNameKeys(item, options) {
  if (item?.item_type === 'song') return new Set();

  const creatorKeys = new Set(
    Array.from(options?.playlistCreatorNames || [])
      .map(name => normalizedWords(name).join(' '))
      .filter(Boolean)
  );
  if (!creatorKeys.size) return new Set();

  const titleWords = normalizedWords(textValue(item?.title));
  return new Set([
    ...Array.from(item?.authors || []),
    item?.author
  ]
    .filter(Boolean)
    .map(credit => textValue(credit?.name || credit?.text || credit).trim())
    .filter(name => {
      const words = normalizedWords(name);
      const key = words.join(' ');
      return creatorKeys.has(key) &&
        sequenceIndex(titleWords, words, false) < 0;
    })
    .map(name => normalizedWords(name).join(' ')));
}

export function playlistTrackNeedsArtistEnrichment(item, options) {
  const credits = sourceArtistCredits(item);
  const weakCreatorNames = playlistWeakCreatorNameKeys(item, options);
  const reliableCredits = credits.filter(credit => !weakCreatorNames.has(
    normalizedWords(credit?.name || credit?.text || credit).join(' ')
  ));
  const pageTypes = reliableCredits.map(artistCreditPageType).filter(Boolean);
  if (pageTypes.some(type => type === 'MUSIC_PAGE_TYPE_ARTIST')) return false;

  return weakCreatorNames.size > 0 ||
    item?.item_type === 'video' ||
    pageTypes.some(type => type === 'MUSIC_PAGE_TYPE_USER_CHANNEL');
}

function playlistTrustedArtistOverride(item, options) {
  const sourceCredits = sourceArtistCredits(item);
  const weakCreatorNames = playlistWeakCreatorNameKeys(item, options);
  const hasUploaderCredit = sourceCredits.some(credit =>
    artistCreditPageType(credit) === 'MUSIC_PAGE_TYPE_USER_CHANNEL'
  ) || weakCreatorNames.size > 0;
  if (!hasUploaderCredit) return null;

  const credits = [];
  const seen = new Set();
  for (const rawCredit of sourceCredits) {
    const rawNameKey = normalizedWords(
      rawCredit?.name || rawCredit?.text || rawCredit
    ).join(' ');
    if (weakCreatorNames.has(rawNameKey)) continue;
    if (artistCreditPageType(rawCredit) !== 'MUSIC_PAGE_TYPE_ARTIST') continue;
    const credit = creditMetadata(rawCredit);
    const key = credit.id || normalizedWords(credit.name).join(' ');
    if (!credit.name || !key || seen.has(key)) continue;
    seen.add(key);
    credits.push(credit);
  }
  if (!credits.length) return null;

  return {
    artist: credits.map(credit => credit.name).join(', '),
    artistIDs: credits.map(credit => credit.id).filter(Boolean),
    artistCredits: credits
  };
}

const playlistTitleNoiseWords = new Set([
  'official', 'audio', 'video', 'lyrics', 'lyric', 'visualizer', 'visualiser',
  'mv', 'hd', '4k', 'clean', 'explicit', 'color', 'coded', 'han', 'rom',
  'eng', 'version', 'ver', 'feat', 'featuring', 'ft'
]);

export function playlistTrackShouldSearchArtist(item, options) {
  if (!playlistTrackNeedsArtistEnrichment(item, options)) return false;

  const title = textValue(item?.title).trim();
  if (!title || title.length > 240) return false;

  const duration = durationSeconds(item);
  if (duration > 20 * 60) return false;
  if (duration <= 0 &&
      /\b(?:mix|playlist|compilation|full\s+album|nonstop|hours?)\b/i.test(title)) {
    return false;
  }
  return true;
}

function comparablePlaylistTitleWords(item) {
  return normalizedWords(textValue(item?.title).trim())
    .filter(word => !playlistTitleNoiseWords.has(word));
}

function playlistTitleOverlap(left, right) {
  const leftWords = new Set(comparablePlaylistTitleWords(left));
  const rightWords = new Set(comparablePlaylistTitleWords(right));
  if (!leftWords.size || !rightWords.size) return 0;

  let matches = 0;
  for (const word of leftWords) {
    if (rightWords.has(word)) matches += 1;
  }
  return matches / Math.min(leftWords.size, rightWords.size);
}

function trackArtistAppearsInTitle(item, track) {
  const titleWords = normalizedWords(textValue(item?.title));
  const names = track.artistCredits?.length
    ? track.artistCredits.map(credit => credit.name)
    : [track.artist];
  return names.some(name =>
    sequenceIndex(titleWords, normalizedWords(name), false) >= 0
  );
}

export function playlistTrackArtistOverride(item, songCandidates = [], options) {
  const trustedArtistOverride = playlistTrustedArtistOverride(item, options);
  if (trustedArtistOverride) return trustedArtistOverride;
  if (!playlistTrackNeedsArtistEnrichment(item, options)) return null;

  let best;
  let bestArtistMention;

  for (const [index, candidate] of Array.from(songCandidates || []).entries()) {
    if (playlistTrackNeedsArtistEnrichment(candidate)) continue;
    const overlap = playlistTitleOverlap(item, candidate);
    if (overlap < 0.6) continue;

    const track = trackMetadata(candidate || {});
    if (!track.artist || track.artist === 'Unknown Artist') continue;

    const artistMentioned = trackArtistAppearsInTitle(item, track);
    let score = overlap * 100 - index;
    if (artistMentioned) score += 30;

    const sourceDuration = durationSeconds(item);
    const candidateDuration = durationSeconds(candidate);
    if (sourceDuration > 0 && candidateDuration > 0) {
      const difference = Math.abs(sourceDuration - candidateDuration);
      if (difference <= 3) score += 20;
      else if (difference <= 10) score += 10;
    }

    if (!best || score > best.score) {
      best = { score, track };
    }
    if (artistMentioned && (!bestArtistMention || score > bestArtistMention.score)) {
      bestArtistMention = { score, track };
    }
  }

  // When the uploader included a canonical artist in the raw video title, that
  // direct evidence is stronger than a cover whose title or duration happens
  // to resemble the upload more closely.
  const selected = bestArtistMention || best;
  if (selected) {
    return {
      artist: selected.track.artist,
      artistIDs: selected.track.artistIDs,
      artistCredits: selected.track.artistCredits
    };
  }

  return {
    artist: 'Unknown Artist',
    artistIDs: [],
    artistCredits: []
  };
}

export function trackMetadata(item, options) {
  const albumID = textValue(
    item.album?.id || item.album?.endpoint?.payload?.browseId
  ).trim();
  const albumName = textValue(item.album?.name).trim();
  const credits = artistCredits(item, options);
  return {
    id: item.id || item.video_id || item.endpoint?.payload?.videoId,
    title: textValue(item.title),
    artist: artistName(item, options),
    artworkURL: thumbnailURL(item),
    duration: durationSeconds(item),
    artistIDs: credits.map(credit => credit.id).filter(Boolean),
    artistCredits: credits,
    albumID: albumID || null,
    albumName: albumName || null,
    viewCount: lifetimeViewCount(item)
  };
}

export function lifetimeViewCount(item) {
  const directCounts = [
    item?.view_count,
    item?.viewCount,
    item?.views
  ];

  for (const value of directCounts) {
    if (typeof value === 'number' && Number.isFinite(value) && value >= 0) {
      return value;
    }
  }

  const countLabels = [
    ...directCounts,
    ...(item?.flex_columns || []).map(column => column?.title),
    ...(item?.fixed_columns || []).map(column => column?.title),
    item?.subtitle
  ];

  for (const label of countLabels) {
    const text = textValue(label).trim();
    const match = text.match(/([\d,.]+)\s*([KMBT]?)\s*(?:plays?|views?)\b/i);
    if (!match) continue;

    const number = Number(match[1].replace(/,/g, ''));
    if (!Number.isFinite(number) || number < 0) continue;

    const multiplier = {
      K: 1_000,
      M: 1_000_000,
      B: 1_000_000_000,
      T: 1_000_000_000_000
    }[match[2].toUpperCase()] || 1;
    return Math.round(number * multiplier);
  }

  return null;
}

function sortedByPopularity(values, popularityValue) {
  return Array.from(values || [])
    .map((value, sourceIndex) => ({
      value,
      sourceIndex,
      popularity: popularityValue(value)
    }))
    .sort((left, right) => {
      const leftHasPopularity = Number.isFinite(left.popularity) && left.popularity >= 0;
      const rightHasPopularity = Number.isFinite(right.popularity) && right.popularity >= 0;
      if (leftHasPopularity !== rightHasPopularity) return leftHasPopularity ? -1 : 1;
      if (leftHasPopularity && left.popularity !== right.popularity) {
        return right.popularity - left.popularity;
      }
      return left.sourceIndex - right.sourceIndex;
    })
    .map(candidate => candidate.value);
}

export function rankArtistTracksByViews(items) {
  const seen = new Set();
  const rankedTracks = [];

  for (const [sourceIndex, item] of Array.from(items || []).entries()) {
    const track = trackMetadata(item || {});
    if (!track.id || !track.title || seen.has(track.id)) continue;
    seen.add(track.id);
    rankedTracks.push({
      track,
      viewCount: lifetimeViewCount(item),
      sourceIndex
    });
  }

  rankedTracks.sort((left, right) => {
    const leftHasCount = left.viewCount !== null;
    const rightHasCount = right.viewCount !== null;
    if (leftHasCount !== rightHasCount) return leftHasCount ? -1 : 1;
    if (leftHasCount && left.viewCount !== right.viewCount) {
      return right.viewCount - left.viewCount;
    }
    return left.sourceIndex - right.sourceIndex;
  });

  return rankedTracks.map(candidate => candidate.track);
}

// Search ordering is part of YouTube Music's relevance signal. Keep it intact
// when normalizing and de-duplicating rows so callers (including Siri) play the
// same first result that the service returned.
export function searchTracksInSourceOrder(items) {
  const seen = new Set();
  const tracks = [];

  for (const item of Array.from(items || [])) {
    const track = trackMetadata(item || {});
    if (!track.id || !track.title || seen.has(track.id)) continue;
    seen.add(track.id);
    tracks.push(track);
  }

  return tracks;
}

// YouTube Music's unfiltered search mixes top songs and videos with artists,
// releases, and playlists. Pull only playable music rows in service order so
// callers can supplement the full Songs shelf with a small, bounded set.
export function topSearchTrackItems(page, limit = 8) {
  const maximumCount = Math.max(0, Number.isFinite(limit) ? Math.floor(limit) : 8);
  if (!maximumCount) return [];

  const results = [];
  for (const section of Array.from(page?.contents || [])) {
    const items = section?.item_type
      ? [section]
      : Array.from(section?.contents || []);
    for (const item of items) {
      if (item?.item_type !== 'song' && item?.item_type !== 'video') continue;
      const track = trackMetadata(item);
      if (!track.id || !track.title || !track.artist || track.artist === 'Unknown Artist') {
        continue;
      }
      results.push(item);
      if (results.length === maximumCount) return results;
    }
  }
  return results;
}

function browseID(item) {
  return textValue(
    item.endpoint?.payload?.browseId ||
    item.id ||
    item.author?.channel_id
  ).trim();
}

function artistSubtitle(item) {
  const explicit = textValue(item.subscribers).trim();
  if (explicit) return explicit;

  const parts = textValue(item.subtitle)
    .split(/[•·|]/)
    .map(part => part.trim())
    .filter(part => part && !/^artist$/i.test(part));
  return parts.join(" • ");
}

export function artistMetadata(item) {
  return {
    id: browseID(item),
    name: textValue(item.name || item.title || item.author?.name).trim(),
    artworkURL: thumbnailURL(item),
    subtitle: artistSubtitle(item)
  };
}

export function artistSummaries(items, excludingIDs = []) {
  const seen = new Set(excludingIDs);
  const artists = [];

  for (const item of Array.from(items || [])) {
    const artist = artistMetadata(item || {});
    if (!artist.id.startsWith('UC') || !artist.name || seen.has(artist.id)) continue;
    seen.add(artist.id);
    artists.push(artist);
  }
  return artists;
}

export function playlistMetadata(item) {
  const parsedSubtitle = [
    item?.subtitle,
    item?.flex_columns?.at(1)?.title
  ]
    .map(value => textValue(value).trim())
    .find(Boolean);
  const fallbackSubtitle = [
    textValue(item?.author?.name || item?.author).trim(),
    textValue(item?.item_count).trim()
  ]
    .filter(Boolean)
    .join(' • ');

  return {
    id: browseID(item),
    title: textValue(item?.title || item?.name).trim(),
    artworkURL: thumbnailURL(item || {}),
    subtitle: parsedSubtitle || fallbackSubtitle
  };
}

export function playlistCreatorNames(page, fallback = {}) {
  const headerContainer = page?.header || {};
  const header = headerContainer.header || headerContainer;
  const linkedCreatorRuns = [
    ...Array.from(header?.strapline_text_one?.runs || []),
    ...Array.from(header?.subtitle?.runs || [])
  ]
    .filter(run => textValue(run?.endpoint?.payload?.browseId).startsWith('UC'))
    .map(run => textValue(run).trim());
  const fallbackCreator = textValue(fallback?.subtitle)
    .split(/[•·|]/, 1)[0]
    ?.trim();
  const candidates = [
    textValue(header?.author?.name || header?.author).trim(),
    ...linkedCreatorRuns,
    fallbackCreator
  ].filter(name =>
    name &&
    !/^(?:playlist|album|single|ep|various artists)$/i.test(name) &&
    !/^\d[\d,.]*\s*(?:tracks?|songs?|views?)$/i.test(name)
  );

  const seen = new Set();
  return candidates.filter(name => {
    const key = normalizedWords(name).join(' ');
    if (!key || seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

export function playlistSummaries(items) {
  const seen = new Set();
  const candidates = [];

  for (const item of Array.from(items || [])) {
    const playlist = playlistMetadata(item || {});
    if (!playlist.id || !playlist.title || seen.has(playlist.id)) continue;
    seen.add(playlist.id);
    candidates.push({ playlist, popularity: lifetimeViewCount(item) });
  }
  return sortedByPopularity(candidates, candidate => candidate.popularity)
    .map(candidate => candidate.playlist);
}

const artistQueryFillers = new Set([
  'a', 'an', 'the', 'artist', 'artists', 'song', 'songs', 'music',
  'album', 'albums', 'by', 'and', 'with', 'feat', 'featuring', 'ft', 'x'
]);

function normalizedWords(value) {
  return textValue(value)
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim()
    .split(/\s+/)
    .filter(Boolean);
}

function meaningfulArtistWords(value) {
  const words = normalizedWords(value);
  const meaningful = words.filter(word => !artistQueryFillers.has(word));
  return meaningful.length ? meaningful : words;
}

function sequenceIndex(haystack, needle, allowQueryPrefixes) {
  if (!needle.length || needle.length > haystack.length) return -1;

  for (let index = 0; index <= haystack.length - needle.length; index += 1) {
    const matches = needle.every((word, offset) => {
      const candidate = haystack[index + offset];
      return candidate === word ||
        (allowQueryPrefixes && word.length >= 2 && candidate.startsWith(word));
    });
    if (matches) return index;
  }
  return -1;
}

function audienceSize(value) {
  const match = textValue(value)
    .replace(/\u00a0/g, ' ')
    .match(/(\d[\d,.]*)\s*([KMB])?\b/i);
  if (!match) return 0;

  let numericText = match[1];
  const suffix = match[2]?.toLowerCase();
  if (suffix) {
    if (!numericText.includes('.') && /,\d{1,2}$/.test(numericText)) {
      numericText = numericText.replace(/,(?=\d{1,2}$)/, '.');
    }
    numericText = numericText.replace(/,/g, '');
  } else {
    numericText = numericText.replace(/[,.]/g, '');
  }

  const amount = Number(numericText);
  if (!Number.isFinite(amount)) return 0;
  const multiplier = suffix === 'b' ? 1_000_000_000 :
    suffix === 'm' ? 1_000_000 :
    suffix === 'k' ? 1_000 : 1;
  return amount * multiplier;
}

function trackCreditsArtist(track, artist) {
  if (Array.from(track?.artistIDs || []).includes(artist.id)) return true;

  const artistName = meaningfulArtistWords(artist.name).join(' ');
  if (!artistName) return false;
  const creditNames = Array.from(track?.artistCredits || [])
    .map(credit => meaningfulArtistWords(credit?.name).join(' '))
    .filter(Boolean);
  return creditNames.includes(artistName);
}

function exactCreditedAlias(track, artistID, rawQueryWords, queryWords) {
  return Array.from(track?.artistCredits || []).find(credit => {
    if (credit?.id !== artistID) return false;
    const rawCreditWords = normalizedWords(credit.name);
    const creditWords = meaningfulArtistWords(credit.name);
    return rawCreditWords.join(' ') === rawQueryWords.join(' ') ||
      creditWords.join(' ') === queryWords.join(' ');
  });
}

// Filtered YouTube Music artist search is intentionally broad. Only surface
// entities whose names strongly match the user's artist-like query, keeping a
// song-title search from filling the screen with weak artist suggestions.
export function relevantArtistSummaries(items, query, limit = 3, tracks = []) {
  const rawQueryWords = normalizedWords(query);
  const queryWords = meaningfulArtistWords(query);
  if (!queryWords.length) return [];

  const searchTracks = Array.from(tracks || []).slice(0, 12);
  const queryKey = rawQueryWords.join(' ');
  const hasExactSongTitle = searchTracks.some(track =>
    normalizedWords(track?.title).join(' ') === queryKey
  );

  const summarizedArtists = artistSummaries(items);
  const ranked = summarizedArtists
    .map((artist, index) => {
      const rawNameWords = normalizedWords(artist.name);
      const nameWords = meaningfulArtistWords(artist.name);
      const corroboratedBySongs = searchTracks.some(track =>
        trackCreditsArtist(track, artist)
      );
      const creditedAlias = searchTracks
        .map(track => exactCreditedAlias(track, artist.id, rawQueryWords, queryWords))
        .find(Boolean);
      let score = 0;

      if (rawNameWords.join(' ') === rawQueryWords.join(' ')) {
        score = 100;
      } else if (creditedAlias) {
        // YouTube occasionally exposes a legal/canonical artist name in its
        // artist search while track credits use the public stage name. A
        // shared browse ID makes this alias exact rather than fuzzy.
        score = 98;
      } else if (nameWords.join(' ') === queryWords.join(' ')) {
        score = 95;
      } else if (summarizedArtists.length === 1 && corroboratedBySongs) {
        // Localized catalog rows can credit the stage name while the sole
        // artist result uses a translated or legal name. Song-ID agreement
        // still ties that single entity to the query.
        score = 90;
      } else if (sequenceIndex(nameWords, queryWords, true) >= 0) {
        score = 80;
      } else if (sequenceIndex(queryWords, nameWords, false) >= 0 &&
          (nameWords.length >= 2 || corroboratedBySongs)) {
        score = 70;
      }

      return {
        artist: creditedAlias
          ? { ...artist, name: textValue(creditedAlias.name).trim() || artist.name }
          : artist,
        index,
        score,
        corroboratedBySongs,
        audience: audienceSize(artist.subtitle),
        nameKey: creditedAlias
          ? meaningfulArtistWords(creditedAlias.name).join(' ')
          : nameWords.join(' ')
      };
    })
    .filter(candidate =>
      candidate.score > 0 &&
      // Prefixes and names embedded in a longer query are only trustworthy
      // when the song results independently credit that artist.
      (candidate.score >= 95 || candidate.corroboratedBySongs) &&
      // A channel whose name merely equals a song title is not an artist match.
      (!hasExactSongTitle || candidate.corroboratedBySongs || candidate.audience > 0)
    )
    .sort((left, right) =>
      right.score - left.score ||
      Number(right.corroboratedBySongs) - Number(left.corroboratedBySongs) ||
      right.audience - left.audience ||
      left.index - right.index
    );

  const strongestScore = ranked[0]?.score;
  const seenNames = new Set();
  return ranked
    .filter(candidate => candidate.score === strongestScore)
    .filter(candidate => {
      if (!candidate.nameKey || seenNames.has(candidate.nameKey)) return false;
      seenNames.add(candidate.nameKey);
      return true;
    })
    .slice(0, Math.max(0, limit))
    .map(candidate => candidate.artist);
}

export function releaseMetadata(item) {
  const subtitle = textValue(item.subtitle).trim();
  const parsedYear = subtitle.match(/\b(?:19|20)\d{2}\b/)?.[0];
  return {
    id: browseID(item),
    title: textValue(item.title || item.name).trim(),
    artworkURL: thumbnailURL(item),
    subtitle,
    year: textValue(item.year).trim() || parsedYear || null
  };
}

function sectionTitle(section) {
  return textValue(section.title || section.header?.title).trim();
}

function sectionContents(section) {
  return Array.from(section.contents || []);
}

export function artistPageSummary(
  page,
  artistID,
  fallbackName = '',
  fallbackArtworkURL = '',
  fallbackSubtitle = ''
) {
  const header = page?.header || {};
  return {
    id: artistID,
    name: textValue(header.title).trim() || textValue(fallbackName).trim(),
    artworkURL: thumbnailURL(header) || textValue(fallbackArtworkURL).trim(),
    subtitle: artistSubtitle(header) || textValue(fallbackSubtitle).trim()
  };
}

export function artistPageMetadata(
  page,
  artistID,
  fallbackSubtitle = '',
  expandedPopularSongItems = []
) {
  const header = page?.header || {};
  const sections = Array.from(page?.sections || []);
  const popularSongItems = [];
  const releaseGroups = [];
  const releaseItemPopularity = new Map();
  const relatedItems = [];

  for (const section of sections) {
    const title = sectionTitle(section);
    const items = sectionContents(section);

    if (/\b(top|popular)\b.*\bsongs?\b|^songs?$/i.test(title)) {
      popularSongItems.push(...items);
    }

    const seenReleases = new Set();
    const releases = items
      .map(item => {
        const release = releaseMetadata(item);
        const popularity = lifetimeViewCount(item);
        if (release.id && popularity !== null) {
          releaseItemPopularity.set(release.id, popularity);
        }
        return release;
      })
      .filter(release => {
        if (!release.id.startsWith('MPR') || !release.title || seenReleases.has(release.id)) {
          return false;
        }
        seenReleases.add(release.id);
        return true;
      });
    if (releases.length) {
      releaseGroups.push({ title: title || 'Releases', releases });
    }

    relatedItems.push(...items);
  }

  const description = textValue(header.description).trim();

  const popularSongSource = Array.from(expandedPopularSongItems || []).length
    ? expandedPopularSongItems
    : popularSongItems;
  const rankedPopularSongs = rankArtistTracksByViews(popularSongSource);
  const releaseTrackPopularity = new Map();
  const seenPopularityTrackIDs = new Set();

  for (const item of Array.from(popularSongSource || [])) {
    const track = trackMetadata(item || {});
    if (!track.id || seenPopularityTrackIDs.has(track.id)) continue;
    seenPopularityTrackIDs.add(track.id);
    if (!track.albumID || !Number.isFinite(track.viewCount) || track.viewCount < 0) continue;
    releaseTrackPopularity.set(
      track.albumID,
      (releaseTrackPopularity.get(track.albumID) || 0) + track.viewCount
    );
  }

  const rankedReleaseGroups = releaseGroups.map(group => ({
    ...group,
    releases: sortedByPopularity(
      group.releases,
      release => releaseTrackPopularity.get(release.id) ??
        releaseItemPopularity.get(release.id)
    )
  }));

  return {
    ...artistPageSummary(page, artistID, '', '', fallbackSubtitle),
    description: /^(?:\.{3,}|…+)$/.test(description) ? '' : description,
    popularSongs: rankedPopularSongs.slice(0, 10),
    allSongs: rankedPopularSongs,
    releaseGroups: rankedReleaseGroups,
    relatedArtists: artistSummaries(relatedItems, [artistID]).slice(0, 12)
  };
}

export function albumPageMetadata(page, albumID, fallback = {}) {
  const header = page?.header || {};
  const title = textValue(header.title).trim() || textValue(fallback.title).trim();
  const artworkURL = thumbnailURL(header) || textValue(fallback.artworkURL).trim();
  const headerSubtitle = [header.subtitle, header.second_subtitle]
    .map(value => textValue(value).trim())
    .filter(Boolean)
    .join(' • ');
  const subtitle = headerSubtitle || textValue(fallback.subtitle).trim();
  const year = textValue(header.year).trim() ||
    subtitle.match(/\b(?:19|20)\d{2}\b/)?.[0] ||
    textValue(fallback.year).trim() ||
    null;
  const description = textValue(
    header.description?.description || header.description
  ).trim();

  const artistRun = [
    ...(header.subtitle?.runs || []),
    ...(header.strapline_text_one?.runs || [])
  ].find(run => textValue(run?.endpoint?.payload?.browseId).startsWith('UC'));
  const artistCredit = creditMetadata(header.author || artistRun || {});
  const artist = artistCredit.id && artistCredit.name
    ? {
        id: artistCredit.id,
        name: artistCredit.name,
        artworkURL: thumbnailURL(header.strapline_thumbnail || {}),
        subtitle: ''
      }
    : null;

  const seenTracks = new Set();
  const tracks = Array.from(page?.contents || [])
    .map(item => {
      const track = trackMetadata(item || {});
      const fallbackArtistName = artist?.name || 'Unknown Artist';
      return {
        ...track,
        artist: track.artist === 'Unknown Artist' ? fallbackArtistName : track.artist,
        artworkURL: track.artworkURL || artworkURL,
        artistIDs: track.artistIDs?.length
          ? track.artistIDs
          : artist ? [artist.id] : [],
        artistCredits: track.artistCredits?.length
          ? track.artistCredits
          : artist ? [{ id: artist.id, name: artist.name, artworkURL: artist.artworkURL || null }] : [],
        albumID: track.albumID || albumID,
        albumName: track.albumName || title
      };
    })
    .filter(track => {
      if (!track.id || !track.title || seenTracks.has(track.id)) return false;
      seenTracks.add(track.id);
      return true;
    });

  return {
    id: albumID,
    title,
    artworkURL,
    subtitle,
    year,
    description,
    artist,
    tracks
  };
}

export function playlistPageMetadata(page, playlistID, fallback = {}) {
  const headerContainer = page?.header || {};
  const header = headerContainer.header || headerContainer;
  const title = textValue(header.title).trim() || textValue(fallback.title).trim();
  const artworkURL = thumbnailURL(header) ||
    thumbnailURL(page?.background || {}) ||
    textValue(fallback.artworkURL).trim();
  const subtitleParts = [
    header.subtitle,
    header.strapline_text_one,
    header.second_subtitle
  ]
    .map(value => textValue(value).trim())
    .filter(Boolean);
  const subtitle = Array.from(new Set(subtitleParts)).join(' • ') ||
    textValue(fallback.subtitle).trim();
  const description = textValue(
    header.description?.description || header.description
  ).trim();
  const creatorNames = playlistCreatorNames(page, fallback);

  const tracks = Array.from(page?.contents || [])
    .map(item => {
      // A few playlist response variants attach the playlist owner as the
      // item's singular `author`. That is not the recording artist. Playlist
      // tracks still retain parsed `artists`, video `authors`, linked artist
      // runs, and the visible byline as progressively weaker sources.
      const track = trackMetadata(item || {}, {
        allowSingularAuthorFallback: false
      });
      const artistOverride = playlistTrackArtistOverride(item || {}, [], {
        playlistCreatorNames: creatorNames
      });
      return {
        ...track,
        ...artistOverride,
        artworkURL: track.artworkURL || artworkURL
      };
    })
    .filter(track => track.id && track.title);

  return {
    id: playlistID,
    title,
    artworkURL,
    subtitle,
    description,
    tracks
  };
}

export function recommendationTracks(items, excludingIDs = []) {
  const seen = new Set(excludingIDs);
  const tracks = [];

  for (const item of Array.from(items || [])) {
    // Music queues can wrap a playable item so YouTube can expose alternate
    // audio/video counterparts. The primary item is the one Automix selected.
    const candidate = item?.primary || item?.counterpart?.[0] || item;
    const track = trackMetadata(candidate || {});
    if (!track.id || !track.title || seen.has(track.id)) continue;
    seen.add(track.id);
    tracks.push(track);
  }

  return tracks;
}
