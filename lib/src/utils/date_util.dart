import 'package:intl/intl.dart';

class DateUtil {
  static final _utcFormat = DateFormat('yyyy-MM-dd HH:mm', 'en_US');
  static DateFormat? _localFormat;

  static String transformUtc2LocalTimeString(String utcTimeString) {
    final locale = Intl.getCurrentLocale();
    if (_localFormat?.locale != locale) {
      _localFormat = DateFormat('yyyy-MM-dd HH:mm', locale);
    }
    return _localFormat!.format(_utcFormat.parseUtc(utcTimeString).toLocal());
  }
}
