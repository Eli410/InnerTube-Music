import assert from 'node:assert/strict';
import { YTNodes } from 'youtubei.js/web';
import { CatalogSearchManager, normalizeCatalogPage } from '../WebBridge/catalog-search.js';

const browse = (id, pageType) => ({ payload: {
  browseId: id,
  browseEndpointContextSupportedConfigs: {
    browseEndpointContextMusicConfig: { pageType }
  }
} });
const artist = (id, name = 'Example Artist') => ({
  item_type: 'artist', id, name, subtitle: { text: 'Artist • 12M listeners' }
});
const song = (id, title = id) => ({
  item_type: 'song', id, title,
  artists: [{ name: 'Example Artist', channel_id: 'UC-example' }],
  duration: { seconds: 180 }
});
const album = (id, title = id) => ({
  item_type: 'album', id, title,
  author: { name: 'Album Artist', channel_id: 'UC-album-artist' },
  year: '2024',
  flex_columns: [{ title: { text: title } }, { title: { text: 'Album • Album Artist • 2024' } }]
});
const playlist = (id, views) => ({ item_type: 'playlist', id, title: id, views });
const page = (items, next) => ({
  contents: [{ title: { text: '本地化标题' }, contents: items }],
  has_continuation: Boolean(next),
  ...(next ? { getContinuation: next } : {})
});
const continuation = (items, next) => ({
  contents: { contents: items },
  has_continuation: Boolean(next),
  ...(next ? { getContinuation: next } : {})
});
function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((accept, fail) => { resolve = accept; reject = fail; });
  return { promise, resolve, reject };
}
function manager(search, options = {}) {
  let cursor = 0;
  return new CatalogSearchManager({ music: { search } }, {
    makeCursor: () => `cursor-${++cursor}`, ...options
  });
}
const cursorError = error => error.code === 'search_cursor_expired';

{
  const linkedSong = new YTNodes.MusicResponsiveListItem({
    flexColumns: [
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{
        text: 'Linked song',
        navigationEndpoint: { watchEndpoint: {
          videoId: 'linked-song-id',
          watchEndpointMusicSupportedConfigs: {
            watchEndpointMusicConfig: { musicVideoType: 'MUSIC_VIDEO_TYPE_ATV' }
          }
        } }
      }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [
        { text: 'Linked artist', navigationEndpoint: { browseEndpoint: { browseId: 'UC-linked' } } },
        { text: ' • ' }, { text: '3:30' }
      ] } } }
    ]
  });
  assert.equal(linkedSong.item_type, 'song');
  assert.equal(linkedSong.id, undefined, 'The upstream parser does not lift the flex-column video ID');
  const normalized = normalizeCatalogPage(page([linkedSong]), 'songs');
  assert.equal(normalized.tracks[0].id, 'linked-song-id');
  assert.equal(normalized.tracks[0].artist, 'Linked artist');
  assert.equal(normalized.tracks[0].mediaType, 'song');
}

{
  const musicEndpoint = (id, type) => ({ payload: {
    videoId: id,
    watchEndpointMusicSupportedConfigs: { watchEndpointMusicConfig: { musicVideoType: type } }
  } });
  const card = type => ({
    type: 'MusicCardShelf', title: { text: 'Mr. Blue Sky' },
    on_tap: musicEndpoint(type, type)
  });
  for (const [type, expected] of [
    ['MUSIC_VIDEO_TYPE_ATV', 'song'], ['MUSIC_VIDEO_TYPE_OMV', 'video'], ['MUSIC_VIDEO_TYPE_UGC', 'video']
  ]) {
    assert.equal(normalizeCatalogPage({ contents: [card(type)] }).tracks[0].mediaType, expected);
  }
  const result = normalizeCatalogPage(page([
    song('audio'), { ...song('video'), item_type: 'video' },
    { id: 'unknown', title: 'Unknown', endpoint: { payload: { videoId: 'unknown' } } }
  ]));
  assert.deepEqual(result.tracks.map(track => track.mediaType), ['song', 'video', null]);
  assert.equal(normalizeCatalogPage(page([
    { id: 'typed-song', title: 'Song', endpoint: { payload: { videoId: 'typed-song' } } }
  ]), 'songs').tracks[0].mediaType, 'song');
}

