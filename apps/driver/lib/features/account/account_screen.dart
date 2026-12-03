import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../core/models.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../regular_days/regular_days_screen.dart';
import '../renewal/plan_card.dart';
import '../time_off/time_off_screen.dart';

/// The Account tab: the driver's name, the plan card (D5: paid, due,
/// claimed or paused, with Manage / Pay now / Pay and reactivate), and the
/// links to Time off and Your regular days (D4). Reads the plan each time
/// it opens.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, this.profile});

  final DriverProfile? profile;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  Plan? _plan;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final p = await AppScope.of(context).api.plan();
      if (mounted) setState(() => _plan = p);
    } on ApiException {
      // No plan card (e.g. offline); the links still work.
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final name = widget.profile?.name;
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Semantics(header: true, child: Text('Account', style: AppText.display(28))),
          ),
          Expanded(
            child: SingleChildScrollView(
              key: const Key('account.list'),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (name != null) Text(name, key: const Key('account.name'), style: AppText.body(15)),
                  const SizedBox(height: 16),
                  if (plan != null && plan.renewal != null) ...[
                    PlanCard(plan: plan, onReturn: _load),
                    const SizedBox(height: 16),
                  ],
                  OutlineButtonBox(
                    key: const Key('account.timeOff'),
                    label: 'Time off',
                    height: 54,
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TimeOffScreen())),
                  ),
                  const SizedBox(height: 10),
                  OutlineButtonBox(
                    key: const Key('account.regularDays'),
                    label: 'Your regular days',
                    height: 54,
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RegularDaysScreen())),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
