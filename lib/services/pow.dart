import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'net.dart';

/// 站点用 hashcash 式 PoW 挡爬虫时的自动解题。
///
/// 流程（和站点自己的 JS 完全一致，不是绕过什么认证）：
///   1. GET  /_labrador/pow/v0/challenge  → {challenge, difficulty, token}
///   2. 找 nonce 使 sha256(challenge + nonce) 以 difficulty 个 "0" 开头
///   3. GET  /_labrador/pow/v0/verify，带 pow-nonce / pow-token / pow-result
///   4. 服务端放行（通常按出口 IP 记住），再请求原地址即可
///
/// 已知站点：theregister.com（Labrador / wicketkeeper）。
class PowGate {
  PowGate._();

  /// 难度上限：difficulty=4 约 6 万次哈希（几十毫秒），
  /// 再高就明显卡了，超过 6 直接放弃，别把 UI 拖死。
  static const maxDifficulty = 6;
  static const _maxIterations = 8 * 1000 * 1000;

  static Future<bool> solve(http.Client client, Uri pageUri) async {
    final origin = Uri(scheme: pageUri.scheme, host: pageUri.host, port: pageUri.hasPort ? pageUri.port : null);
    final headers = {'User-Agent': kUserAgent, 'Accept': 'application/json'};

    try {
      final chRes = await client
          .get(origin.resolve('/_labrador/pow/v0/challenge'), headers: headers)
          .timeout(const Duration(seconds: 12));
      if (chRes.statusCode != 200) return false;

      final data = jsonDecode(utf8.decode(chRes.bodyBytes)) as Map<String, dynamic>;
      final challenge = data['challenge'] as String?;
      final token = data['token'] as String?;
      final difficulty = (data['difficulty'] as num?)?.toInt() ?? 0;
      if (challenge == null || token == null) return false;
      if (difficulty <= 0 || difficulty > maxDifficulty) return false;

      final answer = solveHashcash(challenge, difficulty);
      if (answer == null) return false;

      final res = await client.get(
        origin.resolve('/_labrador/pow/v0/verify'),
        headers: {
          ...headers,
          'pow-nonce': answer.nonce,
          'pow-token': token,
          'pow-result': answer.hash,
        },
      ).timeout(const Duration(seconds: 12));

      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// 纯计算部分（单测直接调这个）
  static ({String nonce, String hash})? solveHashcash(String challenge, int difficulty) {
    final prefix = '0' * difficulty;
    for (var nonce = 0; nonce < _maxIterations; nonce++) {
      final hash = sha256.convert(utf8.encode('$challenge$nonce')).toString();
      if (hash.startsWith(prefix)) {
        return (nonce: '$nonce', hash: hash);
      }
    }
    return null;
  }
}
