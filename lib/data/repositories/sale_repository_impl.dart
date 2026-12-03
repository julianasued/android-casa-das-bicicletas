/// Vendas (API §3.4).
///
/// Duas decisões de protocolo moram aqui.
///
/// A primeira é o `uuid`: ele nasce no terminal (`SaleDraft`) e vai no corpo da
/// requisição. É ele que o backend usa para reconhecer o reenvio da mesma venda
/// e devolver a que já existe, em vez de criar a segunda (`_venda_ja_registrada`
/// na view de vendas).
///
/// A segunda é usar esse mesmo `uuid` como `X-Idempotency-Key` (§1.5). A chave
/// precisa ser **a mesma** em toda nova tentativa da mesma venda e **diferente**
/// entre vendas — que é exatamente o que o identificador da venda já é. Gerar
/// uma chave nova a cada tentativa daria ao servidor duas chaves para o mesmo
/// fato, e a proteção contra o toque duplo se perderia.
library;

import '../../core/result.dart';
import '../../domain/entities/printed_document.dart';
import '../../domain/entities/sale.dart';
import '../../domain/repositories/sale_repository.dart';
import '../../domain/rules/sale_draft.dart';
import '../local/reference_cache.dart';
import '../remote/api_client.dart';
import '../remote/api_endpoints.dart';
import '../remote/mappers.dart';
import '../remote/response_mapping.dart';

class SaleRepositoryImpl implements SaleRepository {
  const SaleRepositoryImpl(this._api, {ReferenceCache? cache}) : _cache = cache;

  final ApiClient _api;
  final ReferenceCache? _cache;

  @override
  Future<Result<SaleWithDocument>> create(SaleDraft draft) async {
    final response = await _api.post(
      ApiEndpoints.sales,
      body: payloadFor(draft),
      idempotencyKey: draft.uuid,
    );

    final resultado = await mapApiResponse(
      response,
      (result) => saleWithDocumentFromJson(result.data),
    );

    // O cabeçalho da notinha — loja, CNPJ, endereço e nome do terminal — só
    // chega aqui dentro. Guardar é o que vai ensinar o terminal a montar o
    // documento sozinho quando a rede cair (Fase 2).
    if (resultado case Ok(:final value)) {
      if (value.document case final PrintedDocument documento) {
        await _cache?.learnIdentity(documento);
      }
    }
    return resultado;
  }

  @override
  Map<String, Object?> payloadFor(SaleDraft draft) => {
        'uuid': draft.uuid,
        'payment_method': draft.paymentMethod.code,
        if (draft.customer != null) 'customer_id': draft.customer!.id,
        // O que o cliente levou (21/11/2026): só na notinha, e só se descrito.
        // Servidor antigo ignora o campo, em vez de recusar a venda.
        if (draft.noteToSend.isNotEmpty) 'note': draft.noteToSend,
        'discount_percent': _percent(draft.discountPercentHundredths),
        // Negociado em reais vai em reais: nenhum percentual de duas casas
        // produz R$ 69,00 sobre R$ 1.387,93, e o servidor recalcularia o
        // desconto a partir dele. O percentual continua indo junto — é o que
        // um servidor que ainda não conhece este campo vai usar, caindo no
        // comportamento antigo em vez de recusar a venda.
        // O valor limitado à base (02/12/2026): é o que a venda recebe.
        if (draft.discount.isAmount)
          'discount_amount': draft.totals.discount.toApiString(),
        // `created_offline` não vai aqui. Era `false` fixo, e este mesmo
        // payload é o que a fila reusa (`offline_sale_context.operationFor`):
        // a venda feita sem rede subia afirmando que tinha sido feita com rede,
        // e nada no sistema a distinguia depois (RF37).
        //
        // A origem é do caminho, não do corpo — o servidor a deriva: pela fila,
        // offline; por esta rota, online. É a mesma razão pela qual `seller_id`
        // só existe no payload da operação, e não no desta rota.
        'items': [
          for (final line in draft.lines)
            if (line.isManual)
              // V1: categoria e valor negociado. Não há preço de catálogo com
              // que comparar, e é por isso que o valor manda aqui.
              {
                'category': line.categoryCode,
                'quantity': line.quantity.toApiString(),
                'unit_price': line.unitPrice.toApiString(),
                // Só se descrita (02/12/2026): servidor antigo ignora o campo.
                if (line.description.isNotEmpty) 'description': line.description,
              }
            else
              {
                'product_id': line.product!.id,
                'quantity': line.quantity.toApiString(),
                // Enviado para conferência: o backend recusa preço divergente
                // do catálogo, e é assim que o teto de desconto (13.3) não
                // vira decoração.
                'unit_price': line.product!.price.toApiString(),
                if (line.description.isNotEmpty) 'description': line.description,
              },
        ],
      };

  String _percent(int hundredths) {
    final whole = hundredths ~/ 100;
    final fraction = (hundredths % 100).toString().padLeft(2, '0');
    return '$whole.$fraction';
  }

  @override
  Future<Result<Sale>> findByBarcode(String barcode) async {
    final response = await _api.get(ApiEndpoints.saleByBarcode(barcode));
    return mapApiResponse(response, (result) => saleFromJson(result.data));
  }

  @override
  Future<Result<Sale>> findById(int saleId) async {
    final response = await _api.get(ApiEndpoints.sale(saleId));
    return mapApiResponse(response, (result) => saleFromJson(result.data));
  }

  @override
  Future<Result<void>> cancelOwn(int saleId, {required String reason}) async {
    // Sem chave de idempotência: o servidor já reconhece o reenvio — a venda
    // cancelada por esta mesma pessoa devolve o cancelamento, não erro.
    final response = await _api.post(
      ApiEndpoints.cancelOwnSale(saleId),
      body: {'reason': reason},
    );
    return mapApiResponse(response, (_) {});
  }

  @override
  Future<Result<PrintedDocument>> reprintDocument(
    int saleId,
    DocumentType type,
  ) async {
    final path = type == DocumentType.doc2
        ? ApiEndpoints.printDocument2(saleId)
        : ApiEndpoints.printDocument1(saleId);

    // Sem chave de idempotência de propósito: cada pedido de reimpressão **deve**
    // gerar uma via nova e numerada (§3.4.3). Repetir a chave devolveria a via
    // anterior, e o registro de auditoria deixaria de contar quantas cópias
    // daquele papel existem no mundo.
    final response = await _api.post(path);
    return mapApiResponse(
      response,
      (result) => printedDocumentFromJson(result.data),
    );
  }
}
