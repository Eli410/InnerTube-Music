import { resolveTrackArtists } from '../WebBridge/artist-resolution.js';
import {
  albumPageMetadata,
  artistCredits,
  artistPageMetadata,
  artistPageSummary,
  artistSummaries,
  lifetimeViewCount,
  playlistPageMetadata,
  playlistTrackArtistOverride,
  playlistTrackNeedsArtistEnrichment,
  playlistSummaries,
  rankArtistTracksByViews,
  relevantArtistSummaries,
  recommendationTracks,
  searchTracksInSourceOrder,
  topSearchTrackItems,
  trackMetadata
} from '../WebBridge/metadata.js';

const seed = {
  video_id: 'seed',
  title: 'Seed',
  author: 'Seed Artist'
};
const direct = {
  video_id: 'direct',
  title: 'Direct recommendation',
  author: {
    name: 'Direct Artist',
    channel_id: 'UC-direct-artist'
  },
  album: {
    id: 'MPR-direct-album',
    name: 'Direct Album'
  },
  thumbnail: [{ url: 'small', width: 100, height: 100 }],
  duration: { seconds: 180 },
  views: '12.5M views'
};
const wrapped = {
  primary: {
    video_id: 'wrapped',
    title: 'Wrapped recommendation',
    artists: [{ name: 'Wrapped Artist', channel_id: 'UC-wrapped-artist' }],
    album: {
      endpoint: { payload: { browseId: 'MPR-wrapped-album' } },
      name: 'Wrapped Album'
    },
    thumbnail: [{ url: 'large', width: 500, height: 500 }],
    duration: { seconds: 240 }
  }
};

const tracks = recommendationTracks(
  [seed, direct, wrapped, direct, { title: 'Missing ID' }, {}],
  ['seed']
);

if (JSON.stringify(tracks.map(track => track.id)) !== JSON.stringify(['direct', 'wrapped'])) {
  throw new Error(`Unexpected recommendation order: ${JSON.stringify(tracks)}`);
}

const rankedArtistTracks = rankArtistTracksByViews([
  {
    id: 'millions',
    title: 'Millions',
    artists: [{ name: 'Fixture Artist' }],
    flex_columns: [{ title: 'Millions' }, { title: 'Fixture Artist' }, { title: '711M plays' }]
  },
  {
    id: 'billions',
    title: 'Billions',
    artists: [{ name: 'Fixture Artist' }],
    flex_columns: [{ title: 'Billions' }, { title: 'Fixture Artist' }, { title: '4.4B plays' }]
  },
  {
    id: 'exact',
    title: 'Exact',
    artists: [{ name: 'Fixture Artist' }],
    flex_columns: [{ title: 'Exact' }, { title: 'Fixture Artist' }, { title: '1,250,000 plays' }]
  },
  {
    id: 'unknown',
    title: 'Unknown',
    artists: [{ name: 'Fixture Artist' }]
  }
]);

if (JSON.stringify(rankedArtistTracks.map(track => track.id)) !==
    JSON.stringify(['billions', 'millions', 'exact', 'unknown'])) {
  throw new Error(`Artist songs were not ranked by lifetime views: ${JSON.stringify(rankedArtistTracks)}`);
}
if (lifetimeViewCount({ views: '2.5B views' }) !== 2_500_000_000) {
  throw new Error('View-count suffix parsing failed.');
}

const sourceOrderedSearchTracks = searchTracksInSourceOrder([
  {
    id: 'first',
    title: 'First result',
    artists: [{ name: 'Fixture Artist' }],
    views: '10 plays'
  },
  {
    id: 'second',
    title: 'Second result',
    artists: [{ name: 'Fixture Artist' }],
    views: '10B plays'
  },
  {
    id: 'first',
    title: 'Duplicate first result',
    artists: [{ name: 'Fixture Artist' }]
  }
]);
if (JSON.stringify(sourceOrderedSearchTracks.map(track => track.id)) !==
    JSON.stringify(['first', 'second'])) {
  throw new Error(
    `Search result source order was not preserved: ${JSON.stringify(sourceOrderedSearchTracks)}`
  );
}

