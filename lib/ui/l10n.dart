// The open-source edition uses Simplified Chinese throughout.
bool get isEnglish => false;

String tr(String zh, String en) => isEnglish ? en : zh;

String englishCount(int count, String noun) =>
    count == 1 ? '1 $noun' : '$count ${noun}s';
