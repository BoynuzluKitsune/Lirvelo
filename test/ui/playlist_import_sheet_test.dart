import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/playlist_import.dart';
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/playlists/playlist_import_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mock_rust_consent.dart';

const _strings = AppStrings(AppLanguage.en);
const _channel = MethodChannel('com.lirvelo.app/library');
const _preview = PlaylistImportPreview(
  playlistName: 'Road trip',
  format: 'spotify_embed',
  totalEntries: 4,
  matchedCount: 1,
  needsReviewCount: 2,
  unmatchedCount: 1,
  warnings: [
    'Spotify embed is limited to ~100 tracks. Export via Exportify CSV for full playlists.',
  ],
  items: [
    PlaylistImportItem(
      title: 'First',
      artist: 'Artist',
      status: 'matched',
      matchedTrackId: 1,
      score: 95,
    ),
    PlaylistImportItem(
      title: 'Second',
      artist: 'Artist',
      status: 'needs_review',
      matchedTrackId: 2,
      matchedTitle: 'Proposed',
      matchedArtist: 'Local artist',
      score: 84,
    ),
    PlaylistImportItem(
      title: 'Third',
      artist: 'Artist',
      status: 'needs_review',
      matchedTrackId: 2,
      score: 80,
    ),
    PlaylistImportItem(
      title: 'Missing',
      artist: 'Artist',
      status: 'unmatched',
      score: 0,
    ),
  ],
);

class _ImportApi extends ConsentRustApi {
  late String pickedPath;
  int fileCalls = 0;
  int urlCalls = 0;
  Object? urlError;
  List<int>? ids;
  String? name;

  @override
  Future<PlaylistImportPreview> crateApiPlaylistImportImportPlaylistFromFile({
    required String dbPath,
    required String filePath,
  }) async {
    expect(filePath, pickedPath);
    fileCalls++;
    return _preview;
  }

  @override
  Future<PlaylistImportPreview> crateApiPlaylistImportImportPlaylistFromUrl({
    required String dbPath,
    required String url,
    required bool allowOnline,
  }) async {
    expect(url, 'https://music.youtube.com/playlist?list=PL123');
    expect(allowOnline, isTrue);
    expect(granted, isTrue);
    urlCalls++;
    if (urlError case final error?) throw error;
    return _preview;
  }

  @override
  Future<PlatformInt64> crateApiPlaylistImportCommitImportedPlaylist({
    required String dbPath,
    required String playlistName,
    required Int64List trackIds,
  }) async {
    ids = [for (final id in trackIds) id.toInt()];
    name = playlistName;
    return 1;
  }
}

void main() {
  final api = _ImportApi();
  late int pickerCalls;
  late int refreshes;

  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);

  setUp(() async {
    api.fileCalls = 0;
    api.urlCalls = 0;
    api.urlError = null;
    api.ids = null;
    api.name = null;
    pickerCalls = 0;
    refreshes = 0;
    SharedPreferences.setMockInitialValues({onlineConsentKey: false});
    await loadOnlineConsent();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'pickPlaylistFile');
      pickerCalls++;
      return api.pickedPath;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_channel, null);
      SharedPreferences.setMockInitialValues({onlineConsentKey: false});
      await loadOnlineConsent();
    });
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => LirveloToast(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPlaylistImportSheet(
                context,
                strings: _strings,
                dbPath: 'test.db',
                onImported: () => refreshes++,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('file is primary and uses the offline bridge without consent', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'playlist-import-test-',
    );
    api.pickedPath = p.join(directory.path, 'picked.m3u8');
    final file = File(api.pickedPath)..writeAsStringSync('#EXTM3U');
    addTearDown(() {
      if (file.existsSync()) file.deleteSync();
      if (directory.existsSync()) directory.deleteSync();
    });
    await open(tester);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text(_strings.playlistImportFromUrl));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.text(_strings.playlistImportFromFile));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_strings.playlistImportChooseFile));
    for (var attempt = 0; attempt < 100 && directory.existsSync(); attempt++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(directory.existsSync(), isFalse);
    await tester.pumpAndSettle();
    expect(pickerCalls, 1);
    expect(api.fileCalls, 1);
    expect(api.urlCalls, 0);
    expect(find.text(_strings.onlineConsentTitle), findsNothing);
  });

  testWidgets(
    'URL decline blocks Rust, approval permits it and shows consent-wall notice',
    (tester) async {
      api.urlError = 'YOUTUBE_CONSENT_WALL';
      await open(tester);
      await tester.tap(find.text(_strings.playlistImportFromUrl));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'https://music.youtube.com/playlist?list=PL123',
      );
      await tester.pumpAndSettle();
      Future<void> submit() async {
        await tester.tap(find.text(_strings.playlistImportPreview));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text(_strings.onlineConsentTitle), findsOneWidget);
      }

      await submit();
      await tester.tap(find.text(_strings.cancel));
      await tester.pumpAndSettle();
      expect(api.urlCalls, 0);
      await submit();
      await tester.tap(find.text(_strings.onlineConsentAllow));
      await tester.pumpAndSettle();
      expect(api.urlCalls, 1);
      expect(
        find.text(_strings.playlistImportYouTubeConsentWall),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'preview commits approved rows in order and announces success via toast',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({onlineConsentKey: true});
      await loadOnlineConsent();
      await open(tester);
      await tester.tap(find.text(_strings.playlistImportFromUrl));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'https://music.youtube.com/playlist?list=PL123',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_strings.playlistImportPreview));
      await tester.pumpAndSettle();
      expect(find.text(_strings.playlistImportSpotifyLimit), findsOneWidget);
      expect(find.text('Road trip'), findsOneWidget);
      final save = find.widgetWithText(
        FilledButton,
        _strings.importPlaylistAction,
      );
      await tester.tap(find.byTooltip(_strings.playlistImportClearName));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(find.byType(TextField), '  New name  ');
      await tester.pumpAndSettle();
      Future<void> tapRow(Finder row, {double delta = 120}) async {
        await tester.scrollUntilVisible(
          row,
          delta,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
      }

      final second = find.widgetWithText(CheckboxListTile, 'Artist - Second');
      final third = find.widgetWithText(CheckboxListTile, 'Artist - Third');
      await tapRow(second);
      expect(tester.widget<CheckboxListTile>(second).value, isTrue);
      await tapRow(third);
      await tapRow(second, delta: -120);
      expect(tester.widget<CheckboxListTile>(second).value, isFalse);
      await tapRow(
        find.widgetWithText(ListTile, _strings.playlistImportShowUnmatched),
      );
      final missing = find.text('Artist - Missing');
      await tester.scrollUntilVisible(
        missing,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(missing.hitTestable(), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(api.ids, [1, 2]);
      expect(api.name, 'New name');
      expect(refreshes, 1);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        find.text(_strings.playlistImportSuccess('New name')),
        findsOneWidget,
      );
    },
  );
}