const promotedSearchItems = topSearchTrackItems({
  contents: [
    { type: 'MusicCardShelf', contents: [] },
    {
      contents: [{
        id: 'video',
        item_type: 'video',
        title: 'Video',
        authors: [{ name: 'Video Artist' }]
      }]
    },
    { contents: [{ id: 'artist', item_type: 'artist', title: 'Artist' }] },
    {
      contents: [{
        id: 'song',
        item_type: 'song',
        title: 'Song',
        artists: [{ name: 'Song Artist' }]
      }]
    },
    { contents: [{ id: 'album', item_type: 'album', title: 'Album' }] },
    {
      item_type: 'video',
      id: 'direct-video',
      title: 'Direct Video',
      authors: [{ name: 'Direct Artist' }]
    }
  ]
}, 2);
if (JSON.stringify(promotedSearchItems.map(item => item.id)) !==
    JSON.stringify(['video', 'song'])) {
  throw new Error(`Unexpected promoted search items: ${JSON.stringify(promotedSearchItems)}`);
}
if (tracks[1].artist !== 'Wrapped Artist' || tracks[1].artworkURL !== 'large') {
  throw new Error(`Wrapped recommendation metadata was not normalized: ${JSON.stringify(tracks[1])}`);
}
if (JSON.stringify(tracks[0].artistIDs) !== JSON.stringify(['UC-direct-artist']) ||
    tracks[0].albumID !== 'MPR-direct-album' || tracks[0].albumName !== 'Direct Album') {
  throw new Error(`Direct recording identity was not preserved: ${JSON.stringify(tracks[0])}`);
}
if (tracks[0].viewCount !== 12_500_000) {
  throw new Error(`Recommendation popularity was not preserved: ${JSON.stringify(tracks[0])}`);
}
if (JSON.stringify(tracks[1].artistIDs) !== JSON.stringify(['UC-wrapped-artist']) ||
    tracks[1].albumID !== 'MPR-wrapped-album' || tracks[1].albumName !== 'Wrapped Album') {
  throw new Error(`Wrapped recording identity was not preserved: ${JSON.stringify(tracks[1])}`);
}

const collaborationTrack = trackMetadata({
  id: 'on-my-way',
  title: 'On My Way',
  artists: [
    { name: 'Sabrina Carpenter', channel_id: 'UC-sabrina' },
    { name: 'Farruko', channel_id: 'UC-farruko' },
    {
      name: '& Alan Walker',
      // This response variant omits the ID here; the linked byline below must
      // enrich this exact credit without shifting any collaborator identity.
      thumbnails: [{ url: 'alan-avatar', width: 240, height: 240 }]
    }
  ],
  flex_columns: [{ title: { runs: [] } }, { title: { runs: [
    { text: 'Sabrina Carpenter', endpoint: { payload: { browseId: 'UC-sabrina' } } },
    { text: ', ' },
    { text: 'Farruko', endpoint: { payload: { browseId: 'UC-farruko' } } },
    { text: ' & ' },
    { text: 'Alan Walker', endpoint: { payload: { browseId: 'UC-alan' } } }
  ] } }],
  // An uploader must not be appended to stronger music-artist credits.
  author: { name: 'Uploader', channel_id: 'UC-uploader' }
});
if (collaborationTrack.artist !== 'Sabrina Carpenter, Farruko, Alan Walker' ||
    JSON.stringify(collaborationTrack.artistIDs) !==
      JSON.stringify(['UC-sabrina', 'UC-farruko', 'UC-alan']) ||
    JSON.stringify(collaborationTrack.artistCredits) !== JSON.stringify([
  { id: 'UC-sabrina', name: 'Sabrina Carpenter', artworkURL: null },
  { id: 'UC-farruko', name: 'Farruko', artworkURL: null },
  { id: 'UC-alan', name: 'Alan Walker', artworkURL: 'alan-avatar' }
])) {
  throw new Error(`Artist names were not kept paired with browse IDs: ${JSON.stringify(collaborationTrack)}`);
}

const missingMiddleID = artistCredits({
  artists: [
    { name: 'First Artist', channel_id: 'UC-first' },
    { name: 'Middle Artist' },
    { name: 'Third Artist', channel_id: 'UC-third' }
  ]
});
if (JSON.stringify(missingMiddleID.map(credit => credit.id)) !==
    JSON.stringify(['UC-first', null, 'UC-third'])) {
  throw new Error(`A missing browse ID shifted later artist identity: ${JSON.stringify(missingMiddleID)}`);
}

const enrichedMiddleID = artistCredits({
  artists: [
    { name: 'First Artist', channel_id: 'UC-first' },
    { name: 'Middle Artist' },
    { name: 'Third Artist', channel_id: 'UC-third' }
  ],
  flex_columns: [{ title: { runs: [] } }, { title: { runs: [
    { text: 'Middle Artist', endpoint: { payload: { browseId: 'UC-middle' } } }
  ] } }]
});
if (JSON.stringify(enrichedMiddleID.map(credit => credit.id)) !==
    JSON.stringify(['UC-first', 'UC-middle', 'UC-third'])) {
  throw new Error(`Name-matched byline enrichment changed artist order: ${JSON.stringify(enrichedMiddleID)}`);
}

