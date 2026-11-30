import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paper_shuffle/api.dart';
import 'package:paper_shuffle/design.dart';
import 'package:paper_shuffle/workspace.dart';

void main() {
  for (final width in [390.0, 1320.0]) {
    testWidgets('read-before-reveal workflow at $width pixels', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var revealed = false;
      var submitted = false;
      Json paper() => {
        'id': 'version-a',
        'title': 'A practical trial',
        'version': 1,
        'source': 'arxiv',
        'categories': ['cs.LG'],
        'published_at': '2026-11-30',
        'revealed': revealed,
        if (revealed) ...{
          'abstract': 'The evidence is here.',
          'pdf_status': 'none',
        },
      };

      final api = PaperApi(
        'http://127.0.0.1:8010',
        'test',
        MockClient((request) async {
          final body = switch (request.url.path) {
            '/v1/feed' => {
              'sections': [],
              'manual': [paper()],
            },
            '/v1/review' => {'entries': [], 'misses': []},
            '/v1/papers/version-a' => paper(),
            '/v1/papers/version-a/chat' => [],
            '/v1/papers/version-a/predictions' => [],
            '/v1/predictions' => (() {
              expect(request.headers['Idempotency-Key'], isNotEmpty);
              final json = jsonDecode(request.body) as Json;
              expect(json['paper_version_id'], 'version-a');
              expect(json['proposition'], 'The model retains the gain');
              revealed = submitted = true;
              return {'id': 'prediction-a'};
            })(),
            _ => throw StateError(request.url.path),
          };
          return http.Response(jsonEncode(body), 200);
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: paperTheme(),
          home: Workspace(
            api,
            username: 'demo',
            demo: true,
            signOut: ({bool revoke = true}) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (width < 1000) {
        await tester.tap(find.text('A practical trial'));
        await tester.pumpAndSettle();
      }
      expect(find.text('The evidence is here.'), findsNothing);
      await tester.tap(find.text('写下预测'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'The model retains the gain');
      await tester.enterText(fields.at(1), 'The data are fixed');
      await tester.tap(find.text('保存并揭晓'));
      await tester.pumpAndSettle();
      expect(submitted, isTrue);
      expect(find.text('The evidence is here.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('remote service address requires HTTPS', () {
    expect(
      () => PaperApi.normalize('http://papers.example.org'),
      throwsFormatException,
    );
    expect(
      PaperApi.normalize(' https://papers.example.org/ '),
      'https://papers.example.org',
    );
  });
}
