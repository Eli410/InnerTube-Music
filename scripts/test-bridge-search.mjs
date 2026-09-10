import { Innertube, Platform } from 'youtubei.js/web';
import { writeFileSync } from 'node:fs';
import { resolveTrackArtists } from '../WebBridge/artist-resolution.js';
import {
  artistPageSummary,
  artistSummaries,
  playlistPageMetadata,
  playlistSummaries,
  relevantArtistSummaries,
  searchTracksInSourceOrder,
  topSearchTrackItems,
  trackMetadata
} from '../WebBridge/metadata.js';
import { normalizeSearchSuggestions } from '../WebBridge/search-suggestions.js';

const defaultQuery = 'Taylor Swift';
const query = process.argv.slice(2).join(' ') || defaultQuery;
const normalizedQuery = query
  .normalize('NFKC')
  .replace(/[\u2018\u2019]/g, "'")
  .trim()
  .toLowerCase();
const expectedVideoID = normalizedQuery === "chippin' in" ? 'Igq3d6XA75Y' : undefined;
const requests = [];

const videoMetadata = trackMetadata({
  id: 'video',
  title: 'Video result',
  authors: [{ name: 'Video Artist', channel_id: 'UC-video-artist' }],
  album: { id: 'MPR-video-album', name: 'Video Album' },
  thumbnails: []
});
if (videoMetadata.artist !== 'Video Artist' ||
    JSON.stringify(videoMetadata.artistIDs) !== JSON.stringify(['UC-video-artist']) ||
    videoMetadata.albumID !== 'MPR-video-album' ||
    videoMetadata.albumName !== 'Video Album') {
  throw new Error(`Video author metadata was not normalized: ${JSON.stringify(videoMetadata)}`);
}

// Mirrors the app bridge: materialize the final Request, transfer its body and
// headers across a boundary, reconstruct it, and perform the native-side fetch.
const bridgedFetch = async (input, init = {}) => {
  const request = new Request(input, init);
  const body = await request.arrayBuffer();
  const headers = Object.fromEntries(request.headers.entries());
  requests.push({
    method: request.method,
    url: request.url,
    contentType: headers['content-type'],
    bodyBytes: body.byteLength
  });

  if (process.env.INNERTUBE_MUSIC_CAPTURE_PATH && request.url.includes('/youtubei/v1/search')) {
    writeFileSync(process.env.INNERTUBE_MUSIC_CAPTURE_PATH, JSON.stringify({
      url: request.url,
      method: request.method,
      headers,
      body: Buffer.from(body).toString('base64')
    }));
  }

  const relayedRequest = new Request(request.url, {
    method: request.method,
    headers,
    body: body.byteLength ? body : undefined,
    redirect: request.redirect
  });
  return fetch(relayedRequest);
};

Platform.shim.eval = async data => new Function(data.output)();

const youtube = await Innertube.create({
  fetch: bridgedFetch,
  generate_session_locally: true,
  enable_session_cache: false,
  client_type: 'ANDROID_MUSIC',
  retrieve_player: false
});

const suggestionSections = await youtube.music.getSearchSuggestions(query);
const suggestions = normalizeSearchSuggestions(suggestionSections, query, 8);
if (!suggestions.length || new Set(suggestions.map(value => value.toLowerCase())).size !== suggestions.length) {
  throw new Error(`Search returned no usable suggestions: ${JSON.stringify(suggestions)}`);
}

const [topPage, songPage, artistPage, playlistPage] = await Promise.all([
  youtube.music.search(query, { type: 'all' }),
  youtube.music.search(query, { type: 'song' }),
  youtube.music.search(query, { type: 'artist' }),
  youtube.music.search(query, { type: 'playlist' })
]);
const searchRequests = requests.filter(request => request.url.includes('/youtubei/v1/search'));
if (searchRequests.length !== 4 || searchRequests.some(request =>
  !request.contentType?.startsWith('application/json') || !request.bodyBytes
)) {
  throw new Error(`Invalid bridged search requests: ${JSON.stringify(searchRequests)}`);
}

