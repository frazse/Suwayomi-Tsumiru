// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../../../utils/desktop/gamescope_viewport.dart';
import '../../../../../utils/platform/platform_runtime.dart';
import '../../../domain/manga/manga_model.dart';
import '../crop/border_crop.dart';
import 'gamescope_companion.dart';
import 'panel_detector.dart';

const MethodChannel _dualScreenChannel = MethodChannel('tsumiru/dual_screen');

class DualScreenCallbacks {
  const DualScreenCallbacks({
    this.onWebtoonGesture,
    this.onPanelTapped,
    this.onNext,
    this.onPrevious,
    this.onToggleGuided,
    this.onAvailabilityChanged,
    this.onOpenChapter,
    this.onOpenRandomManga,
    this.onOpenManga,
    this.onTriggerLibraryUpdate,
    this.onToggleDownloads,
    this.onOpenDownloads,
    this.onDetailsFilterChanged,
    this.onDetailsToggleSort,
    this.onDetailsChapterAction,
  });

  final void Function(String phase, double value)? onWebtoonGesture;
  final ValueChanged<int>? onPanelTapped;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;
  final VoidCallback? onToggleGuided;
  final ValueChanged<bool>? onAvailabilityChanged;
  final void Function(int mangaId, int chapterId)? onOpenChapter;
  final VoidCallback? onOpenRandomManga;
  final ValueChanged<int>? onOpenManga;
  final VoidCallback? onTriggerLibraryUpdate;
  final VoidCallback? onToggleDownloads;
  final VoidCallback? onOpenDownloads;
  final ValueChanged<String>? onDetailsFilterChanged;
  final VoidCallback? onDetailsToggleSort;
  final void Function(int mangaId, String action, List<int> chapterIds)?
  onDetailsChapterAction;
}

class DualScreenSpotlightItem {
  const DualScreenSpotlightItem({
    required this.mangaId,
    required this.title,
    required this.subtitle,
    required this.genres,
    required this.description,
    this.coverPath,
    this.resumeChapterId,
    required this.resumeLabel,
    required this.isHighlighted,
  });

  final int mangaId;
  final String title;
  final String subtitle;
  final List<String> genres;
  final String description;
  final String? coverPath;
  final int? resumeChapterId;
  final String resumeLabel;
  final bool isHighlighted;

  Map<String, Object?> toMap() => {
    'mangaId': mangaId,
    'title': title,
    'subtitle': subtitle,
    'genres': genres,
    'description': description,
    'coverPath': coverPath,
    'resumeChapterId': resumeChapterId,
    'resumeLabel': resumeLabel,
    'isHighlighted': isHighlighted,
  };
}

class DualScreenFreshUpdateItem {
  const DualScreenFreshUpdateItem({
    required this.mangaId,
    required this.chapterId,
    required this.mangaTitle,
    required this.unreadCount,
    required this.updatedLabel,
    this.coverPath,
  });

  final int mangaId;
  final int? chapterId;
  final String mangaTitle;
  final int unreadCount;
  final String updatedLabel;
  final String? coverPath;

  Map<String, Object?> toMap() => {
    'mangaId': mangaId,
    'chapterId': chapterId,
    'mangaTitle': mangaTitle,
    'unreadCount': unreadCount,
    'updatedLabel': updatedLabel,
    'coverPath': coverPath,
  };
}

class DualScreenRecentItem {
  const DualScreenRecentItem({
    required this.mangaId,
    required this.chapterId,
    required this.mangaTitle,
    required this.chapterName,
    required this.progressLabel,
    this.unreadCount = 0,
    this.progressFraction = 0.0,
    this.coverPath,
  });

  final int mangaId;
  final int chapterId;
  final String mangaTitle;
  final String chapterName;
  final String progressLabel;
  final int unreadCount;
  final double progressFraction;
  final String? coverPath;

  Map<String, Object?> toMap() => {
    'mangaId': mangaId,
    'chapterId': chapterId,
    'mangaTitle': mangaTitle,
    'chapterName': chapterName,
    'progressLabel': progressLabel,
    'unreadCount': unreadCount,
    'progressFraction': progressFraction,
    'coverPath': coverPath,
  };
}

