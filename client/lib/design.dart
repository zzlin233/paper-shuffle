import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

const ink = Color(0xff172923);
const muted = Color(0xff54645c);
const line = Color(0xffdce4de);
const page = Color(0xfff8faf7);
const rail = Color(0xffedf2eb);
const darkGreen = Color(0xff194a37);
const greenWash = Color(0xffe4eee4);
const amber = Color(0xff82471c);
const amberWash = Color(0xfff7ebe0);
const white = Colors.white;

ThemeData paperTheme() {
  final base = ThemeData(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: page,
    colorScheme: ColorScheme.fromSeed(
      seedColor: darkGreen,
      primary: darkGreen,
      surface: white,
      onSurface: ink,
      error: const Color(0xff9c3d30),
    ),
    textTheme: base.textTheme
        .apply(bodyColor: ink, displayColor: ink)
        .copyWith(
          headlineLarge: const TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
          headlineSmall: const TextStyle(
            fontSize: 23,
            fontWeight: FontWeight.w700,
            height: 1.25,
          ),
          titleLarge: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            height: 1.25,
          ),
          titleMedium: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            height: 1.35,
          ),
          bodyMedium: const TextStyle(fontSize: 14, height: 1.45),
        ),
    dividerColor: line,
    dividerTheme: const DividerThemeData(color: line, thickness: 1, space: 1),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(7)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(7)),
        borderSide: BorderSide(color: line),
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(50, 43),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(50, 43),
        side: const BorderSide(color: line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: page,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
    ),
  );
}

class Brand extends StatelessWidget {
  final bool compact;
  const Brand({super.key, this.compact = false});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: compact ? 34 : 42,
        height: compact ? 34 : 42,
        decoration: BoxDecoration(
          color: darkGreen,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(LucideIcons.layers, size: compact ? 17 : 21, color: white),
      ),
      const SizedBox(width: 11),
      const Flexible(
        child: Text(
          'Paper Shuffle',
          style: TextStyle(
            fontSize: 19,
            height: 1.15,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    ],
  );
}

class Tag extends StatelessWidget {
  final String label;
  final Color color;
  final Color background;
  const Tag(
    this.label, {
    super.key,
    this.color = darkGreen,
    this.background = greenWash,
  });

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      label,
      style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
    ),
  );
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget? action;
  const EmptyState(this.icon, this.title, {super.key, this.action});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: muted, size: 28),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (action != null) ...[const SizedBox(height: 12), action!],
        ],
      ),
    ),
  );
}

String dateLabel(String? value) {
  final date = DateTime.tryParse(value ?? '');
  if (date == null) return '';
  final local = (value?.length ?? 0) > 10
      ? date.toUtc().add(const Duration(hours: 8))
      : date;
  return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

String outcomeLabel(String value, String kind) => switch (value) {
  'yes' => '成立',
  'no' => '不成立',
  'insufficient' => kind == 'reading' ? '论文未验证' : '证据不足',
  'changed' => '条件改变',
  _ => '待回填',
};
