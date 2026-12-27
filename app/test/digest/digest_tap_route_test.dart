// 兴趣推送点进来的去处：Kotlin 的 DigestSync 用 `dshpocket://open/digest`
// （app/android/.../digest/DigestSync.kt TAP_URI）当通知的点击意图。
// 这一页现在是 home shell 的「消息」tab，不是叠在聊天上的页面：这条链接要把
// shell 切到那个 tab（压在 shell 上的页面先收回去），而不是 push 一个同名的
// DigestPage。这里守 Dart 这一端的两件：链接 id 仍然认得，走的是切 tab 的
// 那条路；以及真的能切过去。

import 'package:dsh_app/digest/digest_api.dart';
import 'package:dsh_app/links/app_links.dart';
import 'package:dsh_app/links/page_links.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/home_tab_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _uri = 'dshpocket://open/digest';

/// 兴趣推送的一屏：一条内容（这个链接最后要落在它的页面上）。
const _item = '深链带过来的这一条';

const _digestChannel = MethodChannel('top.frankfurtlin.dshpocket/digest');

/// The home route of the test app: what tab the shell is on, and a page on top
/// of it to prove a link to 消息 brings the shell back first.
class _HomeProbe extends ConsumerWidget {
  const _HomeProbe();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(homeTabProvider);
    return Scaffold(
      body: Stack(
        children: [
          const LinkHost(),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('tab:${tab.name}'),
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('pushed-page'))),
                  ),
                  child: const Text('push'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final wasNative = DigestApi.native;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DigestApi.native = true;
    messenger.setMockMethodCallHandler(_digestChannel, (call) async {
      switch (call.method) {
        case 'load':
        case 'refresh':
          return {
            'enabled': true,
            'json':
                '{"generatedAt":"2026-11-29T09:00:00+08:00","items":[{"id":"a","title":"$_item",'
                '"summary":"摘要","source":"X","url":"https://example.com/a",'
                '"publishedAt":"2026-11-29T08:00:00Z","tags":["AI"]}]}',
          };
        case 'setEnabled':
          return true;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_digestChannel, null);
    DigestApi.native = wasNative;
  });

  test('the digest push is a link id, and that id is a tab, not a page', () {
    expect(pageLinkId(Uri.parse(_uri)), 'digest');
    expect(homeTabForLink('digest'), HomeTab.messages);
    // No page to push: the resolver would otherwise return one and the link
    // handler would stack a second DigestPage over the tab.
    expect(pageForId('digest', null), isNull);
  });

  testWidgets('the link switches the shell to 消息 and closes what was pushed', (tester) async {
    final container = ProviderContainer(
      overrides: [
        operatingSystemProvider.overrideWithValue('android'),
        // The notification arrives while the chat is up: LinkHost is there to
        // take it.
        androidSystemFeaturesProvider.overrideWithValue(true),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: AppLocale.zhCN,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: appLocalizationsDelegates,
          home: const _HomeProbe(),
        ),
      ),
    );
    // LinkHost attaches after its first frame; the router then dispatches.
    await tester.pump();
    await tester.pump();

    // A page over the shell, as when the notification is tapped from 设置.
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    expect(find.text('pushed-page'), findsOneWidget);
    expect(container.read(homeTabProvider), HomeTab.chats);

    expect(await container.read(linkRouterProvider).open(Uri.parse(_uri)), isTrue);
    await tester.pumpAndSettle();

    // The tab is the shell's, so the pushed page is gone and 消息 is on show.
    expect(find.text('pushed-page'), findsNothing);
    expect(find.text('tab:messages'), findsOneWidget);
    expect(container.read(homeTabProvider), HomeTab.messages);
  });
}
