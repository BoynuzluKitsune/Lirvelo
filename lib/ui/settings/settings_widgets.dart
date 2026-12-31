import 'package:lirvelo/ui/components/action_icons.dart';
import 'dart:async';

import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_version.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/record_print.dart';

export 'package:lirvelo/core/app_version.dart' show kLirveloVersionFull;

const String kLirveloGithubRepoUrl =
    'https://github.com/BoynuzluKitsune/Lirvelo';
const String kLirveloGithubIssuesUrl =
    'https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose';
const String kLirveloGithubNewBugBaseUrl =
    'https://github.com/BoynuzluKitsune/Lirvelo/issues/new';
const String kLirveloGithubSponsorsUrl =
    'https://github.com/sponsors/BoynuzluKitsune';
const String kLirveloBuyMeACoffeeUrl = 'https://buymeacoffee.com/kitsunerei';

const MethodChannel _lirveloLinkChannel = MethodChannel(
  'com.lirvelo.app/library',
);
const MethodChannel _desktopLinkChannel = MethodChannel(
  'com.lirvelo.app/desktop',
);

/// Strict HTTPS allowlist matching native Android & Windows external URL handlers.
bool isAllowedLirveloExternalUrl(String rawUrl) {
  if (rawUrl.isEmpty || rawUrl.length > 4096) return false;
  for (var i = 0; i < rawUrl.length; i++) {
    final code = rawUrl.codeUnitAt(i);
    if (code < 0x20 || code == 0x7f || code == 0x5c) return false;
  }
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || !uri.hasScheme || uri.scheme.toLowerCase() != 'https') {
    return false;
  }
  final afterScheme = rawUrl.substring(8);
  final authEnd = afterScheme.indexOf(RegExp(r'[/?#]'));
  final authority = authEnd == -1 ? afterScheme : afterScheme.substring(0, authEnd);
  if (authority.isEmpty ||
      authority.contains('@') ||
      authority.contains(':') ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort) {
    return false;
  }
  final host = uri.host.toLowerCase();
  final path = uri.path;
  if (path.contains('..')) return false;
  return switch (host) {
    'github.com' =>
      path == '/BoynuzluKitsune/Lirvelo' ||
          path == '/BoynuzluKitsune/Lirvelo/' ||
          path.startsWith('/BoynuzluKitsune/Lirvelo/') ||
          path == '/sponsors/BoynuzluKitsune' ||
          path == '/sponsors/BoynuzluKitsune/',
    'buymeacoffee.com' =>
      path == '/kitsunerei' || path == '/kitsunerei/',
    _ => false,
  };
}

Future<Map<String, String>> fetchDeviceDiagnostics() async {
  if (defaultTargetPlatform == TargetPlatform.windows) {
    return const {};
  }
  try {
    final raw = await _lirveloLinkChannel.invokeMapMethod<String, String>(
      'getDeviceDiagnostics',
    );
    if (raw != null) return raw;
  } catch (_) {
    // Ignored in tests or unsupported platforms.
  }
  return const {};
}

String buildPreFilledBugReportUrl({
  required LirveloThemeTokens tokens,
  String? androidVersion,
  String? deviceModel,
  List<String>? recentErrors,
}) {
  final modeLabel = tokens.themeMode.name;
  final themeSummary = '${tokens.packId} ($modeLabel)';
  final errors =
      recentErrors ?? AppLogger.recentDiagnosticErrors(maxEntries: 5);
  final diagLines = errors.isEmpty
      ? '- None'
      : errors
            .map((e) => '- ${AppLogger.sanitizeDiagnosticLine(e)}')
            .join('\n');

  final rawBody =
      '''
**Description**
What went wrong?

**Steps to reproduce**
1. 
2. 

**Expected behavior**
What should have happened?

**Environment**
- Lirvelo version: $kLirveloVersionFull
- ${defaultTargetPlatform == TargetPlatform.windows && androidVersion == null ? 'Platform: Windows' : 'Android version: ${androidVersion?.isNotEmpty == true ? androidVersion : 'Unknown'}'}
- Device model: ${deviceModel?.isNotEmpty == true ? deviceModel : 'Unknown'}
- Theme: $themeSummary

**Recent diagnostics (privacy-safe)**
$diagLines
''';
  final body = rawBody.length > 1500 ? rawBody.substring(0, 1500) : rawBody;
  return Uri.parse(kLirveloGithubNewBugBaseUrl)
      .replace(
        queryParameters: <String, String>{
          'template': 'bug_report.md',
          'body': body,
        },
      )
      .toString();
}

