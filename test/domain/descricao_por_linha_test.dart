/// Descrição em cada linha da venda (02/12/2026).
///
/// O "o que levou" era um texto só para a notinha inteira, e a equipe acabava
/// fazendo uma notinha por peça para saber o que era cada uma. Agora cada
/// linha tem a própria descrição, opcional: vai ao servidor (também pela fila
/// offline) e sai no papel embaixo da linha. O comprovante da notinha lista
/// todos os itens num papel só.
library;

import 'package:casa_das_bicicletas/core/money.dart';
import 'package:casa_das_bicicletas/core/quantity.dart';
import 'package:casa_das_bicicletas/data/remote/mappers.dart';
import 'package:casa_das_bicicletas/data/repositories/sale_repository_impl.dart';
import 'package:casa_das_bicicletas/domain/entities/customer.dart';
import 'package:casa_das_bicicletas/domain/entities/payment_method.dart';
import 'package:casa_das_bicicletas/domain/entities/product.dart';
import 'package:casa_das_bicicletas/domain/entities/seller.dart';
import 'package:casa_das_bicicletas/domain/entities/terminal_identity.dart';
import 'package:casa_das_bicicletas/domain/rules/offline_document.dart';
import 'package:casa_das_bicicletas/domain/rules/sale_draft.dart';
import 'package:casa_das_bicicletas/platform/printer/document_layout.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

const _pecas = ProductCategory(id: 1, code: 'PECAS', name: 'Peças');

/// Peça A R$ 120 + Peça B R$ 50 — o critério de aceite do pedido.
SaleDraft _duasPecas() {
  final draft = SaleDraft(paymentMethod: PaymentMethod.notinha)
    ..customer = const Customer(id: 7, name: 'Oficina do Zé');
  final a =
      draft.addManual(category: _pecas, price: const Money.fromCents(12000));
  final b =
      draft.addManual(category: _pecas, price: const Money.fromCents(5000));
  draft
    ..describe(a.id, '  Peça A  ')
    ..describe(b.id, 'Peça B');
  return draft;
}

Map<String, Object?> _item(int id, String descricao, String valor) => {
      'id': id,
      'product_id': null,
      'product_sku': '',
      'product_name': 'Peças',
      'description': descricao,
      'category': 'PECAS',
      'quantity': '1.000',
      'unit_price': valor,
      'discount': '0.00',
      'line_total': valor,
    };

void main() {
  final repositorio = SaleRepositoryImpl(buildTestDependencies().apiClient);
  const layout = DocumentLayout();

  group('rascunho', () {
    test('cada linha guarda a sua descrição, sem espaços nas pontas', () {
      final draft = _duasPecas();

      expect(
          [for (final l in draft.lines) l.description], ['Peça A', 'Peça B']);
      expect(draft.totals.total, const Money.fromCents(17000));
    });

    test('mudar a quantidade não apaga a descrição', () {
      final draft = _duasPecas();
      draft.setQuantity(draft.lines.first.id, const Quantity.units(2));

      expect(draft.lines.first.description, 'Peça A');
    });

    test('descrever com texto vazio apaga', () {
      final draft = _duasPecas();
      draft.describe(draft.lines.first.id, '   ');

      expect(draft.lines.first.description, isEmpty);
    });
  });

  group('envio', () {
    test('a descrição vai em cada linha; sem descrição, o campo nem vai', () {
      final draft = _duasPecas()
        ..addManual(category: _pecas, price: const Money.fromCents(1500));

      final itens = repositorio.payloadFor(draft)['items']! as List<Object?>;

      expect([for (final i in itens) (i! as Map)['description']],
          ['Peça A', 'Peça B', null]);
      expect((itens.last! as Map).containsKey('description'), isFalse);
    });

    test('o item que volta do servidor traz a descrição', () {
      expect(
          saleItemFromJson(_item(1, 'Peça A', '120.00')).description, 'Peça A');
      final semCampo = Map.of(_item(2, '', '5.00'))..remove('description');
      expect(saleItemFromJson(semCampo).description, isEmpty);
    });
  });

  group('papel', () {
    String papelDa(Map<String, Object?> json) =>
        renderCommandsAsText(layout.build(printedDocumentFromJson(json)));

    Map<String, Object?> comprovanteDaNotinha() => {
          ...documentJson(reference: 'DOC2-L1-7F3A9C2B'),
          'payment_method': 'NOTINHA',
          'customer_name': 'Oficina do Zé',
          // O servidor junta as descrições no `sale_note` para quem só tem
          // lugar para um texto; aqui ele não pode se repetir.
          'sale_note': 'Peça A, Peça B',
          'items': [_item(1, 'Peça A', '120.00'), _item(2, 'Peça B', '50.00')],
          'gross_amount': '170.00',
          'total_amount': '170.00',
        };

    test('o comprovante da notinha lista os itens, o cliente e o total', () {
      final papel = papelDa(comprovanteDaNotinha());

      expect(papel, contains('Oficina do Zé'));
      expect(papel, contains('  Peça A'));
      expect(papel, contains('  Peça B'));
      expect(papel, contains('120,00'));
      expect(papel, contains('50,00'));
      expect(papel, contains('170,00'));
      expect(papel, isNot(contains('O que levou')),
          reason: 'seria a mesma lista repetida');
      for (final linha in papel.split('\n')) {
        expect(linha.length, lessThanOrEqualTo(paperColumns), reason: linha);
      }
    });

    test('a descrição longa quebra recuada, dentro da largura', () {
      final papel = papelDa({
        ...comprovanteDaNotinha(),
        'items': [
          _item(
              1,
              'Pastilha de freio dianteira e traseira Shimano para a bike do João',
              '120.00'),
        ],
      });

      final linhas = papel.split('\n');
      expect(linhas.where((l) => l.startsWith('  Pastilha')), hasLength(1));
      for (final linha in linhas) {
        expect(linha.length, lessThanOrEqualTo(paperColumns), reason: linha);
      }
    });

    test('o comprovante da venda paga continua sem itens', () {
      final papel = papelDa({
        ...documentJson(reference: 'DOC2-L1-7F3A9C2B'),
        'items': [_item(1, 'Peça A', '120.00')],
      });

      expect(papel, isNot(contains('Peça A')));
    });

    test('a nota de conferência mostra a descrição embaixo da linha', () {
      final papel = papelDa({
        ...documentJson(),
        'items': [_item(1, 'Peça A', '120.00')],
      });

      final linhas = papel.split('\n');
      expect(linhas[linhas.indexOf('  Peça A') - 1], 'Peças');
    });

    test('sem internet: o papel feito no M10 também leva as descrições', () {
      final documento = offlineDocument1(
        draft: _duasPecas(),
        identity: TerminalIdentity(
          storeCode: 'L1',
          storeName: 'Casa das Bicicletas Centro',
          terminalName: 'M10 1',
          learnedAt: DateTime.utc(2026, 11, 1),
        ),
        seller: const Seller(id: 12, name: 'Felipe'),
        storeCode: 'L1',
      );

      expect([for (final i in documento.items) i.description],
          ['Peça A', 'Peça B']);
      expect(
          renderCommandsAsText(layout.build(documento)), contains('  Peça B'));
    });
  });
}
