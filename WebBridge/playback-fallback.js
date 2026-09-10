export const videoUnavailableErrorCode = 'video_unavailable';

export class VideoUnavailableError extends Error {
  constructor(message = 'This video is unavailable') {
    super(message);
    this.name = 'VideoUnavailableError';
    this.code = videoUnavailableErrorCode;
  }
}

export function isVideoUnavailableError(error) {
  if (error instanceof VideoUnavailableError) return true;
  const message = String(error?.message || error || '').trim();
  return error?.info?.status === 'ERROR' ||
    /^this video is unavailable[.!]?$/i.test(message);
}

export function asVideoUnavailableError(error) {
  if (error instanceof VideoUnavailableError) return error;
  return new VideoUnavailableError(
    String(error?.message || error || 'This video is unavailable')
  );
}

export function allUsableClientsReportUnavailable(usableClients, unavailableClients) {
  const usable = Array.from(new Set(usableClients || [])).filter(Boolean);
  const unavailable = new Set(unavailableClients || []);
  return usable.length > 0 && usable.every(client => unavailable.has(client));
}

function normalizeText(value) {
  return String(value || '')
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLocaleLowerCase('en-US')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim()
    .replace(/\s+/g, ' ');
}

function normalizedSet(values) {
  return new Set(Array.from(values || [], normalizeText).filter(Boolean));
}

function identifierSet(track) {
  const explicit = Array.from(track?.artistIDs || []).filter(Boolean);
  const credited = Array.from(track?.artistCredits || [])
    .map(credit => credit?.id)
    .filter(Boolean);
  return new Set([...explicit, ...credited]);
}

function artistNameSet(track) {
  const credited = Array.from(track?.artistCredits || [])
    .map(credit => credit?.name)
    .filter(Boolean);
  return normalizedSet(credited.length ? credited : [track?.artist]);
}

function setsEqual(left, right) {
  return left.size === right.size && Array.from(left).every(value => right.has(value));
}

function hasExactArtistIDs(source, candidate) {
  const sourceIDs = identifierSet(source);
  const candidateIDs = identifierSet(candidate);
  return sourceIDs.size > 0 && setsEqual(sourceIDs, candidateIDs);
}

function hasSameArtistNames(source, candidate) {
  const sourceNames = artistNameSet(source);
  const candidateNames = artistNameSet(candidate);
  return sourceNames.size > 0 && setsEqual(sourceNames, candidateNames);
}

function hasSameArtist(source, candidate) {
  if (identifierSet(source).size && identifierSet(candidate).size) {
    return hasExactArtistIDs(source, candidate);
  }

  return hasSameArtistNames(source, candidate);
}

function hasSameAlbum(source, candidate) {
  const sourceID = String(source?.albumID || '');
  const candidateID = String(candidate?.albumID || '');
  if (sourceID && candidateID) return sourceID === candidateID;

  const sourceName = normalizeText(source?.albumName);
  if (!sourceID && !sourceName) return true;
  const candidateName = normalizeText(candidate?.albumName);
  return Boolean(sourceName && candidateName && sourceName === candidateName);
}

function hasCatalogReissueAlbum(source, candidate) {
  if (hasSameAlbum(source, candidate)) return true;

  // YouTube can replace a release while retaining its displayed album name.
  // Only the strong artist-ID mode below may cross that catalog-ID boundary.
  const sourceName = normalizeText(source?.albumName);
  const candidateName = normalizeText(candidate?.albumName);
  return Boolean(sourceName && candidateName && sourceName === candidateName);
}

function durationDifference(source, candidate) {
  const sourceDuration = Number(source?.duration);
  const candidateDuration = Number(candidate?.duration);
  if (!Number.isFinite(sourceDuration) || sourceDuration <= 0 ||
      !Number.isFinite(candidateDuration) || candidateDuration <= 0) {
    return undefined;
  }
  return Math.abs(sourceDuration - candidateDuration);
}

