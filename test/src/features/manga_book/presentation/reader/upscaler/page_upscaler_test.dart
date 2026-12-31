// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/constants/db_keys.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/upscaler/local_page_upscaler.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/upscaler/page_upscaler_provider.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/upscaler/page_upscaler_shader.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/upscaler/upscaled_page_image.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';

// 1x1 transparent PNG.
final _kOnePixelPng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PageUpscalerShaderCache.resetForTesting();
    LocalPageUpscaler.resetForTesting();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('tsumiru/local_page_upscaler'),
          null,
        );
  });

  group('PageUpscalerModeNotifier', () {
    test('defaults to off, persists updates, and cycles cleanly on Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      expect(container.read(pageUpscalerModeProvider), PageUpscalerMode.off);

      final first = await container
          .read(pageUpscalerModeProvider.notifier)
          .cycle();
      expect(first, PageUpscalerMode.sharp);
      expect(prefs.getString(DBKeys.pageUpscalerMode.name), 'sharp');

      final second = await container
          .read(pageUpscalerModeProvider.notifier)
          .cycle();
      expect(second, PageUpscalerMode.lineArt);
      expect(prefs.getString(DBKeys.pageUpscalerMode.name), 'lineArt');

      final third = await container
          .read(pageUpscalerModeProvider.notifier)
          .cycle();
      expect(third, PageUpscalerMode.ai2x);
      expect(prefs.getString(DBKeys.pageUpscalerMode.name), 'ai2x');

      final fourth = await container
          .read(pageUpscalerModeProvider.notifier)
          .cycle();
      expect(fourth, PageUpscalerMode.off);
      expect(prefs.getString(DBKeys.pageUpscalerMode.name), 'off');
    });

    test('skips ai2x on non-Android platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      SharedPreferences.setMockInitialValues({
        DBKeys.pageUpscalerMode.name: 'ai2x',
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      expect(container.read(pageUpscalerModeProvider), PageUpscalerMode.off);
      expect(
        PageUpscalerMode.availableValues,
        isNot(contains(PageUpscalerMode.ai2x)),
      );
    });

    test('falls back to off on unknown persisted values', () async {
      SharedPreferences.setMockInitialValues({
        DBKeys.pageUpscalerMode.name: 'unknown_future_mode',
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      expect(container.read(pageUpscalerModeProvider), PageUpscalerMode.off);
    });
  });

  group('UpscaledPageImage', () {
    testWidgets('renders stock Image when mode is off', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox.square(
                dimension: 200,
                child: UpscaledPageImage(
                  image: MemoryImage(_kOnePixelPng),
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets(
      'switches live between off, sharp, lineArt, and ai2x without error',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      (tester) async {
        SharedPreferences.setMockInitialValues({
          DBKeys.pageUpscalerMode.name: 'sharp',
        });
        final prefs = await SharedPreferences.getInstance();
        final container = ProviderContainer(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox.square(
                  dimension: 200,
                  child: UpscaledPageImage(
                    image: MemoryImage(_kOnePixelPng),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await container
            .read(pageUpscalerModeProvider.notifier)
            .update(PageUpscalerMode.lineArt);
        await tester.pumpAndSettle();

        await container
            .read(pageUpscalerModeProvider.notifier)
            .update(PageUpscalerMode.ai2x);
        await tester.pumpAndSettle();

        await container
            .read(pageUpscalerModeProvider.notifier)
            .update(PageUpscalerMode.off);
        await tester.pumpAndSettle();

        expect(find.byType(Image), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'swaps to AI 2x upscaled output file when mode is ai2x',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      (tester) async {
        LocalPageUpscaler.debugIsSupportedOverride = true;

        final tempDir = Directory.systemTemp.createTempSync('ai_upscale_test_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final srcFile = File('${tempDir.path}/src.png')
          ..writeAsBytesSync(_kOnePixelPng);
        final outFile = File('${tempDir.path}/out_2x.png')
          ..writeAsBytesSync(_kOnePixelPng);

        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('tsumiru/local_page_upscaler'),
              (call) async {
                calls.add(call);
                if (call.method == 'upscalePage') {
                  return <String, dynamic>{
                    'outputPath': outFile.path,
                    'skipped': false,
                    'cached': false,
                    'width': 1,
                    'height': 1,
                    'outputWidth': 2,
                    'outputHeight': 2,
                    'scale': 2.0,
                    'accelerator': 'GPU',
                  };
                }
                return null;
              },
            );

        SharedPreferences.setMockInitialValues({
          DBKeys.pageUpscalerMode.name: 'ai2x',
        });
        final prefs = await SharedPreferences.getInstance();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox.square(
                  dimension: 200,
                  child: UpscaledPageImage(
                    image: FileImage(srcFile),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(calls, hasLength(1));
        expect(calls.first.method, 'upscalePage');
        final imgWidget = tester.widget<Image>(find.byType(Image));
        expect(imgWidget.gaplessPlayback, isTrue);
        final cached = LocalPageUpscaler.peekCached(srcFile.path);
        expect(cached?.outputPath, outFile.path);
        expect(cached?.scaleFactor, 2.0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('renders stock Image cleanly without a ProviderScope', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox.square(
              dimension: 200,
              child: UpscaledPageImage(
                image: MemoryImage(_kOnePixelPng),
                fit: BoxFit.contain,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'handles cached shader + pre-cached images in didChangeDependencies and didUpdateWidget without setState during build',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          DBKeys.pageUpscalerMode.name: 'sharp',
        });
        final prefs = await SharedPreferences.getInstance();

        // Warm shader cache if shaders are supported in this test runtime.
        await tester.runAsync(() async {
          await PageUpscalerShaderCache.load();
        });

        final imageA = MemoryImage(_kOnePixelPng, scale: 1.0);
        final imageB = MemoryImage(_kOnePixelPng, scale: 2.0);
        final providerKey = ValueKey('swap-image');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Column(
                    children: [
                      SizedBox.square(
                        dimension: 100,
                        child: UpscaledPageImage(
                          key: providerKey,
                          image: imageA,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Pre-warm imageB so resolving it fires synchronously in didUpdateWidget.
        await tester.runAsync(() async {
          final ctx = tester.element(find.byKey(providerKey));
          await precacheImage(imageB, ctx);
        });

        // Swap widget.image to pre-cached imageB AND mount a second pre-cached widget
        // so both didUpdateWidget and didChangeDependencies hit synchronous frames.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: MaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    SizedBox.square(
                      dimension: 100,
                      child: UpscaledPageImage(
                        key: providerKey,
                        image: imageB,
                        fit: BoxFit.contain,
                      ),
                    ),
                    SizedBox.square(
                      dimension: 100,
                      child: UpscaledPageImage(
                        image: imageA,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      },
    );
  });
}
