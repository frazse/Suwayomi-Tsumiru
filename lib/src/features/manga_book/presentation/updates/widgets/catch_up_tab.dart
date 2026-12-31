// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/rendering.dart'
    show ScrollDirection, SliverConstraints, SliverGridRegularTileLayout;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../constants/app_sizes.dart';
import '../../../../../routes/router_config.dart';
import '../../../../../utils/extensions/custom_extensions.dart';
import '../../../../../widgets/count_pill.dart';
import '../../../../../widgets/custom_circular_progress_indicator.dart';
import '../../../../../widgets/desktop/desktop_page_frame.dart';
import '../../../../../widgets/emoticons.dart';
import '../../../../../widgets/manga_cover/grid/manga_cover_grid_tile.dart';
import '../../../../../widgets/manga_cover/providers/manga_cover_providers.dart';
import '../../../../hotkeys/presentation/gamepad_button_badge.dart';
import '../../../../hotkeys/presentation/gamepad_navigation.dart';
import '../../../../library/data/default_category.dart';
import '../../../../library/domain/category/category_model.dart';
import '../../../../library/presentation/category/controller/edit_category_controller.dart';
import '../../../../library/presentation/library/controller/library_controller.dart';
import '../../../../library/presentation/library/controller/library_manga_list.dart';
import '../../../../settings/presentation/appearance/widgets/grid_cover_width_slider/grid_cover_width_slider.dart';
import '../../../domain/manga/manga_model.dart';
import '../../../domain/updates/catch_up_entry.dart';
import '../../reader/guided/dual_screen_controller.dart';
import '../controller/catch_up_controller.dart';

const _kCatchUpCardSubtitleExtent = 22.0;

class CatchUpTab extends ConsumerStatefulWidget {
  const CatchUpTab({super.key, this.selected = true});

  final bool selected;

  @override
  ConsumerState<CatchUpTab> createState() => _CatchUpTabState();
}

