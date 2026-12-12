import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2.dart';
import 'package:jhentai/src/service/local_config_service.dart';

class _PendingDownloadConfig extends LocalConfigService {
  final pending = Completer<String?>();

  @override
  Future<String?> read({required ConfigEnum configKey, String subConfigKey = ''}) => pending.future;
}

void main() {
  testWidgets('进入下载页时暂停隐藏标签的动画，返回保留页面状态', (tester) async {
    localConfigService = _PendingDownloadConfig();
    addTearDown(Get.reset);
    final page = MobileLayoutPageV2();
    const first = Key('first');
    const second = Key('second');

    TabBarIcon icon(TabBarIconNameEnum name, Key key) => TabBarIcon(
          name: name,
          routeName: name.name,
          selectedIcon: const Icon(Icons.home),
          unselectedIcon: const Icon(Icons.home),
          page: () => CircularProgressIndicator(key: key),
          shouldRender: true,
        );
    page.state.icons
      ..clear()
      ..add(icon(TabBarIconNameEnum.home, first))
      ..add(icon(TabBarIconNameEnum.history, second));
    page.state.selectedDrawerTabIndex = 0;
    await tester.pumpWidget(GetMaterialApp(home: page.buildBody()));

    final home = find.byKey(first, skipOffstage: false);
    final hidden = find.byKey(second, skipOffstage: false);
    final download = find.byType(DownloadPage, skipOffstage: false);
    final original = tester.state(home);
    expect(TickerMode.valuesOf(tester.element(home)).enabled, isTrue);
    expect(TickerMode.valuesOf(tester.element(hidden)).enabled, isFalse);
    expect(TickerMode.valuesOf(tester.element(download)).enabled, isFalse);
    page.logic.handleTapNavigationBarButton(1);
    await tester.pumpAndSettle(const Duration(milliseconds: 16), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 1));
    expect(TickerMode.valuesOf(tester.element(home)).enabled, isFalse);
    expect(TickerMode.valuesOf(tester.element(download)).enabled, isTrue);
    page.logic.handleTapNavigationBarButton(0);
    await tester.pump();
    expect(tester.state(home), same(original));
    expect(TickerMode.valuesOf(tester.element(home)).enabled, isTrue);
  });
}
