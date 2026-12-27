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
import '../domain/group_member.dart';
import '../domain/split_exceptions.dart';
import '../domain/split_history.dart';
import '../domain/split_group.dart';
import '../domain/split_input.dart';
import 'settlement_writer.dart';
import 'split_expense_writer.dart';
import 'split_history_controller.dart';

enum GroupDetailStatus { loading, loaded, error, needsReauth }

enum GroupDetailError {
  /// The caller's own profile could not be fetched — the same distinct
  /// failure `SplitController` reports, and for the same reason: every
  /// ownership gate on this screen is decided by the caller's own user id,
  /// so it is never carried forward as `null` (design D5c).
  profileFailed,
  fetchFailed,
  unknown,
}

/// Drives a single group's screen: its members, its per-currency group
/// balances (design D2 — a different reading from the two-person balance,
/// so this controller never reuses [SplitController]'s balance rows), and
/// its expenses, plus adding a member, archiving, and writing expenses
/// pre-locked to this group. Owned by the screen's own `State`
/// (`initState`/`dispose`) — every controller in this context is, per
/// design.md, to avoid the app-lifetime-singleton leak `NetWorthController`
/// has to work around with an explicit sign-out reset.
class GroupDetailController extends SplitHistoryController implements SplitExpenseWriter, SettlementWriter {
  final GetGroup _getGroup;
  final GetGroupBalances _getGroupBalances;
  final AddGroupMember _addGroupMember;
  final ArchiveGroup _archiveGroup;
  final CreateExpense _createExpense;
  final UpdateExpense _updateExpense;
  final DeleteExpense _deleteExpense;
  final ListFriends _listFriends;
  final GetProfile _getProfile;

  /// The caller's own two-person balances (design D2/D8) — a *different*
  /// reading from [_getGroupBalances]'s per-member-vs-group figures, used to
  /// build the group screen's "your balance with each member" section.
  final GetBalances _getPersonalBalances;
  final CreateSettlement _createSettlement;

  GroupDetailController(
    this._getGroup,
    this._getGroupBalances,
    super.listHistory,
    this._addGroupMember,
    this._archiveGroup,
    this._createExpense,
    this._updateExpense,
    this._deleteExpense,
    this._listFriends,
    this._getProfile,
    this._getPersonalBalances,
    this._createSettlement, {
    required super.idToken,
  });

  GroupDetailStatus status = GroupDetailStatus.loading;
  GroupDetailError? error;

  /// The caller's own user id, resolved from `/api/me` by [load] — **not**
  /// taken from the URL. Every gate on this screen (archive is creator-only,
  /// edit is creator-or-payer-only, and the record sheet's own stake gate)
  /// is decided by it, so a hand-edited link must not be able to set it:
  /// a URL carrying someone else's id would otherwise offer actions the
  /// server can only refuse, and label whose money is whose wrongly.
  String? selfUserId;

  SplitGroup? group;
  List<GroupMember> members = [];

  /// Each member's net against the whole group, including the caller
  /// (design D2 — not the two-person "owed to me" sign convention).
  List<Balance> groupBalances = [];

  /// The caller's own two-person balances, filtered by the screen (not
  /// here) to this group's members (design D8 — "your balance with each
  /// member", spanning all shared history, not the group balances above).
  List<Balance> personalBalances = [];

  /// The caller's friends, for the add-member picker — narrowed to
  /// non-members by the screen, not here, so this stays a plain mirror of
  /// what `ListFriends` returned.
  List<Friend> friends = [];

  @override
  Object? mutationError;
  @override
  int mutationErrorSeq = 0;

  @override
  bool get canPage => status == GroupDetailStatus.loaded || status == GroupDetailStatus.error;

  @override
  void requireReauth() {
    status = GroupDetailStatus.needsReauth;
  }

  @override
  Future<void> applyRestart(String token, int generation, SplitHistoryPage first) async {
    final groupId = group!.id;
    final updated = await Future.wait([
      _getGroupBalances(token, groupId),
      _getPersonalBalances(token),
    ]);
    if (!isCurrent(generation)) return;
    groupBalances = updated[0];
    personalBalances = updated[1];
    replaceHistory(first, groupId: groupId);
  }

  Future<void> load(String idToken, String groupId) async {
    final generation = beginRefresh(groupId: groupId);
    status = GroupDetailStatus.loading;
    error = null;

    try {
      final profile = await _getProfile(idToken);
      if (!isCurrent(generation)) return;
      selfUserId = profile.id;
    } on ReauthenticationRequired {
      if (!isCurrent(generation)) return;
      status = GroupDetailStatus.needsReauth;
      notifyListeners();
      return;
    } catch (_) {
      if (!isCurrent(generation)) return;
      status = GroupDetailStatus.error;
      error = GroupDetailError.profileFailed;
      notifyListeners();
      return;
    }

    try {
      final results = await Future.wait([
        _getGroup(idToken, groupId),
        _getGroupBalances(idToken, groupId),
        listHistory(idToken, groupId: groupId),
        _listFriends(idToken),
        _getPersonalBalances(idToken),
      ]);
      if (!isCurrent(generation)) return;
      final fetched = results[0] as ({SplitGroup group, List<GroupMember> members});
      group = fetched.group;
      members = fetched.members;
      groupBalances = results[1] as List<Balance>;
      replaceHistory(results[2] as SplitHistoryPage, groupId: groupId);
      friends = results[3] as List<Friend>;
      personalBalances = results[4] as List<Balance>;
      status = GroupDetailStatus.loaded;
    } on SplitReauthenticationRequired {
      if (!isCurrent(generation)) return;
      status = GroupDetailStatus.needsReauth;
    } on SocialReauthenticationRequired {
      if (!isCurrent(generation)) return;
      status = GroupDetailStatus.needsReauth;
    } catch (_) {
      if (!isCurrent(generation)) return;
      status = GroupDetailStatus.error;
      error = GroupDetailError.fetchFailed;
    }
    notifyListeners();
  }

  Future<void> addMember(String idToken, String groupId, String userId) =>
      _mutate(idToken, groupId, () => _addGroupMember(idToken, groupId, userId));

  Future<void> archive(String idToken, String groupId) =>
      _mutate(idToken, groupId, () => _archiveGroup(idToken, groupId));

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
    groupId!,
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
    groupId ?? group!.id,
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
      _mutate(idToken, group!.id, () => _deleteExpense(idToken, expenseId));

  /// Settles a two-person balance with one of this group's members (design
  /// D8) — reachable from the "your balance with each member" section.
  /// [groupId] is always sent as `null` regardless of what the caller
  /// passes, mirroring `SplitController.createSettlement`: settling only
  /// ever starts from a two-person balance (design D0), never this screen's
  /// own group-scoped balances. The reload afterwards is scoped to *this*
  /// screen's group (`group!.id`) purely to refresh what's on screen — it
  /// does not imply the settlement itself belongs to the group.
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
    group!.id,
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

  Future<void> _mutate(String idToken, String groupId, Future<void> Function() action) async {
    try {
      await action();
      await load(idToken, groupId);
      return;
    } on SplitReauthenticationRequired {
      status = GroupDetailStatus.needsReauth;
    } catch (e) {
      mutationError = e;
      mutationErrorSeq++;
    }
    notifyListeners();
  }
}
