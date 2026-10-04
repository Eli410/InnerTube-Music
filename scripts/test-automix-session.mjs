import { AutomixSessionManager } from '../WebBridge/automix-session.js';
import { songRadio } from '../WebBridge/song-radio.js';
import { Parser, YTNodes } from 'youtubei.js/web';

function item(id, playlistID = 'RDAM-fixture') {
  return {
    video_id: id,
    title: id,
    author: `${id} artist`,
    duration: { seconds: 180 },
    endpoint: { payload: { videoId: id, playlistId: playlistID } }
  };
}

function panel(ids, continuation, playlistID = 'RDAM-fixture') {
  return {
    playlist_id: playlistID,
    continuation,
    contents: ids.map(id => item(id, playlistID))
  };
}

function radioResponse(value) {
  return {
    contents_memo: {
      getType(type) {
        if (type !== YTNodes.PlaylistPanel) throw new Error('Expected parsed PlaylistPanel lookup');
        return [value];
      }
    }
  };
}

function manager(yt, suffix = 'fixture', options = {}) {
  return new AutomixSessionManager(yt, {
    makeSessionID: () => `session-${suffix}`,
    ...options
  });
}

{
  let typedCalls = 0;
  let boundEndpoint;
  const typedContinuation = panel(['typed-1', 'typed-2'], null);
  const yt = {
    music: {
      getUpNext: async () => { throw new Error('Generic Up next should not run'); },
      getInfo: async endpoint => {
        boundEndpoint = endpoint;
        return {
          current_video_endpoint: { payload: { playlistId: 'RDAM-fixture' } },
          getUpNextContinuation: async () => {
            typedCalls += 1;
            return typedContinuation;
          }
        };
      }
    },
    actions: {
      execute: async (_, payload) => {
        if (payload.continuation) throw new Error('Raw continuation should not run');
        return radioResponse(panel(['seed-a', 'first', 'second', 'excluded'], 'typed-token'));
      }
    }
  };
  const sessions = manager(yt, 'typed');
  const started = await sessions.startSession({
    seedIDs: ['seed-a', 'seed-a'],
    excludingIDs: [],
    limit: 2
  });
  if (started.sessionID !== 'session-typed' || started.didRestart ||
      !started.hasContinuation ||
      started.candidates.map(candidate => candidate.track.id).join(',') !== 'first,second' ||
      started.candidates.map(candidate => candidate.nativeRank).join(',') !== '2,3') {
    throw new Error(`Unexpected initial Automix batch: ${JSON.stringify(started)}`);
  }

  const continued = await sessions.continueSession({
    sessionID: started.sessionID,
    excludingIDs: ['excluded'],
    limit: 3
  });
  if (typedCalls !== 1 || !boundEndpoint || continued.didRestart ||
      continued.hasContinuation ||
      continued.candidates.map(candidate => candidate.track.id).join(',') !== 'typed-1,typed-2' ||
      continued.candidates.some(candidate => candidate.seedID !== 'seed-a' ||
        candidate.continuationDepth !== 1) ||
      continued.candidates.map(candidate => candidate.nativeRank).join(',') !== '5,6') {
    throw new Error(`Typed continuation was not preserved: ${JSON.stringify(continued)}`);
  }
}

