import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../application/get_split_overview.dart';
import '../application/list_split_history.dart';
import '../domain/split_exceptions.dart';
import '../domain/split_history.dart';
import '../domain/split_overview.dart';

enum HistoryPaging { idle, loading, failed }

enum _Recovery { none, restartRequired, justRestarted }

(Type, String) _identity(SplitHistoryEntry entry) => switch (entry) {
  SplitHistoryExpense(:final expense) => (SplitHistoryExpense, expense.id),
  SplitHistorySettlement(:final settlement) => (SplitHistorySettlement, settlement.id),
};

abstract class SplitHistoryController extends ChangeNotifier {
  SplitHistoryController(this.getOverview, ListSplitHistory listHistory, {required Future<String> Function() idToken})
    : _listHistory = listHistory,
      _idToken = idToken;

  @protected
  final GetSplitOverview getOverview;
  final ListSplitHistory _listHistory;
  final Future<String> Function() _idToken;

  final _entries = <SplitHistoryEntry>[];
  final _seen = <(Type, String)>{};

  List<SplitHistoryEntry> get history => UnmodifiableListView(_entries);

  set history(Iterable<SplitHistoryEntry> entries) {
    final first = {for (final entry in entries) _identity(entry): entry};
    _entries
      ..clear()
      ..addAll(first.values);
    _seen
      ..clear()
      ..addAll(first.keys);
  }

  HistoryPaging paging = HistoryPaging.idle;
  String? _cursor;
  String? _groupId;
  int _generation = 0;
  bool _disposed = false;

  _Recovery _recovery = _Recovery.none;

  @protected
  bool get canPage;

  bool get hasMore => canPage && _cursor != null;

  @protected
  int beginRefresh({String? groupId}) {
    if (groupId != _groupId) _cursor = null;
    paging = HistoryPaging.idle;
    return ++_generation;
  }

  @protected
  bool isCurrent(int generation) => !_disposed && _generation == generation;

  @protected
  void replaceOverview(SplitOverview overview, {String? groupId}) {
    applyBalances(overview);
    final page = overview.history;
    _groupId = groupId;
    _recovery = _Recovery.none;
    history = page.entries;
    _cursor = page.nextCursor;
  }

  @protected
  void requireReauth();

  @protected
  void applyBalances(SplitOverview overview);

  Future<SplitHistoryPage?> _continuation(String token, String cursor) async {
    if (_recovery == _Recovery.restartRequired) return null;
    try {
      return await _listHistory(token, groupId: _groupId, cursor: cursor);
    } on SplitHistoryChanged {
      return null;
    }
  }

  bool _appendPage(SplitHistoryPage page) {
    final next = page.entries.map(_identity).toSet();
    if (next.length != page.entries.length || next.any(_seen.contains)) return false;
    if (page.nextCursor == _cursor) throw const FormatException();
    _entries.addAll(page.entries);
    _seen.addAll(next);
    _cursor = page.nextCursor;
    _recovery = _Recovery.none;
    return true;
  }

  Future<void> loadMore() async {
    final cursor = _cursor;
    if (_disposed || !canPage || cursor == null || paging == HistoryPaging.loading) return;
    final generation = _generation;
    paging = HistoryPaging.loading;
    notifyListeners();
    try {
      final token = await _idToken();
      if (!isCurrent(generation)) return;
      final page = await _continuation(token, cursor);
      if (!isCurrent(generation)) return;
      if (page == null || !_appendPage(page)) {
        // The footer auto-loads while visible. Avoid an endless restart loop
        // if the first continuation is invalid even after a fresh first page.
        final repeated = _recovery == _Recovery.justRestarted;
        _recovery = _Recovery.restartRequired;
        if (repeated) throw const SplitHistoryChanged();
        final overview = await getOverview(token, groupId: _groupId);
        if (!isCurrent(generation)) return;
        replaceOverview(overview, groupId: _groupId);
        _recovery = _Recovery.justRestarted;
      }
      paging = HistoryPaging.idle;
    } on SplitReauthenticationRequired {
      if (!isCurrent(generation)) return;
      _cursor = null;
      paging = HistoryPaging.idle;
      requireReauth();
    } catch (_) {
      if (!isCurrent(generation)) return;
      paging = HistoryPaging.failed;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }
}