const linkedRunCredits = artistCredits({
  flex_columns: [{ title: { runs: [] } }, { title: { runs: [
    { text: 'First Artist', endpoint: { payload: { browseId: 'UC-first' } } },
    { text: ', ' },
    { text: 'Middle Artist', endpoint: { payload: { browseId: 'UC-middle' } } },
    { text: ' & ' },
    { text: 'Third Artist', endpoint: { payload: { browseId: 'UC-third' } } }
  ] } }]
});
if (linkedRunCredits.map(credit => credit.name).join('|') !==
    'First Artist|Middle Artist|Third Artist') {
  throw new Error(`Linked byline separators changed artist order: ${JSON.stringify(linkedRunCredits)}`);
}

const punctuationName = artistCredits({
  artists: [{ name: 'Earth, Wind & Fire', channel_id: 'UC-ewf' }]
});
if (punctuationName.length !== 1 || punctuationName[0].name !== 'Earth, Wind & Fire') {
  throw new Error(`Punctuation inside one artist name was split: ${JSON.stringify(punctuationName)}`);
}

const artists = artistSummaries([
  {
    id: 'UC-fixture',
    name: 'Fixture Artist',
    subtitle: { text: 'Artist • 12M monthly audience' },
    thumbnails: [
      { url: 'artist-small', width: 120, height: 120 },
      { url: 'artist-large', width: 540, height: 540 }
    ]
  },
  { id: 'UC-fixture', name: 'Duplicate Artist' },
  { id: 'video-id', name: 'Not an artist' }
]);

if (artists.length !== 1 || artists[0].subtitle !== '12M monthly audience' || artists[0].artworkURL !== 'artist-large') {
  throw new Error(`Artist search metadata was not normalized: ${JSON.stringify(artists)}`);
}

const playlists = playlistSummaries([
  {
    id: 'VLPL-smaller',
    title: { text: 'Smaller Playlist' },
    subtitle: { text: 'Fixture Curator • 800K views' },
    thumbnails: [{ url: 'playlist-smaller', width: 544, height: 544 }]
  },
  {
    id: 'VLPL-fixture',
    title: { text: 'Fixture Playlist' },
    subtitle: { text: 'Fixture Curator • 25 songs' },
    views: '2.5M views',
    author: { name: 'Fixture Curator', channel_id: 'UC-curator' },
    item_count: '25 songs',
    thumbnails: [
      { url: 'playlist-small', width: 120, height: 120 },
      { url: 'playlist-large', width: 544, height: 544 }
    ]
  },
  {
    id: 'VLPL-fixture',
    title: { text: 'Duplicate Playlist' }
  },
  {
    title: { text: 'Missing ID' }
  }
]);

if (playlists.length !== 2 ||
    playlists[0].id !== 'VLPL-fixture' ||
    playlists[0].title !== 'Fixture Playlist' ||
    playlists[0].subtitle !== 'Fixture Curator • 25 songs' ||
    playlists[0].artworkURL !== 'playlist-large' ||
    playlists[1].id !== 'VLPL-smaller') {
  throw new Error(`Playlist search metadata was not normalized: ${JSON.stringify(playlists)}`);
}

const relevantArtists = relevantArtistSummaries([
  {
    id: 'UC-fixture',
    name: 'Fixture Artist',
    subtitle: { text: 'Artist • 12M monthly audience' }
  },
  { id: 'UC-unrelated', name: 'Someone Else' }
], 'songs by Fixture Artist');
if (relevantArtists.length !== 1 || relevantArtists[0].id !== 'UC-fixture') {
  throw new Error(`Relevant artist filtering failed: ${JSON.stringify(relevantArtists)}`);
}
if (relevantArtistSummaries([
  { id: 'UC-unrelated', name: 'Someone Else' }
], 'A Song Title').length) {
  throw new Error('An unrelated artist was surfaced for a song-title query.');
}

const alanWalkerMatches = relevantArtistSummaries([
  {
    id: 'UC-small-alan',
    name: 'Alan Walker',
    subtitle: { text: 'Artist • 800 subscribers' }
  },
  {
    id: 'UC-official-alan',
    name: 'Alan Walker',
    subtitle: { text: 'Artist • 46.2M subscribers' }
  }
], '& Alan Walker');
if (alanWalkerMatches[0]?.id !== 'UC-official-alan') {
  throw new Error(`Audience ranking selected the wrong exact-name artist: ${JSON.stringify(alanWalkerMatches)}`);
}

const preciseTaylorMatch = relevantArtistSummaries([
  {
    id: 'UC-taylor-official',
    name: 'Taylor Swift',
    subtitle: { text: 'Artist • 120M subscribers' }
  },
  { id: 'UC-taylor-karaoke', name: 'Taylor Swift Karaoke' },
  { id: 'UC-taylor-archive', name: 'Taylor Swift Archive' }
], 'Taylor Swift', 3, [{
  title: 'Cruel Summer',
  artistIDs: ['UC-taylor-official'],
  artistCredits: [{ id: 'UC-taylor-official', name: 'Taylor Swift' }]
}]);
if (preciseTaylorMatch.length !== 1 || preciseTaylorMatch[0].id !== 'UC-taylor-official') {
  throw new Error(`Weak artist channels were surfaced: ${JSON.stringify(preciseTaylorMatch)}`);
}

