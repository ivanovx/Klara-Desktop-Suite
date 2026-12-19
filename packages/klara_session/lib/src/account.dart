import 'dart:io';

import 'package:flutter/foundation.dart';

/// A person who can log in.
@immutable
class Account {
  const Account({
    required this.userName,
    required this.realName,
    this.uid = 0,
    this.icon,
    this.admin = false,
    this.me = false,
    this.autoLogin = false,
    this.loggedIn = false,
  });

  factory Account.fromJson(Map<String, Object?> j) => Account(
        uid: (j['uid'] as num?)?.toInt() ?? 0,
        userName: j['user_name'] as String,
        realName: j['real_name'] as String? ?? j['user_name'] as String,
        icon: j['icon'] as String?,
        admin: j['admin'] == true,
        me: j['me'] == true,
        autoLogin: j['auto_login'] == true,
        loggedIn: j['logged_in'] == true,
      );

  final int uid;
  final String userName;
  final String realName;

  /// Picture (absolute path), if there is one.
  final String? icon;
  final bool admin;
  final bool me;
  final bool autoLogin;
  final bool loggedIn;

  /// "Ivan Petrov" → "IP".
  String get initials {
    final words = realName.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    final first = String.fromCharCode(words.first.runes.first);
    return (words.length == 1 ? first : first + String.fromCharCode(words.last.runes.first)).toUpperCase();
  }
}

/// Regular accounts from a passwd file, for the login screen (which runs
/// before any session service).
List<Account> accountsFromPasswd(String passwd, {String icons = '/var/lib/AccountsService/icons'}) {
  final out = <Account>[];
  for (final line in passwd.split('\n')) {
    final f = line.split(':');
    if (f.length < 7) continue;
    final uid = int.tryParse(f[2]) ?? 0;
    final shell = f[6].trim().split('/').last;
    if (uid < 1000 || uid >= 60000 || shell == 'nologin' || shell == 'false') continue;
    final real = f[4].split(',').first.trim();
    final icon = '$icons/${f[0]}';
    out.add(Account(uid: uid, userName: f[0], realName: real.isEmpty ? f[0] : real, icon: File(icon).existsSync() ? icon : null));
  }
  return out..sort((a, b) => a.realName.toLowerCase().compareTo(b.realName.toLowerCase()));
}

const _latin = {
  'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', //
  'к': 'k', 'л': 'l', 'м': 'm', 'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
  'ф': 'f', 'х': 'h', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'sht', 'ъ': 'a', 'ь': 'y', 'ю': 'yu', 'я': 'ya',
};

/// Account name for a full name: "Иван Петров" → "ivanpetrov".
String suggestUserName(String realName) {
  final b = StringBuffer();
  for (final r in realName.toLowerCase().runes) {
    final c = String.fromCharCode(r);
    b.write(_latin[c] ?? (RegExp(r'[a-z0-9]').hasMatch(c) ? c : ''));
  }
  final s = b.toString().replaceFirst(RegExp(r'^[0-9]+'), '');
  return s.length > 32 ? s.substring(0, 32) : s;
}
