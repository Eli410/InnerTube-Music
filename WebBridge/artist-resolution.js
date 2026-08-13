import {
  albumPageMetadata,
  artistPageSummary,
  artistSummaries,
  recommendationTracks,
  relevantArtistSummaries,
  trackMetadata
} from './metadata.js';

function normalizedName(value) {
  return String(value || '')
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
}

function uniqueNames(values) {
  const seen = new Set();
  return Array.from(values || [])
    .map(value => String(value || '').trim())
    .filter(value => {
      const key = normalizedName(value);
      if (!key || seen.has(key)) return false;
      seen.add(key);
      return true;
    });
}

function validCredits(values) {
  return Array.from(values || []).filter(credit =>
    typeof credit?.id === 'string' &&
    credit.id.startsWith('UC') &&
    typeof credit?.name === 'string' &&
    credit.name.trim()
  );
}

export async function resolveTrackArtists(yt, options) {
  const {
    videoId,
    albumId,
    title = '',
    fallbackNames: rawFallbackNames = [],
    fallbackCredits = [],
    checkState = () => {},
    rethrowCritical = () => {}
  } = options || {};
  const fallbackNames = uniqueNames(rawFallbackNames);

  const safely = async operation => {
    try {
      const value = await operation();
      checkState();
      return value;
    } catch (error) {
      rethrowCritical(error);
      return undefined;
    }
  };

  let queueTrack;
  if (videoId) {
    const queue = await safely(() => yt.music.getUpNext(videoId, false));
    queueTrack = recommendationTracks(queue?.contents, [])
      .find(track => track.id === videoId);
  }

  let albumDetail;
  if (albumId?.startsWith('MPR')) {
    const albumPage = await safely(() => yt.music.getAlbum(albumId));
    if (albumPage) albumDetail = albumPageMetadata(albumPage, albumId);
  }
  const albumTrack = albumDetail?.tracks.find(track => track.id === videoId);

  const candidates = [];
  const seenCandidateIDs = new Set();
  const appendCredits = credits => {
    for (const credit of validCredits(credits)) {
      if (seenCandidateIDs.has(credit.id)) continue;
      seenCandidateIDs.add(credit.id);
      candidates.push(credit);
    }
  };

  // Prefer fresh API metadata. Persisted track credits remain a final fast
  // path for older catalog variants where the current response is sparse.
  appendCredits(queueTrack?.artistCredits);
  appendCredits(albumTrack?.artistCredits);
  appendCredits(fallbackCredits);
  if (!candidates.length && albumDetail?.artist) {
    appendCredits([{
      id: albumDetail.artist.id,
      name: albumDetail.artist.name,
      artworkURL: albumDetail.artist.artworkURL
    }]);
  }

  const resolved = [];
  const seenResolvedIDs = new Set();
  const usedFallbackKeys = new Set();

  const validateCandidate = async (candidate, sourceIndex) => {
    if (!candidate?.id || seenResolvedIDs.has(candidate.id)) return;
    const page = await safely(() => yt.music.getArtist(candidate.id));
    if (!page) return;

    const exactFallbackIndex = fallbackNames.findIndex(name =>
      normalizedName(name) === normalizedName(candidate.name)
    );
    let fallbackIndex = exactFallbackIndex;
    if (fallbackIndex < 0 && candidates.length === fallbackNames.length) {
      fallbackIndex = sourceIndex;
    } else if (fallbackIndex < 0 && candidates.length === 1 && fallbackNames.length) {
      fallbackIndex = 0;
    }
    const attributedName = fallbackIndex >= 0
      ? fallbackNames[fallbackIndex]
      : candidate.name;
    if (fallbackIndex >= 0) {
      usedFallbackKeys.add(normalizedName(fallbackNames[fallbackIndex]));
    }

    const preview = artistPageSummary(
      page,
      candidate.id,
      attributedName,
      candidate.artworkURL || ''
    );
    seenResolvedIDs.add(candidate.id);
    resolved.push({
      ...preview,
      name: attributedName || preview.name,
      order: fallbackIndex >= 0 ? fallbackIndex : fallbackNames.length + sourceIndex
    });
  };

  await Promise.all(candidates.map(validateCandidate));

  const resolveFallbackName = async (name, fallbackIndex) => {
    const settled = await Promise.allSettled([
      yt.music.search(name, { type: 'artist' }),
      yt.music.search(title ? `${title} ${name}` : name, { type: 'song' })
    ]);
    checkState();
    for (const result of settled) {
      if (result.status === 'rejected') rethrowCritical(result.reason);
    }

    const artistPage = settled[0].status === 'fulfilled' ? settled[0].value : undefined;
    const songPage = settled[1].status === 'fulfilled' ? settled[1].value : undefined;
    const artistItems = artistPage?.artists?.contents || [];
    const tracks = Array.from(songPage?.songs?.contents || []).map(trackMetadata);
    const rawArtists = artistSummaries(artistItems);
    const matchedArtists = relevantArtistSummaries(artistItems, name, 3, tracks);
    const candidate = matchedArtists[0] || (rawArtists.length === 1 ? rawArtists[0] : undefined);
    if (!candidate || seenResolvedIDs.has(candidate.id)) return;

    const page = await safely(() => yt.music.getArtist(candidate.id));
    if (!page) return;
    const preview = artistPageSummary(
      page,
      candidate.id,
      name,
      candidate.artworkURL,
      candidate.subtitle
    );
    seenResolvedIDs.add(candidate.id);
    usedFallbackKeys.add(normalizedName(name));
    resolved.push({ ...preview, name, order: fallbackIndex });
  };

  for (const [index, name] of fallbackNames.entries()) {
    if (usedFallbackKeys.has(normalizedName(name))) continue;
    await resolveFallbackName(name, index);
  }

  return resolved
    .sort((left, right) => left.order - right.order)
    .map(({ order, ...artist }) => artist);
}
