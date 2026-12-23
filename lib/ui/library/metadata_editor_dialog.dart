import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:lirvelo/library/desktop_library.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/metadata.dart' as rust_meta;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';

const _metadataLibraryChannel = MethodChannel('com.lirvelo.app/library');

@visibleForTesting
Future<void> cleanupStalePickedCovers(
  Iterable<String> paths, {
  String? keepPath,
}) async {
  for (final raw in paths) {
    if (raw == keepPath) continue;
    try {
      final file = File(raw);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}

class MetadataEditorDialog extends ConsumerStatefulWidget {
  const MetadataEditorDialog({
    super.key,
    required this.track,
    this.onTrackUpdated,
  });

  final rust_lib.Track track;
  final ValueChanged<rust_lib.Track>? onTrackUpdated;

  @override
  ConsumerState<MetadataEditorDialog> createState() =>
      _MetadataEditorDialogState();
}

class _MetadataEditorDialogState extends ConsumerState<MetadataEditorDialog> {
  late TextEditingController _titleController;
  late TextEditingController _artistController;
  late TextEditingController _albumController;

  bool _isSearching = false;
  List<rust_meta.MetadataCandidate> _candidates = [];
  rust_meta.MetadataCandidate? _selectedCandidate;
  String? _pickedLocalCoverPath;
  String? _committedCoverPath;
  final List<String> _tempPickedCovers = <String>[];
  int _coverRevision = 0;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.track.title);
    _artistController = TextEditingController(text: widget.track.artist ?? '');
    _albumController = TextEditingController(text: widget.track.album ?? '');
  }

  @override
  void dispose() {
    unawaited(
      cleanupStalePickedCovers(
        _tempPickedCovers,
        keepPath: _committedCoverPath,
      ),
    );
    _titleController.dispose();
    _artistController.dispose();
    _albumController.dispose();
    super.dispose();
  }

  Future<void> _searchMusicBrainz() async {
    if (!await requestOnlineConsent(context, ref.read(stringsProvider)) ||
        !mounted) {
      return;
    }
    setState(() {
      _isSearching = true;
      _candidates = [];
    });

    try {
      final title = _titleController.text.trim();
      final artist = _artistController.text.trim().isEmpty
          ? null
          : _artistController.text.trim();

      final results = await rust_meta.searchTrackMetadata(
        title: title,
        artist: artist,
      );

      if (mounted) {
        setState(() {
          _isSearching = false;
          _candidates = results;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isSearching = false);
      }
    }
  }

  void _selectCandidate(rust_meta.MetadataCandidate candidate) {
    final stale = List<String>.of(_tempPickedCovers);
    _tempPickedCovers.clear();
    unawaited(cleanupStalePickedCovers(stale));
    setState(() {
      _selectedCandidate = candidate;
      _pickedLocalCoverPath = null;
      _titleController.text = candidate.title;
      _artistController.text = candidate.artist;
      _albumController.text = candidate.album ?? _albumController.text;
    });
  }

  Future<void> _pickCoverFromGallery() async {
    try {
      final dir = await AppPaths.trackCoversDir();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final targetPath = p.join(dir, 'track_${widget.track.id}_$ts.jpg');
      final savedPath = defaultTargetPlatform == TargetPlatform.windows
          ? await pickDesktopCover(targetPath)
          : await _metadataLibraryChannel.invokeMethod<String>(
              'pickTrackCoverImage',
              {'outputPath': targetPath},
            );
      if (savedPath == null || savedPath.trim().isEmpty || !mounted) return;
      _tempPickedCovers.add(savedPath);
      if (_pickedLocalCoverPath != null && _pickedLocalCoverPath != savedPath) {
        final prev = _pickedLocalCoverPath!;
        _tempPickedCovers.remove(prev);
        unawaited(cleanupStalePickedCovers([prev]));
      }
      ArtworkThumbnail.invalidateCoverPath(savedPath);
      try {
        await FileImage(File(savedPath)).evict();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _pickedLocalCoverPath = savedPath;
        _coverRevision++;
      });
    } catch (e, st) {
      appLog('MetadataEditorDialog', '_pickCoverFromGallery failed: $e\n$st');
      if (mounted) {
        LirveloToast.show(
          ToastMessage(
            content: Text(ref.read(stringsProvider).errorMessageLabel(e)),
          ),
        );
      }
    }
  }

  Future<void> _applyMetadata() async {
    final dbPath = await AppPaths.databasePath();
    final coversDir = await AppPaths.trackCoversDir();
    final coverToApply = _pickedLocalCoverPath ?? _selectedCandidate?.coverUrl;

    try {
      final updatedTrack = await rust_meta.applyTrackMetadata(
        dbPath: dbPath,
        coversDir: coversDir,
        trackId: widget.track.id,
        title: _titleController.text.trim(),
        artist: _artistController.text.trim(),
        album: _albumController.text.trim().isEmpty
            ? null
            : _albumController.text.trim(),
        year: _selectedCandidate?.year ?? widget.track.year,
        coverUrl: coverToApply,
      );

      _committedCoverPath = updatedTrack.coverPath;
      unawaited(
        cleanupStalePickedCovers(
          _tempPickedCovers,
          keepPath: _committedCoverPath,
        ),
      );
      _tempPickedCovers.clear();
      ArtworkThumbnail.invalidateCoverPath(widget.track.coverPath);
      ArtworkThumbnail.invalidateCoverPath(_pickedLocalCoverPath);
      ArtworkThumbnail.invalidateCoverPath(updatedTrack.coverPath);
      if (_pickedLocalCoverPath != null) {
        try {
          await FileImage(File(_pickedLocalCoverPath!)).evict();
        } catch (_) {}
      }
      widget.onTrackUpdated?.call(updatedTrack);
      if (mounted) {
        Navigator.pop(context, updatedTrack);
      }
    } catch (e, st) {
      appLog('MetadataEditorDialog', 'applyTrackMetadata failed: $e\n$st');
      if (mounted) {
        LirveloToast.show(
          ToastMessage(
            content: Text(ref.read(stringsProvider).errorMessageLabel(e)),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);

    return AlertDialog(
      backgroundColor: tokens.surfaceColor,
      title: Text(
        strings.editMetadataTitle,
        style: TextStyle(color: tokens.textColor),
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ArtworkThumbnail(
                    key: const Key('metadata_cover_preview'),
                    coverPath: _pickedLocalCoverPath ?? widget.track.coverPath,
                    size: 56,
                    tokens: tokens,
                    radius: tokens.radiusSm,
                    cacheRevision: _coverRevision,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('metadata_pick_gallery_cover_btn'),
                      onPressed: _pickCoverFromGallery,
                      icon: Icon(
                        Icons.photo_library_outlined,
                        size: 18,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.pickCoverFromGallery,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _titleController,
                style: TextStyle(color: tokens.textColor, fontSize: 14),
                decoration: InputDecoration(
                  labelText: strings.fieldTitle,
                  labelStyle: TextStyle(color: tokens.subtextColor),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _artistController,
                style: TextStyle(color: tokens.textColor, fontSize: 14),
                decoration: InputDecoration(
                  labelText: strings.fieldArtist,
                  labelStyle: TextStyle(color: tokens.subtextColor),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _albumController,
                style: TextStyle(color: tokens.textColor, fontSize: 14),
                decoration: InputDecoration(
                  labelText: strings.fieldAlbum,
                  labelStyle: TextStyle(color: tokens.subtextColor),
                ),
              ),
              const SizedBox(height: 12),

              Container(
                key: const Key('metadata_local_only_notice'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.elevatedSurfaceColor.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  border: Border.all(
                    color: tokens.borderColor.withValues(alpha: 0.65),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 15,
                      color: tokens.subtextColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strings.metadataLocalOnlyNotice,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.35,
                          color: tokens.subtextColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Search Online Button
              OutlinedButton.icon(
                onPressed: _isSearching ? null : _searchMusicBrainz,
                icon: const Icon(Icons.cloud_sync, size: 18),
                label: Text(
                  _isSearching ? strings.searching : strings.searchMusicBrainz,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(height: 12),

              if (_isSearching)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  ),
                )
              else if (_candidates.isNotEmpty) ...[
                Text(
                  strings.musicBrainzResults,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: tokens.subtextColor,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 180,
                  child: ListView.builder(
                    itemCount: _candidates.length,
                    itemBuilder: (context, index) {
                      final c = _candidates[index];
                      final isSelected = _selectedCandidate?.mbid == c.mbid;

                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? tokens.accentColor.withValues(alpha: 0.15)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isSelected
                                ? tokens.accentColor
                                : Colors.transparent,
                          ),
                        ),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                          ),
                          leading: SizedBox(
                            width: 36,
                            height: 36,
                            child: c.coverUrl != null
                                ? Image.network(
                                    c.coverUrl!,
                                    cacheWidth: 96,
                                    cacheHeight: 96,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => Icon(
                                      Icons.music_note,
                                      color: tokens.subtextColor,
                                    ),
                                  )
                                : Icon(
                                    Icons.music_note,
                                    color: tokens.subtextColor,
                                  ),
                          ),
                          title: Text(
                            c.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.textColor,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          subtitle: Text(
                            '${c.artist}${c.album != null ? " • ${c.album}" : ""}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: tokens.subtextColor,
                            ),
                          ),
                          onTap: () => _selectCandidate(c),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.close),
        ),
        FilledButton(
          onPressed: _applyMetadata,
          child: Text(strings.applyMetadata),
        ),
      ],
    );
  }
}
