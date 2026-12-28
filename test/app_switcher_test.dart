import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:vibe_mobile/app.dart';
import 'package:vibe_mobile/app_switcher.dart';
import 'package:vibe_mobile/domain.dart';
import 'package:vibe_mobile/l10n/app_localizations.dart';
import 'package:vibe_mobile/push.dart';
import 'package:vibe_mobile/server.dart';
import 'package:vibe_mobile/switcher_view.dart';
import 'package:vibe_mobile/theme.dart';

import 'domain_test.dart' show FakePush;
import 'helpers.dart';

Json row(String id, String name) => {
  'id': id,
  'name': name,
  'icon_key': id,
  'web_url': 'https://$id.tenant.test',
  'uri_scheme': ['core', 'admin'].contains(id) ? null : 'blasto-$id://',
  'sso_handoff': true,
};

final vibe = row('vibe', 'Blasto Vibe');
final bots = row('bots', 'Blasto Bots');
final core = row('core', 'Blasto Core');

http.Response response(List<Json> rows, {int revision = 1}) => http.Response(
  jsonEncode({
    'api_version': '1',
    'switcher': {
      'current_app': 'vibe',
      'revision': revision,
      'entitled_apps': rows,
    },
  }),
  200,
);

Worker worker(Future<http.Response> Function(http.Request) send) => Worker(
  'https://vibe.tenant.test',
  token: 'session',
  client: MockClient(send),
);

