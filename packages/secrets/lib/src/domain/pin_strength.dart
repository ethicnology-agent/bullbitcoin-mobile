/// Whether a PIN is too easy to guess to be set or changed. Only a proposed
/// PIN is judged, and a weak one is refused even when it matches a stored
/// credential: a PIN already stored keeps unlocking whatever it is, and a new
/// view can still inherit it without a proposal.
abstract final class PinStrength {
  /// Whether [pin] repeats one digit, runs through consecutive digits up or
  /// down without wrapping (`123456`, `987654`), or is a common password.
  static bool isWeak(String pin) {
    if (pin.length < 2) return false;
    final digits = pin.codeUnits;
    final step = digits[1] - digits[0];
    if (step.abs() <= 1) {
      var steady = true;
      for (var i = 2; i < digits.length && steady; i++) {
        steady = digits[i] - digits[i - 1] == step;
      }
      if (steady) return true;
    }
    return _common.contains(pin);
  }

  /// The numeric entries of six to eight digits in the SecLists top-1000
  /// list, which recoverbull also uses under its former name
  /// `10-million-password-list-top-1000.txt`:
  /// https://github.com/danielmiessler/SecLists/blob/master/Passwords/Common-Credentials/xato-net-10-million-passwords-1000.txt
  static const _common = {
    '123456',
    '12345678',
    '111111',
    '1234567',
    '123123',
    '696969',
    '666666',
    '123321',
    '654321',
    '7777777',
    '121212',
    '000000',
    '112233',
    '555555',
    '11111111',
    '131313',
    '777777',
    '159753',
    '222222',
    '88888888',
    '123654',
    '987654',
    '999999',
    '333333',
    '232323',
    '888888',
    '87654321',
    '12344321',
    '8675309',
    '159357',
    '789456',
    '101010',
    '12341234',
    '444444',
    '1111111',
    '212121',
    '01012011',
    '69696969',
    '102030',
    '252525',
    '11223344',
    '315475',
    '007007',
    '12121212',
    '111222',
    '147147',
    '147258',
    '010203',
    '147852',
    '420420',
    '242424',
    '123789',
    '098765',
    '98765432',
    '55555555',
    '141414',
    '77777777',
    '00000000',
    '7654321',
    '202020',
    '9379992',
    '852456',
    '159951',
    '134679',
    '151515',
    '456789',
    '01011980',
  };
}