const songs = songPage.songs?.contents || [];
if (!songs.length) throw new Error('Search returned no songs.');
const topTrackItems = topSearchTrackItems(topPage, 8);
if (!topTrackItems.length) throw new Error('Search returned no playable top results.');
const tracks = searchTracksInSourceOrder([...songs, ...topTrackItems]);
const tracksWithMissingArtists = tracks.filter(
  track => !track.artist || track.artist === 'Unknown Artist'
);
if (tracksWithMissingArtists.length) {
  throw new Error(
    `Search returned missing artist metadata: ${JSON.stringify(tracksWithMissingArtists.slice(0, 5))}`
  );
}
if (!topTrackItems.every(item => tracks.some(track => track.id === item.id))) {
  throw new Error('Top search results were not merged into playable tracks.');
}
if (expectedVideoID && !tracks.some(track => track.id === expectedVideoID)) {
  throw new Error(`Expected YouTube Music video was omitted: ${expectedVideoID}`);
}
const artists = artistSummaries(artistPage.artists?.contents || []);
if (!artists.length || !artists[0].id.startsWith('UC') || !artists[0].name) {
  throw new Error(`Search returned no usable artist entities: ${JSON.stringify(artists.slice(0, 5))}`);
}
const displayedArtists = relevantArtistSummaries(
  artistPage.artists?.contents || [],
  query,
  3,
  tracks
);
if (displayedArtists.some(artist => !artist.id.startsWith('UC')) ||
    (query === defaultQuery && !displayedArtists.length)) {
  throw new Error(`Search returned no relevant artist entities: ${JSON.stringify({
    displayedArtists,
    artistCandidates: artists.slice(0, 10),
    tracks: tracks.slice(0, 10)
  })}`);
}

const playlists = playlistSummaries(playlistPage.playlists?.contents || []);
if (!playlists.length ||
    playlists.some(playlist => !playlist.id || !playlist.title || !playlist.artworkURL)) {
  throw new Error(`Search returned no usable playlist entities: ${JSON.stringify(playlists.slice(0, 5))}`);
}

const firstArtist = displayedArtists[0] || artists[0];
const firstArtistPage = await youtube.music.getArtist(firstArtist.id);
const openedArtist = artistPageSummary(
  firstArtistPage,
  firstArtist.id,
  firstArtist.name,
  firstArtist.artworkURL,
  firstArtist.subtitle
);
if (!openedArtist.id || !openedArtist.name) {
  throw new Error(`Relevant artist result did not open a usable page: ${JSON.stringify(openedArtist)}`);
}

const firstPlaylistPage = await youtube.music.getPlaylist(playlists[0].id);
const playlistContents = Array.from(firstPlaylistPage.contents || []);
let playlistContinuationPage = firstPlaylistPage;
while (playlistContinuationPage.has_continuation && playlistContents.length < 500) {
  playlistContinuationPage = await playlistContinuationPage.getContinuation();
  playlistContents.push(...Array.from(playlistContinuationPage.contents || []));
}
const openedPlaylist = playlistPageMetadata(
  {
    header: firstPlaylistPage.header,
    background: firstPlaylistPage.background,
    contents: playlistContents.slice(0, 500)
  },
  playlists[0].id,
  playlists[0]
);
if (!openedPlaylist.id || !openedPlaylist.title || !openedPlaylist.artworkURL ||
    !openedPlaylist.tracks.length ||
    openedPlaylist.tracks.some(track => !track.id || !track.title)) {
  throw new Error(`Relevant playlist result did not open a usable page: ${JSON.stringify(openedPlaylist)}`);
}

const resolvedTrackArtists = await resolveTrackArtists(youtube, {
  videoId: tracks[0].id,
  albumId: tracks[0].albumID,
  title: tracks[0].title,
  fallbackNames: tracks[0].artistCredits?.map(credit => credit.name).length
    ? tracks[0].artistCredits.map(credit => credit.name)
    : [tracks[0].artist],
  fallbackCredits: tracks[0].artistCredits
});
if (!resolvedTrackArtists.length || !resolvedTrackArtists.every(artist => artist.id.startsWith('UC'))) {
  throw new Error(`Track artists did not resolve to openable API entities: ${JSON.stringify(resolvedTrackArtists)}`);
}

const suggestionRequest = requests.find(request =>
  request.url.includes('/youtubei/v1/music/get_search_suggestions')
);
if (!suggestionRequest?.contentType?.startsWith('application/json') || !suggestionRequest.bodyBytes) {
  throw new Error(`Invalid bridged suggestion request: ${JSON.stringify(suggestionRequest)}`);
}

console.log(JSON.stringify({
  query,
  suggestions,
  trackCount: tracks.length,
  artistCandidateCount: artists.length,
  displayedArtistCount: displayedArtists.length,
  playlistCount: playlists.length,
  requests: [suggestionRequest, ...searchRequests],
  firstTrack: tracks[0],
  firstArtist,
  firstPlaylist: playlists[0],
  openedArtist,
  openedPlaylist: {
    id: openedPlaylist.id,
    title: openedPlaylist.title,
    subtitle: openedPlaylist.subtitle,
    trackCount: openedPlaylist.tracks.length,
    firstTrack: openedPlaylist.tracks[0]
  },
  resolvedTrackArtists
}, null, 2));
