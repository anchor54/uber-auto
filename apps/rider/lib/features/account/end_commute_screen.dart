import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../schedule/pause_screen.dart';
import '../schedule/r3_copy.dart';

/// R5.3 End your commute: "Choose your last ride. {driver} is told right
/// away.", the last-ride picker (every ride more than 1 hour away, and "End
/// now (no more rides)"), "Rides after that: None, nothing owed", the
/// optional reason, "Only away for a while? Pause instead", and the orange
/// "End after {date}" (or "End now") with a confirmation, and "Keep my
/// commute" (leave without ending).
///
/// Pops with the [EndResult] once ended, or null.
///
/// Keys: `end.line`, `end.choice.{rideId}` and `end.choice.now` (the
/// last-ride choices, all built; their text is the ride's label, e.g.
/// "Fri 27 Nov, 18:30"), `end.after`, `end.cancelCount`, `end.reason.{code}`,
/// `end.pauseInstead`, `end.submit` (also its label key, e.g.
/// `end_after_fri_27_nov` / `end_now`), `end.keep`; the confirmation's
/// `endConfirm.end` and `endConfirm.cancel`.
class EndCommuteScreen extends StatefulWidget {
  const EndCommuteScreen({super.key, required this.series});

  final Series series;

  @override
  State<EndCommuteScreen> createState() => _EndCommuteScreenState();
}

class _EndCommuteScreenState extends State<EndCommuteScreen> {
  Future<EndPreview>? _preview;

