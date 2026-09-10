import assert from 'node:assert/strict';
import {
  allUsableClientsReportUnavailable,
  isVideoUnavailableError,
  selectPlaybackAlternatives,
  selectPlaybackFallbackCandidates
} from '../WebBridge/playback-fallback.js';

const source = {
  id: '9LrWY7kE5y0',
  title: 'Too Little, Too Late',
  artist: 'Laufey',
  duration: 234,
  artistIDs: ['UCJtROTPxo3qnEzww8JyDxuA'],
  artistCredits: [{ id: 'UCJtROTPxo3qnEzww8JyDxuA', name: 'Laufey' }],
  albumID: 'MPREb_jsqdINUHZmN',
  albumName: 'A Matter of Time'
};

const exactReplacement = {
  ...source,
  id: 'xO_12-FBrMk'
};
const secondExactReplacement = {
  ...source,
  id: 'second-exact',
  duration: 235
};

assert.deepEqual(
  selectPlaybackAlternatives(source, [exactReplacement]).map(track => track.id),
  ['xO_12-FBrMk']
);
assert.deepEqual(
  selectPlaybackAlternatives(
    source,
    [exactReplacement, secondExactReplacement],
    [exactReplacement.id]
  ).map(track => track.id),
  ['second-exact']
);

assert.deepEqual(selectPlaybackAlternatives(source, [
  { ...exactReplacement, id: source.id },
  { ...exactReplacement, id: 'cover', artistIDs: ['cover-artist'] },
  { ...exactReplacement, id: 'wrong-album', albumID: 'another-album' },
  { ...exactReplacement, id: 'missing-album', albumID: null, albumName: null },
  { ...exactReplacement, id: 'different-version', title: 'Too Little, Too Late (Live)' },
  { ...exactReplacement, id: 'too-long', duration: 238 }
]), []);

const catalogReissue = {
  ...exactReplacement,
  id: 'catalog-reissue',
  albumID: 'replacement-album-id'
};
assert.deepEqual(selectPlaybackAlternatives(source, [catalogReissue]), []);
assert.deepEqual(
  selectPlaybackAlternatives(source, [catalogReissue], [], {
    matchMode: 'catalog-reissue'
  }).map(track => track.id),
  ['catalog-reissue']
);
assert.deepEqual(
  selectPlaybackAlternatives(source, [
    { ...catalogReissue, id: 'wrong-reissue-album', albumName: 'Another Album' },
    { ...catalogReissue, id: 'name-only-reissue', artistIDs: [], artistCredits: [
      { id: null, name: 'Laufey' }
    ] }
  ], [], { matchMode: 'catalog-reissue' }),
  []
);

const officialArtistVideo = {
  id: 'official-artist-video',
  title: source.title,
  artist: source.artist,
  duration: source.duration,
  artistIDs: ['official-topic-channel'],
  artistCredits: [{ id: 'official-topic-channel', name: source.artist }],
  albumID: null,
  albumName: null,
  isOfficialArtist: true
};
assert.deepEqual(
  selectPlaybackAlternatives(source, [officialArtistVideo]),
  []
);
assert.deepEqual(
  selectPlaybackAlternatives(source, [officialArtistVideo], [], {
    matchMode: 'official-artist-video'
  }).map(track => track.id),
  ['official-artist-video']
);
assert.deepEqual(
  selectPlaybackAlternatives(source, [
    { ...officialArtistVideo, id: 'unverified', isOfficialArtist: false },
    { ...officialArtistVideo, id: 'wrong-artist', artist: 'Cover Artist', artistCredits: [
      { id: 'cover-topic', name: 'Cover Artist' }
    ] },
    { ...officialArtistVideo, id: 'wrong-duration', duration: source.duration + 4 },
    { ...officialArtistVideo, id: 'version-title', title: `${source.title} (Live)` }
  ], [], { matchMode: 'official-artist-video' }),
  []
);

assert.deepEqual(
  selectPlaybackFallbackCandidates(
    source,
    [exactReplacement, catalogReissue],
    [officialArtistVideo],
    [exactReplacement.id]
  ).map(track => track.id),
  ['catalog-reissue', 'official-artist-video']
);

const punctuationSource = {
  id: 'original',
  title: 'Déjà Vu!',
  artist: 'Beyoncé',
  duration: 240,
  artistIDs: null,
  artistCredits: [{ id: null, name: 'Beyoncé' }],
  albumID: null,
  albumName: 'B’Day'
};
const punctuationCandidate = {
  ...punctuationSource,
  id: 'replacement',
  title: 'Deja Vu',
  artist: 'Beyonce',
  duration: 241,
  artistCredits: [{ id: null, name: 'Beyonce' }],
  albumName: 'B Day'
};
assert.deepEqual(
  selectPlaybackAlternatives(punctuationSource, [punctuationCandidate])
    .map(track => track.id),
  ['replacement']
);

assert.equal(isVideoUnavailableError({
  message: 'Player response failed',
  info: { status: 'ERROR' }
}), true);
assert.equal(isVideoUnavailableError(new Error('This video is unavailable')), true);
assert.equal(isVideoUnavailableError(new Error('Session binding is unavailable')), false);
assert.equal(isVideoUnavailableError(new Error('Streaming data not available')), false);
assert.equal(isVideoUnavailableError(new Error('HTTP 403')), false);

assert.equal(
  allUsableClientsReportUnavailable(
    ['YTMUSIC', 'IOS', 'TV'],
    ['YTMUSIC', 'IOS', 'TV']
  ),
  true
);
assert.equal(
  allUsableClientsReportUnavailable(
    ['YTMUSIC', 'IOS', 'TV'],
    ['YTMUSIC', 'IOS']
  ),
  false
);
assert.equal(allUsableClientsReportUnavailable([], []), false);

console.log('Playback fallback checks passed.');
