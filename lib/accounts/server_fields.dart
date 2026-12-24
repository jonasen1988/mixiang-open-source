import 'dart:io';

import 'package:flutter/material.dart';

import '../ui/l10n.dart';
import '../ui/style.dart';
import 'account_clipboard.dart';

enum ServerField {
  address,
  port,
  url,
  username,
  password;

  String get label => switch (this) {
    ServerField.address => tr('地址', 'Host'),
    ServerField.port => tr('端口', 'Port'),
    ServerField.url => tr('网址', 'URL'),
    ServerField.username => tr('用户名', 'Username'),
    ServerField.password => tr('密码', 'Password'),
  };
}

typedef ServerValue = ({ServerField field, String value});

/// Local parsing only. Never follow URLs, query DNS or write extracted data
/// back to the vault. Require an explicit label for a username or password.
List<ServerValue> serverValues(String text) {
  final found = <ServerValue>{};
  void add(ServerField field, String? value) {
    if (value == null || value.isEmpty || found.length >= 24) return;
    if (field == ServerField.port) {
      final number = int.tryParse(value);
      if (number == null || number < 1 || number > 65535) return;
    }
    found.add((field: field, value: value));
  }

  final url = RegExp(r'''https?://[^\s<>"'，。；、]+''', caseSensitive: false);
  final address = RegExp(
    r'(?<![\w.])((?:\d{1,3}\.){3}\d{1,3}|\[[\da-fA-F:]+\])(?::(\d{1,5}))?(?![\w.])',
  );
  final labels = RegExp(
    r'''(?:^|[\s,;，；])((?:登录)?密码|口令|用户名|账号|账户|端口|主机|域名|password|passwd|pwd|user(?:name)?|port|host(?:name)?|domain)(?:\s*[:：=]\s*|\s+|(?<=密码)(?=[!-~]))(?:"([^"]+)"|'([^']+)'|([^\s，；]+))''',
    caseSensitive: false,
  );
  final ssh = RegExp(
    r'^ssh\s+(?:-p\s+(\d+)\s+)?([\w.-]+)@([\w.-]+)(?:\s+-p\s+(\d+))?(?:\s|$)',
  );
  for (final raw in text.split('\n')) {
    if (found.length >= 24) break;
    final line = raw.trim();
    final command = ssh.firstMatch(line);
    if (command != null) {
      add(ServerField.username, command[2]);
      add(ServerField.address, command[3]);
      add(ServerField.port, command[1] ?? command[4]);
    }
    // Do not treat IP-like fragments inside labelled secrets as addresses.
    final rest = line.replaceAllMapped(labels, (m) {
      final field = switch (m[1]!.toLowerCase()) {
        '密码' ||
        '登录密码' ||
        '口令' ||
        'password' ||
        'passwd' ||
        'pwd' => ServerField.password,
        '端口' || 'port' => ServerField.port,
        '主机' || '域名' || 'host' || 'hostname' || 'domain' => ServerField.address,
        _ => ServerField.username,
      };
      add(field, m[2] ?? m[3] ?? m[4]);
      return ' ';
    });
    final outsideUrls = rest.replaceAllMapped(url, (match) {
      final value = match[0]!.replaceFirst(RegExp(r'[.,;)]*$'), '');
      final parsed = Uri.tryParse(value);
      if (parsed != null && parsed.host.isNotEmpty) {
        add(ServerField.url, value);
        add(ServerField.address, parsed.host);
        if (parsed.hasPort) add(ServerField.port, parsed.port.toString());
      }
      return ' ';
    });
    for (final m in address.allMatches(outsideUrls)) {
      final ip = m[1]!.replaceAll(RegExp(r'[\[\]]'), '');
      if (InternetAddress.tryParse(ip) == null) continue;
      add(ServerField.address, ip);
      add(ServerField.port, m[2]);
    }
  }
  // Do not classify generic credential labels on their own as a server.
  if (!found.any(
    (f) => f.field == ServerField.address || f.field == ServerField.url,
  )) {
    return const [];
  }
  return found.toList();
}

class ServerCopyActions extends StatelessWidget {
  const ServerCopyActions({super.key, required this.notes});
  final String notes;

  @override
  Widget build(BuildContext context) {
    final fields = serverValues(notes);
    if (fields.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      leading: const Icon(Icons.dns_outlined, color: leaf, size: 19),
      title: Text(
        tr('服务器资料', 'Server details'),
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      children: [
        for (final entry in fields)
          ListTile(
            dense: true,
            title: Text(entry.field.label),
            subtitle: Text(
              entry.field == ServerField.password ? '********' : entry.value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.copy_outlined, size: 18),
            onTap: () =>
                copyAccountValue(context, entry.value, entry.field.label),
          ),
      ],
    );
  }
}
