import { YTNodes } from 'youtubei.js/web';

export function radioPlaylistID(panel) {
  const panelID = panel?.playlist_id;
  if (panelID) return panelID.startsWith('RD') ? panelID : undefined;
  for (const row of Array.from(panel?.contents || [])) {
    const item = row?.primary || row?.counterpart?.[0] || row;
    const id = item?.endpoint?.payload?.playlistId;
    if (id?.startsWith('RD')) return id;
  }
  return undefined;
}

function isRadioPanel(panel) {
  return Boolean(radioPlaylistID(panel) &&
    (Array.from(panel?.contents || []).length || panel?.continuation));
}

/**
 * Request a song radio explicitly. youtubei.js getUpNext(id, true) only enters
 * Automix when the initial queue has no playlist ID; an existing album queue
 * otherwise slips through as recommendations from the same artist.
 *
 * RDAMVM + video ID and the radio params follow ytmusicapi's get_watch_playlist:
 * https://github.com/sigma67/ytmusicapi/blob/main/ytmusicapi/mixins/watch.py
 */
export async function songRadio(yt, seedID, options = {}) {
  const checkState = options.checkState || (() => {});
  const rethrowCritical = options.rethrowCritical || (() => {});
  checkState();
  try {
    const response = await yt.actions.execute('/next', {
      videoId: seedID,
      playlistId: `RDAMVM${seedID}`,
      params: 'wAEB',
      enablePersistentPlaylistPanel: true,
      isAudioOnly: true,
      tunerSettingValue: 'AUTOMIX_SETTING_NORMAL',
      client: 'YTMUSIC',
      parse: true
    });
    checkState();
    const panels = response?.contents_memo?.getType(YTNodes.PlaylistPanel) || [];
    const panel = Array.from(panels).find(isRadioPanel);
    if (!panel) throw new Error('YouTube Music returned no song-radio panel');
    return panel;
  } catch (error) {
    rethrowCritical(error);
    checkState();
  }

  // Keep the library's preview-endpoint route for service/parser changes, but
  // never accept a populated album or regular playlist as a radio fallback.
  const panel = await yt.music.getUpNext(seedID, true);
  checkState();
  if (!isRadioPanel(panel)) {
    throw new Error('YouTube Music returned a non-radio queue for Automix');
  }
  return panel;
}