const songTitleCollision = relevantArtistSummaries([
  { id: 'UC-random-hello', name: 'Hello' }
], 'Hello', 3, [{
  title: 'Hello',
  artistIDs: ['UC-adele'],
  artistCredits: [{ id: 'UC-adele', name: 'Adele' }]
}]);
if (songTitleCollision.length) {
  throw new Error(`A song-title channel was surfaced as an artist: ${JSON.stringify(songTitleCollision)}`);
}

const establishedArtistTitleCollision = relevantArtistSummaries([
  {
    id: 'UC-beyond',
    name: 'Beyond',
    subtitle: { text: 'Artist • 3.54M monthly audience' }
  }
], 'Beyond', 3, [{
  title: 'Beyond',
  artistIDs: ['UC-leon-bridges'],
  artistCredits: [{ id: 'UC-leon-bridges', name: 'Leon Bridges' }]
}]);
if (establishedArtistTitleCollision[0]?.id !== 'UC-beyond') {
  throw new Error(`An established exact-name artist was hidden by a song-title collision: ${JSON.stringify(establishedArtistTitleCollision)}`);
}

const creditedAliasMatch = relevantArtistSummaries([{
  id: 'UC-c418',
  name: 'Daniel Rosenfeld',
  subtitle: { text: 'Artist • 34.4M monthly audience' }
}], 'C418', 3, [{
  title: 'Aria Math',
  artistIDs: ['UC-c418'],
  artistCredits: [{ id: 'UC-c418', name: 'C418' }]
}]);
if (creditedAliasMatch[0]?.id !== 'UC-c418' || creditedAliasMatch[0]?.name !== 'C418') {
  throw new Error(`A credited stage-name alias did not resolve its artist page: ${JSON.stringify(creditedAliasMatch)}`);
}

const localizedUniqueMatch = relevantArtistSummaries([{
  id: 'UC-michael-wong',
  name: 'Michael Wong',
  subtitle: { text: 'Artist • 2.31M monthly audience' }
}], '光良', 3, [{
  title: 'Fairy Tale',
  artistIDs: ['UC-michael-wong'],
  artistCredits: [{ id: 'UC-michael-wong', name: 'Michael Wong' }]
}]);
if (localizedUniqueMatch[0]?.id !== 'UC-michael-wong') {
  throw new Error(`A localized name did not resolve the sole song-backed artist: ${JSON.stringify(localizedUniqueMatch)}`);
}

const apiResolvedLocalizedArtist = await resolveTrackArtists({
  music: {
    getUpNext: async () => ({
      contents: [{
        video_id: 'localized-song',
        title: '童話',
        author: '光良',
        album: { id: 'MPR-localized', name: '童話' }
      }]
    }),
    getAlbum: async () => ({
      header: {
        title: { text: '童話' },
        author: {
          name: 'Michael Wong',
          channel_id: 'UC-michael-wong'
        }
      },
      contents: [{
        video_id: 'localized-song',
        title: '童話',
        author: '光良'
      }]
    }),
    getArtist: async artistID => ({
      header: { title: { text: artistID === 'UC-michael-wong' ? 'Michael Wong' : '' } }
    }),
    search: async () => { throw new Error('Text search should not be needed'); }
  }
}, {
  videoId: 'localized-song',
  albumId: 'MPR-localized',
  title: '童話',
  fallbackNames: ['光良']
});
if (apiResolvedLocalizedArtist[0]?.id !== 'UC-michael-wong' ||
    apiResolvedLocalizedArtist[0]?.name !== '光良') {
  throw new Error(`Album API identity did not resolve a localized artist alias: ${JSON.stringify(apiResolvedLocalizedArtist)}`);
}

const apiResolvedCollaboration = await resolveTrackArtists({
  music: {
    getUpNext: async () => ({
      contents: [{
        video_id: 'collaboration-song',
        title: 'Collaboration',
        artists: [
          { name: 'First Artist', channel_id: 'UC-first' },
          { name: 'Second Artist', channel_id: 'UC-second' },
          { name: 'Third Artist', channel_id: 'UC-third' }
        ]
      }]
    }),
    getArtist: async artistID => ({
      header: { title: { text: artistID } }
    }),
    search: async () => { throw new Error('Text search should not be needed'); }
  }
}, {
  videoId: 'collaboration-song',
  title: 'Collaboration',
  fallbackNames: ['First Artist', 'Second Artist', 'Third Artist']
});
if (JSON.stringify(apiResolvedCollaboration.map(artist => artist.id)) !==
    JSON.stringify(['UC-first', 'UC-second', 'UC-third'])) {
  throw new Error(`API artist resolution lost collaboration order: ${JSON.stringify(apiResolvedCollaboration)}`);
}

