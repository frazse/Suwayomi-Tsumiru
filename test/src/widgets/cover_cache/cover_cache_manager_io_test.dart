// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io' as io;

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/widgets/cover_cache/cover_cache_manager_io.dart';

class _FakeResponse extends Fake implements FileServiceResponse {
  _FakeResponse(this._statusCode, {this.onDrain});

  final int _statusCode;
  final void Function()? onDrain;

  @override
  int get statusCode => _statusCode;

  @override
  Stream<List<int>> get content =>
      Stream<List<int>>.fromIterable(const [
        [1, 2, 3],
      ]).map((chunk) {
        onDrain?.call();
        return chunk;
      });
}

class _FakeFileService extends FileService {
  _FakeFileService(this._steps);

  final List<FutureOr<FileServiceResponse> Function()> _steps;
  int calls = 0;

  @override
  Future<FileServiceResponse> get(String url, {Map<String, String>? headers}) {
    final step = _steps[calls++];
    return Future<FileServiceResponse>.sync(step);
  }
}

List<int> _ftyp(String major, List<String> compatible) {
  final size = 16 + 4 * compatible.length;
  return [
    0,
    0,
    0,
    size,
    ...'ftyp'.codeUnits,
    ...major.codeUnits,
    0,
    0,
    0,
    0,
    for (final brand in compatible) ...brand.codeUnits,
  ];
}

void main() {
  group('isAvifHeader', () {
    test('accepts AVIF brands and rejects everything else', () {
      // Accept: avif major, avis major, and avif as a compatible brand.
      expect(isAvifHeader(_ftyp('avif', ['mif1', 'miaf'])), isTrue);
      expect(isAvifHeader(_ftyp('avis', ['avif', 'msf1'])), isTrue);
      expect(isAvifHeader(_ftyp('mif1', ['miaf', 'avif'])), isTrue);

      // Reject: HEIC and MP4, a short header, and JPEG.
      expect(isAvifHeader(_ftyp('heic', ['mif1', 'heic'])), isFalse);
      expect(isAvifHeader(_ftyp('isom', ['isom', 'mp41'])), isFalse);
      expect(isAvifHeader(_ftyp('avif', const []).take(11).toList()), isFalse);
      expect(
        isAvifHeader([
          0xff,
          0xd8,
          0xff,
          0xe0,
          0,
          0x10,
          0x4a,
          0x46,
          0x49,
          0x46,
          0,
          1,
        ]),
        isFalse,
      );
    });
  });

  group('RetryingHttpFileService', () {
    const zeroDelays = [Duration.zero, Duration.zero];

    test('retries transient 5xx responses and drains failed streams', () async {
      var drained = 0;
      final inner = _FakeFileService([
        () => _FakeResponse(500, onDrain: () => drained++),
        () => _FakeResponse(503, onDrain: () => drained++),
        () => _FakeResponse(200),
      ]);
      final service = RetryingHttpFileService(
        inner: inner,
        retryDelays: zeroDelays,
      );

      final res = await service.get('https://example.com/page/0');
      expect(res.statusCode, 200);
      expect(inner.calls, 3);
      expect(drained, 2);
    });

    test('retries transient network exceptions and succeeds', () async {
      final inner = _FakeFileService([
        () => throw const io.HttpException('Connection closed'),
        () => throw TimeoutException('Timed out'),
        () => _FakeResponse(200),
      ]);
      final service = RetryingHttpFileService(
        inner: inner,
        retryDelays: zeroDelays,
      );

      final res = await service.get('https://example.com/page/0');
      expect(res.statusCode, 200);
      expect(inner.calls, 3);
    });

    test('does not retry 4xx client errors', () async {
      final inner = _FakeFileService([
        () => _FakeResponse(404),
        () => _FakeResponse(200),
      ]);
      final service = RetryingHttpFileService(
        inner: inner,
        retryDelays: zeroDelays,
      );

      final res = await service.get('https://example.com/page/0');
      expect(res.statusCode, 404);
      expect(inner.calls, 1);
    });

    test('returns final 5xx once retry budget is exhausted', () async {
      final inner = _FakeFileService([
        () => _FakeResponse(500),
        () => _FakeResponse(500),
        () => _FakeResponse(502),
      ]);
      final service = RetryingHttpFileService(
        inner: inner,
        retryDelays: zeroDelays,
      );

      final res = await service.get('https://example.com/page/0');
      expect(res.statusCode, 502);
      expect(inner.calls, 3);
    });
  });
}
