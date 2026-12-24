/// The space character and the printable ASCII letters, digits and symbols.
bool isPrintablePassword(String value) =>
    value.codeUnits.every((unit) => unit >= 0x20 && unit <= 0x7e);