{
  let rawCalls = 0;
  const rawPanel = panel(['raw-result'], null, 'RDAM-raw');
  const yt = {
    music: {
      getUpNext: async () => panel(['seed-b', 'initial'], 'raw-token', 'RDAM-raw'),
      getInfo: async () => ({
        current_video_endpoint: { payload: { playlistId: 'RDAM-raw' } },
        getUpNextContinuation: async () => { throw new Error('Typed parser mismatch'); }
      })
    },
    actions: {
      execute: async (endpoint, payload) => {
        if (!payload.continuation) {
          return radioResponse(panel(['seed-b', 'initial'], 'raw-token', 'RDAM-raw'));
        }
        rawCalls += 1;
        if (endpoint !== '/next' || payload.continuation !== 'raw-token' ||
            payload.client !== 'YTMUSIC' || payload.parse !== true ||
            payload.videoId !== 'seed-b' || payload.playlistId !== 'RDAM-raw') {
          throw new Error(`Unexpected raw continuation payload: ${JSON.stringify(payload)}`);
        }
        return { continuation_contents: rawPanel };
      }
    }
  };
  const sessions = manager(yt, 'raw');
  const started = await sessions.startSession({ seedIDs: ['seed-b'], limit: 1 });
  const continued = await sessions.continueSession({ sessionID: started.sessionID, limit: 1 });
  if (rawCalls !== 1 || continued.didRestart || continued.hasContinuation ||
      continued.candidates[0]?.track.id !== 'raw-result' ||
      continued.candidates[0]?.continuationDepth !== 1 ||
      continued.candidates[0]?.nativeRank !== 3) {
    throw new Error(`Raw continuation fallback failed: ${JSON.stringify(continued)}`);
  }
}

{
  const requestedSeeds = [];
  const yt = {
    music: {
      getUpNext: async seedID => {
        requestedSeeds.push(seedID);
        if (seedID === 'seed-c') {
          return panel(['seed-c', 'before-restart'], 'broken-token', 'RDAM-broken');
        }
        return panel(['seed-d', 'after-restart'], null, 'RDAM-restarted');
      },
      getInfo: async () => ({
        current_video_endpoint: { payload: { playlistId: 'RDAM-broken' } },
        getUpNextContinuation: async () => { throw new Error('Typed continuation failed'); }
      })
    },
    actions: {
      execute: async (_, payload) => {
        if (payload.continuation) throw new Error('Raw continuation failed');
        return radioResponse(await yt.music.getUpNext(payload.videoId));
      }
    }
  };
  const sessions = manager(yt, 'restart');
  const started = await sessions.startSession({ seedIDs: ['seed-c', 'seed-d'], limit: 1 });
  const continued = await sessions.continueSession({ sessionID: started.sessionID, limit: 1 });
  if (!continued.didRestart || continued.hasContinuation ||
      continued.candidates[0]?.track.id !== 'after-restart' ||
      continued.candidates[0]?.seedID !== 'seed-d' ||
      continued.candidates[0]?.nativeRank !== 4 ||
      continued.candidates[0]?.continuationDepth !== 1 ||
      requestedSeeds.join(',') !== 'seed-c,seed-d') {
    throw new Error(`Stable-seed restart failed: ${JSON.stringify({ continued, requestedSeeds })}`);
  }

  if (!sessions.endSession({ sessionID: started.sessionID }).ended ||
      sessions.endSession({ sessionID: started.sessionID }).ended) {
    throw new Error('Ending an Automix session was not idempotent');
  }
}

{
  let now = 0;
  const yt = {
    music: {
      getUpNext: async () => panel(['seed-expiring', 'candidate'], null),
      getInfo: async () => undefined
    },
    actions: { execute: async () => undefined }
  };
  const sessions = manager(yt, 'expiring', { now: () => now, sessionTTL: 10 });
  const started = await sessions.startSession({ seedIDs: ['seed-expiring'], limit: 1 });
  now = 11;
  let expired = false;
  try {
    await sessions.continueSession({ sessionID: started.sessionID });
  } catch (error) {
    expired = error.message.includes('expired');
  }
  if (!expired) throw new Error('Expired Automix sessions were not rejected');
}