  /// The chosen last ride; null with [_endNow] false: the first choice.
  String? _pickedId;
  bool _endNow = false;
  String? _reason;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_preview == null) _load();
  }

  void _load() {
    _preview = AppScope.of(context).api.endPreview(widget.series.id);
  }

  /// The choice in effect: null means "End now".
  EndChoice? _choice(EndPreview p) {
    if (_endNow || p.lastRideChoices.isEmpty) return null;
    return p.lastRideChoices.where((c) => c.rideId == _pickedId).firstOrNull ?? p.lastRideChoices.first;
  }

  void _pauseInstead(EndPreview p) {
    Navigator.of(context).pushReplacement(MaterialPageRoute<bool>(builder: (_) => PauseScreen(series: p.series)));
  }

  String _who(EndPreview p) => p.driverName.startsWith('Your ') ? p.driverName.toLowerCase() : p.driverName;

  Future<void> _submit(EndPreview p) async {
    final choice = _choice(p);
    final who = _who(p);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('End your commute?'),
        content: Text(choice == null
            ? 'Every ride from now on is cancelled and $who ${who == 'your drivers' ? 'are' : 'is'} told right away.'
            : 'Your last ride is ${choice.ride.label}. Every ride after it is cancelled and $who '
                '${who == 'your drivers' ? 'are' : 'is'} told right away.'),
        actions: [
          TextButton(key: const Key('endConfirm.cancel'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Not now')),
          TextButton(key: const Key('endConfirm.end'), onPressed: () => Navigator.of(context).pop(true), child: const Text('End commute')),
        ],
      ),
    );
    if (yes != true || !mounted || _busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final r = await AppScope.of(context).api.endSeries(
            widget.series.id,
            lastRideId: choice?.rideId,
            now: choice == null,
            reason: _reason,
          );
      toast(
        messenger,
        r.ended
            ? 'Your commute has ended. Nothing more is owed.'
            : '${_who(p) == 'your drivers' ? 'Your drivers have' : '${p.driverName} has'} been told. '
                'You can keep your commute until your last ride.',
      );
      navigator.pop(r);
    } on ApiException catch (e) {
      toast(messenger, errorText(e));
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (e.code == 'too_close_to_pickup' || e.code == 'not_a_future_ride') {
          // The choices moved on: read them again.
          _pickedId = null;
          _load();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The header stays put; the rest scrolls above the buttons.
            const FlowHeader(),
            const ScreenTitle('End your commute', padding: EdgeInsets.fromLTRB(20, 0, 20, 8)),
            Expanded(
              child: FutureBuilder<EndPreview>(
                future: _preview,
                builder: (context, snap) {
                  if (snap.hasError) return _error(snap.error);
                  if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.green));
                  return _content(snap.data!);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _error(Object? e) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const Key('end.error'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(errorText(e ?? ''), textAlign: TextAlign.center, style: AppText.body(15, color: AppColors.muted, height: 1.45)),
              const SizedBox(height: 16),
              OutlineButtonBox(key: const Key('end.back'), label: 'Back', onPressed: () => Navigator.of(context).maybePop()),
            ],
          ),
        ),
      );

  Widget _content(EndPreview p) {
    final choice = _choice(p);
    final cancels = choice?.cancels ?? p.nowCancels;
    final canPause = p.series.status == SeriesStatus.active || p.series.status == SeriesStatus.paused;
    final who = _who(p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          // Not lazy: every choice, reason and the Pause box are built.
          child: SingleChildScrollView(
            key: const Key('end.list'),
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
                child: Text(p.line, key: const Key('end.line'), style: AppText.body(14, color: AppColors.muted, height: 1.45)),
              ),
              CardBox(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('What happens', style: AppText.body(15, weight: FontWeight.w600)),
                    const SizedBox(height: 10),
                    Text('Last ride', style: AppText.body(13, weight: FontWeight.w600, color: AppColors.muted)),
                    const SizedBox(height: 4),
                    // Every choice is built (no lazy list), then End now.
                    for (final c in p.lastRideChoices)
                      _choiceRow(Key('end.choice.${c.rideId}'), c.label, chosen: choice?.rideId == c.rideId, onTap: () {
                        setState(() {
                          _endNow = false;
                          _pickedId = c.rideId;
                        });
                      }),
                    _choiceRow(const Key('end.choice.now'), 'End now (no more rides)', chosen: choice == null, onTap: () {
                      setState(() => _endNow = true);
                    }),
                    const SizedBox(height: 12),
                    const SummaryRow('Rides after that', 'None, nothing owed', valueKey: Key('end.after')),
                    const SizedBox(height: 6),
                    Text(
                      cancels.isEmpty
                          ? 'No booked rides are cancelled.'
                          : '${cancels.length} booked ${cancels.length == 1 ? 'ride is' : 'rides are'} cancelled.',
                      key: const Key('end.cancelCount'),
                      style: AppText.body(13, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              CardBox(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Why are you leaving? (optional)', style: AppText.body(15, weight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    for (final (code, label) in p.reasons) _reasonRow(code, label),
                  ],
                ),
              ),
              if (canPause) ...[
                const SizedBox(height: 14),
                // The whole box opens Pause (R3.4) in place of this screen.
                Material(
                  color: AppColors.greenTint,
                  borderRadius: BorderRadius.circular(16),
                  child: InkWell(
                    key: const Key('end.pauseBox'),
                    borderRadius: BorderRadius.circular(16),
                    onTap: _busy ? null : () => _pauseInstead(p),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.pauseInstead, style: AppText.body(15, weight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text("Keep $who and your days while you're away.", style: AppText.body(13, color: AppColors.ink, height: 1.4)),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: LinkButton(
                              key: const Key('end.pauseInstead'),
                              label: 'Pause instead',
                              onPressed: _busy ? null : () => _pauseInstead(p),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              ],
            ),
          ),
        ),
        BottomActions(
          children: [
            PrimaryButton(
              key: const Key('end.submit'),
              label: choice?.buttonLabel ?? p.nowButtonLabel,
              color: AppColors.orangeText,
              loading: _busy,
              onPressed: () => _submit(p),
            ),
            const SizedBox(height: 8),
            OutlineButtonBox(
              key: const Key('end.keep'),
              label: 'Keep my commute',
              onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
            ),
          ],
        ),
      ],
    );
  }

  Widget _choiceRow(Key key, String label, {required bool chosen, required VoidCallback onTap}) => Semantics(
        button: true,
        selected: chosen,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(10),
          onTap: _busy ? null : onTap,
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                _Radio(selected: chosen),
                const SizedBox(width: 12),
                Expanded(child: Text(label, style: AppText.body(15, weight: chosen ? FontWeight.w600 : FontWeight.w400))),
              ],
            ),
          ),
        ),
      );

  Widget _reasonRow(String code, String label) {
    final selected = _reason == code;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        key: Key('end.reason.$code'),
        borderRadius: BorderRadius.circular(10),
        onTap: _busy ? null : () => setState(() => _reason = selected ? null : code),
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              _Radio(selected: selected),
              const SizedBox(width: 12),
              Expanded(child: Text(label, style: AppText.body(14))),
            ],
          ),
        ),
      ),
    );
  }
}

class _Radio extends StatelessWidget {
  const _Radio({required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) => Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: selected ? AppColors.green : AppColors.outline, width: selected ? 6 : 1.5),
        ),
      );
}
