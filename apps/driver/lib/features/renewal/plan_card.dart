import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets.dart';
import '../onboarding/onboarding_common.dart';
import 'renewal_screen.dart';

/// D5.1's plan card, by state (Earnings and Account):
/// * paid: "{vehicle type} plan", "Paid till {date} · next fee due {date}", Manage;
/// * due: yellow "{month} fee due · {n} days left", ₹{price}, "Pay now";
/// * claimed: "Checking your payment · paid on {date}";
/// * paused: orange "Paused since {date}", "Pay and reactivate".
/// Each button opens [RenewalScreen]; [onReturn] runs when it closes.
class PlanCard extends StatelessWidget {
  const PlanCard({super.key, required this.plan, this.onReturn});

  final Plan plan;
  final VoidCallback? onReturn;

  Future<void> _open(BuildContext context) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RenewalScreen()));
    onReturn?.call();
  }

  @override
  Widget build(BuildContext context) {
    final r = plan.renewal;
    final label = r?.label ?? '';
    final title = Text(plan.label, style: AppText.display(18));
    final List<Widget> body;
    switch (plan.state) {
      case RenewalState.paid:
        body = [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    title,
                    const SizedBox(height: 4),
                    Text(label, key: const Key('planCard.label'), style: AppText.body(13, color: AppColors.muted, height: 1.4)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              SmallButton(label: 'Manage', onPressed: () => _open(context)),
            ],
          ),
        ];
      case RenewalState.due:
        body = [
          title,
          const SizedBox(height: 6),
          Text(label, key: const Key('planCard.label'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.yellow)),
          const SizedBox(height: 4),
          Text(rupees(plan.price), key: const Key('planCard.price'), style: AppText.display(24, letterSpacing: 0)),
          const SizedBox(height: 12),
          PrimaryButton(label: 'Pay now', height: 48, onPressed: () => _open(context)),
        ];
      case RenewalState.claimed:
        body = [
          title,
          const SizedBox(height: 6),
          Text(label, key: const Key('planCard.label'), style: AppText.body(14, color: AppColors.muted, height: 1.4)),
        ];
      case RenewalState.paused:
        body = [
          title,
          const SizedBox(height: 6),
          Text(label, key: const Key('planCard.label'), style: AppText.body(14, weight: FontWeight.w600, color: AppColors.orange)),
          const SizedBox(height: 12),
          PrimaryButton(label: 'Pay and reactivate', height: 48, onPressed: () => _open(context)),
        ];
    }
    return CardBox(
      key: const Key('planCard'),
      border: Border.all(
        color: switch (plan.state) {
          RenewalState.due => AppColors.yellow,
          RenewalState.paused => AppColors.orange,
          _ => AppColors.divider,
        },
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: body),
    );
  }
}