{
  // Parse an actual renderer shape to catch changes in the library's memo or
  // PlaylistPanel parser, rather than only testing duck-typed panel fixtures.
  const radioID = 'RDAMVMsong-seed';
  const rawVideo = id => ({
    playlistPanelVideoRenderer: {
      videoId: id,
      title: { simpleText: id },
      shortBylineText: { simpleText: 'Artist' },
      longBylineText: { runs: [{ text: 'Artist' }] },
      lengthText: { simpleText: '3:00' },
      thumbnail: { thumbnails: [] },
      navigationEndpoint: { watchEndpoint: { videoId: id, playlistId: radioID } }
    }
  });
  const parsed = Parser.parseResponse({
    contents: {
      singleColumnMusicWatchNextResultsRenderer: {
        tabbedRenderer: {
          watchNextTabbedResultsRenderer: {
            tabs: [{
              tabRenderer: {
                title: 'Up next',
                selected: true,
                content: {
                  musicQueueRenderer: {
                    content: {
                      playlistPanelRenderer: {
                        playlistId: radioID,
                        contents: [rawVideo('song-seed'), rawVideo('related-song')],
                        continuations: [{ nextRadioContinuationData: { continuation: 'radio-next' } }]
                      }
                    }
                  }
                }
              }
            }]
          }
        }
      }
    }
  });
  let upNextCalls = 0;
  const yt = {
    music: {
      getUpNext: async () => {
        upNextCalls += 1;
        return panel(['song-seed', 'same-artist-album-track'], null, 'OLAK-album');
      }
    },
    actions: {
      execute: async (endpoint, payload) => {
        if (endpoint !== '/next' || payload.videoId !== 'song-seed' ||
            payload.playlistId !== radioID || payload.params !== 'wAEB' ||
            payload.enablePersistentPlaylistPanel !== true || payload.isAudioOnly !== true ||
            payload.tunerSettingValue !== 'AUTOMIX_SETTING_NORMAL' ||
            payload.client !== 'YTMUSIC' || payload.parse !== true) {
          throw new Error(`Missing explicit song-radio context: ${JSON.stringify(payload)}`);
        }
        return parsed;
      }
    }
  };
  const result = await songRadio(yt, 'song-seed');
  if (!(result instanceof YTNodes.PlaylistPanel) || result.playlist_id !== radioID ||
      result.continuation !== 'radio-next' ||
      result.contents.map(row => row.video_id).join(',') !== 'song-seed,related-song' ||
      upNextCalls !== 0) {
    throw new Error('Explicit song radio fell back to the populated album queue');
  }
}

{
  for (const directFailure of ['network', 'missing-panel', 'non-radio']) {
    let fallbackCalls = 0;
    const fallbackPanel = panel(['fallback-seed', 'fallback-related'], 'fallback-next', 'RDAM-fallback');
    const yt = {
      actions: {
        execute: async () => {
          if (directFailure === 'network') throw new Error('Explicit radio temporarily unavailable');
          if (directFailure === 'missing-panel') return {};
          return radioResponse(panel(['fallback-seed', 'album-track'], null, 'OLAK-album'));
        }
      },
      music: {
        getUpNext: async (seedID, automix) => {
          fallbackCalls += 1;
          if (seedID !== 'fallback-seed' || automix !== true) {
            throw new Error('Compatibility fallback lost Automix context');
          }
          return fallbackPanel;
        }
      }
    };
    const result = await songRadio(yt, 'fallback-seed');
    if (result !== fallbackPanel || fallbackCalls !== 1) {
      throw new Error(`Radio compatibility fallback failed after ${directFailure}`);
    }
  }
}

{
  const yt = {
    actions: { execute: async () => { throw new Error('Explicit radio unavailable'); } },
    music: { getUpNext: async () => panel(['seed', 'album-track'], 'album-next', 'OLAK-album') }
  };
  let rejectedAlbum = false;
  try {
    await songRadio(yt, 'seed');
  } catch (error) {
    rejectedAlbum = error.message.includes('non-radio');
  }
  if (!rejectedAlbum) throw new Error('A populated non-radio fallback was accepted as song radio');
}

{
  const stale = new Error('Stale session');
  let fallbackCalls = 0;
  const yt = {
    actions: { execute: async () => { throw stale; } },
    music: { getUpNext: async () => { fallbackCalls += 1; } }
  };
  let caught;
  try {
    await songRadio(yt, 'seed', {
      rethrowCritical: error => { if (error === stale) throw error; }
    });
  } catch (error) {
    caught = error;
  }
  if (caught !== stale || fallbackCalls !== 0) {
    throw new Error('Critical session failure was swallowed by song-radio fallback');
  }
}

console.log('Automix session tests passed.');
