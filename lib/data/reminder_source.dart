import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/alert_settings.dart';
import '../domain/debt.dart';
import '../domain/document.dart';
import '../domain/member.dart';
import '../domain/operation.dart' show localTimeOn, localToday;
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/recurrence.dart';
import '../domain/reminders.dart';
import '../domain/settlement.dart';
import 'alert_settings_repository.dart';
import 'book_repository.dart';
import 'cash_services.dart';
import 'debt_repository.dart';
import 'document_repository.dart';
import 'invoices_source.dart';
import 'loaded.dart';
import 'operation_repository.dart' show serverReadLimit;
import 'payment_repository.dart';
import 'recurrence_repository.dart';

/// Ce que l'appareil doit rappeler à un membre, lu une fois.
///
/// Livres, documents, paiements, récurrences et seuils se lisent par les mêmes
/// requêtes que l'onglet « Accueil ». Tant qu'il est affiché, Firestore devrait
/// les partager ; c'est déduit de son fonctionnement, pas mesuré. Ailleurs, ou
/// quand les requêtes diffèrent (voir [_invoices]), elles coûtent des lectures.
/// Les dettes proches en coûtent toujours.
class ReminderSource {
  const ReminderSource({
    required this.books,
    required this.documents,
    required this.payments,
    required this.debts,
    required this.recurrences,
    required this.alertSettings,
    this.limit = serverReadLimit,
  });

  ReminderSource.of(CashServices cash)
    : this(
        books: cash.books,
        documents: cash.documents,
        payments: cash.payments,
        debts: cash.debts,
        recurrences: cash.recurrences,
        alertSettings: cash.alertSettings,
      );

  final BookRepository books;
  final DocumentRepository documents;
  final PaymentRepository payments;
  final DebtRepository debts;
  final RecurrenceRepository recurrences;
  final AlertSettingsRepository alertSettings;

  /// Attente du serveur, pour chaque lecture suivie.
  final Duration limit;

  /// Rappels à programmer pour [me], à la place de tous les précédents. Un genre
  /// auquel il n'a pas droit n'est pas lu ; sans livre, rien ne l'est et la liste
  /// est vide.
  ///
  /// `null` : rien de sûr (hors ligne, lecture refusée, écriture en attente,
  /// document illisible), les rappels déjà programmés restent.
  ///
  /// Comme à l'accueil, seuls les [InvoicesSource.pageSize] derniers documents
  /// sont lus ; au-delà, les factures sont comptées « Au moins ».
  Future<List<Reminder>?> read(String ws, Member me, DateTime now) async {
    if (!me.hasAnyBook || !me.can(Permission.viewBooks, now)) return const [];
    try {
      return await _read(ws, me, now);
    } on Object catch (e) {
      debugPrint('Rappels non recalculés : $e');
      return null;
    }
  }

  Future<List<Reminder>> _read(String ws, Member me, DateTime now) async {
    final today = localToday(now);
    final all = await _confirmed(books.watchBooksLoaded(ws, me));
    final open = [
      for (final b in all)
        if (!b.archived) b,
    ];
    final ids = [for (final b in open) b.id];

    final (invoices, due, planned, limits) = await (
      _invoices(ws, today),
      maySeeDebts(me, now) ? _debts(ws, me, ids, today) : _none<DebtView>(),
      maySeeRecurrences(me, now) ? _recurrences(ws, ids) : _none<Recurrence>(),
      ids.isEmpty
          ? Future.value(const <String, BookThresholds>{})
          : _confirmed(alertSettings.watch(ws, ids)),
    ).wait;

    return planReminders(
      receivables: invoices.list,
      moreInvoices: invoices.more,
      debts: due,
      recurrences: planned,
      lowBooks: open
          .where((b) => lowBalances(b, limits[b.id]).isNotEmpty)
          .length,
      now: now,
    );
  }

  static Future<List<T>> _none<T>() async => const [];

  Future<({List<Receivable> list, bool more})> _invoices(
    String ws,
    int today,
  ) async {
    const size = InvoicesSource.pageSize;
    final docs = await _confirmed(documents.watch(ws, limit: size));
    // Formés comme à l'accueil, factures annulées comprises. Une facture créée
    // depuis son ouverture, ou « Voir plus », y donne d'autres groupes : ceux
    // d'ici sont alors relus.
    final paid = await Future.wait([
      for (final ids in stableChunks(const [], [
        for (final d in docs)
          if (d.type == DocType.invoice) d.id,
      ]))
        _confirmed(payments.watchForDocs(ws, ids)),
    ]);
    final byDoc = <String, List<Payment>>{};
    for (final p in paid.expand((l) => l)) {
      (byDoc[p.docId] ??= []).add(p);
    }
    return (list: receivablesOf(docs, byDoc, today), more: docs.length >= size);
  }

  Future<List<DebtView>> _debts(
    String ws,
    Member me,
    List<String> bookIds,
    int today,
  ) async {
    final l = await debts.readDue(
      ws,
      bookIds,
      fromMs: today,
      toMs: today + reminderDays * Duration.millisecondsPerDay,
    );
    if (!_isSure(l) || l.value.any((v) => !v.state.complete)) {
      throw StateError('dettes à confirmer');
    }
    return [
      // Un intérim peut finir avant l'échéance : le droit se juge ce jour-là.
      for (final v in l.value)
        if (maySeeDebts(me, localTimeOn(v.debt.dueMs!, reminderHour))) v,
    ];
  }

  Future<List<Recurrence>> _recurrences(String ws, List<String> bookIds) async {
    final lists = await Future.wait([
      for (final id in bookIds) _confirmed(recurrences.watch(ws, id)),
    ]);
    return [for (final l in lists) ...l];
  }

  static bool _isSure(Loaded<Object?> l) =>
      !l.fromCache &&
      !l.pending &&
      !l.incomplete &&
      l.skipped == 0 &&
      l.failed.isEmpty;

  /// Première réponse sûre de [source], qui n'est plus écoutée ensuite. Échoue
  /// après [limit], ou dès qu'attendre ne sert plus à rien.
  Future<T> _confirmed<T>(Stream<Loaded<T>> source) async {
    final answer = Completer<T>();
    final sub = source.listen(
      (l) {
        if (answer.isCompleted) return;
        if (_isSure(l)) {
          answer.complete(l.value);
        } else if (l.failed.isNotEmpty || (l.skipped > 0 && !l.fromCache)) {
          answer.completeError(StateError('lecture partielle'));
        }
      },
      onError: (Object e, StackTrace stack) {
        if (!answer.isCompleted) answer.completeError(e, stack);
      },
    );
    try {
      return await answer.future.timeout(limit);
    } finally {
      unawaited(sub.cancel());
    }
  }
}
