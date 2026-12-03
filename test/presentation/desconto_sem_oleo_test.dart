/// Modal de desconto com óleo na venda (02/12/2026).
///
/// O modal mostra de onde o desconto sai: subtotal, base (sem os óleos), o que
/// fica sem desconto, o desconto com o % da base e o novo total. O desconto em
/// R$ não passa da base, e a venda só de óleo não oferece desconto nenhum.
///
/// Critério de aceite: Peças R$ 100 + Pneu R$ 200 + Óleo R$ 50 (R$ 350).
/// 10% → desconto R$ 30,00, total R$ 320,00; R$ 400 → bloqueado (máximo
/// R$ 300); só Óleo R$ 50 → desconto desativado, com aviso.
library;

import 'package:casa_das_bicicletas/app/dependencies.dart';
import 'package:casa_das_bicicletas/presentation/sale/new_sale_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  RecordingTransport servidor() => RecordingTransport((request) {
        if (request.url.path.contains('product-categories')) {
          return jsonResponse(const {
            'results': [
              {'id': 1, 'code': 'PECAS', 'name': 'Peças', 'is_active': true},
              {'id': 2, 'code': 'PNEUS', 'name': 'Pneus', 'is_active': true},
              {
                'id': 3,
                'code': 'OLEOS',
                'name': 'Óleos',
                'is_active': true,
                'accepts_discount': false,
              },
            ],
          });
        }
        if (request.url.path.endsWith('/sales/')) {
          return jsonResponse(saleJson(), statusCode: 201);
        }
        return jsonResponse(const {'results': <Object?>[]});
      });

  Finder noDialogo(String texto) =>
      find.descendant(of: find.byType(Dialog), matching: find.text(texto));

  Future<void> tocar(WidgetTester tester, Finder alvo) async {
    await tester.ensureVisible(alvo);
    await tester.pumpAndSettle();
    await tester.tap(alvo);
    await tester.pumpAndSettle();
  }

  Future<void> lancar(WidgetTester tester, String centavos, String categoria) async {
    for (final d in centavos.split('')) {
      await tester.tap(find.text(d).first);
      await tester.pump();
    }
    await tester.tap(find.text(categoria));
    await tester.pumpAndSettle();
  }

  Future<void> abrir(
    WidgetTester tester, {
    bool soOleo = false,
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final http = servidor();
    await tester.pumpWidget(
      DependenciesScope(
        dependencies: buildTestDependencies(transport: http),
        child: MaterialApp(
          home: const NewSalePage(),
          onGenerateRoute: (s) => MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('rota')),
            settings: s,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (!soOleo) {
      await lancar(tester, '10000', 'PEÇAS');
      await lancar(tester, '20000', 'PNEUS');
    }
    await lancar(tester, '5000', 'ÓLEOS');
    // O modal no tamanho do M10 (1280×800): o resumo não pode estourar.
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    await tocar(tester, find.byIcon(Icons.percent));
  }

  testWidgets('10%: a conta da base à vista e o total de R\$ 320', (tester) async {
    await abrir(tester);

    expect(find.byKey(const Key('resumo-da-base')), findsOneWidget);
    expect(noDialogo('Base do desconto (sem óleos)'), findsOneWidget);
    expect(noDialogo('R\$ 300,00'), findsOneWidget);
    expect(noDialogo('Itens sem desconto: Óleos'), findsOneWidget);

    await tocar(tester, noDialogo('10%'));

    expect(noDialogo('Desconto (10% da base)'), findsOneWidget);
    expect(noDialogo('-R\$ 30,00'), findsOneWidget);
    expect(noDialogo('R\$ 320,00'), findsWidgets);

    await tocar(tester, noDialogo('APLICAR DESCONTO'));
    expect(find.byType(Dialog), findsNothing);
    expect(find.textContaining('320,00'), findsWidgets);
  });

  testWidgets('R\$ 400 é bloqueado: o máximo é R\$ 300', (tester) async {
    await abrir(tester);

    await tocar(tester, noDialogo('R\$'));
    for (final d in '40000'.split('')) {
      await tocar(tester, noDialogo(d));
    }

    expect(
      noDialogo(
        'O desconto não pode passar de R\$ 300,00 (itens que aceitam desconto).',
      ),
      findsOneWidget,
    );
    final aplicar = tester.widget<FilledButton>(
      find.ancestor(
        of: noDialogo('APLICAR DESCONTO'),
        matching: find.byType(FilledButton),
      ),
    );
    expect(aplicar.onPressed, isNull);
  });

  testWidgets('só óleo: desconto desativado, com aviso', (tester) async {
    await abrir(tester, soOleo: true);

    expect(noDialogo('Itens desta venda não aceitam desconto'), findsOneWidget);
    await tester.tap(noDialogo('10%'), warnIfMissed: false);
    await tester.pumpAndSettle();

    final aplicar = tester.widget<FilledButton>(
      find.ancestor(
        of: noDialogo('APLICAR DESCONTO'),
        matching: find.byType(FilledButton),
      ),
    );
    expect(aplicar.onPressed, isNull);
    expect(noDialogo('-R\$ 5,00'), findsNothing);
  });

  testWidgets('sem óleo na venda, o modal fica como era', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      DependenciesScope(
        dependencies: buildTestDependencies(transport: servidor()),
        child: const MaterialApp(home: NewSalePage()),
      ),
    );
    await tester.pumpAndSettle();
    await lancar(tester, '10000', 'PEÇAS');
    await tocar(tester, find.byIcon(Icons.percent));

    expect(find.byKey(const Key('resumo-da-base')), findsNothing);
    expect(find.byKey(const Key('aviso-sem-desconto')), findsNothing);
  });
}
