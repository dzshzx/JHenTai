import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:comic_archive_ffi/comic_archive_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// Build a raw ZIP archive in memory with full control over flags, compression
/// method (0=STORE, 8=DEFLATE), and raw filename bytes (e.g. Shift-JIS).
Uint8List _buildRawZip(
  List<({Uint8List rawName, Uint8List data, int method, int flags})> entries,
) {
  final out = BytesBuilder(copy: false);
  final cd = BytesBuilder(copy: false);
  int offset = 0;

  int crc32(Uint8List data) {
    int crc = 0xFFFFFFFF;
    for (final b in data) {
      crc ^= b;
      for (int i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return crc ^ 0xFFFFFFFF;
  }

  for (final e in entries) {
    final comp = e.method == 8
        ? Uint8List.fromList(ZLibEncoder(raw: true).convert(e.data))
        : e.data;
    final crc = crc32(e.data);

    final lh = ByteData(30);
    lh.setUint32(0, 0x04034b50, Endian.little);
    lh.setUint16(4, 20, Endian.little);
    lh.setUint16(6, e.flags, Endian.little);
    lh.setUint16(8, e.method, Endian.little);
    lh.setUint32(14, crc, Endian.little);
    lh.setUint32(18, comp.length, Endian.little);
    lh.setUint32(22, e.data.length, Endian.little);
    lh.setUint16(26, e.rawName.length, Endian.little);
    lh.setUint16(28, 0, Endian.little);
    out.add(lh.buffer.asUint8List());
    out.add(e.rawName);
    out.add(comp);

    final ch = ByteData(46);
    ch.setUint32(0, 0x02014b50, Endian.little);
    ch.setUint16(4, 20, Endian.little);
    ch.setUint16(6, 20, Endian.little);
    ch.setUint16(8, e.flags, Endian.little);
    ch.setUint16(10, e.method, Endian.little);
    ch.setUint32(16, crc, Endian.little);
    ch.setUint32(20, comp.length, Endian.little);
    ch.setUint32(24, e.data.length, Endian.little);
    ch.setUint16(28, e.rawName.length, Endian.little);
    ch.setUint32(42, offset, Endian.little);
    cd.add(ch.buffer.asUint8List());
    cd.add(e.rawName);

    offset += 30 + e.rawName.length + comp.length;
  }

  final cdBytes = cd.takeBytes();
  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, entries.length, Endian.little);
  eocd.setUint16(10, entries.length, Endian.little);
  eocd.setUint32(12, cdBytes.length, Endian.little);
  eocd.setUint32(16, offset, Endian.little);
  out.add(cdBytes);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('jhentai_comic_archive_test_');
  });

  tearDown(() async {
    await ComicArchiveWorker.instance.disposeAll();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('ComicArchivePathUtil', () {
    test('recognizes all supported comic archive extensions', () {
      for (final ext in ['.zip', '.cbz', '.rar', '.cbr', '.7z', '.cb7', '.tar', '.cbt']) {
        expect(ComicArchivePathUtil.isSupportedArchivePath('/tmp/book$ext'), isTrue);
        expect(ComicArchivePathUtil.isSupportedArchivePath('/tmp/book${ext.toUpperCase()}'), isTrue);
      }
      expect(ComicArchivePathUtil.isSupportedArchivePath('/tmp/book.pdf'), isFalse);
      expect(ComicArchivePathUtil.isSupportedArchivePath('/tmp/book.jpg'), isFalse);
    });

    test('filters macOS junk and non-image files and resolves traversal segments', () {
      expect(ComicArchivePathUtil.normalizeEntryPath('../../vol1/./01.jpg'), 'vol1/01.jpg');
      expect(ComicArchivePathUtil.normalizeEntryPath('a/b/../01.jpg'), 'a/01.jpg');
      expect(ComicArchivePathUtil.isDisplayableImageEntry('__MACOSX/vol1/._1.jpg'), isFalse);
      expect(ComicArchivePathUtil.isDisplayableImageEntry('vol1/._1.jpg'), isFalse);
      expect(ComicArchivePathUtil.isDisplayableImageEntry('vol1/ComicInfo.xml'), isFalse);
      expect(ComicArchivePathUtil.isDisplayableImageEntry('vol1/01.jpg'), isTrue);
      expect(ComicArchivePathUtil.isDisplayableImageEntry('vol1/02.WEBP'), isTrue);
    });

    test('preserves Shift-JIS filenames whose trail byte is 0x5C (表/十/ソ/表紙)', () {
      // Shift-JIS bytes: 表=95 5C, 十=8F 5C, ソ=83 5C, 表紙=95 5C 8E 86
      final samples = <Uint8List>[
        Uint8List.fromList([0x95, 0x5C, 0x2E, 0x6A, 0x70, 0x67]),
        Uint8List.fromList([0x8F, 0x5C, 0x2E, 0x6A, 0x70, 0x67]),
        Uint8List.fromList([0x83, 0x5C, 0x2E, 0x6A, 0x70, 0x67]),
        Uint8List.fromList([0x95, 0x5C, 0x8E, 0x86, 0x2E, 0x6A, 0x70, 0x67]),
      ];
      for (final raw in samples) {
        final decoded = ComicArchivePathUtil.decodeEntryName(raw);
        final normalized = ComicArchivePathUtil.normalizeEntryPath(decoded);
        expect(normalized.contains('/'), isFalse, reason: '0x5C trail byte must not split into fake directory: $normalized');
        expect(ComicArchivePathUtil.isDisplayableImageEntry(normalized), isTrue, reason: 'Must retain .jpg extension: $normalized');
      }
    });

    test('sorts pages in natural order', () {
      final names = ['ch1/10.jpg', 'ch1/2.jpg', 'ch1/1.jpg', 'ch1/02.jpg', 'ch2/1.jpg'];
      names.sort(ComicArchivePathUtil.naturalCompare);
      expect(names, ['ch1/1.jpg', 'ch1/2.jpg', 'ch1/02.jpg', 'ch1/10.jpg', 'ch2/1.jpg']);
    });
  });

  group('FastZipArchiveReader & ComicArchiveWorker', () {
    test('reads nested deflated/stored CBZ with natural sort, junk filter, and non-UTF8 names', () async {
      final jpg1 = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0xD9]);
      final jpg2 = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 4, 5, 6, 7, 0xFF, 0xD9]);
      final jpg10 = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 10, 11, 0xFF, 0xD9]);
      // Shift-JIS bytes for "第1話/3.jpg"
      final sjisName = Uint8List.fromList([0x91, 0xE6, 0x31, 0x98, 0x62, 0x2F, 0x33, 0x2E, 0x6A, 0x70, 0x67]);

      final zipBytes = _buildRawZip([
        (rawName: Uint8List.fromList(utf8.encode('Vol01/10.jpg')), data: jpg10, method: 8, flags: 0x800),
        (rawName: Uint8List.fromList(utf8.encode('Vol01/1.jpg')), data: jpg1, method: 0, flags: 0x800),
        (rawName: Uint8List.fromList(utf8.encode('Vol01/2.jpg')), data: jpg2, method: 8, flags: 0x800),
        (rawName: Uint8List.fromList(utf8.encode('__MACOSX/Vol01/._1.jpg')), data: jpg1, method: 0, flags: 0x800),
        (rawName: Uint8List.fromList(utf8.encode('Vol01/ComicInfo.xml')), data: Uint8List.fromList(utf8.encode('<xml/>')), method: 0, flags: 0x800),
        (rawName: sjisName, data: jpg2, method: 0, flags: 0),
      ]);

      final cbz = File('${tempDir.path}/sample.cbz')..writeAsBytesSync(zipBytes);

      final entries = await ComicArchiveWorker.instance.listImages(cbz.path);
      expect(entries.length, 4);
      // Natural order puts Vol01/1.jpg, Vol01/2.jpg, Vol01/10.jpg in numerical order
      final volNames = entries.map((e) => e.name).where((n) => n.startsWith('Vol01/')).toList();
      expect(volNames, ['Vol01/1.jpg', 'Vol01/2.jpg', 'Vol01/10.jpg']);

      final idx1 = entries.indexWhere((e) => e.name == 'Vol01/1.jpg');
      final idx10 = entries.indexWhere((e) => e.name == 'Vol01/10.jpg');
      final idxSjis = entries.indexWhere((e) => e.name.endsWith('/3.jpg'));
      expect(idxSjis, isNot(-1));

      expect(await ComicArchiveWorker.instance.readPage(cbz.path, idx1), jpg1);
      expect(await ComicArchiveWorker.instance.readPage(cbz.path, idx10), jpg10);
      expect(await ComicArchiveWorker.instance.readPage(cbz.path, idxSjis), jpg2);

      // Decompression bomb guard
      expect(
        () => ComicArchiveWorker.instance.readPage(cbz.path, idx1, maxBytes: 4),
        throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.entryTooLarge)),
      );
    });

    test('rejects truncated ZIP and encrypted ZIP gracefully', () async {
      final bad = File('${tempDir.path}/truncated.zip')..writeAsBytesSync(Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 0, 0, 0]));
      expect(
        () => FastZipArchiveReader.open(bad.path),
        throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.corrupted)),
      );

      final encBytes = _buildRawZip([
        (rawName: Uint8List.fromList(utf8.encode('1.jpg')), data: Uint8List.fromList([1, 2, 3]), method: 0, flags: 0x0001),
      ]);
      final enc = File('${tempDir.path}/encrypted.zip')..writeAsBytesSync(encBytes);
      expect(
        () => ComicArchiveSession.open(enc.path),
        throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.passwordRequired)),
      );

      // Truncated CD (totalEntries=5, cdSize=0) must throw corrupted, not empty list
      final eocdOnly = ByteData(22)
        ..setUint32(0, 0x06054b50, Endian.little)
        ..setUint16(8, 5, Endian.little)
        ..setUint16(10, 5, Endian.little)
        ..setUint32(12, 0, Endian.little)
        ..setUint32(16, 0, Endian.little);
      final truncCd = File('${tempDir.path}/trunc_cd.zip')..writeAsBytesSync(eocdOnly.buffer.asUint8List());
      expect(
        () => FastZipArchiveReader.open(truncCd.path),
        throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.corrupted)),
      );

      // Streaming deflate bomb guard must abort before allocating full output
      final bombData = Uint8List(512 * 1024); // compresses to < 1 KiB
      final bombZip = _buildRawZip([
        (rawName: Uint8List.fromList(utf8.encode('bomb.jpg')), data: bombData, method: 8, flags: 0x800),
      ]);
      final bombFile = File('${tempDir.path}/bomb.cbz')..writeAsBytesSync(bombZip);
      expect(
        () => ComicArchiveWorker.instance.readPage(bombFile.path, 0, maxBytes: 4096),
        throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.entryTooLarge)),
      );
      // Concurrent read with larger maxBytes must not collide with smaller maxBytes dedup key
      final full = await ComicArchiveWorker.instance.readPage(bombFile.path, 0, maxBytes: 1024 * 1024);
      expect(full.length, bombData.length);
    });
  });

  group('NativeArchiveReader (libarchive FFI matrix)', () {
    final libPath = Platform.environment['COMIC_ARCHIVE_FFI_LIB_PATH'];
    final hasNativeLib = libPath != null && libPath.isNotEmpty && File(libPath).existsSync();
    final has7z = () {
      try {
        return Process.runSync('which', ['7z']).exitCode == 0;
      } catch (_) {
        return false;
      }
    }();

    test(
      'reads solid 7z, non-solid 7z, TAR/CBT, encrypted ZIP (with passphrase), and rejects encrypted-header 7z',
      () async {
        if (!hasNativeLib || !has7z) {
          // ignore: avoid_print
          print('SKIP native libarchive FFI matrix (COMIC_ARCHIVE_FFI_LIB_PATH or 7z unavailable)');
          return;
        }

        final rawDir = Directory('${tempDir.path}/raw')..createSync();
        final p1 = Uint8List.fromList(List.generate(4096, (i) => (i * 7 + 1) & 0xFF));
        final p2 = Uint8List.fromList(List.generate(4096, (i) => (i * 13 + 2) & 0xFF));
        final p10 = Uint8List.fromList(List.generate(4096, (i) => (i * 19 + 10) & 0xFF));
        File('${rawDir.path}/1.jpg').writeAsBytesSync(p1);
        File('${rawDir.path}/2.jpg').writeAsBytesSync(p2);
        File('${rawDir.path}/10.jpg').writeAsBytesSync(p10);
        File('${rawDir.path}/ComicInfo.xml').writeAsStringSync('<ComicInfo/>');

        // 1. Solid 7z (.cb7)
        final solid7z = '${tempDir.path}/solid.cb7';
        expect(Process.runSync('7z', ['a', '-t7z', '-ms=on', solid7z, '.'], workingDirectory: rawDir.path).exitCode, 0);
        final solidEntries = await ComicArchiveWorker.instance.listImages(solid7z);
        expect(solidEntries.map((e) => e.name).toList(), ['1.jpg', '2.jpg', '10.jpg']);
        expect(await ComicArchiveWorker.instance.readPage(solid7z, 2), p10);
        expect(await ComicArchiveWorker.instance.readPage(solid7z, 0), p1);
        // Back-read hits bounded LRU window cache
        expect(await ComicArchiveWorker.instance.readPage(solid7z, 2), p10);

        // 2. Non-solid 7z (.cb7)
        final nonSolid7z = '${tempDir.path}/nonsolid.cb7';
        expect(Process.runSync('7z', ['a', '-t7z', '-ms=off', nonSolid7z, '.'], workingDirectory: rawDir.path).exitCode, 0);
        final nsEntries = await ComicArchiveWorker.instance.listImages(nonSolid7z);
        expect(nsEntries.map((e) => e.name).toList(), ['1.jpg', '2.jpg', '10.jpg']);
        expect(await ComicArchiveWorker.instance.readPage(nonSolid7z, 1), p2);

        // 3. TAR (.cbt)
        final cbt = '${tempDir.path}/book.cbt';
        expect(Process.runSync('tar', ['-cf', cbt, '-C', rawDir.path, '.']).exitCode, 0);
        final cbtEntries = await ComicArchiveWorker.instance.listImages(cbt);
        expect(cbtEntries.map((e) => e.name).toList(), ['1.jpg', '2.jpg', '10.jpg']);
        expect(await ComicArchiveWorker.instance.readPage(cbt, 0), p1);

        // 4. Encrypted ZIP with passphrase
        final encZip = '${tempDir.path}/enc.zip';
        expect(Process.runSync('7z', ['a', '-tzip', '-psecret123', encZip, '1.jpg'], workingDirectory: rawDir.path).exitCode, 0);
        expect(
          () => ComicArchiveWorker.instance.listImages(encZip),
          throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.passwordRequired)),
        );
        final decEntries = await ComicArchiveWorker.instance.listImages(encZip, passphrase: 'secret123');
        expect(decEntries.length, 1);
        expect(await ComicArchiveWorker.instance.readPage(encZip, 0, passphrase: 'secret123'), p1);

        // 5. Encrypted-header 7z gracefully reports unsupportedEncryption
        final encHeader7z = '${tempDir.path}/enc_hdr.7z';
        expect(Process.runSync('7z', ['a', '-t7z', '-psecret123', '-mhe=on', encHeader7z, '1.jpg'], workingDirectory: rawDir.path).exitCode, 0);
        expect(
          () => ComicArchiveWorker.instance.listImages(encHeader7z, passphrase: 'secret123'),
          throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.unsupportedEncryption)),
        );

        // 6. CJK UTF-8 filenames in 7z must survive regardless of process C locale
        final cjkDir = Directory('${tempDir.path}/cjk_raw')..createSync();
        Directory('${cjkDir.path}/中文目录').createSync();
        Directory('${cjkDir.path}/日本語').createSync();
        File('${cjkDir.path}/01.jpg').writeAsBytesSync(p1);
        File('${cjkDir.path}/中文目录/第1話.jpg').writeAsBytesSync(p2);
        File('${cjkDir.path}/日本語/ページ02.png').writeAsBytesSync(p10);
        final cjk7z = '${tempDir.path}/cjk.cb7';
        expect(Process.runSync('7z', ['a', '-t7z', cjk7z, '.'], workingDirectory: cjkDir.path).exitCode, 0);
        final cjkEntries = await ComicArchiveWorker.instance.listImages(cjk7z);
        expect(cjkEntries.length, 3);
        expect(cjkEntries.map((e) => e.name).toSet(), {'01.jpg', '中文目录/第1話.jpg', '日本語/ページ02.png'});

        // 7. Exact max_bytes boundary must succeed, max_bytes - 1 must fail with entryTooLarge
        final exactBytes = await ComicArchiveWorker.instance.readPage(solid7z, 0, maxBytes: p1.length);
        expect(exactBytes, p1);
        expect(
          () => ComicArchiveWorker.instance.readPage(solid7z, 0, maxBytes: p1.length - 1),
          throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.entryTooLarge)),
        );

        // 8. Missing native archive reports ioError (not corrupted)
        expect(
          () => ComicArchiveWorker.instance.listImages('${tempDir.path}/missing.cb7'),
          throwsA(isA<ComicArchiveException>().having((e) => e.code, 'code', ComicArchiveErrorCode.ioError)),
        );
      },
    );
  });
}