const artistWithinSongQuery = relevantArtistSummaries([
  { id: 'UC-adele', name: 'Adele' }
], 'Adele Hello', 3, [{
  title: 'Hello',
  artistIDs: ['UC-adele'],
  artistCredits: [{ id: 'UC-adele', name: 'Adele' }]
}]);
if (artistWithinSongQuery[0]?.id !== 'UC-adele') {
  throw new Error(`A credited artist in a song query was hidden: ${JSON.stringify(artistWithinSongQuery)}`);
}

const preview = artistPageSummary({
  header: {
    title: { text: 'Canonical Artist' },
    thumbnail: [{ url: 'canonical-avatar', width: 544, height: 544 }]
  }
}, 'UC-preview', 'Fallback Artist', 'fallback-avatar');
if (preview.id !== 'UC-preview' || preview.name !== 'Canonical Artist' ||
    preview.artworkURL !== 'canonical-avatar') {
  throw new Error(`Lightweight artist preview was not normalized: ${JSON.stringify(preview)}`);
}

const detail = artistPageMetadata({
  header: {
    title: { text: 'Fixture Artist' },
    description: { text: 'A useful artist biography.' },
    thumbnail: [],
    foreground_thumbnail: [{ url: 'wide-banner', width: 1200, height: 500 }]
  },
  sections: [
    {
      title: { text: 'Top songs' },
      contents: [{
        id: 'top-song',
        title: 'Popular Fixture',
        artists: [{ name: 'Fixture Artist' }],
        duration: { seconds: 201 },
        views: '15M views'
      }, {
        id: 'top-hit',
        title: 'Bigger Fixture Hit',
        artists: [{ name: 'Fixture Artist' }],
        duration: { seconds: 198 },
        views: '600M views'
      }, {
        id: 'top-unknown',
        title: 'Fixture Without Count',
        artists: [{ name: 'Fixture Artist' }],
        duration: { seconds: 190 }
      }]
    },
    {
      title: { text: 'All songs' },
      contents: [{
        id: 'not-popular',
        title: 'Not In The Popular Shelf',
        artists: [{ name: 'Fixture Artist' }],
        views: '9B views'
      }]
    },
    {
      header: { title: { text: 'Albums' } },
      contents: [{
        id: 'MPR-album',
        title: { text: 'Fixture Album' },
        subtitle: { text: 'Album • 2024' },
        thumbnail: [{ url: 'album-art', width: 544, height: 544 }]
      }]
    },
    {
      header: { title: { text: 'Fans might also like' } },
      contents: [{
        id: 'UC-related',
        title: { text: 'Related Artist' },
        subtitle: { text: 'Artist • 2M monthly audience' }
      }]
    }
  ]
}, 'UC-fixture', '12M monthly audience');

if (detail.artworkURL !== 'wide-banner' ||
    JSON.stringify(detail.popularSongs.map(track => track.id)) !==
      JSON.stringify(['top-hit', 'top-song', 'top-unknown'])) {
  throw new Error(`Artist header or songs were not normalized: ${JSON.stringify(detail)}`);
}
if (JSON.stringify(detail.allSongs.map(track => track.id)) !==
    JSON.stringify(['top-hit', 'top-song', 'top-unknown'])) {
  throw new Error(`Artist all-songs catalog was not preserved: ${JSON.stringify(detail)}`);
}
if (detail.subtitle !== '12M monthly audience') {
  throw new Error(`Artist audience was not preserved in detail metadata: ${JSON.stringify(detail)}`);
}
if (detail.releaseGroups[0]?.releases[0]?.year !== '2024' || detail.relatedArtists[0]?.id !== 'UC-related') {
  throw new Error(`Artist releases or related artists were not normalized: ${JSON.stringify(detail)}`);
}

const popularityRankedReleases = artistPageMetadata({
  header: { title: { text: 'Popular Albums Artist' } },
  sections: [{
    title: { text: 'Top songs' },
    contents: [{
      id: 'smaller-album-track',
      title: 'Smaller Album Track',
      artists: [{ name: 'Popular Albums Artist' }],
      album: { id: 'MPR-smaller', name: 'Smaller Album' },
      views: '12M views'
    }, {
      id: 'hit-album-track',
      title: 'Hit Album Track',
      artists: [{ name: 'Popular Albums Artist' }],
      album: { id: 'MPR-hit', name: 'Hit Album' },
      views: '900M views'
    }]
  }, {
    title: { text: 'Albums' },
    contents: [{
      id: 'MPR-smaller',
      title: { text: 'Smaller Album' }
    }, {
      id: 'MPR-unknown',
      title: { text: 'Unknown Popularity Album' }
    }, {
      id: 'MPR-hit',
      title: { text: 'Hit Album' }
    }]
  }]
}, 'UC-popular-albums');

