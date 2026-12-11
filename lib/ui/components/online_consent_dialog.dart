import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';

Future<bool>? _pendingConsent;

Future<bool> requestOnlineConsent(BuildContext context, AppStrings strings) {
  if (onlineConsent.value) return Future.value(true);
  return _pendingConsent ??= _ask(context, strings).whenComplete(() {
    _pendingConsent = null;
  });
}

Future<bool> _ask(BuildContext context, AppStrings strings) async {
  final granted = await showMotionDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(strings.onlineConsentTitle),
      content: Text(strings.onlineConsentDescription),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(strings.onlineConsentAllow),
        ),
      ],
    ),
  );
  if (granted == true) await updateOnlineConsent(true);
  return onlineConsent.value;
}
