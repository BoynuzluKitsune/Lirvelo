import 'package:lirvelo/src/rust/api/library.dart';

List<Track> perfTracks(int count) => List.generate(
  count,
  (id) => Track(
    id: id + 1,
    path: '/Music/Folder ${id % 100}/track_$id.flac',
    title: 'İstanbul Işık Şarkısı – Çağrı ${id ~/ 2}',
    artist: 'Yağmur Şahin ${id ~/ 2 % 37}',
    album: 'Güneş',
    durationMs: 180000,
    format: 'FLAC',
    fileModified: 1,
    addedAt: 1,
    fileSize: 1024,
    playCount: 0,
  ),
);
