import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';

import 'eh_wheel_speed_controller.dart';

class GroupedList<G, E> extends StatefulWidget {
  final Map<G, bool> groups;
  final List<E> elements;

  final G Function(E element) elementGroup;
  final String Function(G group) groupUniqueKey;
  final String Function(E element) elementUniqueKey;
  final Widget Function(BuildContext context, G group, bool isOpen, int count) groupBuilder;
  final Widget Function(BuildContext context, G group, E element, bool isOpen) elementBuilder;

  final int maxGalleryNum4Animation;
  final double? itemExtent;

  final ScrollController? scrollController;

  final GroupedListController<G, E>? controller;

  const GroupedList({
    Key? key,
    required this.groups,
    required this.elements,
    required this.elementGroup,
    required this.elementUniqueKey,
    required this.groupUniqueKey,
    required this.groupBuilder,
    required this.elementBuilder,
    required this.maxGalleryNum4Animation,
    this.itemExtent,
    this.scrollController,
    this.controller,
  }) : super(key: key);

  @override
  State<GroupedList<G, E>> createState() => _GroupedListState<G, E>();
}

class _GroupedListState<G, E> extends State<GroupedList<G, E>> {
  late Map<G, bool> _groups;
  late Map<G, List<E>> _group2Elements;
  final Map<String, Completer<void>> _deletingElements = {};

  @override
  void initState() {
    super.initState();
    _initGroupsAndElements();
    widget.controller?.attach(this);
  }

  @override
  void dispose() {
    widget.controller?.detach();
    _completePendingRemovals();
    super.dispose();
  }

  void _completePendingRemovals() {
    for (final completer in _deletingElements.values) {
      completer.complete();
    }
    _deletingElements.clear();
  }

  @override
  void didUpdateWidget(covariant GroupedList<G, E> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.detach();
      widget.controller?.attach(this);
    }
    _initGroupsAndElements();
  }

  void _initGroupsAndElements() {
    _groups = Map.of(widget.groups);
    _group2Elements = widget.elements.groupListsBy(widget.elementGroup);
  }

  @override
  Widget build(BuildContext context) {
    // 切走标签页会暂停退场动画，已确认的删除不能一直等到用户回来。
    if (_deletingElements.isNotEmpty && !TickerMode.valuesOf(context).enabled) {
      _completePendingRemovals();
    }
    final List<Widget> slivers = [];
    for (final entry in _groups.entries) {
      final G group = entry.key;
      final List<E>? elements = _group2Elements[group];
      final String key = widget.groupUniqueKey(group);
      slivers.add(SliverToBoxAdapter(
        key: ValueKey('header::$key'),
        child: widget.groupBuilder(context, group, entry.value, elements?.length ?? 0),
      ));
      if (elements == null || elements.isEmpty) {
        continue;
      }

      // 高度为零的行无法填满视口，收起大分组时必须移除整个列表。
      final bool animate = elements.length <= widget.maxGalleryNum4Animation;
      if (!animate && !entry.value) {
        continue;
      }
      final delegate = SliverChildBuilderDelegate(
        (context, index) {
          final E element = elements[index];
          final child = widget.elementBuilder(context, group, element, entry.value);
          if (!animate) {
            return child;
          }
          final String id = widget.elementUniqueKey(element);
          return FadeSlideWidget(
            key: ValueKey(id),
            show: entry.value && !_deletingElements.containsKey(id),
            child: child,
            afterAnimation: (show, isInit) {
              if (!show && !isInit) {
                _deletingElements.remove(id)?.complete();
              }
            },
          );
        },
        childCount: elements.length,
      );
      final keyForItems = ValueKey('items::$key');
      slivers.add(!animate && widget.itemExtent != null
          ? SliverFixedExtentList(key: keyForItems, delegate: delegate, itemExtent: widget.itemExtent!)
          : SliverList(key: keyForItems, delegate: delegate));
    }

    return EHWheelSpeedController(
      controller: widget.scrollController,
      child: CustomScrollView(
        controller: widget.scrollController,
        scrollCacheExtent: const ScrollCacheExtent.pixels(200),
        slivers: slivers,
      ),
    );
  }

  Future<void> removeElement(E element) {
    final G group = widget.elementGroup(element);
    final List<E>? elements = _group2Elements[group];
    if (elements == null || _groups[group] != true || elements.length > widget.maxGalleryNum4Animation) {
      setState(() => elements?.remove(element));
      return Future.value();
    }
    final String id = widget.elementUniqueKey(element);
    final completer = _deletingElements.putIfAbsent(id, Completer<void>.new);
    setState(() {});
    return completer.future;
  }

  void toggleGroup(G group) {
    if (_groups.containsKey(group)) {
      setState(() => _groups[group] = !_groups[group]!);
    }
  }
}

class GroupedListController<G, E> {
  bool get isAttached => _groupedListState != null;

  _GroupedListState<G, E>? _groupedListState;

  void attach(_GroupedListState<G, E> state) {
    /// todo
    assert(_groupedListState == null);

    _groupedListState = state;
  }

  void detach() {
    assert(_groupedListState != null);

    _groupedListState = null;
  }

  Future<void> removeElement(E element) {
    assert(isAttached);

    return _groupedListState!.removeElement(element);
  }

  void toggleGroup(G group) {
    assert(isAttached);

    return _groupedListState!.toggleGroup(group);
  }
}
