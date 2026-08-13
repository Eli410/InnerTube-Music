import { Innertube } from 'youtubei.js';

const query = process.argv.slice(2).join(' ') || 'Chill mix';
const mode = process.env.INNERTUBE_MUSIC_CLIENT || 'ANDROID_MUSIC';

const tracedFetch = async (input, init) => {
  const request = new Request(input, init);
  const response = await fetch(request);
  if (!response.ok) {
    const body = await response.clone().text();
    console.error(JSON.stringify({
      method: request.method,
      url: request.url,
      status: response.status,
      response: body.slice(0, 1000)
    }, null, 2));
  }
  return response;
};

const youtube = await Innertube.create({
  fetch: tracedFetch,
  generate_session_locally: true,
  enable_session_cache: false,
  client_type: mode,
  retrieve_player: false
});

const page = await youtube.music.search(query, { type: 'song' });
const songs = page.songs?.contents || [];
const results = songs.slice(0, 5).map(song => ({
  id: song.id,
  title: song.title,
  artists: song.artists?.map(artist => artist.name),
  duration: song.duration?.seconds
}));

console.log(JSON.stringify({ client: mode, query, count: songs.length, results }, null, 2));
