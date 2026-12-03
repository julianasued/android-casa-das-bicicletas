/// O desconto da venda não incide sobre o óleo (02/12/2026).
///
/// Cada categoria diz se aceita desconto; Óleos começa com "não". A base do
/// desconto é a soma só dos itens que aceitam: o % vale sobre ela, o desconto
/// em R$ não passa dela, e o rateio fica só entre esses itens — o óleo sai
/// sempre pelo preço cheio. A conta é a mesma do servidor, também sem
/// internet.
///
/// Critério de aceite: Peças R$ 100 + Pneu R$ 200 + Óleo R$ 50 (R$ 350).
/// 10% → desconto R$ 30 (10% de R$ 300), total R$ 320, óleo continua R$ 50.
library;

import 'package:casa_das_bicicletas/core/money.dart';
import 'package:casa_das_bicicletas/data/remote/mappers.dart';
import 'package:casa_das_bicicletas/data/repositories/sale_repository_impl.dart';
import 'package:casa_das_bicicletas/domain/entities/payment_method.dart';
import 'package:casa_das_bicicletas/domain/entities/product.dart';
import 'package:casa_das_bicicletas/domain/entities/seller.dart';
import 'package:casa_das_bicicletas/domain/entities/terminal_identity.dart';
import 'package:casa_das_bicicletas/domain/rules/offline_document.dart';
import 'package:casa_das_bicicletas/domain/rules/sale_draft.dart';
import 'package:casa_das_bicicletas/domain/rules/sale_pricing.dart';
import 'package:casa_das_bicicletas/platform/printer/document_layout.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

const _pecas = ProductCategory(id: 1, code: 'PECAS', name: 'Peças');
const _pneus = ProductCategory(id: 2, code: 'PNEUS', name: 'Pneus');
const _oleos =
    ProductCategory(id: 3, code: 'OLEOS', name: 'Óleos', acceptsDiscount: false);

Money _reais(int reais) => Money.fromCents(reais * 100);

/// Peças R$ 100 + Pneu R$ 200 + Óleo R$ 50.
SaleDraft _venda350() => SaleDraft(paymentMethod: PaymentMethod.pix)
  ..addManual(category: _pecas, price: _reais(100))
  ..addManual(category: _pneus, price: _reais(200))
  ..addManual(category: _oleos, price: _reais(50));

