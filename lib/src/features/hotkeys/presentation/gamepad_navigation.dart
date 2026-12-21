// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../routes/router_config.dart';
import '../../../utils/extensions/custom_extensions.dart';
import '../../quick_open/presentation/search_stack/search_stack_screen.dart';
import 'gamepad_button_badge.dart';

/// Gamepad-specific intents handled by [GamepadNavigationHost] and overridden
/// locally by screens such as the reader.
class GamepadBackIntent extends Intent {
  const GamepadBackIntent();
}

class GamepadShoulderIntent extends Intent {
  const GamepadShoulderIntent(this.delta);
  final int delta;
}

class GamepadMainTabIntent extends Intent {
  const GamepadMainTabIntent(this.delta);
  final int delta;
}

class GamepadPrimaryActionIntent extends Intent {
  const GamepadPrimaryActionIntent();
}

class GamepadSecondaryActionIntent extends Intent {
  const GamepadSecondaryActionIntent();
}

class GamepadStartIntent extends Intent {
  const GamepadStartIntent();
}

class GamepadToggleNavFocusIntent extends Intent {
  const GamepadToggleNavFocusIntent();
}

/// Per-screen contextual gamepad action callbacks (e.g. Library categories,
/// Filter/Sort organizer, Manga Details resume button).
class GamepadScreenBinding {
  GamepadScreenBinding({
    required this.context,
    this.onCycleSubTab,
    this.onPrimaryAction,
    this.onSecondaryAction,
    this.onSelectAction,
    this.onRecoverFocus,
  });

  final BuildContext context;

  /// L1 (-1) / R1 (+1) sub-tab cycling. Return true if handled.
  final bool Function(int delta)? onCycleSubTab;

  /// X button contextual action (e.g. Resume reading on Manga Details).
  final VoidCallback? onPrimaryAction;

  /// Y button contextual action (e.g. Filter/Sort organizer).
  final VoidCallback? onSecondaryAction;

  /// Select button contextual action (e.g. Quick-Resume focused manga in Library).
  /// Return true if handled; otherwise falls back to toggling nav bar focus.
  final bool Function()? onSelectAction;

  /// Screen-specific focus recovery (e.g. restoring or advancing Catch-up selection)
  /// consulted before falling back to the top-left visible item.
  final bool Function()? onRecoverFocus;

  bool get isActive {
    if (!context.mounted) return false;
    if (!TickerMode.valuesOf(context).enabled) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final excludeFocus = context.findAncestorWidgetOfExactType<ExcludeFocus>();
    if (excludeFocus != null && excludeFocus.excluding) return false;
    return true;
  }
}

/// Registry for active screen gamepad bindings and the shell navigation bar focus scope.
class GamepadNavigationRegistry {
  final List<GamepadScreenBinding> _bindings = [];
  FocusScopeNode? navBarScope;
  void Function({bool focusContent})? _onBranchChanged;

  /// Notifies the gamepad host that the active shell branch changed (e.g. via
  /// touch on the navigation bar, 2nd-screen action, or controller activation)
  /// so focus does not stay trapped on the nav bar or an offstage branch.
  void notifyBranchChanged({bool focusContent = false}) {
    _onBranchChanged?.call(focusContent: focusContent);
  }

  void register(GamepadScreenBinding binding) {
    _bindings.add(binding);
  }

  void unregister(GamepadScreenBinding binding) {
    _bindings.remove(binding);
  }

  /// Returns the most recently mounted active binding (topmost visible screen).
  GamepadScreenBinding? activeBinding() {
    for (var i = _bindings.length - 1; i >= 0; i--) {
      final b = _bindings[i];
      if (b.isActive) return b;
    }
    return null;
  }

  bool invokeSubTab(int delta) {
    for (var i = _bindings.length - 1; i >= 0; i--) {
      final b = _bindings[i];
      if (b.isActive && b.onCycleSubTab != null) {
        if (b.onCycleSubTab!(delta)) return true;
      }
    }
    return false;
  }

  bool invokePrimaryAction() {
    for (var i = _bindings.length - 1; i >= 0; i--) {
      final b = _bindings[i];
      if (b.isActive && b.onPrimaryAction != null) {
        b.onPrimaryAction!();
        return true;
      }
    }
    return false;
  }

  bool invokeSecondaryAction() {
    for (var i = _bindings.length - 1; i >= 0; i--) {
      final b = _bindings[i];
      if (b.isActive && b.onSecondaryAction != null) {
        b.onSecondaryAction!();
        return true;
      }
    }
    return false;
  }

  bool invokeSelectAction() {
    for (var i = _bindings.length - 1; i >= 0; i--) {
      final b = _bindings[i];
      if (b.isActive && b.onSelectAction != null) {
        if (b.onSelectAction!()) return true;
      }
    }
    return false;
  }

