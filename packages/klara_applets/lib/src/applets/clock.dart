import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:klara_ui/klara_ui.dart';

import '../applet.dart';
import '../panel.dart';
import '../services/time.dart';

/// Date and time in the Pane, a calendar below.
class ClockApplet extends AppletBase {
  ClockApplet(this.time, {String? systemLocale})
      : _system = systemLocale ?? Platform.environment['LC_ALL'] ?? Platform.environment['LC_TIME'] ?? Platform.environment['LANG'] ?? '',
        super([time]) {
    initializeDateFormatting();
  }

  final TimeService time;
  final String _system;

  /// First day of the month on show, and the day picked in it.
  DateTime? _month, _picked;

  @override
  String get id => 'clock';
  @override
  String get name => 'Date & Time';
  @override
  String? get settingsPage => 'datetime';
  @override
  double get panelWidth => 276;

  // ── choices ──────────────────────────────────────────────────────────────

  /// Languages offered for dates; '' is the system's.
  static const languages = {
    '': 'System', 'bg': 'Български', 'cs': 'Čeština', 'da': 'Dansk', 'de': 'Deutsch', 'el': 'Ελληνικά', 'en_GB': 'English (UK)', 'en_US': 'English (US)', 'es': 'Español', 'fi': 'Suomi', 'fr': 'Français',
    'hr': 'Hrvatski', 'hu': 'Magyar', 'it': 'Italiano', 'ja': '日本語', 'mk': 'Македонски', 'nb': 'Norsk', 'nl': 'Nederlands', 'pl': 'Polski', 'pt': 'Português', 'ro': 'Română',
    'ru': 'Русский', 'sk': 'Slovenčina', 'sl': 'Slovenščina', 'sr': 'Српски', 'sv': 'Svenska', 'tr': 'Türkçe', 'uk': 'Українська', 'zh': '中文', //
  };

  String get language => pref('language', '');
  set language(String v) => setPref('language', v);

  String get locale {
    final want = language.isNotEmpty ? language : _system.split('.').first.split('@').first;
    return Intl.verifiedLocale(want.isEmpty ? 'en_US' : want, DateFormat.localeExists, onFailure: (_) => 'en_US') ?? 'en_US';
  }

  bool get use24h => pref('use_24h', !(DateFormat.jm(locale).pattern ?? '').contains('a'));
  set use24h(bool v) => setPref('use_24h', v);
  bool get showAmPm => pref('am_pm', true);
  set showAmPm(bool v) => setPref('am_pm', v);
  bool get showSeconds => pref('seconds', false);
  set showSeconds(bool v) => setPref('seconds', v);
  bool get showDate => pref('date', true);
  set showDate(bool v) => setPref('date', v);
  bool get showWeekday => pref('weekday', true);
  set showWeekday(bool v) => setPref('weekday', v);
  bool get weekNumbers => pref('week_numbers', false);
  set weekNumbers(bool v) => setPref('week_numbers', v);

  /// 1 Monday … 7 Sunday; 0 is what the language has.
  int get firstDayChoice => pref('first_day', 0);
  set firstDayChoice(int v) => setPref('first_day', v);
  int get firstDay => firstDayChoice != 0 ? firstDayChoice : DateFormat(null, locale).dateSymbols.FIRSTDAYOFWEEK + 1;

  @override
  void onAttached() => _tick();
  @override
  void changed() {
    _tick();
    super.changed();
  }

  void _tick() => time.seconds = showSeconds || isOpen;

  // ── text ─────────────────────────────────────────────────────────────────

  String timeText(DateTime t, {bool? seconds}) {
    final s = seconds ?? showSeconds ? ':ss' : '';
    return DateFormat(use24h ? 'HH:mm$s' : 'h:mm$s${showAmPm ? ' a' : ''}', locale).format(t);
  }

  String dateText(DateTime t) {
    var d = DateFormat.MMMd(locale).format(t);
    if (!d.contains(RegExp(r'\p{L}', unicode: true))) d = DateFormat.MMMMd(locale).format(t); // "18.12"
    return d;
  }

  String barText(DateTime t) => [
        if (showWeekday) DateFormat.E(locale).format(t),
        if (showDate) dateText(t),
        timeText(t),
      ].join('  ').replaceFirst(showWeekday && showDate ? '  ' : '\u0000', ' ');

  // ── widgets ──────────────────────────────────────────────────────────────

  @override
  void onOpened() {
    super.onOpened();
    final n = time.now;
    _month = DateTime(n.year, n.month);
    _picked = null;
    _tick();
  }

