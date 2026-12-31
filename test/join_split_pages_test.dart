import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tsumiru/src/features/manga_book/presentation/reader/widgets/reader_mode/join_split_pages.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/widgets/reader_mode/paged_spread_mapping.dart';

void main() {
  test('short continuation sits directly under the original image', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    String page(String name, int height, int red) {
      final image = img.Image(width: 100, height: height);
      img.fill(image, color: img.ColorRgb8(red, 0, 0));
      final file = File('${dir.path}/$name.png');
      file.writeAsBytesSync(img.encodePng(image));
      return file.path;
    }

    final top = page('top', 108, 50);
    final bottom = page('bottom', 36, 200);
    final path = joinPageFiles((top, bottom, '${dir.path}/joined.png'));
    final joined = img.decodePng(File(path!).readAsBytesSync())!;
    expect(joined.height, 144);
    expect(joined.getPixel(50, 107).r, 50);
    expect(joined.getPixel(50, 108).r, 200);
    expect(joinPageFiles((top, top, '${dir.path}/normal.png')), isNull);
    expect(fitsSplitPage(100, 108, 90, 36), isFalse);
  });

  test('both raw pages seek to one guided view within the same chapter', () {
    final mapping = SpreadMapping([
      for (var i = 0; i < 4; i++) SpreadEntry(PageUnit(i)),
    ]);
    final files = {(chapterId: 3, raw: 2): 'joined.png'};
    final result = joinMapping(mapping, 3, files);
    expect(result.length, 3);
    expect(result.rawToDisplay(3), 2);
    expect(result.displayToProgressRaw(2), 3);
    expect(result.entries.last.isPair, isFalse);
    expect(joinMapping(mapping, 4, files).length, 4);
  });
}
