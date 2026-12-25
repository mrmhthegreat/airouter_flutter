/// [url] without the slashes at its end.
String withoutTrailingSlash(String url) => url.replaceAll(RegExp(r'/+$'), '');
