import { AutomixSessionManager } from '../WebBridge/automix-session.js';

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
      getUpNext: async () => panel(['seed-a', 'first', 'second', 'excluded'], 'typed-token'),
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
      execute: async () => { throw new Error('Raw continuation should not run'); }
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
        rawCalls += 1;
        if (endpoint !== '/next' || payload.continuation !== 'raw-token' ||
            payload.client !== 'YTMUSIC' || payload.parse !== true) {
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
      execute: async () => { throw new Error('Raw continuation failed'); }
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

console.log('Automix session tests passed.');
