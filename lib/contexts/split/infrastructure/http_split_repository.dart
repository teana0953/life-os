import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/balance.dart';
import '../domain/group_member.dart';
import '../domain/settlement.dart';
import '../domain/split_activity.dart';
import '../domain/split_exceptions.dart';
import '../domain/split_expense.dart';
import '../domain/split_group.dart';
import '../domain/split_history.dart';
import '../domain/split_overview.dart';
import '../domain/split_input.dart';
import '../domain/split_repository.dart';

/// Decodes the `{balances:[...]}` envelope of `/api/split/balances`. Public
/// and top-level so the screen-batch decoder shares this one definition with
/// the granular repository below.
List<Balance> balancesFromJson(Map<String, dynamic> json) => _balanceList(json['balances']);

List<Balance> _balanceList(Object? value) =>
    (value as List)
        .map((e) => Balance.fromJson(e as Map<String, dynamic>))
        .toList();

/// [SplitRepository] driven adapter backed by the `/api/split/*` HTTP
/// endpoints (contract frozen in design.md, backend PR #65/#66).
///
/// Mirrors `HttpSocialRepository`: error mapping cannot go by status code
/// alone — the ten `400` outcomes are told apart by the response body's
/// `error` field, so every non-2xx path reads the body. A body that is
/// empty or not JSON must not surface as a decode error — it falls back to
/// [SplitFetchFailure].
class HttpSplitRepository implements SplitRepository {
  final String baseUrl;
  final http.Client client;

  HttpSplitRepository({required this.baseUrl, required this.client});

