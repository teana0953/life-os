import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:life_os/contexts/split/application/get_split_overview.dart';
import 'package:life_os/contexts/split/application/list_split_history.dart';
import 'package:life_os/contexts/split/domain/split_activity.dart';
import 'package:life_os/contexts/split/domain/split_exceptions.dart';
import 'package:life_os/contexts/split/domain/split_history.dart';
import 'package:life_os/contexts/split/domain/split_input.dart';
import 'package:life_os/contexts/split/infrastructure/http_split_repository.dart';

Map<String, dynamic> _groupJson({List<Map<String, dynamic>>? members}) => {
  'id': 'g1',
  'name': 'Trip',
  'created_by_user_id': 'u1',
  'archived_at': null,
  if (members != null) 'members': members,
};

Map<String, dynamic> _memberJson() => {
  'group_id': 'g1',
  'user_id': 'u2',
  'display_name': 'Bo',
  'joined_at': '2026-08-01T00:00:00.000Z',
};

Map<String, dynamic> _expenseJson() => {
  'id': 'e1',
  'group_id': 'g1',
  'payer_user_id': 'u1',
  'payer_display_name': 'Alex',
  'created_by_user_id': 'u1',
  'amount': 900,
  'currency': 'TWD',
  'description': 'Dinner',
  'day': '2026-08-02',
  'category_name': 'Dining',
  'split_mode': 'equal',
  'shares': <Map<String, dynamic>>[],
  'created_at': '2026-08-02T00:00:00.000Z',
  'updated_at': '2026-08-02T00:00:00.000Z',
};

Map<String, dynamic> _settlementJson() => {
  'id': 's1',
  'group_id': null,
  'from_user_id': 'u1',
  'from_display_name': 'Alex',
  'to_user_id': 'u2',
  'to_display_name': 'Bo',
  'amount': 450,
  'currency': 'TWD',
  'day': '2026-08-02',
  'note': 'lunch',
  'created_by_user_id': 'u1',
  'created_at': '2026-08-02T00:00:00.000Z',
  'updated_at': '2026-08-02T00:00:00.000Z',
};

Map<String, dynamic> _balancesJson() => {
  'balances': [
    {
      'user_id': 'u2',
      'display_name': 'Bo',
      'balances': [
        {'currency': 'TWD', 'amount': 500},
      ],
    },
  ],
};