{
  const topArtist = {
    type: 'MusicCardShelf', title: { text: '光良' },
    subtitle: { text: 'Artist • 2M listeners' },
    on_tap: browse('UC-featured', 'MUSIC_PAGE_TYPE_ARTIST'),
    thumbnail: { contents: [{ url: 'portrait', width: 500, height: 500 }] },
    contents: [song('card-song')]
  };
  const result = normalizeCatalogPage({
    contents: [topArtist, { contents: [
      artist('UC-second', 'Taylor Swift'),
      artist('UC-third', 'Taylor Swift'),
      artist('UC-second', 'Duplicate'),
      album('MPR-album'),
      playlist('VL-low', '100 views'),
      playlist('VL-high', '999M views')
    ] }],
    showing_results_for: {
      corrected_query: { text: 'Taylor Swift' }, original_query: { text: 'Taylr Swift' }
    }
  });
  assert.deepEqual(result.topResult, { category: 'artists', id: 'UC-featured' });
  assert.deepEqual(result.artists.map(value => value.id), ['UC-featured', 'UC-second', 'UC-third']);
  assert.equal(result.artists[0].artworkURL, 'portrait');
  assert.deepEqual(result.tracks.map(value => value.id), ['card-song']);
  assert.deepEqual(result.playlists.map(value => value.id), ['VL-low', 'VL-high']);
  assert.equal(result.albums[0].subtitle, 'Album • Album Artist • 2024');
  assert.equal(result.albums[0].artist, 'Album Artist');
  assert.equal(result.albums[0].year, '2024');
  assert.deepEqual(result.correction, {
    kind: 'automatic', query: 'Taylor Swift', originalQuery: 'Taylr Swift'
  });
}

{
  const channel = {
    type: 'MusicCardShelf', item_type: 'artist', id: 'UC-user-channel',
    title: { text: 'Taylor Swift' },
    on_tap: browse('UC-user-channel', 'MUSIC_PAGE_TYPE_USER_CHANNEL')
  };
  const result = normalizeCatalogPage({ contents: [channel] });
  assert.equal(result.topResult, undefined, 'An exact-name user channel is not an artist top result');
  assert.equal(result.artists.length, 0, 'The UC and artist item_type fallbacks do not reinstate channels');
  const filtered = normalizeCatalogPage(page([
    { ...channel, endpoint: channel.on_tap },
    { ...artist('UC-artist', 'Taylor Swift'), endpoint: browse('UC-artist', 'MUSIC_PAGE_TYPE_ARTIST') }
  ]), 'artists');
  assert.deepEqual(filtered.artists.map(value => value.id), ['UC-artist']);
}

{
  const typed = normalizeCatalogPage(page([
    ...Array.from({ length: 35 }, (_, i) => artist(`UC-${i}`, i % 2 ? 'Same Name' : 'Another Name')),
    song('wrong-category'), artist('UC-0', 'Duplicate')
  ]), 'artists');
  assert.equal(typed.artists.length, 35, 'Artist results are not capped or filtered against songs');
  assert.equal(typed.tracks.length, 0);
  assert.deepEqual(typed.artists.map(value => value.id), Array.from({ length: 35 }, (_, i) => `UC-${i}`));
}

{
  const artistsRun = {
    text: 'Card Artist', endpoint: browse('UC-card-artist', 'MUSIC_PAGE_TYPE_ARTIST')
  };
  const cards = [
    { type: 'MusicCardShelf', title: { text: 'Card Song' },
      on_tap: { payload: { videoId: 'card-track' } },
      subtitle: { text: 'Song • Card Artist • 4:15', runs: [artistsRun] } },
    { type: 'MusicCardShelf', title: { text: 'Card Album' },
      on_tap: browse('MPR-card', 'MUSIC_PAGE_TYPE_ALBUM'),
      subtitle: { text: 'Album • Card Artist • 2025', runs: [artistsRun] } },
    { type: 'MusicCardShelf', title: { text: 'Card Playlist' },
      on_tap: browse('VL-card', 'MUSIC_PAGE_TYPE_PLAYLIST'),
      subtitle: { text: 'Curator • 20 songs' } }
  ];
  for (const [index, category] of ['songs', 'albums', 'playlists'].entries()) {
    const parsed = normalizeCatalogPage({ contents: [cards[index]] });
    assert.equal(parsed.topResult.category, category);
    const key = category === 'songs' ? 'tracks' : category;
    assert.equal(parsed[key][0].id, parsed.topResult.id, 'The top entity is included in its array');
    if (category === 'songs') {
      assert.equal(parsed.tracks[0].artist, 'Card Artist');
      assert.equal(parsed.tracks[0].duration, 255);
    }
  }
  const suggested = normalizeCatalogPage({
    contents: [], did_you_mean: { corrected_query: { text: 'Suggested artist' } }
  });
  assert.deepEqual(suggested.correction, { kind: 'suggested', query: 'Suggested artist' });
}