  Map<String, String> _headers(String idToken) => {
    'Authorization': 'Bearer $idToken',
    'Content-Type': 'application/json',
  };

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    final http.Response response;
    try {
      response = await request();
    } catch (_) {
      throw const SplitFetchFailure();
    }
    if (response.statusCode == 401) {
      throw const SplitReauthenticationRequired();
    }
    return response;
  }

  /// The response body's `error` field, or `null` when the body is empty,
  /// not JSON, or not a JSON object — never throws.
  String? _errorCode(http.Response response) {
    if (response.body.isEmpty) return null;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded['error'] as String?;
      return null;
    } catch (_) {
      return null;
    }
  }

  /// The response body's `message` field, or `null` when unavailable.
  String? _errorMessage(http.Response response) {
    if (response.body.isEmpty) return null;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded['message'] as String?;
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Maps a non-2xx response to a typed error. `404` -> [SplitNotFound];
  /// `400` dispatches on the body's `error` field across all ten codes,
  /// including `bad_request` (the route's own input validation); anything
  /// else, or an unrecognised `400` code, -> [SplitFetchFailure]. The
  /// three codes that carry `message` (`shares_do_not_sum_to_amount`,
  /// `invalid_split_input`, `bad_request`) carry it into the typed error.
  Never _throwForSplitError(http.Response response) {
    if (response.statusCode == 404) throw const SplitNotFound();
    if (response.statusCode == 400) {
      switch (_errorCode(response)) {
        case 'not_friends':
          throw const NotFriends();
        case 'not_a_group_member':
          throw const NotAGroupMember();
        case 'group_archived':
          throw const GroupArchived();
        case 'shares_do_not_sum_to_amount':
          throw SharesDoNotSumToAmount(_errorMessage(response) ?? '');
        case 'split_too_small':
          throw const SplitTooSmall();
        case 'duplicate_participant':
          throw const DuplicateParticipant();
        case 'already_a_group_member':
          throw const AlreadyAGroupMember();
        case 'not_a_participant':
          throw const NotAParticipant();
        case 'invalid_split_input':
          throw InvalidSplitInput(_errorMessage(response) ?? '');
        case 'bad_request':
          throw SplitBadRequest(_errorMessage(response) ?? '');
        case 'cannot_settle_with_self':
          throw const CannotSettleWithSelf();
      }
    }
    throw const SplitFetchFailure();
  }

  /// Decodes a 2xx body with [parse], turning any malformed payload into
  /// [SplitFetchFailure] rather than letting a decode error escape.
  T _decode<T>(http.Response response, T Function(Map<String, dynamic>) parse) {
    try {
      return parse(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw const SplitFetchFailure();
    }
  }

  @override
  Future<List<SplitGroup>> listGroups(String idToken) async {
    final response = await _send(
      () => client.get(Uri.parse('$baseUrl/api/split/groups'), headers: _headers(idToken)),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(
      response,
      (json) => (json['groups'] as List)
          .map((e) => SplitGroup.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  @override
  Future<SplitGroup> createGroup(String idToken, String name) async {
    final response = await _send(
      () => client.post(
        Uri.parse('$baseUrl/api/split/groups'),
        headers: _headers(idToken),
        body: jsonEncode({'name': name}),
      ),
    );
    if (response.statusCode != 201) _throwForSplitError(response);
    return _decode(response, SplitGroup.fromJson);
  }

  @override
  Future<({SplitGroup group, List<GroupMember> members})> getGroup(
    String idToken,
    String groupId,
  ) async {
    final response = await _send(
      () => client.get(
        Uri.parse('$baseUrl/api/split/groups/$groupId'),
        headers: _headers(idToken),
      ),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(
      response,
      (json) => (
        group: SplitGroup.fromJson(json['group'] as Map<String, dynamic>),
        members: (json['members'] as List)
            .map((e) => GroupMember.fromJson(e as Map<String, dynamic>))
            .toList(),
      ),
    );
  }

  @override
  Future<GroupMember> addGroupMember(String idToken, String groupId, String userId) async {
    final response = await _send(
      () => client.post(
        Uri.parse('$baseUrl/api/split/groups/$groupId/members'),
        headers: _headers(idToken),
        body: jsonEncode({'user_id': userId}),
      ),
    );
    if (response.statusCode != 201) _throwForSplitError(response);
    return _decode(response, GroupMember.fromJson);
  }

  @override
  Future<void> archiveGroup(String idToken, String groupId) async {
    final response = await _send(
      () => client.delete(
        Uri.parse('$baseUrl/api/split/groups/$groupId'),
        headers: _headers(idToken),
      ),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
  }

  @override
  Future<SplitOverview> getSplitOverview(String idToken, {String? groupId}) async {
    final uri = Uri.parse('$baseUrl/api/split/overview').replace(
      queryParameters: groupId == null ? null : {'group_id': groupId},
    );
    final response = await _send(() => client.get(uri, headers: _headers(idToken)));
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(response, (json) => SplitOverview(
      personalBalances: balancesFromJson(json),
      groupBalances: _balanceList(json['group_balances']),
      history: _historyPage(json['history'] as Map<String, dynamic>, groupId),
    ));
  }

  @override
  Future<SplitHistoryPage> listHistory(
    String idToken, {
    String? groupId,
    required int limit,
    required String cursor,
  }) async {
    final uri = Uri.parse('$baseUrl/api/split/history').replace(
      queryParameters: {
        'limit': '$limit',
        if (groupId != null) 'group_id': groupId,
        'cursor': cursor,
      },
    );
    final response = await _send(() => client.get(uri, headers: _headers(idToken)));
    if (response.statusCode == 409 && _errorCode(response) == 'history_changed') {
      throw const SplitHistoryChanged();
    }
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(response, (json) => _historyPage(json, groupId));
  }

  SplitHistoryPage _historyPage(Map<String, dynamic> json, String? groupId) {
    final entries = (json['entries'] as List).cast<Map<String, dynamic>>();
    return SplitHistoryPage(
      entries: entries.map((entry) {
        final data = entry['data'] as Map<String, dynamic>;
        return switch (entry['type']) {
          'expense' => SplitHistoryExpense(SplitExpense.fromJson(data)),
          'settlement' when groupId == null => SplitHistorySettlement(Settlement.fromJson(data)),
          _ => throw const SplitFetchFailure(),
        };
      }).toList(),
      nextCursor: json['next_cursor'] as String?,
    );
  }

  Map<String, dynamic> _expenseBody({
    String? groupId,
    required String payerUserId,
    required int amount,
    required String currency,
    required String description,
    required String day,
    required SplitInput split,
    String? categoryName,
  }) => {
    if (groupId != null) 'group_id': groupId,
    'payer_user_id': payerUserId,
    'amount': amount,
    'currency': currency,
    'description': description,
    'day': day,
    'split': split.toJson(),
    // Always sent, `null` included — unlike `group_id` above, which is
    // omitted so the server leaves it alone. `PATCH` is a full replace, and
    // an omitted `category_name` reads as "no category": that would move every
    // participant's mirror that nobody hand-picked back to the fallback
    // category, silently, on an edit that only touched the amount.
    'category_name': categoryName,
  };

  @override
  Future<SplitExpense> createExpense(
    String idToken, {
    String? groupId,
    required String payerUserId,
    required int amount,
    required String currency,
    required String description,
    required String day,
    required SplitInput split,
    String? categoryName,
  }) async {
    final response = await _send(
      () => client.post(
        Uri.parse('$baseUrl/api/split/expenses'),
        headers: _headers(idToken),
        body: jsonEncode(
          _expenseBody(
            groupId: groupId,
            payerUserId: payerUserId,
            amount: amount,
            currency: currency,
            description: description,
            day: day,
            split: split,
            categoryName: categoryName,
          ),
        ),
      ),
    );
    if (response.statusCode != 201) _throwForSplitError(response);
    return _decode(response, SplitExpense.fromJson);
  }

  @override
  Future<SplitExpense> getExpense(String idToken, String expenseId) async {
    final response = await _send(
      () => client.get(
        Uri.parse('$baseUrl/api/split/expenses/$expenseId'),
        headers: _headers(idToken),
      ),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(response, SplitExpense.fromJson);
  }

  @override
  Future<SplitExpense> updateExpense(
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
  }) async {
    final response = await _send(
      () => client.patch(
        Uri.parse('$baseUrl/api/split/expenses/$expenseId'),
        headers: _headers(idToken),
        body: jsonEncode(
          _expenseBody(
            groupId: groupId,
            payerUserId: payerUserId,
            amount: amount,
            currency: currency,
            description: description,
            day: day,
            split: split,
            categoryName: categoryName,
          ),
        ),
      ),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(response, SplitExpense.fromJson);
  }

  @override
  Future<void> deleteExpense(String idToken, String expenseId) async {
    final response = await _send(
      () => client.delete(
        Uri.parse('$baseUrl/api/split/expenses/$expenseId'),
        headers: _headers(idToken),
      ),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
  }

  @override
  Future<List<Balance>> getBalances(String idToken) async {
    final response = await _send(
      () => client.get(Uri.parse('$baseUrl/api/split/balances'), headers: _headers(idToken)),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(response, balancesFromJson);
  }

  @override
  Future<Settlement> createSettlement(
    String idToken, {
    String? groupId,
    required String fromUserId,
    required String toUserId,
    required int amount,
    required String currency,
    required String day,
    String? note,
  }) async {
    final response = await _send(
      () => client.post(
        Uri.parse('$baseUrl/api/split/settlements'),
        headers: _headers(idToken),
        body: jsonEncode({
          if (groupId != null) 'group_id': groupId,
          'from_user_id': fromUserId,
          'to_user_id': toUserId,
          'amount': amount,
          'currency': currency,
          'day': day,
          if (note != null) 'note': note,
        }),
      ),
    );
    if (response.statusCode != 201) _throwForSplitError(response);
    return _decode(response, Settlement.fromJson);
  }

  @override
  Future<void> deleteSettlement(String idToken, String settlementId) async {
    final response = await _send(
      () => client.delete(
        Uri.parse('$baseUrl/api/split/settlements/$settlementId'),
        headers: _headers(idToken),
      ),
    );
    if (response.statusCode != 200) _throwForSplitError(response);
  }

  @override
  Future<SplitActivityPage> listActivity(
    String idToken, {
    required int limit,
    String? cursor,
  }) async {
    final uri = Uri.parse('$baseUrl/api/split/activity').replace(
      queryParameters: {'limit': '$limit', if (cursor != null) 'cursor': cursor},
    );
    final response = await _send(() => client.get(uri, headers: _headers(idToken)));
    if (response.statusCode != 200) _throwForSplitError(response);
    return _decode(
      response,
      (json) => SplitActivityPage(
        entries: (json['activity'] as List)
            .map((e) => SplitActivity.fromJson(e as Map<String, dynamic>))
            .toList(),
        nextCursor: json['next_cursor'] as String?,
      ),
    );
  }
}
