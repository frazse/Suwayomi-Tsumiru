// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

import 'dart:io';
import 'dart:ui' show DisplayFeature;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

bool get hasArmadaGamescopeSession {
  if (kIsWeb || !Platform.isLinux) return false;
  final runtime = Platform.environment['XDG_RUNTIME_DIR'];
  return runtime != null &&
      FileSystemEntity.typeSync(p.join(runtime, 'gamescope-primary')) ==
          FileSystemEntityType.unixDomainSock;
}

final bool _inGamescope = hasArmadaGamescopeSession;
final double _mainScale = _readMainScale();

double _readMainScale() {
  final scale = double.tryParse(
    Platform.environment['TSUMIRU_GAMESCOPE_SCALE'] ?? '',
  );
  return scale != null && scale.isFinite ? scale.clamp(1.0, 2.0) : 1.4;
}

/// Lays out the app at handheld UI sizes, then paints directly into its
/// existing native-resolution surface. The compositor still controls output size.
class GamescopeViewport extends StatelessWidget {
  const GamescopeViewport({
    super.key,
    required this.child,
    this.companion = false,
    this.scale,
  });
  final Widget child;
  final bool companion;
  @visibleForTesting
  final double? scale;

  @override
  Widget build(BuildContext context) {
    final factor =
        scale ?? (_inGamescope ? (companion ? 2.0 : _mainScale) : 1.0);
    if (factor == 1) return child;
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest / factor;
        return FittedBox(
          fit: BoxFit.fill,
          child: SizedBox.fromSize(
            size: size,
            child: MediaQuery(
              data: media.copyWith(
                size: size,
                devicePixelRatio: media.devicePixelRatio * factor,
                padding: media.padding / factor,
                viewPadding: media.viewPadding / factor,
                viewInsets: media.viewInsets / factor,
                systemGestureInsets: media.systemGestureInsets / factor,
                displayFeatures: [
                  for (final feature in media.displayFeatures)
                    DisplayFeature(
                      bounds: Rect.fromLTRB(
                        feature.bounds.left / factor,
                        feature.bounds.top / factor,
                        feature.bounds.right / factor,
                        feature.bounds.bottom / factor,
                      ),
                      type: feature.type,
                      state: feature.state,
                    ),
                ],
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