  bool invokeRecoverFocus() {
    for (var i = _bindings.length - 1; i >= 0; i--) {
      final b = _bindings[i];
      if (b.isActive && b.onRecoverFocus != null) {
        if (b.onRecoverFocus!()) return true;
      }
    }
    return false;
  }
}

final gamepadNavigationRegistryProvider = Provider<GamepadNavigationRegistry>(
  (ref) => GamepadNavigationRegistry(),
);

/// Hook that registers contextual gamepad handlers for the current screen while mounted.
void useGamepadScreenBinding(
  WidgetRef ref, {
  bool Function(int delta)? onCycleSubTab,
  VoidCallback? onPrimaryAction,
  VoidCallback? onSecondaryAction,
  bool Function()? onSelectAction,
  bool Function()? onRecoverFocus,
}) {
  final context = useContext();
  final cycleRef = useRef(onCycleSubTab);
  cycleRef.value = onCycleSubTab;
  final primaryRef = useRef(onPrimaryAction);
  primaryRef.value = onPrimaryAction;
  final secondaryRef = useRef(onSecondaryAction);
  secondaryRef.value = onSecondaryAction;
  final selectRef = useRef(onSelectAction);
  selectRef.value = onSelectAction;
  final recoverRef = useRef(onRecoverFocus);
  recoverRef.value = onRecoverFocus;

  useEffect(() {
    final registry = ref.read(gamepadNavigationRegistryProvider);
    final binding = GamepadScreenBinding(
      context: context,
      onCycleSubTab: onCycleSubTab == null
          ? null
          : (delta) => cycleRef.value?.call(delta) ?? false,
      onPrimaryAction: onPrimaryAction == null
          ? null
          : () => primaryRef.value?.call(),
      onSecondaryAction: onSecondaryAction == null
          ? null
          : () => secondaryRef.value?.call(),
      onSelectAction: onSelectAction == null
          ? null
          : () => selectRef.value?.call() ?? false,
      onRecoverFocus: onRecoverFocus == null
          ? null
          : () => recoverRef.value?.call() ?? false,
    );
    registry.register(binding);
    return () => registry.unregister(binding);
  }, [
    onCycleSubTab != null,
    onPrimaryAction != null,
    onSecondaryAction != null,
    onSelectAction != null,
    onRecoverFocus != null,
  ]);
}

/// Whether [node] belongs to an active, visible widget on the current top route.
bool isNodeVisiblyInteractive(FocusNode node) {
  if (!node.canRequestFocus || node.skipTraversal) return false;
  if (node is FocusScopeNode) return false;
  final ctx = node.context;
  if (ctx == null || !ctx.mounted) return false;
  if (!TickerMode.valuesOf(ctx).enabled) return false;
  final route = ModalRoute.of(ctx);
  if (route != null && !route.isCurrent) return false;
  final render = ctx.findRenderObject();
  if (render is! RenderBox || !render.hasSize) return false;
  if (render.size.width <= 0 || render.size.height <= 0) return false;
  return true;
}

