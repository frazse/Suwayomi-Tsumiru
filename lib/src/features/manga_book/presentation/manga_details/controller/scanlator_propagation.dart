// Copyright (c) 2022 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../updates/controller/scanlator_auto_read_controller.dart';
import 'manga_details_controller.dart';
import 'scanlator_dedup.dart';

/// Expands read/delete actions from the unfiltered raw chapter list. Preferred
/// scanlators only control visibility; they cannot hide a confident match.
List<int> expandIdsAcrossScanlators(
  WidgetRef ref, {
  required int mangaId,
  required List<int> chapterIds,
}) {
  return expandIdsForDuplicates(
    ref.read(mangaChapterListProvider(mangaId: mangaId)).value,
    chapterIds,
  );
}

/// Reconciles alternate scanlator releases (including split parts) against
/// existing reads, logging results to the Auto-read tab and respecting undone
/// exclusions.
Future<void> reconcileReadAcrossScanlators(
  Ref ref, {
  required int mangaId,
}) async {
  final all = ref.read(mangaChapterListProvider(mangaId: mangaId)).value;
  if (all == null) return;
  await ref
      .read(scanlatorAutoReadProvider.notifier)
      .reconcileChaptersForManga(mangaId: mangaId, chapters: all);
}
