import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/constants/constants.dart';
import '../../core/theme/app_theme.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../services/tournament_service/tournament_service.dart';
import '../../widgets/cards/common.dart';
import '../../widgets/cards/ui_kit.dart';
import 'tournament_format.dart';

/// Form for hosting a tournament. Pops with the new tournament's id.
class CreateTournamentScreen extends StatefulWidget {
  const CreateTournamentScreen({super.key});
  @override
  State<CreateTournamentScreen> createState() => _CreateTournamentScreenState();
}

class _CreateTournamentScreenState extends State<CreateTournamentScreen> {
  final _name = TextEditingController(), _desc = TextEditingController();
  TFormat format = TFormat.swiss;
  int tc = 4; // index into kTimeControls (5 min)
  int rounds = 5, maxPlayers = 16;
  bool isPublic = true, busy = false;
  late DateTime startsAt = DateTime.now().add(const Duration(hours: 1));
  String? error;

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _pickWhen() async {
    final d = await showDatePicker(context: context, initialDate: startsAt, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 365)));
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(startsAt));
    if (t == null) return;
    setState(() => startsAt = DateTime(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.length < 3) {
      setState(() => error = 'Give your tournament a name (3-40 characters).');
      return;
    }
    setState(() { busy = true; error = null; });
    try {
      final id = await TournamentService.instance.create(
        name: name,
        description: _desc.text.trim(),
        format: format,
        minutes: kTimeControls[tc].minutes,
        incSec: kTimeControls[tc].inc,
        rounds: rounds,
        maxPlayers: maxPlayers,
        startsAt: startsAt,
        isPublic: isPublic,
      );
      if (mounted) Navigator.of(context).pop(id);
    } catch (e) {
      FirebaseService.instance.lastActionError = '$e';
      if (mounted) setState(() { busy = false; error = FirebaseService.friendly(e); });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Host a tournament')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            TextField(controller: _name, maxLength: 40, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder())),
            const SizedBox(height: 6),
            TextField(controller: _desc, maxLength: 200, maxLines: 2, decoration: const InputDecoration(labelText: 'Description (optional)', border: OutlineInputBorder())),
            const SectionTitle('Format'),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final f in TFormat.values) ChoicePill(f.label, format == f, () => setState(() => format = f), icon: formatIcon(f)),
            ]),
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(format.blurb, style: const TextStyle(color: C.text2, fontSize: 13))),
            const SectionTitle('Time control'),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (int i = 0; i < kTimeControls.length - 1; i++) ChoicePill(kTimeControls[i].label, tc == i, () => setState(() => tc = i)),
            ]),
            if (format == TFormat.swiss) ...[
              const SectionTitle('Rounds'),
              Row(children: [
                IconButton.filledTonal(onPressed: rounds > 1 ? () => setState(() => rounds--) : null, icon: const Icon(Icons.remove)),
                Padding(padding: const EdgeInsets.symmetric(horizontal: 18), child: Text('$rounds', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900))),
                IconButton.filledTonal(onPressed: rounds < 9 ? () => setState(() => rounds++) : null, icon: const Icon(Icons.add)),
                const SizedBox(width: 10),
                const Expanded(child: Text('Capped to players - 1 when the tournament starts.', style: TextStyle(color: C.text2, fontSize: 12.5))),
              ]),
            ],
            const SectionTitle('Maximum players'),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final n in const [4, 8, 16, 32, 64]) ChoicePill('$n', maxPlayers == n, () => setState(() => maxPlayers = n)),
            ]),
            const SectionTitle('Start time'),
            AppCard(onTap: _pickWhen, child: Row(children: [const IconBubble(Icons.schedule), const SizedBox(width: 12), Expanded(child: Text(fmtWhen(startsAt), style: const TextStyle(fontWeight: FontWeight.w700))), const Icon(Icons.edit_calendar_outlined, color: C.text2)])),
            const Text('You start the tournament yourself when everybody is ready; this is what players see.', style: TextStyle(color: C.text2, fontSize: 12.5)),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Public', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(isPublic ? 'Listed for everyone' : 'Hidden. Share the tournament code with players'),
              value: isPublic,
              onChanged: (v) => setState(() => isPublic = v),
            ),
            if (error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(error!, style: const TextStyle(color: C.error))),
            if (error != null)
              Align(alignment: Alignment.centerLeft, child: TextButton(
                onPressed: () async {
                  final r = await FirebaseService.instance.diagnose();
                  if (!mounted) return;
                  showDialog<void>(context: context, builder: (c) => AlertDialog(
                    title: const Text('Diagnostics'),
                    content: SingleChildScrollView(child: SelectableText(r, style: const TextStyle(fontSize: 12, fontFamily: 'monospace'))),
                    actions: [
                      TextButton(onPressed: () { Clipboard.setData(ClipboardData(text: r)); Navigator.pop(c); }, child: const Text('Copy')),
                      TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
                    ],
                  ));
                },
                child: const Text('Diagnose'),
              )),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: busy ? null : _create,
              icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5)) : const Icon(Icons.emoji_events),
              label: Text(busy ? 'Creating…' : 'Create tournament'),
            ),
            const SizedBox(height: 8),
            const Text('Tournament games are casual: they do not change anybody\'s rating.', style: TextStyle(color: C.text2, fontSize: 12.5)),
          ]),
        ),
      );
}
