// Copyright (c) 2022 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pub_semver/pub_semver.dart';

import '../../constants/app_constants.dart';
import '../../constants/app_distribution.dart';
import '../../constants/db_keys.dart';
import '../../constants/enum.dart';
import '../../features/about/data/about_repository.dart';
import '../../features/about/data/app_update.dart';
import '../../features/about/data/hosted_web_update.dart';
import '../../features/about/data/macos_app_updater.dart';
import '../../features/about/data/web_update_browser.dart';
import '../../features/about/presentation/about/controllers/about_controller.dart';
import '../../features/about/presentation/about/widget/app_update_dialog.dart';
import '../../features/about/presentation/about/widget/update_alert_checker.dart';
import '../../features/account/data/account_providers.dart';
import '../../features/auth/data/auth_credentials_store.dart';
import '../../features/auth/data/auth_state.dart';
import '../../features/auth/data/custom_headers_store.dart';
import '../../features/auth/presentation/basic_auth_deprecation.dart';
import '../../features/history/domain/history_item.dart';
import '../../features/history/presentation/history_controller.dart';
import '../../features/hotkeys/presentation/gamepad_button_badge.dart';
import '../../features/hotkeys/presentation/gamepad_navigation.dart';
import '../../features/library/data/default_category.dart';
import '../../features/library/domain/category/category_model.dart';
import '../../features/library/presentation/category/controller/edit_category_controller.dart';
import '../../features/library/presentation/library/controller/library_controller.dart';
import '../../features/library/presentation/library/controller/library_manga_list.dart';
import '../../features/local_server/data/local_server_controller.dart';
import '../../features/manga_book/data/downloads/downloads_repository.dart';
import '../../features/manga_book/data/manga_book/manga_book_repository.dart';
import '../../features/manga_book/data/updates/updates_repository.dart';
import '../../features/manga_book/domain/chapter/chapter_model.dart';
import '../../features/manga_book/domain/manga/manga_model.dart';
import '../../features/manga_book/domain/update_status/update_status_model.dart';
import '../../features/manga_book/domain/updates/catch_up_entry.dart';
import '../../features/manga_book/presentation/downloads/controller/downloads_controller.dart';
import '../../features/manga_book/presentation/reader/guided/dual_screen_controller.dart';
import '../../features/manga_book/presentation/updates/controller/catch_up_controller.dart';
import '../../features/manga_book/presentation/updates/controller/scanlator_auto_read_controller.dart';
import '../../features/manga_book/presentation/updates/controller/updates_new_chapter_badge.dart';
import '../../features/manga_book/widgets/update_status_fab.dart';
import '../../features/offline/data/account_storage_recovery_state.dart';
import '../../features/offline/data/offline_dto_mappers.dart';
import '../../features/offline/data/offline_repository.dart';
import '../../features/offline/data/server_reachability.dart';
import '../../features/offline/presentation/account_storage_recovery_banner.dart';
import '../../features/settings/presentation/appearance/widgets/eink_mode/eink_mode_settings.dart';
import '../../features/settings/presentation/appearance/widgets/navigation_bar/navigation_bar_settings.dart';
import '../../features/settings/presentation/general/widgets/start_screen_tile.dart';
import '../../features/settings/presentation/reader/widgets/reader_paged_prefs/reader_paged_prefs.dart';
import '../../features/settings/presentation/server/widget/client/server_port_tile/server_port_tile.dart';
import '../../features/settings/presentation/server/widget/client/server_url_tile/server_url_tile.dart';
import '../../features/settings/presentation/server/widget/credential_popup/credentials_popup.dart';
import '../../global_providers/global_providers.dart';
import '../../graphql/__generated__/schema.graphql.dart';
import '../../routes/router_config.dart';
import '../../utils/extensions/custom_extensions.dart';
import '../../utils/misc/toast/toast.dart';
import '../cover_cache/cover_cache.dart';
import '../desktop/desktop_page_frame.dart';
import '../desktop/desktop_top_bar.dart';
import '../popup_widgets/confirm_action.dart';
import '../server_image.dart';
import '../side_inset_safe_area.dart';
import 'big_screen_navigation_bar.dart';
import 'incognito_banner.dart';
import 'small_screen_navigation_bar.dart';
import 'update_banner_state.dart';
import 'update_progress_banner.dart';

class NavigationShellScreen extends HookConsumerWidget {
  const NavigationShellScreen({super.key, required this.child});
  final StatefulNavigationShell child;

