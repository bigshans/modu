import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/pow.dart';

void main() {
  test('解出的 nonce 必须让 sha256(challenge+nonce) 以指定数量的 0 开头', () {
    const challenge = '83c0c7fad363794a7aa98bc47a899680';
    final answer = PowGate.solveHashcash(challenge, 4);
    expect(answer, isNotNull);
    final hash = sha256.convert(utf8.encode('$challenge${answer!.nonce}')).toString();
    expect(hash, answer.hash);
    expect(hash.startsWith('0000'), isTrue);
  });

  test('难度不同，解依然有效', () {
    for (final d in [1, 2, 3]) {
      final answer = PowGate.solveHashcash('abc$d', d);
      expect(answer, isNotNull, reason: 'difficulty=$d');
      expect(answer!.hash.startsWith('0' * d), isTrue);
    }
  });

  test('难度上限设得够低，不会把 UI 拖死', () {
    expect(PowGate.maxDifficulty, lessThanOrEqualTo(6));
  });
}