class DualScreenDownloadSummary {
  const DualScreenDownloadSummary({
    required this.isRunning,
    required this.currentMangaTitle,
    required this.currentChapterName,
    required this.chapterProgress,
    required this.overallProgress,
    required this.completedCount,
    required this.totalCount,
    required this.remainingCount,
  });

  final bool isRunning;
  final String currentMangaTitle;
  final String currentChapterName;
  final double chapterProgress;
  final double overallProgress;
  final int completedCount;
  final int totalCount;
  final int remainingCount;

  Map<String, Object?> toMap() => {
    'isRunning': isRunning,
    'currentMangaTitle': currentMangaTitle,
    'currentChapterName': currentChapterName,
    'chapterProgress': chapterProgress,
    'overallProgress': overallProgress,
    'completedCount': completedCount,
    'totalCount': totalCount,
    'remainingCount': remainingCount,
  };
}

/// Tracks completed chapters within an active download batch so overall
/// progress stays smooth even though Suwayomi removes finished items from the
/// queue map. Resets automatically when the queue empties.
class DownloadBatchTracker {
  Set<int> _previousIds = const {};
  int _completedCount = 0;

  ({int completed, int total, double overallProgress}) update({
    required Set<int> currentIds,
    required double currentChapterProgress,
  }) {
    if (currentIds.isEmpty) {
      _previousIds = const {};
      _completedCount = 0;
      return (completed: 0, total: 0, overallProgress: 0.0);
    }
    if (_previousIds.isNotEmpty) {
      for (final oldId in _previousIds) {
        if (!currentIds.contains(oldId)) {
          _completedCount++;
        }
      }
    }
    _previousIds = Set<int>.of(currentIds);
    final total = _completedCount + currentIds.length;
    final clampedChapter = currentChapterProgress.clamp(0.0, 1.0);
    final overall = total > 0
        ? ((_completedCount + clampedChapter) / total).clamp(0.0, 1.0)
        : 0.0;
    return (completed: _completedCount, total: total, overallProgress: overall);
  }
}

class DualScreenChapterEntry {
  const DualScreenChapterEntry({
    required this.id,
    required this.name,
    this.scanlator,
    this.releaseDate,
    required this.isRead,
    required this.isBookmarked,
    required this.isDownloaded,
    this.isOnDevice = false,
    required this.lastPageRead,
    required this.pageCount,
    required this.isCurrent,
  });

  final int id;
  final String name;
  final String? scanlator;
  final String? releaseDate;
  final bool isRead;
  final bool isBookmarked;
  final bool isDownloaded;
  final bool isOnDevice;
  final int lastPageRead;
  final int pageCount;
  final bool isCurrent;

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'scanlator': scanlator,
    'releaseDate': releaseDate,
    'isRead': isRead,
    'isBookmarked': isBookmarked,
    'isDownloaded': isDownloaded,
    'isOnDevice': isOnDevice,
    'lastPageRead': lastPageRead,
    'pageCount': pageCount,
    'isCurrent': isCurrent,
  };
}

class DualScreenCatchUpContext {
  const DualScreenCatchUpContext({
    required this.summaryLabel,
    required this.statusLabel,
    required this.lastReadLabel,
    required this.latestDropLabel,
    required this.authorLabel,
    required this.categoryNames,
    required this.allGenres,
    required this.fullDescription,
    required this.chaptersLoading,
    required this.chapters,
    required this.newChapterIds,
  });

  final String summaryLabel;
  final String statusLabel;
  final String lastReadLabel;
  final String latestDropLabel;
  final String authorLabel;
  final List<String> categoryNames;
  final List<String> allGenres;
  final String fullDescription;
  final bool chaptersLoading;
  final List<DualScreenChapterEntry> chapters;
  final List<int> newChapterIds;

