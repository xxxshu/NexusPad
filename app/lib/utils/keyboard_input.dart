const _modifierOrder = <String>['win', 'ctrl', 'shift', 'alt'];

String buildKeyCombo(
  String key, {
  bool win = false,
  bool ctrl = false,
  bool shift = false,
  bool alt = false,
}) {
  final enabled = <String, bool>{
    'win': win,
    'ctrl': ctrl,
    'shift': shift,
    'alt': alt,
  };
  return <String>[
    for (final modifier in _modifierOrder)
      if (enabled[modifier]!) modifier,
    key,
  ].join('+');
}

String physicalKeyForSymbol(String symbol) {
  const keys = <String, String>{
    '1': '1',
    '2': '2',
    '3': '3',
    '4': '4',
    '5': '5',
    '6': '6',
    '7': '7',
    '8': '8',
    '9': '9',
    '0': '0',
    '!': 'shift+1',
    '@': 'shift+2',
    '#': 'shift+3',
    r'$': 'shift+4',
    '%': 'shift+5',
    '^': 'shift+6',
    '&': 'shift+7',
    '*': 'shift+8',
    '(': 'shift+9',
    ')': 'shift+0',
    '\u0060': 'grave',
    '-': 'minus',
    '=': 'equal',
    '[': 'bracketleft',
    ']': 'bracketright',
    ';': 'semicolon',
    "'": 'quote',
    '~': 'shift+grave',
    r'\': 'backslash',
    '+': 'shift+equal',
    ',': 'comma',
    '.': 'period',
    '?': 'shift+slash',
    '/': 'slash',
    '|': 'shift+backslash',
    ':': 'shift+semicolon',
    '"': 'shift+quote',
    '<': 'shift+comma',
    '>': 'shift+period',
  };
  return keys[symbol] ?? symbol;
}