if (JSON.stringify(popularityRankedReleases.releaseGroups[0]?.releases.map(release => release.id)) !==
    JSON.stringify(['MPR-hit', 'MPR-smaller', 'MPR-unknown'])) {
  throw new Error(`Artist releases were not popularity ranked: ${JSON.stringify(popularityRankedReleases)}`);
}

const expandedDetail = artistPageMetadata({
  header: { title: { text: 'Expanded Artist' } },
  sections: []
}, 'UC-expanded', '', Array.from({ length: 12 }, (_, index) => ({
  id: `expanded-${index + 1}`,
  title: `Expanded Song ${index + 1}`,
  artists: [{ name: 'Expanded Artist' }],
  views: `${index + 1}M views`
})));
if (expandedDetail.popularSongs.length !== 10 ||
    expandedDetail.popularSongs[0]?.id !== 'expanded-12' ||
    expandedDetail.popularSongs.at(-1)?.id !== 'expanded-3') {
  throw new Error(`Expanded popular songs were not capped at 10: ${JSON.stringify(expandedDetail)}`);
}
if (expandedDetail.allSongs.length !== 12 ||
    expandedDetail.allSongs[0]?.id !== 'expanded-12' ||
    expandedDetail.allSongs.at(-1)?.id !== 'expanded-1') {
  throw new Error(`Expanded all-songs catalog was not popularity ranked: ${JSON.stringify(expandedDetail)}`);
}

const album = albumPageMetadata({
  header: {
    title: { text: 'Fixture Album' },
    subtitle: {
      text: 'Album • Fixture Artist • 2024',
      runs: [{
        text: 'Fixture Artist',
        endpoint: { payload: { browseId: 'UC-fixture' } }
      }]
    },
    second_subtitle: { text: '2 songs • 7 minutes' },
    description: { text: 'Album liner notes.' },
    thumbnails: [{ url: 'album-cover', width: 544, height: 544 }]
  },
  contents: [{
    id: 'album-track-1',
    title: 'First Album Track',
    duration: { seconds: 180 }
  }, {
    id: 'album-track-2',
    title: 'Second Album Track',
    artists: [{ name: 'Guest Artist', channel_id: 'UC-guest' }],
    duration: { seconds: 240 }
  }]
}, 'MPR-fixture');
if (album.title !== 'Fixture Album' || album.artworkURL !== 'album-cover' ||
    album.artist?.id !== 'UC-fixture' || album.tracks.length !== 2 ||
    album.tracks[0]?.artist !== 'Fixture Artist' ||
    album.tracks[0]?.albumID !== 'MPR-fixture' ||
    album.tracks[0]?.artworkURL !== 'album-cover') {
  throw new Error(`Album page was not normalized: ${JSON.stringify(album)}`);
}

const playlistDetail = playlistPageMetadata({
  header: {
    title: { text: 'Fixture Playlist' },
    subtitle: { text: 'Fixture Curator • 2 songs' },
    second_subtitle: { text: '7 minutes' },
    description: { text: 'A useful playlist description.' },
    thumbnails: [
      { url: 'playlist-detail-small', width: 120, height: 120 },
      { url: 'playlist-detail-cover', width: 544, height: 544 }
    ]
  },
  contents: [{
    id: 'playlist-track-1',
    title: 'First Playlist Track',
    artists: [{ name: 'First Artist', channel_id: 'UC-first' }],
    duration: { seconds: 180 }
  }, {
    id: 'playlist-track-2',
    title: 'Second Playlist Track',
    artists: [{ name: 'Second Artist', channel_id: 'UC-second' }],
    duration: { seconds: 240 }
  }, {
    id: 'playlist-track-3',
    title: 'Third Playlist Track',
    author: { name: 'Fixture Curator', channel_id: 'UC-curator' },
    flex_columns: [{ title: { runs: [] } }, { title: { runs: [
      { text: 'Third Artist' },
      { text: ' • ' },
      { text: 'Third Album' }
    ] } }],
    album: { name: 'Third Album' },
    duration: { seconds: 210 }
  }, {
    id: 'playlist-track-4',
    item_type: 'video',
    title: 'Fourth Artist - Fourth Playlist Track (Lyrics)',
    authors: [{
      name: 'Fixture Curator',
      channel_id: 'UC-curator',
      endpoint: {
        payload: {
          browseId: 'UC-curator',
          browseEndpointContextSupportedConfigs: {
            browseEndpointContextMusicConfig: {
              pageType: 'MUSIC_PAGE_TYPE_USER_CHANNEL'
            }
          }
        }
      }
    }],
    duration: { seconds: 220 }
  }, {
    id: 'playlist-track-1',
    title: 'Duplicate Playlist Track'
  }, {
    title: 'Missing Track ID'
  }]
}, 'VLPL-fixture', {
  title: 'Fallback Playlist',
  artworkURL: 'fallback-playlist-cover',
  subtitle: 'Fallback Curator'
});