  @override
  void onClosed() {
    super.onClosed();
    _tick();
  }

  @override
  Widget buildIcon(BuildContext context, AppletStyle style) =>
      Text(barText(time.now), style: style.text.copyWith(fontFeatures: const [FontFeature.tabularFigures()]));

  void _go(int months) {
    _month = months == 0 ? DateTime(time.now.year, time.now.month) : DateTime(_month!.year, _month!.month + months);
    _picked = null;
    changed();
  }

  @override
  Widget buildContent(BuildContext context, VoidCallback close) {
    final c = PanelColors.of(context);
    final now = time.now;
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 0, 9, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(timeText(now, seconds: true), style: c.style(size: 30, weight: FontWeight.w300).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        Text(DateFormat.yMMMMEEEEd(locale).format(_picked ?? now), style: c.style(size: 12.5, color: c.muted)),
        if (time.zone.isNotEmpty) Text(time.zone.replaceAll('_', ' '), style: c.style(size: 11, color: c.muted)),
        const SizedBox(height: 10),
        MonthView(
          month: _month ?? DateTime(now.year, now.month),
          today: now,
          picked: _picked,
          firstDay: firstDay,
          weekNumbers: weekNumbers,
          locale: locale,
          onPick: (d) {
            _picked = d;
            changed();
          },
          onGo: _go,
        ),
      ]),
    );
  }
}

/// A month; the wheel turns the pages.
class MonthView extends StatelessWidget {
  const MonthView({super.key, required this.month, required this.today, this.picked, required this.firstDay, this.weekNumbers = false, required this.locale, required this.onPick, required this.onGo});

  final DateTime month, today;
  final DateTime? picked;
  final int firstDay;
  final bool weekNumbers;
  final String locale;
  final ValueChanged<DateTime> onPick;

  /// Months to go; 0 = today.
  final ValueChanged<int> onGo;

  /// ISO 8601: the week belongs to the year its Thursday is in.
  static int weekOf(DateTime d) {
    final thursday = DateTime.utc(d.year, d.month, d.day + 4 - d.weekday);
    return 1 + thursday.difference(DateTime.utc(thursday.year)).inDays ~/ 7;
  }

  static bool _same(DateTime a, DateTime? b) => b != null && a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    final c = PanelColors.of(context);
    final first = DateTime(month.year, month.month, 1 - (month.weekday - firstDay) % 7);
    final names = DateFormat(null, locale).dateSymbols.STANDALONENARROWWEEKDAYS; // from Sunday
    Widget arrow(String s, int by) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onGo(by),
          child: SizedBox(width: 24, height: 24, child: Center(child: Text(s, style: c.style(size: 17, color: c.muted)))),
        );
    Widget cell(String s, {TextStyle? style, Color? fill, VoidCallback? onTap}) => Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Center(
              child: Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: fill),
                child: Text(s, style: style ?? c.style(size: 12.5)),
              ),
            ),
          ),
        );
    final small = c.style(size: 10.5, weight: FontWeight.w600, color: c.muted);
    return Column(children: [
      Row(children: [
        Expanded(child: Text(toBeginningOfSentenceCase(DateFormat.yMMMM(locale).format(month)), style: c.style(weight: FontWeight.w700))),
        arrow('‹', -1),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onGo(0),
          child: SizedBox(width: 18, height: 24, child: Center(child: Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: c.muted)))),
        ),
        arrow('›', 1),
      ]),
      Row(children: [
        if (weekNumbers) cell('', style: small),
        for (var i = 0; i < 7; i++) cell(names[(firstDay + i) % 7], style: small),
      ]),
      for (var w = 0; w < 6; w++)
        Row(children: [
          if (weekNumbers) cell('${weekOf(DateTime(first.year, first.month, first.day + w * 7 + (4 - firstDay) % 7))}', style: small),
          for (var i = 0; i < 7; i++)
            () {
              final d = DateTime(first.year, first.month, first.day + w * 7 + i);
              final isToday = _same(d, today), isPicked = _same(d, picked);
              return cell(
                '${d.day}',
                fill: isToday ? KlaraTokens.accent : (isPicked ? c.fill : null),
                style: c.style(size: 12.5, weight: isToday ? FontWeight.w700 : FontWeight.w400, color: isToday ? const Color(0xFFFFFFFF) : (d.month == month.month ? null : c.text.withValues(alpha: 0.3))),
                onTap: () => onPick(d),
              );
            }(),
        ]),
    ]);
  }
}
