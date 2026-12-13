import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/widget/grouped_list.dart';

void main() {
  late GroupedListController<int, int> controller;
  late List<int> built;
  late int groupCalls;
  late ScrollController scroll;

  setUp(() {
    controller = GroupedListController<int, int>();
    built = [];
    groupCalls = 0;
    scroll = ScrollController();
    addTearDown(scroll.dispose);
  });

  Widget list({int count = 2027, bool open = false}) {
    return MaterialApp(
      home: GroupedList<int, int>(
        controller: controller,
        scrollController: scroll,
        maxGalleryNum4Animation: 30,
        itemExtent: 100,
        groups: {0: open, 1: true},
        elements: List.generate(count, (i) => i),
        elementGroup: (_) {
          groupCalls++;
          return 0;
        },
        groupUniqueKey: (i) => 'group$i',
        elementUniqueKey: (i) => 'item$i',
        groupBuilder: (_, group, isOpen, count) => Text('group $group $isOpen'),
        elementBuilder: (_, group, item, isOpen) {
          built.add(item);
          return SizedBox(height: 100, child: Text('item $item'));
        },
      ),
    );
  }

  testWidgets('收起两千多本的分组不创建卡片，重新展开只创建视口附近的卡片', (tester) async {
    await tester.pumpWidget(list());
    expect(built, isEmpty);
    expect(groupCalls, 2027);
    expect(find.text('group 1 true'), findsOneWidget);
    controller.toggleGroup(0);
    await tester.pumpAndSettle();
    expect(find.text('item 0'), findsOneWidget);
    expect(built.length, lessThan(20));
    built.clear();
    controller.toggleGroup(0);
    await tester.pumpAndSettle();
    expect(built, isEmpty);
    expect(find.text('group 1 true'), findsOneWidget);
    expect(groupCalls, 2027);
  });

  testWidgets('直接跳到列表末尾只创建附近的卡片', (tester) async {
    await tester.pumpWidget(list(open: true));
    built.clear();
    scroll.jumpTo(200000);
    await tester.pumpAndSettle();
    expect(built, contains(2000));
    expect(built.length, lessThan(20));
  });

  testWidgets('大分组删除不等待动画，后续列表由数据源刷新', (tester) async {
    await tester.pumpWidget(list(open: true));
    final Future<void> removed = controller.removeElement(0);
    await tester.pumpAndSettle();
    await removed;
    expect(find.text('item 0'), findsNothing);
    expect(find.text('item 1'), findsOneWidget);
  });

  testWidgets('删除动画未结束时切走标签页，已确认的删除仍能完成', (tester) async {
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    await tester.pumpWidget(ValueListenableBuilder<bool>(
      valueListenable: enabled,
      child: list(count: 4, open: true),
      builder: (_, value, child) => TickerMode(enabled: value, child: child!),
    ));
    bool finished = false;
    controller.removeElement(1).then((_) => finished = true);
    await tester.pump();
    expect(finished, isFalse);
    enabled.value = false;
    await tester.pumpAndSettle();
    expect(finished, isTrue);
  });

  testWidgets('删除途中分组从 30 本变成 31 本，退场动画被替换也会完成删除', (tester) async {
    await tester.pumpWidget(list(count: 30, open: true));
    int completions = 0;
    controller.removeElement(1).then((_) => completions++);
    await tester.pump();
    expect(completions, 0);
    await tester.pumpWidget(list(count: 31, open: true));
    await tester.pumpAndSettle();
    expect(completions, 1);
    expect(find.byType(SliverFixedExtentList), findsOneWidget);
  });

  testWidgets('删除途中卡片滑出缓存区或尚未挂载时，删除不依赖后续帧', (tester) async {
    await tester.pumpWidget(list(count: 30, open: true));
    int completions = 0;
    controller.removeElement(0).then((_) => completions++);
    await tester.pump();
    expect(completions, 0);
    scroll.jumpTo(2000);
    await tester.pumpAndSettle();
    expect(find.text('item 0', skipOffstage: false), findsNothing);
    expect(completions, 1);
    controller.removeElement(2).then((_) => completions++);
    await tester.pumpAndSettle();
    expect(completions, 2);
  });

  testWidgets('确认删除后立即离开页面，动画取消也只完成一次', (tester) async {
    await tester.pumpWidget(list(count: 4, open: true));
    int completions = 0;
    controller.removeElement(1).then((_) => completions++);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(completions, 1);
    expect(controller.isAttached, isFalse);
    await controller.removeElement(1);
  });

  testWidgets('初始收起的小组不加载卡片，退场动画结束后移除内容', (tester) async {
    await tester.pumpWidget(list(count: 4));
    expect(built, isEmpty);
    controller.toggleGroup(0);
    await tester.pump();
    expect(built, contains(0));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('item 0'), findsOneWidget);
    controller.toggleGroup(0);
    await tester.pump();
    expect(find.text('item 0'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('item 0', skipOffstage: false), findsNothing);
  });

  testWidgets('小分组仍能展开、收起和等待删除动画', (tester) async {
    await tester.pumpWidget(list(count: 4));
    controller.toggleGroup(0);
    await tester.pumpAndSettle();
    expect(find.text('group 0 true'), findsOneWidget);
    bool finished = false;
    final Future<void> removed = controller.removeElement(1).then((_) => finished = true);
    await tester.pump();
    expect(finished, isFalse);
    await tester.pumpAndSettle();
    await removed;
    expect(finished, isTrue);
    controller.toggleGroup(0);
    await tester.pumpAndSettle();
    expect(find.text('group 0 false'), findsOneWidget);
  });
}