if (playlistDetail.id !== 'VLPL-fixture' ||
    playlistDetail.title !== 'Fixture Playlist' ||
    playlistDetail.artworkURL !== 'playlist-detail-cover' ||
    !playlistDetail.subtitle.includes('Fixture Curator') ||
    playlistDetail.description !== 'A useful playlist description.' ||
    JSON.stringify(playlistDetail.tracks.map(track => track.id)) !==
      JSON.stringify([
        'playlist-track-1',
        'playlist-track-2',
        'playlist-track-3',
        'playlist-track-4',
        'playlist-track-1'
      ]) ||
    playlistDetail.tracks[2]?.artist !== 'Third Artist' ||
    playlistDetail.tracks[3]?.artist !== 'Unknown Artist' ||
    playlistDetail.tracks[3]?.artistCredits?.length !== 0 ||
    playlistDetail.tracks[4]?.title !== 'Duplicate Playlist Track' ||
    playlistDetail.tracks[0]?.artist !== 'First Artist') {
  throw new Error(`Playlist page was not normalized: ${JSON.stringify(playlistDetail)}`);
}

const unresolvedUploaderTrack = {
  id: 'unresolved-uploader-track',
  item_type: 'video',
  title: "Jung Kook 'Still With You' Lyrics",
  authors: [{
    name: 'Lyrics Uploader',
    channel_id: 'UC-uploader',
    endpoint: {
      payload: {
        browseId: 'UC-uploader',
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_USER_CHANNEL'
          }
        }
      }
    }
  }],
  duration: { seconds: 240 }
};
const canonicalUploaderOverride = playlistTrackArtistOverride(
  unresolvedUploaderTrack,
  [{
    id: 'canonical-song',
    item_type: 'song',
    title: 'Still With You',
    artists: [{
      name: 'Jung Kook',
      channel_id: 'UC-jung-kook',
      endpoint: {
        payload: {
          browseId: 'UC-jung-kook',
          browseEndpointContextSupportedConfigs: {
            browseEndpointContextMusicConfig: {
              pageType: 'MUSIC_PAGE_TYPE_ARTIST'
            }
          }
        }
      }
    }],
    duration: { seconds: 242 }
  }]
);
if (!playlistTrackNeedsArtistEnrichment(unresolvedUploaderTrack) ||
    canonicalUploaderOverride?.artist !== 'Jung Kook' ||
    JSON.stringify(canonicalUploaderOverride?.artistIDs) !==
      JSON.stringify(['UC-jung-kook'])) {
  throw new Error(
    `Uploader-channel artist enrichment failed: ${JSON.stringify(canonicalUploaderOverride)}`
  );
}

const reversedTitleOverride = playlistTrackArtistOverride({
  id: 'reversed-title-upload',
  item_type: 'video',
  title: 'Close With Desires - Teo Glacier (Lyrics Video)',
  authors: [{
    name: 'Lyrics Uploader',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_USER_CHANNEL'
          }
        }
      }
    }
  }]
}, [{
  id: 'close-with-desires',
  item_type: 'song',
  title: 'Close With Desires',
  artists: [{
    name: 'teo glacier',
    channel_id: 'UC-teo',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }]
}]);
if (reversedTitleOverride?.artist !== 'teo glacier') {
  throw new Error(
    `A song-title prefix was mistaken for the artist: ${JSON.stringify(reversedTitleOverride)}`
  );
}

const explicitArtistOverride = playlistTrackArtistOverride({
  id: 'explicit-artist-upload',
  item_type: 'video',
  title: 'BLACKPINK - DDU-DU DDU-DU THE BALLAD',
  authors: [{
    name: 'Video Uploader',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_USER_CHANNEL'
          }
        }
      }
    }
  }],
  duration: { seconds: 220 }
}, [{
  id: 'canonical-blackpink-song',
  item_type: 'song',
  title: 'DDU-DU DDU-DU',
  artists: [{
    name: 'BLACKPINK',
    channel_id: 'UC-blackpink',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }],
  duration: { seconds: 210 }
}, {
  id: 'closer-cover-song',
  item_type: 'song',
  title: 'DDU-DU DDU-DU THE BALLAD',
  artists: [{
    name: 'Cover Artist',
    channel_id: 'UC-cover',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }],
  duration: { seconds: 220 }
}]);
if (explicitArtistOverride?.artist !== 'BLACKPINK') {
  throw new Error(
    `An explicitly named artist lost to a closer cover: ${JSON.stringify(explicitArtistOverride)}`
  );
}

