// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/linux_companion.dart';

void main() {
  testWidgets('companion shows data and sends controls across reader modes', (
    tester,
  ) async {
    const channel = MethodChannel('tsumiru/dual_screen');
    final messenger = tester.binding.defaultBinaryMessenger;
    final outgoing = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      outgoing.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> receive(String method, Map<String, Object?> data) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, data)),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const LinuxDualScreenCompanion());
    expect(outgoing.first.method, 'ready');

    await receive('updateLibraryState', {
      'recentItems': [
        {'mangaId': 4, 'chapterId': 15, 'mangaTitle': 'A series'},
      ],
    });
    await tester.tap(find.text('A series'));
    expect(outgoing.last.method, 'onOpenChapter');
    expect(outgoing.last.arguments, {'mangaId': 4, 'chapterId': 15});

    await receive('updateDetailsState', {
      'mangaId': 4,
      'mangaTitle': 'A series',
      'filterMode': 'all',
      'chapters': [
        {'id': 15, 'name': 'Chapter one'},
      ],
    });
    await receive('setMode', {'mode': 'details'});
    expect(find.text('Chapter one'), findsOneWidget);
    await tester.tap(find.text('Unread'));
    expect(outgoing.last.method, 'onDetailsFilterChanged');
    expect(outgoing.last.arguments, {'filterMode': 'unread'});

    await receive('updateState', {'pageIndex': 2, 'pageCount': 10});
    await receive('setMode', {'mode': 'reader'});
    expect(find.text('3 / 10'), findsOneWidget);
    await tester.tap(find.text('Next'));
    expect(outgoing.last.method, 'onNavigate');
    expect(outgoing.last.arguments, {'direction': 'next'});

    await receive('setMode', {'mode': 'webtoonSplit'});
    await tester.dragFrom(const Offset(400, 350), const Offset(0, -180));
    await tester.pump();
    expect(outgoing.last.method, 'onWebtoonGesture');
    expect((outgoing.last.arguments as Map)['phase'], 'end');
    expect(
      outgoing.where(
        (call) =>
            call.method == 'onWebtoonGesture' &&
            (call.arguments as Map)['phase'] == 'update',
      ),
      isNotEmpty,
    );
  });
}
