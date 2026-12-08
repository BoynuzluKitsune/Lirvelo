import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sonea/core/app_logger.dart';
import 'package:sonea/l10n/app_strings.dart';
import 'package:sonea/theme/sonea_theme_tokens.dart';
import 'package:sonea/ui/components/sonea_logo_mark.dart';

const String kSoneaVersionFull = '1.2.1+4';
const String kSoneaGithubRepoUrl = 'https://github.com/BoynuzluKitsune/Sonea';
const String kSoneaGithubIssuesUrl =
    'https://github.com/BoynuzluKitsune/Sonea/issues/new/choose';
const String kSoneaGithubNewBugBaseUrl =
    'https://github.com/BoynuzluKitsune/Sonea/issues/new';
const String kSoneaGithubSponsorsUrl =
    'https://github.com/sponsors/BoynuzluKitsune';
const String kSoneaBuyMeACoffeeUrl = 'https://buymeacoffee.com/kitsunerei';

const MethodChannel _soneaLinkChannel = MethodChannel('com.sonea.app/library');

Future<Map<String, String>> fetchDeviceDiagnostics() async {
  try {
    final raw = await _soneaLinkChannel.invokeMapMethod<String, String>(
      'getDeviceDiagnostics',
    );
    if (raw != null) return raw;
  } catch (_) {
    // Ignored in tests or unsupported platforms.
  }
  return const {};
}

String buildPreFilledBugReportUrl({
  required SoneaThemeTokens tokens,
  String? androidVersion,
  String? deviceModel,
  List<String>? recentErrors,
}) {
  final modeLabel = tokens.themeMode.name;
  final themeSummary = '${tokens.packId} ($modeLabel)';
  final errors = recentErrors ?? AppLogger.recentDiagnosticErrors(maxEntries: 5);
  final diagLines = errors.isEmpty
      ? '- None'
      : errors.map((e) => '- ${AppLogger.sanitizeDiagnosticLine(e)}').join('\n');

  final rawBody = '''
**Description**
What went wrong?

**Steps to reproduce**
1. 
2. 

**Expected behavior**
What should have happened?

**Environment**
- Sonea version: $kSoneaVersionFull
- Android version: ${androidVersion?.isNotEmpty == true ? androidVersion : 'Unknown'}
- Device model: ${deviceModel?.isNotEmpty == true ? deviceModel : 'Unknown'}
- Theme: $themeSummary

**Recent diagnostics (privacy-safe)**
$diagLines
''';
  final body = rawBody.length > 1500 ? rawBody.substring(0, 1500) : rawBody;
  return Uri.parse(kSoneaGithubNewBugBaseUrl)
      .replace(
        queryParameters: <String, String>{
          'template': 'bug_report.md',
          'body': body,
        },
      )
      .toString();
}

