import 'package:flutter/material.dart';

import '../core/api_json.dart' show dateKey;
import '../core/schedule.dart';
import 'icons.dart';
import 'tokens.dart';
import 'widgets.dart' show labelKey;

/// A month as a grid, Monday first ("M T W T F S S"), one cell per day from
/// [cellBuilder]; days of other months are blank.
class MonthGrid extends StatelessWidget {
  const MonthGrid({super.key, required this.month, required this.cellBuilder, this.rowHeight = 46});

  /// Any day of the month to show.
  final DateTime month;
  final Widget Function(DateTime day) cellBuilder;
  final double rowHeight;

  @override
  Widget build(BuildContext context) {
    final first = monthOf(month);
    final days = DateTime(first.year, first.month + 1, 0).day;
    final offset = first.weekday - 1;
    final rows = ((offset + days) / 7).ceil();
    return Column(
      children: [
        Row(
          children: [
            for (final d in const ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
              Expanded(
                child: Center(child: Text(d, style: AppText.body(12, weight: FontWeight.w600, color: AppColors.muted))),
              ),
          ],
        ),
        const SizedBox(height: 6),
        for (var r = 0; r < rows; r++)
          SizedBox(
            height: rowHeight,
            child: Row(
              children: [
                for (var c = 0; c < 7; c++)
                  Expanded(
                    child: Builder(builder: (context) {
                      final n = r * 7 + c - offset + 1;
                      if (n < 1 || n > days) return const SizedBox.shrink();
                      return Center(child: cellBuilder(DateTime(first.year, first.month, n)));
                    }),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// "‹ December 2026 ›" with previous and next arrows; an arrow is greyed
/// when its callback is null.
class MonthSwitcher extends StatelessWidget {
  const MonthSwitcher({super.key, required this.month, this.onPrevious, this.onNext, this.keyPrefix = 'schedule'});

  final DateTime month;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  /// Keys: `{prefix}.prevMonth`, `{prefix}.month`, `{prefix}.nextMonth`.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    Widget arrow(String key, String label, bool back, VoidCallback? onTap) => Semantics(
          button: true,
          enabled: onTap != null,
          label: label,
          excludeSemantics: true,
          child: InkResponse(
            // Schedule's arrows also answer to their label keys (previous_month, next_month).
            key: keyPrefix == 'schedule' ? labelKey(label) : Key('$keyPrefix.$key'),
            onTap: onTap,
            radius: 22,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: AppIcon(back ? AppIcons.back : AppIcons.chevronRight, size: 20, color: onTap == null ? AppColors.line : AppColors.ink),
              ),
            ),
          ),
        );
    return Row(
      children: [
        arrow('prevMonth', 'Previous month', true, onPrevious),
        Expanded(
          child: Text(
            formatMonth(month),
            key: Key('$keyPrefix.month'),
            textAlign: TextAlign.center,
            style: AppText.body(16, weight: FontWeight.w600),
          ),
        ),
        arrow('nextMonth', 'Next month', false, onNext),
      ],
    );
  }
}

/// A bottom sheet with a month calendar. Each day has the key
/// `date.YYYY-MM-DD`; tapping a day that [selectable] allows (default: any
/// from [first] to [last]) picks it and closes the sheet. Returns the date,
/// or null when dismissed.
Future<DateTime?> showCalendarPicker(
  BuildContext context, {
  required String title,
  required DateTime first,
  required DateTime last,
  DateTime? initial,
  bool Function(DateTime day)? selectable,
}) {
  return showModalBottomSheet<DateTime>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    builder: (context) => _CalendarSheet(
      title: title,
      first: dateOnly(first),
      last: dateOnly(last),
      initial: initial == null ? null : dateOnly(initial),
      selectable: selectable,
    ),
  );
}

class _CalendarSheet extends StatefulWidget {
  const _CalendarSheet({required this.title, required this.first, required this.last, this.initial, this.selectable});

  final String title;
  final DateTime first;
  final DateTime last;
  final DateTime? initial;
  final bool Function(DateTime day)? selectable;

  @override
  State<_CalendarSheet> createState() => _CalendarSheetState();
}

class _CalendarSheetState extends State<_CalendarSheet> {
  late DateTime _month = monthOf(widget.initial ?? widget.first);

  bool _allowed(DateTime d) =>
      !d.isBefore(widget.first) && !d.isAfter(widget.last) && (widget.selectable?.call(d) ?? true);

  @override
  Widget build(BuildContext context) {
    final canBack = monthOf(widget.first).isBefore(_month);
    final canOn = _month.isBefore(monthOf(widget.last));
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(widget.title, style: AppText.display(20)),
            ),
            const SizedBox(height: 8),
            MonthSwitcher(
              month: _month,
              keyPrefix: 'date',
              onPrevious: canBack ? () => setState(() => _month = monthOf(_month, -1)) : null,
              onNext: canOn ? () => setState(() => _month = monthOf(_month, 1)) : null,
            ),
            const SizedBox(height: 8),
            MonthGrid(month: _month, cellBuilder: _cell),
          ],
        ),
      ),
    );
  }

  Widget _cell(DateTime d) {
    final ok = _allowed(d);
    final selected = widget.initial != null && sameDay(d, widget.initial!);
    return Semantics(
      button: ok,
      enabled: ok,
      selected: selected,
      label: formatDate(d),
      excludeSemantics: true,
      child: InkResponse(
        key: Key('date.${dateKey(d)}'),
        onTap: ok ? () => Navigator.of(context).pop(d) : null,
        radius: 22,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? AppColors.green : null,
            shape: BoxShape.circle,
          ),
          child: Text(
            '${d.day}',
            style: AppText.body(15,
                weight: ok ? FontWeight.w600 : FontWeight.w400,
                color: selected ? Colors.white : (ok ? AppColors.ink : AppColors.line)),
          ),
        ),
      ),
    );
  }
}
