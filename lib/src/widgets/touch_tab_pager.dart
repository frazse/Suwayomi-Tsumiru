// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

class TouchTabPager extends StatelessWidget {
  const TouchTabPager({
    super.key,
    required this.children,
    this.controller,
    this.swipeable = true,
  });

  final List<Widget> children;
  final TabController? controller;
  final bool swipeable;

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return ScrollConfiguration(
      behavior: behavior.copyWith(
        dragDevices: behavior.dragDevices.difference({PointerDeviceKind.mouse}),
      ),
      child: TabBarView(
        controller: controller,
        physics: swipeable ? null : const NeverScrollableScrollPhysics(),
        children: [
          for (var i = 0; i < children.length; i++)
            _TabFocusGate(
              index: i,
              controller: controller,
              child: ScrollConfiguration(
                behavior: behavior,
                child: children[i],
              ),
            ),
        ],
      ),
    );
  }
}

/// Excludes an inactive [TabBarView] page from focus without rebuilding the
/// parent [TabBarView] children list, so D-pad traversal never stays trapped
/// in a previous category tab or pulls the pager back to it.
class _TabFocusGate extends StatefulWidget {
  const _TabFocusGate({
    required this.index,
    required this.controller,
    required this.child,
  });

  final int index;
  final TabController? controller;
  final Widget child;

  @override
  State<_TabFocusGate> createState() => _TabFocusGateState();
}

class _TabFocusGateState extends State<_TabFocusGate> {
  TabController? _controller;
  bool _excluded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncController();
  }

  @override
  void didUpdateWidget(_TabFocusGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.index != widget.index) {
      _syncController();
    }
  }

  void _syncController() {
    final next = widget.controller ?? DefaultTabController.maybeOf(context);
    if (next != _controller) {
      _controller?.removeListener(_onTabChanged);
      _controller = next;
      _controller?.addListener(_onTabChanged);
    }
    _excluded = _controller != null && _controller!.index != widget.index;
  }

  void _onTabChanged() {
    final nextExcluded =
        _controller != null && _controller!.index != widget.index;
    if (nextExcluded == _excluded) return;
    setState(() => _excluded = nextExcluded);
  }

  @override
  void dispose() {
    _controller?.removeListener(_onTabChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(excluding: _excluded, child: widget.child);
  }
}
