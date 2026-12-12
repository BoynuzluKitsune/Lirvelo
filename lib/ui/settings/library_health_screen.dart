import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/library_health.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';

class LibraryHealthSession {
  const LibraryHealthSession(this.events, this.cancel);

  final Stream<String> events;
  final VoidCallback cancel;
}

final libraryHealthStartProvider =
    Provider<Future<LibraryHealthSession> Function()>(
      (ref) => () async {
        final database = await AppPaths.databasePath();
        final id = rust.reserveHealthScan();
        return LibraryHealthSession(
          rust.runHealthScan(dbPath: database, id: id),
          () => rust.cancelHealthScan(id: id),
        );
      },
    );

class LibraryHealthScreen extends ConsumerStatefulWidget {
  const LibraryHealthScreen({super.key});

  @override
  ConsumerState<LibraryHealthScreen> createState() =>
      _LibraryHealthScreenState();
}

enum _Status { idle, running, cancelling, cancelled, failed, complete }

class _LibraryHealthScreenState extends ConsumerState<LibraryHealthScreen> {
  _Status _status = _Status.idle;
  LibraryHealthSession? _session;
  StreamSubscription<String>? _subscription;
  Map<String, dynamic>? _report;
  int _processed = 0;
  int _total = 0;
  bool _hashing = false;

  bool get _busy => _status == _Status.running || _status == _Status.cancelling;

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _status = _Status.running;
      _report = null;
      _processed = _total = 0;
      _hashing = false;
    });
    try {
      final session = await ref.read(libraryHealthStartProvider)();
      if (!mounted) {
        session.cancel();
        return;
      }
      _session = session;
      if (_status == _Status.cancelling) session.cancel();
      _subscription = session.events.listen(
        _onEvent,
        onError: (Object _) {
          _session?.cancel();
          _finish(_Status.failed);
        },
        onDone: () {
          if (_busy) {
            _finish(
              _status == _Status.cancelling
                  ? _Status.cancelled
                  : _Status.failed,
            );
          }
        },
      );
    } catch (_) {
      _session?.cancel();
      _finish(_Status.failed);
    }
  }

  void _onEvent(String json) {
    if (!mounted || !_busy) return;
    try {
      final event = jsonDecode(json) as Map<String, dynamic>;
      switch (event['kind']) {
        case 'progress':
          if (_status != _Status.running) return;
          setState(() {
            _processed = event['processed'] as int;
            _total = event['total'] as int;
            _hashing = event['hashing'] as bool;
          });
        case 'completed':
          if (_status == _Status.cancelling) {
            _finish(_Status.cancelled);
          } else {
            _finish(_Status.complete, event['report'] as Map<String, dynamic>);
          }
        case 'cancelled':
          _finish(_Status.cancelled);
        case 'failed':
          _finish(_Status.failed);
      }
    } catch (_) {
      _session?.cancel();
      _finish(_Status.failed);
    }
  }

  void _finish(_Status status, [Map<String, dynamic>? report]) {
    if (!mounted) return;
    final subscription = _subscription;
    _subscription = null;
    _session = null;
    if (subscription != null) unawaited(subscription.cancel());
    setState(() {
      _status = status;
      _report = report;
    });
  }

  void _cancel() {
    setState(() => _status = _Status.cancelling);
    _session?.cancel();
  }

  @override
  void dispose() {
    _session?.cancel();
    final subscription = _subscription;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    return SettingsSubScreenScaffold(
      title: strings.libraryHealthTitle,
      children: [
        Text(strings.libraryHealthDescription),
        const SizedBox(height: 16),
        if (_busy) ...[
          LinearProgressIndicator(
            value: _total == 0 ? null : (_processed / _total).clamp(0.0, 1.0),
            semanticsLabel: strings.healthProgress(
              _hashing,
              _processed,
              _total,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _status == _Status.cancelling
                ? strings.healthCancelling
                : strings.healthProgress(_hashing, _processed, _total),
          ),
          OutlinedButton(
            onPressed: _status == _Status.cancelling ? null : _cancel,
            child: Text(strings.cancel),
          ),
        ] else ...[
          FilledButton(onPressed: _start, child: Text(strings.healthStart)),
          if (_status == _Status.cancelled) Text(strings.healthCancelled),
          if (_status == _Status.failed) Text(strings.healthFailed),
        ],
        if (_report case final report?)
          _HealthResults(report: report, strings: strings),
      ],
    );
  }
}

class _HealthResults extends StatelessWidget {
  const _HealthResults({required this.report, required this.strings});

  final Map<String, dynamic> report;
  final AppStrings strings;

  List<dynamic> _items(String key) => report[key] as List<dynamic>;

  Widget _track(dynamic item, {String? detail}) {
    final track = item as Map<String, dynamic>;
    return ListTile(
      title: Text(track['title'] as String),
      subtitle: Text([track['path'] as String, ?detail].join('\n')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final unavailable = _items('unavailable');
    final unreadable = _items('unreadable');
    final groups = _items('duplicates').cast<List<dynamic>>();
    final metadata = _items('missing_metadata');
    if (unavailable.isEmpty &&
        unreadable.isEmpty &&
        groups.isEmpty &&
        metadata.isEmpty) {
      return ListTile(
        leading: const Icon(Icons.check_circle_outline),
        title: Text(strings.healthAllHealthy),
      );
    }
    final duplicateRows = <Object>[
      for (final (index, group) in groups.indexed) ...[
        strings.healthDuplicateGroup(index + 1, group.length),
        ...group.cast<Object>(),
      ],
    ];
    return SettingsGroupCard(
      children: [
        _category(
          context,
          strings.healthUnavailable,
          unavailable.length,
          (index) => _track(unavailable[index]),
        ),
        _category(
          context,
          strings.healthUnreadable,
          unreadable.length,
          (index) => _track(unreadable[index]),
        ),
        _category(
          context,
          strings.healthDuplicates,
          duplicateRows.length,
          (index) => switch (duplicateRows[index]) {
            final String heading => ListTile(title: Text(heading)),
            final track => _track(track),
          },
          count: duplicateRows.length - groups.length,
        ),
        _category(context, strings.healthMissingMetadata, metadata.length, (
          index,
        ) {
          final issue = metadata[index] as Map<String, dynamic>;
          final labels = [
            if (issue['artwork'] == true) strings.healthArtwork,
            if (issue['title'] == true) strings.healthTrackTitle,
            if (issue['artist'] == true) strings.healthArtist,
            if (issue['album'] == true) strings.healthAlbum,
            if (issue['replay_gain'] == true) strings.healthReplayGain,
          ];
          return _track(issue['track'], detail: labels.join(', '));
        }),
      ],
    );
  }

  Widget _category(
    BuildContext context,
    String title,
    int length,
    Widget Function(int) row, {
    int? count,
  }) {
    final tokens = LirveloThemeTokens.of(context);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tokens.controlRadius),
    );
    return ExpansionTile(
      key: ValueKey(title),
      title: Text('$title (${count ?? length})'),
      enabled: length > 0,
      shape: shape,
      collapsedShape: shape,
      children: [if (length > 0) _list(length, row)],
    );
  }

  Widget _list(int length, Widget Function(int) row) => SizedBox(
    height: math.min(240.0, length * 96.0),
    child: ListView.builder(
      primary: false,
      itemCount: length,
      itemBuilder: (_, index) => row(index),
    ),
  );
}