const mixedUploaderOverride = playlistTrackArtistOverride({
  id: 'mixed-uploader-credit',
  item_type: 'video',
  title: 'Official Artist - Credited Song',
  authors: [{
    name: 'Playlist Curator',
    endpoint: {
      payload: {
        browseId: 'UC-curator',
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_USER_CHANNEL'
          }
        }
      }
    }
  }, {
    name: 'Official Artist',
    endpoint: {
      payload: {
        browseId: 'UC-official',
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }]
});
if (mixedUploaderOverride?.artist !== 'Official Artist' ||
    JSON.stringify(mixedUploaderOverride?.artistIDs) !==
      JSON.stringify(['UC-official'])) {
  throw new Error(
    `A mixed uploader credit was not removed: ${JSON.stringify(mixedUploaderOverride)}`
  );
}

const officialCreatorOptions = {
  playlistCreatorNames: ['Official Playlist Curator']
};
const officialCreatorVideo = {
  id: 'official-creator-video',
  item_type: 'video',
  title: 'Different Artist - Different Song',
  authors: [{
    name: 'Official Playlist Curator',
    endpoint: {
      payload: {
        browseId: 'UC-official-curator',
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }]
};
const officialCreatorOverride = playlistTrackArtistOverride(
  officialCreatorVideo,
  [{
    id: 'different-song',
    item_type: 'song',
    title: 'Different Song',
    artists: [{
      name: 'Different Artist',
      channel_id: 'UC-different',
      endpoint: {
        payload: {
          browseEndpointContextSupportedConfigs: {
            browseEndpointContextMusicConfig: {
              pageType: 'MUSIC_PAGE_TYPE_ARTIST'
            }
          }
        }
      }
    }]
  }],
  officialCreatorOptions
);
if (!playlistTrackNeedsArtistEnrichment(
      officialCreatorVideo,
      officialCreatorOptions
    ) ||
    officialCreatorOverride?.artist !== 'Different Artist') {
  throw new Error(
    `An official-channel playlist creator was trusted as the song artist: ${
      JSON.stringify(officialCreatorOverride)
    }`
  );
}

if (playlistTrackNeedsArtistEnrichment({
  id: 'creator-song',
  item_type: 'song',
  title: 'A Real Creator Song',
  artists: [{
    name: 'Official Playlist Curator',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }]
}, officialCreatorOptions)) {
  throw new Error('A genuine song by the playlist creator was treated as an uploader');
}

const bylineOnlyVideo = {
  id: 'byline-only-video',
  item_type: 'video',
  title: 'Real Artist - Byline Song',
  flex_columns: [{ title: { runs: [] } }, { title: { runs: [
    { text: 'Playlist Curator' },
    { text: ' • ' },
    { text: '3:10' }
  ] } }]
};
const bylineOnlyOverride = playlistTrackArtistOverride(bylineOnlyVideo);
if (!playlistTrackNeedsArtistEnrichment(bylineOnlyVideo) ||
    bylineOnlyOverride?.artist !== 'Unknown Artist') {
  throw new Error(
    `An unlinked video byline was trusted as its artist: ${JSON.stringify(bylineOnlyOverride)}`
  );
}

if (playlistTrackNeedsArtistEnrichment({
  item_type: 'video',
  authors: [{
    name: 'Official Artist',
    endpoint: {
      payload: {
        browseEndpointContextSupportedConfigs: {
          browseEndpointContextMusicConfig: {
            pageType: 'MUSIC_PAGE_TYPE_ARTIST'
          }
        }
      }
    }
  }]
})) {
  throw new Error('An official artist video was treated as an uploader-channel track.');
}

const fallbackPlaylistDetail = playlistPageMetadata({
  header: {},
  contents: []
}, 'VLPL-fallback', playlists[0]);
if (fallbackPlaylistDetail.id !== 'VLPL-fallback' ||
    fallbackPlaylistDetail.title !== 'Fixture Playlist' ||
    fallbackPlaylistDetail.artworkURL !== 'playlist-large' ||
    fallbackPlaylistDetail.subtitle !== 'Fixture Curator • 25 songs' ||
    fallbackPlaylistDetail.tracks.length !== 0) {
  throw new Error(`Playlist detail fallbacks were not preserved: ${JSON.stringify(fallbackPlaylistDetail)}`);
}

console.log(JSON.stringify({
  recommendationMetadata: 'ok',
  artistMetadata: 'ok',
  albumMetadata: 'ok',
  playlistMetadata: 'ok',
  artistRelevance: 'ok',
  tracks,
  artist: artists[0],
  playlist: playlists[0],
  detail,
  playlistDetail
}, null, 2));
