import { PlaylistPanelContinuation } from 'youtubei.js/web';
import { trackMetadata } from './metadata.js';
import { songRadio, radioPlaylistID } from './song-radio.js';

const defaultBatchSize = 20;
const maximumBatchSize = 50;
const maximumSeedCount = 12;
const maximumExcludingCount = 5_000;
const defaultSessionLimit = 8;
const defaultSessionTTL = 30 * 60 * 1000;
const maximumPageRequestsPerCall = 3;

function uniqueIDs(values, maximumCount) {
  const result = [];
  const seen = new Set();
  for (const value of Array.from(values || [])) {
    if (typeof value !== 'string') continue;
    const id = value.trim();
    if (!id || seen.has(id)) continue;
    seen.add(id);
    result.push(id);
    if (result.length >= maximumCount) break;
  }
  return result;
}

function batchSize(value) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed)) return defaultBatchSize;
  return Math.min(maximumBatchSize, Math.max(1, Math.trunc(parsed)));
}

function playableItem(item) {
  return item?.primary || item?.counterpart?.[0] || item;
}

function radioEndpoint(panel, seedID) {
  const items = Array.from(panel?.contents || []).map(playableItem);
  const playlistID = radioPlaylistID(panel);
  const radioItems = items.filter(item =>
    playlistID && item?.endpoint?.payload?.playlistId === playlistID
  );
  return radioItems.find(item => item?.video_id === seedID)?.endpoint ||
    radioItems[0]?.endpoint;
}

function continuationFromResponse(response) {
  const value = response?.continuation_contents;
  if (!value) return undefined;
  try {
    return value.as(PlaylistPanelContinuation);
  } catch {
    // A duck-typed fallback makes this tolerant of parser identity changes
    // while still requiring the fields used by the radio session.
    return value?.contents ? value : undefined;
  }
}

function hasPanelData(panel) {
  return Boolean(Array.from(panel?.contents || []).length || panel?.continuation);
}

function newSessionID() {
  return crypto.randomUUID();
}

/**
 * Holds opaque YouTube Music radio continuations inside the bridge. Native
 * callers only retain the generated session ID and never see a continuation
 * token, playlist ID, or parser object.
 */
export class AutomixSessionManager {
  constructor(yt, options = {}) {
    this.yt = yt;
    this.sessions = new Map();
    this.now = options.now || (() => Date.now());
    this.makeSessionID = options.makeSessionID || newSessionID;
    this.checkState = options.checkState || (() => {});
    this.rethrowCritical = options.rethrowCritical || (() => {});
    this.sessionLimit = options.sessionLimit || defaultSessionLimit;
    this.sessionTTL = options.sessionTTL || defaultSessionTTL;
  }

  async startSession(payload = {}) {
    this.checkState();
    const seedIDs = uniqueIDs(payload.seedIDs, maximumSeedCount);
    if (!seedIDs.length) throw new Error('Automix requires at least one stable seed ID');

    this.pruneSessions();
    const sessionID = this.makeSessionID();
    const session = {
      sessionID,
      seedIDs,
      activeSeedIndex: -1,
      seedID: undefined,
      panel: undefined,
      radioContext: undefined,
      trackInfoPromise: undefined,
      buffer: [],
      bufferedIDs: new Set(),
      seenIDs: new Set([
        ...seedIDs,
        ...uniqueIDs(payload.excludingIDs, maximumExcludingCount)
      ]),
      continuationDepth: 0,
      nextNativeRank: 1,
      updatedAt: this.now(),
      pendingContinuation: undefined
    };
    this.sessions.set(sessionID, session);

    try {
      await this.startRadio(session, 0, false);
      return await this.collectBatch(session, batchSize(payload.limit));
    } catch (error) {
      this.sessions.delete(sessionID);
      throw error;
    }
  }

  async continueSession(payload = {}) {
    this.checkState();
    const session = this.session(payload.sessionID);
    for (const id of uniqueIDs(payload.excludingIDs, maximumExcludingCount)) {
      session.seenIDs.add(id);
    }
    session.updatedAt = this.now();

    // Multiple queue-boundary notifications can arrive together. Coalescing
    // them prevents two requests from consuming the same opaque continuation.
    if (session.pendingContinuation) return session.pendingContinuation;
    const pending = this.collectBatch(session, batchSize(payload.limit));
    session.pendingContinuation = pending;
    try {
      return await pending;
    } finally {
      if (session.pendingContinuation === pending) {
        session.pendingContinuation = undefined;
      }
    }
  }

  endSession(payload = {}) {
    const sessionID = typeof payload.sessionID === 'string' ? payload.sessionID : '';
    return { ended: Boolean(sessionID && this.sessions.delete(sessionID)) };
  }

  session(sessionID) {
    if (typeof sessionID !== 'string' || !sessionID) {
      throw new Error('Automix session ID is required');
    }
    const session = this.sessions.get(sessionID);
    if (!session || this.now() - session.updatedAt > this.sessionTTL) {
      if (session) this.sessions.delete(sessionID);
      throw new Error('Automix session expired; start a new session');
    }
    return session;
  }

  pruneSessions() {
    const expiration = this.now() - this.sessionTTL;
    for (const [sessionID, session] of this.sessions) {
      if (session.updatedAt < expiration && !session.pendingContinuation) {
        this.sessions.delete(sessionID);
      }
    }
    while (this.sessions.size >= this.sessionLimit) {
      const oldest = Array.from(this.sessions.values())
        .filter(session => !session.pendingContinuation)
        .sort((left, right) => left.updatedAt - right.updatedAt)[0];
      if (!oldest) break;
      this.sessions.delete(oldest.sessionID);
    }
  }

