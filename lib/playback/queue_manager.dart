import 'dart:math';

import 'package:lirvelo/src/rust/api/library.dart';

enum RepeatMode { off, all, one }

class QueueManager {
  QueueManager({
    List<Track>? tracks,
    int initialIndex = 0,
    bool isShuffleEnabled = false,
    RepeatMode repeatMode = RepeatMode.off,
    Random? random,
  }) : _random = random ?? Random(),
       _originalQueue = List<Track>.from(tracks ?? const []) {
    _isShuffleEnabled = isShuffleEnabled;
    _repeatMode = repeatMode;
    if (_originalQueue.isNotEmpty) {
      final safeIndex = initialIndex.clamp(0, _originalQueue.length - 1);
      if (_isShuffleEnabled) {
        _generateShuffledIndices(startingOriginalIndex: safeIndex);
        _currentIndex = 0;
      } else {
        _currentIndex = safeIndex;
      }
    } else {
      _currentIndex = 0;
    }
  }

  final Random _random;
  List<Track> _originalQueue;
  List<int> _shuffledIndices = [];
  int _currentIndex = 0;
  bool _isShuffleEnabled = false;
  RepeatMode _repeatMode = RepeatMode.off;
  int? _lastRandomStartTrackId;
  List<Track>? _originalSnapshot;
  List<Track>? _effectiveSnapshot;

  List<Track> get originalQueue =>
      _originalSnapshot ??= List.unmodifiable(_originalQueue);
  bool get isShuffleEnabled => _isShuffleEnabled;
  RepeatMode get repeatMode => _repeatMode;
  int get currentIndex => _currentIndex;
  int get length => _originalQueue.length;

  List<Track> get effectiveQueue {
    if (_originalQueue.isEmpty) return const [];
    if (_shuffledIndices.isEmpty) return originalQueue;
    return _effectiveSnapshot ??= List.unmodifiable(
      _shuffledIndices.map((i) => _originalQueue[i]),
    );
  }

  Track? get currentTrack {
    if (_currentIndex < 0 || _currentIndex >= length) {
      return null;
    }
    return _originalQueue[_shuffledIndices.isEmpty
        ? _currentIndex
        : _shuffledIndices[_currentIndex]];
  }

  void _invalidateQueueSnapshots() {
    _originalSnapshot = null;
    _effectiveSnapshot = null;
  }

