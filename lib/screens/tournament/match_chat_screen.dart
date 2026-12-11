import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../core/theme/app_theme.dart';
import '../../services/multiplayer_service/firebase_service.dart';
import '../../widgets/cards/common.dart';

/// One chat message in a tournament or match.
class ChatMessage {
  final String id, senderId, senderName, text;
  final bool spectator; // sender is not a participant in this tournament
  final DateTime? createdAt;
  const ChatMessage({required this.id, required this.senderId, required this.senderName, required this.text, required this.spectator, this.createdAt});

  static ChatMessage fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data() ?? {};
    return ChatMessage(
      id: d.id,
      senderId: '${m['senderId'] ?? ''}',
      senderName: '${m['senderName'] ?? 'Player'}',
      text: '${m['text'] ?? ''}',
      spectator: m['spectator'] == true,
      createdAt: m['createdAt'] is Timestamp ? (m['createdAt'] as Timestamp).toDate() : null,
    );
  }
}

/// Reusable chat for any tournament/match sub-collection. Signed-in
/// participants and viewers alike can post; sender names are taken from the
/// signed-in Firebase profile server-side here (not entered per message), and
/// messages are marked *participant* vs *viewer*.
///
/// Firestore layout: [collectionPath]/chat/{msgId} with fields
/// senderId, senderName, text, spectator, createdAt.
class ChatPanel extends StatefulWidget {
  /// Firestore document path of the tournament (or match).
  final String collectionPath;

  /// Whether the current user takes part in this match/tournament
  /// (participants chat is the same room; this only tags sent messages).
  final bool isParticipant;
  const ChatPanel({super.key, required this.collectionPath, this.isParticipant = false});

  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  final _c = TextEditingController();
  final _scroll = ScrollController();
  final _fb = FirebaseService.instance;
  bool _sending = false;
  String _error = '';

  String get _uid => _fb.uid ?? '';
  String get _name {
    final u = _fb.user;
    return (u?.displayName ?? u?.email?.split('@').first ?? 'Player').trim().isEmpty ? 'Player' : (u?.displayName ?? u?.email?.split('@').first ?? 'Player');
  }

  CollectionReference<Map<String, dynamic>> get _chat => FirebaseFirestore.instance.collection('${widget.collectionPath}/chat');

  Future<void> _send() async {
    final text = _c.text.trim();
    if (text.isEmpty || _sending) return;
    if (_uid.isEmpty) {
      setState(() => _error = 'Sign in to chat.');
      return;
    }
    if (text.length > 500) {
      setState(() => _error = 'Keep messages under 500 characters.');
      return;
    }
    setState(() { _sending = true; _error = ''; });
    try {
      await _chat.add({
        'senderId': _uid,
        'senderName': _name.substring(0, _name.length > 30 ? 30 : _name.length),
        'text': text,
        'spectator': !widget.isParticipant,
        'createdAt': FieldValue.serverTimestamp(),
      });
      _c.clear();
      // Scroll to newest once it renders.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      });
    } on FirebaseException catch (e) {
      setState(() => _error = e.code == 'permission-denied' ? 'Chat unavailable (check rules / sign-in).' : FirebaseService.friendly(e));
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = _uid.isNotEmpty;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: cardDeco(radius: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.chat_bubble_outline, color: C.primary, size: 18),
          const SizedBox(width: 8),
          const Expanded(child: Text('Chat', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: C.softBlue, borderRadius: BorderRadius.circular(10)),
            child: Text(widget.isParticipant ? 'Participant' : 'Viewer', style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: C.primary)),
          ),
        ]),
        const SizedBox(height: 8),
        SizedBox(
          height: 280,
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _chat.orderBy('createdAt').limit(200).snapshots(),
            builder: (_, snap) {
              if (snap.hasError) {
                return Center(child: Text('Chat unavailable.', style: const TextStyle(color: C.text2, fontSize: 12.5)));
              }
              if (!snap.hasData) return const Center(child: CircularProgressIndicator());
              final docs = snap.data!.docs;
              if (docs.isEmpty) {
                return Center(child: Text('No messages yet. Say hello!', style: const TextStyle(color: C.text2, fontSize: 12.5)));
              }
              final msgs = docs.map(ChatMessage.fromDoc).toList();
              return ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: msgs.length,
                itemBuilder: (_, i) {
                  final m = msgs[i];
                  final mine = m.senderId == _uid;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
                      Row(mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start, children: [
                        Text(m.senderName, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: C.primary)),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: (m.spectator ? C.text2 : C.success).withAlpha(30),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(m.spectator ? 'viewer' : 'participant', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: m.spectator ? C.text2 : C.success)),
                        ),
                      ]),
                      const SizedBox(height: 2),
                      Container(
                        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: mine ? C.primary : C.softBlue,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(m.text, style: TextStyle(color: mine ? Colors.white : C.text, fontSize: 13.5, height: 1.25)),
                      ),
                    ]),
                  );
                },
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _c,
              enabled: signedIn,
              maxLength: 500,
              minLines: 1,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: signedIn ? 'Message…' : 'Sign in to chat',
                counterText: '',
                isDense: true,
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: !signedIn || _sending ? null : _send,
            icon: _sending ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_rounded),
          ),
        ]),
        if (_error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_error, style: const TextStyle(color: C.error, fontSize: 12))),
      ]),
    );
  }
}

/// Full-page chat for one match or tournament.
class MatchChatScreen extends StatelessWidget {
  final String title;
  final String collectionPath;
  final bool isParticipant;
  const MatchChatScreen({super.key, required this.title, required this.collectionPath, this.isParticipant = false});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: ChatPanel(collectionPath: collectionPath, isParticipant: isParticipant))),
      );
}
