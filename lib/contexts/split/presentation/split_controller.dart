import '../../social/application/friend_use_cases.dart';
import '../../social/domain/friend.dart';
import '../../social/domain/social_exceptions.dart';
import '../../user/application/get_profile.dart';
import '../../user/domain/profile_exceptions.dart';
import '../application/balance_use_cases.dart';
import '../application/expense_use_cases.dart';
import '../application/group_use_cases.dart';
import '../application/settlement_use_cases.dart';
import '../domain/balance.dart';
import '../domain/split_exceptions.dart';
import '../domain/split_group.dart';
import '../domain/split_input.dart';
import '../domain/split_history.dart';
import 'settlement_writer.dart';
import 'split_expense_writer.dart';
import 'split_history_controller.dart';

enum SplitStatus { loading, loaded, error, needsReauth }

/// Reasons the initial load can fail, as understood by [SplitTab].
enum SplitError {
  /// The caller's own profile (needed for the share-stake gate, the
  /// candidate list's "you" entry, and the edit-entry check) could not be
  /// fetched — design D5c: this is a *distinct* failure from the split data
  /// itself, so the tab can say so specifically rather than pretending the
  /// split load failed.
  profileFailed,
  fetchFailed,
  unknown,
}

/// Drives the split tab: the caller's own two-person balances, groups, and
/// recent expenses, plus the friend candidates every write needs, and the
/// caller's own user id (design D5c — resolved here, not carried as `null`
/// past the gates that need it). Owned by `FinanceScaffold`'s `State`
/// (`initState`/`dispose`), **not** an app-lifetime singleton like
/// `NetWorthController` — see design.md and CLAUDE.md for why that pattern
/// is the one to avoid here (a `main.dart` singleton needs an explicit
/// `_resetControllersOnSignOut` entry, which is exactly the leak this
/// change must not add another instance of).
class SplitController extends SplitHistoryController implements SplitExpenseWriter, SettlementWriter {
  final GetBalances _getBalances;
  final ListGroups _listGroups;
  final CreateExpense _createExpense;
  final UpdateExpense _updateExpense;
  final DeleteExpense _deleteExpense;
  final CreateGroup _createGroup;
  final ListFriends _listFriends;
  final GetProfile _getProfile;
  final CreateSettlement _createSettlement;
  final DeleteSettlement _deleteSettlement;

  /// Injectable clock used to stamp [lastLoadedAt] on a successful load —
  /// the tracker controllers' convention, so tests can pin the stamp.
  final DateTime Function() _clock;

  SplitController(
    this._getBalances,
    this._listGroups,
    super.listHistory,
    this._createExpense,
    this._updateExpense,
    this._deleteExpense,
    this._createGroup,
    this._listFriends,
    this._getProfile,
    this._createSettlement,
    this._deleteSettlement, {
    required super.idToken,
    DateTime Function() clock = DateTime.now,
  }) : _clock = clock;

  SplitStatus status = SplitStatus.loading;
  SplitError? error;

  /// When the split data last landed successfully, or `null` before the first
  /// success — shown by the overview section's pull-to-refresh "last updated"
  /// label. No `reset()` counterpart, unlike the two finance controllers:
  /// this controller is owned by `FinanceScaffold`'s `State`, so leaving
  /// finance discards it along with everything else on it.
  DateTime? lastLoadedAt;

  /// Set when a reload (pull-to-refresh) fails while [lastLoadedAt] is
  /// already non-null — mirrors [NetWorthController.reloadFailed]. Without
  /// this, the overview section's error branch (gated on `status == error`
  /// alone, with no `lastLoadedAt == null` guard) would swap the already-
  /// loaded balances/groups/expenses out for the full-page "load failed"
  /// exit on every failed refresh, discarding data that was still good.
  bool reloadFailed = false;

  /// The caller's own user id (design D5c). Resolved by [load]; `null`
  /// until then or if resolving it failed (in which case [status] is
  /// [SplitStatus.error] with [error] `profileFailed` — never carried
  /// forward as `null` into the gates that need it).
  String? selfUserId;

  List<Balance> balances = [];
  List<SplitGroup> groups = [];

  /// Candidate list for a group-less expense's payer/participants: the
  /// caller's friends (design D5b — reused from the social context's own
  /// `ListFriends`, not a second friends path on `SplitRepository`).
  List<Friend> friends = [];

  @override
  Object? mutationError;
  @override
  int mutationErrorSeq = 0;

  /// Bumped once per write that actually succeeded (the mirror of
  /// [mutationErrorSeq]). `FinanceScaffold` watches it to refresh the 變更紀錄
  /// change log, which is a second, independently fetched view of the very
  /// same writes — a counter rather than a callback because every write path
  /// here already funnels through [_mutate], and a per-call-site hook is the
  /// version that silently misses the next one added.
  int writeSeq = 0;

  @override
  bool get canPage => status == SplitStatus.loaded || status == SplitStatus.error;

  @override
  void requireReauth() {
    status = SplitStatus.needsReauth;
  }