Future<bool> openLirveloExternalUrl(String url) async {
  if (!isAllowedLirveloExternalUrl(url)) return false;
  final channel = defaultTargetPlatform == TargetPlatform.windows
      ? _desktopLinkChannel
      : _lirveloLinkChannel;
  try {
    final result = await channel.invokeMethod<bool>(
      'openExternalUrl',
      {'url': url},
    );
    return result == true;
  } catch (_) {
    return false;
  }
}

/// Opens [url] externally, showing localized failure feedback with a
/// copy-link fallback when the platform cannot launch a browser.
Future<bool> launchLirveloExternalUrlWithFeedback(
  BuildContext context,
  AppStrings strings,
  String url,
) async {
  if (await openLirveloExternalUrl(url)) return true;
  if (!context.mounted) return false;
  final allowed = isAllowedLirveloExternalUrl(url);
  LirveloToast.show(
    ToastMessage(
      content: Text(strings.openLinkFailed),
      action: allowed
          ? ToastAction(
              label: strings.copyLinkAction,
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: url)));
                LirveloToast.show(
                  ToastMessage(content: Text(strings.linkCopied)),
                );
              },
            )
          : null,
    ),
  );
  return false;
}

/// Shared AppBar + padded scrollable scaffold used across all iOS-style
/// categorized Settings sub-screens.
class SettingsSubScreenScaffold extends StatelessWidget {
  const SettingsSubScreenScaffold({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Scaffold(
      backgroundColor: tokens.backgroundColor,
      appBar:
          defaultTargetPlatform == TargetPlatform.windows &&
              !Navigator.of(context).canPop()
          ? null
          : AppBar(
              backgroundColor: tokens.backgroundColor,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              leading: IconButton(
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                icon: Icon(Icons.arrow_back_rounded, color: tokens.textColor),
                onPressed: () => Navigator.of(context).pop(),
              ),
              title: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.displayStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: tokens.textColor,
                ),
              ),
            ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 64),
          children: children,
        ),
      ),
    );
  }
}

/// Uppercase tracked accent section header for the frameless Analog Modernism
/// Settings hub (`MÜZİK` / `MUSIC`, `UYGULAMA` / `APP`).
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 22, 4, 8),
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.bodyStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.8,
          color: tokens.accentColor,
        ),
      ),
    );
  }
}

