import 'package:flutter/material.dart';

import 'focus_tab.dart';
import 'routine_view.dart';
import 'theme_manager.dart';

/// The Focus tab: switches between the timer with goals and the AI routine.
class FocusScreen extends StatefulWidget {
  final String usageContext;

  const FocusScreen({super.key, this.usageContext = ""});

  @override
  State<FocusScreen> createState() => _FocusScreenState();
}

class _FocusScreenState extends State<FocusScreen> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final cyan = dark ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
    final muted = dark ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
    final border = dark ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

    Widget tab(int i, String label) => Expanded(
          child: GestureDetector(
            onTap: () {
              FocusScope.of(context).unfocus();
              setState(() => _page = i);
            },
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: _page == i ? cyan.withOpacity(0.15) : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _page == i ? cyan : border),
              ),
              child: Text(label,
                  style: TextStyle(color: _page == i ? cyan : muted, fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          ),
        );

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Row(children: [tab(0, "Timer and goals"), const SizedBox(width: 8), tab(1, "My routine")]),
      ),
      // IndexedStack keeps a running timer alive while the routine is shown.
      Expanded(
        child: IndexedStack(index: _page, children: [
          const FocusTab(),
          RoutineView(usageContext: widget.usageContext),
        ]),
      ),
    ]);
  }
}
