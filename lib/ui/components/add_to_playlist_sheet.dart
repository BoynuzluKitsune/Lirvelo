import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sonea/core/app_logger.dart';
import 'package:sonea/core/app_paths.dart';
import 'package:sonea/l10n/app_strings.dart';
import 'package:sonea/library/playlist_cover_service.dart';
import 'package:sonea/src/rust/api/library.dart' as rust_lib;
import 'package:sonea/src/rust/api/playlists.dart' as rust_pl;
import 'package:sonea/theme/sonea_theme_tokens.dart';
import 'package:sonea/ui/components/playlist_artwork_collage.dart';
import 'package:sonea/ui/playlists/playlists_tab.dart'
    show playlistsRefreshProvider;

class AddToPlaylistEntry {
  const AddToPlaylistEntry({
    required this.playlist,
    required this.coverPaths,
    required this.existingTrackIds,
  });

  final rust_pl.Playlist playlist;
  final List<String> coverPaths;
  final Set<int> existingTrackIds;
}

Future<bool> showAddToPlaylistSheet(
  BuildContext context, {
  required List<rust_lib.Track> tracks,
}) async {
  if (tracks.isEmpty || !context.mounted) return false;
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => AddToPlaylistSheet(tracks: tracks),
  );
  return result ?? false;
}

class AddToPlaylistSheet extends ConsumerStatefulWidget {
  const AddToPlaylistSheet({
    super.key,
    required this.tracks,
    this.initialEntriesOverride,
    this.onCreateAndAddOverride,
    this.onAddToExistingOverride,
  });

  final List<rust_lib.Track> tracks;

  /// Optional test seam for deterministic widget testing without FFI.
  final List<AddToPlaylistEntry>? initialEntriesOverride;
  final Future<String> Function(String name, List<rust_lib.Track> tracks)?
      onCreateAndAddOverride;
  final Future<int> Function(int playlistId, List<rust_lib.Track> tracks)?
      onAddToExistingOverride;

