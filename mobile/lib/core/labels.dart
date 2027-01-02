import 'package:flutter/widgets.dart';

/// First letter of a name, for avatars. Takes a whole character: half an
/// emoji can't be drawn.
String nameInitial(String name) {
  var clean = name.trim();
  if (clean.startsWith('#')) clean = clean.substring(1);
  return clean.isEmpty ? '?' : clean.characters.first.toUpperCase();
}

/// [text] cut to [max] characters, never through the middle of an emoji.
String shorten(String text, int max) {
  final chars = text.characters;
  return chars.length <= max ? text : '${chars.take(max)}…';
}

/// "6:04 PM" or "18:04", as the phone is set.
String clockLabel(BuildContext context, DateTime t) {
  final minute = t.minute.toString().padLeft(2, '0');
  if (MediaQuery.alwaysUse24HourFormatOf(context)) {
    return '${t.hour.toString().padLeft(2, '0')}:$minute';
  }
  final hour = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$hour:$minute ${t.hour < 12 ? 'AM' : 'PM'}';
}

const _days = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
  'Sunday',
];

/// "Today", "Yesterday", the weekday within the last week, else the date.
String dayLabel(DateTime t, {DateTime? now, bool short = false}) {
  final today = now ?? DateTime.now();
  // Calendar days, in UTC so a clock change can't make a day shorter.
  final ago = DateTime.utc(today.year, today.month, today.day)
      .difference(DateTime.utc(t.year, t.month, t.day))
      .inDays;
  if (ago == 0) return 'Today';
  if (ago == 1) return 'Yesterday';
  if (ago > 1 && ago < 7) {
    final day = _days[t.weekday - 1];
    return short ? day.substring(0, 3) : day;
  }
  return '${t.day}/${t.month}/${t.year % 100}';
}

/// For lists: the time today, otherwise the day.
String listTimeLabel(BuildContext context, DateTime t) {
  final day = dayLabel(t, short: true);
  return day == 'Today' ? clockLabel(context, t) : day;
}

/// What's wrong with a display name, or null.
String? nameProblem(String name) {
  final length = name.trim().length;
  if (length == 0) return 'Please enter a name to continue.';
  return length < 2 ? 'Name must be at least 2 characters.' : null;
}

const maxNameLength = 32;
