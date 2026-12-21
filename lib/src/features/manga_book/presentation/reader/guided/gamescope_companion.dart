// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const _primaryDisplay = 'gamescope-primary';
const _secondaryDisplay = 'gamescope-secondary';

bool _hasDisplay(String name) {
  final runtime = Platform.environment['XDG_RUNTIME_DIR'];
  return runtime != null &&
      FileSystemEntity.typeSync(p.join(runtime, name)) ==
          FileSystemEntityType.unixDomainSock;
}

bool get hasArmadaGamescopeSession => _hasDisplay(_primaryDisplay);

Stream<MethodCall> _messages(Socket socket) =>
    utf8.decoder.bind(socket).transform(const LineSplitter()).map((line) {
      final message = jsonDecode(line) as Map<String, dynamic>;
      return MethodCall(message['method'] as String, message['arguments']);
    });

void _write(Socket socket, MethodCall call) {
  socket.writeln(
    jsonEncode({'method': call.method, 'arguments': call.arguments}),
  );
}

/// Runs the normal Linux companion UI in the lower panel's Wayland session.
class GamescopeCompanion {
  GamescopeCompanion(this._onEvent);

  final void Function(MethodCall) _onEvent;
  final _state = <String, MethodCall>{};
  var _mode = 'library';
  bool _enabled = false;
  Future<bool>? _starting;
  _GamescopeSession? _session;
  Timer? _retry;
  bool _shown = false;

  bool get available => _hasDisplay(_secondaryDisplay);

  Future<bool> activate() async {
    _enabled = true;
    if (_shown) return true;
    if (available) {
      _retry?.cancel();
      _retry = null;
      return _starting ??= _start().whenComplete(() => _starting = null);
    }
    // Armada Control may start the lower compositor after the reader opens.
    _retry ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (available) unawaited(activate());
    });
    return false;
  }

  Future<void> deactivate() async {
    _enabled = false;
    _retry?.cancel();
    _retry = null;
    final session = _session;
    _session = null;
    _setShown(false);
    await session?.close();
    await _starting;
  }

  void update(MethodCall call) {
    if (call.method == 'setMode') {
      _mode = (call.arguments as Map)['mode'] as String;
    } else {
      _state[call.method] = call;
      if ((call.arguments as Map)['activateMode'] == true) {
        _mode = call.method == 'updateDetailsState' ? 'details' : 'library';
      }
      if (_shown) _session?.send(call);
    }
    if (_shown) _session?.send(MethodCall('setMode', {'mode': _mode}));
  }

  Future<bool> _start() async {
    final session = _GamescopeSession();
    _session = session;
    try {
      final ready = await session.start((call) {
        if (identical(_session, session) && call.method.startsWith('on')) {
          _onEvent(call);
        }
      }, () => _disconnected(session));
      if (!ready || !_enabled || !identical(_session, session)) {
        await _disconnected(session);
        return false;
      }
      for (final call in _state.values) {
        session.send(call);
      }
      session.send(MethodCall('setMode', {'mode': _mode}));
      _setShown(true);
      return true;
    } on Exception catch (error) {
      stderr.writeln('Could not open the Gamescope companion: $error');
      await _disconnected(session);
      return false;
    }
  }

  Future<void> _disconnected(_GamescopeSession session) async {
    if (identical(_session, session)) {
      _session = null;
      _setShown(false);
    }
    await session.close();
  }

  void _setShown(bool shown) {
    if (_shown == shown) return;
    _shown = shown;
    _onEvent(MethodCall('onDisplayAvailabilityChanged', {'available': shown}));
  }
}

class _GamescopeSession {
  final _ready = Completer<bool>();
  Directory? _directory;
  ServerSocket? _server;
  Process? _process;
  Socket? _socket;
  bool _closed = false;

  Future<bool> start(
    void Function(MethodCall) onEvent,
    Future<void> Function() onDisconnect,
  ) async {
    _directory = Directory.systemTemp.createTempSync('tsumiru-');
    final address = InternetAddress(
      p.join(_directory!.path, 'companion.sock'),
      type: InternetAddressType.unix,
    );
    final server = await ServerSocket.bind(address, 0);
    if (_closed) {
      await server.close();
      _removeDirectory();
      return false;
    }
    _server = server;
    server.listen((socket) {
      if (_closed || _socket != null) {
        socket.destroy();
        return;
      }
      _socket = socket;
      unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
      _messages(socket).listen(
        (call) {
          if (call.method == 'ready') {
            if (!_ready.isCompleted) _ready.complete(true);
          } else {
            onEvent(call);
          }
        },
        onError: (Object _) => unawaited(onDisconnect()),
        onDone: () => unawaited(onDisconnect()),
        cancelOnError: true,
      );
    }, onError: (Object _) => unawaited(onDisconnect()));

    const armadaLauncher = '/usr/bin/armada-run-bottom';
    final runtime = Platform.environment['XDG_RUNTIME_DIR'];
    final useArmadaLauncher =
        runtime != null &&
        File(p.join(runtime, 'armada-bottom-env')).existsSync() &&
        File(armadaLauncher).existsSync();
    final companionEnv = {
      'TSUMIRU_GAMESCOPE_COMPANION_SOCKET': address.address,
      'TSUMIRU_LINUX_DUAL_SCREEN': '1',
    };
    final companionArgs = [
      Platform.resolvedExecutable,
      '--dual-screen-companion',
    ];
    final process = useArmadaLauncher
        ? await Process.start('/usr/bin/env', [
            '-u',
            'LD_PRELOAD',
            '-u',
            'LD_LIBRARY_PATH',
            armadaLauncher,
            '--defaults',
            '--',
            '/usr/bin/env',
            '-u',
            'LD_PRELOAD',
            '-u',
            'LD_LIBRARY_PATH',
            'GDK_BACKEND=x11',
            for (final entry in companionEnv.entries)
              '${entry.key}=${entry.value}',
            ...companionArgs,
          ])
        : await Process.start(
            companionArgs.first,
            companionArgs.skip(1).toList(),
            environment: {
              ...companionEnv,
              'GDK_BACKEND': 'wayland',
              'WAYLAND_DISPLAY': _secondaryDisplay,
              'GAMESCOPE_WAYLAND_DISPLAY': _secondaryDisplay,
            },
          );
    if (_closed) {
      process.kill();
      return false;
    }
    _process = process;
    unawaited(process.stdout.drain<void>());
    process.stderr.listen(stderr.add);
    unawaited(process.exitCode.then((_) => onDisconnect()));
    return _ready.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () => false,
    );
  }

  void send(MethodCall call) {
    if (_socket case final socket?) _write(socket, call);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_ready.isCompleted) _ready.complete(false);
    _socket?.destroy();
    _process?.kill();
    await _server?.close();
    _removeDirectory();
  }

  void _removeDirectory() {
    final directory = _directory;
    if (directory != null && directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  }
}

class GamescopeCompanionConnection {
  GamescopeCompanionConnection._(this._socket);

  final Socket _socket;

  static Future<GamescopeCompanionConnection?> connect() async {
    final path = Platform.environment['TSUMIRU_GAMESCOPE_COMPANION_SOCKET'];
    if (path == null) return null;
    final socket = await Socket.connect(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) => exit(1)));
    return GamescopeCompanionConnection._(socket);
  }

  Stream<MethodCall> get messages => _messages(_socket);

  void send(MethodCall call) => _write(_socket, call);
}
