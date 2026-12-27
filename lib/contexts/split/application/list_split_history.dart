import '../domain/split_history.dart';
import '../domain/split_repository.dart';

class ListSplitHistory {
  final SplitRepository _repository;

  ListSplitHistory(this._repository);

  Future<SplitHistoryPage> call(String idToken, {String? groupId, int limit = 20, required String cursor}) =>
      _repository.listHistory(idToken, groupId: groupId, limit: limit, cursor: cursor);
}
