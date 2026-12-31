import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Playback state owns the icon. This widget owns only the tactile feedback.
class PlaybackMotion extends StatefulWidget {
  const PlaybackMotion({super.key, required this.child, this.favorite});

  final Widget child;
  final bool? favorite;

  @override
  State<PlaybackMotion> createState() => _PlaybackMotionState();
}

class _PlaybackMotionState extends State<PlaybackMotion>
    with SingleTickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(
    vsync: this,
    value: 1,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  late LirveloMotionSpec _motion;
  int _generation = 0;
  int? _pointer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = LirveloMotionSpec.of(context);
    if (!_motion.spatialMotionEnabled) {
      _generation++;
      _scale.value = 1;
    }
  }

  @override
  void didUpdateWidget(PlaybackMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.favorite != null &&
        oldWidget.favorite != widget.favorite &&
        _motion.springControl != null) {
      final generation = ++_generation;
      _scale
          .animateTo(
            1.14,
            duration: _motion.durationFast,
            curve: LirveloMotionSpec.curveEnter,
          )
          .then((_) {
            if (mounted && generation == _generation) _release();
          });
    }
  }

  void _release() {
    final spring = _motion.springControl;
    if (spring == null) return;
    _scale.animateWith(SpringSimulation(spring, _scale.value, 1, 0)).then((_) {
      if (mounted) _scale.value = 1;
    });
  }

  void _up(PointerEvent event) {
    if (_pointer != event.pointer) return;
    _pointer = null;
    _release();
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (event) {
        if (widget.favorite != null ||
            _motion.springControl == null ||
            _pointer != null) {
          return;
        }
        _pointer = event.pointer;
        _scale.animateTo(
          .94,
          duration: _motion.press,
          curve: LirveloMotionSpec.curveEnter,
        );
      },
      onPointerUp: _up,
      onPointerCancel: _up,
      child: AnimatedBuilder(
        animation: _scale,
        child: widget.child,
        builder: (_, child) =>
            Transform.scale(scale: _scale.value.clamp(.94, 1.14), child: child),
      ),
    );
  }
}

class PlayPauseIcon extends StatelessWidget {
  const PlayPauseIcon({super.key, required this.playing, required this.color});
  final bool playing;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    final icon = Icon(
      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      key: ValueKey(playing),
      color: color,
    );
    return AnimatedSwitcher(
      duration: motion.playPause,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.center,
        children: [
          if (previous.isNotEmpty) ExcludeSemantics(child: previous.last),
          ?current,
        ],
      ),
      child: icon,
    );
  }
}
