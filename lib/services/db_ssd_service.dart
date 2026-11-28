import 'dart:convert';
import 'dart:io';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class DbSsdService {
  String? ssdRootPath;
  List<Map<String, dynamic>> _allSongs = [];
  Map<String, String> scannedFiles = {};

  bool get isDbReady => _allSongs.isNotEmpty;
  int get scannedFileCount => _allSongs.length;

  static const Set<String> _mediaExts = {
    '.dat', '.vob', '.vro', '.ifo', '.bup', '.iso',
    '.mpg', '.mpeg', '.mepg', '.mpe', '.mpv', '.mp2', '.m2v', '.m1v', '.mpeg2', '.mpeg4',
    '.mp4', '.m4v', '.mov', '.qt', '.f4v',
    '.avi', '.wmv', '.asf', '.divx', '.xvid',
    '.mkv', '.webm', '.flv', '.swf', '.ogv', '.ogg',
    '.ts', '.mts', '.m2ts', '.tod', '.mod', '.trp', '.tp',
    '.3gp', '.3g2', '.3gpp', '.rm', '.rmvb', '.rv', '.dv', '.nsv', '.amv',
    '.mp3', '.wav', '.wma', '.m4a', '.aac', '.flac', '.cdg', '.kar', '.mid', '.midi',
  };

  /// မြန်မာစာလုံး၏ အစဗျည်း (က - အ) ကို ဖော်ထုတ်ပေးခြင်း
  String _extractMyanmarInitial(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return '';
    for (int i = 0; i < clean.length; i++) {
      final code = clean.codeUnitAt(i);
      if (code >= 0x1000 && code <= 0x1021) {
        return String.fromCharCode(code);
      }
    }
    return clean[0].toUpperCase();
  }

  Future<void> initDatabases() async {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final currentDir = Directory.current.path;

    final possibleDirs = <String>[
      if (ssdRootPath != null && ssdRootPath!.isNotEmpty) ...[
        ssdRootPath!,
        Directory(ssdRootPath!).parent.path,
      ],
      exeDir,
      currentDir,
      r'D:\Karaoke',
      r'E:\Karaoke',
      r'F:\Karaoke',
      r'G:\Karaoke',
      r'C:\Karaoke',
    ];

    for (final dir in possibleDirs) {
      if (dir.isEmpty) continue;
      final csvFile = File(p.join(dir, 'karaoke_song_list.csv'));
      if (await csvFile.exists()) {
        await loadCsvFile(csvFile.path);
        if (_allSongs.isNotEmpty) return;
      }
    }
  }

  Future<int> loadCsvFile(String csvPath) async {
    try {
      final file = File(csvPath);
      if (!await file.exists()) return 0;

      String rawText = await file.readAsString(encoding: utf8);
      if (rawText.startsWith('\uFEFF')) {
        rawText = rawText.substring(1);
      }

      final rows = const CsvToListConverter(eol: '\n', shouldParseNumbers: false)
          .convert(rawText);

      final List<Map<String, dynamic>> loaded = [];
      scannedFiles.clear();

      for (int i = 0; i < rows.length; i++) {
        final row = rows[i];
        if (row.length < 3) continue;

        final col0 = row[0].toString().trim();
        final col1 = row[1].toString().trim();
        final col2 = row[2].toString().trim();
        final col3 = row.length >= 4 ? row[3].toString().trim() : '';

        if (i == 0 && col0.toLowerCase().contains('song')) continue;
        if (col0.isEmpty && col1.isEmpty) continue;

        final initials = '${_extractMyanmarInitial(col1)}${_extractMyanmarInitial(col2)}';

        loaded.add({
          'code': col0,
          'song_no': int.tryParse(col0.replaceAll(RegExp(r'[^0-9]'), '')) ?? i,
          'title': col1,
          'artist': col2,
          'initials': initials,
          'direct_path': col3,
        });

        if (col3.isNotEmpty) {
          scannedFiles[col0.toLowerCase()] = col3;
        }
      }

      _allSongs = loaded;
      return _allSongs.length;
    } catch (_) {
      return 0;
    }
  }
  Future<void> loadSavedSsdPath() async {
    final prefs = await SharedPreferences.getInstance();
    ssdRootPath = prefs.getString('ssd_root_path');
    if (ssdRootPath != null && await Directory(ssdRootPath!).exists()) {
      await initDatabases();
      await scanSsdFolder(ssdRootPath!);
    } else {
      await autoDetectUsbDrive();
    }
  }

  Future<int> autoDetectUsbDrive() async {
    const driveLetters = ['D', 'E', 'F', 'G', 'H', 'I', 'J', 'K'];
    for (final letter in driveLetters) {
      final karaokeSub = Directory('$letter:\\Karaoke');
      if (await karaokeSub.exists()) {
        ssdRootPath = karaokeSub.path;
        await initDatabases();
        await scanSsdFolder(karaokeSub.path);
        if (_allSongs.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('ssd_root_path', karaokeSub.path);
          return _allSongs.length;
        }
      }
    }
    return _allSongs.length;
  }

  Future<int> pickAndScanSsdFolder() async {
    final selectedDir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'သီချင်း Folder (သို့မဟုတ် karaoke_song_list.csv ရှိရာ Folder) ရွေးချယ်ပါ',
    );
    if (selectedDir != null && selectedDir.isNotEmpty) {
      ssdRootPath = selectedDir;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('ssd_root_path', selectedDir);
      _allSongs.clear();
      await initDatabases();
      await scanSsdFolder(selectedDir);
    }
    return _allSongs.length;
  }

  Future<int> scanSsdFolder(String rootPath) async {
    scannedFiles.clear();
    final List<Map<String, dynamic>> loaded = [];
    final dir = Directory(rootPath);
    if (!await dir.exists()) return 0;

    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          final filePath = entity.path;
          final ext = p.extension(filePath).toLowerCase();
          if (!_mediaExts.contains(ext)) continue;

          final baseName = p.basenameWithoutExtension(filePath).trim();
          final firstDash = baseName.indexOf('-');
          final lastDash = baseName.lastIndexOf('-');

          if (firstDash > 0 && lastDash > firstDash) {
            final code = baseName.substring(0, firstDash).trim();
            final title = baseName.substring(firstDash + 1, lastDash).trim();
            final artist = baseName.substring(lastDash + 1).trim();

            scannedFiles[code.toLowerCase()] = filePath;

            if (_allSongs.isEmpty) {
              loaded.add({
                'code': code,
                'song_no': int.tryParse(code.replaceAll(RegExp(r'[^0-9]'), '')) ?? loaded.length + 1,
                'title': title,
                'artist': artist,
                'initials': '${_extractMyanmarInitial(title)}${_extractMyanmarInitial(artist)}',
                'direct_path': filePath,
              });
            }
          }
        }
      }
    } catch (_) {}

    if (_allSongs.isEmpty && loaded.isNotEmpty) {
      loaded.sort((a, b) => (a['song_no'] as int).compareTo(b['song_no'] as int));
      _allSongs = loaded;
    }
    return _allSongs.length;
  }
  List<Map<String, dynamic>> searchSongs({
    String mode = 'ALL',
    String query = '',
    bool fullText = false,
  }) {
    final q = query.trim().toLowerCase();
    final m = mode.toUpperCase();

    if (q.isEmpty) return _allSongs;

    return _allSongs.where((s) {
      final code = (s['code'] ?? '').toString().toLowerCase();
      final title = (s['title'] ?? '').toString().toLowerCase();
      final artist = (s['artist'] ?? '').toString().toLowerCase();

      if (m == 'NUMBER' || m == 'CODE') {
        return code.contains(q);
      }

      if (fullText) {
        return title.contains(q) || artist.contains(q) || code.contains(q);
      } else {
        return title.startsWith(q) ||
            title.contains(q) ||
            artist.startsWith(q) ||
            code.contains(q);
      }
    }).toList();
  }

  List<Map<String, dynamic>> getDistinctArtists({
    String initial = '',
    bool fullText = false,
  }) {
    final q = initial.trim().toLowerCase();
    final Map<String, int> artistCounts = {};

    for (final s in _allSongs) {
      final artist = (s['artist'] ?? '').toString().trim();
      if (artist.isEmpty) continue;
      artistCounts[artist] = (artistCounts[artist] ?? 0) + 1;
    }

    final List<Map<String, dynamic>> results = [];
    artistCounts.forEach((artistName, count) {
      final lower = artistName.toLowerCase();
      final firstChar = _extractMyanmarInitial(artistName).toLowerCase();

      bool matches = true;
      if (q.isNotEmpty) {
        if (fullText) {
          matches = lower.contains(q);
        } else {
          matches = firstChar.startsWith(q) || lower.startsWith(q);
        }
      }

      if (matches) {
        results.add({
          'artist': artistName,
          'songCount': count,
        });
      }
    });

    results.sort((a, b) =>
        (a['artist'] as String).compareTo(b['artist'] as String));
    return results;
  }

  List<Map<String, dynamic>> getSongsByExactField({
    required String field,
    required String value,
  }) {
    final cleanVal = value.trim().toLowerCase();
    return _allSongs.where((s) {
      final fieldVal = (s[field] ?? '').toString().trim().toLowerCase();
      return fieldVal == cleanVal;
    }).toList();
  }

  Future<String?> resolveSongFilePath(Map<String, dynamic> song) async {
    final String? direct = song['direct_path']?.toString();
    if (direct != null && direct.isNotEmpty && await File(direct).exists()) {
      return direct;
    }

    final String code = (song['code'] ?? '').toString().trim().toLowerCase();
    final found = scannedFiles[code];
    if (found != null && await File(found).exists()) {
      return found;
    }

    return null;
  }
  /// ArtistPhotos Folder ထဲမှ အဆိုတော်ဓာတ်ပုံ ရှာဖွေပေးခြင်း
  Future<File?> getArtistPhotoFile(String artistName) async {
    final cleanName = artistName.trim();
    if (cleanName.isEmpty) return null;

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidateDirs = <String>[
      if (ssdRootPath != null && ssdRootPath!.isNotEmpty) ...[
        p.join(ssdRootPath!, 'ArtistPhotos'),
        p.join(Directory(ssdRootPath!).parent.path, 'ArtistPhotos'),
      ],
      p.join(exeDir, 'ArtistPhotos'),
      p.join(Directory.current.path, 'ArtistPhotos'),
    ];

    const exts = ['.jpg', '.jpeg', '.png', '.webp'];
    for (final dirPath in candidateDirs) {
      for (final ext in exts) {
        final f = File(p.join(dirPath, '$cleanName$ext'));
        if (await f.exists()) return f;
      }
    }
    return null;
  }
}



