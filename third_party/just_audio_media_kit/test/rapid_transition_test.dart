import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/mediakit_player.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:media_kit/media_kit.dart';

class _DelayedNative extends PlatformPlayer {
  _DelayedNative() : super(configuration: const PlayerConfiguration());

  bool buffering = false;
  final firstOpen = Completer<void>();
  final releaseOpen = Completer<void>();
  final firstJump = Completer<void>();
  final releaseJump = Completer<void>();
  final opens = <String>[];
  final jumps = <int>[];
  final seeks = <Duration>[];

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final list = playable as Playlist;
    opens.add(list.medias.first.uri);
    if (opens.length == 1) {
      firstOpen.complete();
      await releaseOpen.future;
    }
    state = state.copyWith(
        playlist: list,
        playing: play,
        buffering: buffering,
        duration: const Duration(minutes: 2));
    playlistController.add(list);
  }

  void emitStaleEvents() {
    playlistController.add(Playlist(state.playlist.medias, index: 1));
    durationController.add(const Duration(seconds: 101));
    completedController.add(true);
  }

  void advance(int index) {
    final list = Playlist(state.playlist.medias, index: index);
    state = state.copyWith(
        playlist: list, duration: Duration(seconds: 100 + index));
    playlistController.add(list);
  }

  @override
  Future<void> jump(int index) async {
    jumps.add(index);
    if (jumps.length == 1) {
      firstJump.complete();
      await releaseJump.future;
    }
    // The native command finishes before playlist-playing-pos arrives.
    Timer(Duration(milliseconds: jumps.length == 1 ? 2 : 5),
        () => advance(index));
  }

  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
  }

  @override
  Future<void> pause() async {
    state = state.copyWith(playing: false);
  }

  @override
  Future<void> play() async {
    state = state.copyWith(playing: true);
  }
}

LoadRequest _load(String name) => LoadRequest(
      audioSourceMessage: ConcatenatingAudioSourceMessage(
        id: name,
        useLazyPreparation: false,
        shuffleOrder: List.generate(24, (i) => i),
        children: List.generate(
            24,
            (i) => ProgressiveAudioSourceMessage(
                  id: '${name}_$i',
                  uri: 'file:///C:/music/${name}_$i.flac',
                )),
      ),
    );

