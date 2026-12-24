import 'package:flutter/material.dart';

import 'reminders.dart';
import '../ui/platform_support.dart';

class ExpiryInput extends StatelessWidget {
  const ExpiryInput({
    super.key,
    required this.date,
    required this.dateOnly,
    required this.onChanged,
  });
  final DateTime? date;
  final bool dateOnly;
  final void Function(DateTime?, bool) onChanged;

  Future<void> _pickDate(BuildContext context) async {
    final current = date ?? DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(current.year < 1900 ? current.year : 1900),
      lastDate: DateTime(current.year > 2200 ? current.year : 2200, 12, 31),
      helpText: '选择到期日期',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (!context.mounted || selected == null) return;
    onChanged(
      DateTime(
        selected.year,
        selected.month,
        selected.day,
        dateOnly ? 0 : current.hour,
        dateOnly ? 0 : current.minute,
      ),
      dateOnly,
    );
  }

  Future<void> _pickTime(BuildContext context) async {
    final current = date;
    if (current == null) return;
    final selected = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
      cancelText: '取消',
      confirmText: '确定',
    );
    if (!context.mounted || selected == null) return;
    onChanged(
      DateTime(
        current.year,
        current.month,
        current.day,
        selected.hour,
        selected.minute,
      ),
      false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final value = date;
    if (value == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _pickDate(context),
          icon: const Icon(Icons.add),
          label: const Text('设置到期日期'),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(
              onPressed: () => _pickDate(context),
              icon: const Icon(Icons.calendar_today_outlined, size: 17),
              label: Text(displayExpiry(value, dateOnly: true)),
            ),
            OutlinedButton.icon(
              onPressed: () => _pickTime(context),
              icon: const Icon(Icons.schedule_outlined, size: 17),
              label: Text(
                dateOnly
                    ? '添加具体时间'
                    : displayExpiry(value, dateOnly: false).split(' ').last,
              ),
            ),
            if (!dateOnly)
              TextButton(
                onPressed: () => onChanged(
                  DateTime(value.year, value.month, value.day),
                  true,
                ),
                child: const Text('仅日期'),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            isWindowsDesktop
                ? '到期状态可在「到期清单」查看。'
                : dateOnly
                ? '有效至所选日期结束，次日上午 9 点提醒。'
                : '在所选的本地时间到期并提醒。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        TextButton(
          onPressed: () => onChanged(null, true),
          child: Text(isWindowsDesktop ? '移除到期日期' : '移除提醒'),
        ),
      ],
    );
  }
}
