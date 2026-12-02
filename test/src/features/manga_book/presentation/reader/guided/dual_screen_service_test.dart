// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/dual_screen_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('tsumiru/dual_screen');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    // Ensure any reader/details counters opened by the test are balanced.
    DualScreenService.instance.exitReaderMode();
    DualScreenService.instance.exitDetailsMode();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'defers updateDetailsState while reader owns bottom display and replays on exitReaderMode',
    () async {
      final service = DualScreenService.instance;

      service.enterDetailsMode();
      await service.updateDetailsState(
        mangaId: 42,
        mangaTitle: 'Test Manga',
        totalCount: 10,
        unreadCount: 5,
        resumeChapterId: 100,
        resumeLabel: 'Resume Ch. 6',
        filterMode: 'all',
        chapters: const [],
        backgroundColorArgb: 0xFF000000,
        surfaceColorArgb: 0xFF111111,
        textColorArgb: 0xFFFFFFFF,
        accentColorArgb: 0xFF7C7BFF,
      );

      expect(
        calls.where((c) => c.method == 'updateDetailsState'),
        hasLength(1),
      );
      calls.clear();

      service.enterReaderMode();
      // Simulate chapter completion / progress sync on MangaDetailsScreen beneath ReaderScreen.
      await service.updateDetailsState(
        mangaId: 42,
        mangaTitle: 'Test Manga',
        totalCount: 10,
        unreadCount: 4,
        resumeChapterId: 101,
        resumeLabel: 'Resume Ch. 7',
        filterMode: 'all',
        chapters: const [
          DualScreenChapterEntry(
            id: 101,
            name: 'Chapter 7',
            scanlator: 'Group A',
            releaseDate: '2 days ago',
            isRead: false,
            isBookmarked: false,
            isDownloaded: false,
            lastPageRead: 0,
            pageCount: 20,
            isCurrent: true,
          ),
        ],
        backgroundColorArgb: 0xFF000000,
        surfaceColorArgb: 0xFF111111,
        textColorArgb: 0xFFFFFFFF,
        accentColorArgb: 0xFF7C7BFF,
      );

      // Must NOT send updateDetailsState while reader mode is active.
      expect(calls.where((c) => c.method == 'updateDetailsState'), isEmpty);

      service.exitReaderMode();
      await Future<void>.delayed(Duration.zero);

      final replayed = calls
          .where((c) => c.method == 'updateDetailsState')
          .toList();
      expect(replayed, hasLength(1));
      final args = Map<Object?, Object?>.from(replayed.single.arguments as Map);
      expect(args['unreadCount'], 4);
      expect(args['resumeChapterId'], 101);
      expect(args['activateMode'], isTrue);
      final chapters = List<Object?>.from(args['chapters'] as List);
      expect(chapters, hasLength(1));
      final firstChapter = Map<Object?, Object?>.from(chapters.single as Map);
      expect(firstChapter['releaseDate'], '2 days ago');

      service.exitDetailsMode();
    },
  );
}