/// Marks a top toolbar / filter / sort strip as secondary header chrome so
/// initial D-pad focus lands on primary content (e.g. the first list or grid
/// entry) rather than filter chips or toolbar controls, while keeping the strip
/// reachable via directional navigation (e.g. D-pad Up).
class GamepadHeaderChrome extends StatelessWidget {
  const GamepadHeaderChrome({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

bool _isInHeaderChrome(FocusNode node) {
  final ctx = node.context;
  if (ctx == null || !ctx.mounted) return false;
  return ctx.findAncestorWidgetOfExactType<AppBar>() != null ||
      ctx.findAncestorWidgetOfExactType<SliverAppBar>() != null ||
      ctx.findAncestorWidgetOfExactType<TabBar>() != null ||
      ctx.findAncestorWidgetOfExactType<GamepadHeaderChrome>() != null;
}

/// Finds a sensible initial focusable descendant on the active screen when the
/// user starts pressing the D-pad or Left Stick with no leaf widget focused.
FocusNode? findInitialGamepadFocusTarget({
  required FocusScopeNode rootScope,
  FocusScopeNode? excludeScope,
  bool fallbackToExcluded = true,
  bool excludeHeaderChrome = false,
}) {
  final candidates = <FocusNode>[];
  void collect(FocusNode node) {
    if (excludeScope != null && node == excludeScope) return;
    if (isNodeVisiblyInteractive(node) &&
        (!excludeHeaderChrome || !_isInHeaderChrome(node))) {
      candidates.add(node);
    }
    for (final child in node.children) {
      collect(child);
    }
  }

  collect(rootScope);
  if (candidates.isEmpty && excludeScope != null && fallbackToExcluded) {
    // Fall back to including the nav bar if nothing else is focusable.
    void collectAll(FocusNode node) {
      if (isNodeVisiblyInteractive(node) &&
          (!excludeHeaderChrome || !_isInHeaderChrome(node))) {
        candidates.add(node);
      }
      for (final child in node.children) {
        collectAll(child);
      }
    }
    collectAll(rootScope);
  }
  if (candidates.isEmpty) return null;

  // Prefer the topmost-left item inside the main viewport (below app bar / tab bar / right of rail).
  candidates.sort((a, b) {
    final ra = a.rect;
    final rb = b.rect;
    // Prefer body content over AppBar/TabBar controls so focus lands on
    // manga covers / chapters / list tiles instead of category tabs or icons.
    final aInBody = _isInHeaderChrome(a) ? 1 : 0;
    final bInBody = _isInHeaderChrome(b) ? 1 : 0;
    if (aInBody != bInBody) return aInBody.compareTo(bInBody);
    final dy = (ra.top - rb.top).abs();
    if (dy > 24.0) return ra.top.compareTo(rb.top);
    return ra.left.compareTo(rb.left);
  });
  return candidates.first;
}

bool _isEditingText(FocusNode? node) {
  final ctx = node?.context;
  if (ctx == null || !ctx.mounted) return false;
  return ctx.widget is EditableText;
}

bool _isDirectionalKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.arrowUp ||
    key == LogicalKeyboardKey.arrowDown ||
    key == LogicalKeyboardKey.arrowLeft ||
    key == LogicalKeyboardKey.arrowRight;

bool _isGamepadButtonKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.gameButtonA ||
    key == LogicalKeyboardKey.gameButtonB ||
    key == LogicalKeyboardKey.gameButtonX ||
    key == LogicalKeyboardKey.gameButtonY ||
    key == LogicalKeyboardKey.gameButtonLeft1 ||
    key == LogicalKeyboardKey.gameButtonRight1 ||
    key == LogicalKeyboardKey.gameButtonLeft2 ||
    key == LogicalKeyboardKey.gameButtonRight2 ||
    key == LogicalKeyboardKey.gameButtonStart ||
    key == LogicalKeyboardKey.gameButtonSelect;

/// Wraps the application shell to provide full console-style controller
/// navigation: D-pad & Left Stick spatial focus, auto-focus bootstrap,
/// smooth auto scroll-into-view, Right Stick scrolling, and A/B/X/Y/L1/R1/L2/R2/Start/Select.
class GamepadNavigationHost extends ConsumerStatefulWidget {
  const GamepadNavigationHost({
    super.key,
    required this.focusScopeNode,
    required this.onOpenSearch,
    required this.child,
  });

  final FocusScopeNode focusScopeNode;
  final VoidCallback onOpenSearch;
  final Widget child;

  @override
  ConsumerState<GamepadNavigationHost> createState() =>
      _GamepadNavigationHostState();
}

class _GamepadNavigationHostState extends ConsumerState<GamepadNavigationHost> {
  static const _gamepadChannel = MethodChannel('tsumiru/gamepad');

  FocusNode? _lastScrolledFocus;
  late final GamepadNavigationRegistry _registry;
  bool _controllerNavigationActive = false;
  bool _focusRecoveryScheduled = false;
  final _gamepadClock = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    _registry = ref.read(gamepadNavigationRegistryProvider);
    FocusManager.instance.addListener(_onFocusManagerChanged);
    FocusManager.instance.addHighlightModeListener(_onHighlightModeChanged);
    HardwareKeyboard.instance.addHandler(_onHardwareKeyEvent);
    FocusManager.instance.addEarlyKeyEventHandler(_onEarlyKeyEvent);
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.linux)) {
      _gamepadChannel.setMethodCallHandler(_onGamepadMethodCall);
      unawaited(_detectConnectedGamepad());
    }
    _registry._onBranchChanged = _resetFocusAfterBranchChange;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ensureRootScopeFocusedIfUnfocused();
    });
  }

  Future<void> _detectConnectedGamepad() async {
    try {
      final connected =
          await _gamepadChannel.invokeMethod<bool>('hasConnectedGamepad') ??
          false;
      if (connected && mounted) {
        ref.read(gamepadDetectedProvider.notifier).setDetected(true);
      }
    } catch (_) {
      // Ignore on platforms/tests without native gamepad channel registration.
    }
  }

  @override
  void dispose() {
    if (_registry._onBranchChanged == _resetFocusAfterBranchChange) {
      _registry._onBranchChanged = null;
    }
    FocusManager.instance.removeListener(_onFocusManagerChanged);
    FocusManager.instance.removeHighlightModeListener(_onHighlightModeChanged);
    HardwareKeyboard.instance.removeHandler(_onHardwareKeyEvent);
    FocusManager.instance.removeEarlyKeyEventHandler(_onEarlyKeyEvent);
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.linux)) {
      _gamepadChannel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  bool _hasTopPopupRoute() {
    final rootNav = rootNavigatorKey.currentState;
    if (rootNav == null) return false;
    bool topIsPopup = false;
    rootNav.popUntil((route) {
      topIsPopup = route is PopupRoute;
      return true;
    });
    return topIsPopup;
  }

  void _ensureRootScopeFocusedIfUnfocused({bool applyImmediately = false}) {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary != FocusManager.instance.rootScope) return;
    if (_hasTopPopupRoute()) return;
    if (widget.focusScopeNode.context == null) return;
    widget.focusScopeNode.requestFocus();
    if (applyImmediately &&
        SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.persistentCallbacks) {
      FocusManager.instance.applyFocusChangesIfNeeded();
    }
  }

  bool _isInPopupRoute(FocusNode? node) {
    final ctx = node?.context;
    if (ctx == null || !ctx.mounted) return false;
    return ModalRoute.of(ctx) is PopupRoute;
  }

  bool _isScopeVisiblyActive(FocusScopeNode scope) {
    final ctx = scope.context;
    if (ctx == null || !ctx.mounted) return false;
    if (!TickerMode.valuesOf(ctx).enabled) return false;
    final route = ModalRoute.of(ctx);
    if (route != null && !route.isCurrent) return false;
    return true;
  }

  bool _isInsideScope(FocusNode node, FocusScopeNode scope) =>
      node == scope || node.ancestors.contains(scope);

  bool _isNavBarEscapeKey(FocusScopeNode navScope, LogicalKeyboardKey key) {
    final rect = navScope.rect;
    if (rect.isEmpty) {
      return key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.arrowUp;
    }
    final isVerticalRail = rect.height >= rect.width;
    return isVerticalRail
        ? key == LogicalKeyboardKey.arrowRight
        : key == LogicalKeyboardKey.arrowUp;
  }

  void _resetFocusAfterBranchChange({
    bool focusContent = false,
    int remainingFrames = 3,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_hasTopPopupRoute()) return;
      final registry = ref.read(gamepadNavigationRegistryProvider);
      final navScope = registry.navBarScope;
      if (focusContent &&
          (_controllerNavigationActive ||
              FocusManager.instance.highlightMode == FocusHighlightMode.traditional)) {
        if (registry.invokeRecoverFocus()) {
          return;
        }
        final target = findInitialGamepadFocusTarget(
          rootScope: widget.focusScopeNode,
          excludeScope: navScope,
          fallbackToExcluded: false,
          excludeHeaderChrome: true,
        );
        if (target != null) {
          target.requestFocus();
          return;
        }
        if (remainingFrames > 0) {
          // TabBarView may take an extra frame to mount the target page when
          // jumping across non-adjacent tabs.
          if (widget.focusScopeNode.context != null) {
            widget.focusScopeNode.requestFocus();
          }
          _resetFocusAfterBranchChange(
            focusContent: true,
            remainingFrames: remainingFrames - 1,
          );
          return;
        }
      }
      // Release focus from the nav bar, header tab, or offstage branch back to
      // the root scope without showing a focus ring in touch/mouse mode.
      if (widget.focusScopeNode.context != null) {
        widget.focusScopeNode.requestFocus();
      }
    });
  }

  void _onHighlightModeChanged(FocusHighlightMode mode) {
    if (mode != FocusHighlightMode.touch) return;
    _controllerNavigationActive = false;
    // Clear controller focus ring from buttons/tiles when switching back to touch,
    // without disturbing active text input or the reader shortcut node.
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null ||
        _isEditingText(primary) ||
        primary.debugLabel == 'reader-scroll') {
      return;
    }
    final navScope = ref.read(gamepadNavigationRegistryProvider).navBarScope;
    if (navScope != null && _isInsideScope(primary, navScope)) {
      // Never leave focus parked on navBarScope after switching to touch.
      if (widget.focusScopeNode.context != null) {
        widget.focusScopeNode.requestFocus();
      }
      return;
    }
    if (primary is FocusScopeNode) return;
    primary.unfocus();
  }

  /// Runs BEFORE [FocusManager.handleKeyMessage]. If focus is absent (cold
  /// launch or unfocused state), synchronously restores [widget.focusScopeNode]
  /// so [FocusManager] never drops the very first directional or gamepad key
  /// press, then returns `false` so [FocusManager] flips `highlightMode` to
  /// `traditional` and dispatches the event normally.
  bool _onHardwareKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;
    final isDir = _isDirectionalKey(key);
    final isButton = _isGamepadButtonKey(key);
    if (!isDir && !isButton) return false;

    if (isDir) {
      final hw = HardwareKeyboard.instance;
      if (hw.isAltPressed || hw.isControlPressed || hw.isMetaPressed) {
        return false;
      }
    }

    _controllerNavigationActive = true;
    if (isButton) {
      ref.read(gamepadDetectedProvider.notifier).setDetected(true);
    }
    _ensureRootScopeFocusedIfUnfocused(applyImmediately: true);
    return false;
  }

  /// Runs INSIDE [FocusManager.handleKeyMessage] AFTER `highlightMode` has
  /// flipped to `traditional`. Bootstraps directional focus onto the first
  /// visible interactive widget on screen when no leaf widget holds focus, and
  /// lets D-pad escape the navigation bar scope back into page content.
  KeyEventResult _onEarlyKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (!_isDirectionalKey(key)) return KeyEventResult.ignored;
    // Never steal modified keyboard shortcuts such as Alt+Left (GoBack).
    final hw = HardwareKeyboard.instance;
    if (hw.isAltPressed || hw.isControlPressed || hw.isMetaPressed) {
      return KeyEventResult.ignored;
    }

    final primary = FocusManager.instance.primaryFocus;
    if (_isEditingText(primary)) return KeyEventResult.ignored;

    final registry = ref.read(gamepadNavigationRegistryProvider);
    final navScope = registry.navBarScope;
    final hasValidLeafFocus =
        primary != null && isNodeVisiblyInteractive(primary);

    // Allow D-pad Right (from vertical NavigationRail) or Up (from bottom
    // NavigationBar) to escape navBarScope directly into the page content.
    if (hasValidLeafFocus &&
        navScope != null &&
        _isInsideScope(primary, navScope) &&
        _isNavBarEscapeKey(navScope, key)) {
      final contentTarget = findInitialGamepadFocusTarget(
        rootScope: widget.focusScopeNode,
        excludeScope: navScope,
        fallbackToExcluded: false,
      );
      if (contentTarget != null) {
        contentTarget.requestFocus();
        return KeyEventResult.handled;
      }
    }

    // If focus is currently absent or sitting on a non-leaf scope (or hidden branch),
    // jump immediately to the first visible interactive widget on screen.
    if (!hasValidLeafFocus) {
      // Respect active modal scopes (dialogs / sheets / drawers), but never
      // trap focus in navBarScope or an offstage branch scope.
      final candidateScope = primary is FocusScopeNode
          ? primary
          : primary?.enclosingScope;
      final useCandidateScope =
          candidateScope != null &&
          candidateScope != FocusManager.instance.rootScope &&
          candidateScope != navScope &&
          _isScopeVisiblyActive(candidateScope);
      final activeScope = useCandidateScope
          ? candidateScope
          : widget.focusScopeNode;
      final excludeScope = _isInPopupRoute(activeScope) ? null : navScope;

      var target = findInitialGamepadFocusTarget(
        rootScope: activeScope,
        excludeScope: excludeScope,
      );
      if (target == null && activeScope != widget.focusScopeNode) {
        target = findInitialGamepadFocusTarget(
          rootScope: widget.focusScopeNode,
          excludeScope: navScope,
        );
      }
      if (target != null) {
        target.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _scheduleFocusRecovery({int remainingFrames = 3}) {
    if (_focusRecoveryScheduled) return;
    _focusRecoveryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusRecoveryScheduled = false;
      if (!mounted || !_controllerNavigationActive) return;
      if (FocusManager.instance.highlightMode !=
          FocusHighlightMode.traditional) {
        return;
      }
      if (_hasTopPopupRoute()) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null &&
          (primary.debugLabel == 'reader-scroll' ||
              _isEditingText(primary) ||
              isNodeVisiblyInteractive(primary))) {
        return;
      }
      final router = GoRouter.maybeOf(context);
      final loc = router?.routerDelegate.currentConfiguration.uri.path ?? '';
      if (loc.contains('/chapter/')) return;

      if (_registry.invokeRecoverFocus()) {
        return;
      }

      final target = findInitialGamepadFocusTarget(
        rootScope: widget.focusScopeNode,
        excludeScope: _registry.navBarScope,
        fallbackToExcluded: false,
        excludeHeaderChrome: true,
      );
      if (target != null) {
        target.requestFocus();
        return;
      }
      if (remainingFrames > 0) {
        _scheduleFocusRecovery(remainingFrames: remainingFrames - 1);
      }
    });
  }

  /// Keeps the newly focused widget comfortably inside its enclosing Scrollable
  /// viewport when navigating with a controller or keyboard, and recovers focus
  /// if the focused item disappears (e.g. removed by a Library Unread filter).
  void _onFocusManagerChanged() {
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
      return;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null ||
        primary is FocusScopeNode ||
        !isNodeVisiblyInteractive(primary)) {
      if (_controllerNavigationActive &&
          primary?.debugLabel != 'reader-scroll' &&
          !_isEditingText(primary)) {
        _scheduleFocusRecovery();
      }
      return;
    }
    if (primary == _lastScrolledFocus || _isEditingText(primary)) {
      return;
    }
    _lastScrolledFocus = primary;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (FocusManager.instance.primaryFocus != primary) return;
      final ctx = primary.context;
      if (ctx == null || !ctx.mounted) return;
      if (!isNodeVisiblyInteractive(primary)) return;
      final scrollable = Scrollable.maybeOf(ctx);
      if (scrollable == null) return;
      final scrollableRender = scrollable.context.findRenderObject();
      final itemRender = ctx.findRenderObject();
      if (scrollableRender is! RenderBox || itemRender is! RenderBox) return;
      if (!scrollableRender.hasSize || !itemRender.hasSize) return;

      final axis = axisDirectionToAxis(scrollable.axisDirection);
      final topLeft = itemRender.localToGlobal(
        Offset.zero,
        ancestor: scrollableRender,
      );
      final itemRect = topLeft & itemRender.size;
      final viewSize = scrollableRender.size;
      const comfortMargin = 56.0;

      if (axis == Axis.vertical) {
        if (itemRect.top < comfortMargin) {
          unawaited(
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.15,
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOutCubic,
            ),
          );
        } else if (itemRect.bottom > viewSize.height - comfortMargin) {
          unawaited(
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.85,
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOutCubic,
            ),
          );
        }
      } else {
        if (itemRect.left < comfortMargin) {
          unawaited(
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.15,
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOutCubic,
            ),
          );
        } else if (itemRect.right > viewSize.width - comfortMargin) {
          unawaited(
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.85,
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOutCubic,
            ),
          );
        }
      }
    });
  }

  Future<dynamic> _onGamepadMethodCall(MethodCall call) async {
    if (call.method == 'connected' && call.arguments is bool && mounted) {
      ref
          .read(gamepadDetectedProvider.notifier)
          .setDetected(call.arguments as bool);
    }
    if (call.method == 'key' && mounted) {
      final button = call.arguments;
      if (button == 'left2' || button == 'right2') {
        // Shell navigation should work before a Flutter leaf receives focus.
        _controllerNavigationActive = true;
        ref.read(gamepadDetectedProvider.notifier).setDetected(true);
        if (_cycleMainBranch(button == 'left2' ? -1 : 1)) return null;
      }
      _dispatchLinuxGamepadKey(button);
    }
    if (call.method == 'rightStick') {
      final args = call.arguments as Map?;
      if (args == null) return null;
      final dy = (args['dy'] as num?)?.toDouble() ?? 0.0;
      final dx = (args['dx'] as num?)?.toDouble() ?? 0.0;
      _scrollWithRightStick(dx, dy);
    }
    return null;
  }

  void _dispatchLinuxGamepadKey(Object? name) {
    final (physical, logical) = switch (name) {
      'a' => (PhysicalKeyboardKey.gameButtonA, LogicalKeyboardKey.gameButtonA),
      'b' => (PhysicalKeyboardKey.gameButtonB, LogicalKeyboardKey.gameButtonB),
      'x' => (PhysicalKeyboardKey.gameButtonX, LogicalKeyboardKey.gameButtonX),
      'y' => (PhysicalKeyboardKey.gameButtonY, LogicalKeyboardKey.gameButtonY),
      'left1' => (
        PhysicalKeyboardKey.gameButtonLeft1,
        LogicalKeyboardKey.gameButtonLeft1,
      ),
      'right1' => (
        PhysicalKeyboardKey.gameButtonRight1,
        LogicalKeyboardKey.gameButtonRight1,
      ),
      'left2' => (
        PhysicalKeyboardKey.gameButtonLeft2,
        LogicalKeyboardKey.gameButtonLeft2,
      ),
      'right2' => (
        PhysicalKeyboardKey.gameButtonRight2,
        LogicalKeyboardKey.gameButtonRight2,
      ),
      'select' => (
        PhysicalKeyboardKey.gameButtonSelect,
        LogicalKeyboardKey.gameButtonSelect,
      ),
      'start' => (
        PhysicalKeyboardKey.gameButtonStart,
        LogicalKeyboardKey.gameButtonStart,
      ),
      // Use distinct HID gamepad keys so a physical keyboard arrow may be held
      // while the controller runs its own directional repeat.
      'left' => (PhysicalKeyboardKey.gameButton1, LogicalKeyboardKey.arrowLeft),
      'right' => (
        PhysicalKeyboardKey.gameButton2,
        LogicalKeyboardKey.arrowRight,
      ),
      'up' => (PhysicalKeyboardKey.gameButton3, LogicalKeyboardKey.arrowUp),
      'down' => (PhysicalKeyboardKey.gameButton4, LogicalKeyboardKey.arrowDown),
      _ => (null, null),
    };
    if (physical == null || logical == null) return;
    final dispatch = ui.PlatformDispatcher.instance.onKeyData;
    for (final type in [ui.KeyEventType.down, ui.KeyEventType.up]) {
      dispatch?.call(
        ui.KeyData(
          timeStamp: _gamepadClock.elapsed,
          type: type,
          physical: physical.usbHidUsage,
          logical: logical.keyId,
          character: null,
          // Flutter dispatches standalone synthesized events without waiting
          // for a corresponding raw keyboard message.
          synthesized: true,
          deviceType: ui.KeyEventDeviceType.gamepad,
        ),
      );
    }
  }

  void _scrollWithRightStick(double dx, double dy) {
    if (!mounted) return;
    if (dy.abs() < 0.01 && dx.abs() < 0.01) return;

    ScrollPosition? findScrollPosition() {
      final primaryCtx = FocusManager.instance.primaryFocus?.context;
      if (primaryCtx != null && primaryCtx.mounted) {
        final s = Scrollable.maybeOf(primaryCtx);
        if (s != null &&
            s.position.hasPixels &&
            s.position.maxScrollExtent > 0) {
          return s.position;
        }
      }
      // Fall back to searching the current route's primary scrollable.
      ScrollPosition? found;
      void visit(Element el) {
        if (found != null) return;
        if (el.widget is Scrollable) {
          final state = (el as StatefulElement).state as ScrollableState;
          if (TickerMode.valuesOf(el).enabled &&
              state.position.hasPixels &&
              state.position.maxScrollExtent > 0 &&
              axisDirectionToAxis(state.axisDirection) == Axis.vertical) {
            final route = ModalRoute.of(el);
            if (route == null || route.isCurrent) {
              found = state.position;
              return;
            }
          }
        }
        el.visitChildren(visit);
      }

      final rootCtx = rootNavigatorKey.currentContext ?? context;
      if (rootCtx is Element && rootCtx.mounted) {
        rootCtx.visitChildren(visit);
      }
      return found;
    }

    final pos = findScrollPosition();
    if (pos == null) return;
    final axis = axisDirectionToAxis(pos.axisDirection);
    final delta = (axis == Axis.vertical ? dy : dx) * 26.0;
    if (delta.abs() < 0.5) return;
    final next = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((next - pos.pixels).abs() > 0.25) {
      pos.jumpTo(next);
    }
  }

  void _handleBack() {
    // 1. Close Quick Open overlay first.
    if (ref.read(quickOpenVisibleProvider)) {
      ref.read(quickOpenVisibleProvider.notifier).state = false;
      return;
    }

    // 2. If typing in a text field, unfocus it first.
    final primary = FocusManager.instance.primaryFocus;
    if (_isEditingText(primary)) {
      primary?.unfocus();
      return;
    }

    // 3. Pop active PopupRoute (dialog, modal bottom sheet, popup menu) if any.
    final primaryCtx = primary?.context;
    if (primaryCtx != null && primaryCtx.mounted) {
      final modal = ModalRoute.of(primaryCtx);
      if (modal is PopupRoute) {
        unawaited(Navigator.of(primaryCtx).maybePop());
        return;
      }
      // Close open drawer / endDrawer if focused inside a Scaffold.
      final scaffold = Scaffold.maybeOf(primaryCtx);
      if (scaffold != null &&
          (scaffold.isEndDrawerOpen || scaffold.isDrawerOpen)) {
        Navigator.of(primaryCtx).pop();
        return;
      }
    }

    // Also check root navigator for any top-level dialog/bottom sheet whose
    // focus may not currently be inside it.
    final rootNav = rootNavigatorKey.currentState;
    if (rootNav != null) {
      bool topIsPopup = false;
      rootNav.popUntil((route) {
        topIsPopup = route is PopupRoute;
        return true; // inspect top route without popping
      });
      if (topIsPopup) {
        unawaited(rootNav.maybePop());
        return;
      }
    }

    // 4. Pop GoRouter stack if we're on a pushed screen (e.g. Manga Details, Settings).
    final router = GoRouter.of(context);
    if (router.canPop()) {
      router.pop();
      return;
    }

    // 5. At a non-Library root shell tab, return to Library (branch 0).
    final shell = ref.read(navigationShellStateProvider).shell;
    if (shell != null && shell.currentIndex != 0) {
      shell.goBranch(0);
      _resetFocusAfterBranchChange(focusContent: true);
      return;
    }

    // 6. If focused on the nav bar at Library, return focus to main content.
    final navScope = ref.read(gamepadNavigationRegistryProvider).navBarScope;
    if (navScope != null && navScope.hasFocus) {
      final contentTarget = findInitialGamepadFocusTarget(
        rootScope: widget.focusScopeNode,
        excludeScope: navScope,
        fallbackToExcluded: false,
      );
      contentTarget?.requestFocus();
    }
  }

  bool _cycleMainBranch(int delta) {
    // Don't switch shell branches while a pushed detail/reader route or modal is covering the shell.
    if (GoRouter.of(context).canPop()) return false;
    final shell = ref.read(navigationShellStateProvider).shell;
    if (shell == null) return false;

    final isMediumPlus = context.windowSizeClass >= WindowSizeClass.medium;
    // Matches NavigationShellScreen: phone omits History (branch 2).
    final branches = isMediumPlus
        ? const [0, 1, 2, 3, 4, 5]
        : const [0, 1, 3, 4, 5];
    final currentPos = branches.indexOf(shell.currentIndex);
    final nextPos = currentPos == -1
        ? 0
        : (currentPos + delta) % branches.length;
    final targetBranch = branches[nextPos];
    shell.goBranch(targetBranch);

    // Move focus cleanly into the newly visible branch after frame builds.
    _resetFocusAfterBranchChange(focusContent: true);
    return true;
  }

  void _handleShoulder(int delta) {
    final registry = ref.read(gamepadNavigationRegistryProvider);
    if (registry.invokeSubTab(delta)) {
      _resetFocusAfterBranchChange(focusContent: true);
      return;
    }
    _cycleMainBranch(delta);
  }

  void _handleStart() {
    if (ref.read(quickOpenVisibleProvider)) {
      ref.read(quickOpenVisibleProvider.notifier).state = false;
      return;
    }
    final router = GoRouter.of(context);
    final loc = router.routerDelegate.currentConfiguration.uri.path;
    if (loc.contains('/settings')) {
      if (router.canPop()) router.pop();
      return;
    }
    unawaited(const SettingsRoute().push(context));
  }

  void _handleToggleNavFocus() {
    final registry = ref.read(gamepadNavigationRegistryProvider);
    final navScope = registry.navBarScope;
    if (navScope == null || navScope.context == null) return;
    if (navScope.hasFocus) {
      final contentTarget = findInitialGamepadFocusTarget(
        rootScope: widget.focusScopeNode,
        excludeScope: navScope,
        fallbackToExcluded: false,
      );
      contentTarget?.requestFocus();
    } else {
      navScope.requestFocus();
      navScope.focusInDirection(TraversalDirection.down);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonB): GamepadBackIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonLeft1):
            GamepadShoulderIntent(-1),
        SingleActivator(LogicalKeyboardKey.gameButtonRight1):
            GamepadShoulderIntent(1),
        SingleActivator(LogicalKeyboardKey.gameButtonLeft2):
            GamepadMainTabIntent(-1),
        SingleActivator(LogicalKeyboardKey.gameButtonRight2):
            GamepadMainTabIntent(1),
        SingleActivator(LogicalKeyboardKey.gameButtonX):
            GamepadPrimaryActionIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonY):
            GamepadSecondaryActionIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonStart):
            GamepadStartIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonSelect):
            GamepadToggleNavFocusIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          GamepadBackIntent: CallbackAction<GamepadBackIntent>(
            onInvoke: (_) {
              _handleBack();
              return null;
            },
          ),
          GamepadShoulderIntent: CallbackAction<GamepadShoulderIntent>(
            onInvoke: (intent) {
              _handleShoulder(intent.delta);
              return null;
            },
          ),
          GamepadMainTabIntent: CallbackAction<GamepadMainTabIntent>(
            onInvoke: (intent) {
              _cycleMainBranch(intent.delta);
              return null;
            },
          ),
          GamepadPrimaryActionIntent:
              CallbackAction<GamepadPrimaryActionIntent>(
                onInvoke: (_) {
                  final registry = ref.read(gamepadNavigationRegistryProvider);
                  if (!registry.invokePrimaryAction()) {
                    widget.onOpenSearch();
                  }
                  return null;
                },
              ),
          GamepadSecondaryActionIntent:
              CallbackAction<GamepadSecondaryActionIntent>(
                onInvoke: (_) {
                  final registry = ref.read(gamepadNavigationRegistryProvider);
                  if (!registry.invokeSecondaryAction()) {
                    widget.onOpenSearch();
                  }
                  return null;
                },
              ),
          GamepadStartIntent: CallbackAction<GamepadStartIntent>(
            onInvoke: (_) {
              _handleStart();
              return null;
            },
          ),
          GamepadToggleNavFocusIntent:
              CallbackAction<GamepadToggleNavFocusIntent>(
                onInvoke: (_) {
                  final registry = ref.read(gamepadNavigationRegistryProvider);
                  if (!registry.invokeSelectAction()) {
                    _handleToggleNavFocus();
                  }
                  return null;
                },
              ),
        },
        child: widget.child,
      ),
    );
  }
}
