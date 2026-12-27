import '../domain/split_overview.dart';
import '../domain/split_repository.dart';

class GetSplitOverview {
  final SplitRepository _repository;

  GetSplitOverview(this._repository);

  Future<SplitOverview> call(String idToken, {String? groupId}) =>
      _repository.getSplitOverview(idToken, groupId: groupId);
}
