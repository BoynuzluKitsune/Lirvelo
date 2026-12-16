import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

class ToastAction {
  const ToastAction({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;
}

class ToastMessage {
  const ToastMessage({required this.content, this.action});

  final Widget content;
  final ToastAction? action;
}

class LirveloToast extends StatefulWidget {
  LirveloToast({required this.child}) : super(key: _key);

  static final _key = GlobalKey<_LirveloToastState>();

  static void show(ToastMessage message) => _key.currentState?._show(message);

  final Widget child;

  @override
  State<LirveloToast> createState() => _LirveloToastState();
}

class _LirveloToastState extends State<LirveloToast>
    with SingleTickerProviderStateMixin {
  late final _opacity = AnimationController(
    vsync: this,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  static const _lifetime = Duration(milliseconds: 1900);
  Timer? _exitTimer;
  final _portal = OverlayPortalController();
  late final _entry = OverlayEntry(
    builder: (_) => OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _buildToast,
      child: widget.child,
    ),
  );
  ToastMessage? _message;
  Timer? _timer;

  void _show(ToastMessage message) {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyShow(message);
      });
      return;
    }
    _applyShow(message);
  }

  void _applyShow(ToastMessage message) {
    _timer?.cancel();
    _message = message;
    _exitTimer?.cancel();
    _entry.markNeedsBuild();
    _portal.show();
    final motion = LirveloMotionSpec.of(context);
    _opacity.animateTo(
      1,
      duration: motion.controlFade,
      curve: LirveloMotionSpec.curveEnter,
    );
    if (motion.fastFade > Duration.zero) {
      _exitTimer = Timer(_lifetime - motion.fastFade, () {
        if (!mounted) return;
        _opacity.animateBack(
          0,
          duration: motion.fastFade,
          curve: LirveloMotionSpec.curveExit,
        );
      });
    }
    _timer = Timer(_lifetime, () {
      if (mounted) _portal.hide();
    });
  }

  Widget _buildToast(BuildContext context) {
    final message = _message!;
    final colors = Theme.of(context).colorScheme;
    final tokens = LirveloThemeTokens.of(context);
    return Positioned(
      left: 16,
      right: 16,
      bottom: MediaQuery.paddingOf(context).bottom + 146,
      child: FadeTransition(
        opacity: _opacity,
        child: Center(
          child: Semantics(
            liveRegion: true,
            child: Material(
              color: colors.inverseSurface,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: DefaultTextStyle(
                  style: TextStyle(color: colors.onInverseSurface),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: message.content),
                      if (message.action case final action?)
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.inversePrimary,
                          ),
                          onPressed: () {
                            _timer?.cancel();
                            _exitTimer?.cancel();
                            _portal.hide();
                            action.onPressed();
                          },
                          child: Text(action.label),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant LirveloToast oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.markNeedsBuild();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _exitTimer?.cancel();
    _opacity.dispose();
    _entry.remove();
    _entry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}