Future<bool> openSoneaExternalUrl(String url) async {
  try {
    final result = await _soneaLinkChannel.invokeMethod<bool>(
      'openExternalUrl',
      {'url': url},
    );
    return result == true;
  } catch (_) {
    return false;
  }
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
    final tokens = SoneaThemeTokens.of(context);
    return Scaffold(
      backgroundColor: tokens.backgroundColor,
      appBar: AppBar(
        backgroundColor: tokens.backgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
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

/// Compact section header displayed above grouped [SettingsGroupCard]s.
class SettingsGroupHeader extends StatelessWidget {
  const SettingsGroupHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = SoneaThemeTokens.of(context);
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
    final tokens = SoneaThemeTokens.of(context);
    return Material(
      color: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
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
    final tokens = SoneaThemeTokens.of(context);
    return Divider(
      height: 1,
      indent: 16,
      endIndent: 16,
      color: tokens.borderColor.withValues(alpha: 0.45),
    );
  }
}

/// Tinted `34x34` icon badge used on the Settings Hub and sub-screen rows.
class SettingsIconBadge extends StatelessWidget {
  const SettingsIconBadge({
    super.key,
    required this.icon,
    required this.color,
  });

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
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
    final tokens = SoneaThemeTokens.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            SettingsIconBadge(icon: icon, color: iconColor),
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
                      fontSize: 14.5,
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
                      fontSize: 12,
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
    final tokens = SoneaThemeTokens.of(context);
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
              style: TextStyle(
                color: tokens.subtextColor,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: options.map((opt) {
              final selected = opt.$1 == value;
              return ChoiceChip(
                label: Text(opt.$2),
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

/// Displays Sonea version, GPL-3.0 license badge, and open-source info dialog.
Future<void> showAboutSoneaDialog(
  BuildContext context,
  AppStrings strings,
  SoneaThemeTokens tokens,
) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const Key('about_sonea_dialog'),
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        side: BorderSide(
          color: tokens.borderColor.withValues(alpha: 0.75),
          width: 0.75,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SoneaLogoMark(
              size: 52,
              tight: true,
              upperColor: tokens.textColor,
              lowerColor: tokens.accentColor,
            ),
            const SizedBox(height: 12),
            Text(
              'Sonea',
              style: tokens.displayStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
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
            const SizedBox(height: 12),
            Text(
              strings.aboutDescription,
              textAlign: TextAlign.center,
              style: tokens.bodyStyle(
                fontSize: 13.5,
                color: tokens.textColor,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: tokens.accentColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(tokens.radiusPill),
              ),
              child: Text(
                strings.aboutLicenseLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.accentColor,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              strings.aboutOpenSourceBody,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.45,
                color: tokens.subtextColor,
              ),
            ),
            const SizedBox(height: 14),
            Material(
              color: tokens.elevatedSurfaceColor.withValues(alpha: 0.55),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                side: BorderSide(
                  color: tokens.borderColor.withValues(alpha: 0.6),
                  width: 0.75,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _AboutLinkRow(
                    key: const Key('about_report_issue_tile'),
                    icon: Icons.bug_report_outlined,
                    label: strings.aboutReportIssue,
                    tokens: tokens,
                    onTap: () async {
                      final diag = await fetchDeviceDiagnostics();
                      final url = buildPreFilledBugReportUrl(
                        tokens: tokens,
                        androidVersion: diag['androidVersion'],
                        deviceModel: diag['deviceModel'],
                      );
                      final opened = await openSoneaExternalUrl(url);
                      if (!opened && context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(strings.openLinkFailed)),
                        );
                      }
                    },
                  ),
                  const SettingsDivider(),
                  _AboutLinkRow(
                    key: const Key('about_github_repo_tile'),
                    icon: Icons.code_rounded,
                    label: strings.aboutGithubRepo,
                    tokens: tokens,
                    onTap: () async {
                      final opened =
                          await openSoneaExternalUrl(kSoneaGithubRepoUrl);
                      if (!opened && context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(strings.openLinkFailed)),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              strings.aboutSupportHeader.toUpperCase(),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
                color: tokens.subtextColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              strings.aboutSupportSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: tokens.subtextColor,
              ),
            ),
            const SizedBox(height: 8),
            Material(
              color: tokens.elevatedSurfaceColor.withValues(alpha: 0.55),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                side: BorderSide(
                  color: tokens.borderColor.withValues(alpha: 0.6),
                  width: 0.75,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _AboutLinkRow(
                    key: const Key('about_github_sponsors_tile'),
                    icon: Icons.favorite_outline_rounded,
                    label: strings.aboutGithubSponsors,
                    tokens: tokens,
                    onTap: () async {
                      final opened =
                          await openSoneaExternalUrl(kSoneaGithubSponsorsUrl);
                      if (!opened && context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(strings.openLinkFailed)),
                        );
                      }
                    },
                  ),
                  const SettingsDivider(),
                  _AboutLinkRow(
                    key: const Key('about_buy_me_a_coffee_tile'),
                    icon: Icons.local_cafe_outlined,
                    label: strings.aboutBuyMeACoffee,
                    tokens: tokens,
                    onTap: () async {
                      final opened =
                          await openSoneaExternalUrl(kSoneaBuyMeACoffeeUrl);
                      if (!opened && context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(strings.openLinkFailed)),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(strings.close),
        ),
      ],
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
  final SoneaThemeTokens tokens;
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
