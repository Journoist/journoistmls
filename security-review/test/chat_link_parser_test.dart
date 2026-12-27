import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

// Extraction note: production hostnames were replaced with reserved
// example.org names in the parser and in these tests. Focus stays on the
// on-device parsing safety checks. Widget-level link tap tests stay out of
// scope for this package.
void main() {
  group('ChatLinkParser', () {
    test('parses plain, www, and app drop links locally', () {
      for (final raw in [
        'example.org/drops/552',
        'www.example.org/drops/552',
        'app.example.org/drops/552',
        'https://example.org/drops/552',
        'http://www.example.org/drops/552/',
        'https://app.example.org/drops/552?subdrop=19',
        'https://example.org/drop/552#comment-12',
      ]) {
        final segments = ChatLinkParser.parse('See $raw please');
        final links = segments.where((s) => s.isLink).toList();
        expect(links, hasLength(1), reason: 'Failed for $raw');
        expect(links.single.text, raw);
        expect(links.single.dropLink?.dropId, 552, reason: 'Failed for $raw');
      }

      expect(
        ChatLinkParser.parse('https://app.example.org/drops/552?subdrop=19')
            .single
            .dropLink,
        const ChatDropLink(dropId: 552, subDropId: 19),
      );
      expect(
        ChatLinkParser.parse('https://example.org/drop/552#comment-12')
            .single
            .dropLink,
        const ChatDropLink(dropId: 552, subDropId: 12),
      );
    });

    test('does not treat lookalikes or other paths as drop links', () {
      for (final raw in [
        'https://fakeexample.org/drops/552',
        'https://example.org.evil.example/drops/552',
        'https://legal.example.org/drops/552',
        'https://example.org/drops/552/extra',
        'https://example.org/drops/0',
      ]) {
        final link = ChatLinkParser.parse(raw).single;
        expect(link.isLink, isTrue);
        expect(link.dropLink, isNull, reason: 'Should not be drop: $raw');
      }

      for (final raw in [
        'fakeexample.org/drops/552',
        'other.example.org/drops/552',
        'user@example.org/drops/552',
        'example.org/drops/552abc',
      ]) {
        final links = ChatLinkParser.parse(raw).where((s) => s.isLink);
        expect(links, isEmpty, reason: 'Should not linkify: $raw');
      }
    });

    test('does not linkify non-http(s) schemes or credential URLs', () {
      for (final raw in [
        'javascript:alert(1)',
        'file:///etc/passwd',
        'intent://scan/#Intent;scheme=zxing;end',
        'data:text/html,<script>alert(1)</script>',
        'ftp://example.com/file.txt',
        'mailto:someone',
        'javascript:https://evil.example',
        'file://example.org/drops/552',
        'https://user:pass@example.org/drops/552',
      ]) {
        final segments = ChatLinkParser.parse('Try $raw now');
        expect(
          segments.where((s) => s.isLink),
          isEmpty,
          reason: 'Should NOT linkify: $raw',
        );
      }
    });

    test('handles multiple URLs and trims trailing punctuation cleanly', () {
      final text =
          'Check example.org/drops/552, (https://wiki.example/Foo_(bar)), '
          'and http://example.org/report?id=7!.';
      final segments = ChatLinkParser.parse(text);
      final links = segments.where((s) => s.isLink).map((s) => s.text).toList();
      expect(links, [
        'example.org/drops/552',
        'https://wiki.example/Foo_(bar)',
        'http://example.org/report?id=7',
      ]);
      // Reassembling all segments reproduces the original text verbatim.
      expect(segments.map((s) => s.text).join(), text);
    });
  });
}
