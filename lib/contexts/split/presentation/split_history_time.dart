import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../../shared/date/day_format.dart';

String splitHistoryTime(BuildContext context, String day, String createdAt) {
  final date = mediumDateLabelOrDash(context, day);
  final local = parseInstant(createdAt)?.toLocal();
  if (local == null) return date;
  return '$date ${DateFormat('HH:mm:ss').format(local)}';
}
