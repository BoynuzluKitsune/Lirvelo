import 'dart:async';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_media_kit/mediakit_player.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:media_kit/media_kit.dart';

// Keep the actual libmpv instance observable without test hooks in the handler.
class WindowsTestPlatform extends JustAudioMediaKit {
  WindowsTestPlatform(String library) {
    MediaKit.ensureInitialized(libmpv: library);
    JustAudioPlatform.instance = this;
  }

  late NativePlayer native;
  late MediaKitPlayer adapter;
  @override
  MediaKitPlayer? get singlePlayer => adapter;
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final ready = Completer<void>();
    final player = Player(
      configuration: PlayerConfiguration(ready: () => ready.complete()),
    );
    await ready.future;
    native = player.platform! as NativePlayer;
    await native.setProperty('ao', 'null');
    await native.setProperty('cache-on-disk', 'no');
    adapter = MediaKitPlayer(request.id, player: player);
    await adapter.ready();
    return adapter;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    await adapter.release();
    return DisposePlayerResponse();
  }
}
