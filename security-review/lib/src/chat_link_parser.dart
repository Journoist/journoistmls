/// Pure client-side URL parser for encrypted chat message text.
///
/// Never performs network calls, link previews, or server lookups.
///
/// Extraction note: production hostnames were replaced with reserved
/// `example.org` names. Only the host constants and pattern below changed;
/// parsing logic is unchanged.
class ChatDropLink {
  const ChatDropLink({required this.dropId, this.subDropId});

  final int dropId;
  final int? subDropId;

  @override
  bool operator ==(Object other) =>
      other is ChatDropLink &&
      other.dropId == dropId &&
      other.subDropId == subDropId;

  @override
  int get hashCode => Object.hash(dropId, subDropId);

  @override
  String toString() => 'ChatDropLink(dropId: $dropId, subDropId: $subDropId)';
}

class ChatTextSegment {
  const ChatTextSegment.plain(this.text) : uri = null, dropLink = null;

  const ChatTextSegment.link({
    required this.text,
    required Uri this.uri,
    this.dropLink,
  });

  final String text;
  final Uri? uri;
  final ChatDropLink? dropLink;

  bool get isLink => uri != null;
}

class ChatLinkParser {
  const ChatLinkParser._();

  static const _dropHosts = {
    'example.org',
    'www.example.org',
    'app.example.org',
  };

  static const _trailingPunctuation = {
    '.',
    ',',
    ';',
    ':',
    '!',
    '?',
    "'",
    '"',
    '>',
    '}',
    ']',
    '\u2018',
    '\u2019',
    '\u201c',
    '\u201d',
    '\u2026',
  };

  // Matches explicit http/https URLs and bare drop URLs without matching
  // other schemes (javascript:, file:, intent:, etc.) or spoofing prefixes
  // (fakeexample.org, user@example.org, other.example.org).
  static final RegExp _candidatePattern = RegExp(
    r"(?<![A-Za-z0-9._:/+-])https?://[^\s<>]+|(?<![A-Za-z0-9._@:/+-])(?:www\.|app\.)?example\.org/drops?/[1-9][0-9]*(?![A-Za-z0-9_-])(?:[/?#][^\s<>]*)?",
    caseSensitive: false,
  );

  static final RegExp _validHostPattern = RegExp(
    r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?)+$',
  );

  static final RegExp _positiveIntPattern = RegExp(r'^[1-9][0-9]*$');

  /// Splits [text] into plain and link segments strictly on-device.
  static List<ChatTextSegment> parse(String text) {
    if (text.isEmpty) return const [];
    final segments = <ChatTextSegment>[];
    var cursor = 0;

    for (final match in _candidatePattern.allMatches(text)) {
      final raw = match.group(0)!;
      final trimmed = _trimTrailingPunctuation(raw);
      if (trimmed.isEmpty) continue;

      final uri = _toSafeWebUri(trimmed);
      if (uri == null) continue;

      if (match.start > cursor) {
        segments.add(
          ChatTextSegment.plain(text.substring(cursor, match.start)),
        );
      }
      segments.add(
        ChatTextSegment.link(
          text: trimmed,
          uri: uri,
          dropLink: parseJournoistDropLink(uri),
        ),
      );
      cursor = match.start + trimmed.length;
    }

    if (segments.isEmpty) {
      return [ChatTextSegment.plain(text)];
    }
    if (cursor < text.length) {
      segments.add(ChatTextSegment.plain(text.substring(cursor)));
    }
    return segments;
  }

  /// Extracts a [ChatDropLink] if [uri] points to a drop detail page on
  /// `example.org`, `www.example.org`, or `app.example.org` (neutral
  /// placeholders for the production hosts).
  static ChatDropLink? parseJournoistDropLink(Uri uri) {
    if (!_isWebUri(uri)) return null;
    final hasDefaultPort =
        !uri.hasPort ||
        (uri.scheme == 'https' && uri.port == 443) ||
        (uri.scheme == 'http' && uri.port == 80);
    if (!hasDefaultPort) return null;

    final host = uri.host.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    if (!_dropHosts.contains(host)) return null;

    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length != 2) return null;
    final section = segments[0].toLowerCase();
    if (section != 'drop' && section != 'drops') return null;

    final idRaw = segments[1];
    if (!_positiveIntPattern.hasMatch(idRaw)) return null;
    final dropId = int.tryParse(idRaw);
    if (dropId == null || dropId <= 0) return null;

    final rawSub =
        uri.queryParameters['subdrop'] ??
        uri.queryParameters['comment'] ??
        (uri.fragment.startsWith('comment-')
            ? uri.fragment.substring('comment-'.length)
            : null);
    final parsedSub = rawSub != null && _positiveIntPattern.hasMatch(rawSub)
        ? int.tryParse(rawSub)
        : null;

    return ChatDropLink(dropId: dropId, subDropId: parsedSub);
  }

  static String _trimTrailingPunctuation(String raw) {
    var end = raw.length;
    while (end > 0) {
      final ch = raw[end - 1];
      if (_trailingPunctuation.contains(ch)) {
        end--;
      } else if (ch == ')') {
        final slice = raw.substring(0, end);
        final opens = '('.allMatches(slice).length;
        final closes = ')'.allMatches(slice).length;
        if (closes > opens) {
          end--;
        } else {
          break;
        }
      } else {
        break;
      }
    }
    return raw.substring(0, end);
  }

  static Uri? _toSafeWebUri(String candidate) {
    final hasScheme = RegExp(r'^https?://', caseSensitive: false)
        .hasMatch(candidate);
    final normalized = hasScheme ? candidate : 'https://$candidate';
    final uri = Uri.tryParse(normalized);
    if (uri == null || !_isWebUri(uri)) return null;
    return uri;
  }

  static bool _isWebUri(Uri uri) {
    if (uri.scheme != 'https' && uri.scheme != 'http') return false;
    if (uri.userInfo.isNotEmpty) return false;
    final host = uri.host.trim();
    if (host.isEmpty) return false;
    if (host.startsWith('[') && host.endsWith(']')) return true;
    return _validHostPattern.hasMatch(host);
  }
}
