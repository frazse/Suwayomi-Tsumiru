import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tsumiru/src/features/hotkeys/presentation/gamepad_button_badge.dart';
import 'package:tsumiru/src/features/hotkeys/presentation/gamepad_navigation.dart';
import 'package:tsumiru/src/features/hotkeys/presentation/global_shortcut_host.dart';
import 'package:tsumiru/src/routes/router_config.dart';
import 'package:tsumiru/src/widgets/touch_tab_pager.dart';

class _ContextualScreen extends HookConsumerWidget {
  const _ContextualScreen({
    required this.onCycleSubTab,
    required this.onPrimary,
    required this.onSecondary,
    required this.onPushDetails,
  });

  final bool Function(int delta) onCycleSubTab;
  final VoidCallback onPrimary;
  final VoidCallback onSecondary;
  final VoidCallback onPushDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    useGamepadScreenBinding(
      ref,
      onCycleSubTab: onCycleSubTab,
      onPrimaryAction: onPrimary,
      onSecondaryAction: onSecondary,
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Home')),
      body: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          children: [
            ElevatedButton(
              onPressed: onPushDetails,
              child: const Text('Open Details'),
            ),
            ElevatedButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Modal Dialog'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                );
              },
              child: const Text('Open Dialog'),
            ),
          ],
        ),
      ),
    );
  }
}

