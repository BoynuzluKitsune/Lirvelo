import 'dart:async';

import 'package:flutter/services.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:material_ui/material_ui.dart';

String _formatTrackDuration(int? ms) {
  if (ms == null || ms <= 0) return '0:00';
  final secs = (ms / 1000).round();
  final m = secs ~/ 60;
  final s = (secs % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

Future<void> showTrackInfoDialog(
  BuildContext context, {
  required rust_lib.Track track,
  required AppStrings strings,
  required LirveloThemeTokens tokens,
}) {
  final rows = <(String, String)>[
    (strings.fieldTitle, track.title),
    (
      strings.fieldArtist,
      track.artist?.isNotEmpty == true ? track.artist! : strings.unknownArtist,
    ),
    (
      strings.fieldAlbum,
      track.album?.isNotEmpty == true ? track.album! : strings.unknownAlbum,
    ),
    if (track.year != null) (strings.infoYear, '${track.year}'),
    (strings.infoDuration, _formatTrackDuration(track.durationMs?.toInt())),
    if (track.format != null && track.format!.isNotEmpty)
      (strings.infoFormat, track.format!.toUpperCase()),
    if (track.bitrate != null && track.bitrate! > 0)
      (strings.infoBitrate, '${track.bitrate} kbps'),
    if (track.sampleRate != null && track.sampleRate! > 0)
      (
        strings.infoSampleRate,
        '${(track.sampleRate! / 1000).toStringAsFixed(1)} kHz',
      ),
    if (track.bitDepth != null && track.bitDepth! > 0)
      (strings.infoBitDepth, '${track.bitDepth}-bit'),
    if (track.channels != null && track.channels! > 0)
      (strings.infoChannels, '${track.channels} ch'),
    if (track.fileSize != null && track.fileSize! > 0)
      (strings.infoFileSize, _formatBytes(track.fileSize!.toInt())),
    if (track.replaygainTrackGain != null)
      (
        strings.infoReplayGain,
        '${track.replaygainTrackGain!.toStringAsFixed(2)} dB',
      ),
    if (track.replaygainAlbumGain != null)
      (
        strings.infoReplayGainAlbum,
        '${track.replaygainAlbumGain!.toStringAsFixed(2)} dB',
      ),
    if (track.replaygainTrackPeak != null)
      (
        strings.infoReplayGainPeak,
        track.replaygainTrackPeak!.toStringAsFixed(4),
      ),
  ];

  return showMotionDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(color: tokens.borderColor),
      ),
      title: Row(
        children: [
          Icon(Icons.graphic_eq_rounded, size: 20, color: tokens.accentColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              strings.menuTrackInfo,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.displayStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: tokens.textColor,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: SingleChildScrollView(
            primary: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: tokens.elevatedSurfaceColor,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.7),
                      width: 0.75,
                    ),
                  ),
                  child: Column(
                    children: [
                      for (int i = 0; i < rows.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            thickness: 0.5,
                            color: tokens.borderColor.withValues(alpha: 0.5),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 9,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 130,
                                child: Text(
                                  rows[i].$1,
                                  style: tokens.bodyStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.subtextColor,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  rows[i].$2,
                                  textAlign: TextAlign.end,
                                  style: tokens.bodyStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                    fontFeatures: kTabularFigures,
                                    color: tokens.textColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                  decoration: BoxDecoration(
                    color: tokens.elevatedSurfaceColor,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.7),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              strings.infoPath,
                              style: tokens.bodyStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.subtextColor,
                              ),
                            ),
                            const SizedBox(height: 3),
                            SelectableText(
                              track.path,
                              style: tokens.bodyStyle(
                                fontSize: 12,
                                color: tokens.textColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const Key('desktop_track_info_copy_path_btn'),
                        icon: Icon(
                          Icons.copy_rounded,
                          size: 18,
                          color: tokens.accentColor,
                        ),
                        tooltip: strings.copyPathTooltip,
                        onPressed: () {
                          unawaited(
                            Clipboard.setData(ClipboardData(text: track.path)),
                          );
                          LirveloToast.show(
                            ToastMessage(content: Text(strings.pathCopied)),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(strings.close),
        ),
      ],
    ),
  );
}
