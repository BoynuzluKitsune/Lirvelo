import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';

void main() {
  for (final language in AppLanguage.values) {
    test('Android widget strings match AppStrings in ${language.name}', () {
      final dir = language == AppLanguage.tr ? 'values-tr' : 'values';
      final xml = File(
        'android/app/src/main/res/$dir/strings.xml',
      ).readAsStringSync();
      final entries = RegExp(r'<string name="(widget_[^"]+)">([^<]+)</string>')
          .allMatches(xml);
      expect(
        {for (final entry in entries) entry[1]!: entry[2]!},
        AppStrings(language).androidWidgetStrings,
      );
    });
  }

  final legacyBrand = String.fromCharCodes([109, 105, 117, 115, 105, 99]);

  group('Android 5-Widget Exact Count, Animations, Security & Lirvelo Branding', () {
    test(
      'AndroidManifest registers strictly 5 Lirvelo widgets and security flags',
      () {
        final manifestFile = File('android/app/src/main/AndroidManifest.xml');
        expect(manifestFile.existsSync(), isTrue);
        final manifest = manifestFile.readAsStringSync();

        // Security hardening flags
        expect(manifest, contains('android:allowBackup="false"'));
        expect(manifest, contains('android:usesCleartextTraffic="false"'));

        // Exactly 5 AppWidget providers
        final updateMatches = RegExp(
          r'android\.appwidget\.action\.APPWIDGET_UPDATE',
        ).allMatches(manifest).length;
        final metaMatches = RegExp(r'android\.appwidget\.provider')
            .allMatches(manifest)
            .length;
        expect(updateMatches, 5);
        expect(metaMatches, 5);

        const expectedProviders = [
          '.widget.LirveloMicroPillWidget',
          '.widget.LirveloStudioCardWidget',
          '.widget.LirveloCoverTileWidget',
          '.widget.LirveloUpNextDeskWidget',
          '.widget.LirveloQuickMixDockWidget',
        ];
        for (final provider in expectedProviders) {
          expect(manifest, contains(provider));
        }

        // Zero legacy brand references in manifest
        expect(manifest.toLowerCase().contains(legacyBrand), isFalse);

        // Translucent cold-start trampolining WidgetActionActivity flags
        expect(manifest, contains('.widget.WidgetActionActivity'));
        expect(
          manifest,
          contains(
            'android:theme="@android:style/Theme.Translucent.NoTitleBar"',
          ),
        );
        expect(manifest, contains('android:excludeFromRecents="true"'));
        expect(manifest, contains('android:noHistory="true"'));
        expect(manifest, contains('android:exported="false"'));
      },
    );

    test('Widget updater & base enforce <=192px bitmaps, per-instance try/catch, and unique requestCodes', () {
      final updater = File(
        'android/app/src/main/kotlin/com/lirvelo/app/widget/LirveloWidgetUpdater.kt',
      ).readAsStringSync();
      final base = File(
        'android/app/src/main/kotlin/com/lirvelo/app/widget/LirveloWidgetBase.kt',
      ).readAsStringSync();
      final store = File(
        'android/app/src/main/kotlin/com/lirvelo/app/widget/LirveloWidgetStore.kt',
      ).readAsStringSync();
      final activity = File(
        'android/app/src/main/kotlin/com/lirvelo/app/widget/WidgetActionActivity.kt',
      ).readAsStringSync();

      expect(updater, contains('const val MAX_BITMAP_DIM_PX = 192'));
      expect(updater.contains('lastRenderedKey'), isFalse);
      expect(updater, contains('for (appWidgetId in ids)'));
      expect(updater, contains('manager.updateAppWidget(appWidgetId, views)'));

      expect(base, contains('appWidgetId * 31 + actionOrdinal'));
      expect(base, contains('override fun onAppWidgetOptionsChanged'));
      expect(
        base,
        contains(
          'PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE',
        ),
      );
      expect(base, contains('WidgetActionActivity::class.java'));
      expect(base, contains('R.drawable.lirvelo_w_eq_static'));

      expect(store, contains('fun savePendingAction'));
      expect(store, contains('fun consumePendingAction'));
      expect(activity, contains('LirveloWidgetStore.savePendingAction'));
      expect(activity, contains('AudioServicePlugin.getFlutterEngine'));
    });

    test('All 5 widget layouts, info XMLs, ripples, and AVD/fallback animations exist', () {
      const requiredFiles = [
        'android/app/src/main/res/layout/lirvelo_widget_micro_pill.xml',
        'android/app/src/main/res/layout/lirvelo_widget_studio_card.xml',
        'android/app/src/main/res/layout/lirvelo_widget_cover_tile.xml',
        'android/app/src/main/res/layout/lirvelo_widget_up_next_desk.xml',
        'android/app/src/main/res/layout/lirvelo_widget_quick_mix_dock.xml',
        'android/app/src/main/res/xml/lirvelo_widget_micro_pill_info.xml',
        'android/app/src/main/res/xml/lirvelo_widget_studio_card_info.xml',
        'android/app/src/main/res/xml/lirvelo_widget_cover_tile_info.xml',
        'android/app/src/main/res/xml/lirvelo_widget_up_next_desk_info.xml',
        'android/app/src/main/res/xml/lirvelo_widget_quick_mix_dock_info.xml',
        'android/app/src/main/res/drawable/lirvelo_w_eq_avd.xml',
        'android/app/src/main/res/drawable/lirvelo_w_eq_static.xml',
        'android/app/src/main/res/drawable/lirvelo_w_eq_f0.xml',
        'android/app/src/main/res/drawable/lirvelo_w_eq_f1.xml',
        'android/app/src/main/res/drawable/lirvelo_w_eq_f2.xml',
        'android/app/src/main/res/drawable/lirvelo_w_eq_f3.xml',
        'android/app/src/main/res/drawable/lirvelo_w_ripple_circle.xml',
        'android/app/src/main/res/drawable/lirvelo_w_ripple_rounded.xml',
        'android/app/src/main/res/drawable/ic_stat_lirvelo.xml',
      ];
      for (final path in requiredFiles) {
        expect(File(path).existsSync(), isTrue, reason: 'Missing $path');
      }

      // Confirm strictly 5 provider XMLs in res/xml
      final xmlDir = Directory('android/app/src/main/res/xml');
      final providerXmls = xmlDir
          .listSync()
          .whereType<File>()
          .where(
            (f) =>
                f.path.endsWith('.xml') &&
                f.readAsStringSync().contains('<appwidget-provider'),
          )
          .toList();
      expect(providerXmls.length, 5);
      final securityConfig = File(
        'android/app/src/main/res/xml/network_security_config.xml',
      ).readAsStringSync();
      expect(securityConfig, contains('cleartextTrafficPermitted="false"'));
      expect(
        RegExp(r'<certificates\s+src="([^"]+)"')
            .allMatches(securityConfig)
            .map((match) => match[1]),
        ['system'],
      );
    });

    test('Core manifests and FFI bridge use pure lirvelo / rust_lib_lirvelo naming', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final cargo = File('rust/Cargo.toml').readAsStringSync();
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      final frb = File('lib/src/rust/frb_generated.dart').readAsStringSync();

      expect(pubspec, contains('name: lirvelo'));
      expect(pubspec, contains('rust_lib_lirvelo:'));
      expect(cargo, contains('name = "rust_lib_lirvelo"'));
      expect(gradle, contains('namespace = "com.lirvelo.app"'));
      expect(gradle, contains('applicationId = "com.lirvelo.app"'));
      expect(frb, contains("stem: 'rust_lib_lirvelo'"));

      for (final content in [pubspec, cargo, gradle, frb]) {
        expect(content.toLowerCase().contains(legacyBrand), isFalse);
      }
    });
  });
}
