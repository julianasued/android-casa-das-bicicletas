/// Tradução do JSON da API para as entidades do domínio.
///
/// Fica na camada de dados porque é ela que conhece o formato do servidor: o
/// domínio não sabe que existe JSON, e por isso continua igual se amanhã o
/// contrato mudar de nome de campo.
///
/// A leitura é tolerante com o que é acessório e rígida com o que não é. Um
/// `customer_name` ausente vira `null`; um `total_amount` ausente é erro, e é
/// melhor falhar ao mapear do que imprimir um documento com valor zerado.
library;

import '../../core/money.dart';
import '../../core/quantity.dart';
import '../../domain/entities/barcode_read.dart';
import '../../domain/entities/customer.dart';
import '../../domain/entities/payment_method.dart';
import '../../domain/entities/printed_document.dart';
import '../../domain/entities/product.dart';
import '../../domain/entities/pending_operation.dart';
import '../../domain/entities/receivable.dart';
import '../../domain/entities/sync_outcome.dart';
import '../../domain/entities/sale.dart';
import '../../domain/entities/seller.dart';
import '../../domain/entities/reference_snapshot.dart';
import '../../domain/entities/store.dart';
import '../../domain/entities/terminal_session.dart';

// ---------------------------------------------------------------------------
// Leitores primitivos
// ---------------------------------------------------------------------------

int readInt(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is int) return value;
  if (value is String) {
    final parsed = int.tryParse(value);
    if (parsed != null) return parsed;
  }
  throw FormatException('Campo inteiro ausente ou inválido: $field');
}

int? readIntOrNull(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is int) return value;
  if (value is String) return int.tryParse(value);
  return null;
}

String readString(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is String) return value;
  if (value != null) return value.toString();
  throw FormatException('Campo de texto ausente: $field');
}

