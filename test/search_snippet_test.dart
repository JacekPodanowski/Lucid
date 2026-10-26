import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/features/search/search_screen.dart';
import 'package:lucid/features/settings/text_commands_screen.dart';

void main() {
  group('searchSnippet', () {
    test('returns the match with text around it', () {
      final s = searchSnippet('Śniło mi się morze i latarnia', 'morze');
      expect(s, isNotNull);
      expect(s!.match, 'morze');
      expect(s.before, 'Śniło mi się ');
      expect(s.after, ' i latarnia');
    });

    test('matches case-insensitively and uses the first word only', () {
      final s = searchSnippet('Dom na Wzgórzu', 'DOM na');
      expect(s!.match, 'Dom');
    });

    test('marks cut text with an ellipsis', () {
      final long = '${'a' * 100} szukany ${'b' * 100}';
      final s = searchSnippet(long, 'szukany')!;
      expect(s.before.startsWith('…'), isTrue);
      expect(s.after.endsWith('…'), isTrue);
      expect(s.match, 'szukany');
    });

    test('null when the body does not contain the word', () {
      expect(searchSnippet('nic tu nie ma', 'morze'), isNull);
      expect(searchSnippet('nic', '   '), isNull);
    });

    test('newlines in the body are shown as spaces', () {
      final s = searchSnippet('pierwsza\nlinia z hasłem', 'hasłem')!;
      expect(s.before, 'pierwsza linia z ');
    });
  });

  group('command phrases', () {
    test('one phrase per line, empty lines dropped, trailing space kept', () {
      expect(
        commandPhrasesFromText('nowa linia,\n\nnowa linia \r\nnowa linia.'),
        ['nowa linia,', 'nowa linia ', 'nowa linia.'],
      );
    });

    test('round trip through the stored JSON list', () {
      const json = '["nowa linia,","nowa linia "]';
      expect(commandPhrasesToText(json), 'nowa linia,\nnowa linia ');
      expect(commandPhrasesToText('not json'), '');
    });
  });
}