/// Signature Analog Modernism Appearance hero card featuring the active Sanzo
/// Wada 4-swatch strip and a cropped static [RecordPrint] vinyl peeking from
/// the bottom-right corner (zero idle tickers).
class SettingsAppearanceHeroCard extends StatelessWidget {
  const SettingsAppearanceHeroCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.tokens,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final heroLeftBg = Color.alphaBlend(
      tokens.accentColor.withValues(alpha: tokens.isLight ? 0.14 : 0.18),
      tokens.surfaceColor,
    );
    final heroMidBg = Color.alphaBlend(
      tokens.accentColor.withValues(alpha: tokens.isLight ? 0.04 : 0.06),
      tokens.surfaceColor,
    );
    final titleColor = tokens.foregroundOn(
      heroLeftBg,
      preferred: tokens.textColor,
    );
    final subtitleColor = tokens.foregroundOn(
      heroLeftBg,
      preferred: tokens.subtextColor,
    );
    final swatches = <Color>[
      tokens.backgroundColor,
      tokens.surfaceColor,
      tokens.accentColor,
      tokens.secondaryAccentColor,
    ];

    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(
          color: tokens.borderColor.withValues(alpha: 0.45),
          width: 0.75,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              stops: const [0.0, 0.55, 1.0],
              colors: [heroLeftBg, heroMidBg, tokens.surfaceColor],
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 118),
            child: Stack(
              children: [
                Positioned(
                  right: -32,
                  bottom: -78,
                  child: ExcludeSemantics(
                    child: Opacity(
                      opacity: tokens.isLight ? 0.88 : 1.0,
                      child: RepaintBoundary(
                        key: const Key('settings_appearance_hero_vinyl'),
                        child: RecordPrint(
                          size: 176,
                          label: tokens.accentColor,
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 18, 14, 18),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.displayStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.3,
                                color: titleColor,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                fontSize: 13,
                                color: subtitleColor,
                              ),
                            ),
                            const SizedBox(height: 14),
                            ClipRRect(
                              key: const Key('settings_appearance_swatch_strip'),
                              borderRadius: BorderRadius.circular(3),
                              child: Container(
                                width: 112,
                                height: 18,
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: tokens.borderColor.withValues(
                                      alpha: 0.45,
                                    ),
                                    width: 0.75,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    for (var i = 0; i < swatches.length; i++)
                                      Expanded(
                                        child: Container(
                                          key: Key(
                                            'settings_appearance_swatch_$i',
                                          ),
                                          color: swatches[i],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: subtitleColor,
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

/// Frameless canvas row used on the main Settings root screen.
class SettingsFramelessRow extends StatelessWidget {
  const SettingsFramelessRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.iconColor,
    this.trailingValue,
    this.trailingWidget,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? iconColor;
  final String? trailingValue;
  final Widget? trailingWidget;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                child: Center(
                  child: Icon(
                    icon,
                    size: 22,
                    color: iconColor ?? tokens.textColor.withValues(alpha: 0.88),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tokens.textColor,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.subtextColor,
                          fontSize: 13,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailingWidget != null) ...[
                const SizedBox(width: 8),
                trailingWidget!,
              ] else ...[
                if (trailingValue != null && trailingValue!.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: Text(
                        trailingValue!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: tokens.subtextColor,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: tokens.subtextColor.withValues(alpha: 0.75),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact section header displayed above grouped [SettingsGroupCard]s.
class SettingsGroupHeader extends StatelessWidget {
  const SettingsGroupHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        title.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
          color: tokens.subtextColor,
        ),
      ),
    );
  }
}

/// Rounded iOS-style surface container grouping related settings rows.
class SettingsGroupCard extends StatelessWidget {
  const SettingsGroupCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Material(
      color: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(
          color: tokens.borderColor.withValues(alpha: 0.7),
          width: 0.75,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// Subtle hairline divider aligned inside [SettingsGroupCard].
class SettingsDivider extends StatelessWidget {
  const SettingsDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Divider(
      height: 1,
      indent: 16,
      endIndent: 16,
      color: tokens.borderColor.withValues(alpha: 0.45),
    );
  }
}

/// Full-width frameless hairline divider used on borderless Settings sub-screens.
class SettingsHairlineDivider extends StatelessWidget {
  const SettingsHairlineDivider({super.key, this.indent = 0, this.endIndent = 0});

  final double indent;
  final double endIndent;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: indent,
      endIndent: endIndent,
      color: tokens.borderColor.withValues(alpha: 0.4),
    );
  }
}

/// Compact single-row pill segmented bar (4-way short-audio filter, etc.).
class SettingsSegmentedBar<T> extends StatelessWidget {
  const SettingsSegmentedBar({
    super.key,
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  final T selected;
  final List<(T, String, Key?)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(
          color: tokens.borderColor.withValues(alpha: 0.55),
          width: 0.75,
        ),
      ),
      child: Row(
        children: [
          for (final (value, label, key) in options)
            Expanded(
              child: Semantics(
                button: true,
                selected: value == selected,
                child: InkWell(
                  key: key,
                  borderRadius: BorderRadius.circular(
                    (tokens.controlRadius - 3.0).clamp(2.0, 26.0),
                  ),
                  onTap: () => onSelected(value),
                  child: MotionSelectionSurface(
                    padding: const EdgeInsets.symmetric(
                      vertical: 9,
                      horizontal: 4,
                    ),
                    decoration: BoxDecoration(
                      color: value == selected
                          ? tokens.accentColor
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(
                        (tokens.controlRadius - 3.0).clamp(2.0, 26.0),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: value == selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontFeatures: kTabularFigures,
                        color: value == selected
                            ? tokens.onAccentColor
                            : tokens.subtextColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Tinted `34x34` icon badge used on the Settings Hub and sub-screen rows.
class SettingsIconBadge extends StatelessWidget {
  const SettingsIconBadge({super.key, required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(
          LirveloThemeTokens.of(context).controlRadius,
        ),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 18, color: color),
    );
  }
}

/// Categorized row for the main Settings hub and search results list.
class SettingsHubTile extends StatelessWidget {
  const SettingsHubTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 38,
              child: Icon(icon, size: 26, color: iconColor),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.textColor,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.subtextColor,
                      fontSize: 12.5,
                      fontFeatures: kTabularFigures,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: tokens.subtextColor,
            ),
          ],
        ),
      ),
    );
  }
}

/// Overflow-safe multi-choice segmented control built with wrapped [ChoiceChip]s.
class SettingsSegmentedTile<T> extends StatelessWidget {
  const SettingsSegmentedTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              style: TextStyle(color: tokens.subtextColor, fontSize: 12),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: options.map((opt) {
              final selected = opt.$1 == value;
              return ChoiceChip(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                chipAnimationStyle: LirveloMotionSpec.of(context).chipStyle,
                label: Text(opt.$2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(tokens.controlRadius),
                ),
                selected: selected,
                selectedColor: tokens.accentColor.withValues(alpha: 0.22),
                labelStyle: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? tokens.accentColor : tokens.textColor,
                ),
                side: BorderSide(
                  color: selected
                      ? tokens.accentColor
                      : tokens.borderColor.withValues(alpha: 0.7),
                ),
                onSelected: (_) => onChanged(opt.$1),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

/// Displays Lirvelo version, GPL-3.0 license badge, and open-source info
/// as a compact modal bottom sheet (Board 12-2).
Future<void> showAboutLirveloDialog(
  BuildContext context,
  AppStrings strings,
  LirveloThemeTokens tokens,
) {
  Future<void> openLink(String url) =>
      launchLirveloExternalUrlWithFeedback(context, strings, url);

  return showMotionBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: tokens.surfaceColor,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(tokens.radiusLg),
      ),
    ),
    builder: (sheetContext) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        key: const Key('about_lirvelo_dialog'),
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LirveloLogoMark(
              size: 52,
              tight: true,
              upperColor: tokens.textColor,
              lowerColor: tokens.accentColor,
            ),
            const SizedBox(height: 12),
            Text(
              'Lirvelo',
              style: tokens.displayStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                color: tokens.textColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              strings.aboutVersion,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                fontFeatures: kTabularFigures,
                color: tokens.accentColor,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              strings.aboutLicenseLabel,
              textAlign: TextAlign.center,
              style: tokens.bodyStyle(
                fontSize: 13,
                color: tokens.subtextColor,
              ),
            ),
            const SizedBox(height: 16),
            const SettingsHairlineDivider(),
            _AboutLinkRow(
              key: const Key('about_github_repo_tile'),
              icon: Icons.code_rounded,
              label: strings.aboutGithubRepo,
              tokens: tokens,
              onTap: () => openLink(kLirveloGithubRepoUrl),
            ),
            const SettingsHairlineDivider(),
            _AboutLinkRow(
              key: const Key('about_report_issue_tile'),
              icon: Icons.bug_report_outlined,
              label: strings.aboutReportIssue,
              tokens: tokens,
              onTap: () async {
                final diagnostics = await fetchDeviceDiagnostics();
                await openLink(
                  buildPreFilledBugReportUrl(
                    tokens: tokens,
                    androidVersion: diagnostics['androidVersion'],
                    deviceModel: diagnostics['deviceModel'],
                  ),
                );
              },
            ),
            const SettingsHairlineDivider(),
            _AboutLinkRow(
              key: const Key('about_github_sponsors_tile'),
              icon: ActionIcons.favoriteOff,
              label: strings.aboutGithubSponsors,
              tokens: tokens,
              onTap: () => openLink(kLirveloGithubSponsorsUrl),
            ),
            const SettingsHairlineDivider(),
            _AboutLinkRow(
              key: const Key('about_buy_me_a_coffee_tile'),
              icon: Icons.local_cafe_outlined,
              label: strings.aboutBuyMeACoffee,
              tokens: tokens,
              onTap: () => openLink(kLirveloBuyMeACoffeeUrl),
            ),
            const SettingsHairlineDivider(),
            _AboutLinkRow(
              key: const Key('about_licenses_tile'),
              icon: Icons.description_outlined,
              label: MaterialLocalizations.of(context).licensesPageTitle,
              tokens: tokens,
              onTap: () {
                showLicensePage(
                  context: context,
                  applicationName: 'Lirvelo',
                  applicationVersion: strings.aboutVersion,
                );
              },
            ),
            const SettingsHairlineDivider(),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(
                    color: tokens.borderColor.withValues(alpha: 0.8),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(tokens.buttonRadius),
                  ),
                ),
                onPressed: () => Navigator.of(sheetContext).pop(),
                child: Text(
                  strings.close,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: tokens.textColor,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _AboutLinkRow extends StatelessWidget {
  const _AboutLinkRow({
    super.key,
    required this.icon,
    required this.label,
    required this.tokens,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 18, color: tokens.accentColor),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.textColor,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.open_in_new_rounded,
              size: 16,
              color: tokens.subtextColor,
            ),
          ],
        ),
      ),
    );
  }
}
