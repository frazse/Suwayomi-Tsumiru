// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../utils/avif/avif_file_image_io.dart';
import '../../../../../utils/desktop/gamescope_viewport.dart';
import '../../../../../utils/theme/brand.dart';
import '../widgets/reader_mode/infinity_continuous/tall_page_image.dart';
import 'gamescope_companion.dart';

part 'linux_companion_catch_up.dart';
part 'linux_companion_chapters.dart';
part 'linux_companion_library.dart';
part 'linux_companion_reader.dart';

const _channel = MethodChannel('tsumiru/dual_screen');
GamescopeCompanionConnection? _gamescopeConnection;

Future<void> runLinuxDualScreenCompanion() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    _gamescopeConnection = await GamescopeCompanionConnection.connect();
  } on SocketException catch (error) {
    stderr.writeln('Could not connect the Gamescope companion: $error');
    exit(1);
  }
  runApp(const LinuxDualScreenCompanion());
}

typedef _Payload = Map<Object?, Object?>;

_Payload _map(Object? value) => value is Map ? _Payload.from(value) : {};
Iterable<_Payload> _rows(Object? value) =>
    value is List ? value.whereType<Map>().map(_map) : const [];
String _label(Object? value) => value is String ? value : '';
double _number(Object? value) => value is num ? value.toDouble() : 0;
Color _color(Object? value, Color fallback) =>
    value is int ? Color(value) : fallback;

void _send(String method, [Map<String, Object?>? arguments]) {
  if (_gamescopeConnection case final connection?) {
    connection.send(MethodCall(method, arguments));
  } else {
    unawaited(_channel.invokeMethod<void>(method, arguments));
  }
}

void _openChapter(Object? mangaId, Object? chapterId) {
  if (mangaId is int && chapterId is int) {
    _send('onOpenChapter', {'mangaId': mangaId, 'chapterId': chapterId});
  }
}

class LinuxDualScreenCompanion extends StatefulWidget {
  const LinuxDualScreenCompanion({super.key});

  @override
  State<LinuxDualScreenCompanion> createState() =>
      _LinuxDualScreenCompanionState();
}

class _LinuxDualScreenCompanionState extends State<LinuxDualScreenCompanion> {
  final _states = <String, _Payload>{};
  var _mode = 'library';
  bool? _readerDimmed;
  var _readerBlackout = false;
  var _freshShelf = false;
  StreamSubscription<MethodCall>? _connectionSubscription;

  @override
  void initState() {
    super.initState();
    if (_gamescopeConnection case final connection?) {
      _connectionSubscription = connection.messages.listen(
        _receive,
        onError: (Object _) => exit(1),
        onDone: () => exit(0),
        cancelOnError: true,
      );
    } else {
      _channel.setMethodCallHandler((call) async => _receive(call));
    }
    _send('ready');
    unawaited(_restoreReaderDim());
  }

  void _receive(MethodCall call) {
    if (!mounted) return;
    final data = _map(call.arguments);
    setState(() {
      if (call.method == 'setMode') {
        _mode = _label(data['mode']);
      } else {
        _states[call.method] = data;
      }
    });
  }

  Future<void> _restoreReaderDim() async {
    final dimmed = await _channel.invokeMethod<bool>('getReaderDimmed');
    if (!mounted || _readerDimmed != null) return;
    setState(() => _readerDimmed = dimmed ?? false);
  }

  void _updateReaderDisplay({required bool dimmed, required bool blackout}) {
    final changed = _readerDimmed != dimmed;
    setState(() {
      _readerDimmed = dimmed;
      _readerBlackout = blackout;
    });
    if (changed) {
      unawaited(_channel.invokeMethod<void>('setReaderDimmed', dimmed));
    }
  }

  @override
  void dispose() {
    unawaited(_connectionSubscription?.cancel());
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data =
        _states[switch (_mode) {
          'reader' => 'updateState',
          'webtoonSplit' => 'updateWebtoonSplit',
          'details' => 'updateDetailsState',
          _ => 'updateLibraryState',
        }] ??
        {};
    final background = _color(data['backgroundColor'], OnImage.shadow);
    final accent = _color(data['accentColor'], PanelColors.fallbackAccent);
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: ThemeData.estimateBrightnessForColor(background),
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      builder: (_, child) => GamescopeViewport(companion: true, child: child!),
      theme: ThemeData(
        colorScheme: scheme.copyWith(
          surface: _color(data['surfaceColor'], scheme.surface),
          onSurface: _color(data['textColor'], scheme.onSurface),
        ),
      ),
      home: Scaffold(
        backgroundColor: background,
        body: switch (_mode) {
          'reader' => _PagedOverview(
            data: data,
            accent: accent,
            dimmed: _readerDimmed ?? false,
            blackout: _readerBlackout,
            onDisplayChanged: _updateReaderDisplay,
          ),
          'webtoonSplit' => _LongStrip(data: data),
          'details' => _Chapters(data: data),
          _ => _Library(
            data: data,
            fresh: _freshShelf,
            onShelfChanged: (value) => setState(() => _freshShelf = value),
          ),
        },
      ),
    );
  }
}