  Future<void> checkForUpdate({
    required String? title,
    required BuildContext context,
    required WidgetRef ref,
    required Future<AsyncValue<AppUpdateInfo?>> Function() updateCallback,
    required Toast? toast,
  }) async {
    final AsyncValue<AppUpdateInfo?> versionResult = await updateCallback();
    toast?.close();
    if (!context.mounted) return;
    versionResult.whenOrNull(
      data: (update) {
        if (update == null) return;
        final version = update.version;
        final dismissed = ref.read(dismissedUpdateVersionProvider);
        if (dismissed != null && dismissed.isNotEmpty) {
          Version? skipped;
          try {
            skipped = Version.parse(dismissed);
          } catch (_) {
            skipped = null;
          }
          if (skipped != null && version.compareTo(skipped) <= 0) return;
        }
        appUpdateDialog(
          title: title ?? kAppName,
          newRelease: "v${version.canonicalizedVersion}",
          context: context,
          toast: toast,
          appUpdate: update,
          onSkipChanged: (skip) => ref
              .read(dismissedUpdateVersionProvider.notifier)
              .update(skip ? version.canonicalizedVersion : ''),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final serverHosted = ref.watch(hostedWebProvider);
    final canManage = ref
        .watch(settledAccountAccessProvider)
        .allows(Enum$UserPermission.MANAGE_SETTINGS);
    final localServerEnabled = ref.watch(localServerEnabledProvider);
    final localServerRunning = ref.watch(
      localServerStateProvider.select((state) => state.isRunning),
    );
    final updateCheckReady = !localServerEnabled || localServerRunning;
    useEffect(() {
      if (!updateCheckReady) return null;
      final checker = UpdateAlertChecker(
        context,
        ProviderScope.containerOf(context, listen: false),
      );
      Future.microtask(checker.start);
      return checker.dispose;
    }, [serverHosted, canManage, updateCheckReady]);
    useEffect(() {
      Future.microtask(() async {
        final prefs = ref.read(sharedPreferencesProvider);
        if (prefs.getBool(DBKeys.einkOffer.name) != true) return;
        if (ref.read(eInkModeProvider) == true) {
          await prefs.setBool(DBKeys.einkOffer.name, false);
          return;
        }
        if (!context.mounted) return;
        final confirmed = await confirmAction(
          context,
          title: context.l10n.einkOfferTitle,
          message: context.l10n.einkOfferMessage,
          action: context.l10n.einkOfferTurnOn,
        );
        if (!context.mounted) return;
        await prefs.setBool(DBKeys.einkOffer.name, false);
        if (confirmed) {
          await ref.read(eInkModeProvider.notifier).turnOn();
        }
      });
      return null;
    }, const []);
    final messenger = serverHosted ? ScaffoldMessenger.maybeOf(context) : null;
    useEffect(() {
      if (!serverHosted) {
        if (isGooglePlayBuild) return null;
        if (ref.read(macOSAppUpdaterProvider).isAvailable) return null;
        if (!ref.read(checkForUpdatesOnLaunchProvider).ifNull(true)) {
          return null;
        }
        Future.microtask(() async {
          if (!context.mounted) return;
          await checkForUpdate(
            title: ref.read(packageInfoProvider).appName,
            context: context,
            ref: ref,
            updateCallback: ref.read(aboutRepositoryProvider).checkUpdate,
            toast: ref.read(toastProvider),
          );
        });
        return null;
      }

      // Widget subscriptions pause when About or Settings covers this shell.
      final container = ProviderScope.containerOf(context, listen: false);
      ScaffoldFeatureController<MaterialBanner, MaterialBannerClosedReason>?
      banner;
      bool active = true;
      final reloadSubscription = container.listen(
        webBuildReloadRequiredProvider,
        (previous, required) {
          if (!required || banner != null || messenger == null) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (active && context.mounted && banner == null) {
              banner = messenger.showMaterialBanner(
                webBuildReloadBanner(context),
              );
            }
          });
          WidgetsBinding.instance.ensureVisualUpdate();
        },
        fireImmediately: true,
      );
      void checkInstalledBuild() {
        container.read(webBuildReloadRequiredProvider.notifier).check();
      }

      checkInstalledBuild();
      final removeListeners = listenForWebUpdate(checkInstalledBuild);
      return () {
        active = false;
        removeListeners();
        reloadSubscription.close();
        if (messenger != null && messenger.mounted) banner?.close();
      };
    }, [serverHosted, messenger]);
    useEffect(() {
      Future.microtask(() {
        if (context.mounted) {
          maybeShowBasicAuthDeprecation(context: context, ref: ref);
        }
      });
      return null;
    }, const []);

    final lastAutoReadUpdateRunning = useRef<bool>(
      ref.read(updateRunningSocketProvider).value ?? false,
    );
    ref.listen(updateRunningSocketProvider, (_, next) {
      final running = next.value;
      if (running == null) return;
      if (lastAutoReadUpdateRunning.value && !running) {
        unawaited(
          ref
              .read(scanlatorAutoReadProvider.notifier)
              .reconcileAfterLibraryUpdate(),
        );
      }
      lastAutoReadUpdateRunning.value = running;
    });
    final didStartupAutoReadSweep = useRef(false);
    void maybeRunStartupAutoReadSweep() {
      if (didStartupAutoReadSweep.value) return;
      final mangas = ref.read(libraryMangaListProvider).value;
      if (mangas == null || mangas.isEmpty) return;
      didStartupAutoReadSweep.value = true;
      unawaited(
        ref
            .read(scanlatorAutoReadProvider.notifier)
            .reconcileAfterLibraryUpdate(),
      );
    }

    useEffect(() {
      Future.microtask(() {
        if (context.mounted) maybeRunStartupAutoReadSweep();
      });
      return null;
    }, const []);
    ref.listen(libraryMangaListProvider, (_, next) {
      if (next.hasValue && (next.value?.isNotEmpty ?? false)) {
        maybeRunStartupAutoReadSweep();
      }
    });

    final navBarScope = useFocusScopeNode(debugLabel: 'nav-bar');
    useEffect(() {
      final registry = ref.read(gamepadNavigationRegistryProvider);
      registry.navBarScope = navBarScope;
      return () {
        if (registry.navBarScope == navBarScope) {
          registry.navBarScope = null;
        }
      };
    }, [navBarScope]);

    final backgroundedAt = useRef<DateTime?>(null);
    useOnAppLifecycleStateChange((_, current) {
      if (current == AppLifecycleState.paused ||
          current == AppLifecycleState.hidden) {
        backgroundedAt.value ??= DateTime.now();
        return;
      }
      if (current != AppLifecycleState.resumed) return;
      final since = backgroundedAt.value;
      backgroundedAt.value = null;
      if (shouldRefreshLibraryOnResume(
        backgroundedAt: since,
        now: DateTime.now(),
        offline:
            ref.read(viewOfflineNowProvider) ||
            ref.read(serverUnreachableProvider),
        needsReauth: ref.read(needsReauthProvider),
      )) {
        ref.invalidate(updatesNewChapterCountProvider);
      }
    });
    final updatesBranch = StartScreen.updates.branchIndex;
    final previousBranch = useRef<int?>(null);
    useEffect(() {
      final previous = previousBranch.value;
      final isUpdates = child.currentIndex == updatesBranch;
      previousBranch.value = child.currentIndex;
      if (previous != null && (previous == updatesBranch) == isUpdates) {
        return null;
      }
      if (isUpdates || previous == null) {
        Future.microtask(() {
          if (context.mounted) {
            ref.read(updatesTabSelectedProvider.notifier).set(isUpdates);
          }
        });
        return null;
      }
      Future.microtask(() async {
        if (!context.mounted) return;
        if (!ref.read(viewOfflineNowProvider) &&
            !ref.read(serverUnreachableProvider) &&
            !ref.read(needsReauthProvider) &&
            !(ref.read(updateRunningSocketProvider).value ?? false)) {
          await ref
              .read(newChapterBadgeRepositoryProvider)
              .markSeen()
              .catchError((_) {});
        }
        if (!context.mounted || previousBranch.value == updatesBranch) return;
        ref.read(updatesTabSelectedProvider.notifier).set(false);
      });
      return null;
    }, [child.currentIndex]);

    // goBranch builds no back stack; Back from a non-home root must select the start screen.
    final homeBranch =
        (ref.watch(startScreenProvider) ?? StartScreen.library).branchIndex;
    void switchTo(int branch) {
      final activatedFromNavBar =
          navBarScope.hasFocus &&
          FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
      child.goBranch(branch, initialLocation: branch == child.currentIndex);
      ref
          .read(gamepadNavigationRegistryProvider)
          .notifyBranchChanged(focusContent: activatedFromNavBar);
    }

    // Use body context after Scaffold consumes keyboard insets; the banner already reserves the status bar.
    final updateBannerVisible = ref.watch(updateBannerVisibleProvider);
    final bannerVisible =
        updateBannerVisible ||
        ref.watch(accountStorageRecoveryProvider) != null;
    final content = bannerVisible
        ? Builder(
            builder: (context) => MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: child,
            ),
          )
        : child;

    final Widget scaffold;
    if (context.windowSizeClass >= WindowSizeClass.medium) {
      scaffold = Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        // Let content bleed behind the transparent gesture bar while respecting top/side cutouts.
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (showsMergedTopBar(context)) const DesktopTopBar(),
              // Move the keyed body across breakpoints without remounting scroll, focus or drafts.
              Expanded(
                key: const ValueKey('shellBody'),
                child: Row(
                  textDirection: effectiveNavigationRowDirection(
                    ref.watch(navigationSideProvider) ?? NavigationSide.system,
                  ),
                  children: [
                    FocusScope(
                      node: navBarScope,
                      child: BigScreenNavigationBar(
                        selectedIndex: child.currentIndex,
                        onDestinationSelected: switchTo,
                      ),
                    ),
                    // Root Scaffold for banners and snackbars: beside the rail, below the top bar.
                    Expanded(
                      child: Scaffold(
                        body: Column(
                          children: [
                            const UpdateProgressBanner(),
                            AccountStorageRecoveryBanner(
                              insetTop: !updateBannerVisible,
                            ),
                            Expanded(
                              child: DesktopPageFrame(
                                wrapsNavigator: true,
                                child: content,
                              ),
                            ),
                            const IncognitoBanner(),
                            _DualScreenLibraryBridge(
                              isUpdatesBranchActive: child.currentIndex == 1,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      final inSideColumn = SideColumnSlot.maybeOf(context) != null;
      scaffold = Scaffold(
        body: Column(
          children: [
            const UpdateProgressBanner(),
            AccountStorageRecoveryBanner(insetTop: !updateBannerVisible),
            Expanded(child: content),
            const IncognitoBanner(),
            _DualScreenLibraryBridge(
              isUpdatesBranchActive: child.currentIndex == 1,
            ),
            if (inSideColumn)
              SideColumnPortal(
                child: BigScreenNavigationBar(
                  selectedIndex: child.currentIndex,
                  onDestinationSelected: switchTo,
                  inSideColumn: true,
                ),
              ),
          ],
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
        bottomNavigationBar: inSideColumn
            ? null
            : FocusScope(
                node: navBarScope,
                child: SmallScreenNavigationBar(
                  selectedIndex: child.currentIndex,
                  onDestinationSelected: switchTo,
                ),
              ),
      );
    }

    // go_router 14.x skips shell PopScope at branch roots; intercept the manifest-enabled legacy Back path.
    return BackButtonListener(
      onBackButtonPressed: () async {
        if (child.currentIndex != homeBranch &&
            !GoRouter.of(context).canPop()) {
          child.goBranch(homeBranch);
          ref.read(gamepadNavigationRegistryProvider).notifyBranchChanged();
          return true; // handled — do not exit
        }
        return false;
      },
      child: scaffold,
    );
  }
}

String _formatRelativeUpdateTime(DateTime fetchedAt, DateTime now) {
  final diff = now.difference(fetchedAt);
  if (diff.isNegative || diff.inMinutes < 1) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays == 1) return 'Yesterday';
  if (diff.inDays < 14) return '${diff.inDays}d ago';
  if (diff.inDays < 60) return '${diff.inDays ~/ 7}w ago';
  return '${diff.inDays ~/ 30}mo ago';
}

String _formatMangaStatus(Enum$MangaStatus status) => switch (status) {
  Enum$MangaStatus.ONGOING => 'Ongoing',
  Enum$MangaStatus.COMPLETED => 'Completed',
  Enum$MangaStatus.LICENSED => 'Licensed',
  Enum$MangaStatus.PUBLISHING_FINISHED => 'Finished',
  Enum$MangaStatus.CANCELLED => 'Cancelled',
  Enum$MangaStatus.ON_HIATUS => 'On Hiatus',
  _ => '',
};

String _cleanSynopsis(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Selects the latest-updated library series that still have unread new chapters.
/// Once the new chapter(s) are read (either `unreadCount == 0` or the latest
/// fetched chapter itself has been read), the series drops out and the next
/// latest-updated unread series takes its slot.
@visibleForTesting
List<DualScreenFreshUpdateItem> buildDualScreenFreshUpdates({
  required List<MangaDto> libraryMangas,
  required Set<int> readChapterIds,
  Map<int, String> coverPaths = const {},
  DateTime? now,
  int limit = 3,
}) {
  final clock = now ?? DateTime.now();
  final candidates = <({MangaDto manga, DateTime fetchedAt, int latestId})>[];
  for (final m in libraryMangas) {
    if (m.user.unreadCount <= 0) continue;
    final latest = m.latestFetchedChapter;
    if (latest == null) continue;
    final fetchedAt = latest.fetchedAt.parseTimestamp;
    if (fetchedAt == null) continue;
    final lastRead = m.user.lastReadChapter;
    if (lastRead != null && lastRead.id == latest.id && lastRead.user.isRead) {
      continue;
    }
    if (readChapterIds.contains(latest.id)) continue;
    candidates.add((manga: m, fetchedAt: fetchedAt, latestId: latest.id));
  }

  candidates.sort((a, b) {
    final cmp = b.fetchedAt.compareTo(a.fetchedAt);
    if (cmp != 0) return cmp;
    return b.manga.id.compareTo(a.manga.id);
  });

  return [
    for (final c in candidates.take(limit))
      DualScreenFreshUpdateItem(
        mangaId: c.manga.id,
        chapterId:
            c.manga.user.firstUnreadChapter?.id ??
            (c.manga.user.unreadCount == 1 ? c.latestId : null),
        mangaTitle: c.manga.title,
        unreadCount: c.manga.user.unreadCount,
        updatedLabel: _formatRelativeUpdateTime(c.fetchedAt, clock),
        coverPath: coverPaths[c.manga.id],
      ),
  ];
}

DualScreenSpotlightItem _buildSpotlightItem({
  required MangaDto manga,
  required bool isHighlighted,
  required String? coverPath,
  DualScreenRecentItem? matchingRecent,
}) {
  final statusText = _formatMangaStatus(manga.status);
  final unread = manga.user.unreadCount;
  final unreadText = unread > 0
      ? '$unread unread'
      : (manga.chapters.totalCount > 0 ? 'Caught up' : '');
  final progressText = manga.chapters.totalCount > 0 && manga.hasStartedReading
      ? '${manga.readChapterCount}/${manga.chapters.totalCount} read'
      : '';
  final sourceName = (manga.source?.displayName ?? manga.source?.name ?? '')
      .trim();
  final subtitleParts = [
    if (unreadText.isNotEmpty) unreadText,
    if (progressText.isNotEmpty) progressText,
    if (statusText.isNotEmpty) statusText,
    if (sourceName.isNotEmpty) sourceName,
  ];
  final genres = [
    for (final g in manga.genre)
      if (g.trim().isNotEmpty) g.trim(),
  ].take(3).toList();

  final hasStarted = manga.hasStartedReading;
  final resolved = resolveQuickResumeChapterId(manga);
  final int? resumeChapterId;
  final String resumeLabel;
  if (resolved != null) {
    resumeChapterId = resolved;
    resumeLabel = hasStarted ? 'Resume' : 'Start';
  } else if (matchingRecent != null) {
    resumeChapterId = matchingRecent.chapterId;
    resumeLabel = 'Resume';
  } else {
    resumeChapterId = null;
    resumeLabel = 'Open';
  }

  return DualScreenSpotlightItem(
    mangaId: manga.id,
    title: manga.title,
    subtitle: subtitleParts.join('  •  '),
    genres: genres,
    description: _cleanSynopsis(manga.description),
    coverPath: coverPath,
    resumeChapterId: resumeChapterId,
    resumeLabel: resumeLabel,
    isHighlighted: isHighlighted,
  );
}

/// Isolated leaf widget that syncs the Cover-Art Spotlight, Continue Reading /
/// Fresh Updates cover shelf (or Catch-up Chapters/Info deck), and live Download
/// Bar to the AYN Thor bottom screen without forcing [NavigationShellScreen] to
/// rebuild on library/download ticks.
class _DualScreenLibraryBridge extends HookConsumerWidget {
  const _DualScreenLibraryBridge({required this.isUpdatesBranchActive});

  final bool isUpdatesBranchActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dualScreenEnabled = ref.watch(dualScreenReaderProvider).ifNull(true);
    final dualScreenShowing = useValueListenable(
      DualScreenService.instance.activePresentation,
    );
    final libraryFocusedManga = useValueListenable(
      DualScreenService.instance.focusedManga,
    );
    final catchUpFocusedManga = useValueListenable(
      DualScreenService.instance.catchUpFocusedManga,
    );
    final updatesCatchUpSelected = useValueListenable(
      DualScreenService.instance.updatesCatchUpSelected,
    );

    final coverPathsRef = useRef(<int, String>{});
    final inFlightCoversRef = useRef(<int>{});
    final coverTick = useState(0);
    final downloadBatchTrackerRef = useRef(DownloadBatchTracker());

    final storedChaptersCacheRef = useRef(
      <int, ({String sig, List<ChapterDto> chapters})>{},
    );
    final storedChaptersTick = useState(0);
    final loadingChaptersMangaIdRef = useRef<int?>(null);

    useEffect(() {
      if (!dualScreenEnabled) {
        unawaited(DualScreenService.instance.deactivate());
        return null;
      }
      unawaited(DualScreenService.instance.activate());
      final cb = DualScreenCallbacks(
        onOpenChapter: (mangaId, chapterId) {
          if (!context.mounted) return;
          var targetChapterId = chapterId;
          final libraryManga = ref
              .read(libraryMangaListProvider)
              .value
              ?.where((m) => m.id == mangaId)
              .firstOrNull;
          if (DualScreenService.instance.updatesCatchUpSelected.value &&
              libraryManga != null) {
            DualScreenService.instance.reportCatchUpFocusedManga(libraryManga);
          }
          // If the tapped recent chapter was already completed, prefer the
          // series's first unread chapter when already known in memory.
          final history = ref.read(readingHistoryProvider).value;
          final matched = history
              ?.where((h) => h.manga.id == mangaId && h.id == chapterId)
              .firstOrNull;
          if (matched != null && matched.user.isRead) {
            final nextUnread = libraryManga?.user.firstUnreadChapter;
            if (nextUnread != null) {
              targetChapterId = nextUnread.id;
            }
          }
          final location = ReaderRoute(
            mangaId: mangaId,
            chapterId: targetChapterId,
            showReaderLayoutAnimation: true,
          ).location;
          unawaited(ref.read(routerConfigProvider).push(location));
        },
        onOpenRandomManga: () {
          if (!context.mounted) return;
          final list = ref.read(libraryMangaListProvider).value;
          if (list == null || list.isEmpty) return;
          final unreadPool = list
              .where((m) => m.user.unreadCount.isGreaterThan(0))
              .toList();
          final pool = unreadPool.isNotEmpty ? unreadPool : list;
          final picked = pool[math.Random().nextInt(pool.length)];
          final location = MangaRoute(mangaId: picked.id).location;
          unawaited(ref.read(routerConfigProvider).push(location));
        },
        onOpenManga: (mangaId) {
          if (!context.mounted) return;
          if (DualScreenService.instance.updatesCatchUpSelected.value) {
            final libraryManga = ref
                .read(libraryMangaListProvider)
                .value
                ?.where((m) => m.id == mangaId)
                .firstOrNull;
            if (libraryManga != null) {
              DualScreenService.instance.reportCatchUpFocusedManga(
                libraryManga,
              );
            }
          }
          final location = MangaRoute(mangaId: mangaId).location;
          unawaited(ref.read(routerConfigProvider).push(location));
        },
        onTriggerLibraryUpdate: () {
          if (!context.mounted) return;
          final progress = ref.read(updateProgressSocketProvider);
          final running = (progress.value?.isUpdateChecking).ifNull();
          toggleLibraryUpdate(ref, running);
        },
        onToggleDownloads: () {
          if (!context.mounted) return;
          final runState = ref.read(downloaderRunStateProvider);
          final repo = ref.read(downloadsRepositoryProvider);
          if (runState == Enum$DownloaderState.STARTED) {
            unawaited(repo.stopDownloads());
          } else {
            unawaited(repo.startDownloads());
          }
        },
        onOpenDownloads: () {
          if (!context.mounted) return;
          const DownloadsRoute().go(context);
          ref.read(gamepadNavigationRegistryProvider).notifyBranchChanged();
        },
      );
      DualScreenService.instance.attachCallbacks(cb);
      return () => DualScreenService.instance.detachCallbacks(cb);
    }, [dualScreenEnabled]);

    // Only watch library/history/updates/downloads when the secondary presentation is active.
    final active = dualScreenEnabled && dualScreenShowing;
    final inCatchUpMode =
        active && isUpdatesBranchActive && updatesCatchUpSelected;
    final focusedManga = inCatchUpMode
        ? catchUpFocusedManga
        : libraryFocusedManga;
    final libraryMangas = active
        ? ref.watch(libraryMangaListProvider).value
        : null;
    final historyItems = active
        ? ref.watch(readingHistoryProvider).value
        : null;
    final updateProgress = active
        ? ref.watch(updateProgressSocketProvider).value
        : null;
    final downloadsMap = active ? ref.watch(downloadsMapProvider) : null;
    final downloaderRunState = active
        ? ref.watch(downloaderRunStateProvider)
        : null;
    final catchUpSections = inCatchUpMode
        ? ref.watch(catchUpSectionsProvider).value
        : null;
    final categories = inCatchUpMode
        ? ref.watch(categoryControllerProvider).value
        : null;
    final defaultCategoryId = inCatchUpMode
        ? (ref.watch(settledDefaultCategoryIdProvider) ?? 0)
        : 0;
    final showGamepadPrompts = ref.watch(gamepadPromptsVisibleProvider);

    final cs = Theme.of(context).colorScheme;
    final bgArgb = cs.surface.toARGB32();
    final surfaceArgb = cs.surfaceContainerHighest.toARGB32();
    final textArgb = cs.onSurface.toARGB32();
    final accentArgb = cs.primary.toARGB32();

    final isUpdating = (updateProgress?.isUpdateChecking).ifNull();
    final updateProgressLabel = isUpdating && (updateProgress?.total ?? 0) > 0
        ? '${updateProgress?.updateChecked ?? 0}/${updateProgress?.total ?? 0}'
        : '';

    Future<void> ensureCoverCached({
      required int mangaId,
      required String thumb,
      required String? coverVersion,
    }) async {
      if (thumb.isBlank) return;
      if (coverPathsRef.value.containsKey(mangaId)) return;
      if (!inFlightCoversRef.value.add(mangaId)) return;
      try {
        final baseUrl = ref.read(serverUrlProvider);
        final port = ref.read(serverPortProvider);
        final addPort = ref.read(serverPortToggleProvider).ifNull();
        final url = serverFileUrl(
          path: thumb,
          baseUrl: baseUrl,
          port: port,
          addPort: addPort,
          appendApiToUrl: false,
        );
        if (url.isEmpty) return;
        final external = isExternalImageUrl(
          imageUrl: thumb,
          baseUrl: baseUrl,
          port: port,
          addPort: addPort,
        );
        final auth = ref.read(authCredentialsStoreProvider.notifier);
        final authType = ref.read(authTypeKeyProvider);
        final credentials = ref.read(authCredentialsStoreProvider).value;
        final cacheKey = external
            ? url
            : accountImageCacheKey(
                url,
                authType: authType,
                store: auth,
                credentials: credentials,
                coverVersion: coverVersion,
              );
        final manager = ref.read(coverCacheManagerProvider);
        var fileInfo = await manager.getFileFromCache(cacheKey);
        if (fileInfo == null) {
          final effAuth = external ? null : authType;
          final basicToken = external
              ? null
              : ref.read(credentialsProvider).value;
          final creds = external ? null : credentials;
          Map<String, String>? headers;
          if (effAuth == AuthType.basic && basicToken != null) {
            headers = {'Authorization': basicToken};
          } else if (effAuth == AuthType.simpleLogin) {
            headers = creds?.simpleLoginCookieHeader;
          }
          final serverCustomHeaders =
              ref.read(customHttpHeadersProvider).value ?? const {};
          if (!external && serverCustomHeaders.isNotEmpty) {
            headers = applyCustomHeaders(
              Map<String, String>.from(headers ?? const {}),
              serverCustomHeaders,
            );
          }
          final uiToken = effAuth == AuthType.uiLogin
              ? creds?.uiAccessToken
              : null;
          headers = withUiLoginImageAuth(headers, uiToken);
          final fetchUrl = uiLoginImageUrl(url, uiToken);
          fileInfo = await manager.downloadFile(
            fetchUrl,
            key: cacheKey,
            authHeaders: headers,
          );
        }
        final path = fileInfo.file.path;
        if (context.mounted && coverPathsRef.value[mangaId] != path) {
          coverPathsRef.value[mangaId] = path;
          coverTick.value++;
        }
      } catch (_) {
      } finally {
        inFlightCoversRef.value.remove(mangaId);
      }
    }

    // Resolve Catch-up spotlight target so we can debounce chapter loading for it.
    MangaDto? catchUpSpotlightManga;
    if (inCatchUpMode) {
      final list = libraryMangas ?? const <MangaDto>[];
      final libraryById = {for (final m in list) m.id: m};
      final focusedValid =
          focusedManga != null &&
          (catchUpSections == null ||
              catchUpSections.containsManga(focusedManga.id));
      if (focusedValid) {
        catchUpSpotlightManga = libraryById[focusedManga.id] ?? focusedManga;
      } else if (catchUpSections != null &&
          catchUpSections.caughtUpNewReleases.isNotEmpty) {
        catchUpSpotlightManga = catchUpSections.caughtUpNewReleases.first.manga;
      } else if (catchUpSections != null &&
          catchUpSections.continueReading.isNotEmpty) {
        catchUpSpotlightManga = catchUpSections.continueReading.first.manga;
      }
    }

    final catchUpChapterSig = catchUpSpotlightManga == null
        ? null
        : '${catchUpSpotlightManga.user.unreadCount}:'
              '${catchUpSpotlightManga.readChapterCount}:'
              '${catchUpSpotlightManga.latestFetchedChapter?.id ?? 0}';

    useEffect(() {
      if (!inCatchUpMode ||
          catchUpSpotlightManga == null ||
          catchUpChapterSig == null) {
        return null;
      }
      final targetId = catchUpSpotlightManga.id;
      final existing = storedChaptersCacheRef.value[targetId];
      if (existing != null && existing.sig == catchUpChapterSig) {
        return null;
      }

      var cancelled = false;
      final timer = Timer(const Duration(milliseconds: 120), () async {
        if (cancelled || !context.mounted) return;
        loadingChaptersMangaIdRef.value = targetId;
        storedChaptersTick.value++;
        try {
          List<ChapterDto>? chapters;
          try {
            chapters = await ref
                .read(mangaBookRepositoryProvider)
                .getStoredChapterList(targetId);
          } catch (_) {
            chapters = null;
          }
          if (chapters == null) {
            final offlineDb = ref.read(offlineReadDatabaseProvider);
            if (offlineDb != null) {
              final rows = await offlineDb.chaptersForManga(targetId);
              chapters = [for (final c in rows) offlineChapterToDto(c)];
            }
          }
          if (cancelled || !context.mounted) return;
          storedChaptersCacheRef.value[targetId] = (
            sig: catchUpChapterSig,
            chapters: chapters ?? const <ChapterDto>[],
          );
        } finally {
          if (loadingChaptersMangaIdRef.value == targetId) {
            loadingChaptersMangaIdRef.value = null;
          }
          if (!cancelled && context.mounted) {
            storedChaptersTick.value++;
          }
        }
      });

      return () {
        cancelled = true;
        timer.cancel();
      };
    }, [inCatchUpMode, catchUpSpotlightManga?.id, catchUpChapterSig]);

    useEffect(
      () {
        if (!active) return null;
        final list = libraryMangas ?? const <MangaDto>[];
        final history = historyItems ?? const <HistoryItemDto>[];
        final totalManga = list.length;
        final now = DateTime.now();

        final readTodayCount = history
            .where((h) => h.isReadToday && h.user.isRead)
            .length;
        final readChapterIds = {
          for (final h in history)
            if (h.user.isRead) h.id,
        };

        final libraryById = {for (final m in list) m.id: m};
        final coverPaths = coverPathsRef.value;

        final freshUpdates = buildDualScreenFreshUpdates(
          libraryMangas: list,
          readChapterIds: readChapterIds,
          coverPaths: coverPaths,
          now: now,
          limit: 8,
        );

        final seenMangaIds = <int>{};
        final recent = <DualScreenRecentItem>[];
        final coversToResolve = <({int id, String thumb, String? version})>[];
        for (final item in history) {
          if (!seenMangaIds.add(item.manga.id)) continue;
          final libManga = libraryById[item.manga.id];
          final unreadCount =
              libManga?.user.unreadCount ?? item.manga.user.unreadCount;
          if (unreadCount <= 0) continue;
          final lastPage = item.user.lastPageRead;
          final pageCount = item.pageCount;
          final double progressFraction;
          final String progressLabel;
          if (item.user.isRead) {
            progressFraction = 0.0;
            progressLabel = '$unreadCount unread';
          } else if (lastPage > 0 && pageCount > 0) {
            progressFraction = ((lastPage + 1) / pageCount).clamp(0.0, 1.0);
            progressLabel = 'p.${lastPage + 1}/$pageCount';
          } else if (lastPage > 0) {
            progressFraction = 0.0;
            progressLabel = 'p.${lastPage + 1}';
          } else {
            progressFraction = 0.0;
            progressLabel = '$unreadCount unread';
          }
          recent.add(
            DualScreenRecentItem(
              mangaId: item.manga.id,
              chapterId: item.id,
              mangaTitle: item.manga.title,
              chapterName: item.name,
              progressLabel: progressLabel,
              unreadCount: unreadCount,
              progressFraction: progressFraction,
              coverPath: coverPaths[item.manga.id],
            ),
          );
          if (!coverPaths.containsKey(item.manga.id)) {
            coversToResolve.add((
              id: item.manga.id,
              thumb: libManga?.displayCoverUrl ?? item.manga.displayCoverUrl,
              version: libManga?.coverVersion ?? item.manga.coverVersion,
            ));
          }
          if (recent.length >= 8) break;
        }

        for (final f in freshUpdates) {
          if (!coverPaths.containsKey(f.mangaId)) {
            final m = libraryById[f.mangaId];
            if (m != null) {
              coversToResolve.add((
                id: m.id,
                thumb: m.displayCoverUrl,
                version: m.coverVersion,
              ));
            }
          }
        }

        // Spotlight: live highlighted manga (or fallback to Catch-up top entry / #1 Continue Reading).
        MangaDto? spotlightManga;
        var isHighlighted = false;
        final catchUpFocusedValid =
            focusedManga != null &&
            (!inCatchUpMode ||
                catchUpSections == null ||
                catchUpSections.containsManga(focusedManga.id));
        if (catchUpFocusedValid) {
          spotlightManga = libraryById[focusedManga.id] ?? focusedManga;
          isHighlighted = true;
        } else if (inCatchUpMode) {
          if (catchUpSections != null &&
              catchUpSections.caughtUpNewReleases.isNotEmpty) {
            spotlightManga = catchUpSections.caughtUpNewReleases.first.manga;
          } else if (catchUpSections != null &&
              catchUpSections.continueReading.isNotEmpty) {
            spotlightManga = catchUpSections.continueReading.first.manga;
          }
        } else if (recent.isNotEmpty) {
          spotlightManga = libraryById[recent.first.mangaId];
        } else if (freshUpdates.isNotEmpty) {
          spotlightManga = libraryById[freshUpdates.first.mangaId];
        } else if (list.isNotEmpty) {
          spotlightManga = list.first;
        }

        DualScreenSpotlightItem? spotlight;
        if (spotlightManga != null) {
          if (!coverPaths.containsKey(spotlightManga.id)) {
            coversToResolve.add((
              id: spotlightManga.id,
              thumb: spotlightManga.displayCoverUrl,
              version: spotlightManga.coverVersion,
            ));
          }
          final matchingRecent = recent
              .where((r) => r.mangaId == spotlightManga!.id)
              .firstOrNull;
          spotlight = _buildSpotlightItem(
            manga: spotlightManga,
            isHighlighted: isHighlighted,
            coverPath: coverPaths[spotlightManga.id],
            matchingRecent: matchingRecent,
          );
        }

        // Focused Catch-up companion state (replaces Continue Reading shelf on 2nd screen).
        DualScreenCatchUpContext? catchUpContext;
        if (inCatchUpMode) {
          final String summaryLabel;
          if (catchUpSections == null) {
            summaryLabel = '';
          } else {
            final inProgressCount = catchUpSections.caughtUpNewReleases
                .where((e) => e.isRecentInProgress)
                .length;
            final newOnlyCount =
                catchUpSections.caughtUpNewReleases.length - inProgressCount;
            summaryLabel = inProgressCount > 0
                ? '$inProgressCount in progress  •  $newOnlyCount new  •  '
                      '${catchUpSections.continueReading.length} continue'
                : '${catchUpSections.caughtUpNewReleases.length} caught up  •  '
                      '${catchUpSections.continueReading.length} continue';
          }

          CatchUpEntry? matchingEntry;
          if (spotlightManga != null && catchUpSections != null) {
            matchingEntry =
                catchUpSections.caughtUpNewReleases
                    .where((e) => e.manga.id == spotlightManga!.id)
                    .firstOrNull ??
                catchUpSections.continueReading
                    .where((e) => e.manga.id == spotlightManga!.id)
                    .firstOrNull;
          }

          if (spotlightManga == null) {
            catchUpContext = DualScreenCatchUpContext(
              summaryLabel: summaryLabel,
              statusLabel: '',
              lastReadLabel: '',
              latestDropLabel: '',
              authorLabel: '',
              categoryNames: const [],
              allGenres: const [],
              fullDescription: '',
              chaptersLoading: false,
              chapters: const [],
              newChapterIds: const [],
            );
          } else {
            final lastReadAt =
                matchingEntry?.lastReadAt ??
                spotlightManga
                    .user
                    .lastReadChapter
                    ?.user
                    .lastReadAt
                    .parseTimestamp;
            final fetchedAt =
                matchingEntry?.latestFetchedAt ??
                spotlightManga.latestFetchedChapter?.fetchedAt.parseTimestamp;
            final unread = spotlightManga.user.unreadCount;
            final String statusLabel;
            if (matchingEntry != null && matchingEntry.isRecentInProgress) {
              final page = matchingEntry.inProgressPage;
              final base = page != null
                  ? 'In progress • p.$page'
                  : 'In progress';
              statusLabel = matchingEntry.newSinceLastRead > 0
                  ? '$base (+${matchingEntry.newSinceLastRead} new)'
                  : base;
            } else if (matchingEntry != null &&
                matchingEntry.wasCaughtUpBeforeNewReleases) {
              statusLabel = '+${matchingEntry.newSinceLastRead} new';
            } else if (matchingEntry != null &&
                matchingEntry.newSinceLastRead > 0) {
              final pageSuffix =
                  matchingEntry.isInProgress &&
                      matchingEntry.inProgressPage != null
                  ? ' • p.${matchingEntry.inProgressPage}'
                  : '';
              statusLabel =
                  '$unread unread (+${matchingEntry.newSinceLastRead} new)$pageSuffix';
            } else if (unread > 0) {
              final pageSuffix =
                  matchingEntry != null &&
                      matchingEntry.isInProgress &&
                      matchingEntry.inProgressPage != null
                  ? ' • p.${matchingEntry.inProgressPage}'
                  : '';
              statusLabel = '$unread unread$pageSuffix';
            } else if (spotlightManga.chapters.totalCount > 0) {
              statusLabel = 'Caught up';
            } else {
              statusLabel = '';
            }

            final author = spotlightManga.author?.trim() ?? '';
            final artist = spotlightManga.artist?.trim() ?? '';
            final authorParts = [
              if (author.isNotEmpty) author,
              if (artist.isNotEmpty && artist != author) artist,
            ];

            final categoryNameById = {
              for (final c in categories ?? const <CategoryDto>[]) c.id: c.name,
            };
            final categoryNames = [
              for (final id in effectiveMangaCategoryIds(
                spotlightManga,
                defaultCategoryId: defaultCategoryId,
              ))
                if (categoryNameById[id] case final name?
                    when name.trim().isNotEmpty)
                  name.trim(),
            ];

            final allGenres = [
              for (final g in spotlightManga.genre)
                if (g.trim().isNotEmpty) g.trim(),
            ];

            final fullDescription = (spotlightManga.description ?? '')
                .replaceAll('\r\n', '\n')
                .trim();

            final expectedSig =
                '${spotlightManga.user.unreadCount}:'
                '${spotlightManga.readChapterCount}:'
                '${spotlightManga.latestFetchedChapter?.id ?? 0}';
            final cached = storedChaptersCacheRef.value[spotlightManga.id];
            final hasFreshChapters =
                cached != null && cached.sig == expectedSig;
            final chaptersLoading =
                !hasFreshChapters &&
                (loadingChaptersMangaIdRef.value == spotlightManga.id ||
                    spotlightManga.user.unreadCount > 0);

            final rawChapters = cached?.chapters ?? const <ChapterDto>[];
            final unreadChapters = [
              for (final ch in rawChapters)
                if (!ch.user.isRead.ifNull()) ch,
            ]..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder));
            final limitedUnread = unreadChapters.take(80).toList();
            final nextUnreadId =
                resolveQuickResumeChapterId(spotlightManga) ??
                limitedUnread.firstOrNull?.id;
            final newChapterIds = <int>[
              if (lastReadAt != null)
                for (final ch in limitedUnread)
                  if (ch.fetchedAt.parseTimestamp?.isAfter(lastReadAt) == true)
                    ch.id,
            ];

            final chapterEntries = [
              for (final ch in limitedUnread)
                DualScreenChapterEntry(
                  id: ch.id,
                  name: ch.name,
                  scanlator: ch.scanlator,
                  releaseDate: formatChapterReleaseDate(context, ch.uploadDate),
                  isRead: ch.user.isRead.ifNull(),
                  isBookmarked: ch.user.isBookmarked.ifNull(),
                  isDownloaded: ch.user.isDownloaded.ifNull(),
                  lastPageRead: ch.user.lastPageRead.ifNull(),
                  pageCount: ch.pageCount.ifNull(),
                  isCurrent: ch.id == nextUnreadId,
                ),
            ];

            catchUpContext = DualScreenCatchUpContext(
              summaryLabel: summaryLabel,
              statusLabel: statusLabel,
              lastReadLabel: lastReadAt != null
                  ? 'Read ${_formatRelativeUpdateTime(lastReadAt, now)}'
                  : '',
              latestDropLabel: fetchedAt != null
                  ? 'Drop ${_formatRelativeUpdateTime(fetchedAt, now)}'
                  : '',
              authorLabel: authorParts.join(' • '),
              categoryNames: categoryNames,
              allGenres: allGenres,
              fullDescription: fullDescription,
              chaptersLoading: chaptersLoading,
              chapters: chapterEntries,
              newChapterIds: newChapterIds,
            );
          }
        }

        // Active download queue summary (swapped dual-track bar: big = chapter, hairline = overall).
        final queueValues = (downloadsMap?.values.toList() ?? const [])
          ..sort((a, b) => a.position.compareTo(b.position));
        DualScreenDownloadSummary? downloadSummary;
        if (queueValues.isEmpty) {
          downloadBatchTrackerRef.value.update(
            currentIds: const {},
            currentChapterProgress: 0.0,
          );
        } else {
          final activeItem =
              queueValues
                  .where((d) => d.state == Enum$DownloadState.DOWNLOADING)
                  .firstOrNull ??
              queueValues.first;
          final chapterProgress = activeItem.progress.clamp(0.0, 1.0);
          final batch = downloadBatchTrackerRef.value.update(
            currentIds: {for (final d in queueValues) d.chapter.id},
            currentChapterProgress: chapterProgress,
          );
          final running =
              downloaderRunState == Enum$DownloaderState.STARTED ||
              activeItem.state == Enum$DownloadState.DOWNLOADING;
          downloadSummary = DualScreenDownloadSummary(
            isRunning: running,
            currentMangaTitle: activeItem.manga.title,
            currentChapterName: activeItem.chapter.name,
            chapterProgress: chapterProgress,
            overallProgress: batch.overallProgress,
            completedCount: batch.completed,
            totalCount: batch.total,
            remainingCount: queueValues.length,
          );
        }

        // Kick off non-blocking cover resolution for any missing thumbnails.
        for (final req in coversToResolve) {
          unawaited(
            ensureCoverCached(
              mangaId: req.id,
              thumb: req.thumb,
              coverVersion: req.version,
            ),
          );
        }

        unawaited(
          DualScreenService.instance.updateLibraryState(
            totalManga: totalManga,
            readTodayCount: readTodayCount,
            isUpdating: isUpdating,
            updateProgressLabel: updateProgressLabel,
            spotlight: spotlight,
            freshUpdates: freshUpdates,
            recentItems: recent,
            downloadSummary: downloadSummary,
            catchUpContext: catchUpContext,
            showGamepadPrompts: showGamepadPrompts,
            backgroundColorArgb: bgArgb,
            surfaceColorArgb: surfaceArgb,
            textColorArgb: textArgb,
            accentColorArgb: accentArgb,
          ),
        );
        return null;
      },
      [
        active,
        inCatchUpMode,
        libraryMangas,
        historyItems,
        focusedManga,
        catchUpSections,
        categories,
        defaultCategoryId,
        storedChaptersTick.value,
        isUpdating,
        updateProgressLabel,
        downloadsMap,
        downloaderRunState,
        showGamepadPrompts,
        coverTick.value,
        bgArgb,
        surfaceArgb,
        textArgb,
        accentArgb,
      ],
    );

    return const SizedBox.shrink();
  }
}