  void setQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    bool? shuffle,
    bool pickRandomStart = false,
  }) {
    _invalidateQueueSnapshots();
    _originalQueue = List<Track>.from(tracks);
    if (shuffle != null) {
      _isShuffleEnabled = shuffle;
    }

    if (_originalQueue.isEmpty) {
      _currentIndex = 0;
      _shuffledIndices = [];
      return;
    }

    if (_isShuffleEnabled) {
      if (pickRandomStart) {
        _generateFullShuffledIndices();
      } else {
        final safeIndex = initialIndex.clamp(0, _originalQueue.length - 1);
        _generateShuffledIndices(startingOriginalIndex: safeIndex);
      }
      _currentIndex = 0;
    } else {
      final safeIndex = initialIndex.clamp(0, _originalQueue.length - 1);
      _currentIndex = safeIndex;
      _shuffledIndices = [];
    }
  }

  void setShuffleMode(bool enabled) {
    if (_isShuffleEnabled == enabled) return;
    if (_originalQueue.isEmpty) {
      _isShuffleEnabled = enabled;
      return;
    }

    final originalIndex = _shuffledIndices.isNotEmpty
        ? _shuffledIndices[_currentIndex]
        : _currentIndex;
    _isShuffleEnabled = enabled;
    _effectiveSnapshot = null;

    if (enabled) {
      _generateShuffledIndices(startingOriginalIndex: originalIndex);
      _currentIndex = 0;
    } else {
      _currentIndex = originalIndex;
      _shuffledIndices = [];
    }
  }

  List<int> _effectiveOrder() => _shuffledIndices.isNotEmpty
      ? List.of(_shuffledIndices)
      : List.generate(_originalQueue.length, (index) => index);

  /// Reorders queue occurrences while keeping the active slot pinned.
  Future<void> shuffleInPlace(
    bool enabled,
    Future<void> Function(int activeIndex, List<int> sourceOrder) reorder,
  ) async {
    if (_isShuffleEnabled == enabled) return;
    if (_originalQueue.isEmpty) {
      _isShuffleEnabled = enabled;
      return;
    }

    final order = _effectiveOrder();
    final active = order[_currentIndex];
    final desired = List.generate(_originalQueue.length, (index) => index)
      ..removeAt(active);
    if (enabled) desired.shuffle(_random);
    desired.insert(_currentIndex, active);

    final sourcePositions = List<int>.filled(order.length, 0);
    for (final (index, originalIndex) in order.indexed) {
      sourcePositions[originalIndex] = index;
    }
    await reorder(_currentIndex, [
      for (final originalIndex in desired) sourcePositions[originalIndex],
    ]);
    _effectiveSnapshot = null;
    _isShuffleEnabled = enabled;
    _shuffledIndices =
        enabled || desired.indexed.any((entry) => entry.$1 != entry.$2)
        ? desired
        : [];
  }

  void setRepeatMode(RepeatMode mode) {
    _repeatMode = mode;
  }

  int? getNextIndex({bool ignoreRepeatOne = false}) {
    if (length == 0) return null;

    if (_repeatMode == RepeatMode.one && !ignoreRepeatOne) {
      return _currentIndex;
    }

    if (_currentIndex + 1 < length) {
      return _currentIndex + 1;
    }

    if (_repeatMode == RepeatMode.all ||
        (_repeatMode == RepeatMode.one && ignoreRepeatOne)) {
      return 0;
    }

    return null;
  }

  int? next({bool ignoreRepeatOne = false}) {
    final idx = getNextIndex(ignoreRepeatOne: ignoreRepeatOne);
    if (idx != null) {
      _currentIndex = idx;
    }
    return idx;
  }

  int? getPreviousIndex({bool ignoreRepeatOne = false}) {
    if (length == 0) return null;

    if (_repeatMode == RepeatMode.one && !ignoreRepeatOne) {
      return _currentIndex;
    }

    if (_currentIndex - 1 >= 0) {
      return _currentIndex - 1;
    }

    if (_repeatMode == RepeatMode.all ||
        (_repeatMode == RepeatMode.one && ignoreRepeatOne)) {
      return length - 1;
    }

    return null;
  }

  int? previous({bool ignoreRepeatOne = false}) {
    final idx = getPreviousIndex(ignoreRepeatOne: ignoreRepeatOne);
    if (idx != null) {
      _currentIndex = idx;
    }
    return idx;
  }

  bool jumpToIndex(int index) {
    if (index < 0 || index >= length) {
      return false;
    }
    _currentIndex = index;
    return true;
  }

  void playNext(Track track) {
    if (_originalQueue.isEmpty) {
      setQueue([track], initialIndex: 0);
      return;
    }

    final insertEffectiveIdx = (_currentIndex + 1).clamp(0, length);

    _invalidateQueueSnapshots();
    if (_shuffledIndices.isEmpty) {
      _originalQueue.insert(insertEffectiveIdx, track);
    } else {
      final newOrigIdx = _originalQueue.length;
      _originalQueue.add(track);
      _shuffledIndices.insert(insertEffectiveIdx, newOrigIdx);
    }
  }

  void addToQueue(Track track) {
    if (_originalQueue.isEmpty) {
      setQueue([track], initialIndex: 0);
      return;
    }

    _invalidateQueueSnapshots();
    if (_shuffledIndices.isEmpty) {
      _originalQueue.add(track);
    } else {
      final newOrigIdx = _originalQueue.length;
      _originalQueue.add(track);
      _shuffledIndices.add(newOrigIdx);
    }
  }

  void addAllToQueue(List<Track> tracks) {
    for (final t in tracks) {
      addToQueue(t);
    }
  }

  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= length ||
        newIndex < 0 ||
        newIndex >= length ||
        oldIndex == newIndex) {
      return;
    }

    _effectiveSnapshot = null;
    if (_shuffledIndices.isEmpty) {
      _originalSnapshot = null;
      final item = _originalQueue.removeAt(oldIndex);
      _originalQueue.insert(newIndex, item);
    } else {
      final item = _shuffledIndices.removeAt(oldIndex);
      _shuffledIndices.insert(newIndex, item);
    }

    if (oldIndex == _currentIndex) {
      _currentIndex = newIndex;
    } else if (oldIndex < _currentIndex && newIndex >= _currentIndex) {
      _currentIndex -= 1;
    } else if (oldIndex > _currentIndex && newIndex <= _currentIndex) {
      _currentIndex += 1;
    }
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= length) return;

    _invalidateQueueSnapshots();
    if (_shuffledIndices.isEmpty) {
      _originalQueue.removeAt(index);
    } else {
      final origIdx = _shuffledIndices.removeAt(index);
      if (origIdx < _originalQueue.length) {
        _originalQueue.removeAt(origIdx);
        for (int i = 0; i < _shuffledIndices.length; i++) {
          if (_shuffledIndices[i] > origIdx) {
            _shuffledIndices[i] -= 1;
          }
        }
      }
    }

    if (_originalQueue.isEmpty) {
      _currentIndex = 0;
    } else if (index < _currentIndex) {
      _currentIndex -= 1;
    } else if (_currentIndex >= length) {
      _currentIndex = length - 1;
    }
  }

  void keepOnlyCurrent() {
    final cur = currentTrack;
    if (_originalQueue.length <= 1 || cur == null) return;
    _invalidateQueueSnapshots();
    _originalQueue
      ..clear()
      ..add(cur);
    _currentIndex = 0;
    if (_isShuffleEnabled) {
      _shuffledIndices = [0];
    } else {
      _shuffledIndices = [];
    }
  }

  void _generateShuffledIndices({required int startingOriginalIndex}) {
    final indices = List<int>.generate(_originalQueue.length, (i) => i);
    indices.remove(startingOriginalIndex);
    indices.shuffle(_random);
    _shuffledIndices = [startingOriginalIndex, ...indices];
  }

  void _generateFullShuffledIndices() {
    final len = _originalQueue.length;
    final indices = List<int>.generate(len, (i) => i);
    for (int i = len - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = indices[i];
      indices[i] = indices[j];
      indices[j] = tmp;
    }
    if (len > 1 &&
        _lastRandomStartTrackId != null &&
        _originalQueue[indices[0]].id.toInt() == _lastRandomStartTrackId) {
      final swapIdx = 1 + _random.nextInt(len - 1);
      final tmp = indices[0];
      indices[0] = indices[swapIdx];
      indices[swapIdx] = tmp;
    }
    if (len > 0) {
      _lastRandomStartTrackId = _originalQueue[indices[0]].id.toInt();
    }
    _shuffledIndices = indices;
  }

  /// Marks the restored queue as shuffled (preserving the saved track order)
  /// without re-randomizing or jumping away from the restored index.
  void restoreShuffledQueueState(bool shuffled) {
    _effectiveSnapshot = null;
    if (_originalQueue.isEmpty) {
      _isShuffleEnabled = shuffled;
      _shuffledIndices = [];
      return;
    }
    _isShuffleEnabled = shuffled;
    if (shuffled) {
      _shuffledIndices = List<int>.generate(_originalQueue.length, (i) => i);
    } else {
      _shuffledIndices = [];
    }
  }
}

