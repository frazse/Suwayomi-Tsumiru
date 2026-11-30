// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../constants/app_sizes.dart';
import '../../../../../constants/db_keys.dart';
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
  const CatchUpTab({super.key});

  @override
  ConsumerState<CatchUpTab> createState() => _CatchUpTabState();
}

class _CatchUpTabState extends ConsumerState<CatchUpTab>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  final Map<int, FocusNode> _tileFocusNodes = {};
  List<int> _lastOrderedIds = const [];
  Set<int> _lastCaughtUpIds = const {};
  int? _focusedCatchUpMangaId;
  int? _pendingFocusMangaId;
  int _pendingFocusRetries = 0;
  bool _focusApplyScheduled = false;
  bool _pruneScheduled = false;
  bool _wasTabActive = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    DualScreenService.instance.updatesCatchUpSelected.addListener(
      _onCatchUpTabSelectedChanged,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final activeNow = _isTabActive(context);
    if (activeNow && !_wasTabActive && _pendingFocusMangaId != null) {
      _pendingFocusRetries = 3;
      _scheduleApplyPendingFocus();
    }
    _wasTabActive = activeNow;
  }

  @override
  void dispose() {
    DualScreenService.instance.updatesCatchUpSelected.removeListener(
      _onCatchUpTabSelectedChanged,
    );
    _scrollController.dispose();
    for (final node in _tileFocusNodes.values) {
      node.dispose();
    }
    _tileFocusNodes.clear();
    super.dispose();
  }

  void _onCatchUpTabSelectedChanged() {
    if (!mounted) return;
    if (DualScreenService.instance.updatesCatchUpSelected.value &&
        _pendingFocusMangaId != null) {
      _pendingFocusRetries = 3;
      _scheduleApplyPendingFocus();
    }
  }

  bool _isTabActive(BuildContext context) {
    if (!mounted) return false;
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

  void _onTileFocusChanged(int mangaId, bool nonPointerFocused) {
    if (nonPointerFocused) {
      _focusedCatchUpMangaId = mangaId;
      if (_pendingFocusMangaId == mangaId) {
        _pendingFocusMangaId = null;
        _pendingFocusRetries = 0;
      }
      return;
    }

    if (_focusedCatchUpMangaId != mangaId) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusedCatchUpMangaId != mangaId) return;
      if (!_isTabActive(context)) return;
      if (!_lastOrderedIds.contains(mangaId)) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null || primary is FocusScopeNode) return;
      // Only clear tracked grid focus if the user deliberately moved focus to
      // another control on this screen (e.g. sort chip, tab, or nav rail).
      if (!_tileFocusNodes.values.contains(primary)) {
        _focusedCatchUpMangaId = null;
      }
    });
  }

  void _reconcileFocusWithEntries(
    List<CatchUpEntry> nextEntries, {
    Set<int> caughtUpIds = const {},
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
      _pendingFocusMangaId = nextTarget?.manga.id;
      _pendingFocusRetries = nextTarget == null ? 0 : 3;

      final reported = nextTarget?.manga;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        DualScreenService.instance.reportFocusedManga(reported);
      });
    } else if (previousFocusedId != null && nextIds.contains(previousFocusedId)) {
      // If the focused item moved between Tier 1 and Tier 2 slivers, its old
      // tile unmounted and a new tile mounted, so re-attach focus cleanly.
      final movedSection =
          previousCaughtUpIds.contains(previousFocusedId) !=
          caughtUpIds.contains(previousFocusedId);
      if (movedSection) {
        _pendingFocusMangaId = previousFocusedId;
        _pendingFocusRetries = 3;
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
            DualScreenService.instance.reportFocusedManga(updated.manga);
          }
        });
      }
    }

    _lastOrderedIds = nextIds;
    _lastCaughtUpIds = caughtUpIds;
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

  void _applyPendingFocus() {
    if (!mounted || _pendingFocusMangaId == null) return;
    if (!_isTabActive(context)) return;

    final targetId = _pendingFocusMangaId!;
    final node = _tileFocusNodes[targetId];
    if (node == null) {
      _pendingFocusMangaId = null;
      _pendingFocusRetries = 0;
      return;
    }

    if (node.context == null ||
        !node.context!.mounted ||
        !node.canRequestFocus) {
      if (_pendingFocusRetries > 0) {
        _pendingFocusRetries--;
        _scheduleApplyPendingFocus();
      }
      return;
    }

    _pendingFocusMangaId = null;
    _pendingFocusRetries = 0;

    if (!node.hasPrimaryFocus) {
      node.requestFocus();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = node.context;
      if (ctx == null || !ctx.mounted) return;
      if (FocusManager.instance.primaryFocus != node) return;
      final scrollable = Scrollable.maybeOf(ctx);
      if (scrollable == null) return;
      final scrollableRender = scrollable.context.findRenderObject();
      final itemRender = ctx.findRenderObject();
      if (scrollableRender is! RenderBox || itemRender is! RenderBox) return;
      if (!scrollableRender.hasSize || !itemRender.hasSize) return;
      final topLeft = itemRender.localToGlobal(
        Offset.zero,
        ancestor: scrollableRender,
      );
      final itemRect = topLeft & itemRender.size;
      final viewHeight = scrollableRender.size.height;
      if (itemRect.top < 0) {
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.15,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
          ),
        );
      } else if (itemRect.bottom > viewHeight) {
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.85,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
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
        ref.watch(gridMinWidthProvider) ??
        DBKeys.gridMangaCoverMinWidth.initial as double;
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
        button: TextButton(
          onPressed: refresh,
          child: Text(context.l10n.retry),
        ),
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

        _reconcileFocusWithEntries(
          [...data.caughtUpNewReleases, ...data.continueReading],
          caughtUpIds: {for (final e in data.caughtUpNewReleases) e.manga.id},
        );

        final caughtUpIndexById = {
          for (var i = 0; i < data.caughtUpNewReleases.length; i++)
            data.caughtUpNewReleases[i].manga.id: i,
        };
        final continueIndexById = {
          for (var i = 0; i < data.continueReading.length; i++)
            data.continueReading[i].manga.id: i,
        };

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
                _onTileFocusChanged(manga.id, focused),
            manga: manga,
            badgeCountOverride: badgeCount > 0 ? badgeCount : null,
            subtitle: subtitle,
            showCountBadges: true,
            showDarkOverlay: false,
            titleBelow: true,
            outlineOnCovers: outlineOnCovers,
            limitTitleLines: limitTitleLines,
            linkLocation: MangaRoute(mangaId: manga.id).location,
            onPressed: () =>
                unawaited(MangaRoute(mangaId: manga.id).push(context)),
            onContinueReading: quickChapterId == null
                ? null
                : () => unawaited(
                    ReaderRoute(
                      mangaId: manga.id,
                      chapterId: quickChapterId,
                      showReaderLayoutAnimation: true,
                    ).push(context),
                  ),
          );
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
                  onSelected: (mode) =>
                      ref.read(catchUpSortModeProvider.notifier).update(mode),
                  onCategoriesTap: openCategoriesPicker,
                ),
              ),
              if (data.caughtUpNewReleases.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: _SectionHeader(
                    title:
                        data.caughtUpNewReleases.any((e) => e.isRecentInProgress)
                        ? 'In progress & New releases'
                        : 'Caught up · New releases',
                    subtitle:
                        data.caughtUpNewReleases.any((e) => e.isRecentInProgress)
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