  async startRadio(session, startIndex, didRestart) {
    const failures = [];
    const priorContinuationDepth = session.continuationDepth;
    const priorNativeRank = session.nextNativeRank;
    for (let offset = 0; offset < session.seedIDs.length; offset += 1) {
      const index = (startIndex + offset) % session.seedIDs.length;
      const seedID = session.seedIDs[index];
      try {
        const panel = await songRadio(this.yt, seedID, {
          checkState: this.checkState,
          rethrowCritical: this.rethrowCritical
        });
        this.checkState();
        if (!hasPanelData(panel)) throw new Error('YouTube Music returned an empty radio');

        session.activeSeedIndex = index;
        session.seedID = seedID;
        session.panel = panel;
        const endpointPayload = radioEndpoint(panel, seedID)?.payload || {};
        session.radioContext = {
          ...endpointPayload,
          videoId: endpointPayload.videoId || seedID,
          playlistId: radioPlaylistID(panel)
        };
        session.buffer = [];
        session.bufferedIDs.clear();
        session.continuationDepth = didRestart ? priorContinuationDepth + 1 : 0;
        session.nextNativeRank = didRestart ? Math.max(priorNativeRank, 1) : 1;
        session.updatedAt = this.now();
        this.appendPanel(session, panel);
        session.trackInfoPromise = this.bindTrackInfo(panel, seedID);
        return;
      } catch (error) {
        this.rethrowCritical(error);
        failures.push(error);
      }
    }

    const prefix = didRestart ? 'Unable to restart Automix radio' : 'Unable to start Automix radio';
    const reason = failures[0]?.message ? `: ${failures[0].message}` : '';
    throw new Error(`${prefix}${reason}`);
  }

  bindTrackInfo(panel, seedID) {
    if (!panel?.continuation) return Promise.resolve(undefined);
    const endpoint = radioEndpoint(panel, seedID);
    if (!endpoint) return Promise.resolve(undefined);

    // Binding TrackInfo to a row in the actual RDAM radio gives youtubei.js
    // the playlist context its typed continuation helper requires. Any player
    // or parser failure is intentionally downgraded; raw /next remains valid.
    return this.yt.music.getInfo(endpoint).then(info => {
      this.checkState();
      return info?.current_video_endpoint?.payload?.playlistId === panel.playlist_id ?
        info : undefined;
    }).catch(() => undefined);
  }

  appendPanel(session, panel) {
    for (const item of Array.from(panel?.contents || [])) {
      const candidate = playableItem(item);
      const nativeRank = session.nextNativeRank;
      session.nextNativeRank += 1;
      const track = trackMetadata(candidate || {});
      if (!track.id || !track.title || session.seenIDs.has(track.id) ||
          session.bufferedIDs.has(track.id)) continue;
      session.bufferedIDs.add(track.id);
      session.buffer.push({
        track,
        seedID: session.seedID,
        nativeRank,
        continuationDepth: session.continuationDepth
      });
    }
  }

  drainBuffer(session, candidates, limit) {
    while (session.buffer.length && candidates.length < limit) {
      const candidate = session.buffer.shift();
      session.bufferedIDs.delete(candidate.track.id);
      if (session.seenIDs.has(candidate.track.id)) continue;
      session.seenIDs.add(candidate.track.id);
      candidates.push(candidate);
    }
  }

  async collectBatch(session, limit) {
    const candidates = [];
    let didRestart = false;
    let pageRequests = 0;

    while (candidates.length < limit) {
      this.drainBuffer(session, candidates, limit);
      if (candidates.length >= limit || !session.panel?.continuation ||
          pageRequests >= maximumPageRequestsPerCall) break;

      const advanced = await this.advanceRadio(session, !didRestart);
      pageRequests += 1;
      didRestart = didRestart || advanced.didRestart;
      if (!advanced.didAdvance) break;
    }

    session.updatedAt = this.now();
    return {
      sessionID: session.sessionID,
      candidates,
      hasContinuation: Boolean(session.buffer.length || session.panel?.continuation),
      didRestart
    };
  }

  async advanceRadio(session, allowRestart) {
    const panel = session.panel;
    const continuation = panel?.continuation;
    if (!continuation) return { didAdvance: false, didRestart: false };

    let nextPanel;
    const trackInfo = await session.trackInfoPromise;
    this.checkState();
    if (trackInfo) {
      try {
        nextPanel = await trackInfo.getUpNextContinuation(panel);
        this.checkState();
      } catch (error) {
        this.rethrowCritical(error);
      }
    }

    if (!nextPanel) {
      try {
        const response = await this.yt.actions.execute('/next', {
          ...session.radioContext,
          client: 'YTMUSIC',
          continuation,
          parse: true
        });
        this.checkState();
        nextPanel = continuationFromResponse(response);
        if (!nextPanel) throw new Error('YouTube Music returned no radio continuation');
      } catch (error) {
        this.rethrowCritical(error);
        if (!allowRestart) return { didAdvance: false, didRestart: false };
        const nextSeedIndex = session.activeSeedIndex >= 0 ?
          (session.activeSeedIndex + 1) % session.seedIDs.length : 0;
        await this.startRadio(session, nextSeedIndex, true);
        return { didAdvance: true, didRestart: true };
      }
    }

    session.panel = nextPanel;
    session.continuationDepth += 1;
    session.updatedAt = this.now();
    this.appendPanel(session, nextPanel);
    return { didAdvance: true, didRestart: false };
  }
}

export const automixSessionTestSupport = Object.freeze({
  batchSize,
  continuationFromResponse,
  radioEndpoint,
  uniqueIDs
});
