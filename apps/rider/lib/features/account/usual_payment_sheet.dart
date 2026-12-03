import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../ui/icons.dart';
import '../../ui/tokens.dart';

/// R5.1 "Change" next to "You usually pay drivers by": UPI or Cash. Pops
/// with the method tapped (null when dismissed).
///
/// Keys: `paymentSheet`, `payment.upi`, `payment.cash`.
class UsualPaymentSheet extends StatelessWidget {
  const UsualPaymentSheet({super.key = const Key('paymentSheet'), required this.current});

  final PaymentMethod current;

  static Future<PaymentMethod?> show(BuildContext context, {required PaymentMethod current}) =>
      showModalBottomSheet<PaymentMethod>(
        context: context,
        backgroundColor: AppColors.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (_) => UsualPaymentSheet(current: current),
      );

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(header: true, child: Text('How do you usually pay?', style: AppText.display(22, letterSpacing: 0))),
            const SizedBox(height: 6),
            Text(
              'You pay your drivers directly. They see this on their ride cards.',
              style: AppText.body(14, color: AppColors.muted, height: 1.4),
            ),
            const SizedBox(height: 12),
            for (final m in PaymentMethod.values) _option(context, m),
          ],
        ),
      ),
    );
  }

  Widget _option(BuildContext context, PaymentMethod m) {
    final selected = m == current;
    return Semantics(
      button: true,
      selected: selected,
      label: m.label,
      excludeSemantics: true,
      child: InkWell(
        key: Key('payment.${m.name}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).pop(m),
        child: SizedBox(
          height: 52,
          child: Row(
            children: [
              Expanded(child: Text(m.label, style: AppText.body(16, weight: FontWeight.w600))),
              if (selected) const AppIcon(AppIcons.check, size: 20, color: AppColors.green),
            ],
          ),
        ),
      ),
    );
  }
}
