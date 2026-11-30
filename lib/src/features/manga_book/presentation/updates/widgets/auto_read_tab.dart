// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:gap/gap.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../constants/app_sizes.dart';
import '../../../../../routes/router_config.dart';
import '../../../../../utils/extensions/custom_extensions.dart';
import '../../../../../utils/misc/toast/toast.dart';
import '../../../../../widgets/desktop/desktop_page_frame.dart';
import '../../../../../widgets/emoticons.dart';
import '../../../../../widgets/server_image.dart';
import '../../../../hotkeys/presentation/gamepad_navigation.dart';
import '../../../domain/updates/auto_read_log_entry.dart';
import '../../manga_details/controller/scanlator_dedup.dart';
import '../controller/scanlator_auto_read_controller.dart';

final _chapterNumFmt = NumberFormat('#.###', 'en_US');

class AutoReadTab extends ConsumerWidget {
  const AutoReadTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(scanlatorAutoReadProvider);
    final notifier = ref.read(scanlatorAutoReadProvider.notifier);
    final cs = Theme.of(context).colorScheme;

    Future<void> runScan() async {
      final count = await notifier.scanLibraryDuplicates();
      if (!context.mounted) return;
      ref
          .read(toastProvider)
          ?.show(
            count > 0
                ? 'Marked $count duplicate ${count == 1 ? 'chapter' : 'chapters'} read'
                : 'No unread duplicate chapters found',
          );
    }

    Future<void> confirmClear() async {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Clear auto-read log?'),
          content: const Text(
            'This removes entries from the log. Chapters already marked read stay read, and undone chapters remain excluded.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Clear'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await notifier.clearLog();
      }
    }

    final entries = state.entries;

    return RefreshIndicator(
      onRefresh: () async => notifier.reconcileAfterLibraryUpdate(),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: _AutoReadHeaderBar(
              state: state,
              onScanLibrary: runScan,
              onClearLog: entries.isNotEmpty ? confirmClear : null,
            ),
          ),
          if (entries.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Emoticons(
                title: 'No auto-marked chapters yet',
                subTitle:
                    'When another scanlation group uploads a chapter you have already read (or split parts like 2.1 & 2.2), it will be marked read automatically and logged here.',
                button: FilledButton.tonalIcon(
                  onPressed: state.isScanning ? null : runScan,
                  icon: const Icon(FluentIcons.search_24_regular, size: 18),
                  label: const Text('Scan library now'),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 16),
              sliver: SliverList.separated(
                itemCount: entries.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  indent: 84,
                  endIndent: 16,
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
                itemBuilder: (context, index) =>
                    _AutoReadLogTile(entry: entries[index]),
              ),
            ),
        ],
      ),
    );
  }
}

class _AutoReadHeaderBar extends StatelessWidget {
  const _AutoReadHeaderBar({
    required this.state,
    required this.onScanLibrary,
    required this.onClearLog,
  });

  final ScanlatorAutoReadState state;
  final VoidCallback onScanLibrary;
  final VoidCallback? onClearLog;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final progressLabel = state.isScanning
        ? (state.totalToScan > 0
              ? 'Scanning ${state.scannedCount}/${state.totalToScan}...'
              : 'Scanning...')
        : 'Scan library';

