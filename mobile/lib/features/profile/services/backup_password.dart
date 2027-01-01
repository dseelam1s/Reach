/// Shortest backup password we accept.
const minBackupPasswordLength = 10;

const _commonParts = [
  'password', 'passwort', 'qwertyuiop', 'qwerty', 'asdfgh', 'zxcvbn', //
  'letmein', 'iloveyou', 'welcome', 'admin', 'abc', 'reach', 'secret',
  'sunshine', 'princess', 'football', 'cricket', 'monkey', 'dragon',
];

/// Why [password] is too easy to guess, in words for the user; null if it's
/// fine. The password protects the key to the whole account.
String? backupPasswordProblem(String password, {required String shortId}) {
  if (password.length < minBackupPasswordLength) {
    return 'Use at least $minBackupPasswordLength characters.';
  }
  if (!password.contains(RegExp(r'[^0-9\s]'))) {
    return 'Numbers alone are easy to guess. Add some words.';
  }
  if (password.contains(shortId)) {
    return 'Don\'t use your Reach ID. Everyone can see it.';
  }
  // What is left once the predictable parts are gone?
  var rest = password.toLowerCase();
  for (final part in _commonParts) {
    rest = rest.replaceAll(part, '');
  }
  rest = rest.replaceAll(RegExp(r'[0-9\s!@#$%^&*._-]'), '');
  if (rest.split('').toSet().length < 4) {
    return 'Too easy to guess. Try three or four random words.';
  }
  return null;
}
