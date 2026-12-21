import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'theme_manager.dart';

class _Msg {
  final String text;
  final bool mine;
  _Msg(this.text, this.mine);
}

/// Chat screen for the AI wellness assistant.
class AiAssistantScreen extends StatefulWidget {
  final String userName;

  /// Short plain-text summary of today's usage, used as context for the AI.
  final String usageContext;

  const AiAssistantScreen({super.key, required this.userName, required this.usageContext});

  @override
  State<AiAssistantScreen> createState() => _AiAssistantScreenState();
}

class _AiAssistantScreenState extends State<AiAssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final List<_Msg> _msgs;
  bool _busy = false;

  bool _isDark() => Theme.of(context).brightness == Brightness.dark;
  Color get _bg => _isDark() ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _card => _isDark() ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _cyan => _isDark() ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _text => _isDark() ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _text2 => _isDark() ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _border => _isDark() ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  static const _suggestions = [
    "How was my screen time today?",
    "Which app am I using the most?",
    "How can I reduce my screen time?",
    "Tips to focus better",
    "How can I sleep better?",
    "Why should I avoid my phone at night?",
    "How do I stop checking my phone so often?",
    "How do app timers help me?",
    "What is a good daily screen time?",
    "How can I take better breaks?",
  ];

  static const int _maxTyped = 5;
  int _typedToday = 0;

  String get _typedKey {
    final n = DateTime.now();
    return 'ai_typed_${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }

  int get _typedLeft => (_maxTyped - _typedToday).clamp(0, _maxTyped);

  Future<void> _loadTyped() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _typedToday = p.getInt(_typedKey) ?? 0);
  }

  @override
  void initState() {
    super.initState();
    final first = widget.userName.trim().split(' ').first;
    _msgs = [_Msg("Hi $first. Pick a question from the list, or type your own. You can type up to $_maxTyped questions a day.", false)];
    _loadTyped();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent + 80,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send([String? preset]) async {
    final q = (preset ?? _input.text).trim();
    if (q.isEmpty || _busy) return;
    if (preset == null) {
      if (_typedLeft == 0) return;
      final p = await SharedPreferences.getInstance();
      _typedToday += 1;
      await p.setInt(_typedKey, _typedToday);
    }
    _input.clear();
    setState(() {
      _msgs.add(_Msg(q, true));
      _busy = true;
    });
    _toEnd();

    final history = _msgs
        .skip(1)
        .toList()
        .reversed
        .take(6)
        .toList()
        .reversed
        .map((m) => "${m.mine ? 'User' : 'Assistant'}: ${m.text}")
        .join("\n");

    final prompt = '''
You are a friendly digital wellbeing assistant inside the ScreeBit app.
Answer in 2 to 4 short sentences of plain text. No markdown, bullet points, asterisks or emojis.
Only give general digital wellbeing advice. Do not give medical advice.

User's usage today: ${widget.usageContext}

Conversation:
$history
Assistant:''';

    String reply;
    try {
      reply = (await AiService.generate(prompt, maxTokens: 300)).trim();
    } catch (_) {
      reply = "I couldn't reach the assistant. Check your connection and try again.";
    }
    if (!mounted) return;
    setState(() {
      _msgs.add(_Msg(reply, false));
      _busy = false;
    });
    _toEnd();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        iconTheme: IconThemeData(color: _text),
        title: Text("AI assistant", style: TextStyle(color: _text, fontSize: 18, fontWeight: FontWeight.w600)),
      ),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.all(16),
              children: [
                for (final m in _msgs)
                  Align(
                    alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: m.mine ? _cyan : _card,
                        borderRadius: BorderRadius.circular(16),
                        border: m.mine ? null : Border.all(color: _border),
                      ),
                      child: Text(m.text,
                          style: TextStyle(color: m.mine ? _bg : _text, fontSize: 14, height: 1.4)),
                    ),
                  ),
                if (_busy)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: _cyan)),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: _card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _cyan.withOpacity(0.4)),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: null,
                  isExpanded: true,
                  dropdownColor: _card,
                  borderRadius: BorderRadius.circular(14),
                  menuMaxHeight: 320,
                  icon: Icon(Icons.keyboard_arrow_up_rounded, color: _cyan),
                  hint: Row(children: [
                    Icon(Icons.help_outline_rounded, color: _cyan, size: 18),
                    const SizedBox(width: 10),
                    Text("Pick a question to ask", style: TextStyle(color: _cyan, fontSize: 13, fontWeight: FontWeight.w500)),
                  ]),
                  items: [
                    for (final q in _suggestions)
                      DropdownMenuItem(
                        value: q,
                        child: Text(q, style: TextStyle(color: _text, fontSize: 13), overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _busy ? null : (q) {
                    if (q != null) _send(q);
                  },
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _typedLeft == 0
                    ? "You've used all $_maxTyped typed questions today. Pick one from the list, or come back tomorrow."
                    : "$_typedLeft of $_maxTyped typed questions left today",
                style: TextStyle(color: _typedLeft == 0 ? Colors.orangeAccent : _text2, fontSize: 11),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  enabled: _typedLeft > 0,
                  maxLength: 200,
                  style: TextStyle(color: _text),
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: InputDecoration(
                    counterText: "",
                    hintText: _typedLeft > 0 ? "Type your own question" : "Typing limit reached",
                    hintStyle: TextStyle(color: _text2),
                    filled: true,
                    fillColor: _card,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide(color: _border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide(color: _border)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide(color: _cyan, width: 2)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: (_busy || _typedLeft == 0) ? null : () => _send(),
                style: IconButton.styleFrom(backgroundColor: _cyan, foregroundColor: _bg),
                icon: const Icon(Icons.send_rounded),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