  @override
  ConsumerState<AddToPlaylistSheet> createState() => _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends ConsumerState<AddToPlaylistSheet> {
  final _nameController = TextEditingController();
  List<AddToPlaylistEntry> _entries = const [];
  bool _loading = true;
  bool _creatingInline = false;
  bool _submitting = false;
  bool _canCreate = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(() {
      final valid = _nameController.text.trim().isNotEmpty;
      if (valid != _canCreate && mounted) {
        setState(() => _canCreate = valid);
      }
    });
    if (widget.initialEntriesOverride != null) {
      _entries = widget.initialEntriesOverride!;
      _loading = false;
    } else {
      unawaited(_loadPlaylists());
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _loadPlaylists() async {
    try {
      final dbPath = await AppPaths.databasePath();
      final playlists = await rust_pl.listPlaylists(dbPath: dbPath);
      final loaded = await Future.wait(
        playlists.map((pl) async {
          try {
            final plTracks = await rust_pl.getPlaylistTracks(
              dbPath: dbPath,
              playlistId: pl.id,
            );
            return AddToPlaylistEntry(
              playlist: pl,
              coverPaths: extractUniqueCovers(
                plTracks.map((t) => t.coverPath),
                maxCount: 4,
              ),
              existingTrackIds: plTracks.map((t) => t.id.toInt()).toSet(),
            );
          } catch (e) {
            appLog('AddToPlaylistSheet', 'load tracks failed for #${pl.id}', e);
            return AddToPlaylistEntry(
              playlist: pl,
              coverPaths: const [],
              existingTrackIds: const {},
            );
          }
        }),
      );
      if (mounted) {
        setState(() {
          _entries = loaded;
          _loading = false;
        });
      }
    } catch (e, st) {
      appLog('AddToPlaylistSheet', '_loadPlaylists failed', e, st);
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  bool _allAlreadyIn(AddToPlaylistEntry entry) {
    if (widget.tracks.isEmpty) return false;
    return widget.tracks.every(
      (t) => entry.existingTrackIds.contains(t.id.toInt()),
    );
  }

  Future<void> _submitNewPlaylist(AppStrings strings) async {
    final name = _nameController.text.trim();
    if (name.isEmpty || _submitting) return;
    setState(() => _submitting = true);
    try {
      String createdName = name;
      if (widget.onCreateAndAddOverride != null) {
        createdName = await widget.onCreateAndAddOverride!(name, widget.tracks);
      } else {
        final dbPath = await AppPaths.databasePath();
        final created = await rust_pl.createPlaylist(
          dbPath: dbPath,
          name: name,
        );
        createdName = created.name;
        final ids = widget.tracks.map((t) => t.id.toInt()).toList();
        await rust_pl.addTracksToPlaylist(
          dbPath: dbPath,
          playlistId: created.id,
          trackIds: Int64List.fromList(ids),
        );
      }
      ref.read(playlistsRefreshProvider.notifier).bump();
      unawaited(HapticFeedback.lightImpact());
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop(true);
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            strings.playlistCreatedAndAdded(createdName, widget.tracks.length),
          ),
        ),
      );
    } catch (e, st) {
      appLog('AddToPlaylistSheet', '_submitNewPlaylist failed', e, st);
      if (mounted) {
        setState(() => _submitting = false);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _selectExistingPlaylist(
    AddToPlaylistEntry entry,
    AppStrings strings,
  ) async {
    if (_submitting) return;
    final plName = entry.playlist.name;
    if (_allAlreadyIn(entry)) {
      unawaited(HapticFeedback.selectionClick());
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop(false);
      messenger?.showSnackBar(
        SnackBar(content: Text(strings.trackAlreadyInPlaylist(plName))),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      int addedCount = 0;
      if (widget.onAddToExistingOverride != null) {
        addedCount = await widget.onAddToExistingOverride!(
          entry.playlist.id.toInt(),
          widget.tracks,
        );
      } else {
        final dbPath = await AppPaths.databasePath();
        final ids = widget.tracks.map((t) => t.id.toInt()).toList();
        addedCount = await rust_pl.addTracksToPlaylist(
          dbPath: dbPath,
          playlistId: entry.playlist.id,
          trackIds: Int64List.fromList(ids),
        );
      }
      ref.read(playlistsRefreshProvider.notifier).bump();
      unawaited(HapticFeedback.lightImpact());
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop(addedCount > 0);
      final msg = addedCount == 0
          ? strings.trackAlreadyInPlaylist(plName)
          : (widget.tracks.length == 1 && addedCount == 1
              ? strings.addedSingleToPlaylist(plName)
              : strings.addedTracksToPlaylist(addedCount, plName));
      messenger?.showSnackBar(SnackBar(content: Text(msg)));
    } catch (e, st) {
      appLog('AddToPlaylistSheet', '_selectExistingPlaylist failed', e, st);
      if (mounted) {
        setState(() => _submitting = false);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = SoneaThemeTokens.of(context);
    final playlistCovers = ref.watch(playlistCoversProvider);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    final subtitle = widget.tracks.length == 1
        ? widget.tracks.first.title
        : strings.trackCountLabel(widget.tracks.length);

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: const BoxConstraints(maxHeight: 520),
        decoration: BoxDecoration(
          color: tokens.surfaceColor,
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(tokens.radiusLg),
          ),
          border: Border(
            top: BorderSide(
              color: tokens.borderColor.withValues(alpha: 0.7),
              width: 0.75,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: tokens.borderColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.addToPlaylist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.displayStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: tokens.textColor,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.subtextColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, color: tokens.subtextColor),
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ],
              ),
            ),
            // Top Row: + New Playlist (inline create + add in one flow)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: _creatingInline
                  ? Container(
                      key: const Key('add_to_playlist_inline_form'),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: tokens.elevatedSurfaceColor,
                        borderRadius: BorderRadius.circular(tokens.radiusMd),
                        border: Border.all(
                          color: tokens.accentColor.withValues(alpha: 0.5),
                          width: 0.75,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextField(
                            key: const Key('add_to_playlist_name_input'),
                            controller: _nameController,
                            autofocus: true,
                            maxLength: 80,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _submitNewPlaylist(strings),
                            style: TextStyle(
                              color: tokens.textColor,
                              fontSize: 14,
                            ),
                            decoration: InputDecoration(
                              hintText: strings.playlistName,
                              hintStyle: TextStyle(color: tokens.subtextColor),
                              counterText: '',
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              filled: true,
                              fillColor: tokens.surfaceColor,
                              border: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.circular(tokens.radiusSm),
                                borderSide:
                                    BorderSide(color: tokens.borderColor),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(
                                onPressed: _submitting
                                    ? null
                                    : () {
                                        _nameController.clear();
                                        setState(
                                          () => _creatingInline = false,
                                        );
                                      },
                                child: Text(strings.cancel),
                              ),
                              const SizedBox(width: 6),
                              FilledButton(
                                key: const Key('add_to_playlist_create_submit'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: tokens.accentColor,
                                  foregroundColor: tokens.onAccentColor,
                                ),
                                onPressed: (_canCreate && !_submitting)
                                    ? () => _submitNewPlaylist(strings)
                                    : null,
                                child: Text(strings.create),
                              ),
                            ],
                          ),
                        ],
                      ),
                    )
                  : InkWell(
                      key: const Key('add_to_playlist_new_row'),
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _creatingInline = true);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.accentColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(tokens.radiusMd),
                          border: Border.all(
                            color: tokens.accentColor.withValues(alpha: 0.35),
                            width: 0.75,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: tokens.accentColor,
                                borderRadius:
                                    BorderRadius.circular(tokens.radiusSm),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.add_rounded,
                                color: tokens.onAccentColor,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                strings.newPlaylistInlineAction,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.accentColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 6),
            Divider(
              height: 1,
              color: tokens.borderColor.withValues(alpha: 0.55),
            ),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : _entries.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 28,
                          ),
                          child: Center(
                            child: Text(
                              strings.noUserPlaylists,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: tokens.subtextColor,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          itemCount: _entries.length,
                          itemBuilder: (context, index) {
                            final entry = _entries[index];
                            final pl = entry.playlist;
                            final plId = pl.id.toInt();
                            final alreadyIn = _allAlreadyIn(entry);
                            final customCover =
                                playlistCovers.coverPathFor(plId);
                            final coverRev = playlistCovers.revisionFor(plId);

                            return InkWell(
                              key: Key('add_to_playlist_item_$plId'),
                              borderRadius:
                                  BorderRadius.circular(tokens.radiusMd),
                              onTap: () =>
                                  _selectExistingPlaylist(entry, strings),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    PlaylistArtworkCollage(
                                      coverPaths: entry.coverPaths,
                                      customCoverPath: customCover,
                                      cacheRevision: coverRev,
                                      size: 46,
                                      tokens: tokens,
                                      radius: tokens.radiusSm,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            pl.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                              color: alreadyIn
                                                  ? tokens.subtextColor
                                                  : tokens.textColor,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            strings.trackCountLabel(
                                              pl.trackCount,
                                            ),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontFeatures: kTabularFigures,
                                              color: tokens.subtextColor,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (alreadyIn)
                                      Container(
                                        key: Key(
                                          'add_to_playlist_already_$plId',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: tokens.elevatedSurfaceColor,
                                          borderRadius: BorderRadius.circular(
                                            tokens.radiusPill,
                                          ),
                                          border: Border.all(
                                            color: tokens.borderColor
                                                .withValues(alpha: 0.7),
                                            width: 0.75,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.check_rounded,
                                              size: 13,
                                              color: tokens.accentColor,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              strings.alreadyInPlaylistBadge,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: tokens.subtextColor,
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else
                                      Icon(
                                        Icons.add_circle_outline_rounded,
                                        size: 20,
                                        color: tokens.accentColor,
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