void main() {
  group('a conta', () {
    test('10% vale sobre os R\$ 300 sem o óleo: desconto 30, total 320', () {
      final draft = _venda350()..discount = const SaleDiscount.percent(1000);
      final totais = draft.totals;

      expect(totais.gross, _reais(350));
      expect(totais.base, _reais(300));
      expect(totais.withoutDiscount, _reais(50));
      expect(totais.discount, _reais(30));
      expect(totais.total, _reais(320));
      expect(totais.lineTotals, [_reais(90), _reais(180), _reais(50)]);
    });

    test('o equivalente em % é da base, não do subtotal', () {
      final draft = _venda350()..discount = SaleDiscount.amount(_reais(30));

      expect(draft.discountPercentHundredths, 1000);
    });

    test('a sobra do centavo nunca vai para o óleo', () {
      final partes = splitDiscount(
        [
          const Money.fromCents(3333),
          const Money.fromCents(3333),
          const Money.fromCents(99900),
        ],
        const Money.fromCents(667),
        [true, true, false],
      );

      expect(partes.last, const Money.zero());
      expect(sumMoney(partes), const Money.fromCents(667));
    });

    test('venda só de óleo: base zero, nenhum desconto', () {
      final draft = SaleDraft()
        ..addManual(category: _oleos, price: _reais(50))
        ..discount = const SaleDiscount.percent(1000);

      expect(draft.totals.base, const Money.zero());
      expect(draft.totals.discount, const Money.zero());
      expect(draft.totals.total, _reais(50));
    });

    test('em R\$ fica o combinado, limitado à nova base', () {
      final draft = _venda350()..discount = SaleDiscount.amount(_reais(250));
      expect(draft.totals.discount, _reais(250));

      // Sai o pneu: a base cai para R$ 100, e o desconto não passa para o óleo.
      draft.remove(draft.lines[1].id);

      expect(draft.totals.discount, _reais(100));
      expect(draft.totals.lineTotals.last, _reais(50));
      expect(draft.problems, isEmpty);
    });

    test('em % recalcula sobre a nova base', () {
      final draft = _venda350()..discount = const SaleDiscount.percent(1000);
      draft.addManual(category: _oleos, price: _reais(30));

      expect(draft.totals.discount, _reais(30));
      expect(draft.totals.total, _reais(350));
    });

    test('a linha de catálogo segue a categoria carregada pelo código', () {
      final draft = SaleDraft()
        ..categoriesWithoutDiscount = {'OLEOS'}
        ..add(
          Product(
            id: 9,
            sku: 'OL-1',
            name: 'Óleo 2T',
            categoryCode: 'OLEOS',
            categoryName: 'Óleos',
            price: _reais(50),
          ),
        )
        ..addManual(category: _pecas, price: _reais(100))
        ..discount = const SaleDiscount.percent(1000);

      expect(draft.totals.discount, _reais(10));
    });
  });

  group('envio e leitura', () {
    final repositorio = SaleRepositoryImpl(buildTestDependencies().apiClient);

    test('em R\$ vai o valor já limitado à base', () {
      final draft = _venda350()..discount = SaleDiscount.amount(_reais(250));
      draft.remove(draft.lines[1].id);

      expect(repositorio.payloadFor(draft)['discount_amount'], '100.00');
    });

    test('a categoria e o item dizem se aceitam desconto', () {
      final oleos = categoryFromJson(const {
        'id': 3,
        'code': 'OLEOS',
        'name': 'Óleos',
        'accepts_discount': false,
      });
      expect(oleos.acceptsDiscount, isFalse);
      expect(
        categoryFromJson(const {'id': 1, 'code': 'PECAS', 'name': 'Peças'})
            .acceptsDiscount,
        isTrue,
        reason: 'servidor antigo não manda: aceita, como antes',
      );
    });
  });

  group('papel', () {
    const layout = DocumentLayout();

    Map<String, Object?> item(
      int id,
      String categoria,
      String nome,
      String valor,
      String desconto, {
      bool aceita = true,
    }) =>
        {
          'id': id,
          'product_id': null,
          'product_sku': '',
          'product_name': nome,
          'category': categoria,
          'quantity': '1.000',
          'unit_price': valor,
          'discount': desconto,
          'line_total':
              (double.parse(valor) - double.parse(desconto)).toStringAsFixed(2),
          'accepts_discount': aceita,
        };

    String papel() => renderCommandsAsText(
          layout.build(
            printedDocumentFromJson({
              ...documentJson(),
              'gross_amount': '350.00',
              'discount_amount': '30.00',
              'total_amount': '320.00',
              'items': [
                item(1, 'PECAS', 'Peças', '100.00', '10.00'),
                item(2, 'PNEUS', 'Pneus', '200.00', '20.00'),
                item(3, 'OLEOS', 'Óleos', '50.00', '0.00', aceita: false),
              ],
            }),
          ),
        );

    test('o óleo sai "sem desconto" e os outros com a parte do rateio', () {
      final linhas = papel().split('\n');

      final oleo = linhas.indexOf('Óleos');
      expect(linhas[oleo + 2], '  (sem desconto)');
      expect(linhas.where((l) => l.startsWith('  desconto')), hasLength(2));
      expect(linhas.firstWhere((l) => l.startsWith('  desconto')), endsWith('-10,00'));
      for (final linha in linhas) {
        expect(linha.length, lessThanOrEqualTo(paperColumns), reason: linha);
      }
    });

    test('sem desconto na venda, nada muda no papel', () {
      final texto = renderCommandsAsText(
        layout.build(printedDocumentFromJson({
          ...documentJson(),
          'items': [item(3, 'OLEOS', 'Óleos', '50.00', '0.00', aceita: false)],
        })),
      );

      expect(texto, isNot(contains('sem desconto')));
    });

    test('sem internet: o papel feito no M10 também marca o óleo', () {
      final draft = _venda350()..discount = const SaleDiscount.percent(1000);
      final documento = offlineDocument1(
        draft: draft,
        identity: TerminalIdentity(
          storeCode: 'L1',
          storeName: 'Casa das Bicicletas Centro',
          terminalName: 'M10 1',
          learnedAt: DateTime.utc(2026, 11, 1),
        ),
        seller: const Seller(id: 12, name: 'Felipe'),
        storeCode: 'L1',
      );

      expect([for (final i in documento.items) i.acceptsDiscount],
          [true, true, false]);
      expect(documento.items.last.discount, const Money.zero());
      expect(renderCommandsAsText(layout.build(documento)),
          contains('  (sem desconto)'));
    });
  });
}