void main() {
  test('10 second load fallback releases just_audio loading state', () async {
    final native = _DelayedNative()..buffering = true;
    native.releaseOpen.complete();
    final adapter =
        MediaKitPlayer('timeout', player: Player(platformPlayer: native));
    final events = <PlaybackEventMessage>[];
    final sub = adapter.playbackEventMessageStream.listen(events.add);
    final loading = adapter.load(_load('buffering'));
    await native.firstOpen.future;
    await Future<void>.delayed(Duration.zero);
    expect(events.last.processingState, ProcessingStateMessage.loading);
    await loading;
    await Future<void>.delayed(Duration.zero);
    expect(events.last.processingState, ProcessingStateMessage.buffering);
    await sub.cancel();
    await adapter.release();
  });

  test('seek queued during open uses the new playlist and latest position',
      () async {
    final native = _DelayedNative();
    native.releaseJump.complete();
    final adapter =
        MediaKitPlayer('seek', player: Player(platformPlayer: native));
    addTearDown(adapter.release);
    final loading = adapter.load(_load('replacement'));
    await native.firstOpen.future;
    final jump = adapter.seek(SeekRequest(index: 9, position: Duration.zero));
    final position =
        adapter.seek(SeekRequest(position: const Duration(seconds: 7)));
    native.releaseOpen.complete();
    await Future.wait<Object>([loading, jump, position]);
    expect(native.jumps, [9]);
    expect(native.state.playlist.index, 9);
    expect(native.seeks, [const Duration(seconds: 7)]);
    expect(native.state.playlist.medias[9].uri, contains('replacement_9.flac'));
  });
  test(
      'native opens and jumps coalesce, await the playing file and allow gapless advance',
      () async {
    final native = _DelayedNative();
    final adapter =
        MediaKitPlayer('test', player: Player(platformPlayer: native));
    addTearDown(adapter.release);
    final events = <PlaybackEventMessage>[];
    final subscription = adapter.playbackEventMessageStream.listen(events.add);
    addTearDown(subscription.cancel);
    final first = adapter.load(_load('old'));
    await native.firstOpen.future;
    final skipped = adapter.load(_load('unused'));
    final last = adapter.load(_load('new'));
    native.releaseOpen.complete();
    await Future.wait([first, skipped, last]);
    expect(native.opens, hasLength(2));
    expect(native.opens.last, contains('new_0.flac'));
    await adapter.play(PlayRequest());
    final start = adapter.seek(SeekRequest(index: 1, position: Duration.zero));
    await native.firstJump.future;
    final pending = [
      for (var i = 2; i <= 20; i++)
        adapter.seek(SeekRequest(index: i, position: Duration(seconds: i)))
    ];
    native.releaseJump.complete();
    await Future.wait([start, ...pending]);
    await Future<void>.delayed(Duration.zero);
    expect(native.jumps, [1, 20]);
    expect(native.seeks, [const Duration(seconds: 20)]);
    expect(native.state.playing, isTrue);
    expect(native.state.playlist.index, 20);
    expect(native.state.playlist.medias[20].uri, contains('new_20.flac'));
    expect(events.last.currentIndex, 20);
    expect(events.last.duration, const Duration(seconds: 120));
    expect(events.where((e) => e.currentIndex == 1), isEmpty);
    native.emitStaleEvents();
    await Future<void>.delayed(Duration.zero);
    expect(events.last.currentIndex, 20);
    expect(events.last.duration, const Duration(seconds: 120));
    expect(events.last.processingState, ProcessingStateMessage.ready);
    native.advance(21);
    await Future<void>.delayed(Duration.zero);
    expect(events.last.currentIndex, 21);
    expect(native.jumps, [1, 20]);
  });

  test('failed or unconfirmed native jump recovers for subsequent request without corrupting index',
      () async {
    final native = _DelayedNative();
    native.releaseOpen.complete();
    native.releaseJump.complete();
    final adapter =
        MediaKitPlayer('recover', player: Player(platformPlayer: native));
    addTearDown(adapter.release);
    final events = <PlaybackEventMessage>[];
    final sub = adapter.playbackEventMessageStream.listen(events.add);
    addTearDown(sub.cancel);

    await adapter.load(_load('rec'));
    await adapter.play(PlayRequest());

    // Simulate a failed jump followed by a valid jump.
    final badPlayer = _FailingJumpNative();
    final badAdapter =
        MediaKitPlayer('bad', player: Player(platformPlayer: badPlayer))
          ..jumpAckTimeout = const Duration(milliseconds: 50);
    addTearDown(badAdapter.release);
    final badEvents = <PlaybackEventMessage>[];
    final badSub = badAdapter.playbackEventMessageStream.listen(badEvents.add);
    addTearDown(badSub.cancel);
    await badAdapter.load(_load('bad'));
    await badAdapter.play(PlayRequest());

    // Jump 1 throws; Jump 2 succeeds and must not be stuck at index 1 or poisoned.
    await expectLater(
      badAdapter.seek(SeekRequest(index: 1, position: Duration.zero)),
      throwsStateError,
    );
    expect(badEvents.last.currentIndex, 0);
    await badAdapter.seek(SeekRequest(index: 5, position: Duration.zero));
    await Future<void>.delayed(Duration.zero);
    expect(badEvents.last.currentIndex, 5);
  });
}

class _FailingJumpNative extends _DelayedNative {
  _FailingJumpNative() {
    releaseOpen.complete();
    releaseJump.complete();
  }

  @override
  Future<void> jump(int index) async {
    jumps.add(index);
    if (index == 1) {
      // Simulate jump acking/completing while native playlist remains at 0!
      return;
    }
    advance(index);
  }
}
