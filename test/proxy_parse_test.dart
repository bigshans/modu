import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/net.dart';

void main() {
  test('不加前缀，反而要把 http:// https:// 去掉', () {
    expect(Net.parseProxy('127.0.0.1:1080').value, '127.0.0.1:1080');
    expect(Net.parseProxy('http://127.0.0.1:1080').value, '127.0.0.1:1080');
    expect(Net.parseProxy('https://127.0.0.1:1080').value, '127.0.0.1:1080');
    expect(Net.parseProxy('  http://10.0.0.2:7890  ').value, '10.0.0.2:7890');
  });

  test('支持带认证的写法', () {
    expect(Net.parseProxy('user:pass@127.0.0.1:1080').value, 'user:pass@127.0.0.1:1080');
  });

  test('SOCKS 明确报错，而不是静默失效', () {
    final r = Net.parseProxy('socks5://127.0.0.1:1080');
    expect(r.value, isNull);
    expect(r.error, contains('SOCKS'));
  });

  test('格式不对要报错', () {
    expect(Net.parseProxy('127.0.0.1').error, isNotNull);
    expect(Net.parseProxy('随便写的').error, isNotNull);
    expect(Net.parseProxy('').value, isNull);
    expect(Net.parseProxy('').error, isNull);
  });

  test('IPv6 字面量', () {
    expect(Net.parseProxy('[::1]:1080').value, '[::1]:1080');
  });
}
