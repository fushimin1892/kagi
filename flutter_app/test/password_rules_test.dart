import 'package:flutter_test/flutter_test.dart';
import 'package:kagi/src/password_rules.dart';

void main() {
  test('弱いパスワードを断る', () {
    expect(passwordProblem('short1'), isNotNull);
    expect(passwordProblem('aaaaaaaaaaaa'), isNotNull);
    expect(passwordProblem('1234567890ab'), isNotNull);
    expect(passwordProblem('abcdefghijkl'), isNotNull);
    expect(passwordProblem('password1234'), isNotNull);
    expect(
      passwordProblem('taro.yamada99X', email: 'yamada@example.com'),
      isNotNull,
    );
    expect(passwordProblem('onlyletterspwxyz'), isNotNull);
    expect(passwordProblem('Ab1!xyzKm9q'), isNotNull); // 11 文字
    expect(passwordProblem('kumo-sora-2026'), contains('英大文字'));
    expect(passwordProblem('KUMO-SORA-2026'), contains('英小文字'));
    expect(passwordProblem('Kumo-Sora-Ame'), contains('数字'));
    expect(passwordProblem('KumoSora2026'), contains('記号'));
    expect(passwordProblem('correcthorsebatterystaple'), isNotNull);
  });

  test('よく使われる言葉に数字や記号を足しただけのものを断る', () {
    expect(passwordProblem('Password2026!'), contains('よく使われる'));
    expect(passwordProblem('P@ssw0rd2026#'), contains('よく使われる'));
    expect(passwordProblem('Sakura!2026Tokyo'), contains('よく使われる'));
    expect(passwordProblem('Doraemon#2019x'), contains('よく使われる'));
  });

  test('並び・くり返し・文字の種類の少なさを断る', () {
    expect(passwordProblem('Xk9#qwerMz2!'), contains('並び'));
    expect(passwordProblem('Zx9#Rt5678!m'), contains('並び'));
    expect(passwordProblem('Ab1!Ab1!Ab1!'), isNotNull);
    expect(passwordProblem('Aa1!Aa1!bB2@'), isNotNull);
  });

  test('12 文字以上で 4 種類の文字を含み、推測しにくいものは通す', () {
    expect(passwordProblem('Kumo-Sora-2026'), isNull);
    expect(passwordProblem('Tk7#rmqzWv2p'), isNull);
    expect(passwordProblem('blue7Horse-river'), isNull);
  });
}
