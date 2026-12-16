import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/playlist_import.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:material_ui/material_ui.dart';

const _libraryChannel = MethodChannel('com.lirvelo.app/library');

Future<void> showPlaylistImportSheet(
  BuildContext context, {
  required AppStrings strings,
  required String dbPath,
  required VoidCallback onImported,
}) async {
  final tokens = LirveloThemeTokens.of(context);
  final name = await showMotionBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    backgroundColor: tokens.elevatedSurfaceColor,
    builder: (_) => _PlaylistImportSheet(strings: strings, dbPath: dbPath),
  );
  if (name == null || !context.mounted) return;
  onImported();
  LirveloToast.show(
    ToastMessage(content: Text(strings.playlistImportSuccess(name))),
  );
}

class _PlaylistImportSheet extends StatefulWidget {
  const _PlaylistImportSheet({required this.strings, required this.dbPath});

  final AppStrings strings;
  final String dbPath;

  @override
  State<_PlaylistImportSheet> createState() => _PlaylistImportSheetState();
}

class _PlaylistImportSheetState extends State<_PlaylistImportSheet> {
  final _url = TextEditingController();
  final _name = TextEditingController();
  // Indexes preserve source order and let repeated tracks be approved independently.
  final _approved = <int>{};
  rust.PlaylistImportPreview? _preview;
  List<int> _review = [];
  List<rust.PlaylistImportItem> _unmatched = [];
  bool _showUnmatched = false;
  bool _fromUrl = false;
  bool _loading = false;
  bool _saving = false;
  String? _error;

  AppStrings get _strings => widget.strings;

