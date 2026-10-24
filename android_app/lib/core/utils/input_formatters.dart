import 'package:flutter/services.dart';

/// Blocks anything but digits and a decimal point from landing in numeric
/// price/size fields -- doesn't guarantee a single dot or a parseable number
/// by itself, but `double.tryParse` already rejects whatever slips through
/// (e.g. "1.2.3") the same way an empty field does.
final List<TextInputFormatter> decimalInputFormatters = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))];
