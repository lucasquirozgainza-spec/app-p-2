import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../db/database_helper.dart';
import 'app_state.dart';
import 'cloud.dart';
import 'sync_remoto.dart';

/// Fotos de DATOS FIJOS (vehículos, residentes, recurrentes).
///
/// Antes vivían en fotos/ junto a las de los registros, y la limpieza por
/// meses las borraba (o se perdían al reinstalar / cambiar de celular).
/// Ahora:
/// - se guardan en su propia carpeta (fijas/), que la limpieza NO toca;
/// - las de VEHÍCULOS se respaldan en la nube (foto_url viaja con la lista),
///   así reaparecen en otro celular o tras reinstalar la app.
/// - Residentes y recurrentes (pueden ser fotos de personas o carnets) NO
///   se suben: solo se protegen en el celular.
class FotosFijas {
  static const tablas = ['vehiculos', 'residentes', 'recurrentes'];
  static const conNube = {'vehiculos'};
  static Directory? _dir;
  static bool _enCurso = false;
  static bool _otraVez = false;

  static Future<Directory> carpeta() async {
    final c = _dir;
    if (c != null) return c;
    final base = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(base.path, 'fijas'));
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  static String _nuevo(Directory d, String t) =>
      p.join(d.path, '${t}_${DateTime.now().microsecondsSinceEpoch}.jpg');

  /// Ordena, respalda y recupera las fotos fijas del edificio actual.
  static Future<void> asegurar({String? soloTabla}) async {
    if (_enCurso) {
      _otraVez = true;
      return;
    }
    _enCurso = true;
    try {
      do {
        _otraVez = false;
        for (final t in tablas) {
          if (soloTabla != null && t != soloTabla) continue;
          try {
            await _tabla(t);
          } catch (_) {}
        }
      } while (_otraVez);
    } finally {
      _enCurso = false;
    }
  }

  static Future<void> _tabla(String t) async {
    final db = await DB.instance.database;
    final dir = await carpeta();
    final ed = AppState.instance.edificioId;
    final nube = conNube.contains(t);
    final rows = await db.query(t,
        columns: ['id', 'foto', if (nube) 'foto_url'], where: 'edificio=?', whereArgs: [ed]);
    var publicar = false;
    for (final r in rows) {
      final id = r['id'];
      var foto = '${r['foto'] ?? ''}';
      var url = nube ? '${r['foto_url'] ?? ''}' : '';
      var existe = foto.isNotEmpty && File(foto).existsSync();

      // 1) Foto nueva o todavía en fotos/: copia a fijas/ (la limpieza no la borra).
      if (existe && !p.isWithin(dir.path, foto)) {
        try {
          final dest = _nuevo(dir, t);
          await File(foto).copy(dest);
          foto = dest;
          final cambios = <String, Object?>{'foto': dest};
          if (nube) {
            cambios['foto_url'] = null; // foto distinta: se vuelve a respaldar
            url = '';
          }
          await db.update(t, cambios, where: 'id=?', whereArgs: [id]);
        } catch (_) {}
      }
      if (!nube || AppState.instance.soloLocal) continue;

      // 2) Respaldo en la nube.
      if (existe && url.isEmpty) {
        final u = await Cloud.subirFoto(foto, carpeta: 'fijas', sufijo: '_$t');
        if (u != null) {
          await db.update(t, {'foto_url': u}, where: 'id=?', whereArgs: [id]);
          publicar = true;
        }
        continue;
      }

      // 3) Falta en este celular pero está en la nube: se descarga.
      if (!existe && url.startsWith('http')) {
        try {
          final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 40));
          if (resp.statusCode == 200 && resp.bodyBytes.length > 500) {
            final ext = url.toLowerCase().endsWith('.webp') ? '.webp' : '.jpg';
            final dest = _nuevo(dir, t).replaceFirst(RegExp(r'\.jpg$'), ext);
            await File(dest).writeAsBytes(resp.bodyBytes);
            await db.update(t, {'foto': dest}, where: 'id=?', whereArgs: [id]);
            existe = true;
          }
        } catch (_) {}
      }
    }
    if (publicar) await SyncRemoto.publicarDatos(t);
  }
}
