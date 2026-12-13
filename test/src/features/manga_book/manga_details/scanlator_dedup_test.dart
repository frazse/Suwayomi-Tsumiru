// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/features/manga_book/presentation/manga_details/controller/scanlator_dedup.dart';

import 'chapter_test_helpers.dart';

void main() {
  group('filterPreferredScanlators', () {
    test(
      'honours ranked preference, preserves same-group rows, and falls back for uncovered chapters',
      () {
        final rows = filterPreferredScanlators(
          [
            ch(id: 1, number: 1, scanlator: 'A', sourceOrder: 0),
            ch(id: 2, number: 1, scanlator: 'B', sourceOrder: 1),
            ch(id: 3, number: 1, scanlator: 'A', sourceOrder: 2),
            ch(id: 4, number: 2, scanlator: 'C', sourceOrder: 3),
          ],
          const ['A', 'B'],
        );
        expect(rows.map((c) => c.id), [1, 3, 4]);
      },
    );

    test(
      'shows chapters not released by the preferred group while hiding covered duplicates',
      () {
        // Group A covers 1..10; Group B covers 5..15 -> 5..10 from B are hidden,
        // while 11..15 from B remain visible.
        final rows = filterPreferredScanlators(
          [
            for (var n = 1; n <= 10; n++)
              ch(id: n, number: n.toDouble(), scanlator: 'A', sourceOrder: n),
            for (var n = 5; n <= 15; n++)
              ch(
                id: 100 + n,
                number: n.toDouble(),
                scanlator: 'B',
                sourceOrder: 100 + n,
              ),
          ],
          const ['A'],
        );
        expect(rows.map((c) => c.id), [
          for (var n = 1; n <= 10; n++) n,
          for (var n = 11; n <= 15; n++) 100 + n,
        ]);
      },
    );

    test(
      'uses ranked priority across multiple preferred groups and highest-coverage fallback beyond them',
      () {
        final rows = filterPreferredScanlators(
          [
            ch(id: 1, number: 1, scanlator: 'A', sourceOrder: 0),
            ch(id: 2, number: 1, scanlator: 'B', sourceOrder: 1),
            ch(id: 3, number: 2, scanlator: 'B', sourceOrder: 2),
            ch(id: 4, number: 2, scanlator: 'C', sourceOrder: 3),
            // Uncovered by A or B: C has higher coverage (3) than D (2).
            ch(id: 5, number: 3, scanlator: 'D', sourceOrder: 4),
            ch(id: 6, number: 3, scanlator: 'C', sourceOrder: 5),
            ch(id: 7, number: 4, scanlator: 'C', sourceOrder: 6),
            ch(id: 8, number: 4, scanlator: 'D', sourceOrder: 7),
          ],
          const ['A', 'B'],
        );
        expect(rows.map((c) => c.id), [1, 3, 6, 7]);
      },
    );

    test(
      'pins keepChapterId without repeating the preferred copy of the same chapter number',
      () {
        final rows = filterPreferredScanlators(
          [
            ch(id: 1, number: 1, scanlator: 'A', sourceOrder: 0),
            ch(id: 2, number: 2, scanlator: 'A', sourceOrder: 1),
            ch(id: 22, number: 2, scanlator: 'B', sourceOrder: 2),
          ],
          const ['A'],
          keepChapterId: 22,
        );
        expect(rows.map((c) => c.id), [1, 22]);
      },
    );

    test(
      'hides redundant non-preferred split parts covered by preferred whole chapter while keeping .5 side chapters',
      () {
        final rows = filterPreferredScanlators(
          [
            ch(id: 1, number: 5, name: 'Ch. 5', scanlator: 'A', sourceOrder: 0),
            ch(
              id: 2,
              number: 5.1,
              name: 'Ch. 5.1',
              scanlator: 'B',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: 5.2,
              name: 'Ch. 5.2',
              scanlator: 'B',
              sourceOrder: 2,
            ),
            ch(
              id: 4,
              number: 5.5,
              name: 'Ch. 5.5',
              scanlator: 'B',
              sourceOrder: 3,
            ),
            ch(
              id: 5,
              number: 6.1,
              name: 'Ch. 6.1',
              scanlator: 'B',
              sourceOrder: 4,
            ),
            ch(
              id: 6,
              number: 6.2,
              name: 'Ch. 6.2',
              scanlator: 'B',
              sourceOrder: 5,
            ),
          ],
          const ['A'],
        );
        expect(rows.map((c) => c.id), [1, 4, 5, 6]);
      },
    );

    test(
      'keeps uncovered unnumbered specials while hiding duplicate unnumbered titles',
      () {
        final rows = filterPreferredScanlators(
          [
            ch(
              id: 1,
              number: -1,
              name: 'Prologue',
              scanlator: 'A',
              sourceOrder: 0,
            ),
            ch(
              id: 2,
              number: -1,
              name: 'Prologue',
              scanlator: 'B',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: -1,
              name: 'Oneshot',
              scanlator: 'B',
              sourceOrder: 2,
            ),
          ],
          const ['A'],
        );
        expect(rows.map((c) => c.id), [1, 3]);
      },
    );
  });

  group('applyReaderSessionScanlator', () {
    test('follows the opening scanlator for confident alternate releases', () {
      final rows = applyReaderSessionScanlator(
        [
          ch(
            id: 1,
            number: 1,
            name: 'Chapter 1',
            scanlator: 'A',
            sourceOrder: 0,
          ),
          ch(
            id: 2,
            number: 1,
            name: 'Chapter 1',
            scanlator: 'B',
            sourceOrder: 1,
          ),
          ch(
            id: 3,
            number: 2,
            name: 'Chapter 2',
            scanlator: 'B',
            sourceOrder: 2,
          ),
          ch(
            id: 4,
            number: 2,
            name: 'Chapter 2',
            scanlator: 'A',
            sourceOrder: 3,
          ),
        ],
        scanlatorGroup: 'A',
        keepChapterId: 1,
      );
      expect(rows.map((c) => c.id), [1, 4]);
    });

    test(
      'deduplicates alternate releases with different titles and non-adjacent sourceOrder',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(
              id: 1,
              number: 1,
              name: 'Ch. 1 - Awakening',
              scanlator: 'Pref',
              sourceOrder: 0,
            ),
            ch(
              id: 2,
              number: 2,
              name: 'Ch. 2 - Journey',
              scanlator: 'Pref',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: 4,
              name: 'Ch. 4 - Return',
              scanlator: 'Pref',
              sourceOrder: 2,
            ),
            ch(
              id: 11,
              number: 1,
              name: 'Chapter 1',
              scanlator: 'Other',
              sourceOrder: 10,
            ),
            ch(
              id: 12,
              number: 2,
              name: 'Chapter 2',
              scanlator: 'Other',
              sourceOrder: 11,
            ),
            ch(
              id: 13,
              number: 3,
              name: 'Chapter 3',
              scanlator: 'Other',
              sourceOrder: 12,
            ),
            ch(
              id: 14,
              number: 4,
              name: 'Chapter 4',
              scanlator: 'Other',
              sourceOrder: 13,
            ),
          ],
          scanlatorGroup: 'Pref',
          preferred: const ['Pref'],
          keepChapterId: 1,
        );
        // Preferred group used for 1, 2, 4; falls back to Other for uncovered 3;
        // never repeats chapters 1, 2, or 4 from Other.
        expect(rows.map((c) => c.id), [1, 2, 3, 13]);
      },
    );

    test(
      'returns to preferred group after opening a fallback chapter from another group',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(
              id: 1,
              number: 1,
              name: 'Ch 1',
              scanlator: 'Pref',
              sourceOrder: 0,
            ),
            ch(
              id: 2,
              number: 1,
              name: 'Chapter 1',
              scanlator: 'Other',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: 2,
              name: 'Chapter 2',
              scanlator: 'Other',
              sourceOrder: 2,
            ),
            ch(
              id: 4,
              number: 3,
              name: 'Ch 3',
              scanlator: 'Pref',
              sourceOrder: 3,
            ),
            ch(
              id: 5,
              number: 3,
              name: 'Chapter 3',
              scanlator: 'Other',
              sourceOrder: 4,
            ),
          ],
          scanlatorGroup: 'Other',
          preferred: const ['Pref'],
          keepChapterId: 3,
        );
        // Even though session started on Other (id 3), preferred group Pref
        // still wins for ch 1 and ch 3 instead of staying stuck on Other.
        expect(rows.map((c) => c.id), [1, 3, 4]);
      },
    );

    test(
      'honours ranked preferred order and uses consistent highest-coverage fallback',
      () {
        final rows = applyReaderSessionScanlator(
          [
            // Ch 1: A, B, C -> A (rank 0)
            ch(id: 1, number: 1, name: '1A', scanlator: 'A', sourceOrder: 0),
            ch(id: 2, number: 1, name: '1B', scanlator: 'B', sourceOrder: 1),
            ch(id: 3, number: 1, name: '1C', scanlator: 'C', sourceOrder: 2),
            // Ch 2: B, C -> B (rank 1)
            ch(id: 4, number: 2, name: '2B', scanlator: 'B', sourceOrder: 3),
            ch(id: 5, number: 2, name: '2C', scanlator: 'C', sourceOrder: 4),
            // Ch 3 & Ch 4: uncovered by A and B; C has higher coverage (4) than D (2)
            ch(id: 6, number: 3, name: '3D', scanlator: 'D', sourceOrder: 5),
            ch(id: 7, number: 3, name: '3C', scanlator: 'C', sourceOrder: 6),
            ch(id: 8, number: 4, name: '4C', scanlator: 'C', sourceOrder: 7),
            ch(id: 9, number: 4, name: '4D', scanlator: 'D', sourceOrder: 8),
          ],
          scanlatorGroup: 'A',
          preferred: const ['A', 'B'],
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 4, 7, 8]);
      },
    );

    test(
      'keeps split parts of preferred group while dropping split parts of non-preferred group',
      () {
        final rows = applyReaderSessionScanlator(
          [
            // Ch 1: Pref has 1 full chapter, Other split it into 2 parts
            ch(
              id: 1,
              number: 1,
              name: 'Ch 1',
              scanlator: 'Pref',
              sourceOrder: 0,
            ),
            ch(
              id: 2,
              number: 1,
              name: 'Ch 1 Pt 1',
              scanlator: 'Other',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: 1,
              name: 'Ch 1 Pt 2',
              scanlator: 'Other',
              sourceOrder: 2,
            ),
            // Ch 2: Pref itself has 2 parts, Other has 1
            ch(
              id: 4,
              number: 2,
              name: 'Ch 2 Pt 1',
              scanlator: 'Pref',
              sourceOrder: 3,
            ),
            ch(
              id: 5,
              number: 2,
              name: 'Ch 2 Pt 2',
              scanlator: 'Pref',
              sourceOrder: 4,
            ),
            ch(
              id: 6,
              number: 2,
              name: 'Ch 2',
              scanlator: 'Other',
              sourceOrder: 5,
            ),
          ],
          scanlatorGroup: 'Pref',
          preferred: const ['Pref'],
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 4, 5]);
      },
    );

    test(
      'drops unnumbered extras from non-preferred groups while keeping preferred extras',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(
              id: 1,
              number: 1,
              name: 'Ch 1',
              scanlator: 'Pref',
              sourceOrder: 0,
            ),
            ch(
              id: 2,
              number: -1,
              name: 'Afterword',
              scanlator: 'Pref',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: -1,
              name: 'Notice',
              scanlator: 'Other',
              sourceOrder: 2,
            ),
          ],
          scanlatorGroup: 'Pref',
          preferred: const ['Pref'],
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 2]);
      },
    );
  });

  group('non-adjacent releases', () {
    test(
      'the fork keeps the session group when another scanlator repeats that number',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(id: 1, number: 1, scanlator: 'A', sourceOrder: 0),
            ch(id: 2, number: 2, scanlator: 'B', sourceOrder: 1),
            ch(
              id: 3,
              number: 1,
              name: 'Ch. 1 - Title',
              scanlator: 'C',
              sourceOrder: 2,
            ),
          ],
          scanlatorGroup: 'A',
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 2]);
      },
    );
  });

  group('mutation release matching', () {
    test('uses the reader match for read/delete and reconciliation', () {
      final rows = [
        ch(id: 1, number: 1, scanlator: 'A', isRead: true),
        ch(id: 2, number: 1, scanlator: 'B'),
      ];
      expect(duplicateChapterIds(rows, 1), [1, 2]);
      expect(expandIdsForDuplicates(rows, [1]), [1, 2]);
      expect(reconcileIdsForReadNumbers(rows), [2]);

      final renamed = [
        ch(id: 3, number: 4, name: 'Ch. 4', scanlator: 'A'),
        ch(id: 4, number: 4, name: 'Ch. 4 - Title', scanlator: 'B'),
      ];
      expect(duplicateChapterIds(renamed, 3), [3, 4]);
      expect(expandIdsForDuplicates(renamed, [3]), [3, 4]);
    });

    test(
      'matches alternate releases across groups even with different titles and non-adjacent sourceOrder',
      () {
        final rows = [
          ch(
            id: 1,
            number: 5,
            name: 'Ch. 5 - Title',
            scanlator: 'A',
            isRead: true,
            sourceOrder: 0,
          ),
          ch(id: 2, number: 6, name: 'Ch. 6', scanlator: 'A', sourceOrder: 1),
          ch(
            id: 3,
            number: 5,
            name: 'Chapter 5',
            scanlator: 'B',
            sourceOrder: 10,
          ),
        ];
        expect(duplicateChapterIds(rows, 1), [1, 3]);
        expect(expandIdsForDuplicates(rows, [1]), [1, 3]);
        expect(reconcileIdsForReadNumbers(rows), [3]);
      },
    );

    test(
      'does not mark a second same-number chapter from the same group as duplicate',
      () {
        final rows = [
          ch(
            id: 1,
            number: 1,
            name: 'Vol. 1 Ch. 1',
            scanlator: 'A',
            isRead: true,
            sourceOrder: 0,
          ),
          ch(
            id: 2,
            number: 1,
            name: 'Vol. 2 Ch. 1',
            scanlator: 'A',
            sourceOrder: 10,
          ),
        ];
        expect(duplicateChapterIds(rows, 1), [1]);
        expect(reconcileIdsForReadNumbers(rows), isEmpty);
      },
    );

    test(
      'keeps .5 side chapters untouched unless identically numbered and read',
      () {
        final rows = [
          ch(id: 1, number: 11, scanlator: 'A', isRead: true),
          ch(id: 2, number: 11.5, name: 'Chapter 11.5', scanlator: 'B'),
          ch(id: 3, number: 43, scanlator: 'A', isRead: true),
          ch(id: 4, number: 43.5, name: 'Chapter 43.5', scanlator: 'B'),
          ch(id: 5, number: 15.5, scanlator: 'A', isRead: true),
          ch(id: 6, number: 15.5, scanlator: 'B'),
        ];
        final matches = reconcileMatchesForReadNumbers(rows);
        expect(matches.map((m) => m.targetChapter.id), [6]);
        expect(matches.single.kind, ScanlatorMatchKind.exactNumber);
      },
    );

    test(
      'marks split parts (2.1, 2.2) read when full chapter 2 was read from another group',
      () {
        final rows = [
          ch(id: 1, number: 2, name: 'Chapter 2', scanlator: 'A', isRead: true),
          ch(id: 2, number: 2.1, name: 'Chapter 2.1', scanlator: 'B'),
          ch(id: 3, number: 2.2, name: 'Chapter 2.2', scanlator: 'B'),
          // Same group A 2.3 alongside A 2.0 must NOT be marked read:
          ch(id: 4, number: 2.3, name: 'Chapter 2.3', scanlator: 'A'),
          // Extra / bonus / side title from B must NOT be marked read:
          ch(id: 5, number: 2.4, name: 'Chapter 2.4 Extra', scanlator: 'B'),
          // .5 from B must NOT be marked read:
          ch(id: 6, number: 2.5, name: 'Chapter 2.5', scanlator: 'B'),
        ];
        final matches = reconcileMatchesForReadNumbers(rows);
        expect(matches.map((m) => m.targetChapter.id), [2, 3]);
        for (final m in matches) {
          expect(m.kind, ScanlatorMatchKind.fullToSplit);
          expect(m.matchedByChapters.map((c) => c.id), [1]);
        }
      },
    );

    test(
      'marks single early split drop 2.1 read when full chapter 2 is already read',
      () {
        final rows = [
          ch(id: 1, number: 2, scanlator: 'A', isRead: true),
          ch(id: 2, number: 2.1, name: 'Chapter 2 pt 1', scanlator: 'B'),
        ];
        final matches = reconcileMatchesForReadNumbers(rows);
        expect(matches.map((m) => m.targetChapter.id), [2]);
        expect(matches.single.kind, ScanlatorMatchKind.fullToSplit);
      },
    );

    test(
      'marks full chapter 2 read only when all split parts (>= 2) in another group are read',
      () {
        // Only 2.1 read, 2.2 unread -> must NOT mark full 2 read.
        final incomplete = [
          ch(id: 1, number: 2.1, scanlator: 'A', isRead: true),
          ch(id: 2, number: 2.2, scanlator: 'A', isRead: false),
          ch(id: 3, number: 2, scanlator: 'B', isRead: false),
        ];
        expect(reconcileIdsForReadNumbers(incomplete), isEmpty);

        // Only a single 2.1 read (no 2.2 exists yet) -> must NOT mark full 2 read.
        final singleOnly = [
          ch(id: 1, number: 2.1, scanlator: 'A', isRead: true),
          ch(id: 3, number: 2, scanlator: 'B', isRead: false),
        ];
        expect(reconcileIdsForReadNumbers(singleOnly), isEmpty);

        // Both 2.1 and 2.2 read (with unread 2.5 extra) -> marks full 2 read, ignores 2.5.
        final complete = [
          ch(id: 1, number: 2.1, scanlator: 'A', isRead: true, sourceOrder: 0),
          ch(id: 2, number: 2.2, scanlator: 'A', isRead: true, sourceOrder: 1),
          ch(
            id: 3,
            number: 2.5,
            name: 'Ch 2.5',
            scanlator: 'A',
            isRead: false,
            sourceOrder: 2,
          ),
          ch(id: 4, number: 2, scanlator: 'B', isRead: false, sourceOrder: 3),
        ];
        final matches = reconcileMatchesForReadNumbers(complete);
        expect(matches.map((m) => m.targetChapter.id), [4]);
        expect(matches.single.kind, ScanlatorMatchKind.splitToFull);
        expect(matches.single.matchedByChapters.map((c) => c.id), [1, 2]);
      },
    );

    test(
      'protects standalone high-decimal (.6+) bonus chapters while allowing 6-part splits',
      () {
        final standaloneHigh = [
          ch(id: 1, number: 5, scanlator: 'A', isRead: true),
          ch(id: 2, number: 5.6, name: 'Chapter 5.6', scanlator: 'B'),
        ];
        expect(reconcileIdsForReadNumbers(standaloneHigh), isEmpty);

        final sixPartSplit = [
          ch(id: 1, number: 5, scanlator: 'A', isRead: true),
          ch(id: 2, number: 5.1, scanlator: 'B', sourceOrder: 1),
          ch(id: 3, number: 5.2, scanlator: 'B', sourceOrder: 2),
          ch(id: 4, number: 5.3, scanlator: 'B', sourceOrder: 3),
          ch(id: 5, number: 5.4, scanlator: 'B', sourceOrder: 4),
          ch(id: 6, number: 5.6, scanlator: 'B', sourceOrder: 5),
        ];
        expect(reconcileIdsForReadNumbers(sixPartSplit), [2, 3, 4, 5, 6]);

        // 2-part split (.1, .2) + .6 bonus must NOT pull in .6 without .3 & .4.
        final twoPartPlusBonus = [
          ch(id: 1, number: 4, scanlator: 'A', isRead: true),
          ch(id: 2, number: 4.1, scanlator: 'B', sourceOrder: 1),
          ch(id: 3, number: 4.2, scanlator: 'B', sourceOrder: 2),
          ch(id: 4, number: 4.6, scanlator: 'B', sourceOrder: 3),
        ];
        expect(reconcileIdsForReadNumbers(twoPartPlusBonus), [2, 3]);
      },
    );

    test(
      'matches split parts when the split group also carries whole N.0 or bridged .5',
      () {
        final rows = [
          // Ch 1: full in Eva, 9-part split (1.1..1.9 including bridged 1.5) in Kero
          ch(
            id: 10,
            number: 1,
            name: 'Chapter 1',
            scanlator: 'Eva',
            isRead: true,
            sourceOrder: 1,
          ),
          ch(
            id: 11,
            number: 1.1,
            name: 'Chapter 1.1',
            scanlator: 'Kero',
            isRead: true,
            sourceOrder: 2,
          ),
          ch(
            id: 12,
            number: 1.2,
            name: 'Chapter 1.2',
            scanlator: 'Kero',
            isRead: true,
            sourceOrder: 3,
          ),
          ch(
            id: 13,
            number: 1.3,
            name: 'Chapter 1.3',
            scanlator: 'Kero',
            isRead: true,
            sourceOrder: 4,
          ),
          ch(
            id: 14,
            number: 1.4,
            name: 'Chapter 1.4',
            scanlator: 'Kero',
            isRead: true,
            sourceOrder: 5,
          ),
          ch(
            id: 15,
            number: 1.5,
            name: 'Chapter 1.5',
            scanlator: 'Kero',
            isRead: false,
            sourceOrder: 6,
          ),
          ch(
            id: 16,
            number: 1.6,
            name: 'Chapter 1.6',
            scanlator: 'Kero',
            isRead: true,
            sourceOrder: 7,
          ),
          // Ch 2: both Eva and Kero have 2.0 read, Kero also has 2.1..2.3 unread
          ch(
            id: 20,
            number: 2,
            name: 'Chapter 2',
            scanlator: 'Kero',
            isRead: true,
            sourceOrder: 10,
          ),
          ch(
            id: 21,
            number: 2,
            name: 'Chapter 2',
            scanlator: 'Eva',
            isRead: true,
            sourceOrder: 11,
          ),
          ch(
            id: 22,
            number: 2.1,
            name: 'Chapter 2.1',
            scanlator: 'Kero',
            isRead: false,
            sourceOrder: 12,
          ),
          ch(
            id: 23,
            number: 2.2,
            name: 'Chapter 2.2',
            scanlator: 'Kero',
            isRead: false,
            sourceOrder: 13,
          ),
          ch(
            id: 24,
            number: 2.3,
            name: 'Chapter 2.3',
            scanlator: 'Kero',
            isRead: false,
            sourceOrder: 14,
          ),
          // Ch 3: aggregator (scanlator=null) has 3.0 read and 3.1, 3.2 unread
          ch(
            id: 30,
            number: 3,
            name: 'Chapter 3',
            scanlator: null,
            isRead: true,
            sourceOrder: 20,
          ),
          ch(
            id: 31,
            number: 3.1,
            name: 'Chapter 3.1',
            scanlator: null,
            isRead: false,
            sourceOrder: 21,
          ),
          ch(
            id: 32,
            number: 3.2,
            name: 'Chapter 3.2',
            scanlator: null,
            isRead: false,
            sourceOrder: 22,
          ),
        ];
        expect(reconcileIdsForReadNumbers(rows), [15, 22, 23, 24, 31, 32]);
      },
    );

    test(
      'matches same-group splitToFull when all split parts (1.1..1.3) are read and 1.0 is unread',
      () {
        final rows = [
          ch(
            id: 1,
            number: 1,
            name: 'Chapter 1',
            scanlator: null,
            isRead: false,
            sourceOrder: 1,
          ),
          ch(
            id: 2,
            number: 1.1,
            name: 'Chapter 1.1',
            scanlator: null,
            isRead: true,
            sourceOrder: 2,
          ),
          ch(
            id: 3,
            number: 1.2,
            name: 'Chapter 1.2',
            scanlator: null,
            isRead: true,
            sourceOrder: 3,
          ),
          ch(
            id: 4,
            number: 1.3,
            name: 'Chapter 1.3',
            scanlator: null,
            isRead: true,
            sourceOrder: 4,
          ),
        ];
        final matches = reconcileMatchesForReadNumbers(rows);
        expect(matches.map((m) => m.targetChapter.id), [1]);
        expect(matches.single.kind, ScanlatorMatchKind.splitToFull);
      },
    );

    test(
      'does not auto-read lone same-group supplements, postscripts, or distinct daily comics',
      () {
        final rows = [
          // Lone .1 without matching subtitle or .2 -> leave unread
          ch(
            id: 1,
            number: 50,
            name: 'Chapter 50',
            scanlator: null,
            isRead: true,
            sourceOrder: 1,
          ),
          ch(
            id: 2,
            number: 50.1,
            name: 'Chapter 50.1',
            scanlator: null,
            isRead: false,
            sourceOrder: 2,
          ),
          // Postscript -> leave unread
          ch(
            id: 3,
            number: 168,
            name: 'Vol.12 Ch.168 - Finale',
            scanlator: 'A',
            isRead: true,
            sourceOrder: 3,
          ),
          ch(
            id: 4,
            number: 168.1,
            name: 'Vol.12 Ch.168.1 - Vol.12 Postscript',
            scanlator: 'A',
            isRead: false,
            sourceOrder: 4,
          ),
          // Distinct daily subtitles + Vol prefix mismatch -> leave unread
          ch(
            id: 5,
            number: 55,
            name: 'Chapter 55: Day 55',
            scanlator: 'Agg',
            isRead: true,
            sourceOrder: 5,
          ),
          ch(
            id: 6,
            number: 55.1,
            name: 'Vol.2 Chapter 55.1: Day 84',
            scanlator: 'Agg',
            isRead: false,
            sourceOrder: 6,
          ),
          ch(
            id: 7,
            number: 55.2,
            name: 'Vol.2 Chapter 55.2: Day 85',
            scanlator: 'Agg',
            isRead: false,
            sourceOrder: 7,
          ),
          // Trailing .5 after .1..0.4 (not bridged to .6) -> leave .5 unread
          ch(
            id: 8,
            number: 10,
            name: 'Chapter 10',
            scanlator: 'C',
            isRead: true,
            sourceOrder: 8,
          ),
          ch(
            id: 9,
            number: 10.1,
            name: 'Chapter 10.1',
            scanlator: 'D',
            isRead: false,
            sourceOrder: 9,
          ),
          ch(
            id: 10,
            number: 10.2,
            name: 'Chapter 10.2',
            scanlator: 'D',
            isRead: false,
            sourceOrder: 10,
          ),
          ch(
            id: 11,
            number: 10.3,
            name: 'Chapter 10.3',
            scanlator: 'D',
            isRead: false,
            sourceOrder: 11,
          ),
          ch(
            id: 12,
            number: 10.4,
            name: 'Chapter 10.4',
            scanlator: 'D',
            isRead: false,
            sourceOrder: 12,
          ),
          ch(
            id: 13,
            number: 10.5,
            name: 'Chapter 10.5',
            scanlator: 'D',
            isRead: false,
            sourceOrder: 13,
          ),
          // Lone .1 WITH matching subtitle -> SHOULD mark read
          ch(
            id: 14,
            number: 1,
            name: 'Chapter 1: Ice Goddess',
            scanlator: null,
            isRead: true,
            sourceOrder: 14,
          ),
          ch(
            id: 15,
            number: 1.1,
            name: 'Chapter 1.1: Ice Goddess',
            scanlator: null,
            isRead: false,
            sourceOrder: 15,
          ),
        ];
        expect(reconcileIdsForReadNumbers(rows), [9, 10, 11, 12, 15]);
      },
    );

    test(
      'catches lone leftover same-group split fragments when series mixes whole and multi-part releases',
      () {
        final rows = [
          // Series establishes mixed whole + (.1, .2) splits on chapters 3 and 4.
          ch(
            id: 1,
            number: 3,
            name: 'Chapter 3',
            scanlator: null,
            isRead: true,
            sourceOrder: 1,
          ),
          ch(
            id: 2,
            number: 3.1,
            name: 'Chapter 3.1',
            scanlator: null,
            isRead: true,
            sourceOrder: 2,
          ),
          ch(
            id: 3,
            number: 3.2,
            name: 'Chapter 3.2',
            scanlator: null,
            isRead: true,
            sourceOrder: 3,
          ),
          ch(
            id: 4,
            number: 4,
            name: 'Chapter 4',
            scanlator: null,
            isRead: true,
            sourceOrder: 4,
          ),
          ch(
            id: 5,
            number: 4.1,
            name: 'Chapter 4.1',
            scanlator: null,
            isRead: true,
            sourceOrder: 5,
          ),
          ch(
            id: 6,
            number: 4.2,
            name: 'Chapter 4.2',
            scanlator: null,
            isRead: true,
            sourceOrder: 6,
          ),
          // Chapter 10 has read 10 and unread 10.2 (no 10.1 uploaded).
          ch(
            id: 10,
            number: 10,
            name: 'Chapter 10',
            scanlator: null,
            isRead: true,
            sourceOrder: 10,
          ),
          ch(
            id: 11,
            number: 10.2,
            name: 'Chapter 10.2',
            scanlator: null,
            isRead: false,
            sourceOrder: 11,
          ),
          // Chapter 18 has read 18, unread 18.1 (no 18.2), and unread 18.5 side chapter.
          ch(
            id: 18,
            number: 18,
            name: 'Chapter 18',
            scanlator: null,
            isRead: true,
            sourceOrder: 18,
          ),
          ch(
            id: 19,
            number: 18.1,
            name: 'Chapter 18.1',
            scanlator: null,
            isRead: false,
            sourceOrder: 19,
          ),
          ch(
            id: 20,
            number: 18.5,
            name: 'Chapter 18.5',
            scanlator: null,
            isRead: false,
            sourceOrder: 20,
          ),
          // Custom non-part subtitle fragment must remain untouched.
          ch(
            id: 25,
            number: 25,
            name: 'Chapter 25',
            scanlator: null,
            isRead: true,
            sourceOrder: 25,
          ),
          ch(
            id: 26,
            number: 25.1,
            name: 'Chapter 25.1: Side Trip',
            scanlator: null,
            isRead: false,
            sourceOrder: 26,
          ),
        ];
        expect(reconcileIdsForReadNumbers(rows), [11, 19]);
      },
    );

    test(
      'handles same-name duplicate rows in one group without breaking cross-group matching',
      () {
        final rows = [
          ch(
            id: 1,
            number: 27,
            name: 'Episode 27',
            scanlator: 'Webtoon',
            isRead: true,
            sourceOrder: 0,
          ),
          ch(
            id: 2,
            number: 27,
            name: 'Chapter 27',
            scanlator: 'Rinko',
            isRead: true,
            sourceOrder: 1,
          ),
          ch(
            id: 3,
            number: 27,
            name: 'Chapter 27',
            scanlator: 'Magus',
            isRead: true,
            sourceOrder: 2,
          ),
          ch(
            id: 4,
            number: 27,
            name: 'Chapter 27',
            scanlator: 'Magus',
            isRead: false,
            sourceOrder: 3,
          ),
          ch(
            id: 5,
            number: 27,
            name: 'Episode 27',
            scanlator: 'Alpha',
            isRead: true,
            sourceOrder: 4,
          ),
        ];
        expect(duplicateChapterIds(rows, 1), [1, 2, 3, 4, 5]);
        expect(reconcileIdsForReadNumbers(rows), [4]);
      },
    );
  });
}