{
  const requests = [];
  const delayedArtists = deferred();
  const service = manager(async (query, filter) => {
    requests.push([query, filter.type]);
    if (filter.type === 'artist') return delayedArtists.promise;
    if (filter.type === 'playlist') throw new Error('Playlist unavailable');
    return page(filter.type === 'album' ? [album('MPR-hit')] : [song('song-hit')]);
  });
  const artists = service.search({ query: '  Test  Query ', category: 'artists' });
  const sameArtists = service.search({ query: 'Test Query', category: 'artists' });
  const songs = await service.search({ query: 'Test Query', category: 'songs' });
  assert.equal(songs.tracks[0].id, 'song-hit', 'Songs publish while Artists is pending');
  await assert.rejects(service.search({ query: 'Test Query', category: 'playlists' }), /Playlist unavailable/);
  const albums = await service.search({ query: 'Test Query', category: 'albums' });
  assert.equal(albums.albums[0].id, 'MPR-hit');
  delayedArtists.resolve(page([artist('UC-hit')]));
  assert.deepEqual(await artists, await sameArtists);
  assert.equal(requests.filter(([, type]) => type === 'artist').length, 1);
  await service.search({ query: 'Test Query', category: 'artists' });
  assert.equal(requests.length, 4, 'Loaded first pages are cached and category switches do not refetch');
  const empty = await service.search({ query: ' ', category: 'all' });
  assert.equal(empty.artists.length, 0);
  assert.equal(requests.length, 4);
}

{
  let continuationCalls = 0;
  const pending = deferred();
  const service = manager(async () => page([song('first')], () => {
    continuationCalls += 1;
    return pending.promise;
  }));
  const first = await service.search({ query: 'query', category: 'songs' });
  const payload = { query: 'query', category: 'songs', cursor: first.nextCursor };
  const one = service.search(payload);
  const two = service.search(payload);
  pending.resolve(continuation([song('second'), song('second'), song('third')],
    async () => continuation([song('last')])));
  const second = await one;
  assert.deepEqual(second, await two);
  assert.deepEqual(second, await service.search(payload), 'Repeated cursor replays the same page and next cursor');
  assert.equal(continuationCalls, 1);
  assert.deepEqual(second.tracks.map(value => value.id), ['second', 'third']);
  const last = await service.search({ ...payload, cursor: second.nextCursor });
  assert.equal(last.tracks[0].id, 'last');
  assert.equal(last.nextCursor, undefined);
  await assert.rejects(service.search({ ...payload, query: 'different' }), cursorError);
  await assert.rejects(service.search({ ...payload, category: 'artists' }), cursorError);
}

{
  let count = 0;
  const service = manager(async () => page([song('first')], async () => {
    if (++count === 1) throw new Error('Transient failure');
    return continuation([song('retried')]);
  }));
  const first = await service.search({ query: 'retry', category: 'songs' });
  const payload = { query: 'retry', category: 'songs', cursor: first.nextCursor };
  await assert.rejects(service.search(payload), /Transient failure/);
  assert.equal((await service.search(payload)).tracks[0].id, 'retried');
  assert.equal(count, 2, 'Failure does not consume the cursor');
}

