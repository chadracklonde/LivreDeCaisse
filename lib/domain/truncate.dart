/// [text] coupé à [max] unités (celles que comptent `length` et les règles),
/// sans couper en deux un caractère écrit sur deux unités (émoji).
String truncate(String text, int max) {
  if (text.length <= max) return text;
  final split = (text.codeUnitAt(max - 1) & 0xFC00) == 0xD800;
  return text.substring(0, split ? max - 1 : max);
}
