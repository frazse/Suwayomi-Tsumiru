// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/constants/enum.dart';
import 'package:tsumiru/src/features/auth/data/auth_credentials_store.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/crop/cropped_image_provider.dart';
import 'package:tsumiru/src/features/settings/presentation/server/widget/credential_popup/credentials_popup.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/l10n/generated/app_localizations.dart';
import 'package:tsumiru/src/utils/texture_limit.dart';
import 'package:tsumiru/src/widgets/cover_cache/cover_cache.dart';
import 'package:tsumiru/src/widgets/server_image.dart';

Uint8List _testPngBytes() {
  final image = img.Image(width: 20, height: 20);
  img.fill(image, color: img.ColorRgb8(20, 40, 60));
  return Uint8List.fromList(img.encodePng(image));
}

class _Auth extends AuthCredentialsStore {
  @override
  Future<AuthCredentialsState> build() async => const AuthCredentialsState();
}

class _BasicAuthType extends AuthTypeKey {
  @override
  AuthType? build() => AuthType.none;
}

class _Basic extends Credentials {
  @override
  Future<String?> build() async => null;
}

class _ControllableCache extends Fake implements CacheManager {
  _ControllableCache(this.pngBytes);

  final Uint8List pngBytes;
  final fs = MemoryFileSystem();
  final removedKeys = <String>[];
  int fetchCalls = 0;
  Completer<File>? pending;
  bool failNext = false;
  bool returnEmptyNext = false;

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    fetchCalls++;
    if (pending != null) {
      final c = pending!;
      pending = null;
      return c.future;
    }
    if (failNext) {
      failNext = false;
      throw const HttpExceptionWithStatus(
        500,
        'Http status error [500]',
        uri: null,
      );
    }
    final file = fs.file('/page_$fetchCalls.png');
    if (returnEmptyNext) {
      returnEmptyNext = false;
      file.writeAsBytesSync(const []);
    } else {
      file.writeAsBytesSync(pngBytes);
    }
    return file;
  }

  @override
  Future<void> removeFile(String key) async {
    removedKeys.add(key);
  }
}

void main() {
  late Uint8List pngBytes;

  setUpAll(() {
    pngBytes = _testPngBytes();
  });

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets(
    'CroppedImageProvider evicts itself from ImageCache on failure so retry succeeds',
    (tester) async {
      final cache = _ControllableCache(pngBytes)..failNext = true;
      final provider = CroppedImageProvider(
        fetchUrl: 'http://server/api/v1/manga/1/chapter/1/page/0',
        cacheKey: 'http://server/api/v1/manga/1/chapter/1/page/0',
        cacheManager: cache,
      );

      final err = await tester.runAsync(() {
        final firstError = Completer<Object>();
        final firstStream = provider.resolve(ImageConfiguration.empty);
        late final ImageStreamListener firstListener;
        firstListener = ImageStreamListener(
          (info, _) => info.dispose(),
          onError: (err, _) {
            if (!firstError.isCompleted) firstError.complete(err);
          },
        );
        firstStream.addListener(firstListener);
        return firstError.future.whenComplete(
          () => firstStream.removeListener(firstListener),
        );
      });
      expect(err, isA<HttpExceptionWithStatus>());
      await tester.pump();

      expect(PaintingBinding.instance.imageCache.containsKey(provider), isFalse);

      final info = await tester.runAsync(() {
        final secondSuccess = Completer<ImageInfo>();
        final secondStream = provider.resolve(ImageConfiguration.empty);
        late final ImageStreamListener secondListener;
        secondListener = ImageStreamListener(
          (info, _) {
            if (!secondSuccess.isCompleted) secondSuccess.complete(info);
          },
          onError: (e, st) {
            if (!secondSuccess.isCompleted) secondSuccess.completeError(e, st);
          },
        );
        secondStream.addListener(secondListener);
        return secondSuccess.future.whenComplete(
          () => secondStream.removeListener(secondListener),
        );
      });
      expect(info, isNotNull);
      expect(info!.image.width, 20);
      expect(info.image.height, 20);
      expect(cache.fetchCalls, 2);
      info.dispose();
    },
  );

  testWidgets(
    'CroppedImageProvider removes empty cached files instead of serving corrupt bytes',
    (tester) async {
      final cache = _ControllableCache(pngBytes)..returnEmptyNext = true;
      final provider = CroppedImageProvider(
        fetchUrl: 'http://server/api/v1/manga/1/chapter/1/page/0',
        cacheKey: 'empty-page-key',
        cacheManager: cache,
      );

      final err = await tester.runAsync(() {
        final errCompleter = Completer<Object>();
        final stream = provider.resolve(ImageConfiguration.empty);
        final listener = ImageStreamListener(
          (info, _) => info.dispose(),
          onError: (err, _) {
            if (!errCompleter.isCompleted) errCompleter.complete(err);
          },
        );
        stream.addListener(listener);
        return errCompleter.future.whenComplete(
          () => stream.removeListener(listener),
        );
      });
      expect(err, isA<StateError>());
      expect(cache.removedKeys, contains('empty-page-key'));
      await tester.pump();
    },
  );

  testWidgets(
    'ServerImage(cropBorders: true) shows loading placeholder, surfaces Reload on error, and recovers via retryFailedReaderPages',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cache = _ControllableCache(pngBytes);
      final pending = Completer<File>();
      cache.pending = pending;

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          authCredentialsStoreProvider.overrideWith(_Auth.new),
          authTypeKeyProvider.overrideWith(_BasicAuthType.new),
          credentialsProvider.overrideWith(_Basic.new),
          serverPageCacheManagerProvider.overrideWithValue(cache),
          textureLimitProvider.overrideWith((ref) async => 4096),
        ],
      );
      addTearDown(container.dispose);
      await container.read(textureLimitProvider.future);

      late WidgetRef capturedRef;
      var imageBuilderCalls = 0;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return ServerImage(
                    imageUrl: '/api/v1/manga/1/chapter/1/page/0',
                    cropBorders: true,
                    showReloadButton: true,
                    progressIndicatorBuilder: (_, _, _) =>
                        const Text('LOADING_CROP'),
                    imageBuilder: (context, imageProvider) {
                      imageBuilderCalls++;
                      return const Text('RENDERED_CROP');
                    },
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // While pending, loading placeholder must be shown — never blank/black.
      expect(cache.fetchCalls, 1);
      expect(find.text('LOADING_CROP'), findsOneWidget);
      expect(find.text('RENDERED_CROP'), findsNothing);
      expect(imageBuilderCalls, 0);

      // Fail the initial page 0 fetch.
      pending.completeError(
        const HttpExceptionWithStatus(500, 'Http status error [500]', uri: null),
      );
      await tester.pump();
      await tester.pump();

      // Reload button must appear and failedReaderPageReloadsProvider must know.
      expect(find.byType(TextButton), findsOneWidget);
      expect(find.text('RENDERED_CROP'), findsNothing);

      // Recover via retryFailedReaderPages (which is a no-op unless failed.value == true).
      await tester.runAsync(() => retryFailedReaderPages(capturedRef));
      await tester.pump();
      for (var i = 0; i < 40 && imageBuilderCalls == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }

      expect(find.text('RENDERED_CROP'), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
      expect(imageBuilderCalls, greaterThan(0));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
