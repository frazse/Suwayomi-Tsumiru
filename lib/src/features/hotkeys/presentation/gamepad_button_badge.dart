// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../constants/db_keys.dart';
import '../../../global_providers/global_providers.dart';
import '../../../utils/theme/brand.dart';

/// Standard handheld/console gamepad button glyphs shown as contextual UI prompts.
enum GamepadButton {
  a('A', isFace: true),
  b('B', isFace: true),
  x('X', isFace: true),
  y('Y', isFace: true),
  l1('L1', isFace: false),
  r1('R1', isFace: false),
  l2('L2', isFace: false),
  r2('R2', isFace: false),
  start('START', isFace: false),
  select('SELECT', isFace: false);

  const GamepadButton(this.label, {required this.isFace});

  final String label;
  final bool isFace;
}

/// User preference for showing console-style controller button badges.
enum GamepadPromptMode {
  auto(
    label: 'Auto',
    description: 'Show when a controller is connected or pressed',
  ),
  alwaysOn(
    label: 'Always on',
    description: 'Always show controller button prompts',
  ),
  off(
    label: 'Off',
    description: 'Hide controller button prompts',
  );

  const GamepadPromptMode({required this.label, required this.description});

  final String label;
  final String description;

  static GamepadPromptMode fromStorage(String? raw) {
    if (raw == null || raw.isEmpty) return GamepadPromptMode.auto;
    for (final mode in values) {
      if (mode.name == raw) return mode;
    }
    return GamepadPromptMode.auto;
  }
}

/// Persisted preference for controller button prompt visibility.
class GamepadPromptModeNotifier extends Notifier<GamepadPromptMode> {
  @override
  GamepadPromptMode build() {
    try {
      final prefs = ref.watch(sharedPreferencesProvider);
      final raw =
          prefs.getString(DBKeys.gamepadButtonPrompts.name) ??
          (DBKeys.gamepadButtonPrompts.initial as String);
      return GamepadPromptMode.fromStorage(raw);
    } catch (_) {
      return GamepadPromptMode.auto;
    }
  }

  Future<void> update(GamepadPromptMode mode) async {
    state = mode;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(DBKeys.gamepadButtonPrompts.name, mode.name);
    } catch (_) {}
  }
}

final gamepadPromptModeProvider =
    NotifierProvider<GamepadPromptModeNotifier, GamepadPromptMode>(
      GamepadPromptModeNotifier.new,
    );

/// Tracks whether a hardware gamepad was detected or pressed during this session.
class GamepadDetectedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setDetected(bool detected) {
    if (state != detected) state = detected;
  }
}

final gamepadDetectedProvider =
    NotifierProvider<GamepadDetectedNotifier, bool>(
      GamepadDetectedNotifier.new,
    );

/// Effective visibility of console-style gamepad button prompts (`X`, `Y`,
/// `L1`, `R1`, `L2`, `R2`, `SELECT`) based on [gamepadPromptModeProvider] and
/// [gamepadDetectedProvider].
final gamepadPromptsVisibleProvider = Provider<bool>((ref) {
  final mode = ref.watch(gamepadPromptModeProvider);
  return switch (mode) {
    GamepadPromptMode.alwaysOn => true,
    GamepadPromptMode.off => false,
    GamepadPromptMode.auto => ref.watch(gamepadDetectedProvider),
  };
});

/// Compact, console-style glyph pill/circle for a single [GamepadButton].
class GamepadButtonBadge extends ConsumerWidget {
  const GamepadButtonBadge(
    this.button, {
    super.key,
    this.onAccent = false,
    this.compact = false,
    this.forceVisible = false,
    this.margin,
  });

  final GamepadButton button;

  /// Use high-contrast translucent styling suitable for placement inside
  /// filled primary/accent buttons (e.g. Resume FAB).
  final bool onAccent;

  /// Smaller footprint suited for corner overlays on [IconButton]s.
  final bool compact;

  /// Bypasses [gamepadPromptsVisibleProvider] (useful in tests/previews).
  final bool forceVisible;

  /// Optional outer margin applied only when the badge is visible.
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visible = forceVisible || ref.watch(gamepadPromptsVisibleProvider);
    if (!visible) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final bgColor = onAccent
        ? OnImage.shadow.withValues(alpha: 0.28)
        : cs.surfaceContainerHighest;
    final borderColor = onAccent
        ? OnImage.text.withValues(alpha: 0.55)
        : cs.outlineVariant.withValues(alpha: 0.85);
    final fgColor = onAccent ? OnImage.text : cs.onSurface;

    final double height = compact ? 15 : 19;
    final double fontSize = compact ? 8.5 : 10.5;
    final bool circle = button.isFace;

    return IgnorePointer(
      child: Container(
        height: height,
        margin: margin,
        constraints: BoxConstraints(
          minWidth: circle ? height : (compact ? 20 : 25),
        ),
        padding: circle
            ? EdgeInsets.zero
            : EdgeInsets.symmetric(horizontal: compact ? 4 : 5.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bgColor,
          shape: circle ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: circle ? null : BorderRadius.circular(compact ? 4 : 5),
          border: Border.all(color: borderColor, width: 1),
        ),
        child: Text(
          button.label,
          maxLines: 1,
          softWrap: false,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: fgColor,
            fontSize: fontSize,
            fontWeight: FontWeight.w800,
            height: 1.0,
            letterSpacing: circle ? 0 : -0.2,
          ),
        ),
      ),
    );
  }
}

/// Overlays a small corner [GamepadButtonBadge] on an [IconButton] or action
/// button without altering its layout size.
class GamepadIconPrompt extends ConsumerWidget {
  const GamepadIconPrompt({
    super.key,
    required this.button,
    required this.child,
    this.enabled = true,
    this.alignment = Alignment.bottomRight,
    this.inset = const EdgeInsets.only(right: 2, bottom: 2),
  });

  final GamepadButton button;
  final Widget child;
  final bool enabled;
  final AlignmentGeometry alignment;
  final EdgeInsetsGeometry inset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!enabled || !ref.watch(gamepadPromptsVisibleProvider)) {
      return child;
    }
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: Align(
              alignment: alignment,
              child: Padding(
                padding: inset,
                child: GamepadButtonBadge(
                  button,
                  compact: true,
                  forceVisible: true,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Wraps a [PreferredSizeWidget] (such as a [TabBar]) with flanking `L1` / `R1`
/// shoulder prompts when gamepad prompts are visible.
class GamepadTabBarFrame extends ConsumerWidget
    implements PreferredSizeWidget {
  const GamepadTabBarFrame({
    super.key,
    required this.tabBar,
    this.enabled = true,
  });

  final PreferredSizeWidget tabBar;
  final bool enabled;

  @override
  Size get preferredSize => tabBar.preferredSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!enabled || !ref.watch(gamepadPromptsVisibleProvider)) {
      return tabBar;
    }
    return Row(
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 10, right: 2),
          child: GamepadButtonBadge(GamepadButton.l1, forceVisible: true),
        ),
        Expanded(child: tabBar),
        const Padding(
          padding: EdgeInsets.only(left: 2, right: 10),
          child: GamepadButtonBadge(GamepadButton.r1, forceVisible: true),
        ),
      ],
    );
  }
}
