import assert from 'node:assert/strict';
import { playbackLoudnessDb } from '../WebBridge/playback-loudness.js';

const playerInfo = {
  player_config: {
    audio_config: {
      loudness_db: 4.25
    }
  }
};

assert.equal(playbackLoudnessDb(playerInfo), 4.25);
assert.equal(playbackLoudnessDb(playerInfo, { loudness_db: 6.5 }), 6.5);
assert.equal(playbackLoudnessDb(playerInfo, { loudness_db: Number.NaN }), 4.25);
assert.equal(playbackLoudnessDb(playerInfo, { loudness_db: Number.POSITIVE_INFINITY }), 4.25);
assert.equal(playbackLoudnessDb(playerInfo, { loudness_db: 0 }), 0);
assert.equal(playbackLoudnessDb(playerInfo, { loudness_db: -3 }), -3);
assert.equal(playbackLoudnessDb({}, {}), undefined);

console.log('Playback loudness metadata tests passed.');
