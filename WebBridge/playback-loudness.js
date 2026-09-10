function finiteNumber(value) {
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined;
}

export function playbackLoudnessDb(info, format) {
  return finiteNumber(format?.loudness_db) ??
    finiteNumber(info?.player_config?.audio_config?.loudness_db);
}