void main() {
  _activityTests();

  test('history preserves server order and milliseconds across different record types', () async {
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer token');
      expect(request.url.path, '/api/split/history');
      expect(request.url.queryParameters, {'limit': '20', 'cursor': 'a+b/|='});
      return http.Response(
        jsonEncode({
          'entries': [
            {
              'type': 'settlement',
              'data': {..._settlementJson(), 'created_at': '2026-08-02T00:00:00.001Z'},
            },
            {'type': 'expense', 'data': _expenseJson()},
          ],
          'next_cursor': 'next',
        }),
        200,
      );
    });
    final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
    final page = await ListSplitHistory(repo)('token', cursor: 'a+b/|=');
    expect(page.nextCursor, 'next');
    expect((page.entries.first as SplitHistorySettlement).settlement.createdAt, '2026-08-02T00:00:00.001Z');
    expect((page.entries.last as SplitHistoryExpense).expense.id, 'e1');
  });

  test('group history continues with its group and cursor', () async {
    final client = MockClient((request) async {
      expect(request.url.queryParameters, {'limit': '20', 'group_id': 'g1', 'cursor': 'older'});
      return http.Response('{"entries":[],"next_cursor":null}', 200);
    });
    final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
    final page = await ListSplitHistory(repo)('token', groupId: 'g1', cursor: 'older');
    expect(page.entries, isEmpty);
    expect(page.nextCursor, isNull);
  });

  test('only a stale history cursor requests a restart', () async {
    for (final code in ['history_changed', 'unknown']) {
      final client = MockClient((_) async => http.Response(jsonEncode({'error': code}), 409));
      final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
      await expectLater(
        ListSplitHistory(repo)('token', cursor: 'older'),
        throwsA(code == 'history_changed' ? isA<SplitHistoryChanged>() : isA<SplitFetchFailure>()),
      );
    }
  });

  test('history keeps authentication failures distinct from network errors', () async {
    for (final status in [401, 500]) {
      final client = MockClient((_) async => http.Response('{}', status));
      final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
      await expectLater(
        ListSplitHistory(repo)('token', cursor: 'older'),
        throwsA(status == 401 ? isA<SplitReauthenticationRequired>() : isA<SplitFetchFailure>()),
      );
    }
  });

  test('history rejects unknown record types instead of silently skipping them', () async {
    final client = MockClient(
      (_) async => http.Response('{"entries":[{"type":"other","data":{}}],"next_cursor":null}', 200),
    );
    final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
    await expectLater(repo.listHistory('token', limit: 20, cursor: 'older'), throwsA(isA<SplitFetchFailure>()));
  });

  group('HttpSplitRepository', () {
    test('listGroups GETs {baseUrl}/api/split/groups with a bearer token', () async {
      Uri? capturedUri;
      String? capturedAuthHeader;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedAuthHeader = request.headers['Authorization'];
        return http.Response(
          jsonEncode({
            'groups': [
              _groupJson(members: [_memberJson()]),
            ],
          }),
          200,
        );
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final groups = await repository.listGroups('token-123');

      expect(capturedUri, Uri.parse('https://example.test/api/split/groups'));
      expect(capturedAuthHeader, 'Bearer token-123');
      expect(groups.single.members!.single.displayName, 'Bo');
    });

    test('createGroup POSTs name to /api/split/groups and parses a group with no members', () async {
      Uri? capturedUri;
      String? capturedMethod;
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_groupJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final group = await repository.createGroup('token-123', 'Trip');

      expect(capturedUri, Uri.parse('https://example.test/api/split/groups'));
      expect(capturedMethod, 'POST');
      expect(capturedBody, {'name': 'Trip'});
      expect(group.id, 'g1');
      expect(group.members, isNull);
    });

    test('getGroup GETs /api/split/groups/:id and parses group+members as sibling keys', () async {
      Uri? capturedUri;
      final client = MockClient((request) async {
        capturedUri = request.url;
        return http.Response(
          jsonEncode({'group': _groupJson(), 'members': [_memberJson()]}),
          200,
        );
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final result = await repository.getGroup('token-123', 'g1');

      expect(capturedUri, Uri.parse('https://example.test/api/split/groups/g1'));
      expect(result.group.id, 'g1');
      expect(result.group.members, isNull);
      expect(result.members.single.displayName, 'Bo');
    });

    test('addGroupMember POSTs user_id to /api/split/groups/:id/members', () async {
      Uri? capturedUri;
      String? capturedMethod;
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_memberJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final member = await repository.addGroupMember('token-123', 'g1', 'u2');

      expect(capturedUri, Uri.parse('https://example.test/api/split/groups/g1/members'));
      expect(capturedMethod, 'POST');
      expect(capturedBody, {'user_id': 'u2'});
      expect(member.userId, 'u2');
    });

    test('archiveGroup DELETEs to /api/split/groups/:id', () async {
      Uri? capturedUri;
      String? capturedMethod;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        return http.Response(jsonEncode({'archived': true}), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.archiveGroup('token-123', 'g1');

      expect(capturedUri, Uri.parse('https://example.test/api/split/groups/g1'));
      expect(capturedMethod, 'DELETE');
    });

    for (final groupId in [null, 'g1']) {
      test('overview reads balances and first history page together for group $groupId', () async {
        final client = MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.headers['Authorization'], 'Bearer token');
          expect(request.url.path, '/api/split/overview');
          expect(request.url.queryParameters, {if (groupId != null) 'group_id': groupId});
          return http.Response(jsonEncode({
            ..._balancesJson(),
            'group_balances': [
              if (groupId != null) {'user_id': 'u1', 'display_name': 'Alex', 'balances': []},
            ],
            'history': {
              'entries': [
                {'type': 'expense', 'data': _expenseJson()},
                if (groupId == null) {'type': 'settlement', 'data': _settlementJson()},
              ],
              'next_cursor': 'older',
            },
          }), 200);
        });
        final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
        final overview = await GetSplitOverview(repo)('token', groupId: groupId);

        expect(overview.personalBalances.single.balances.single.amount, 500);
        expect(overview.history.nextCursor, 'older');
        expect(overview.history.entries.first, isA<SplitHistoryExpense>());
        if (groupId == null) {
          expect(overview.groupBalances, isEmpty);
          expect(overview.history.entries.last, isA<SplitHistorySettlement>());
        } else {
          expect(overview.groupBalances.single.userId, 'u1');
          expect(overview.history.entries, hasLength(1));
        }
      });
    }

    test('overview rejects incomplete snapshots and settlements in group history', () async {
      for (final body in [
        {..._balancesJson(), 'group_balances': []},
        {..._balancesJson(), 'history': {'entries': [], 'next_cursor': null}},
        {
          ..._balancesJson(),
          'group_balances': [],
          'history': {
            'entries': [
              {'type': 'settlement', 'data': _settlementJson()},
            ],
            'next_cursor': null,
          },
        },
      ]) {
        final client = MockClient((_) async => http.Response(jsonEncode(body), 200));
        final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
        await expectLater(repo.getSplitOverview('token', groupId: 'g1'), throwsA(isA<SplitFetchFailure>()));
      }
    });

    test('overview preserves authentication and group visibility failures', () async {
      for (final status in [401, 404]) {
        final client = MockClient((_) async => http.Response('{"error":"not_found"}', status));
        final repo = HttpSplitRepository(baseUrl: 'https://example.test', client: client);
        await expectLater(
          repo.getSplitOverview('token', groupId: 'g1'),
          throwsA(status == 401 ? isA<SplitReauthenticationRequired>() : isA<SplitNotFound>()),
        );
      }
    });

    test('createExpense POSTs full body (equal split) to /api/split/expenses', () async {
      Uri? capturedUri;
      String? capturedMethod;
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_expenseJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final expense = await repository.createExpense(
        'token-123',
        groupId: 'g1',
        payerUserId: 'u1',
        amount: 900,
        currency: 'TWD',
        description: 'Dinner',
        day: '2026-08-02',
        split: const EqualSplitInput(['u1', 'u2']),
      );

      expect(capturedUri, Uri.parse('https://example.test/api/split/expenses'));
      expect(capturedMethod, 'POST');
      expect(capturedBody, {
        'group_id': 'g1',
        'payer_user_id': 'u1',
        'amount': 900,
        'currency': 'TWD',
        'description': 'Dinner',
        'day': '2026-08-02',
        'split': {
          'mode': 'equal',
          'participant_user_ids': ['u1', 'u2'],
        },
        // Sent explicitly rather than omitted: the server reads absent and
        // null the same way, and an always-present key is the shape the
        // full-replace PATCH needs anyway.
        'category_name': null,
      });
      expect(expense.id, 'e1');
    });

    test('createExpense sends the category as a name, under category_name', () async {
      // The sheet-to-repository hop is pinned by the fake, which takes a named
      // Dart argument — the JSON key itself is only ever set here, so without
      // this the wire could carry anything and every widget test would pass.
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_expenseJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.createExpense(
        'token-123',
        groupId: 'g1',
        payerUserId: 'u1',
        amount: 900,
        currency: 'TWD',
        description: 'Dinner',
        day: '2026-08-02',
        split: const EqualSplitInput(['u1', 'u2']),
        categoryName: 'Dining',
      );

      expect(capturedBody!['category_name'], 'Dining');
    });

    test('createExpense omits group_id when null (a one-off, group-less expense)', () async {
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_expenseJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.createExpense(
        'token-123',
        payerUserId: 'u1',
        amount: 900,
        currency: 'TWD',
        description: 'Dinner',
        day: '2026-08-02',
        split: const ExactSplitInput([ExactShareInput(userId: 'u1', amount: 900)]),
      );

      expect(capturedBody!.containsKey('group_id'), isFalse);
      expect(capturedBody!['split'], {
        'mode': 'exact',
        'shares': [
          {'user_id': 'u1', 'amount': 900},
        ],
      });
    });

    test('getExpense GETs /api/split/expenses/:id', () async {
      Uri? capturedUri;
      final client = MockClient((request) async {
        capturedUri = request.url;
        return http.Response(jsonEncode(_expenseJson()), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final expense = await repository.getExpense('token-123', 'e1');

      expect(capturedUri, Uri.parse('https://example.test/api/split/expenses/e1'));
      expect(expense.id, 'e1');
      // Reading the category back matters as much as sending it: the sheet
      // reseeds its picker from this, and a category it fails to parse is a
      // category the next edit silently clears. Widget fixtures build
      // `SplitExpense` directly, so this is the only place `fromJson` runs.
      expect(expense.categoryName, 'Dining');
    });

    test('updateExpense PATCHes the full body to /api/split/expenses/:id', () async {
      Uri? capturedUri;
      String? capturedMethod;
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_expenseJson()), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final expense = await repository.updateExpense(
        'token-123',
        'e1',
        payerUserId: 'u1',
        amount: 900,
        currency: 'TWD',
        description: 'Dinner (edited)',
        day: '2026-08-02',
        split: const EqualSplitInput(['u1', 'u2']),
      );

      expect(capturedUri, Uri.parse('https://example.test/api/split/expenses/e1'));
      expect(capturedMethod, 'PATCH');
      expect(capturedBody!['description'], 'Dinner (edited)');
      expect(capturedBody!.containsKey('group_id'), isFalse);
      expect(expense.id, 'e1');
    });

    test('updateExpense sends category_name too, since PATCH replaces wholesale', () async {
      // Both verbs, deliberately: PATCH is a full replace, so a category the
      // caller does not resend is not "left alone" — it is cleared, and every
      // participant's un-hand-picked mirror moves back to their fallback
      // category without a single error anywhere.
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_expenseJson()), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.updateExpense(
        'token-123',
        'e1',
        payerUserId: 'u1',
        amount: 900,
        currency: 'TWD',
        description: 'Dinner',
        day: '2026-08-02',
        split: const EqualSplitInput(['u1', 'u2']),
        categoryName: 'Dining',
      );

      expect(capturedBody!['category_name'], 'Dining');
    });

    test('deleteExpense DELETEs to /api/split/expenses/:id', () async {
      Uri? capturedUri;
      String? capturedMethod;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        return http.Response(jsonEncode({'deleted': true}), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.deleteExpense('token-123', 'e1');

      expect(capturedUri, Uri.parse('https://example.test/api/split/expenses/e1'));
      expect(capturedMethod, 'DELETE');
    });

    test('getBalances GETs /api/split/balances', () async {
      Uri? capturedUri;
      final client = MockClient((request) async {
        capturedUri = request.url;
        return http.Response(jsonEncode(_balancesJson()), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final balances = await repository.getBalances('token-123');

      expect(capturedUri, Uri.parse('https://example.test/api/split/balances'));
      expect(balances.single.displayName, 'Bo');
    });

    test('createSettlement POSTs full body to /api/split/settlements', () async {
      Uri? capturedUri;
      String? capturedMethod;
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_settlementJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      final settlement = await repository.createSettlement(
        'token-123',
        fromUserId: 'u1',
        toUserId: 'u2',
        amount: 450,
        currency: 'TWD',
        day: '2026-08-02',
        note: 'lunch',
      );

      expect(capturedUri, Uri.parse('https://example.test/api/split/settlements'));
      expect(capturedMethod, 'POST');
      expect(capturedBody, {
        'from_user_id': 'u1',
        'to_user_id': 'u2',
        'amount': 450,
        'currency': 'TWD',
        'day': '2026-08-02',
        'note': 'lunch',
      });
      expect(capturedBody!.containsKey('group_id'), isFalse);
      expect(settlement.id, 's1');
      expect(settlement.fromDisplayName, 'Alex');
      expect(settlement.toDisplayName, 'Bo');
    });

    test('createSettlement omits note when null', () async {
      Map<String, dynamic>? capturedBody;
      final client = MockClient((request) async {
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_settlementJson()), 201);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.createSettlement(
        'token-123',
        fromUserId: 'u1',
        toUserId: 'u2',
        amount: 450,
        currency: 'TWD',
        day: '2026-08-02',
      );

      expect(capturedBody!.containsKey('note'), isFalse);
    });

    test('deleteSettlement DELETEs to /api/split/settlements/:id', () async {
      Uri? capturedUri;
      String? capturedMethod;
      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedMethod = request.method;
        return http.Response(jsonEncode({'deleted': true}), 200);
      });
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      await repository.deleteSettlement('token-123', 's1');

      expect(capturedUri, Uri.parse('https://example.test/api/split/settlements/s1'));
      expect(capturedMethod, 'DELETE');
    });

    test('cannot_settle_with_self -> CannotSettleWithSelf (infrastructure mapping only, no UI test)', () async {
      final client = MockClient(
        (request) async => http.Response(jsonEncode({'error': 'cannot_settle_with_self'}), 400),
      );
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      expect(
        () => repository.createSettlement(
          'token-123',
          fromUserId: 'u1',
          toUserId: 'u1',
          amount: 450,
          currency: 'TWD',
          day: '2026-08-02',
        ),
        throwsA(isA<CannotSettleWithSelf>()),
      );
    });

    test('throws SplitReauthenticationRequired on 401', () async {
      final client = MockClient((request) async => http.Response('', 401));
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      expect(
        () => repository.listGroups('token-123'),
        throwsA(isA<SplitReauthenticationRequired>()),
      );
    });

    test('throws SplitFetchFailure (not a crash) on a network error', () async {
      final client = MockClient((request) async => throw Exception('boom'));
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      expect(() => repository.listGroups('token-123'), throwsA(isA<SplitFetchFailure>()));
    });

    test('throws SplitNotFound on 404', () async {
      final client = MockClient(
        (request) async => http.Response(jsonEncode({'error': 'not_found'}), 404),
      );
      final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

      expect(() => repository.getGroup('token-123', 'g1'), throwsA(isA<SplitNotFound>()));
    });

    group('all ten 400 error codes', () {
      Future<void> expectMapped(String errorCode, Matcher matcher, {String? message}) async {
        final body = message == null
            ? {'error': errorCode}
            : {'error': errorCode, 'message': message};
        final client = MockClient((request) async => http.Response(jsonEncode(body), 400));
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        await expectLater(() => repository.archiveGroup('token-123', 'g1'), throwsA(matcher));
      }

      test('not_friends -> NotFriends', () => expectMapped('not_friends', isA<NotFriends>()));

      test(
        'not_a_group_member -> NotAGroupMember',
        () => expectMapped('not_a_group_member', isA<NotAGroupMember>()),
      );

      test('group_archived -> GroupArchived', () => expectMapped('group_archived', isA<GroupArchived>()));

      test('split_too_small -> SplitTooSmall', () => expectMapped('split_too_small', isA<SplitTooSmall>()));

      test(
        'duplicate_participant -> DuplicateParticipant',
        () => expectMapped('duplicate_participant', isA<DuplicateParticipant>()),
      );

      test(
        'already_a_group_member -> AlreadyAGroupMember',
        () => expectMapped('already_a_group_member', isA<AlreadyAGroupMember>()),
      );

      test(
        'not_a_participant -> NotAParticipant',
        () => expectMapped('not_a_participant', isA<NotAParticipant>()),
      );

      test('shares_do_not_sum_to_amount -> SharesDoNotSumToAmount carrying message', () async {
        final client = MockClient(
          (request) async => http.Response(
            jsonEncode({'error': 'shares_do_not_sum_to_amount', 'message': 'short by 100'}),
            400,
          ),
        );
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        await expectLater(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(
            isA<SharesDoNotSumToAmount>().having((e) => e.message, 'message', 'short by 100'),
          ),
        );
      });

      test('invalid_split_input -> InvalidSplitInput carrying message', () async {
        final client = MockClient(
          (request) async => http.Response(
            jsonEncode({'error': 'invalid_split_input', 'message': 'bad shape'}),
            400,
          ),
        );
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        await expectLater(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<InvalidSplitInput>().having((e) => e.message, 'message', 'bad shape')),
        );
      });

      test('bad_request -> SplitBadRequest carrying message', () async {
        final client = MockClient(
          (request) async => http.Response(
            jsonEncode({'error': 'bad_request', 'message': 'name is required'}),
            400,
          ),
        );
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        await expectLater(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<SplitBadRequest>().having((e) => e.message, 'message', 'name is required')),
        );
      });

      test('unrecognised 400 error code throws SplitFetchFailure', () async {
        final client = MockClient(
          (request) async => http.Response(jsonEncode({'error': 'something_else'}), 400),
        );
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        expect(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<SplitFetchFailure>()),
        );
      });

      test('500 throws SplitFetchFailure', () async {
        final client = MockClient(
          (request) async => http.Response(jsonEncode({'error': 'internal'}), 500),
        );
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        expect(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<SplitFetchFailure>()),
        );
      });
    });

    group('malformed error bodies never throw a decode error', () {
      test('empty body on a 400 falls back to SplitFetchFailure', () async {
        final client = MockClient((request) async => http.Response('', 400));
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        expect(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<SplitFetchFailure>()),
        );
      });

      test('non-JSON body on a 400 falls back to SplitFetchFailure', () async {
        final client = MockClient(
          (request) async => http.Response('<html>not json</html>', 400),
        );
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        expect(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<SplitFetchFailure>()),
        );
      });

      test('empty body on a 401 still throws SplitReauthenticationRequired', () async {
        final client = MockClient((request) async => http.Response('', 401));
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        expect(
          () => repository.archiveGroup('token-123', 'g1'),
          throwsA(isA<SplitReauthenticationRequired>()),
        );
      });

      test('malformed 200 body throws SplitFetchFailure, not a decode error', () async {
        final client = MockClient((request) async => http.Response('not json', 200));
        final repository = HttpSplitRepository(baseUrl: 'https://example.test', client: client);

        expect(() => repository.listGroups('token-123'), throwsA(isA<SplitFetchFailure>()));
      });
    });
  });
}