/// Pure helper that selects up to [maxCount] fresh shuffled tracks from
/// [libraryTracks] when a queue reaches its end under `RepeatMode.off` +
/// `autoContinue == true`, avoiding [excludeTrackIds] whenever possible.
List<Track> selectAutoContinueTracks({
  required List<Track> libraryTracks,
  required Set<int> excludeTrackIds,
  int? lastPlayedTrackId,
  int maxCount = 25,
  Random? random,
}) {
  final valid = libraryTracks
      .where((t) => t.path.trim().isNotEmpty)
      .toList(growable: false);
  if (valid.isEmpty || maxCount <= 0) return const [];

  final rng = random ?? Random();
  List<Track> pool = valid
      .where((t) => !excludeTrackIds.contains(t.id.toInt()))
      .toList();

  if (pool.isEmpty && lastPlayedTrackId != null) {
    pool = valid.where((t) => t.id.toInt() != lastPlayedTrackId).toList();
  }
  if (pool.isEmpty) {
    pool = List<Track>.from(valid);
  }

  for (int i = pool.length - 1; i > 0; i--) {
    final j = rng.nextInt(i + 1);
    final tmp = pool[i];
    pool[i] = pool[j];
    pool[j] = tmp;
  }

  return pool.take(maxCount).toList(growable: false);
}
