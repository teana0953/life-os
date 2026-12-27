import 'balance.dart';
import 'split_history.dart';

class SplitOverview {
  final List<Balance> personalBalances;
  final List<Balance> groupBalances;
  final SplitHistoryPage history;

  const SplitOverview({required this.personalBalances, required this.groupBalances, required this.history});
}