  Map<String, Object?> toMap() => {
    'summaryLabel': summaryLabel,
    'statusLabel': statusLabel,
    'lastReadLabel': lastReadLabel,
    'latestDropLabel': latestDropLabel,
    'authorLabel': authorLabel,
    'categoryNames': categoryNames,
    'allGenres': allGenres,
    'fullDescription': fullDescription,
    'chaptersLoading': chaptersLoading,
    'chapters': [for (final c in chapters) c.toMap()],
    'newChapterIds': newChapterIds,
  };
}

/// Manages communication with the secondary display (`android.app.Presentation`)
/// on dual-screen Android devices such as the AYN Thor.
class DualScreenService {
  DualScreenService._();

  static final DualScreenService instance = DualScreenService._();

  /// Tracks whether the secondary display Presentation is currently active and shown.
  final ValueNotifier<bool> activePresentation = ValueNotifier<bool>(false);

  /// Tracks the manga tile most recently focused via controller/keyboard on the top screen.
  final ValueNotifier<MangaDto?> focusedManga = ValueNotifier<MangaDto?>(null);

  /// Tracks whether the Updates screen currently has its Catch-up sub-tab selected.
  final ValueNotifier<bool> updatesCatchUpSelected = ValueNotifier<bool>(false);

  final ValueNotifier<MangaDto?> catchUpFocusedManga = ValueNotifier(null);

  void setUpdatesCatchUpSelected(bool selected) {
    if (updatesCatchUpSelected.value == selected) return;
    if (!selected) catchUpFocusedManga.value = null;
    updatesCatchUpSelected.value = selected;
  }

  void reportCatchUpFocusedManga(MangaDto? manga) {
    if (catchUpFocusedManga.value != manga) {
      catchUpFocusedManga.value = manga;
    }
    reportFocusedManga(manga);
  }

  void reportFocusedManga(MangaDto? manga) {
    if (focusedManga.value?.id == manga?.id &&
        focusedManga.value?.user.unreadCount == manga?.user.unreadCount) {
      return;
    }
    focusedManga.value = manga;
  }

  late final GamescopeCompanion? _gamescope =
      isLinuxDualScreenRuntime && hasArmadaGamescopeSession
      ? GamescopeCompanion((call) => unawaited(_handleMethodCall(call)))
      : null;