{
  let count = 0;
  const pending = deferred();
  const service = manager(async () => page([song('first')], () => {
    count += 1;
    return pending.promise;
  }), { timeoutMilliseconds: 5 });
  const first = await service.search({ query: 'timeout', category: 'songs' });
  const payload = { query: 'timeout', category: 'songs', cursor: first.nextCursor };
  await assert.rejects(service.search(payload), /timed out/);
  // Native cancellation, like timeout, can abandon an observer while the fetch
  // finishes. A later observer must get that page, not skip to its successor.
  pending.resolve(continuation([song('after-timeout')]));
  assert.equal((await service.search(payload)).tracks[0].id, 'after-timeout');
  assert.equal(count, 1);
}

{
  let now = 0;
  const service = manager(async () => page([song('first')], async () => continuation([])), {
    now: () => now, ttl: 100, firstPageLimit: 2, cursorLimit: 2
  });
  const a = await service.search({ query: 'a', category: 'songs' });
  await service.search({ query: 'b', category: 'songs' });
  await service.search({ query: 'c', category: 'songs' });
  assert.equal(service.firstPages.size, 2);
  assert.equal(service.cursors.size, 2);
  await assert.rejects(service.search({ query: 'a', category: 'songs', cursor: a.nextCursor }), cursorError);
  now = 101;
  await assert.rejects(service.search({ query: 'c', category: 'songs', cursor: 'cursor-3' }), cursorError);
  const refreshed = await service.search({ query: 'c', category: 'songs' });
  assert.ok(refreshed.nextCursor);
  const restarted = manager(async () => page([]));
  await assert.rejects(restarted.search({ query: 'c', category: 'songs', cursor: refreshed.nextCursor }), cursorError);
}

{
  let current = true;
  const pending = deferred();
  const service = manager(async () => pending.promise, {
    checkState: () => { if (!current) throw new Error('Stale session'); }
  });
  const request = service.search({ query: 'stale', category: 'songs' });
  current = false;
  pending.resolve(page([song('old')], async () => continuation([])));
  await assert.rejects(request, /Stale session/);
  assert.equal(service.cursors.size, 0, 'Old sessions cannot register fresh cursors after reset');
}

{
  // Refreshing the first page touches C1 but must not keep replaying C1's cached
  // page after its next cursor C2 expires independently.
  let now = 0;
  let firstPageCalls = 0;
  const service = manager(async () => {
    firstPageCalls += 1;
    return page([song('first')], async () => continuation([song('second')],
      async () => continuation([song('third')])));
  }, { now: () => now, ttl: 100 });
  const payload = { query: 'expiry chain', category: 'songs' };
  const first = await service.search(payload);
  const second = await service.search({ ...payload, cursor: first.nextCursor });
  now = 50;
  assert.deepEqual(await service.search(payload), first);
  now = 101;
  await assert.rejects(service.search({ ...payload, cursor: second.nextCursor }), cursorError);
  const refreshed = await service.search(payload);
  assert.equal(firstPageCalls, 2, 'First-page refresh invalidates a missing deep cursor');
  assert.notEqual(refreshed.nextCursor, first.nextCursor);
  const refreshedSecond = await service.search({ ...payload, cursor: refreshed.nextCursor });
  const refreshedThird = await service.search({ ...payload, cursor: refreshedSecond.nextCursor });
  assert.equal(refreshedThird.tracks[0].id, 'third');
}

{
  // A directly replayed continuation also rejects its stale child and releases
  // the corresponding first page so the UI's refresh action truly restarts.
  let now = 0;
  let firstPageCalls = 0;
  const service = manager(async () => {
    firstPageCalls += 1;
    return page([song('first')], async () => continuation([song('second')],
      async () => continuation([song('third')])));
  }, { now: () => now, ttl: 100 });
  const payload = { query: 'replay expired child', category: 'songs' };
  const first = await service.search(payload);
  await service.search({ ...payload, cursor: first.nextCursor });
  now = 50;
  await service.search(payload);
  now = 101;
  await assert.rejects(service.search({ ...payload, cursor: first.nextCursor }), cursorError);
  const refreshed = await service.search(payload);
  assert.equal(firstPageCalls, 2);
  assert.notEqual(refreshed.nextCursor, first.nextCursor);
}

console.log('Catalog search tests passed.');