class _CatchUpTabState extends ConsumerState<CatchUpTab>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  final Map<int, FocusNode> _tileFocusNodes = {};
  List<int> _lastOrderedIds = const [];
  Set<int> _lastCaughtUpIds = const {};
  Map<int, int> _lastCaughtUpIndexById = const {};
  Map<int, int> _lastContinueIndexById = const {};
  int _lastCaughtUpCount = 0;
  int _lastGridCrossAxisCount = 0;
  double _lastGridMainAxisStride = 0.0;
  int? _focusedCatchUpMangaId;
  int? _pendingFocusMangaId;
  int _pendingFocusRetries = 0;
  bool _hasNonPointerFocusIntent = false;
  bool _focusApplyScheduled = false;
  bool _pruneScheduled = false;
  bool _wasTabActive = false;
  bool _selectFirstOnEntry = true;
  MangaDto? _firstEntry;
  GamepadNavigationRegistry? _gamepadRegistry;
  GamepadScreenBinding? _gamepadBinding;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_onHighlightModeChanged);
    _gamepadRegistry = ref.read(gamepadNavigationRegistryProvider);
    _gamepadBinding = GamepadScreenBinding(
      context: context,
      onRecoverFocus: _handleRecoverFocus,
    );
    _gamepadRegistry!.register(_gamepadBinding!);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A reader pushed above the shell disables tickers while this nested
    // route remains current. Only an explicit tab change resets the selection.
    final activeNow = _isTabActive(context);
    if (activeNow && !_wasTabActive) {
      _restoreFocusedOrPendingOnReturn();
    }
    _wasTabActive = activeNow;
  }

  @override
  void dispose() {
    if (_gamepadBinding != null) {
      _gamepadRegistry?.unregister(_gamepadBinding!);
      _gamepadBinding = null;
    }
    FocusManager.instance.removeHighlightModeListener(_onHighlightModeChanged);
    _scrollController.dispose();
    for (final node in _tileFocusNodes.values) {
      node.dispose();
    }
    _tileFocusNodes.clear();
    super.dispose();
  }

  void _onHighlightModeChanged(FocusHighlightMode mode) {
    if (mode == FocusHighlightMode.touch) {
      _hasNonPointerFocusIntent = false;
    }
  }

  bool get _shouldHoldFocusRing =>
      _hasNonPointerFocusIntent ||
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void didUpdateWidget(covariant CatchUpTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (widget.selected) {
      _restoreFocusedOrPendingOnReturn();
    } else {
      _resetEntryFocus();
    }
  }

  void _resetEntryFocus() {
    _selectFirstOnEntry = true;
    _focusedCatchUpMangaId = null;
    _pendingFocusMangaId = null;
    _pendingFocusRetries = 0;
  }

  void _selectFirstEntry() {
    final first = _firstEntry;
    if (!_selectFirstOnEntry || first == null || !_isTabActive(context)) return;
    _selectFirstOnEntry = false;
    _focusedCatchUpMangaId = first.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _isTabActive(context) &&
          _focusedCatchUpMangaId == first.id &&
          DualScreenService.instance.updatesCatchUpSelected.value) {
        DualScreenService.instance.reportCatchUpFocusedManga(first);
      }
    });
    if (_shouldHoldFocusRing) {
      _pendingFocusMangaId = _focusedCatchUpMangaId;
      _pendingFocusRetries = 6;
      _scheduleApplyPendingFocus();
    }
  }

  void _restoreFocusedOrPendingOnReturn() {
    if (!_isTabActive(context)) return;
    _selectFirstEntry();
    if (_pendingFocusMangaId == null &&
        _focusedCatchUpMangaId != null &&
        _lastOrderedIds.contains(_focusedCatchUpMangaId) &&
        _shouldHoldFocusRing) {
      final node = _tileFocusNodes[_focusedCatchUpMangaId!];
      if (node == null || !node.hasPrimaryFocus) {
        _pendingFocusMangaId = _focusedCatchUpMangaId;
      }
    }
    if (_pendingFocusMangaId != null) {
      _pendingFocusRetries = 6;
      _scheduleApplyPendingFocus();
    }
  }

  bool _handleRecoverFocus() {
    if (!mounted || !_isTabActive(context)) return false;
    _selectFirstEntry();
    final targetId = _pendingFocusMangaId ?? _focusedCatchUpMangaId;
    if (targetId == null || !_lastOrderedIds.contains(targetId)) {
      return false;
    }
    _hasNonPointerFocusIntent = true;
    _pendingFocusMangaId = targetId;
    _pendingFocusRetries = 6;
    _applyPendingFocus();
    return true;
  }

  bool _isTabActive(BuildContext context) {
    if (!mounted || !widget.selected) return false;
    if (!TickerMode.valuesOf(context).enabled) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final excludeFocus = context.findAncestorWidgetOfExactType<ExcludeFocus>();
    if (excludeFocus != null && excludeFocus.excluding) return false;
    return true;
  }

  FocusNode _focusNodeFor(int mangaId) => _tileFocusNodes.putIfAbsent(
    mangaId,
    () => FocusNode(debugLabel: 'catchup-$mangaId'),
  );

  void _rememberCatchUpInteraction(MangaDto manga) {
    _focusedCatchUpMangaId = manga.id;
    DualScreenService.instance.reportCatchUpFocusedManga(manga);
  }

  void _onTileFocusChanged(MangaDto manga, bool nonPointerFocused) {
    final mangaId = manga.id;
    if (nonPointerFocused) {
      if (_pendingFocusMangaId != null &&
          _pendingFocusMangaId != mangaId &&
          _lastOrderedIds.contains(_pendingFocusMangaId!)) {
        return;
      }
      _hasNonPointerFocusIntent = true;
      _focusedCatchUpMangaId = mangaId;
      DualScreenService.instance.reportCatchUpFocusedManga(manga);
      if (_pendingFocusMangaId == mangaId) {
        _pendingFocusMangaId = null;
        _pendingFocusRetries = 0;
      }
      return;
    }

    if (_focusedCatchUpMangaId != mangaId) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusedCatchUpMangaId != mangaId) return;
      if (_pendingFocusMangaId != null) return;
      if (!_isTabActive(context)) return;
      if (!_lastOrderedIds.contains(mangaId)) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null ||
          primary is FocusScopeNode ||
          !isNodeVisiblyInteractive(primary)) {
        return;
      }
      final myRoute = ModalRoute.of(context);
      final primaryRoute = primary.context == null
          ? null
          : ModalRoute.of(primary.context!);
      if (myRoute != null && primaryRoute != null && myRoute != primaryRoute) {
        return;
      }
      // Only clear tracked grid focus if the user deliberately moved focus to
      // another control on this screen (e.g. sort chip, tab, or nav rail).
      if (!_tileFocusNodes.values.contains(primary)) {
        _focusedCatchUpMangaId = null;
        _hasNonPointerFocusIntent = false;
      }
    });
  }

  void _reconcileFocusWithEntries(
    List<CatchUpEntry> nextEntries, {
    Set<int> caughtUpIds = const {},
    Map<int, int> caughtUpIndexById = const {},
    Map<int, int> continueIndexById = const {},
    int caughtUpCount = 0,
  }) {
    final nextIds = [for (final e in nextEntries) e.manga.id];
    final previousIds = _lastOrderedIds;
    final previousCaughtUpIds = _lastCaughtUpIds;
    final previousFocusedId = _focusedCatchUpMangaId;

    if (previousFocusedId != null &&
        previousIds.contains(previousFocusedId) &&
        !nextIds.contains(previousFocusedId)) {
      final nextTarget = resolveCatchUpFocusTarget(
        previousOrderedIds: previousIds,
        previousFocusedMangaId: previousFocusedId,
        nextEntries: nextEntries,
      );
      _focusedCatchUpMangaId = nextTarget?.manga.id;
      if (_shouldHoldFocusRing && nextTarget != null) {
        _pendingFocusMangaId = nextTarget.manga.id;
        _pendingFocusRetries = 6;
      } else {
        _pendingFocusMangaId = null;
        _pendingFocusRetries = 0;
      }

      final reported = nextTarget?.manga;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        DualScreenService.instance.reportCatchUpFocusedManga(reported);
      });
    } else if (previousFocusedId != null &&
        nextIds.contains(previousFocusedId)) {
      _focusedCatchUpMangaId = previousFocusedId;
      // If the focused item moved between sections or re-sorted to a new slot
      // (potentially off-screen), or lost primary focus, re-attach & scroll.
      final movedSection =
          previousCaughtUpIds.contains(previousFocusedId) !=
          caughtUpIds.contains(previousFocusedId);
      final movedIndex =
          previousIds.indexOf(previousFocusedId) !=
          nextIds.indexOf(previousFocusedId);
      final node = _tileFocusNodes[previousFocusedId];
      final lostFocus =
          _shouldHoldFocusRing && (node == null || !node.hasPrimaryFocus);
      if (_shouldHoldFocusRing && (movedSection || movedIndex || lostFocus)) {
        _pendingFocusMangaId = previousFocusedId;
        _pendingFocusRetries = 6;
      }
      final updated = nextEntries
          .where((e) => e.manga.id == previousFocusedId)
          .firstOrNull;
      if (updated != null &&
          DualScreenService.instance.focusedManga.value?.id ==
              previousFocusedId) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (DualScreenService.instance.focusedManga.value?.id ==
              previousFocusedId) {
            DualScreenService.instance.reportCatchUpFocusedManga(updated.manga);
          }
        });
      }
    }

    _firstEntry = nextEntries.firstOrNull?.manga;
    _lastOrderedIds = nextIds;
    _lastCaughtUpIds = caughtUpIds;
    _lastCaughtUpIndexById = caughtUpIndexById;
    _lastContinueIndexById = continueIndexById;
    _lastCaughtUpCount = caughtUpCount;
    _selectFirstEntry();
    _schedulePruneStaleFocusNodes();

    if (_pendingFocusMangaId != null && _isTabActive(context)) {
      _scheduleApplyPendingFocus();
    }
  }

  void _schedulePruneStaleFocusNodes() {
    if (_pruneScheduled) return;
    _pruneScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pruneScheduled = false;
      if (!mounted) return;
      final activeIds = _lastOrderedIds.toSet();
      final staleIds = [
        for (final id in _tileFocusNodes.keys)
          if (!activeIds.contains(id) && id != _pendingFocusMangaId) id,
      ];
      for (final id in staleIds) {
        _tileFocusNodes.remove(id)?.dispose();
      }
    });
  }

  void _scheduleApplyPendingFocus() {
    if (_focusApplyScheduled) return;
    _focusApplyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusApplyScheduled = false;
      _applyPendingFocus();
    });
  }

  void _scrollTowardMangaId(int targetId) {
    if (!_scrollController.hasClients) return;
    final crossAxisCount = _lastGridCrossAxisCount;
    final stride = _lastGridMainAxisStride;
    if (crossAxisCount <= 0 || stride <= 0) return;

    const sortBarHeight = 52.0;
    const sectionHeaderHeight = 44.0;
    double? targetOffset;
    final caughtUpIdx = _lastCaughtUpIndexById[targetId];
    if (caughtUpIdx != null) {
      final row = caughtUpIdx ~/ crossAxisCount;
      targetOffset = sortBarHeight + sectionHeaderHeight + row * stride;
    } else {
      final contIdx = _lastContinueIndexById[targetId];
      if (contIdx != null) {
        final caughtUpRows = _lastCaughtUpCount == 0
            ? 0
            : (_lastCaughtUpCount + crossAxisCount - 1) ~/ crossAxisCount;
        final caughtUpExtent = _lastCaughtUpCount == 0
            ? 0.0
            : sectionHeaderHeight + caughtUpRows * stride;
        final row = contIdx ~/ crossAxisCount;
        targetOffset =
            sortBarHeight + caughtUpExtent + sectionHeaderHeight + row * stride;
      }
    }
    if (targetOffset == null) return;

    final pos = _scrollController.position;
    if (!pos.hasPixels) return;
    final desired = (targetOffset - pos.viewportDimension * 0.25).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((pos.pixels - desired).abs() > 1.0) {
      _scrollController.jumpTo(desired);
    }
  }

  void _applyPendingFocus() {
    if (!mounted || _pendingFocusMangaId == null) return;
    if (!_isTabActive(context)) return;

    final targetId = _pendingFocusMangaId!;
    if (!_lastOrderedIds.contains(targetId) || !_shouldHoldFocusRing) {
      _pendingFocusMangaId = null;
      _pendingFocusRetries = 0;
      return;
    }

    final node = _tileFocusNodes[targetId];
    if (node == null ||
        node.context == null ||
        !node.context!.mounted ||
        !node.canRequestFocus) {
      if (_pendingFocusRetries > 0) {
        _pendingFocusRetries--;
        _scrollTowardMangaId(targetId);
        _scheduleApplyPendingFocus();
      } else {
        _pendingFocusMangaId = null;
      }
      return;
    }

    if (!node.hasPrimaryFocus) {
      node.requestFocus();
    }

    final ctx = node.context!;
    final scrollable = Scrollable.maybeOf(ctx);
    final scrollableRender = scrollable?.context.findRenderObject();
    final itemRender = ctx.findRenderObject();
    if (scrollableRender is! RenderBox ||
        itemRender is! RenderBox ||
        !scrollableRender.hasSize ||
        !itemRender.hasSize ||
        !itemRender.attached) {
      if (_pendingFocusRetries > 0) {
        _pendingFocusRetries--;
        _scrollTowardMangaId(targetId);
        _scheduleApplyPendingFocus();
      } else {
        _pendingFocusMangaId = null;
      }
      return;
    }

    final topLeft = itemRender.localToGlobal(
      Offset.zero,
      ancestor: scrollableRender,
    );
    final itemRect = topLeft & itemRender.size;
    final viewHeight = scrollableRender.size.height;

    if (!itemRect.top.isFinite || !itemRect.bottom.isFinite) {
      // Focused tiles kept alive in SliverMultiBoxAdaptor's keep-alive bucket
      // remain mounted with non-finite paint offsets when moved off-screen.
      // Jump toward the target's new grid row so the sliver brings it onstage.
      if (_pendingFocusRetries > 0) {
        _pendingFocusRetries--;
        _scrollTowardMangaId(targetId);
        _scheduleApplyPendingFocus();
      } else {
        _pendingFocusMangaId = null;
      }
      return;
    }

    if (itemRect.top < 0 || itemRect.bottom > viewHeight) {
      if (_scrollController.hasClients) {
        final alignment = itemRect.top < 0 ? 0.15 : 0.85;
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            alignment: alignment,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }

    _pendingFocusMangaId = null;
    _pendingFocusRetries = 0;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    _wasTabActive = _isTabActive(context);
    final sectionsAsync = ref.watch(catchUpSectionsProvider);
    final sortMode = ref.watch(catchUpSortModeProvider);
    final excludedIds = ref.watch(catchUpExcludedCategoriesProvider);
    final categories = ref.watch(nonZeroCategoryListProvider).value ?? const [];
    final gridWidth =
        ref.watch(gridMinWidthProvider) ?? kCompactGridCoverMinWidth;
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final fixedColumns =
        (isLandscape
            ? ref.watch(libraryLandscapeColumnsProvider)
            : ref.watch(libraryPortraitColumnsProvider)) ??
        0;
    final outlineOnCovers = ref.watch(outlineOnCoversProvider).ifNull(true);
    final limitTitleLines = ref.watch(limitTitleLinesProvider).ifNull(true);
    final showContinueReading = ref
        .watch(showContinueReadingButtonProvider)
        .ifNull(false);

    Future<void> refresh() async {
      ref.invalidate(libraryMangaListProvider);
      ref.invalidate(catchUpNewChapterCountsProvider);
      try {
        await ref.read(libraryMangaListProvider.future);
      } catch (_) {}
    }

    final totalCats = categories.length;
    final excludedCount = categories
        .where((c) => excludedIds.contains(c.id))
        .length;
    final includedCount = (totalCats - excludedCount).clamp(0, totalCats);

    void openCategoriesPicker() {
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const _CatchUpCategoriesDialog(),
        ),
      );
    }

    return sectionsAsync.when(
      skipLoadingOnReload: true,
      skipLoadingOnRefresh: true,
      loading: () => const CenterTsumiruShimmerIndicator(),
      error: (err, _) => Emoticons(
        title: err.toString(),
        button: TextButton(onPressed: refresh, child: Text(context.l10n.retry)),
      ),
      data: (data) {
        if (data.isEmpty) {
          _reconcileFocusWithEntries(const []);
          return RefreshIndicator(
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                _CatchUpSortBar(
                  sortMode: sortMode,
                  isCountingNew: data.isCountingNew,
                  totalCategories: totalCats,
                  includedCategories: includedCount,
                  hasExcludedCategories: excludedCount > 0,
                  onSelected: (mode) =>
                      ref.read(catchUpSortModeProvider.notifier).update(mode),
                  onCategoriesTap: openCategoriesPicker,
                ),
                const SizedBox(height: 48),
                Emoticons(
                  title: 'Nothing to catch up on',
                  subTitle: excludedCount > 0
                      ? 'Started series in the selected categories with new releases or unread chapters will appear here.'
                      : 'Started library series with new releases or unread chapters will appear here.',
                  button: TextButton(
                    onPressed: refresh,
                    child: Text(context.l10n.refresh),
                  ),
                ),
              ],
            ),
          );
        }

        final caughtUpIndexById = {
          for (var i = 0; i < data.caughtUpNewReleases.length; i++)
            data.caughtUpNewReleases[i].manga.id: i,
        };
        final continueIndexById = {
          for (var i = 0; i < data.continueReading.length; i++)
            data.continueReading[i].manga.id: i,
        };

        _reconcileFocusWithEntries(
          [...data.caughtUpNewReleases, ...data.continueReading],
          caughtUpIds: {for (final e in data.caughtUpNewReleases) e.manga.id},
          caughtUpIndexById: caughtUpIndexById,
          continueIndexById: continueIndexById,
          caughtUpCount: data.caughtUpNewReleases.length,
        );

        final gridDelegate = mangaCoverUniformGridDelegate(
          gridWidth,
          fixedColumns,
          titleBelow: true,
          extraTitleExtent: _kCatchUpCardSubtitleExtent,
        );

        Widget buildEntryTile(
          BuildContext context,
          CatchUpEntry entry, {
          required bool isCaughtUpSection,
        }) {
          final manga = entry.manga;
          final badgeCount = isCaughtUpSection
              ? (entry.newSinceLastRead > 0
                    ? entry.newSinceLastRead
                    : manga.user.unreadCount)
              : manga.user.unreadCount;
          final subtitle = isCaughtUpSection
              ? _caughtUpSubtitle(context, entry)
              : _continueSubtitle(entry);
          final quickChapterId = showContinueReading
              ? resolveQuickResumeChapterId(manga)
              : null;

          return MangaCoverGridTile(
            key: ValueKey(
              '${isCaughtUpSection ? 'caught' : 'cont'}-${manga.id}',
            ),
            focusNode: _focusNodeFor(manga.id),
            onNonPointerFocusChange: (focused) =>
                _onTileFocusChanged(manga, focused),
            manga: manga,
            badgeCountOverride: badgeCount > 0 ? badgeCount : null,
            subtitle: subtitle,
            showCountBadges: true,
            showDarkOverlay: false,
            titleBelow: true,
            outlineOnCovers: outlineOnCovers,
            limitTitleLines: limitTitleLines,
            linkLocation: MangaRoute(mangaId: manga.id).location,
            onPressed: () {
              _rememberCatchUpInteraction(manga);
              unawaited(MangaRoute(mangaId: manga.id).push(context));
            },
            onContinueReading: quickChapterId == null
                ? null
                : () {
                    _rememberCatchUpInteraction(manga);
                    unawaited(
                      ReaderRoute(
                        mangaId: manga.id,
                        chapterId: quickChapterId,
                        showReaderLayoutAnimation: true,
                      ).push(context),
                    );
                  },
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final horizontalPadding = context.usesDesktopShell ? 0.0 : 16.0;
            final gridCrossAxisExtent =
                (constraints.maxWidth - horizontalPadding).clamp(
                  1.0,
                  double.infinity,
                );
            final gridLayout = gridDelegate.getLayout(
              SliverConstraints(
                axisDirection: AxisDirection.down,
                growthDirection: GrowthDirection.forward,
                userScrollDirection: ScrollDirection.idle,
                scrollOffset: 0,
                precedingScrollExtent: 0,
                overlap: 0,
                remainingPaintExtent: 0,
                crossAxisExtent: gridCrossAxisExtent,
                crossAxisDirection: AxisDirection.right,
                viewportMainAxisExtent: 0,
                remainingCacheExtent: 0,
                cacheOrigin: 0,
              ),
            );
            if (gridLayout is SliverGridRegularTileLayout) {
              _lastGridCrossAxisCount = gridLayout.crossAxisCount;
              _lastGridMainAxisStride = gridLayout.mainAxisStride;
            }
            return RefreshIndicator(
              onRefresh: refresh,
              child: CustomScrollView(
                key: const PageStorageKey('catch-up-scroll'),
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: _CatchUpSortBar(
                      sortMode: sortMode,
                      isCountingNew: data.isCountingNew,
                      totalCategories: totalCats,
                      includedCategories: includedCount,
                      hasExcludedCategories: excludedCount > 0,
                      onSelected: (mode) => ref
                          .read(catchUpSortModeProvider.notifier)
                          .update(mode),
                      onCategoriesTap: openCategoriesPicker,
                    ),
                  ),
                  if (data.caughtUpNewReleases.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: _SectionHeader(
                        title:
                            data.caughtUpNewReleases.any(
                              (e) => e.isRecentInProgress,
                            )
                            ? 'In progress & New releases'
                            : 'Caught up · New releases',
                        subtitle:
                            data.caughtUpNewReleases.any(
                              (e) => e.isRecentInProgress,
                            )
                            ? 'Started chapters & new drops'
                            : 'All chapters read before new drops',
                        count: data.caughtUpNewReleases.length,
                      ),
                    ),
                    SliverPadding(
                      padding: context.usesDesktopShell
                          ? EdgeInsets.zero
                          : const EdgeInsets.symmetric(horizontal: 8),
                      sliver: DesktopSliverBleed.coverGrid(
                        sliver: SliverGrid(
                          gridDelegate: gridDelegate,
                          delegate: SliverChildBuilderDelegate(
                            (context, index) => buildEntryTile(
                              context,
                              data.caughtUpNewReleases[index],
                              isCaughtUpSection: true,
                            ),
                            childCount: data.caughtUpNewReleases.length,
                            findChildIndexCallback: (key) {
                              if (key is ValueKey<String> &&
                                  key.value.startsWith('caught-')) {
                                final id = int.tryParse(
                                  key.value.substring('caught-'.length),
                                );
                                if (id != null) return caughtUpIndexById[id];
                              }
                              return null;
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (data.continueReading.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: _SectionHeader(
                        title: 'Continue reading',
                        subtitle: 'Fewest unread first',
                        count: data.continueReading.length,
                      ),
                    ),
                    SliverPadding(
                      padding: context.usesDesktopShell
                          ? EdgeInsets.zero
                          : const EdgeInsets.symmetric(horizontal: 8),
                      sliver: DesktopSliverBleed.coverGrid(
                        sliver: SliverGrid(
                          gridDelegate: gridDelegate,
                          delegate: SliverChildBuilderDelegate(
                            (context, index) => buildEntryTile(
                              context,
                              data.continueReading[index],
                              isCaughtUpSection: false,
                            ),
                            childCount: data.continueReading.length,
                            findChildIndexCallback: (key) {
                              if (key is ValueKey<String> &&
                                  key.value.startsWith('cont-')) {
                                final id = int.tryParse(
                                  key.value.substring('cont-'.length),
                                );
                                if (id != null) return continueIndexById[id];
                              }
                              return null;
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SliverToBoxAdapter(child: SizedBox(height: 16)),
                ],
              ),
            );
          },
        );
      },
    );
  }

  static String _caughtUpSubtitle(BuildContext context, CatchUpEntry entry) {
    if (entry.isRecentInProgress) {
      final parts = <String>[
        if (entry.inProgressPage case final page?)
          'In progress · p.$page'
        else
          'In progress',
        if (entry.newSinceLastRead > 0) '+${entry.newSinceLastRead} new',
      ];
      return parts.join(' · ');
    }
    final prefix = '+${entry.newSinceLastRead} new';
    final fetchedAt = entry.latestFetchedAt;
    if (fetchedAt == null) return prefix;
    return '$prefix · ${fetchedAt.convertToTimeAgo(context)}';
  }

  static String _continueSubtitle(CatchUpEntry entry) {
    final parts = <String>[
      '${entry.manga.user.unreadCount} unread',
      if (entry.newSinceLastRead > 0) '+${entry.newSinceLastRead} new',
      if (entry.isInProgress && entry.inProgressPage != null)
        'p.${entry.inProgressPage}',
    ];
    return parts.join(' · ');
  }
}

class _CatchUpSortBar extends StatelessWidget {
  const _CatchUpSortBar({
    required this.sortMode,
    required this.isCountingNew,
    required this.totalCategories,
    required this.includedCategories,
    required this.hasExcludedCategories,
    required this.onSelected,
    required this.onCategoriesTap,
  });

  final CatchUpSortMode sortMode;
  final bool isCountingNew;
  final int totalCategories;
  final int includedCategories;
  final bool hasExcludedCategories;
  final ValueChanged<CatchUpSortMode> onSelected;
  final VoidCallback onCategoriesTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final categoryLabel = hasExcludedCategories && totalCategories > 0
        ? 'Categories ($includedCategories/$totalCategories)'
        : 'Categories';

    return GamepadHeaderChrome(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          16,
          10,
          16,
          4,
        ).onDesktopPageLine(context, top: true),
        child: Row(
          children: [
            Icon(
              FluentIcons.arrow_sort_20_regular,
              size: 16,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            const GamepadButtonBadge(
              GamepadButton.y,
              compact: true,
              margin: EdgeInsets.only(right: 6),
            ),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final mode in CatchUpSortMode.values) ...[
                      ChoiceChip(
                        label: Text(mode.label),
                        selected: mode == sortMode,
                        onSelected: (selected) {
                          if (selected) onSelected(mode);
                        },
                        visualDensity: VisualDensity.compact,
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (totalCategories > 0)
                      FilterChip(
                        avatar: Icon(
                          FluentIcons.folder_20_regular,
                          size: 15,
                          color: hasExcludedCategories
                              ? cs.onSecondaryContainer
                              : cs.onSurfaceVariant,
                        ),
                        label: Text(categoryLabel),
                        selected: hasExcludedCategories,
                        showCheckmark: false,
                        onSelected: (_) => onCategoriesTap(),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ),
            ),
            if (isCountingNew)
              const Padding(
                padding: EdgeInsets.only(left: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CatchUpCategoriesDialog extends ConsumerWidget {
  const _CatchUpCategoriesDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categoriesAsync = ref.watch(nonZeroCategoryListProvider);
    final categories = categoriesAsync.value ?? const <CategoryDto>[];
    final excluded = ref.watch(catchUpExcludedCategoriesProvider);
    final mangas = ref.watch(libraryMangaListProvider).value ?? const [];
    final defaultId = ref.watch(settledDefaultCategoryIdProvider) ?? 0;
    final notifier = ref.read(catchUpExcludedCategoriesProvider.notifier);

    return AlertDialog(
      title: const Text('Catch-up categories'),
      content: SizedBox(
        width: 360,
        child: categoriesAsync.isLoading && categories.isEmpty
            ? const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              )
            : categories.isEmpty
            ? const Text('No categories found.')
            : ListView.builder(
                shrinkWrap: true,
                itemCount: categories.length,
                itemBuilder: (context, index) {
                  final cat = categories[index];
                  final included = !excluded.contains(cat.id);
                  final isDefaultExcluded = isDefaultExcludedCatchUpCategory(
                    cat,
                    libraryMangas: mangas,
                    defaultCategoryId: defaultId,
                  );
                  final count = mangas.where((m) {
                    return effectiveMangaCategoryIds(
                      m,
                      defaultCategoryId: defaultId,
                    ).contains(cat.id);
                  }).length;
                  final subtitleParts = <String>[
                    '$count series',
                    if (cat.isHidden) 'Hidden',
                    if (!cat.isHidden && isDefaultExcluded) 'NSFW',
                  ];
                  return CheckboxListTile(
                    value: included,
                    onChanged: (_) => notifier.toggleCategory(cat.id),
                    title: Text(cat.name),
                    subtitle: Text(subtitleParts.join(' · ')),
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => unawaited(notifier.resetToSafeDefaults()),
          child: const Text('Safe defaults'),
        ),
        TextButton(
          onPressed: () => unawaited(notifier.includeAll()),
          child: const Text('Select all'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.subtitle,
    required this.count,
  });

  final String title;
  final String subtitle;
  final int count;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        16,
        12,
        16,
        8,
      ).onDesktopPageLine(context),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          CountPill(count: count),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: context.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