function playbackAlternativeScore(source, candidate, sourceIndex) {
  const exactAlbumID = Boolean(
    source?.albumID && candidate?.albumID && source.albumID === candidate.albumID
  );
  const exactAlbumName = Boolean(
    normalizeText(source?.albumName) &&
    normalizeText(source?.albumName) === normalizeText(candidate?.albumName)
  );
  return {
    exactAlbumID,
    exactAlbumName,
    exactArtistIDs: hasExactArtistIDs(source, candidate),
    officialArtist: candidate?.isOfficialArtist === true,
    durationDifference: durationDifference(source, candidate),
    sourceIndex
  };
}

function hasRequiredIdentity(source, candidate, matchMode) {
  switch (matchMode) {
    case 'catalog-reissue':
      return hasExactArtistIDs(source, candidate) &&
        hasCatalogReissueAlbum(source, candidate);
    case 'official-artist-video':
      // A Topic/official-artist channel has a distinct channel ID from the
      // Music artist browse ID. The verified-artist badge plus exact credited
      // artist names is the cross-catalog identity proof; covers and lyric
      // channels do not satisfy it.
      return candidate?.isOfficialArtist === true &&
        hasSameArtistNames(source, candidate);
    default:
      return hasSameArtist(source, candidate) && hasSameAlbum(source, candidate);
  }
}

/**
 * Returns only evidence-backed replacements for a catalog video that YouTube
 * reports as permanently unavailable. This deliberately fails closed: a cover,
 * live take, remaster, or same-title song must not be substituted silently.
 */
export function selectPlaybackAlternatives(
  source,
  candidates,
  excludedIDs = [],
  { matchMode = 'strict' } = {}
) {
  const sourceTitle = normalizeText(source?.title);
  if (!source?.id || !sourceTitle) return [];
  const excluded = new Set(excludedIDs || []);

  return Array.from(candidates || [])
    .map((candidate, sourceIndex) => ({ candidate, sourceIndex }))
    .filter(({ candidate }) => {
      if (!candidate?.id || candidate.id === source.id || excluded.has(candidate.id)) {
        return false;
      }
      if (normalizeText(candidate.title) !== sourceTitle) return false;
      if (!hasRequiredIdentity(source, candidate, matchMode)) return false;
      const difference = durationDifference(source, candidate);
      return difference !== undefined && difference <= 3;
    })
    .map(({ candidate, sourceIndex }) => ({
      candidate,
      score: playbackAlternativeScore(source, candidate, sourceIndex)
    }))
    .sort((left, right) => {
      if (left.score.exactAlbumID !== right.score.exactAlbumID) {
        return left.score.exactAlbumID ? -1 : 1;
      }
      if (left.score.exactAlbumName !== right.score.exactAlbumName) {
        return left.score.exactAlbumName ? -1 : 1;
      }
      if (left.score.exactArtistIDs !== right.score.exactArtistIDs) {
        return left.score.exactArtistIDs ? -1 : 1;
      }
      if (left.score.officialArtist !== right.score.officialArtist) {
        return left.score.officialArtist ? -1 : 1;
      }
      if (left.score.durationDifference !== right.score.durationDifference) {
        return left.score.durationDifference - right.score.durationDifference;
      }
      return left.score.sourceIndex - right.score.sourceIndex;
    })
    .map(item => item.candidate);
}

/**
 * Combines the strongest Music matches with verified official-artist video
 * results. Each relaxed mode still fails closed on title and duration.
 */
export function selectPlaybackFallbackCandidates(
  source,
  musicCandidates,
  videoCandidates,
  excludedIDs = []
) {
  const ranked = [
    ...selectPlaybackAlternatives(source, musicCandidates, excludedIDs),
    ...selectPlaybackAlternatives(source, musicCandidates, excludedIDs, {
      matchMode: 'catalog-reissue'
    }),
    ...selectPlaybackAlternatives(source, videoCandidates, excludedIDs, {
      matchMode: 'official-artist-video'
    })
  ];
  const seen = new Set();
  return ranked.filter(candidate => {
    if (!candidate?.id || seen.has(candidate.id)) return false;
    seen.add(candidate.id);
    return true;
  });
}
