import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Shared actions use the registry on both platforms', () {
    final registry = File('lib/ui/components/action_icons.dart')
        .readAsStringSync();
    final shared =
        RegExp(r'\bIcons\.(\w+)').allMatches(registry).map((m) => m[1]!).toSet()
          ..addAll([
            'style_outlined',
            'timer_outlined',
            'access_time_rounded',
            'search',
            'more_vert',
            'view_carousel',
            'style',
            'shuffle',
            'repeat',
            'favorite',
            'favorite_border',
            'queue_music',
            'equalizer',
            'settings',
            'folder',
            'lyrics',
            'speed',
          ]);
    final files = [
      for (final dir in [
        'now_playing',
        'navigation',
        'mini_player',
        'settings',
      ])
        ...Directory('lib/ui/$dir')
            .listSync(recursive: true)
            .whereType<File>()
            .where((file) => file.path.endsWith('.dart')),
      File('lib/ui/library/library_tab.dart'),
      File('lib/ui/playlists/playlists_tab.dart'),
    ];
    for (final file in files) {
      final raw = RegExp(r'\bIcons\.(\w+)')
          .allMatches(file.readAsStringSync())
          .map((m) => m[1]!)
          .where(shared.contains);
      expect(raw, isEmpty, reason: file.path);
    }
  });
}
