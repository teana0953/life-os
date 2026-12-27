import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/contexts/social/application/friend_use_cases.dart';
import 'package:life_os/contexts/social/domain/friend.dart';
import 'package:life_os/contexts/social/domain/social_exceptions.dart';
import 'package:life_os/contexts/split/application/balance_use_cases.dart';
import 'package:life_os/contexts/split/application/expense_use_cases.dart';
import 'package:life_os/contexts/split/application/group_use_cases.dart';
import 'package:life_os/contexts/split/application/list_split_history.dart';
import 'package:life_os/contexts/split/application/settlement_use_cases.dart';
import 'package:life_os/contexts/split/domain/balance.dart';
import 'package:life_os/contexts/split/domain/settlement.dart';
import 'package:life_os/contexts/split/domain/split_exceptions.dart';
import 'package:life_os/contexts/split/domain/split_expense.dart';
import 'package:life_os/contexts/split/domain/split_history.dart';
import 'package:life_os/contexts/split/domain/split_group.dart';
import 'package:life_os/contexts/split/domain/split_input.dart';
import 'package:life_os/contexts/split/presentation/split_controller.dart';
import 'package:life_os/contexts/split/presentation/split_history_controller.dart';
import 'package:life_os/contexts/user/application/get_profile.dart';
import 'package:life_os/contexts/user/domain/profile_exceptions.dart';

import '../support/fake_split_repository.dart';
import '../support/split_presentation_fakes.dart';

SplitController _controller(
  FakeSplitRepository repo,
  FakeProfileRepository profileRepo,
  FakeSocialRepositoryForSplit socialRepo, {
  DateTime Function()? clock,
  Future<String> Function()? idToken,
}) => SplitController(
  GetBalances(repo),
  ListGroups(repo),
  ListSplitHistory(repo),
  CreateExpense(repo),
  UpdateExpense(repo),
  DeleteExpense(repo),
  CreateGroup(repo),
  ListFriends(socialRepo),
  GetProfile(profileRepo),
  CreateSettlement(repo),
  DeleteSettlement(repo),
  idToken: idToken ?? () async => 'tok',
  clock: clock ?? DateTime.now,
);

