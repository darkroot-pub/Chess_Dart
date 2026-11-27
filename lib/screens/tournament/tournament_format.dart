import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../services/tournament_service/tournament_service.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Fri 27 Nov, 18:30" in the device's local time.
String fmtWhen(DateTime? d) {
  if (d == null) return 'TBA';
  final l = d.toLocal();
  return '${_days[l.weekday - 1]} ${l.day} ${_months[l.month - 1]}, ${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

String statusLabel(Tournament t) {
  if (t.cancelled) return 'Cancelled';
  if (t.finished) return 'Finished';
  if (t.running) return 'Round ${t.currentRound}/${t.rounds}';
  return t.full ? 'Full' : 'Open';
}

Color statusColor(Tournament t) {
  if (t.cancelled) return C.error;
  if (t.finished) return C.text2;
  if (t.running) return C.warning;
  return t.full ? C.text2 : C.success;
}

IconData formatIcon(TFormat f) => switch (f) {
      TFormat.swiss => Icons.view_list_rounded,
      TFormat.roundRobin => Icons.grid_view_rounded,
      TFormat.knockout => Icons.account_tree_rounded,
    };

class StatusChip extends StatelessWidget {
  final String text;
  final Color color;
  const StatusChip(this.text, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: color.withAlpha(28), borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 11.5)),
      );
}