void main() {
  test('only configured origins and explicitly local HTTP', () {
    for (final value in [
      null,
      '',
      'http://localhost',
      'http://127.0.0.1:8080',
      'https://bad..test',
      'https://-bad.test',
      'https://example.com',
      'https://bots.customer-domain.example',
      'https://placeholder.test',
      'https://host:70000',
      'https://user@host.test',
      'https://host.test/path',
      'https://host.test?secret',
      'https://host.test#fragment',
      'file:///tmp',
      'https://host.test/../',
      'https://host.test%40evil.test',
    ]) {
      expect(switcherOrigin(value, local: false), isNull, reason: '$value');
    }
    expect(switcherOrigin('https://bots.tenant.test:444/'), isNotNull);
    expect(switcherOrigin('https://[::1]:444/'), isNotNull);
    expect(switcherOrigin('http://localhost:8000', local: true), isNotNull);
    expect(switcherOrigin('http://127.0.0.1', local: true), isNotNull);
    expect(switcherOrigin('http://localhost.evil.test', local: true), isNull);
  });

  test(
    'authenticated fallback preserves order and rejects forged rows',
    () async {
      final paths = <String>[];
      final controller = AppSwitcher(
        worker((r) async {
          paths.add(r.url.path);
          expect(r.method, 'GET');
          expect(r.headers['Authorization'], 'Bearer session');
          if (paths.length == 1) return http.Response('', 404);
          return response([
            {...bots, 'uri_scheme': 'other://'},
            core,
            vibe,
            core,
            {...bots, 'web_url': null},
            {...bots, 'icon_key': 'core'},
            {...bots, 'sso_handoff': 'true'},
            row('unknown', 'Unknown'),
          ]);
        }),
      );
      await controller.refresh();
      expect(paths, ['/api/app-switcher', '/api/entitlements']);
      expect(controller.apps.map((a) => a.id), ['core', 'vibe']);
    },
  );

  test(
    'cache belongs to one session, resume throttles, revisions refresh',
    () async {
      var calls = 0;
      final updated = Completer<void>();
      final api = worker((r) async {
        if (r.url.path == '/api/preferences') {
          return http.Response('{"entitlements_revision":2}', 200);
        }
        return switch (++calls) {
          1 => response([vibe, bots]),
          2 => http.Response('', 503),
          3 => throw http.ClientException('offline'),
          4 => response([vibe], revision: 2),
          _ => http.Response('', 403),
        };
      });
      final controller = AppSwitcher(api);
      await controller.refresh();
      await controller.refresh(resumed: true);
      expect(calls, 1);
      await controller.refresh();
      await controller.refresh();
      expect(controller.apps, hasLength(2));
      expect(AppSwitcher(worker((_) async => response([]))).apps, isEmpty);
      controller.addListener(() {
        if (!updated.isCompleted) updated.complete();
      });
      await api.request('/preferences');
      await updated.future;
      expect(controller.apps.single.id, 'vibe');
      await controller.refresh();
      expect(controller.apps, isEmpty);
    },
  );

  test(
    'logout clears synchronously and late refresh cannot restore apps',
    () async {
      final pending = Completer<http.Response>();
      var count = 0;
      final api = worker((r) async {
        if (r.url.path == '/api/auth/logout') return http.Response('{}', 200);
        if (++count == 1) return response([vibe, bots]);
        return pending.future;
      });
      final controller = AppSwitcher(api);
      await controller.refresh();
      final lateRefresh = controller.refresh();
      final logout = api.signOut();
      expect(controller.apps, isEmpty);
      pending.complete(response([vibe, bots]));
      await lateRefresh;
      await logout;
      expect(controller.apps, isEmpty);
    },
  );

  test(
    'workspace suspension cancels pending probe and stale web fallback',
    () async {
      final probe = Completer<bool>();
      final launches = <Uri>[];
      var first = true;
      final api = worker((r) async {
        if (!first) return http.Response('{"code":"LICENSE_SUSPENDED"}', 402);
        first = false;
        return response([vibe, bots]);
      });
      final controller = AppSwitcher(
        api,
        probe: (_) => probe.future,
        launch: (uri, mode) async {
          launches.add(uri);
          return true;
        },
      );
      await controller.refresh();
      final target = controller.apps.last;
      final opening = controller.open(target);
      await expectLater(api.request('/projects'), throwsA(isA<WorkerError>()));
      probe.complete(true);
      expect(await opening, isFalse);
      await controller.refresh();
      expect(controller.suspended, isTrue);
      expect(controller.apps, isEmpty);
      expect(await controller.open(target), isFalse);
      expect(launches, isEmpty);
    },
  );

  for (final scenario in [
    'installed',
    'missing',
    'failed',
    'exception',
    'web',
  ]) {
    test('handoff $scenario', () async {
      final events = <String>[];
      final controller = AppSwitcher(
        worker((_) async => response([core, vibe, bots])),
        probe: (uri) async {
          events.add('probe $uri');
          if (scenario == 'exception') throw Exception();
          return scenario != 'missing';
        },
        launch: (uri, mode) async {
          events.add('${mode.name} $uri');
          return mode == LaunchMode.inAppBrowserView || scenario == 'installed';
        },
      );
      await controller.refresh();
      final web = scenario == 'web';
      expect(
        await controller.open(
          web ? controller.apps.first : controller.apps.last,
        ),
        isTrue,
      );
      expect(events, [
        if (!web) 'probe blasto-bots://open',
        if (['installed', 'failed'].contains(scenario))
          'externalApplication blasto-bots://open',
        if (scenario != 'installed')
          'inAppBrowserView https://${web ? 'core' : 'bots'}.tenant.test',
      ]);
    });
  }

  testWidgets('boot, push revision, suspension and recovery in the workspace', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final inbox = Inbox(await SharedPreferences.getInstance(), FakePush());
    await Servers(inbox.prefs).select('vibe.tenant.test');
    var requests = 0;
    final api = worker((r) async {
      if (r.url.path != '/api/app-switcher') return http.Response('{}', 200);
      return switch (++requests) {
        1 => response([vibe, bots]),
        2 => http.Response(
          '{"code":"LICENSE_SUSPENDED","renewUrl":"https://billing.tenant.test/renew"}',
          402,
        ),
        _ => response([vibe], revision: 3),
      };
    });
    await t.pumpWidget(VibeApp(inbox, () async => null, factory: (_) => api));
    await t.pumpAndSettle();
    final trigger = find.descendant(
      of: find.byType(SwitcherMark),
      matching: find.byType(TextButton),
    );
    await openSessions(t);
    expect(trigger, findsOneWidget);
    await t.tap(trigger);
    await t.pumpAndSettle();
    expect(find.text('Switch app'), findsOneWidget);
    inbox.receive({'entitlements_revision': '2'});
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(trigger, findsNothing);
    expect(find.text('License suspended'), findsOneWidget);
    expect(find.text('Renew license'), findsOneWidget);
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('License suspended'), findsNothing);
    await openSessions(t);
    expect(find.byType(SwitcherMark), findsOneWidget);
    expect(trigger, findsNothing);
    expect(requests, 3);
  });

  for (final (language, title) in [
    ('en', 'License suspended'),
    ('es', 'Licencia suspendida'),
  ]) {
    testWidgets('access changes arrive after an account switch in $language', (
      t,
    ) async {
      Json account(String id, String name) => {
        'id': id,
        'blastoUrl': 'https://vibe.tenant.test',
        'displayName': name,
        'accessToken': id,
      };
      SharedPreferences.setMockInitialValues({
        'preferred_language': language,
        'blasto_accounts_v1': jsonEncode({
          'activeAccountId': 'ada',
          'accounts': [account('ada', 'Ada'), account('bob', 'Bob')],
        }),
      });
      final inbox = Inbox(await SharedPreferences.getInstance(), FakePush());
      final asked = <String?>[];
      var suspended = false;
      await t.pumpWidget(
        VibeApp(
          inbox,
          () async => null,
          factory: (_) => worker((r) async {
            if (r.url.path != '/api/app-switcher') {
              return http.Response('{"ok":true}', 200);
            }
            asked.add(r.headers['Authorization']);
            return suspended
                ? http.Response('{"code":"LICENSE_SUSPENDED"}', 402)
                : response([vibe, bots]);
          }),
        ),
      );
      await t.pumpAndSettle();
      await openSettings(t);
      await t.tap(find.text('Bob'));
      await t.pumpAndSettle();
      expect(asked, ['Bearer ada', 'Bearer bob']);

      suspended = true;
      inbox.receive({'entitlements_revision': '2'});
      await t.pumpAndSettle();
      expect(asked, ['Bearer ada', 'Bearer bob', 'Bearer bob']);
      expect(find.text(title), findsOneWidget);

      await t.pumpWidget(const SizedBox());
      expect(inbox.onEntitlementRevision, isNull);
    });
  }

  Future<void> render(
    WidgetTester t,
    AppSwitcher controller,
    String language,
  ) async {
    await controller.refresh();
    await t.pumpWidget(
      MaterialApp(
        theme: palette(true),
        locale: Locale(language),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          appBar: AppBar(
            title: ListenableBuilder(
              listenable: controller,
              builder: (_, child) => SwitcherMark(controller),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('static mark has no button, chevron or sheet', (t) async {
    await render(t, AppSwitcher(worker((_) async => response([vibe]))), 'en');
    expect(find.byType(TextButton), findsNothing);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsNothing);
    await t.tap(find.text('Blasto Vibe'));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  for (final language in ['en', 'es']) {
    testWidgets('localized accessible app sheet in $language', (t) async {
      final es = language == 'es';
      var calls = 0;
      final controller = AppSwitcher(
        worker((_) async {
          calls++;
          return response([core, vibe, bots]);
        }),
      );
      await render(t, controller, language);
      final strings = AppLocalizations.of(
        t.element(find.byType(SwitcherMark)),
      )!;
      expect(
        strings.switcher_aria_label,
        es ? 'Cambiar de aplicación de Blasto' : 'Switch Blasto app',
      );
      expect(
        strings.switcher_menu_label,
        es ? 'Sus aplicaciones de Blasto' : 'Your Blasto apps',
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.position == DecorationPosition.foreground &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).border ==
                  Border.all(
                      color: BlastoTokens.brightness(true).muted.withAlpha(179)),
        ),
        findsOneWidget,
      );
      await t.tap(find.byIcon(Icons.keyboard_arrow_down));
      await t.pumpAndSettle();
      expect(
        find.text(es ? 'Cambiar de aplicación' : 'Switch app'),
        findsOneWidget,
      );
      expect(find.text('Blasto Admin'), findsNothing);
      expect(find.text('Blasto Core'), findsOneWidget);
      expect(find.text('Blasto Bots'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);
      final selected = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.selected == true,
      );
      expect(
        find.descendant(of: selected, matching: find.byIcon(Icons.check)),
        findsOneWidget,
      );
      await t.tap(find.byIcon(Icons.check));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(calls, 1);
      await t.tap(find.byIcon(Icons.keyboard_arrow_down));
      await t.pumpAndSettle();
      controller.clear();
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    });
  }
}