  @override
  Future<void> applyRestart(String token, int generation, SplitHistoryPage first) async {
    final updated = await _getBalances(token);
    if (!isCurrent(generation)) return;
    balances = updated;
    replaceHistory(first);
  }

  /// Loads balances, groups, expenses, friend candidates, and the caller's
  /// own profile. The profile is fetched first and gates everything else:
  /// if it fails, the tab goes straight to an error/reauth state rather
  /// than loading split data under a `null` self id (design D5c).
  Future<void> load(String idToken) async {
    final generation = beginRefresh();
    status = SplitStatus.loading;
    error = null;

    try {
      final profile = await _getProfile(idToken);
      if (!isCurrent(generation)) return;
      selfUserId = profile.id;
    } on ReauthenticationRequired {
      if (!isCurrent(generation)) return;
      status = SplitStatus.needsReauth;
      notifyListeners();
      return;
    } catch (_) {
      if (!isCurrent(generation)) return;
      status = SplitStatus.error;
      error = SplitError.profileFailed;
      reloadFailed = true;
      notifyListeners();
      return;
    }

    try {
      final results = await Future.wait([
        _getBalances(idToken),
        _listGroups(idToken),
        listHistory(idToken),
        _listFriends(idToken),
      ]);
      if (!isCurrent(generation)) return;
      balances = results[0] as List<Balance>;
      groups = results[1] as List<SplitGroup>;
      replaceHistory(results[2] as SplitHistoryPage);
      friends = results[3] as List<Friend>;
      status = SplitStatus.loaded;
      reloadFailed = false;
      lastLoadedAt = _clock();
    } on SplitReauthenticationRequired {
      if (!isCurrent(generation)) return;
      status = SplitStatus.needsReauth;
    } on SocialReauthenticationRequired {
      if (!isCurrent(generation)) return;
      status = SplitStatus.needsReauth;
    } catch (_) {
      if (!isCurrent(generation)) return;
      status = SplitStatus.error;
      error = SplitError.fetchFailed;
      reloadFailed = true;
    }
    notifyListeners();
  }

  Future<void> createGroup(String idToken, String name) =>
      _mutate(idToken, () => _createGroup(idToken, name));

  @override
  Future<void> createExpense(
    String idToken, {
    String? groupId,
    required String payerUserId,
    required int amount,
    required String currency,
    required String description,
    required String day,
    required SplitInput split,
    String? categoryName,
  }) => _mutate(
    idToken,
    () => _createExpense(
      idToken,
      groupId: groupId,
      payerUserId: payerUserId,
      amount: amount,
      currency: currency,
      description: description,
      day: day,
      split: split,
      categoryName: categoryName,
    ),
  );

  @override
  Future<void> updateExpense(
    String idToken,
    String expenseId, {
    String? groupId,
    required String payerUserId,
    required int amount,
    required String currency,
    required String description,
    required String day,
    required SplitInput split,
    String? categoryName,
  }) => _mutate(
    idToken,
    () => _updateExpense(
      idToken,
      expenseId,
      groupId: groupId,
      payerUserId: payerUserId,
      amount: amount,
      currency: currency,
      description: description,
      day: day,
      split: split,
      categoryName: categoryName,
    ),
  );

  @override
  Future<void> deleteExpense(String idToken, String expenseId) =>
      _mutate(idToken, () => _deleteExpense(idToken, expenseId));

  /// Records a repayment (design.md task 4/5). [groupId] is always sent as
  /// `null` regardless of what the caller passes — settling only ever starts
  /// from a two-person balance (design D0), which is the only place a
  /// from/to pair is well-defined, so a group's per-member net figure never
  /// reaches this.
  @override
  Future<void> createSettlement(
    String idToken, {
    String? groupId,
    required String fromUserId,
    required String toUserId,
    required int amount,
    required String currency,
    required String day,
    String? note,
  }) => _mutate(
    idToken,
    () => _createSettlement(
      idToken,
      groupId: null,
      fromUserId: fromUserId,
      toUserId: toUserId,
      amount: amount,
      currency: currency,
      day: day,
      note: note,
    ),
  );

  /// Deletes a repayment (design D4 — offered only to its creator or payer;
  /// the screen gates the entry point, this trusts it).
  Future<void> deleteSettlement(String idToken, String settlementId) =>
      _mutate(idToken, () => _deleteSettlement(idToken, settlementId));

  /// Runs a write [action], mapping a reauth failure onto [status] (like
  /// `FinanceController._mutate`) and anything else onto [mutationError] —
  /// deliberately *not* onto [status]/[error], so the previously loaded
  /// balances/groups/expenses stay on screen and a caller (the expense
  /// sheet, the create-group dialog) can show a transient, specific failure
  /// while leaving every typed field exactly as it was.
  Future<void> _mutate(String idToken, Future<void> Function() action) async {
    try {
      await action();
      await load(idToken);
      writeSeq++;
    } on SplitReauthenticationRequired {
      status = SplitStatus.needsReauth;
    } catch (e) {
      mutationError = e;
      mutationErrorSeq++;
    }
    notifyListeners();
  }
}
