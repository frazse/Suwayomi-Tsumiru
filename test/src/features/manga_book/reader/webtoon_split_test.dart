// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/dual_screen_controller.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/widgets/reader_mode/infinity_continuous/webtoon_split.dart';

void main() {
  testWidgets(
    'publishes the bottom edge of the primary viewport and follows secondary drags',
    (tester) async {
      const channel = MethodChannel('tsumiru/dual_screen');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'activate' ? true : null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        DualScreenService.instance.activePresentation.value = false;
      });

      final positions = ItemPositionsListener.create();
      final offset = ScrollOffsetController();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Center(
              child: SizedBox(
                width: 300,
                height: 400,
                child: HookConsumer(
                  builder: (context, ref, _) {
                    useWebtoonSplit(
                      context: context,
                      ref: ref,
                      enabled: true,
                      positions: positions,
                      scrollController: offset,
                      cropBorders: false,
                      backgroundColor: 0xff000000,
                      pageAt: (i) => i < 2 ? 'file:///page-$i.jpg' : null,
                      measuredExtent: (_) => 800,
                      onDragStart: () {},
                    );
                    return ScrollablePositionedList.builder(
                      itemPositionsListener: positions,
                      scrollOffsetController: offset,
                      itemCount: 2,
                      itemBuilder: (_, _) => const SizedBox(height: 800),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Map<dynamic, dynamic> latestSplit() =>
          calls
                  .lastWhere((call) => call.method == 'updateWebtoonSplit')
                  .arguments
              as Map<dynamic, dynamic>;
      expect(calls.firstWhere((call) => call.method == 'setMode').arguments, {
        'mode': 'webtoonSplit',
      });
      expect(latestSplit()['fraction'], closeTo(0.5, 0.002));
      expect(latestSplit()['pages'], [
        {'path': '/page-0.jpg'},
        {'path': '/page-1.jpg'},
      ]);

      Future<void> gesture(String phase, double value) async {
        final result = messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('onWebtoonGesture', {'phase': phase, 'value': value}),
          ),
          (_) {},
        );
        await tester.pump();
        await result;
      }

      await gesture('start', 0);
      await gesture('update', -200);
      await gesture('end', 0);
      await tester.pumpAndSettle();
      expect(latestSplit()['fraction'], closeTo(0.75, 0.03));

      await gesture('start', 0);
      await gesture('update', -400);
      await gesture('end', 0);
      await tester.pumpAndSettle();
      expect(latestSplit()['fraction'], closeTo(0.25, 0.03));
      expect(latestSplit()['pages'], [
        {'path': '/page-1.jpg'},
      ]);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(calls.lastWhere((call) => call.method == 'setMode').arguments, {
        'mode': 'library',
      });
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );
}