    return GamepadHeaderChrome(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          16,
          10,
          16,
          8,
        ).onDesktopPageLine(context, top: true),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    state.entries.isEmpty
                        ? 'Automatic duplicate scanlator sync'
                        : '${state.activeCount} auto-marked read'
                              '${state.entries.length > state.activeCount ? ' · ${state.entries.length - state.activeCount} undone' : ''}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (onClearLog != null)
                  TextButton(
                    onPressed: onClearLog,
                    child: const Text('Clear'),
                  ),
                const Gap(4),
                FilledButton.tonalIcon(
                  onPressed: state.isScanning ? null : onScanLibrary,
                  icon: state.isScanning
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(FluentIcons.arrow_sync_24_regular, size: 16),
                  label: Text(progressLabel),
                ),
              ],
            ),
            if (state.isScanning && state.totalToScan > 0) ...[
              const Gap(8),
              LinearProgressIndicator(
                value: state.scannedCount / state.totalToScan,
                borderRadius: BorderRadius.circular(4),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AutoReadLogTile extends ConsumerWidget {
  const _AutoReadLogTile({required this.entry});

  final AutoReadLogEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final notifier = ref.read(scanlatorAutoReadProvider.notifier);

    final chapterNumLabel =
        entry.chapterNumber >= 0 && entry.chapterNumber.isFinite
        ? 'Ch. ${_chapterNumFmt.format(entry.chapterNumber)}'
        : entry.chapterName;
    final scanlator = entry.chapterScanlator?.trim().isNotEmpty == true
        ? entry.chapterScanlator!.trim()
        : 'Unknown group';
    final markedTimeAgo = entry.markedAtMs.toTimeAgo(context);

    final kindLabel = switch (entry.matchKind) {
      ScanlatorMatchKind.exactNumber => 'Duplicate',
      ScanlatorMatchKind.fullToSplit => 'Split of read',
      ScanlatorMatchKind.splitToFull => 'All splits read',
    };

    Future<void> onUndo() async {
      final ok = await notifier.undoEntry(entry);
      if (!context.mounted) return;
      if (ok) {
        ref.read(toastProvider)?.show('Marked $chapterNumLabel unread');
      } else {
        ref.read(toastProvider)?.showError(context.l10n.errorSomethingWentWrong);
      }
    }

    Future<void> onReapply() async {
      final ok = await notifier.reapplyEntry(entry);
      if (!context.mounted) return;
      if (!ok) {
        ref.read(toastProvider)?.showError(context.l10n.errorSomethingWentWrong);
      }
    }

    return InkWell(
      onTap: () => unawaited(MangaRoute(mangaId: entry.mangaId).push(context)),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 10,
        ).onDesktopPageLine(context),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: KBorderRadius.r8.radius,
              child: (entry.mangaThumbnailUrl?.isNotEmpty ?? false)
                  ? ServerImage(
                      imageUrl: entry.mangaThumbnailUrl!,
                      size: const Size(52, 74),
                    )
                  : Container(
                      width: 52,
                      height: 74,
                      color: cs.surfaceContainerHighest,
                      alignment: Alignment.center,
                      child: Icon(
                        FluentIcons.book_24_regular,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
            ),
            const Gap(12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.mangaTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: entry.undone
                                ? cs.onSurface.withValues(alpha: 0.6)
                                : cs.onSurface,
                          ),
                        ),
                      ),
                      const Gap(8),
                      Text(
                        markedTimeAgo,
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const Gap(3),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '$chapterNumLabel · $scanlator',
                        style: tt.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          decoration: entry.undone
                              ? TextDecoration.lineThrough
                              : null,
                          color: entry.undone
                              ? cs.onSurfaceVariant
                              : cs.onSurface,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: entry.undone
                              ? cs.surfaceContainerHighest
                              : cs.primaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          entry.undone ? 'Undone' : kindLabel,
                          style: tt.labelSmall?.copyWith(
                            color: entry.undone
                                ? cs.onSurfaceVariant
                                : cs.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Gap(2),
                  Text(
                    'Matched: ${entry.matchedSummary}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const Gap(8),
            if (!entry.undone)
              TextButton.icon(
                onPressed: onUndo,
                icon: const Icon(FluentIcons.arrow_undo_20_regular, size: 16),
                label: const Text('Undo'),
              )
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: onReapply,
                    child: const Text('Re-apply'),
                  ),
                  IconButton(
                    tooltip: 'Dismiss',
                    icon: const Icon(FluentIcons.dismiss_20_regular, size: 18),
                    onPressed: () => unawaited(notifier.removeEntry(entry.chapterId)),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