  Future<T?> _invoke<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final gamescope = _gamescope;
    if (gamescope == null) {
      return _dualScreenChannel.invokeMethod<T>(method, arguments);
    }
    switch (method) {
      case 'isAvailable':
        return gamescope.available as T;
      case 'activate':
        return await gamescope.activate() as T;
      case 'deactivate':
        await gamescope.deactivate();
      default:
        gamescope.update(MethodCall(method, arguments));
    }
    return null;
  }

  final List<DualScreenCallbacks> _callbackStack = [];
  bool _handlerInstalled = false;
  int _activeReaders = 0;
  int _activeWebtoonReaders = 0;
  int _activeDetails = 0;
  Map<String, Object?>? _deferredLibraryPayload;
  Map<String, Object?>? _deferredDetailsPayload;

  bool get isSupported =>
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ||
      isLinuxDualScreenRuntime;

  void attachCallbacks(DualScreenCallbacks callbacks) {
    _callbackStack.remove(callbacks);
    _callbackStack.add(callbacks);
    if (!isSupported || _handlerInstalled) return;
    _handlerInstalled = true;
    _dualScreenChannel.setMethodCallHandler(_handleMethodCall);
  }

  void detachCallbacks(DualScreenCallbacks callbacks) {
    _callbackStack.remove(callbacks);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (_callbackStack.isEmpty) return null;
    switch (call.method) {
      case 'onWebtoonGesture':
        final args = call.arguments;
        if (args is Map && args['phase'] is String && args['value'] is num) {
          final value = (args['value'] as num).toDouble();
          if (!value.isFinite) return null;
          for (final callbacks in _callbackStack.reversed) {
            final handler = callbacks.onWebtoonGesture;
            if (handler == null) continue;
            handler(args['phase'] as String, value);
            break;
          }
        }
      case 'onPanelTapped':
        final args = call.arguments;
        if (args is Map) {
          final index = args['panelIndex'];
          if (index is int) {
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onPanelTapped;
              if (fn != null) {
                fn(index);
                break;
              }
            }
          }
        }
      case 'onNavigate':
        final args = call.arguments;
        if (args is Map) {
          final dir = args['direction'];
          if (dir == 'next') {
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onNext;
              if (fn != null) {
                fn();
                break;
              }
            }
          } else if (dir == 'previous') {
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onPrevious;
              if (fn != null) {
                fn();
                break;
              }
            }
          }
        }
      case 'onToggleGuided':
        for (var i = _callbackStack.length - 1; i >= 0; i--) {
          final fn = _callbackStack[i].onToggleGuided;
          if (fn != null) {
            fn();
            break;
          }
        }
      case 'onOpenChapter':
        final args = call.arguments;
        if (args is Map) {
          final mangaId = args['mangaId'];
          final chapterId = args['chapterId'];
          if (mangaId is int && chapterId is int) {
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onOpenChapter;
              if (fn != null) {
                fn(mangaId, chapterId);
                break;
              }
            }
          }
        }
      case 'onOpenRandomManga':
        for (var i = _callbackStack.length - 1; i >= 0; i--) {
          final fn = _callbackStack[i].onOpenRandomManga;
          if (fn != null) {
            fn();
            break;
          }
        }
      case 'onOpenManga':
        final args = call.arguments;
        if (args is Map) {
          final mangaId = args['mangaId'];
          if (mangaId is int) {
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onOpenManga;
              if (fn != null) {
                fn(mangaId);
                break;
              }
            }
          }
        }
      case 'onTriggerLibraryUpdate':
        for (var i = _callbackStack.length - 1; i >= 0; i--) {
          final fn = _callbackStack[i].onTriggerLibraryUpdate;
          if (fn != null) {
            fn();
            break;
          }
        }
      case 'onToggleDownloads':
        for (var i = _callbackStack.length - 1; i >= 0; i--) {
          final fn = _callbackStack[i].onToggleDownloads;
          if (fn != null) {
            fn();
            break;
          }
        }
      case 'onOpenDownloads':
        for (var i = _callbackStack.length - 1; i >= 0; i--) {
          final fn = _callbackStack[i].onOpenDownloads;
          if (fn != null) {
            fn();
            break;
          }
        }
      case 'onDetailsFilterChanged':
        final args = call.arguments;
        if (args is Map) {
          final filterMode = args['filterMode'];
          if (filterMode is String) {
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onDetailsFilterChanged;
              if (fn != null) {
                fn(filterMode);
                break;
              }
            }
          }
        }
      case 'onDetailsToggleSort':
        for (var i = _callbackStack.length - 1; i >= 0; i--) {
          final fn = _callbackStack[i].onDetailsToggleSort;
          if (fn != null) {
            fn();
            break;
          }
        }
      case 'onDetailsChapterAction':
        final args = call.arguments;
        if (args is Map) {
          final mangaId = args['mangaId'];
          final action = args['action'];
          final rawIds = args['chapterIds'];
          if (mangaId is int && action is String && rawIds is List) {
            final ids = [
              for (final item in rawIds)
                if (item is int) item,
            ];
            for (var i = _callbackStack.length - 1; i >= 0; i--) {
              final fn = _callbackStack[i].onDetailsChapterAction;
              if (fn != null) {
                fn(mangaId, action, ids);
                break;
              }
            }
          }
        }
      case 'onDisplayAvailabilityChanged':
        final args = call.arguments;
        if (args is Map) {
          final available = args['available'];
          if (available is bool) {
            activePresentation.value = available;
            for (final cb in _callbackStack) {
              cb.onAvailabilityChanged?.call(available);
            }
          }
        }
    }
    return null;
  }

  Future<bool> isSecondaryDisplayAvailable() async {
    if (!isSupported) return false;
    try {
      final result = await _invoke<bool>('isAvailable');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> activate() async {
    if (!isSupported) return false;
    try {
      final result = await _invoke<bool>('activate');
      final shown = result ?? false;
      activePresentation.value = shown;
      return shown;
    } catch (_) {
      activePresentation.value = false;
      return false;
    }
  }

  Future<void> deactivate() async {
    if (!isSupported) return;
    activePresentation.value = false;
    try {
      await _invoke<void>('deactivate');
    } catch (_) {}
  }

  void enterReaderMode({bool webtoonSplit = false}) {
    _activeReaders++;
    if (webtoonSplit) _activeWebtoonReaders++;
    unawaited(setMode(webtoonSplit ? 'webtoonSplit' : 'reader'));
  }

  void exitReaderMode({bool webtoonSplit = false}) {
    if (_activeReaders > 0) _activeReaders--;
    if (webtoonSplit && _activeWebtoonReaders > 0) _activeWebtoonReaders--;
    final nextMode = _resolvedFallbackMode();
    if (nextMode == 'details' && _deferredDetailsPayload != null) {
      final payload = _deferredDetailsPayload!;
      _deferredDetailsPayload = null;
      unawaited(_sendDetailsPayload(payload, activateMode: true));
    } else if (nextMode == 'library' && _deferredLibraryPayload != null) {
      final payload = _deferredLibraryPayload!;
      _deferredLibraryPayload = null;
      unawaited(_sendLibraryPayload(payload, activateMode: true));
    } else {
      unawaited(setMode(nextMode));
    }
  }

  void enterDetailsMode() {
    _activeDetails++;
    if (_activeReaders == 0) {
      unawaited(setMode('details'));
    }
  }

  void exitDetailsMode() {
    if (_activeDetails > 0) _activeDetails--;
    if (_activeDetails == 0) {
      _deferredDetailsPayload = null;
    }
    final nextMode = _resolvedFallbackMode();
    if (nextMode == 'library' && _deferredLibraryPayload != null) {
      final payload = _deferredLibraryPayload!;
      _deferredLibraryPayload = null;
      unawaited(_sendLibraryPayload(payload, activateMode: true));
    } else {
      unawaited(setMode(nextMode));
    }
  }

  String _resolvedFallbackMode() {
    if (_activeWebtoonReaders > 0) return 'webtoonSplit';
    if (_activeReaders > 0) return 'reader';
    if (_activeDetails > 0) return 'details';
    return 'library';
  }

  Future<void> setMode(String mode) async {
    if (!isSupported) return;
    try {
      await _invoke<void>('setMode', {'mode': mode});
    } catch (_) {}
  }

  Future<void> _sendLibraryPayload(
    Map<String, Object?> payload, {
    required bool activateMode,
  }) async {
    if (!isSupported) return;
    try {
      await _invoke<void>('updateLibraryState', {
        ...payload,
        'activateMode': activateMode,
      });
    } catch (_) {}
  }

  Future<void> updateLibraryState({
    required int totalManga,
    required int readTodayCount,
    required bool isUpdating,
    required String updateProgressLabel,
    DualScreenSpotlightItem? spotlight,
    required List<DualScreenFreshUpdateItem> freshUpdates,
    required List<DualScreenRecentItem> recentItems,
    DualScreenDownloadSummary? downloadSummary,
    DualScreenCatchUpContext? catchUpContext,
    bool showGamepadPrompts = true,
    required int backgroundColorArgb,
    required int surfaceColorArgb,
    required int textColorArgb,
    required int accentColorArgb,
  }) async {
    if (!isSupported) return;
    final payload = <String, Object?>{
      'totalManga': totalManga,
      'readTodayCount': readTodayCount,
      'isUpdating': isUpdating,
      'updateProgressLabel': updateProgressLabel,
      'spotlight': spotlight?.toMap(),
      'freshUpdates': [for (final item in freshUpdates) item.toMap()],
      'recentItems': [for (final item in recentItems) item.toMap()],
      'downloadSummary': downloadSummary?.toMap(),
      'catchUpContext': catchUpContext?.toMap(),
      'showGamepadPrompts': showGamepadPrompts,
      'backgroundColor': backgroundColorArgb,
      'surfaceColor': surfaceColorArgb,
      'textColor': textColorArgb,
      'accentColor': accentColorArgb,
    };
    // Defer MethodChannel traffic while details or reader mode owns the bottom screen.
    if (_activeReaders > 0 || _activeDetails > 0) {
      _deferredLibraryPayload = payload;
      return;
    }
    _deferredLibraryPayload = null;
    await _sendLibraryPayload(payload, activateMode: true);
  }

  Future<void> _sendDetailsPayload(
    Map<String, Object?> payload, {
    required bool activateMode,
  }) async {
    if (!isSupported) return;
    try {
      await _invoke<void>('updateDetailsState', {
        ...payload,
        'activateMode': activateMode,
      });
    } catch (_) {}
  }

  Future<void> updateDetailsState({
    required int mangaId,
    required String mangaTitle,
    required int totalCount,
    required int unreadCount,
    required int? resumeChapterId,
    required String? resumeLabel,
    required String filterMode,
    bool offlineEnabled = false,
    bool canDownload = true,
    bool showGamepadPrompts = true,
    required List<DualScreenChapterEntry> chapters,
    required int backgroundColorArgb,
    required int surfaceColorArgb,
    required int textColorArgb,
    required int accentColorArgb,
  }) async {
    if (!isSupported) return;
    final payload = <String, Object?>{
      'mangaId': mangaId,
      'mangaTitle': mangaTitle,
      'totalCount': totalCount,
      'unreadCount': unreadCount,
      'resumeChapterId': resumeChapterId,
      'resumeLabel': resumeLabel,
      'filterMode': filterMode,
      'offlineEnabled': offlineEnabled,
      'canDownload': canDownload,
      'showGamepadPrompts': showGamepadPrompts,
      'chapters': [for (final c in chapters) c.toMap()],
      'backgroundColor': backgroundColorArgb,
      'surfaceColor': surfaceColorArgb,
      'textColor': textColorArgb,
      'accentColor': accentColorArgb,
    };
    // Defer MethodChannel traffic while reader mode owns the bottom screen.
    if (_activeReaders > 0) {
      _deferredDetailsPayload = payload;
      return;
    }
    _deferredDetailsPayload = null;
    await _sendDetailsPayload(payload, activateMode: true);
  }

  Future<void> updateWebtoonSplit({
    required double fraction,
    required List<({String path, ContentRect? crop})> pages,
    required int backgroundColor,
  }) async {
    if (!isSupported) return;
    try {
      await _invoke<void>('updateWebtoonSplit', {
        'fraction': fraction,
        'backgroundColor': backgroundColor,
        'pages': [
          for (final page in pages)
            {
              'path': page.path,
              if (page.crop case final crop?)
                'crop': [crop.left, crop.top, crop.right, crop.bottom],
            },
        ],
      });
    } catch (_) {}
  }

  Future<void> updateState({
    required String? imagePath,
    required int pageIndex,
    required int pageCount,
    required int panelIndex,
    required List<PanelRect> panels,
    required bool guidedEnabled,
    String? panelSource,
    required int backgroundColorArgb,
    required int accentColorArgb,
    ContentRect? cropRect,
  }) async {
    if (!isSupported) return;
    try {
      await _invoke<void>('updateState', {
        'imagePath': imagePath,
        'pageIndex': pageIndex,
        'pageCount': pageCount,
        'panelIndex': panelIndex,
        'panels': [for (final p in panels) p.toMap()],
        'guidedEnabled': guidedEnabled,
        'panelSource': ?panelSource,
        'backgroundColor': backgroundColorArgb,
        'accentColor': accentColorArgb,
        if (cropRect != null)
          'cropRect': {
            'left': cropRect.left,
            'top': cropRect.top,
            'right': cropRect.right,
            'bottom': cropRect.bottom,
          },
      });
    } catch (_) {}
  }
}