  @override
  void dispose() {
    _url.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<rust.PlaylistImportPreview?> _readFile() async {
    final path = defaultTargetPlatform == TargetPlatform.windows
        ? (await openFile(
            acceptedTypeGroups: const [
              XTypeGroup(
                label: 'Playlist',
                extensions: ['m3u', 'm3u8', 'csv', 'xspf', 'jspf'],
              ),
            ],
          ))?.path
        : await _libraryChannel.invokeMethod<String>('pickPlaylistFile');
    if (path == null) return null;
    try {
      if (!mounted) return null;
      return await rust.importPlaylistFromFile(
        dbPath: widget.dbPath,
        filePath: path,
      );
    } finally {
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          final file = File(path);
          await file.delete();
          await file.parent.delete();
        } on FileSystemException catch (error, stack) {
          appLog(
            'PlaylistImport',
            'Could not remove temporary playlist file',
            error,
            stack,
          );
        }
      }
    }
  }

  Future<rust.PlaylistImportPreview?> _readUrl() async {
    final url = _url.text.trim();
    if (!onlineConsent.value &&
        !await requestOnlineConsent(context, _strings)) {
      return null;
    }
    if (!mounted || !onlineConsent.value) return null;
    return rust.importPlaylistFromUrl(
      dbPath: widget.dbPath,
      url: url,
      allowOnline: onlineConsent.value,
    );
  }

  Future<void> _load() async {
    if (_loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await (_fromUrl ? _readUrl() : _readFile());
      if (result == null || !mounted) return;
      _name.text = result.playlistName;
      _approved.clear();
      _review = [];
      _unmatched = [];
      for (final (index, item) in result.items.indexed) {
        if (!_hasLocalMatch(item)) {
          _unmatched.add(item);
        } else if (item.status == 'needs_review') {
          _review.add(index);
        }
      }
      setState(() {
        _showUnmatched = false;
        _preview = result;
      });
    } catch (error, stack) {
      appLog('PlaylistImport', 'Could not preview playlist', error, stack);
      final code = error is PlatformException ? error.code : error.toString();
      if (mounted) setState(() => _error = _notice(code));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _hasLocalMatch(rust.PlaylistImportItem item) =>
      item.matchedTrackId != null &&
      (item.status == 'matched' || item.status == 'needs_review');

  Future<void> _save() async {
    final preview = _preview;
    final name = _name.text.trim();
    if (_saving || preview == null || name.isEmpty) return;
    final ids = [
      for (final (index, item) in preview.items.indexed)
        if (_hasLocalMatch(item) &&
            (item.status == 'matched' || _approved.contains(index)))
          item.matchedTrackId!.toInt(),
    ];
    if (ids.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await rust.commitImportedPlaylist(
        dbPath: widget.dbPath,
        playlistName: name,
        trackIds: Int64List.fromList(ids),
      );
      if (mounted) Navigator.of(context).pop(name);
    } catch (error, stack) {
      appLog('PlaylistImport', 'Could not save playlist', error, stack);
      if (mounted) setState(() => _error = _strings.importPlaylistFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _notice(String code) {
    return switch (code) {
      'YOUTUBE_CONSENT_WALL' => _strings.playlistImportYouTubeConsentWall,
      'ONLINE_CONSENT_REQUIRED' => _strings.playlistImportConsentRequired,
      'playlist_file_type' => _strings.playlistImportFormats,
      'playlist_file_size' => _strings.playlistImportFileTooLarge,
      'No track rows found in CSV' ||
      'No media entries found in M3U playlist' ||
      'No tracks found in XSPF playlist' ||
      'No tracks found in JSPF playlist' => _strings.playlistImportEmpty,
      _ when code.startsWith('Spotify embed is limited') =>
        _strings.playlistImportSpotifyLimit,
      _ => _strings.importPlaylistFailed,
    };
  }

  Widget _noticeBanner(String message) {
    final colors = Theme.of(context).colorScheme;
    final tokens = LirveloThemeTokens.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Semantics(
        liveRegion: true,
        child: Text(message, style: TextStyle(color: colors.onErrorContainer)),
      ),
    );
  }

  void _switchSource(bool fromUrl) {
    setState(() {
      _fromUrl = fromUrl;
      _error = null;
    });
  }

  Widget _source(LirveloThemeTokens tokens) => ListView(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    shrinkWrap: true,
    children: [
      Wrap(
        spacing: 8,
        children: [
          ChoiceChip(
            chipAnimationStyle: LirveloMotionSpec.of(context).chipStyle,
            label: Text(_strings.playlistImportFromFile),
            selected: !_fromUrl,
            onSelected: _loading ? null : (_) => _switchSource(false),
          ),
          ChoiceChip(
            chipAnimationStyle: LirveloMotionSpec.of(context).chipStyle,
            label: Text(_strings.playlistImportFromUrl),
            selected: _fromUrl,
            onSelected: _loading ? null : (_) => _switchSource(true),
          ),
        ],
      ),
      const SizedBox(height: 12),
      if (_fromUrl) ...[
        TextField(
          controller: _url,
          enabled: !_loading,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: _strings.playlistUrl,
          ),
          onChanged: (_) => setState(() => _error = null),
        ),
        const SizedBox(height: 8),
      ],
      Text(
        _fromUrl
            ? _strings.playlistImportUrlHint
            : _strings.playlistImportFormats,
        style: TextStyle(color: tokens.subtextColor),
      ),
      if (_error case final error?) _noticeBanner(error),
    ],
  );

  String _trackLabel(String artist, String title) =>
      artist.isEmpty ? title : '$artist - $title';

  Widget _previewList(rust.PlaylistImportPreview preview) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      shrinkWrap: true,
      itemCount:
          1 +
          _review.length +
          (_unmatched.isEmpty ? 0 : 1) +
          (_showUnmatched ? _unmatched.length : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                enabled: !_saving,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: _strings.playlistName,
                  suffixIcon: IconButton(
                    tooltip: _strings.playlistImportClearName,
                    onPressed: _saving || _name.text.isEmpty
                        ? null
                        : () {
                            _name.clear();
                            setState(() {});
                          },
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
              for (final warning in preview.warnings)
                _noticeBanner(_notice(warning)),
              if (_error case final error?) _noticeBanner(error),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  Chip(
                    label: Text(
                      _strings.playlistImportMatched(preview.matchedCount),
                    ),
                  ),
                  Chip(
                    label: Text(_strings.playlistImportReview(_review.length)),
                  ),
                  Chip(
                    label: Text(
                      _strings.playlistImportUnmatched(_unmatched.length),
                    ),
                  ),
                ],
              ),
              if (_review.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_strings.playlistImportReviewHint),
                ),
            ],
          );
        }
        if (index <= _review.length) {
          final sourceIndex = _review[index - 1];
          final item = preview.items[sourceIndex];
          return CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_trackLabel(item.artist, item.title)),
            subtitle: Text(
              _strings.playlistImportProposal(
                _trackLabel(
                  item.matchedArtist ?? '',
                  item.matchedTitle ?? item.title,
                ),
                item.score,
              ),
            ),
            value: _approved.contains(sourceIndex),
            onChanged: _saving
                ? null
                : (checked) => setState(() {
                    if (checked == true) {
                      _approved.add(sourceIndex);
                    } else {
                      _approved.remove(sourceIndex);
                    }
                  }),
          );
        }
        if (index == _review.length + 1) {
          return ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_strings.playlistImportShowUnmatched),
            trailing: Icon(
              _showUnmatched ? Icons.expand_less : Icons.expand_more,
            ),
            onTap: () => setState(() => _showUnmatched = !_showUnmatched),
          );
        }
        final item = _unmatched[index - _review.length - 2];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(_trackLabel(item.artist, item.title)),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final preview = _preview;
    return PopScope(
      canPop: !_saving,
      child: AnimatedPadding(
        duration: LirveloMotionSpec.of(context).spatialMotionEnabled
            ? LirveloMotionSpec.of(context).durationControl
            : Duration.zero,
        curve: LirveloMotionSpec.curveStandard,
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.85,
              maxWidth: 600,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          preview == null
                              ? _strings.importPlaylist
                              : _strings.playlistImportPreview,
                          style: tokens.displayStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: tokens.textColor,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.of(context).pop(),
                        tooltip: _strings.close,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: preview == null
                      ? _source(tokens)
                      : _previewList(preview),
                ),
                if (_loading || _saving) const LinearProgressIndicator(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                  child: preview == null
                      ? FilledButton(
                          onPressed:
                              _loading || (_fromUrl && _url.text.trim().isEmpty)
                              ? null
                              : _load,
                          child: Text(
                            _fromUrl
                                ? _strings.playlistImportPreview
                                : _strings.playlistImportChooseFile,
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FilledButton(
                              onPressed:
                                  _saving ||
                                      _name.text.trim().isEmpty ||
                                      (preview.matchedCount == 0 &&
                                          _approved.isEmpty)
                                  ? null
                                  : _save,
                              child: Text(_strings.importPlaylistAction),
                            ),
                            TextButton(
                              onPressed: _saving
                                  ? null
                                  : () => setState(() {
                                      _preview = null;
                                      _error = null;
                                    }),
                              child: Text(_strings.playlistImportChangeSource),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
