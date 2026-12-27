import 'settlement.dart';
import 'split_expense.dart';

sealed class SplitHistoryEntry {
  const SplitHistoryEntry();
}

final class SplitHistoryExpense extends SplitHistoryEntry {
  final SplitExpense expense;

  const SplitHistoryExpense(this.expense);
}

final class SplitHistorySettlement extends SplitHistoryEntry {
  final Settlement settlement;

  const SplitHistorySettlement(this.settlement);
}

class SplitHistoryPage {
  final List<SplitHistoryEntry> entries;
  final String? nextCursor;

  const SplitHistoryPage({required this.entries, required this.nextCursor});
}