String? readStringOrNull(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

Money readMoney(Map<String, Object?> json, String field) => Money.parse(readString(json, field));

Money readMoneyOrZero(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return const Money.zero();
  return Money.tryParse(value);
}

DateTime readDateTime(Map<String, Object?> json, String field) =>
    DateTime.parse(readString(json, field)).toLocal();

DateTime? readDateTimeOrNull(Map<String, Object?> json, String field) {
  final raw = readStringOrNull(json, field);
  if (raw == null) return null;
  return DateTime.tryParse(raw)?.toLocal();
}

List<Map<String, Object?>> readList(Object? value) {
  if (value is! List) return const <Map<String, Object?>>[];
  return [
    for (final item in value)
      if (item is Map<String, Object?>) item,
  ];
}

/// Itens de uma listagem paginada (§1.3) ou de uma lista simples.
List<Map<String, Object?>> readResults(Map<String, Object?> json) =>
    readList(json['results'] ?? json);

// ---------------------------------------------------------------------------
// Entidades
// ---------------------------------------------------------------------------

/// O retrato de referência do `GET /sync/pull/` (API §3.9).
///
/// Lista ausente é lista vazia, não erro: com `?since=`, o normal é o servidor
/// devolver só o que mudou — e no dia em que nada mudou, nada vem.
ReferenceSnapshot referenceSnapshotFromJson(Map<String, Object?> json) {
  List<Map<String, Object?>> lista(String chave) => [
        for (final item in (json[chave] as List<Object?>? ?? const <Object?>[]))
          item as Map<String, Object?>,
      ];

  final loja = json['store'];

  return ReferenceSnapshot(
    syncedAt: DateTime.parse(json['synced_at']! as String),
    store: loja is Map<String, Object?> ? storeFromJson(loja) : null,
    products: [for (final item in lista('products')) productFromJson(item)],
    customers: [for (final item in lista('customers')) customerFromJson(item)],
    categories: [
      for (final item in lista('product_categories')) categoryFromJson(item),
    ],
    // Ausente em servidor que ainda não pagina: nulo significa 'acabou'.
    nextCursor: readStringOrNull(json, 'next_cursor'),
  );
}

Store storeFromJson(Map<String, Object?> json) => Store(
      id: readInt(json, 'id'),
      code: readString(json, 'code'),
      name: readString(json, 'name'),
      document: readStringOrNull(json, 'document') ?? '',
      address: readStringOrNull(json, 'address') ?? '',
    );

Seller sellerFromJson(Map<String, Object?> json) => Seller(
      id: readInt(json, 'id'),
      name: readString(json, 'name'),
    );

/// §2.1 — `expires_in` vem em segundos; guardamos o instante do vencimento.
TerminalAuth terminalAuthFromJson(Map<String, Object?> json) => TerminalAuth(
      terminalToken: readString(json, 'terminal_token'),
      terminalId: readInt(json, 'terminal_id'),
      storeId: readInt(json, 'store_id'),
      expiresAt: DateTime.now().add(
        Duration(seconds: readIntOrNull(json, 'expires_in') ?? 0),
      ),
    );

/// §2.3 — a resposta traz `seller_id`, não o nome; ele vem da tela de seleção.
SellerSession sellerSessionFromJson(
  Map<String, Object?> json, {
  required Seller seller,
}) =>
    SellerSession(
      sessionToken: readString(json, 'session_token'),
      seller: seller,
      storeId: readInt(json, 'store_id'),
      terminalId: readInt(json, 'terminal_id'),
      expiresAt: DateTime.now().add(
        Duration(seconds: readIntOrNull(json, 'expires_in') ?? 0),
      ),
    );

ProductCategory categoryFromJson(Map<String, Object?> json) => ProductCategory(
      id: readInt(json, 'id'),
      code: readString(json, 'code'),
      name: readString(json, 'name'),
      isActive: json['is_active'] as bool? ?? true,
      // Servidor anterior a 02/12/2026 não manda: tudo aceita, como antes.
      acceptsDiscount: json['accepts_discount'] as bool? ?? true,
    );

Product productFromJson(Map<String, Object?> json) => Product(
      id: readInt(json, 'id'),
      sku: readString(json, 'sku'),
      name: readString(json, 'name'),
      categoryCode: readStringOrNull(json, 'category') ?? '',
      categoryName: readStringOrNull(json, 'category_name') ?? '',
      price: readMoney(json, 'price'),
      barcode: readStringOrNull(json, 'barcode'),
      isActive: json['is_active'] as bool? ?? true,
    );

Customer customerFromJson(Map<String, Object?> json) => Customer(
      id: readInt(json, 'id'),
      name: readString(json, 'name'),
      document: readStringOrNull(json, 'document'),
      phone: readStringOrNull(json, 'phone'),
      address: readStringOrNull(json, 'address'),
      isActive: json['is_active'] as bool? ?? true,
    );

SyncOutcome syncOutcomeFromJson(Map<String, Object?> json) => SyncOutcome(
      operationId: readString(json, 'operation_id'),
      // Status que este aplicativo não conhece vira `erro`, e não
      // `sincronizado`: a operação volta para a fila e a idempotência do
      // servidor (RF36) impede duplicata. Supor que foi aceita perderia a venda.
      status: _syncStatusFromCode(readStringOrNull(json, 'status')),
      serverId: readIntOrNull(json, 'server_id'),
      conflictId: readStringOrNull(json, 'conflict_id'),
      message: _motivoDaRecusa(json),
    );

/// O que o servidor disse sobre a operação recusada (§3.9).
///
/// A frase vive em `error.message`, **dentro** do resultado de cada operação —
/// não no topo dele. Lendo no topo, `message` era sempre nulo e a fila gravava
/// a frase genérica "O servidor recusou a operação", enquanto a causa — produto
/// inativo, permissão do perfil, data fora da janela — vinha escrita na
/// resposta, pronta para ser mostrada a quem está no balcão.
String? _motivoDaRecusa(Map<String, Object?> json) {
  final erro = json['error'];
  if (erro is! Map<String, Object?>) return null;
  return readStringOrNull(erro, 'message');
}

SyncStatus _syncStatusFromCode(String? code) => switch (code) {
      'SINCRONIZADO' => SyncStatus.sincronizado,
      'CONFLITANTE' => SyncStatus.conflitante,
      _ => SyncStatus.erro,
    };

Receivable receivableFromJson(Map<String, Object?> json) => Receivable(
      id: readInt(json, 'id'),
      saleId: readIntOrNull(json, 'sale_id') ?? 0,
      originalAmount: readMoney(json, 'original_amount'),
      // `paid_amount` vem "0.00" numa pendência nova, mas tratar como opcional
      // custa nada e evita quebrar se a API omitir o campo.
      paidAmount: readMoneyOrZero(json, 'paid_amount'),
      pendingAmount: readMoney(json, 'pending_amount'),
      status: ReceivableStatus.fromCode(readStringOrNull(json, 'status')),
      createdAt: readDateTime(json, 'created_at'),
      saleNote: readStringOrNull(json, 'sale_note') ?? '',
    );

SaleItem saleItemFromJson(Map<String, Object?> json) => SaleItem(
      id: readInt(json, 'id'),
      productId: readIntOrNull(json, 'product_id') ?? 0,
      productSku: readStringOrNull(json, 'product_sku') ?? '',
      productName: readStringOrNull(json, 'product_name') ?? '',
      categoryCode: readStringOrNull(json, 'category') ?? '',
      quantity: Quantity.parse(readString(json, 'quantity')),
      unitPrice: readMoney(json, 'unit_price'),
      discount: readMoneyOrZero(json, 'discount'),
      lineTotal: readMoney(json, 'line_total'),
      description: readStringOrNull(json, 'description') ?? '',
      acceptsDiscount: json['accepts_discount'] as bool? ?? true,
    );

Sale saleFromJson(Map<String, Object?> json) => Sale(
      id: readInt(json, 'id'),
      uuid: readStringOrNull(json, 'uuid') ?? '',
      storeId: readInt(json, 'store_id'),
      terminalId: readIntOrNull(json, 'terminal_id'),
      sellerId: readIntOrNull(json, 'seller_id') ?? 0,
      sellerName: readStringOrNull(json, 'seller_name') ?? '',
      customerId: readIntOrNull(json, 'customer_id'),
      customerName: readStringOrNull(json, 'customer_name'),
      status: SaleStatus.fromCode(readStringOrNull(json, 'status')),
      paymentMethod: PaymentMethod.tryFromCode(readStringOrNull(json, 'payment_method')) ??
          PaymentMethod.dinheiro,
      barcode: readStringOrNull(json, 'barcode') ?? '',
      grossAmount: readMoneyOrZero(json, 'gross_amount'),
      discountAmount: readMoneyOrZero(json, 'discount_amount'),
      totalAmount: readMoney(json, 'total_amount'),
      items: [for (final item in readList(json['items'])) saleItemFromJson(item)],
      occurredAt: readDateTimeOrNull(json, 'occurred_at') ??
          readDateTimeOrNull(json, 'created_at') ??
          DateTime.now(),
      createdOffline: json['created_offline'] as bool? ?? false,
    );

DocumentPayment documentPaymentFromJson(Map<String, Object?> json) => DocumentPayment(
      paymentMethodLabel:
          PaymentMethod.tryFromCode(readStringOrNull(json, 'payment_method'))?.label ??
              readStringOrNull(json, 'payment_method') ??
              '',
      amount: readMoneyOrZero(json, 'amount'),
      occurredAt: readDateTimeOrNull(json, 'occurred_at') ?? DateTime.now(),
    );

/// Documento impresso (§3.4.1 e §3.5).
///
/// O tipo sai da própria referência (`DOC1-L1-7F3A9C2B`), que é como o backend
/// a monta em `identifiers.document_reference` — o serializer não devolve um
/// campo `doc_type` separado.
PrintedDocument printedDocumentFromJson(Map<String, Object?> json) {
  final reference = readString(json, 'reference');
  final type = reference.startsWith('DOC2') ? DocumentType.doc2 : DocumentType.doc1;

  return PrintedDocument(
    type: type,
    reference: reference,
    sequence: readIntOrNull(json, 'sequence') ?? 1,
    isReprint: json['is_reprint'] as bool? ?? (readIntOrNull(json, 'sequence') ?? 1) > 1,
    printedAt: readDateTimeOrNull(json, 'printed_at') ?? DateTime.now(),
    printedByName: readStringOrNull(json, 'printed_by_name') ?? '',
    storeCode: readStringOrNull(json, 'store_code') ?? '',
    storeName: readStringOrNull(json, 'store_name') ?? '',
    storeDocument: readStringOrNull(json, 'store_document') ?? '',
    storeAddress: readStringOrNull(json, 'store_address') ?? '',
    saleId: readIntOrNull(json, 'sale_id') ?? 0,
    saleBarcode: readStringOrNull(json, 'sale_barcode') ?? '',
    saleOccurredAt: readDateTimeOrNull(json, 'sale_occurred_at') ?? DateTime.now(),
    paymentMethodLabel:
        PaymentMethod.tryFromCode(readStringOrNull(json, 'payment_method'))?.label ??
            readStringOrNull(json, 'payment_method') ??
            '',
    sellerName: readStringOrNull(json, 'seller_name') ?? '',
    terminalName: readStringOrNull(json, 'terminal_name') ?? '',
    customerName: readStringOrNull(json, 'customer_name'),
    saleNote: readStringOrNull(json, 'sale_note') ?? '',
    items: [for (final item in readList(json['items'])) saleItemFromJson(item)],
    grossAmount: readMoneyOrZero(json, 'gross_amount'),
    discountAmount: readMoneyOrZero(json, 'discount_amount'),
    totalAmount: readMoneyOrZero(json, 'total_amount'),
    notice: readStringOrNull(json, 'notice') ?? '',
    confirmedAt: readDateTimeOrNull(json, 'confirmed_at'),
    cashierName: readStringOrNull(json, 'cashier_name'),
    payments: [
      for (final payment in readList(json['payments'])) documentPaymentFromJson(payment),
    ],
  );
}

/// Resposta de `POST /sales/`: a venda e, junto, o documento a imprimir (RF08).
///
/// A notinha não passa pelo caixa (10/11/2026): nasce confirmada e a resposta
/// traz também o documento 2, o comprovante de retirada — é ele que sai, no
/// lugar do "leve ao caixa". Sem ele (as outras formas, ou um servidor ainda
/// antigo), vale o documento 1 de sempre.
SaleWithDocument saleWithDocumentFromJson(Map<String, Object?> json) {
  final retirada = json['document_2'];
  final rawDocument = retirada is Map<String, Object?> ? retirada : json['document_1'];
  return SaleWithDocument(
    sale: saleFromJson(json),
    document: rawDocument is Map<String, Object?> ? printedDocumentFromJson(rawDocument) : null,
  );
}

/// Leitura vinda do canal nativo do leitor.
BarcodeRead barcodeReadFromChannel(Map<Object?, Object?> event) {
  final code = (event['code'] ?? '').toString().trim();
  final rawAt = event['read_at']?.toString();
  final rawSource = event['source']?.toString();

  return BarcodeRead(
    code: code,
    readAt: rawAt == null ? DateTime.now() : (DateTime.tryParse(rawAt) ?? DateTime.now()),
    symbology: event['symbology']?.toString(),
    source: rawSource == 'keyboard' ? BarcodeSource.keyboardWedge : BarcodeSource.integratedScanner,
  );
}
