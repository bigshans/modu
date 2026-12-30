import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/net.dart';

void main() {
  test('有代理时交替走代理/直连', () {
    Net.setProxy('127.0.0.1:1080');
    expect(Net.hasProxy, isTrue);
    expect([0, 1, 2, 3].map(Net.routeFor), [true, false, true, false]);
  });

  test('没配代理时一直直连', () {
    Net.setProxy(null);
    expect(Net.hasProxy, isFalse);
    expect([0, 1, 2].map(Net.routeFor), [false, false, false]);
  });

  test('只对网络错误换路，HTTP 错误不换', () {
    expect(Net.isNetworkError(const SocketException('boom')), isTrue);
    expect(Net.isNetworkError(TimeoutException('t')), isTrue);
    expect(Net.isNetworkError(Exception('ClientException with SocketException')), isTrue);
    expect(Net.isNetworkError(StateError('HTTP 403')), isFalse);
  });
}