void main() {
  group('Split history paging', () {
    late FakeSplitRepository repo;
    late FakeProfileRepository profile;
    late FakeSocialRepositoryForSplit social;
    setUp(() {
      repo = FakeSplitRepository()
        ..historyPages = [
          SplitHistoryPage(entries: [SplitHistorySettlement(_sampleSettlement())], nextCursor: 'older'),
          SplitHistoryPage(entries: [SplitHistoryExpense(_sampleExpense())], nextCursor: null),
        ];
      profile = FakeProfileRepository()..profileToReturn = testProfile();
      social = FakeSocialRepositoryForSplit();
    });

    test('retries the same cursor once and appends in server order without reloading balances', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyError = const SplitFetchFailure();
      await controller.loadMore();
      expect(controller.history.single, isA<SplitHistorySettlement>());
      expect(controller.paging, HistoryPaging.failed);
      repo.historyError = null;
      await Future.wait([controller.loadMore(), controller.loadMore()]);
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older', 'older']);
      expect(controller.history, [isA<SplitHistorySettlement>(), isA<SplitHistoryExpense>()]);
      expect(controller.hasMore, isFalse);
      expect(repo.getBalancesCalls, 1);
    });

    test('a refresh invalidates an older pending page and its cursor', () async {
      final token = Completer<String>();
      final controller = _controller(repo, profile, social, idToken: () => token.future);
      await controller.load('tok');
      final pending = controller.loadMore();
      await controller.load('tok');
      token.complete('previous');
      await pending;
      expect(repo.historyCursors, [null, null]);
      expect(controller.history.single, isA<SplitHistoryExpense>());
      expect(controller.hasMore, isFalse);
    });

    test('a failed refresh leaves previously loaded history pageable', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyError = const SplitFetchFailure();
      await controller.load('tok');
      expect(controller.reloadFailed, isTrue);
      expect(controller.history.single, isA<SplitHistorySettlement>());
      repo.historyError = null;
      await controller.loadMore();
      expect(repo.historyCursors, [null, null, 'older']);
      expect(controller.history, [isA<SplitHistorySettlement>(), isA<SplitHistoryExpense>()]);
    });

    test('a pending continuation cannot append or start again during a refresh', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      final requested = Completer<void>();
      final continuation = Completer<SplitHistoryPage>();
      final refresh = Completer<SplitHistoryPage>();
      repo.historyResponse = (cursor) {
        if (cursor == null) return refresh.future;
        requested.complete();
        return continuation.future;
      };
      final pending = controller.loadMore();
      await requested.future;
      final reloading = controller.load('tok');
      continuation.complete(repo.historyPages.single);
      await pending;
      await controller.loadMore();
      expect(controller.history.single, isA<SplitHistorySettlement>());
      expect(repo.historyCursors, [null, 'older', null]);
      refresh.complete(const SplitHistoryPage(entries: [], nextCursor: null));
      await reloading;
      expect(controller.history, isEmpty);
    });

    test('a manual refresh supersedes an automatic restart still fetching its first page', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      final started = Completer<void>();
      final first = Completer<SplitHistoryPage>();
      repo.historyResponse = (cursor) async {
        if (cursor != null) throw const SplitHistoryChanged();
        started.complete();
        return first.future;
      };
      final pending = controller.loadMore();
      await started.future;
      repo.historyResponse = null;
      await controller.load('tok');
      first.complete(const SplitHistoryPage(entries: [], nextCursor: 'stale'));
      await pending;

      expect(controller.history.single, isA<SplitHistoryExpense>());
      expect(controller.hasMore, isFalse);
      expect(controller.paging, HistoryPaging.idle);
    });

    test('a repeated entry restarts history instead of appending stale rows', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyPages.insert(0, SplitHistoryPage(
        entries: [SplitHistorySettlement(_sampleSettlement())],
        nextCursor: 'oldest',
      ));
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older', null]);
      expect(controller.history.single, isA<SplitHistoryExpense>());
      expect(repo.getBalancesCalls, 2);
      expect(controller.hasMore, isFalse);
      expect(controller.paging, HistoryPaging.idle);
    });

    test('a history change refreshes the outstanding amount with the new first page', () async {
      List<Balance> net(int amount) => [
        Balance(userId: 'bob', displayName: 'Bob', balances: [CurrencyBalance(currency: 'TWD', amount: amount)]),
      ];
      repo.balancesToReturn = net(100);
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.balancesToReturn = net(50);
      repo.historyResponse = (cursor) async {
        if (cursor != null) throw const SplitHistoryChanged();
        return repo.historyPages.single;
      };

      await controller.loadMore();

      expect(controller.history.single, isA<SplitHistoryExpense>());
      expect(controller.balances.single.balances.single.amount, 50);
    });

    test('a failed balance refresh keeps the previous history until restart succeeds', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyResponse = (cursor) async {
        if (cursor != null) throw const SplitHistoryChanged();
        repo.failNext = const SplitFetchFailure();
        return repo.historyPages.single;
      };

      await controller.loadMore();
      expect(controller.paging, HistoryPaging.failed);
      expect(controller.history.single, isA<SplitHistorySettlement>());

      repo.failNext = null;
      repo.historyResponse = null;
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older', null, null]);
      expect(controller.history.single, isA<SplitHistoryExpense>());
      expect(controller.paging, HistoryPaging.idle);
    });

    test('a duplicate within a page cannot partially append if the restart fails', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      final expense = SplitHistoryExpense(_sampleExpense());
      repo.historyResponse = (cursor) async {
        if (cursor == null) throw const SplitFetchFailure();
        return SplitHistoryPage(entries: [expense, expense], nextCursor: null);
      };

      await controller.loadMore();

      expect(repo.historyCursors, [null, 'older', null]);
      expect(controller.history.single, isA<SplitHistorySettlement>());
      expect(controller.paging, HistoryPaging.failed);
    });

    test('refresh drops identities from the previous page sequence', () async {
      final controller = _controller(repo, profile, social);
      final pages = [...repo.historyPages];
      await controller.load('tok');
      await controller.loadMore();
      repo.historyPages = pages;
      await controller.load('tok');
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older', null, 'older']);
      expect(controller.history, [isA<SplitHistorySettlement>(), isA<SplitHistoryExpense>()]);
    });

    test('an expense and a settlement with the same ID are distinct entries', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyPages[0] = SplitHistoryPage(
        entries: [SplitHistoryExpense(_sampleExpense(id: 's1'))],
        nextCursor: null,
      );
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older']);
      expect(controller.history, [isA<SplitHistorySettlement>(), isA<SplitHistoryExpense>()]);
    });

    test('a failed automatic restart keeps the rows and retries from the first page', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyResponse = (cursor) async {
        if (cursor != null) throw const SplitHistoryChanged();
        throw const SplitFetchFailure();
      };
      await controller.loadMore();
      expect(controller.history.single, isA<SplitHistorySettlement>());
      expect(controller.paging, HistoryPaging.failed);
      expect(controller.hasMore, isTrue);
      repo.historyResponse = null;
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older', null, null]);
      expect(controller.history.single, isA<SplitHistoryExpense>());
      expect(controller.paging, HistoryPaging.idle);
    });

    test('consecutive invalidations stop automatic pagination until retry', () async {
      final controller = _controller(repo, profile, social);
      final first = repo.historyPages.first;
      await controller.load('tok');
      repo.historyResponse = (cursor) async {
        if (cursor != null) throw const SplitHistoryChanged();
        return first;
      };
      await controller.loadMore();
      await controller.loadMore();
      expect(repo.historyCursors, [null, 'older', null, 'older']);
      expect(controller.paging, HistoryPaging.failed);
      expect(controller.history.single, isA<SplitHistorySettlement>());
      repo.historyResponse = null;
      await controller.loadMore();
      expect(repo.historyCursors.last, isNull);
      expect(controller.history.single, isA<SplitHistoryExpense>());
    });

    test('a page that requires sign-in exits the paging loop', () async {
      final controller = _controller(repo, profile, social);
      await controller.load('tok');
      repo.historyError = const SplitReauthenticationRequired();
      await controller.loadMore();
      expect(controller.status, SplitStatus.needsReauth);
      expect(controller.hasMore, isFalse);
    });
  });

  group('SplitController.load', () {
    test('resolves the caller profile first, then loads balances/groups/expenses/friends', () async {
      final repo = FakeSplitRepository()
        ..balancesToReturn = [
          const Balance(
            userId: 'u2',
            displayName: 'Bo',
            balances: [CurrencyBalance(currency: 'TWD', amount: 500)],
          ),
        ]
        ..groupsToReturn = const [
          SplitGroup(id: 'g1', name: 'Trip', createdByUserId: 'self-1', archivedAt: null),
        ];
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile(id: 'self-1');
      final socialRepo = FakeSocialRepositoryForSplit()
        ..friends = const [Friend(userId: 'f1', displayName: 'Friend')];
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect(controller.status, SplitStatus.loaded);
      expect(controller.selfUserId, 'self-1');
      expect(controller.balances.single.displayName, 'Bo');
      expect(controller.groups.single.name, 'Trip');
      expect(controller.friends.single.displayName, 'Friend');
    });

    test('a profile fetch failure goes to an error state, not a null self id', () async {
      final repo = FakeSplitRepository();
      final profileRepo = FakeProfileRepository()..failNext = const ProfileFetchFailure('boom');
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect(controller.status, SplitStatus.error);
      expect(controller.error, SplitError.profileFailed);
      expect(controller.selfUserId, isNull);
      // The split data itself was never fetched — the profile gate ran first.
      expect(repo.gotIdToken, isNull);
    });

    test('a profile 401 goes to needsReauth', () async {
      final repo = FakeSplitRepository();
      final profileRepo = FakeProfileRepository()..failNext = const ReauthenticationRequired();
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect(controller.status, SplitStatus.needsReauth);
    });

    test('a split-data 401 (after a resolved profile) goes to needsReauth', () async {
      final repo = FakeSplitRepository()..failNext = const SplitReauthenticationRequired();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect(controller.status, SplitStatus.needsReauth);
      expect(controller.selfUserId, isNotNull);
    });

    test('a split-data fetch failure goes to error/fetchFailed', () async {
      final repo = FakeSplitRepository()..failNext = const SplitFetchFailure();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect(controller.status, SplitStatus.error);
      expect(controller.error, SplitError.fetchFailed);
    });

    test('a friends-list 401 (social context) also surfaces as needsReauth', () async {
      final repo = FakeSplitRepository();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
      final socialRepo = FakeSocialRepositoryForSplit()
        ..failNext = const SocialReauthenticationRequired();
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect(controller.status, SplitStatus.needsReauth);
    });

    group('lastLoadedAt (#198)', () {
      test('a successful load stamps the injected clock', () async {
        final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
        final controller = _controller(
          FakeSplitRepository(),
          profileRepo,
          FakeSocialRepositoryForSplit(),
          clock: () => DateTime(2026, 8, 19, 9, 30),
        );

        await controller.load('tok');

        expect(controller.lastLoadedAt, DateTime(2026, 8, 19, 9, 30));
      });

      test('a profile failure does not stamp — nothing was loaded', () async {
        final profileRepo = FakeProfileRepository()
          ..failNext = const ProfileFetchFailure('boom');
        final controller = _controller(
          FakeSplitRepository(),
          profileRepo,
          FakeSocialRepositoryForSplit(),
          clock: () => DateTime(2026, 8, 19, 9, 30),
        );

        await controller.load('tok');

        expect(controller.error, SplitError.profileFailed);
        expect(controller.lastLoadedAt, isNull);
      });

      test(
        'a split-data fetch failure leaves the previous stamp untouched — the '
        'label describes the data still on screen, which the failure did not '
        'change',
        () async {
          final repo = FakeSplitRepository();
          final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
          var now = DateTime(2026, 8, 19, 9, 30);
          final controller = _controller(
            repo,
            profileRepo,
            FakeSocialRepositoryForSplit(),
            clock: () => now,
          );
          await controller.load('tok');

          now = DateTime(2026, 8, 19, 10, 0);
          repo.failNext = const SplitFetchFailure();
          await controller.load('tok');

          expect(controller.status, SplitStatus.error);
          expect(controller.lastLoadedAt, DateTime(2026, 8, 19, 9, 30));
        },
      );

      // `reloadFailed` drives the [StaleNotice] over content that is still on
      // screen, so it has to be asserted on the *real* load path, not by
      // hand-setting the field: the widget-level guard in `split_tab_test`
      // pumps a controller whose fields were assigned directly, which cannot
      // tell whether `load` ever reaches those assignments.
      test(
        'a split-data fetch failure flips reloadFailed while leaving the data '
        'and stamp in place, and the next successful load clears it',
        () async {
          final repo = FakeSplitRepository()
            ..balancesToReturn = [
              const Balance(
                userId: 'u2',
                displayName: 'Bo',
                balances: [CurrencyBalance(currency: 'TWD', amount: 500)],
              ),
            ]
            ..groupsToReturn = const [
              SplitGroup(id: 'g1', name: 'Trip', createdByUserId: 'self-1', archivedAt: null),
            ];
          final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
          var now = DateTime(2026, 8, 19, 9, 30);
          final controller = _controller(
            repo,
            profileRepo,
            FakeSocialRepositoryForSplit(),
            clock: () => now,
          );
          await controller.load('tok');
          expect(controller.reloadFailed, isFalse);

          now = DateTime(2026, 8, 19, 10, 0);
          repo.failNext = const SplitFetchFailure();
          await controller.load('tok');

          expect(controller.reloadFailed, isTrue);
          expect(controller.lastLoadedAt, DateTime(2026, 8, 19, 9, 30));
          expect(controller.balances.single.displayName, 'Bo');
          expect(controller.groups.single.name, 'Trip');

          repo.failNext = null;
          now = DateTime(2026, 8, 19, 10, 30);
          await controller.load('tok');

          expect(controller.reloadFailed, isFalse);
          expect(controller.lastLoadedAt, DateTime(2026, 8, 19, 10, 30));
        },
      );

      // The profile gate is the *other* way a pull-to-refresh fails with data
      // still on screen; covering only the fetch path leaves this one unguarded.
      test(
        'a profile failure on a reload flips reloadFailed too, and the next '
        'successful load clears it',
        () async {
          final repo = FakeSplitRepository()
            ..balancesToReturn = [
              const Balance(
                userId: 'u2',
                displayName: 'Bo',
                balances: [CurrencyBalance(currency: 'TWD', amount: 500)],
              ),
            ];
          final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
          var now = DateTime(2026, 8, 19, 9, 30);
          final controller = _controller(
            repo,
            profileRepo,
            FakeSocialRepositoryForSplit(),
            clock: () => now,
          );
          await controller.load('tok');
          expect(controller.reloadFailed, isFalse);

          now = DateTime(2026, 8, 19, 10, 0);
          profileRepo.failNext = const ProfileFetchFailure('boom');
          await controller.load('tok');

          expect(controller.error, SplitError.profileFailed);
          expect(controller.reloadFailed, isTrue);
          expect(controller.lastLoadedAt, DateTime(2026, 8, 19, 9, 30));
          expect(controller.balances.single.displayName, 'Bo');

          now = DateTime(2026, 8, 19, 10, 30);
          await controller.load('tok');

          expect(controller.reloadFailed, isFalse);
          expect(controller.lastLoadedAt, DateTime(2026, 8, 19, 10, 30));
        },
      );
    });
  });

  group('SplitController mutations', () {
    test('createExpense reloads on success', () async {
      final repo = FakeSplitRepository()
        ..expenseToReturn = _sampleExpense()
        ..groupToReturn = const SplitGroup(
          id: 'g1',
          name: 'Trip',
          createdByUserId: 'self-1',
          archivedAt: null,
        );
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      await controller.load('tok');
      expect(controller.history, isEmpty);

      // Change what the fake returns *between* the load and the mutation, so
      // the assertion below can only hold if the mutation refetched — the
      // `mutationErrorSeq == 0` / `status == loaded` pair it used to assert
      // was already true before the call.
      repo.expensesToReturn = [_sampleExpense()];
      await controller.createExpense(
        'tok',
        payerUserId: 'self-1',
        amount: 100,
        currency: 'TWD',
        description: 'Lunch',
        day: '2026-08-02',
        split: const EqualSplitInput(['self-1']),
      );

      expect(controller.mutationErrorSeq, 0);
      expect(controller.status, SplitStatus.loaded);
      expect((controller.history.single as SplitHistoryExpense).expense.id, 'e1');
    });

    test('a mutation failure is recorded on mutationError without disturbing loaded data', () async {
      final repo = FakeSplitRepository()
        ..groupsToReturn = const [
          SplitGroup(id: 'g1', name: 'Trip', createdByUserId: 'self-1', archivedAt: null),
        ];
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      await controller.load('tok');
      expect(controller.groups, hasLength(1));

      repo.failNext = const NotFriends();
      await controller.createExpense(
        'tok',
        payerUserId: 'self-1',
        amount: 100,
        currency: 'TWD',
        description: 'Lunch',
        day: '2026-08-02',
        split: const EqualSplitInput(['self-1']),
      );

      expect(controller.mutationErrorSeq, 1);
      expect(controller.mutationError, isA<NotFriends>());
      // The previously loaded groups are left untouched.
      expect(controller.groups, hasLength(1));
    });
  });

  group('SplitController settlements (task 5.1/5.2/5.3)', () {
    test('load also loads settlements alongside balances/groups/expenses', () async {
      final repo = FakeSplitRepository()
        ..settlementsToReturn = [_sampleSettlement()];
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile(id: 'self-1');
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);

      await controller.load('tok');

      expect((controller.history.single as SplitHistorySettlement).settlement.id, 's1');
    });

    test('createSettlement always sends group_id null, even if a caller passed one', () async {
      final repo = FakeSplitRepository()..settlementToReturn = _sampleSettlement();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile(id: 'self-1');
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      await controller.load('tok');

      await controller.createSettlement(
        'tok',
        groupId: 'g-should-be-ignored',
        fromUserId: 'self-1',
        toUserId: 'u2',
        amount: 300,
        currency: 'TWD',
        day: '2026-08-02',
      );

      // `gotCreateSettlementGroupId`, not `gotGroupId`: the follow-up
      // `load` runs an unfiltered `listHistory`, which resets
      // `gotGroupId` to null — so asserting on it would pass whatever the
      // write actually sent (mirrors group_detail_controller_test.dart).
      expect(repo.gotCreateSettlementGroupId, isNull);
      expect(repo.gotFromUserId, 'self-1');
      expect(repo.gotToUserId, 'u2');
    });

    test('createSettlement reloads on success', () async {
      final repo = FakeSplitRepository()..settlementToReturn = _sampleSettlement();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile(id: 'self-1');
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      await controller.load('tok');
      final loadsBefore = repo.getBalancesCalls;

      await controller.createSettlement(
        'tok',
        fromUserId: 'self-1',
        toUserId: 'u2',
        amount: 300,
        currency: 'TWD',
        day: '2026-08-02',
      );

      expect(repo.getBalancesCalls, loadsBefore + 1);
    });

    test('a failed createSettlement is recorded on mutationError, not status', () async {
      final repo = FakeSplitRepository();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile(id: 'self-1');
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      await controller.load('tok');
      repo.failNext = const NotFriends();

      await controller.createSettlement(
        'tok',
        fromUserId: 'self-1',
        toUserId: 'u2',
        amount: 300,
        currency: 'TWD',
        day: '2026-08-02',
      );

      expect(controller.status, SplitStatus.loaded);
      expect(controller.mutationError, isA<NotFriends>());
    });

    test('deleteSettlement calls the repository and reloads', () async {
      final repo = FakeSplitRepository();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile(id: 'self-1');
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      await controller.load('tok');
      final loadsBefore = repo.getBalancesCalls;

      await controller.deleteSettlement('tok', 's1');

      expect(repo.gotSettlementId, 's1');
      expect(repo.deleteSettlementCalls, 1);
      expect(repo.getBalancesCalls, loadsBefore + 1);
    });
  });

  group('SplitController lifecycle', () {
    test('a load that lands after dispose does not throw "used after being disposed"', () async {
      final repo = FakeSplitRepository();
      final profileRepo = FakeProfileRepository()..profileToReturn = testProfile();
      final socialRepo = FakeSocialRepositoryForSplit();
      final controller = _controller(repo, profileRepo, socialRepo);
      controller.addListener(() {});

      // Popping /finance (or signing out) while the tab is still loading is
      // exactly this: the State disposes the controller, the responses land
      // afterwards.
      final inFlight = controller.load('tok');
      controller.dispose();

      await expectLater(inFlight, completes);
    });
  });
}

Settlement _sampleSettlement() => const Settlement(
  createdAt: '2026-08-02T00:00:07.981Z',
  id: 's1',
  groupId: null,
  fromUserId: 'self-1',
  fromDisplayName: 'Self',
  toUserId: 'u2',
  toDisplayName: 'Bo',
  amount: 300,
  currency: 'TWD',
  day: '2026-08-02',
  note: null,
  createdByUserId: 'self-1',
);

SplitExpense _sampleExpense({String id = 'e1'}) => SplitExpense(
  id: id,
  groupId: 'g1',
  payerUserId: 'self-1',
  payerDisplayName: 'Self',
  createdByUserId: 'self-1',
  amount: 100,
  currency: 'TWD',
  description: 'Lunch',
  day: '2026-08-02',
  splitMode: 'equal',
  shares: const [],
  createdAt: '2026-08-02T00:00:00.000Z',
  updatedAt: '2026-08-02T00:00:00.000Z',
);
