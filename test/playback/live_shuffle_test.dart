import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:path/path.dart' as p;

class _RecordingPlayer extends AudioPlayer {
  final _sources = <AudioSource>[];
  var loads = 0;
  var plays = 0;
  var pauses = 0;
  var seeks = 0;
  var moves = 0;
  var removes = 0;
  var inserts = 0;
  var failAfterRemove = false;
  Future<void> Function()? beforeRemove;
  var _playing = false;
  var _position = Duration.zero;
  int? _index;

  @override
  bool get playing => _playing;

  @override
  Duration get position => _position;

  @override
  int? get currentIndex => _index;

  @override
  List<AudioSource> get audioSources => _sources;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    expect(preload, isTrue);
    loads++;
    _sources
      ..clear()
      ..addAll(audioSources);
    _index = initialIndex;
    _position = initialPosition ?? Duration.zero;
    return null;
  }

  @override
  Future<void> moveAudioSource(int currentIndex, int newIndex) async {
    moves++;
    fail('Live shuffle must use batch operations');
  }

  @override
  Future<void> removeAudioSourceRange(int start, int end) async {
    await beforeRemove?.call();
    removes++;
    expect(_index, isNot(inInclusiveRange(start, end - 1)));
    final active = _sources[_index!];
    _sources.removeRange(start, end);
    _index = _sources.indexOf(active);
    if (failAfterRemove) {
      failAfterRemove = false;
      throw StateError('Remove acknowledgement failed');
    }
  }

  @override
  Future<void> insertAudioSources(int index, List<AudioSource> sources) async {
    inserts++;
    final active = _sources[_index!];
    expect(sources.every((source) => !_sources.contains(source)), isTrue);
    _sources.insertAll(index, sources);
    _index = _sources.indexOf(active);
  }

  @override
  Future<void> play() async {
    plays++;
    _playing = true;
  }

  @override
  Future<void> pause() async {
    pauses++;
    _playing = false;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seeks++;
    _index = index ?? _index;
    _position = position ?? Duration.zero;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('relative seeks use the current configured skip duration', () async {
    var skipSeconds = 15;
    final player = _RecordingPlayer();
    final handler = LirveloAudioHandler.withPlayer(
      player,
      readSkipSeconds: () => skipSeconds,
    );
    addTearDown(handler.dispose);

    await handler.fastForward();
    expect(player.position, const Duration(seconds: 15));
    skipSeconds = 7;
    await handler.rewind();
    expect(player.position, const Duration(seconds: 8));
    skipSeconds = 20;
    await handler.rewind();
    expect(player.position, Duration.zero);
  });

  test(
    'live shuffle batches surrounding sources without reloading or seeking',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'lirvelo-live-shuffle-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final file = await File(p.join(temp.path, 'track.flac')).create();
      Track track(int id) => Track(
        id: id,
        path: file.path,
        title: 'Track $id',
        fileModified: 0,
        addedAt: 0,
        playCount: 0,
        fileSize: 0,
      );
      final duplicate = track(2);
      final tracks = [track(1), duplicate, track(3), duplicate];
      final player = _RecordingPlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      const position = Duration(seconds: 37, milliseconds: 421);
      await handler.setQueue(
        tracks,
        initialIndex: 3,
        initialPosition: position,
      );
      await handler.setQueueRepeatMode(RepeatMode.one);
      final active = player._sources[3];
      expect(player.playing, isTrue);

      await handler.setQueueShuffleMode(true);
      expect(handler.currentState.isShuffleEnabled, isTrue);
      expect(player._sources[3], same(active));
      expect(handler.currentState.currentIndex, 3);
      await handler.setQueueShuffleMode(false);
      expect(handler.currentState.isShuffleEnabled, isFalse);
      expect(player._sources[3], same(active));
      expect(handler.currentState.currentIndex, 3);
      expect(handler.currentState.queue, tracks);
      expect(handler.currentState.position, position);
      expect(player.position, position);
      expect(player.playing, isTrue);
      expect(player.loads, 1);
      expect(player.plays, 1);
      expect(player.pauses, 0);
      expect(player.seeks, 0);
      expect(player.moves, 0);
      expect(player.removes, lessThanOrEqualTo(2));
      expect(player.inserts, player.removes);

      await handler.jumpToIndex(0);
      await handler.next();
      expect(handler.currentState.currentIndex, 1);
      expect(player.loads, 1);

      player.failAfterRemove = true;
      await handler.setQueueShuffleMode(true);
      expect(
        handler.currentState.queue.map((track) => track.id.toString()),
        player.audioSources.map(
          (source) => (source as IndexedAudioSource).tag.id,
        ),
      );
      await handler.setQueueShuffleMode(false);
      expect(handler.currentState.queue, tracks);
      expect(player.loads, 1);

      final held = Completer<void>();
      final seekCount = player.seeks;
      player.beforeRemove = () async {
        expect(player.seeks, seekCount);
        await held.future;
      };
      final shuffled = handler.setQueueShuffleMode(true);
      final restored = handler.setQueueShuffleMode(false);
      final jumped = handler.jumpToIndex(0);
      held.complete();
      await Future.wait([shuffled, restored, jumped]);
      expect(player.seeks, seekCount + 1);
      expect(handler.currentState.isShuffleEnabled, isFalse);
      expect(handler.currentState.currentIndex, 0);
      expect(handler.currentState.queue, tracks);
      expect(player.loads, 1);
    },
  );
  test('20 live shuffle taps coalesce while a batch is in flight', () async {
    final file = await Directory.systemTemp.createTemp(
      'lirvelo-shuffle-stress-',
    );
    addTearDown(() => file.delete(recursive: true));
    final audio = await File(p.join(file.path, 'track.flac')).create();
    final tracks = List.generate(
      1301,
      (index) => Track(
        id: index ~/ 2,
        path: audio.path,
        title: 'Track ${index ~/ 2}',
        fileModified: 0,
        addedAt: 0,
        playCount: 0,
        fileSize: 0,
      ),
    );
    final player = _RecordingPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    const index = 650;
    const position = Duration(seconds: 37, milliseconds: 421);
    await handler.setQueue(
      tracks,
      initialIndex: index,
      initialPosition: position,
    );
    final sources = List.of(player.audioSources);
    Future<void> toggleShuffle() =>
        handler.setQueueShuffleMode(!handler.currentState.isShuffleEnabled);

    await Future.wait([for (var tap = 0; tap < 20; tap++) toggleShuffle()]);
    expect(handler.currentState.isShuffleEnabled, isFalse);
    expect(player.removes, 0);
    expect(player.inserts, 0);

    final entered = Completer<void>();
    final release = Completer<void>();
    player.beforeRemove = () async {
      player.beforeRemove = null;
      entered.complete();
      await release.future;
    };
    final first = handler.setQueueShuffleMode(true);
    expect(handler.currentState.isShuffleEnabled, isTrue);
    await entered.future;
    final toggles = [for (var tap = 0; tap < 20; tap++) toggleShuffle()];
    expect(handler.currentState.isShuffleEnabled, isTrue);
    final restored = handler.setQueueShuffleMode(false);
    expect(handler.currentState.isShuffleEnabled, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(player.removes, 0);
    release.complete();
    await Future.wait([first, ...toggles, restored]);
    expect(handler.currentState.isShuffleEnabled, isFalse);
    expect(player.removes, inInclusiveRange(2, 4));
    expect(player.inserts, player.removes);
    expect(player.loads, 1);
    expect(player.plays, 1);
    expect(player.pauses, 0);
    expect(player.seeks, 0);
    expect(player.playing, isTrue);
    expect(player.position, position);
    expect(handler.currentState.position, position);
    expect(player.currentIndex, index);
    expect(handler.currentState.currentIndex, index);
    expect(player.audioSources[index], same(sources[index]));
    expect(player.audioSources, unorderedEquals(sources));
    expect(player.audioSources, orderedEquals(sources));
    expect(handler.currentState.queue, unorderedEquals(tracks));
    expect(
      handler.currentState.queue.map((track) => track.id.toString()),
      player.audioSources.map(
        (source) => (source as IndexedAudioSource).tag.id,
      ),
    );
  });
}