void main() {
  testWidgets('Linux gamepad events bootstrap focus, activate, and go back', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => GlobalShortcutHost(child: child),
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => _ContextualScreen(
                onCycleSubTab: (_) => false,
                onPrimary: () {},
                onSecondary: () {},
                onPushDetails: () => context.push('/details'),
              ),
            ),
            GoRoute(
              path: '/details',
              builder: (context, state) =>
                  const Scaffold(body: Center(child: Text('DETAILS'))),
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          shortcuts: <ShortcutActivator, Intent>{
            ...WidgetsApp.defaultShortcuts,
            const SingleActivator(LogicalKeyboardKey.gameButtonA):
                const ActivateIntent(),
            const SingleActivator(LogicalKeyboardKey.gameButtonB):
                const DismissIntent(),
          },
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    const channel = MethodChannel('tsumiru/gamepad');
    Future<void> press(String button) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('key', button)),
          (_) {},
        );

    // Clear focus completely to simulate cold launch / returning from touch.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    // Pressing D-pad Down should bootstrap focus onto the first body button.
    await press('down');
    await tester.pumpAndSettle();

    // Pressing Gamepad A activates "Open Details".
    await press('a');
    await tester.pumpAndSettle();
    expect(find.text('DETAILS'), findsOneWidget);

    // Pressing Gamepad B pops back to Home.
    await press('b');
    await tester.pumpAndSettle();
    expect(find.text('DETAILS'), findsNothing);
    expect(find.text('Open Details'), findsOneWidget);
  });

  testWidgets('L1/R1/X/Y invoke active screen contextual gamepad bindings', (
    tester,
  ) async {
    final events = <String>[];
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => GlobalShortcutHost(child: child),
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => _ContextualScreen(
                onCycleSubTab: (delta) {
                  events.add('subtab:$delta');
                  return true;
                },
                onPrimary: () => events.add('primary'),
                onSecondary: () => events.add('secondary'),
                onPushDetails: () {},
              ),
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(child: MaterialApp.router(routerConfig: router)),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonLeft1);
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonX);
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonY);
    await tester.pumpAndSettle();

    expect(events, ['subtab:1', 'subtab:-1', 'primary', 'secondary']);
  });

  testWidgets(
    'Gamepad B dismisses modal dialog before popping underlying route',
    (tester) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => _ContextualScreen(
                  onCycleSubTab: (_) => false,
                  onPrimary: () {},
                  onSecondary: () {},
                  onPushDetails: () {},
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            shortcuts: <ShortcutActivator, Intent>{
              ...WidgetsApp.defaultShortcuts,
              const SingleActivator(LogicalKeyboardKey.gameButtonA):
                  const ActivateIntent(),
              const SingleActivator(LogicalKeyboardKey.gameButtonB):
                  const DismissIntent(),
            },
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Modal Dialog'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
      await tester.pumpAndSettle();
      expect(find.text('Modal Dialog'), findsNothing);
      expect(find.text('Open Dialog'), findsOneWidget);
    },
  );

  testWidgets(
    'Cold-start unfocused directional press immediately enables traditional highlightMode and focuses first button',
    (tester) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => _ContextualScreen(
                  onCycleSubTab: (_) => false,
                  onPrimary: () {},
                  onSecondary: () {},
                  onPushDetails: () {},
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // Simulate touch interaction + completely cleared focus (cold launch on Android).
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(FocusManager.instance.highlightMode, FocusHighlightMode.touch);
      FocusManager.instance.rootScope.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      await tester.pump();

      // A single directional press should immediately switch highlightMode to
      // traditional AND focus the first body button without needing A first.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();

      expect(
        FocusManager.instance.highlightMode,
        FocusHighlightMode.traditional,
      );
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<ElevatedButton>(),
        isNotNull,
      );
    },
  );

  testWidgets(
    'Cold-start unfocused L1/R1/X/Y work immediately without pressing A first',
    (tester) async {
      final events = <String>[];
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => _ContextualScreen(
                  onCycleSubTab: (delta) {
                    events.add('subtab:$delta');
                    return true;
                  },
                  onPrimary: () => events.add('primary'),
                  onSecondary: () => events.add('secondary'),
                  onPushDetails: () {},
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // Clear focus back to rootScope (outside GlobalShortcutHost's scope).
      FocusManager.instance.rootScope.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
      await tester.pumpAndSettle();
      expect(events, ['subtab:1']);

      FocusManager.instance.rootScope.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonY);
      await tester.pumpAndSettle();
      expect(events, ['subtab:1', 'secondary']);
    },
  );

  testWidgets(
    'Switching to Downloads then tapping a NavigationRail tab with touch does not trap D-pad focus in the tab column',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final navBarScope = FocusScopeNode(debugLabel: 'nav-bar');
      addTearDown(navBarScope.dispose);
      late WidgetRef shellRef;

      final router = GoRouter(
        initialLocation: '/library',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              StatefulShellRoute.indexedStack(
                builder: (context, state, navigationShell) {
                  return Consumer(
                    builder: (context, ref, _) {
                      shellRef = ref;
                      ref.read(navigationShellStateProvider).shell =
                          navigationShell;
                      ref.read(gamepadNavigationRegistryProvider).navBarScope =
                          navBarScope;
                      return Material(
                        child: Row(
                          children: [
                            FocusScope(
                              node: navBarScope,
                              child: NavigationRail(
                                selectedIndex: navigationShell.currentIndex,
                                labelType: NavigationRailLabelType.all,
                                onDestinationSelected: (index) {
                                  final activatedFromNav =
                                      navBarScope.hasFocus &&
                                      FocusManager.instance.highlightMode ==
                                          FocusHighlightMode.traditional;
                                  navigationShell.goBranch(index);
                                  ref
                                      .read(gamepadNavigationRegistryProvider)
                                      .notifyBranchChanged(
                                        focusContent: activatedFromNav,
                                      );
                                },
                                destinations: const [
                                  NavigationRailDestination(
                                    icon: Icon(Icons.book),
                                    label: Text('Library'),
                                  ),
                                  NavigationRailDestination(
                                    icon: Icon(Icons.download),
                                    label: Text('Downloads'),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(child: navigationShell),
                          ],
                        ),
                      );
                    },
                  );
                },
                branches: [
                  StatefulShellBranch(
                    routes: [
                      GoRoute(
                        path: '/library',
                        builder: (context, state) => Scaffold(
                          body: Padding(
                            padding: const EdgeInsets.only(top: 80),
                            child: ElevatedButton(
                              onPressed: () {},
                              child: const Text('Library Manga'),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  StatefulShellBranch(
                    routes: [
                      GoRoute(
                        path: '/downloads',
                        builder: (context, state) => Scaffold(
                          body: Padding(
                            padding: const EdgeInsets.only(top: 80),
                            child: ElevatedButton(
                              onPressed: () {},
                              child: const Text('Download Item'),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      const channel = MethodChannel('tsumiru/gamepad');
      Future<void> trigger(String button) =>
          tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(MethodCall('key', button)),
            (_) {},
          );

      // Each trigger must work before D-pad navigation or any other key.
      await trigger('right2');
      await tester.pumpAndSettle();
      expect(find.text('Download Item'), findsOneWidget);
      await trigger('left2');
      await tester.pumpAndSettle();
      expect(find.text('Library Manga'), findsOneWidget);

      // 1. Start on Library with controller focus on the manga button.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(navBarScope.hasFocus, isFalse);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<ElevatedButton>(),
        isNotNull,
      );

      // 2. Simulate tapping the 2nd-screen Download Bar -> navigates to Downloads.
      router.go('/downloads');
      shellRef.read(gamepadNavigationRegistryProvider).notifyBranchChanged();
      await tester.pumpAndSettle();
      expect(find.text('Download Item'), findsOneWidget);

      // 3. Simulate tapping Library on the main screen NavigationRail with touch.
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Library Manga'), findsOneWidget);

      // 4. Press D-pad Down: focus must land on Library content, NOT the nav rail.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(navBarScope.hasFocus, isFalse);
      final focusedButton = FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<ElevatedButton>();
      expect(focusedButton, isNotNull);
    },
  );

  testWidgets(
    'D-pad Right escapes vertical NavigationRail FocusScope into main screen content',
    (tester) async {
      final navBarScope = FocusScopeNode(debugLabel: 'nav-bar');
      addTearDown(navBarScope.dispose);

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => Consumer(
                  builder: (context, ref, _) {
                    ref.read(gamepadNavigationRegistryProvider).navBarScope =
                        navBarScope;
                    return Material(
                      child: Row(
                        children: [
                          FocusScope(
                            node: navBarScope,
                            child: NavigationRail(
                              selectedIndex: 0,
                              labelType: NavigationRailLabelType.all,
                              onDestinationSelected: (_) {},
                              destinations: const [
                                NavigationRailDestination(
                                  icon: Icon(Icons.book),
                                  label: Text('Library'),
                                ),
                                NavigationRailDestination(
                                  icon: Icon(Icons.download),
                                  label: Text('Downloads'),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: Scaffold(
                              body: Padding(
                                padding: const EdgeInsets.only(top: 80),
                                child: ElevatedButton(
                                  onPressed: () {},
                                  child: const Text('Main Content'),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // Move focus explicitly into the NavigationRail (as if via Select or touch).
      navBarScope.requestFocus();
      await tester.pump();
      navBarScope.focusInDirection(TraversalDirection.down);
      await tester.pumpAndSettle();
      expect(navBarScope.hasFocus, isTrue);

      // Pressing D-pad Right must escape the NavigationRail into Main Content.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(navBarScope.hasFocus, isFalse);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<ElevatedButton>(),
        isNotNull,
      );
    },
  );

  testWidgets(
    'D-pad Up escapes bottom NavigationBar FocusScope into main screen content',
    (tester) async {
      final navBarScope = FocusScopeNode(debugLabel: 'nav-bar');
      addTearDown(navBarScope.dispose);

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => Consumer(
                  builder: (context, ref, _) {
                    ref.read(gamepadNavigationRegistryProvider).navBarScope =
                        navBarScope;
                    return Scaffold(
                      body: Padding(
                        padding: const EdgeInsets.only(top: 80),
                        child: ElevatedButton(
                          onPressed: () {},
                          child: const Text('Main Content'),
                        ),
                      ),
                      bottomNavigationBar: FocusScope(
                        node: navBarScope,
                        child: NavigationBar(
                          selectedIndex: 0,
                          onDestinationSelected: (_) {},
                          destinations: const [
                            NavigationDestination(
                              icon: Icon(Icons.book),
                              label: 'Library',
                            ),
                            NavigationDestination(
                              icon: Icon(Icons.download),
                              label: 'Downloads',
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // Move focus explicitly into the bottom NavigationBar.
      navBarScope.requestFocus();
      await tester.pump();
      navBarScope.focusInDirection(TraversalDirection.right);
      await tester.pumpAndSettle();
      expect(navBarScope.hasFocus, isTrue);

      // Pressing D-pad Up must escape the bottom NavigationBar into Main Content.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(navBarScope.hasFocus, isFalse);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<ElevatedButton>(),
        isNotNull,
      );
    },
  );

  testWidgets(
    'L1/R1 category switching moves D-pad focus into the new category body without snapping back to Default',
    (tester) async {
      late TabController capturedController;
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => DefaultTabController(
                  length: 2,
                  child: HookConsumer(
                    builder: (context, ref, _) {
                      final tabController = DefaultTabController.of(context);
                      capturedController = tabController;
                      useGamepadScreenBinding(
                        ref,
                        onCycleSubTab: (delta) {
                          final next =
                              (tabController.index + delta) %
                              tabController.length;
                          tabController.animateTo(next);
                          return true;
                        },
                      );
                      return Scaffold(
                        appBar: AppBar(
                          title: const Text('Library'),
                          bottom: const TabBar(
                            tabs: [
                              Tab(text: 'Default'),
                              Tab(text: 'Action'),
                            ],
                          ),
                        ),
                        body: TouchTabPager(
                          children: [
                            Column(
                              children: [
                                ElevatedButton(
                                  onPressed: () {},
                                  child: const Text('Default Manga 1'),
                                ),
                                ElevatedButton(
                                  onPressed: () {},
                                  child: const Text('Default Manga 2'),
                                ),
                              ],
                            ),
                            Column(
                              children: [
                                ElevatedButton(
                                  onPressed: () {},
                                  child: const Text('Action Manga 1'),
                                ),
                                ElevatedButton(
                                  onPressed: () {},
                                  child: const Text('Action Manga 2'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      String? focusedButtonText() {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return null;
        final button = ctx.findAncestorWidgetOfExactType<ElevatedButton>();
        final child = button?.child;
        return child is Text ? child.data : null;
      }

      // Bootstrap focus onto Default category body (not the Default TabBar tab).
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focusedButtonText(), 'Default Manga 1');

      // Press R1 to switch to Action category.
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
      await tester.pumpAndSettle();
      expect(capturedController.index, 1);
      expect(focusedButtonText(), 'Action Manga 1');

      // Moving D-pad Down stays inside Action category and never snaps back to Default.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(capturedController.index, 1);
      expect(focusedButtonText(), 'Action Manga 2');

      // Press L1 to switch back to Default category.
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonLeft1);
      await tester.pumpAndSettle();
      expect(capturedController.index, 0);
      expect(focusedButtonText(), 'Default Manga 1');
    },
  );

  testWidgets(
    'D-pad focus automatically recovers onto the next manga when the focused item is removed by a library refresh',
    (tester) async {
      final titles = ValueNotifier<List<String>>(['Manga A', 'Manga B']);
      addTearDown(titles.dispose);

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => Scaffold(
                  appBar: AppBar(title: const Text('Library')),
                  body: ValueListenableBuilder<List<String>>(
                    valueListenable: titles,
                    builder: (context, items, _) => Column(
                      children: [
                        for (final title in items)
                          ElevatedButton(
                            key: ValueKey(title),
                            onPressed: () {},
                            child: Text(title),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      String? focusedButtonText() {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return null;
        final button = ctx.findAncestorWidgetOfExactType<ElevatedButton>();
        final child = button?.child;
        return child is Text ? child.data : null;
      }

      // Focus Manga A with D-pad.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focusedButtonText(), 'Manga A');

      // Simulate Library refreshing after finishing Manga A (Unread filter removes it).
      titles.value = ['Manga B'];
      await tester.pumpAndSettle();

      // D-pad focus must automatically recover onto Manga B without disappearing.
      expect(focusedButtonText(), 'Manga B');
    },
  );

  testWidgets(
    'Gamepad button prompts stay hidden until a gamepad button is pressed, then display across badges, icon prompts, and tab bars',
    (tester) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => DefaultTabController(
                  length: 2,
                  child: Scaffold(
                    appBar: AppBar(
                      title: const Text('Details'),
                      actions: [
                        GamepadIconPrompt(
                          button: GamepadButton.y,
                          child: IconButton(
                            onPressed: () {},
                            icon: const Icon(Icons.filter_list),
                          ),
                        ),
                      ],
                      bottom: const GamepadTabBarFrame(
                        tabBar: TabBar(
                          tabs: [
                            Tab(text: 'Tab 1'),
                            Tab(text: 'Tab 2'),
                          ],
                        ),
                      ),
                    ),
                    floatingActionButton: FloatingActionButton.extended(
                      onPressed: () {},
                      label: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('Resume'),
                          GamepadButtonBadge(
                            GamepadButton.x,
                            onAccent: true,
                            margin: EdgeInsets.only(left: 8),
                          ),
                        ],
                      ),
                    ),
                    body: const SizedBox.shrink(),
                  ),
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // Hidden before any gamepad is detected or pressed.
      expect(find.text('X'), findsNothing);
      expect(find.text('Y'), findsNothing);
      expect(find.text('L1'), findsNothing);
      expect(find.text('R1'), findsNothing);

      // Pressing a gamepad button enables button prompts immediately.
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
      await tester.pumpAndSettle();

      expect(find.text('X'), findsOneWidget);
      expect(find.text('Y'), findsOneWidget);
      expect(find.text('L1'), findsOneWidget);
      expect(find.text('R1'), findsOneWidget);
    },
  );

  testWidgets(
    'GamepadPromptMode Always On and Off override automatic gamepad detection',
    (tester) async {
      late WidgetRef capturedRef;
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => Consumer(
                  builder: (context, ref, _) {
                    capturedRef = ref;
                    return const Scaffold(
                      body: Center(child: GamepadButtonBadge(GamepadButton.x)),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // Default Auto mode with no gamepad pressed -> hidden.
      expect(find.text('X'), findsNothing);

      // Always On -> immediately visible without pressing a gamepad button.
      await capturedRef
          .read(gamepadPromptModeProvider.notifier)
          .update(GamepadPromptMode.alwaysOn);
      await tester.pumpAndSettle();
      expect(find.text('X'), findsOneWidget);

      // Off -> stays hidden even after pressing a gamepad button.
      await capturedRef
          .read(gamepadPromptModeProvider.notifier)
          .update(GamepadPromptMode.off);
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
      await tester.pumpAndSettle();
      expect(find.text('X'), findsNothing);

      // Switching back to Auto -> visible because a gamepad button was pressed.
      await capturedRef
          .read(gamepadPromptModeProvider.notifier)
          .update(GamepadPromptMode.auto);
      await tester.pumpAndSettle();
      expect(find.text('X'), findsOneWidget);
    },
  );

  testWidgets(
    'Select invokes contextual onSelectAction when handled and falls back to nav focus otherwise',
    (tester) async {
      final navBarScope = FocusScopeNode(debugLabel: 'nav-bar');
      addTearDown(navBarScope.dispose);
      var allowQuickResume = true;
      var quickResumeCount = 0;

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                GlobalShortcutHost(child: child),
            routes: [
              GoRoute(
                path: '/',
                builder: (context, state) => HookConsumer(
                  builder: (context, ref, _) {
                    ref.read(gamepadNavigationRegistryProvider).navBarScope =
                        navBarScope;
                    useGamepadScreenBinding(
                      ref,
                      onSelectAction: () {
                        if (!allowQuickResume) return false;
                        quickResumeCount++;
                        return true;
                      },
                    );
                    return Material(
                      child: Row(
                        children: [
                          FocusScope(
                            node: navBarScope,
                            child: NavigationRail(
                              selectedIndex: 0,
                              labelType: NavigationRailLabelType.all,
                              onDestinationSelected: (_) {},
                              destinations: const [
                                NavigationRailDestination(
                                  icon: Icon(Icons.book),
                                  label: Text('Library'),
                                ),
                                NavigationRailDestination(
                                  icon: Icon(Icons.download),
                                  label: Text('Downloads'),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: Scaffold(
                              body: ElevatedButton(
                                onPressed: () {},
                                child: const Text('Manga 1'),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)),
      );
      await tester.pumpAndSettle();

      // With onSelectAction returning true, Select triggers quick resume instead of nav focus.
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonSelect);
      await tester.pumpAndSettle();
      expect(quickResumeCount, 1);
      expect(navBarScope.hasFocus, isFalse);

      // When onSelectAction returns false, Select falls back to focusing the nav bar.
      allowQuickResume = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonSelect);
      await tester.pumpAndSettle();
      expect(quickResumeCount, 1);
      expect(navBarScope.hasFocus, isTrue);
    },
  );
}
