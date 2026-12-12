import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/ui/settings/library_health_screen.dart';
import 'package:material_ui/material_ui.dart';

class _Scan {
  final events = StreamController<String>.broadcast();
  int started = 0;
  int cancelled = 0;

  Future<LibraryHealthSession> start() async {
    started++;
    return LibraryHealthSession(events.stream, () => cancelled++);
  }

  void emit(Map<String, Object> event) => events.add(jsonEncode(event));

  void progress() =>
      emit({'kind': 'progress', 'processed': 1, 'total': 3, 'hashing': false});

  void complete([Map<String, Object> categories = const {}]) => emit({
    'kind': 'completed',
    'report': {
      'unavailable': [],
      'unreadable': [],
      'duplicates': [],
      'missing_metadata': [],
      ...categories,
    },
  });
}

Future<void> _open(WidgetTester tester, _Scan scan, AppStrings strings) async {
  addTearDown(scan.events.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stringsProvider.overrideWithValue(strings),
        libraryHealthStartProvider.overrideWithValue(scan.start),
      ],
      child: const MaterialApp(home: LibraryHealthScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, Object> _track(String title) => {
  'id': 1,
  'title': title,
  'path': '/music/$title.flac',
};

void main() {
  const english = AppStrings(AppLanguage.en);

  testWidgets('manual start shows progress and four categorized results', (
    tester,
  ) async {
    final scan = _Scan();
    await _open(tester, scan, english);
    expect(scan.started, 0);
    await tester.tap(find.text(english.healthStart));
    await tester.pump();
    expect(scan.started, 1);
    scan.progress();
    await tester.pumpAndSettle();
    expect(find.text(english.healthProgress(false, 1, 3)), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1 / 3,
    );

    scan.complete({
      'unavailable': [_track('Offline song')],
      'unreadable': [_track('Broken song')],
      'duplicates': [
        [_track('Copy one'), _track('Copy two')],
      ],
      'missing_metadata': [
        {'track': _track('No tags'), 'title': true, 'replay_gain': true},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('Unavailable tracks (1)'), findsOneWidget);
    expect(find.text('Unreadable files (1)'), findsOneWidget);
    expect(find.text('Exact duplicate files (2)'), findsOneWidget);
    expect(find.text('Missing metadata (1)'), findsOneWidget);
    expect(find.text('Offline song'), findsNothing);
    await tester.tap(find.text('Unavailable tracks (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Offline song'), findsOneWidget);
    expect(find.text('/music/Offline song.flac'), findsOneWidget);
  });

  testWidgets('cancel requests native cancellation and discards late results', (
    tester,
  ) async {
    final scan = _Scan();
    await _open(tester, scan, english);
    await tester.tap(find.text(english.healthStart));
    await tester.pump();
    scan.progress();
    await tester.pumpAndSettle();
    await tester.tap(find.text(english.cancel));
    await tester.pump();
    expect(scan.cancelled, 1);
    expect(find.text(english.healthCancelling), findsOneWidget);
    scan.complete();
    await tester.pumpAndSettle();
    expect(find.text(english.healthCancelled), findsOneWidget);
    expect(find.text(english.healthAllHealthy), findsNothing);
    expect(find.text(english.healthStart), findsOneWidget);
  });

  for (final language in AppLanguage.values) {
    testWidgets('empty report is localized in ${language.name}', (
      tester,
    ) async {
      final strings = AppStrings(language);
      final scan = _Scan();
      await _open(tester, scan, strings);
      await tester.tap(find.text(strings.healthStart));
      await tester.pump();
      scan.complete();
      await tester.pumpAndSettle();
      expect(
        find.text(
          language == AppLanguage.tr ? 'Sorun bulunamadı.' : 'All healthy',
        ),
        findsOneWidget,
      );
      expect(find.byType(ExpansionTile), findsNothing);
    });
  }
}
