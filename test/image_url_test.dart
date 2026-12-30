import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/image_url.dart';

void main() {
  test('&amp; 要解码，否则带参数的图床会 403', () {
    expect(unescapeHtml('a.jpg?x=1&amp;y=2'), 'a.jpg?x=1&y=2');
    expect(normalizeImageUrl('https://cdn.example.com/a.jpg?x=1&amp;y=2'),
        'https://cdn.example.com/a.jpg?x=1&y=2');
  });

  test('知乎签名地址换成公开形态', () {
    const signed = 'https://pic-out.zhimg.com/v2-6883c06ba34dc62f15c0dc176afaee32'
        '~resize:1440:q75.png?animatedImageAutoPlay=false&amp;auth_key=1796283783-0-0-ac93'
        '&amp;expiration=1796283783&amp;source=bfcaadb1';
    expect(normalizeImageUrl(signed),
        'https://pic1.zhimg.com/v2-6883c06ba34dc62f15c0dc176afaee32_720w.jpg');
  });

  test('没有签名的知乎地址不动', () {
    const plain = 'https://pica.zhimg.com/v2-2bfce56d933940b18120267319807fb7_720w.jpg?source=8673f162';
    expect(normalizeImageUrl(plain), plain);
  });

  test('其它站点原样返回', () {
    const other = 'https://cdn.sspai.com/a.png?x=1&amp;y=2';
    expect(normalizeImageUrl(other), 'https://cdn.sspai.com/a.png?x=1&y=2');
  });
}
