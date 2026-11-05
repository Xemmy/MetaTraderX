/// Session memory for view state -- how far a tab was scrolled, which
/// sections were open -- that should survive the widget holding it being
/// disposed and rebuilt in the same route. The shell's PageView keeps only
/// the visible tab, so every other tab is rebuilt from scratch on the way
/// back.
///
/// Everything here lives in the route's [PageStorage] under an **explicit**
/// identifier, never through a `PageStorageKey`. A key would make every
/// unkeyed scroll view nested underneath share its storage slot: a chip row
/// or a grid inside a keyed section would read the section's `bool` as its
/// own scroll offset (and crash), and one inside a keyed page would read and
/// overwrite the page's offset. Explicit identifiers cannot collide with
/// those computed ones.
///
/// Session-only: the bucket lives and dies with the route, so a fresh launch
/// (or a fresh test harness) starts clean.
library;

import 'package:flutter/widgets.dart';

/// Gives [builder] a [ScrollController] that resumes where this view was
/// left, the last time a widget with the same [id] was on screen in this
/// route.
class RememberedScroll extends StatefulWidget {
  const RememberedScroll({super.key, required this.id, required this.builder});

  /// Unique per remembered view within a route ('dashboard', 'positions').
  final String id;

  final Widget Function(BuildContext context, ScrollController controller) builder;

  @override
  State<RememberedScroll> createState() => _RememberedScrollState();
}

class _RememberedScrollState extends State<RememberedScroll> {
  ScrollController? _controller;
  PageStorageBucket? _bucket;

  String get _storageId => 'remembered-scroll:${widget.id}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bucket = PageStorage.maybeOf(context);
    if (_controller != null) return;
    final saved = _bucket?.readState(context, identifier: _storageId);
    // keepScrollOffset: false -- the offset is saved here, by id, and not
    // under the scroll view's own computed identity.
    _controller = ScrollController(initialScrollOffset: saved is double ? saved : 0, keepScrollOffset: false);
  }

  @override
  void deactivate() {
    // Children are deactivated after this, so the position is still attached.
    final controller = _controller;
    if (controller != null && controller.hasClients) {
      _bucket?.writeState(context, controller.offset, identifier: _storageId);
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller!);
}

/// Whether the expandable section [id] was left open (true) or shut (false)
/// earlier in this route; null when it has not been toggled yet.
bool? rememberedExpansion(BuildContext context, String id) {
  final saved = PageStorage.maybeOf(context)?.readState(context, identifier: 'remembered-expansion:$id');
  return saved is bool ? saved : null;
}

/// Records that the expandable section [id] is now [expanded], for
/// [rememberedExpansion] to hand back after a tab hop.
void rememberExpansion(BuildContext context, String id, bool expanded) {
  PageStorage.maybeOf(context)?.writeState(context, expanded, identifier: 'remembered-expansion:$id');
}