// Change log (`GET /api/split/activity`) — add-split-activity-ui.

Map<String, dynamic> _activityJson() => {
  'id': 'a1',
  'type': 'expense_created',
  'actor_user_id': 'u1',
  'actor_display_name': 'Alex',
  'group_id': null,
  'group_name': null,
  'subject_id': 'e1',
  'counterpart_user_id': null,
  'counterpart_display_name': null,
  'amount': 900,
  'previous_amount': null,
  'actor_is_payer': null,
  'currency': 'TWD',
  'description': 'Dinner',
  'created_at': '2026-08-02T00:00:00.000Z',
};

void _activityTests() {
  group('listActivity', () {
    test('sends limit and cursor, and reads back the page and its cursor', () async {
      late Uri seen;
      late String auth;
      final repo = HttpSplitRepository(
        baseUrl: 'https://api.test',
        client: MockClient((request) async {
          seen = request.url;
          auth = request.headers['Authorization']!;
          return http.Response(
            jsonEncode({
              'activity': [_activityJson()],
              'next_cursor': '2026-08-02T00:00:00.000Z|a1',
            }),
            200,
          );
        }),
      );

      final page = await repo.listActivity('tok', limit: 20, cursor: 'c0');

      expect(seen.path, '/api/split/activity');
      expect(seen.queryParameters['limit'], '20');
      expect(seen.queryParameters['cursor'], 'c0');
      expect(auth, 'Bearer tok');
      expect(page.entries.single.id, 'a1');
      expect(page.nextCursor, '2026-08-02T00:00:00.000Z|a1');
    });

    test('omits the cursor on the first page', () async {
      late Uri seen;
      final repo = HttpSplitRepository(
        baseUrl: 'https://api.test',
        client: MockClient((request) async {
          seen = request.url;
          return http.Response(
            jsonEncode({'activity': <Map<String, dynamic>>[], 'next_cursor': null}),
            200,
          );
        }),
      );

      final page = await repo.listActivity('tok', limit: 20);

      expect(seen.queryParameters.containsKey('cursor'), isFalse);
      expect(page.entries, isEmpty);
      expect(page.nextCursor, isNull);
    });

    test('an entry of an unknown type costs neither the page nor the cursor', () async {
      // A newer backend, not a broken one. Before this the single
      // unrecognised row threw and the reader got a permanent error page
      // (first page) or permanently unreachable older entries (any further
      // page), with a retry that could never succeed.
      final repo = HttpSplitRepository(
        baseUrl: 'https://api.test',
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'activity': [
                {..._activityJson(), 'id': 'a0', 'type': 'expense_uncategorised'},
                _activityJson(),
              ],
              'next_cursor': '2026-08-02T00:00:00.000Z|a1',
            }),
            200,
          ),
        ),
      );

      final page = await repo.listActivity('tok', limit: 20);

      expect(page.entries.map((e) => e.id), ['a0', 'a1']);
      expect(page.entries.first.type, SplitActivityType.unknown);
      expect(page.entries.last.type, SplitActivityType.expenseCreated);
      // Paging on is the half that a "drop the row" fix could still lose.
      expect(page.nextCursor, '2026-08-02T00:00:00.000Z|a1');
    });

    test('a 401 surfaces as reauthentication, other failures as a fetch failure', () async {
      final unauthorized = HttpSplitRepository(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response('', 401)),
      );
      await expectLater(
        unauthorized.listActivity('tok', limit: 20),
        throwsA(isA<SplitReauthenticationRequired>()),
      );

      final broken = HttpSplitRepository(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response('nope', 500)),
      );
      await expectLater(
        broken.listActivity('tok', limit: 20),
        throwsA(isA<SplitFetchFailure>()),
      );
    });
  });
}
