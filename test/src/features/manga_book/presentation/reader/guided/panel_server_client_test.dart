// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/panel_server_client.dart';

void main() {
  group('normalizePanelServerUrl', () {
    test('handles empty, whitespace, missing scheme, and trailing slashes', () {
      expect(normalizePanelServerUrl(null), '');
      expect(normalizePanelServerUrl(''), '');
      expect(normalizePanelServerUrl('   '), '');
      expect(
        normalizePanelServerUrl('192.168.1.50:4568'),
        'http://192.168.1.50:4568',
      );
      expect(
        normalizePanelServerUrl('  http://192.168.1.50:4568///  '),
        'http://192.168.1.50:4568',
      );
      expect(
        normalizePanelServerUrl('https://panels.example.com/'),
        'https://panels.example.com',
      );
    });
  });

  group('PanelServerClient', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('panel_server_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('checkHealth parses ok, HTTP error, and network failure', () async {
      final okClient = PanelServerClient(
        httpClient: MockClient((req) async {
          expect(req.url.toString(), 'http://192.168.1.50:4568/health');
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'model': 'ragavsachdeva/magiv2',
              'device': 'cpu',
              'loaded': true,
              'cached_pages': 42,
            }),
            200,
          );
        }),
        cacheDirProvider: () async => tempDir,
      );

      final ok = await okClient.checkHealth('192.168.1.50:4568/');
      expect(ok.ok, isTrue);
      expect(ok.model, 'ragavsachdeva/magiv2');
      expect(ok.device, 'cpu');
      expect(ok.loaded, isTrue);
      expect(ok.cachedPages, 42);

      final errClient = PanelServerClient(
        httpClient: MockClient((_) async => http.Response('err', 503)),
        cacheDirProvider: () async => tempDir,
      );
      final err = await errClient.checkHealth('http://192.168.1.50:4568');
      expect(err.ok, isFalse);
      expect(err.error, 'HTTP 503');

      final netClient = PanelServerClient(
        httpClient: MockClient((_) async => throw const SocketException('down')),
        cacheDirProvider: () async => tempDir,
      );
      final net = await netClient.checkHealth('http://192.168.1.50:4568');
      expect(net.ok, isFalse);
      expect(net.error, contains('SocketException'));
    });

    test('fetchPanels caches in memory and on disk across instances', () async {
      var hits = 0;
      final client = PanelServerClient(
        httpClient: MockClient((req) async {
          hits++;
          expect(req.method, 'GET');
          expect(req.url.path, '/api/v1/panels');
          expect(
            req.url.queryParameters['page_url'],
            '/api/v1/manga/1/chapter/2/page/0',
          );
          expect(req.url.queryParameters['rtl'], 'true');
          expect(req.url.queryParameters['crop_borders'], 'false');
          return http.Response(
            jsonEncode({
              'panels': [
                {'left': 0.5, 'top': 0.0, 'right': 1.0, 'bottom': 0.5},
                {'left': 0.0, 'top': 0.0, 'right': 0.5, 'bottom': 0.5},
              ],
            }),
            200,
          );
        }),
        cacheDirProvider: () async => tempDir,
      );

      final first = await client.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: '/api/v1/manga/1/chapter/2/page/0',
      );
      expect(first, isNotNull);
      expect(first!.length, 2);
      expect(first[0].left, closeTo(0.5, 1e-6));
      expect(hits, 1);

      // Synchronous memory cache hit.
      final mem = client.peekMemoryCache(
        serverUrl: 'http://server:4568',
        pageUrl: '/api/v1/manga/1/chapter/2/page/0',
      );
      expect(mem?.length, 2);

      // Second fetch hits memory cache without another HTTP request.
      final second = await client.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: '/api/v1/manga/1/chapter/2/page/0',
      );
      expect(second?.length, 2);
      expect(hits, 1);

      // Wait briefly for unawaited disk write to flush.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Fresh client instance hits disk cache without HTTP call.
      var secondClientHits = 0;
      final freshClient = PanelServerClient(
        httpClient: MockClient((_) async {
          secondClientHits++;
          return http.Response('', 500);
        }),
        cacheDirProvider: () async => tempDir,
      );
      final fromDisk = await freshClient.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: '/api/v1/manga/1/chapter/2/page/0',
      );
      expect(fromDisk?.length, 2);
      expect(secondClientHits, 0);
    });

    test('falls back to POST /api/v1/panels/image on 502', () async {
      final imgFile = File('${tempDir.path}/page0.jpg');
      await imgFile.writeAsBytes(const [1, 2, 3, 4, 5]);

      final methods = <String>[];
      final client = PanelServerClient(
        httpClient: MockClient((req) async {
          methods.add('${req.method} ${req.url.path}');
          if (req.method == 'GET') {
            return http.Response('suwayomi unreachable', 502);
          }
          expect(req.method, 'POST');
          expect(req.url.path, '/api/v1/panels/image');
          expect(req.bodyBytes, [1, 2, 3, 4, 5]);
          return http.Response(
            jsonEncode({
              'panels': [
                {'left': 0.1, 'top': 0.1, 'right': 0.9, 'bottom': 0.9},
              ],
            }),
            200,
          );
        }),
        cacheDirProvider: () async => tempDir,
      );

      final panels = await client.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: '/api/v1/manga/1/chapter/2/page/1',
        localFilePath: imgFile.path,
      );
      expect(panels?.length, 1);
      expect(methods, ['GET /api/v1/panels', 'POST /api/v1/panels/image']);
    });

    test('backs off after network error and resumes after backoff window', () async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      var calls = 0;
      var shouldFail = true;

      final client = PanelServerClient(
        httpClient: MockClient((_) async {
          calls++;
          if (shouldFail) {
            throw const SocketException('offline');
          }
          return http.Response(
            jsonEncode({
              'panels': [
                {'left': 0.0, 'top': 0.0, 'right': 1.0, 'bottom': 1.0},
              ],
            }),
            200,
          );
        }),
        cacheDirProvider: () async => tempDir,
        nowProvider: () => now,
      );

      // First call fails and engages backoff.
      expect(
        await client.fetchPanels(
          serverUrl: 'http://server:4568',
          pageUrl: '/page/1',
        ),
        isNull,
      );
      expect(calls, 1);

      // Within 20s window, request is skipped immediately.
      now = now.add(const Duration(seconds: 5));
      expect(
        await client.fetchPanels(
          serverUrl: 'http://server:4568',
          pageUrl: '/page/2',
        ),
        isNull,
      );
      expect(calls, 1);

      // After 20s window, requests resume.
      shouldFail = false;
      now = now.add(const Duration(seconds: 20));
      final recovered = await client.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: '/page/2',
      );
      expect(recovered?.length, 1);
      expect(calls, 2);
    });

    test('prefetchPages posts batch JSON and deduplicates URLs', () async {
      final batches = <List<dynamic>>[];
      final client = PanelServerClient(
        httpClient: MockClient((req) async {
          expect(req.method, 'POST');
          expect(req.url.path, '/api/v1/panels/prefetch');
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          batches.add(body['page_urls'] as List<dynamic>);
          return http.Response(jsonEncode({'queued': 2}), 200);
        }),
        cacheDirProvider: () async => tempDir,
      );

      await client.prefetchPages(
        serverUrl: 'http://server:4568',
        pageUrls: ['/p/1', '/p/2'],
      );
      await client.prefetchPages(
        serverUrl: 'http://server:4568',
        pageUrls: ['/p/2', '/p/3'],
      );
      await client.prefetchPages(
        serverUrl: 'http://server:4568',
        pageUrls: ['/p/1', '/p/2', '/p/3'],
      );

      expect(batches, [
        ['/p/1', '/p/2'],
        ['/p/3'],
      ]);
    });

    test('single timeout does not engage backoff; consecutive timeouts do', () async {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      var calls = 0;

      final client = PanelServerClient(
        httpClient: MockClient((_) async {
          calls++;
          if (calls <= 2) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          return http.Response(
            jsonEncode({
              'panels': [
                {'left': 0.0, 'top': 0.0, 'right': 1.0, 'bottom': 1.0},
              ],
            }),
            200,
          );
        }),
        cacheDirProvider: () async => tempDir,
        nowProvider: () => now,
      );

      // 1st timeout does NOT engage backoff.
      expect(
        await client.fetchPanels(
          serverUrl: 'http://server:4568',
          pageUrl: '/slow/1',
          timeout: const Duration(milliseconds: 10),
        ),
        isNull,
      );
      expect(calls, 1);

      // Next request still reaches the server immediately (not backed off).
      expect(
        await client.fetchPanels(
          serverUrl: 'http://server:4568',
          pageUrl: '/slow/2',
          timeout: const Duration(milliseconds: 10),
        ),
        isNull,
      );
      expect(calls, 2);

      // After 2 consecutive timeouts, backoff engages.
      expect(
        await client.fetchPanels(
          serverUrl: 'http://server:4568',
          pageUrl: '/slow/3',
          timeout: const Duration(milliseconds: 10),
        ),
        isNull,
      );
      expect(calls, 2);

      // After backoff window expires, requests resume and succeed.
      now = now.add(const Duration(seconds: 21));
      final recovered = await client.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: '/slow/3',
        timeout: const Duration(seconds: 1),
      );
      expect(recovered?.length, 1);
      expect(calls, 3);
    });

    test('file:// pageUrl uploads directly via POST /api/v1/panels/image', () async {
      final imgFile = File('${tempDir.path}/offline_page.jpg');
      await imgFile.writeAsBytes(const [9, 8, 7]);

      final methods = <String>[];
      final client = PanelServerClient(
        httpClient: MockClient((req) async {
          methods.add('${req.method} ${req.url.path}');
          return http.Response(
            jsonEncode({
              'panels': [
                {'left': 0.0, 'top': 0.0, 'right': 1.0, 'bottom': 0.5},
              ],
            }),
            200,
          );
        }),
        cacheDirProvider: () async => tempDir,
      );

      final panels = await client.fetchPanels(
        serverUrl: 'http://server:4568',
        pageUrl: imgFile.uri.toString(),
      );
      expect(panels?.length, 1);
      expect(methods, ['POST /api/v1/panels/image']);
    });
  });
}
