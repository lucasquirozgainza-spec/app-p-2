import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../db/database_helper.dart';
import 'app_state.dart';
import 'docs_cripto.dart';
import 'img_util.dart';

/// Copia para la nube (respaldo en Dart): máx 1920 px, JPEG calidad 82.
/// Se ejecuta en un isolate (compute) para no trabar la interfaz.
Uint8List? _comprimirFotoBytes(Uint8List input) {
  try {
    final decoded = img.decodeImage(input);
    if (decoded == null) return null;
    // Aplicar la orientación EXIF para que la miniatura no salga volteada.
    final upright = img.bakeOrientation(decoded);
    final resized = upright.width > 1600 ? img.copyResize(upright, width: 1600) : upright;
    return Uint8List.fromList(img.encodeJpg(resized, quality: 72));
  } catch (_) {
    return null;
  }
}

/// Capa ONLINE con REST directo a Supabase (PostgREST).
///
/// Importante: las claves nuevas de Supabase (sb_publishable_...) SOLO se
/// pueden enviar en el header `apikey`, NO en `Authorization: Bearer`. Por eso
/// usamos REST directo (y no la librería supabase_flutter, que manda el Bearer
/// y provocaba error 401 → los datos no se cruzaban).
class Cloud {
  /// Servidor por defecto. Se puede cambiar SIN reinstalar la app: al abrir,
  /// la app lee servidor.json en la página de Osiris (GitHub) y, si indica otro
  /// servidor, lo usa y lo recuerda.
  static const String _urlDef = 'https://sxyxklzgjukokgvmxiif.supabase.co';
  static const String _keyDef = 'sb_publishable_1sl0nTk6US5BygdM-_Zd0w_SIlGcLpp';
  static const List<String> _fuentesServidor = [
    'https://lucasquirozgainza-spec.github.io/SUPERVISION-OSIRIS/servidor.json',
  ];
  static String url = _urlDef;
  static String anonKey = _keyDef;
  static String get _rest => '$url/rest/v1';

  /// Carga el servidor guardado y, en segundo plano, revisa si cambió.
  static Future<void> cargarServidor() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final u = prefs.getString('srv_url'), k = prefs.getString('srv_key');
      if (u != null && u.startsWith('https://') && k != null && k.isNotEmpty) {
        url = u;
        anonKey = k;
      }
    } catch (_) {}
    () async {
      for (final f in _fuentesServidor) {
        try {
          final r = await http.get(Uri.parse('$f?t=${DateTime.now().millisecondsSinceEpoch}')).timeout(const Duration(seconds: 8));
          if (r.statusCode != 200) continue;
          final j = jsonDecode(r.body);
          final u = '${j['url'] ?? ''}'.trim(), k = '${j['key'] ?? ''}'.trim();
          if (!u.startsWith('https://') || !u.contains('.supabase.co') || k.isEmpty) continue;
          if (u != url || k != anonKey) {
            url = u;
            anonKey = k;
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('srv_url', u);
            await prefs.setString('srv_key', k);
          }
          return;
        } catch (_) {}
      }
    }();
  }

  static bool enabled = true;
  static String deviceId = 'device';
  static String? lastError;

  /// Encabezados solo con la clave pública (almacenamiento de fotos).
  static Map<String, String> get _hAnon => {
        'apikey': anonKey,
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  static Map<String, String> get _h => _hAnon;

  static Future<Map<String, String>> _hdr() async => _hAnon;

  static Future<void> init() async {
    await cargarServidor();
    // ID ÚNICO por instalación. OJO: androidInfo.id es el Build.ID del sistema
    // y es IGUAL en teléfonos del mismo modelo/firmware, así que NO sirve para
    // distinguir dispositivos (hacía que las presencias se pisaran entre sí y
    // que un guardia "tapara" a otro). Generamos un id propio y lo guardamos.
    try {
      final prefs = await SharedPreferences.getInstance();
      var uid = prefs.getString('device_uid');
      if (uid == null || uid.isEmpty) {
        String base = '';
        try {
          final info = await DeviceInfoPlugin().androidInfo;
          base = '${info.manufacturer}_${info.model}'.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
        } catch (_) {}
        final rnd = Random();
        final r = List.generate(12, (_) => rnd.nextInt(36).toRadixString(36)).join();
        uid = '${base}_${DateTime.now().millisecondsSinceEpoch}_$r';
        await prefs.setString('device_uid', uid);
      }
      deviceId = uid;
    } catch (_) {
      // Sin preferencias: id temporal propio (nunca el genérico "device",
      // que es igual en todos los celulares).
      if (deviceId == 'device') deviceId = 'tmp_${DateTime.now().microsecondsSinceEpoch}';
    }
    enabled = true;
    DocsCripto.llave(); // llave pública de documentos (segundo plano)
  }

  /// Prueba de conexión: inserta un evento de prueba y lee la tabla.
  static Future<String> probar() async {
    try {
      final r = await http.post(
        Uri.parse('$_rest/eventos'),
        headers: {...await _hdr(), 'Prefer': 'return=minimal'},
        body: jsonEncode({
          'tipo': 'Prueba de conexión',
          'edificio': AppState.instance.edificioId,
          'guardia': AppState.instance.userNombre ?? 'Prueba',
          'detalle': {'device': deviceId},
          'device_id': deviceId,
        }),
      ).timeout(const Duration(seconds: 15));
      if (r.statusCode >= 200 && r.statusCode < 300) {
        await heartbeat();
        await vaciarCola(); // aprovecha para enviar lo pendiente
        final n = await pendientes();
        return 'OK · La nube respondió (código ${r.statusCode}).\n'
            '${n == 0 ? 'Todo lo registrado en este celular ya está en la nube.' : 'Quedan $n registro(s) por subir en este celular.${lastError != null ? '\nÚltimo error: $lastError' : ''}'}';
      }
      lastError = 'probar ${r.statusCode}: ${r.body}';
      return 'ERROR ${r.statusCode}: ${r.body}';
    } catch (e) {
      lastError = 'probar: $e';
      return 'ERROR de red: $e';
    }
  }

  /// Sube un evento (turno, visita, ronda, incidente...) a la nube.
  ///
  /// El evento se guarda PRIMERO en la cola local (tabla cola_nube) y después
  /// se envía. Así, sin señal no se pierde: se reintenta en cada latido.
  /// Cada evento lleva un `uid` único y la hora REAL (`ts`) en el detalle:
  /// - el uid evita duplicados si un envío llegó al servidor pero la respuesta
  ///   se cortó (antes de reenviar se pregunta si ya existe);
  /// - ts es la hora en que pasó, aunque se suba horas después (created_at
  ///   en la nube es la hora de SUBIDA).
  /// [edificio]: por defecto el activo de este celular.
  /// Cada registro lleva el CI del guardia de turno (`guard_ci`): así el
  /// historial y las horas de cada guardia salen SOLO de lo suyo.
  static Future<void> evento(String tipo,
      {String? guardia, String? edificio, Map<String, dynamic>? detalle}) async {
    if (AppState.instance.soloLocal) return; // edificio sin conexión
    final ed = edificio ?? AppState.instance.edificioId;
    // Altas/bajas/config no son registros de un guardia de turno.
    final interno = const {'Guardia', 'GuardiaBaja', 'Config', 'AdminPass', 'Equipo', 'AjustesEquipo', 'Datos'}.contains(tipo);
    final ci = interno ? null : AppState.instance.guardCi;
    await _encolar({
      'tipo': tipo,
      'edificio': ed,
      'guardia': guardia ?? AppState.instance.userNombre,
      // Se adjunta el bloque de este celular para distinguir el origen
      // dentro del mismo edificio.
      'detalle': {
        if (ci != null && ci.isNotEmpty) 'guard_ci': ci,
        ...(detalle ?? const {}),
        // (en altas/bajas el bloque es el del GUARDIA, no el del celular)
        if (!interno && AppState.instance.bloque.isNotEmpty) 'bloque': AppState.instance.bloque,
      },
    });
  }

  /// Evento CON fotos: se guarda en la cola AL INSTANTE (con su hora real) y
  /// las fotos se suben cuando la cola lo envía. Antes se subían primero y el
  /// evento se creaba recién al terminar: si Android cerraba la app (p. ej. al
  /// abrir WhatsApp) o no había señal, la ronda se perdía sin dejar rastro.
  static Future<void> eventoConFotos(String tipo,
      {String? guardia, String? edificio, Map<String, dynamic>? detalle,
      List<String?> fotos = const [], String campo = 'foto_url', String sufijo = '', int max = 6,
      bool soloSiHayFoto = false, List<String>? calidades, List<String>? etiquetas}) async {
    if (AppState.instance.soloLocal) return;
    // calidad y etiqueta de cada foto (se descartan las que vienen vacías)
    final locales = <String>[], cals = <String>[], etis = <String>[];
    for (int i = 0; i < fotos.length && locales.length < max; i++) {
      final f = fotos[i];
      if (f == null || f.isEmpty) continue;
      locales.add(f);
      cals.add(calidades != null && i < calidades.length ? calidades[i] : 'evidencia');
      etis.add(etiquetas != null && i < etiquetas.length ? etiquetas[i] : '');
    }
    if (soloSiHayFoto && locales.isEmpty) return;
    final ed = edificio ?? AppState.instance.edificioId;
    final ci = AppState.instance.guardCi;
    await _encolar({
      'tipo': tipo,
      'edificio': ed,
      'guardia': guardia ?? AppState.instance.userNombre,
      'detalle': {
        if (ci != null && ci.isNotEmpty) 'guard_ci': ci,
        ...(detalle ?? const {}),
        if (AppState.instance.bloque.isNotEmpty) 'bloque': AppState.instance.bloque,
      },
      if (locales.isNotEmpty) '_fotos': {'rutas': locales, 'campo': campo, 'sufijo': sufijo, 'cals': cals, 'etis': etis},
    });
  }

  /// Sube las fotos pendientes de una fila de la cola y deja el cuerpo listo
  /// para enviar (sin la marca interna `_fotos`).
  static Future<String> _prepararFotos(String body, int intentos) async {
    final m = jsonDecode(body);
    if (m is! Map || (m['_fotos'] == null && m['_cifrar'] == null)) return body;
    // Carnets / CI: sin la llave pública todavía, la fila ESPERA en el
    // celular (nunca se sube un documento sin cifrar).
    LlaveDocs? llave;
    final fotosTmp = m['_fotos'] is Map ? Map<String, dynamic>.from(m['_fotos'] as Map) : const <String, dynamic>{};
    final hayDoc = List<String>.from((fotosTmp['etis'] as List?) ?? const []).any(DocsCripto.etiquetasDoc.contains);
    if (m['_cifrar'] != null || hayDoc) {
      llave = await DocsCripto.llave();
      if (llave == null) throw const SinLlaveDocs();
    }
    final det0 = Map<String, dynamic>.from((m['detalle'] as Map?) ?? const {});
    if (m['_cifrar'] is Map && (m['_cifrar'] as Map).isNotEmpty) {
      final campos = Map<String, dynamic>.from(m['_cifrar'] as Map);
      det0['cifrado'] = await DocsCripto.cifrarTexto(llave!, campos);
      det0['cifrado_campos'] = campos.keys.toList();
      det0['cifrado_kid'] = llave!.kid;
    }
    m['detalle'] = det0;
    m.remove('_cifrar');
    if (m['_fotos'] == null) return jsonEncode(m);
    final f = Map<String, dynamic>.from(m['_fotos'] as Map);
    final rutas = List<String>.from((f['rutas'] as List?) ?? const []);
    final campo = (f['campo'] as String?) ?? 'foto_url';
    final sufijo = (f['sufijo'] as String?) ?? '';
    final cals = List<String>.from((f['cals'] as List?) ?? const []);
    final etis = List<String>.from((f['etis'] as List?) ?? const []);
    final urls = <String>[], tipos = <String>[];
    final docs = <Map<String, dynamic>>[];
    for (int i = 0; i < rutas.length; i++) {
      if (!await File(rutas[i]).exists()) continue; // foto borrada: el evento va igual
      final eti = i < etis.length ? etis[i] : '';
      if (DocsCripto.etiquetasDoc.contains(eti)) {
        // Carnet / documento: SOLO cifrado (sin enlace público).
        final ruta = await subirDocCifrado(rutas[i], llave!, sufijo: '_$i');
        if (ruta == null) {
          if (intentos < 40) throw Exception('documento sin subir');
          continue; // nunca se sube sin cifrar: tras muchos intentos va sin él
        }
        docs.add({'p': ruta, 'e': eti, 'k': llave!.kid});
        continue;
      }
      final u = await subirFoto(rutas[i], sufijo: rutas.length > 1 ? '${sufijo}_$i' : sufijo,
          cal: i < cals.length ? cals[i] : 'evidencia');
      if (u == null) {
        // Sin señal: se reintenta luego. Tras muchos intentos, el evento sale
        // igual sin esa foto para no trabar la cola.
        if (intentos < 8) throw Exception('foto sin subir');
        continue;
      }
      urls.add(u);
      tipos.add(i < etis.length ? etis[i] : '');
    }
    final det = Map<String, dynamic>.from((m['detalle'] as Map?) ?? const {});
    if (docs.isNotEmpty) det['docs'] = docs;
    if (tipos.any((t) => t.isNotEmpty)) det['fotos_tipo'] = tipos;
    if (urls.isNotEmpty) {
      if (campo == 'fotos_url') {
        det['fotos_url'] = urls;
      } else {
        det['foto_url'] = urls.first;
        if (urls.length > 1) det['fotos_url'] = urls;
      }
    }
    final out = Map<String, dynamic>.from(m)..remove('_fotos');
    out['detalle'] = det;
    return jsonEncode(out);
  }

  static int _seq = 0;
  static String nuevoUid() =>
      '${deviceId}_${DateTime.now().microsecondsSinceEpoch}_${(_seq++) % 1000}';

  static Future<void> _encolar(Map<String, dynamic> fila) async {
    final uid = nuevoUid();
    final det = Map<String, dynamic>.from((fila['detalle'] as Map?) ?? const {});
    det['uid'] = uid;
    det['ts'] ??= DateTime.now().toUtc().toIso8601String();
    // CI / documento de visitas, huéspedes y repartidores: viajan cifrados
    // (se cifran al enviar, con la llave pública del dueño).
    final cifrar = <String, dynamic>{};
    if (DocsCripto.tiposSensibles.contains(fila['tipo'])) {
      for (final c in DocsCripto.camposSensibles) {
        final v = det[c];
        if (v != null && '$v'.trim().isNotEmpty) cifrar[c] = '$v'.trim();
        det.remove(c);
      }
    }
    await _guardarEnCola('eventos', uid, {
      ...fila,
      'detalle': det,
      'device_id': deviceId,
      if (cifrar.isNotEmpty) '_cifrar': cifrar,
    });
  }

  static Future<void> _guardarEnCola(String tabla, String uid, Map<String, dynamic> fila) async {
    final body = jsonEncode(fila);
    try {
      final db = await DB.instance.database;
      await db.insert('cola_nube', {
        'uid': uid,
        'tabla': tabla,
        'body': body,
        'intentos': 0,
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      // Si la base local fallara, al menos intentarlo directo una vez.
      lastError = 'cola: $e';
      try {
        await http.post(Uri.parse('$_rest/$tabla'),
                headers: {...await _hdr(), 'Prefer': 'return=minimal'}, body: body)
            .timeout(const Duration(seconds: 12));
      } catch (_) {}
      return;
    }
    // No se espera: la pantalla sigue al instante.
    vaciarCola();
  }

  static bool _vaciando = false;

  /// Envía lo pendiente de la cola, en orden. Nunca corre dos veces a la vez.
  /// Se llama al crear un evento, al arrancar y en cada latido.
  static Future<void> vaciarCola() async {
    if (_vaciando || AppState.instance.soloLocal) return;
    _vaciando = true;
    try {
      final db = await DB.instance.database;
      final esperan = <String>{}; // sin llave de documentos todavía
      while (true) {
        final filas = await db.query('cola_nube',
            where: esperan.isEmpty ? null : 'uid NOT IN (${List.filled(esperan.length, '?').join(',')})',
            whereArgs: esperan.isEmpty ? null : esperan.toList(),
            orderBy: 'rowid', limit: 20);
        if (filas.isEmpty) break;
        for (final row in filas) {
          final uid = row['uid'] as String;
          final tabla = (row['tabla'] as String?) ?? 'eventos';
          final intentos = (row['intentos'] as int?) ?? 0;
          // Un reintento puede ser de un envío que SÍ llegó (se cortó la
          // respuesta): si ya está en la nube, no se vuelve a subir.
          if (intentos > 0) {
            final filtro = tabla == 'eventos' ? 'detalle->>uid' : 'uid';
            final q = await http
                .get(Uri.parse('$_rest/$tabla?select=id&$filtro=eq.${Uri.encodeComponent(uid)}&limit=1'),
                    headers: await _hdr())
                .timeout(const Duration(seconds: 12));
            if (q.statusCode < 300 && q.body.trim() != '[]') {
              await db.delete('cola_nube', where: 'uid=?', whereArgs: [uid]);
              continue;
            }
          }
          // Fotos pendientes: se suben ahora y el cuerpo queda guardado ya con
          // los links (si se corta, no se vuelven a subir).
          var body = row['body'] as String;
          if (body.contains('"_fotos"') || body.contains('"_cifrar"')) {
            try {
              await db.rawUpdate('UPDATE cola_nube SET intentos = intentos + 1 WHERE uid=?', [uid]);
              body = await _prepararFotos(body, intentos);
            } on SinLlaveDocs {
              await db.rawUpdate('UPDATE cola_nube SET intentos = ? WHERE uid=?', [intentos, uid]);
              lastError = 'Documentos protegidos: esperando la llave del monitor';
              esperan.add(uid);
              continue;
            }
            await db.update('cola_nube', {'body': body}, where: 'uid=?', whereArgs: [uid]);
          } else {
            await db.rawUpdate('UPDATE cola_nube SET intentos = intentos + 1 WHERE uid=?', [uid]);
          }
          final r = await http
              .post(Uri.parse('$_rest/$tabla'),
                  headers: {...await _hdr(), 'Prefer': 'return=minimal'}, body: body)
              .timeout(const Duration(seconds: 12));
          final c = r.statusCode;
          if (c < 300 || c == 409) {
            // 409 = ya existía (mismo uid): no se sube dos veces.
            await db.delete('cola_nube', where: 'uid=?', whereArgs: [uid]);
          } else if (c == 400 || c == 413 || c == 415 || c == 422) {
            // 402 = nube suspendida por cuota: NO se descarta, se reintenta.
            // Rechazo definitivo (fila inválida): se descarta para no trabar
            // la cola para siempre.
            lastError = '$tabla $c: ${r.body}';
            await db.delete('cola_nube', where: 'uid=?', whereArgs: [uid]);
          } else {
            // Sin permiso (sesión vencida / celular desvinculado) o servidor
            // con problemas: se conserva y se reintenta en el próximo latido.
            lastError = '$tabla $c: ${r.body}';
            return;
          }
        }
      }
    } catch (e) {
      lastError = 'cola: $e'; // sin señal: se reintenta después
    } finally {
      _vaciando = false;
    }
  }

  /// Eventos que todavía no llegaron a la nube.
  static Future<int> pendientes() async {
    try {
      final db = await DB.instance.database;
      final r = await db.rawQuery('SELECT COUNT(*) AS n FROM cola_nube');
      return (r.first['n'] as int?) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// El admin publica la configuración (módulos) de un edificio para que los
  /// OTROS dispositivos de ese edificio la reciban. Se guarda como un evento
  /// 'Config' con el JSON de módulos. Pasa por la cola (no se pierde sin red).
  static Future<void> pushConfig(String edificio, String modulosJson) async {
    if (AppState.instance.soloLocal) return;
    await _encolar({
      'tipo': 'Config',
      'edificio': edificio,
      'guardia': AppState.instance.userNombre ?? 'Admin',
      'detalle': {'modulos': modulosJson},
    });
  }

  /// Publica la contraseña de admin (hash + salt, NO texto plano) para que los
  /// otros dispositivos la adopten. Se guarda como evento 'AdminPass'.
  static Future<void> pushAdminPass(String usuario, String salt, String hash) async {
    if (AppState.instance.soloLocal) return;
    await _encolar({
      'tipo': 'AdminPass',
      'edificio': '*',
      'guardia': 'Admin',
      'detalle': {'usuario': usuario, 'salt': salt, 'hash': hash},
    });
  }

  /// Trae la última contraseña de admin publicada (o null).
  static Future<Map<String, dynamic>?> ultimaAdminPass() async {
    if (AppState.instance.soloLocal) return null;
    try {
      final params = ['select=created_at,detalle', 'tipo=eq.AdminPass', 'order=created_at.desc', 'limit=1'];
      final r = await http.get(Uri.parse('$_rest/eventos?${params.join('&')}'), headers: await _hdr())
          .timeout(const Duration(seconds: 12));
      if (r.statusCode >= 300) return null;
      final list = jsonDecode(r.body) as List;
      if (list.isEmpty) return null;
      final row = list.first as Map<String, dynamic>;
      final det = row['detalle'];
      if (det is! Map || det['salt'] == null || det['hash'] == null) return null;
      return {'created_at': row['created_at'], 'usuario': det['usuario'], 'salt': det['salt'], 'hash': det['hash']};
    } catch (e) {
      lastError = 'ultimaAdminPass: $e';
      return null;
    }
  }

  /// Trae la última configuración publicada para [edificio] (o null).
  /// Devuelve {created_at, modulos}.
  static Future<Map<String, dynamic>?> ultimaConfig(String edificio) async {
    if (AppState.instance.soloLocal) return null;
    try {
      final params = [
        'select=created_at,detalle',
        'tipo=eq.Config',
        'edificio=eq.${Uri.encodeComponent(edificio)}',
        'order=created_at.desc',
        'limit=1',
      ];
      final r = await http.get(Uri.parse('$_rest/eventos?${params.join('&')}'), headers: await _hdr())
          .timeout(const Duration(seconds: 12));
      if (r.statusCode >= 300) return null;
      final list = jsonDecode(r.body) as List;
      if (list.isEmpty) return null;
      final row = list.first as Map<String, dynamic>;
      final det = row['detalle'];
      final modulos = det is Map ? det['modulos'] : null;
      if (modulos == null) return null;
      return {'created_at': row['created_at'], 'modulos': modulos};
    } catch (e) {
      lastError = 'ultimaConfig: $e';
      return null;
    }
  }

  /// Actualiza la presencia del equipo/guardia (upsert por device_id).
  /// Si se pasan lat/lng, guarda la ubicacion actual (monitoreo constante).
  static Future<void> heartbeat({double? lat, double? lng}) async {
    final s = AppState.instance;
    if (s.soloLocal) return; // edificio sin conexión
    try {
      final body = <String, dynamic>{
        'device_id': deviceId,
        'guardia': s.userNombre ?? 'Sin turno',
        'edificio': s.edificioId,
        'en_turno': s.turnoActivoId != null,
        'last_seen': DateTime.now().toUtc().toIso8601String(),
      };
      if (lat != null && lng != null) {
        body['lat'] = lat;
        body['lng'] = lng;
      }
      final uri = Uri.parse('$_rest/presencia?on_conflict=device_id');
      final headers = {...await _hdr(), 'Prefer': 'resolution=merge-duplicates,return=minimal'};
      var r = await http.post(uri, headers: headers, body: jsonEncode(body)).timeout(const Duration(seconds: 12));
      // Si la tabla no tiene columnas lat/lng (no se corrió esa migración en
      // Supabase), reintenta sin ubicacion para no cortar la presencia.
      if (r.statusCode >= 300 && body.containsKey('lat')) {
        body.remove('lat');
        body.remove('lng');
        r = await http.post(uri, headers: headers, body: jsonEncode(body)).timeout(const Duration(seconds: 12));
      }
      if (r.statusCode >= 300) lastError = 'heartbeat ${r.statusCode}: ${r.body}';
    } catch (e) {
      lastError = 'heartbeat: $e';
    }
  }

  /// Lee eventos recientes. Con [edificio] solo trae los de ese edificio.
  /// [lanzar]: si falla, lanza la excepción en vez de devolver [] (para
  /// quien necesita distinguir "sin datos" de "no se pudo leer").
  static Future<List<Map<String, dynamic>>> eventos(
      {String? tipo, String? edificio, int limit = 120, bool lanzar = false}) async {
    if (AppState.instance.soloLocal) return [];
    try {
      final params = <String>['select=*', 'order=created_at.desc', 'limit=$limit'];
      if (tipo != null) params.add('tipo=eq.${Uri.encodeComponent(tipo)}');
      if (edificio != null) params.add(_filtroEdificio(edificio));
      final r = await http.get(Uri.parse('$_rest/eventos?${params.join('&')}'), headers: await _hdr())
          .timeout(const Duration(seconds: 25));
      if (r.statusCode >= 300) {
        lastError = 'eventos ${r.statusCode}: ${r.body}';
        if (lanzar) throw Exception(lastError);
        return [];
      }
      return List<Map<String, dynamic>>.from(jsonDecode(r.body) as List);
    } catch (e) {
      lastError = 'eventos: $e';
      if (lanzar) rethrow;
      return [];
    }
  }

  /// Hora REAL de un evento de la nube, en hora local: la que registró el
  /// celular (detalle.ts) o, en eventos viejos, la de subida (created_at).
  static DateTime? horaEvento(Map<String, dynamic> e) {
    final det = e['detalle'];
    final ts = det is Map ? det['ts'] : null;
    final t = DateTime.tryParse('${ts ?? e['created_at'] ?? ''}');
    return t?.toLocal();
  }

  /// Eventos de turno (ingreso, salida, 24/36 h y correcciones) de un mes
  /// ([mes] = cualquier día de ese mes; por defecto el actual), de TODOS los
  /// edificios o solo de [edificio].
  static Future<List<Map<String, dynamic>>> eventosTurnoMes(
      {DateTime? mes, String? edificio, bool lanzar = false}) async {
    if (AppState.instance.soloLocal) return [];
    try {
      final m = mes ?? DateTime.now();
      // 2 días antes (un turno de 36 h que termina en el mes empezó antes) y
      // 3 después (relevos del borde y eventos subidos tarde, sin señal).
      final desde = DateTime(m.year, m.month, 1).subtract(const Duration(days: 2)).toUtc().toIso8601String();
      final hasta = DateTime(m.year, m.month + 1, 1).add(const Duration(days: 3)).toUtc().toIso8601String();
      final ed = edificio != null ? [_filtroEdificio(edificio)] : const <String>[];
      final inval = '("Ingreso de turno","Salida de turno","Doblar turno")';
      final turnos = await _paginas([
        'tipo=in.${Uri.encodeComponent(inval)}',
        'created_at=gte.${Uri.encodeComponent(desde)}',
        'created_at=lt.${Uri.encodeComponent(hasta)}',
        ...ed,
      ]);
      // Las correcciones pueden hacerse semanas después: sin límite superior.
      final correcciones = await _paginas([
        'tipo=eq.${Uri.encodeComponent('Corrección de turno')}',
        'created_at=gte.${Uri.encodeComponent(desde)}',
        ...ed,
      ]);
      return [...turnos, ...correcciones];
    } catch (e) {
      lastError = 'turnos: $e';
      if (lanzar) rethrow;
      return [];
    }
  }

  /// Registros del mes de UN guardia (por su CI) en un edificio: turnos,
  /// rondas, incidentes, visitas, advertencias...
  static Future<List<Map<String, dynamic>>> registrosGuardia(String edificio, String ci, DateTime mes) async {
    if (AppState.instance.soloLocal) return [];
    try {
      final desde = DateTime(mes.year, mes.month).toUtc().toIso8601String();
      final hasta = DateTime(mes.year, mes.month + 1).add(const Duration(days: 1)).toUtc().toIso8601String();
      return await _paginas([
        'detalle->>guard_ci=eq.${Uri.encodeComponent(ci)}',
        _filtroEdificio(edificio),
        'created_at=gte.${Uri.encodeComponent(desde)}',
        'created_at=lt.${Uri.encodeComponent(hasta)}',
      ]);
    } catch (e) {
      lastError = 'registros: $e';
      return [];
    }
  }

  /// Cantidad de registros por guardia (CI) y tipo en el mes (para tarjetas).
  static Future<Map<String, Map<String, int>>> conteosGuardias(String edificio, DateTime mes) async {
    final out = <String, Map<String, int>>{};
    if (AppState.instance.soloLocal) return out;
    try {
      final desde = DateTime(mes.year, mes.month).toUtc().toIso8601String();
      final hasta = DateTime(mes.year, mes.month + 1).toUtc().toIso8601String();
      final l = await _paginas([
        'detalle->>guard_ci=not.is.null',
        _filtroEdificio(edificio),
        'created_at=gte.${Uri.encodeComponent(desde)}',
        'created_at=lt.${Uri.encodeComponent(hasta)}',
      ], select: 'id,tipo,created_at,ci:detalle->>guard_ci');
      for (final e in l) {
        final m = out.putIfAbsent('${e['ci']}', () => {});
        final t = '${e['tipo']}';
        m[t] = (m[t] ?? 0) + 1;
      }
    } catch (e) {
      lastError = 'conteos: $e';
    }
    return out;
  }

  /// Lee TODAS las filas de una consulta, de a 1000 (el servidor no entrega
  /// más de 1000 por pedido: con un solo pedido se perdían los más nuevos).
  static Future<List<Map<String, dynamic>>> _paginas(List<String> filtros, {String select = '*'}) async {
    const pagina = 1000;
    final out = <Map<String, dynamic>>[];
    for (int offset = 0; offset < 50000; offset += pagina) {
      final params = ['select=$select', ...filtros, 'order=created_at.asc,id.asc', 'limit=$pagina', 'offset=$offset'];
      final r = await http
          .get(Uri.parse('$_rest/eventos?${params.join('&')}'), headers: await _hdr())
          .timeout(const Duration(seconds: 25));
      if (r.statusCode >= 300) throw Exception('turnos ${r.statusCode}: ${r.body}');
      final lote = List<Map<String, dynamic>>.from(jsonDecode(r.body) as List);
      out.addAll(lote);
      if (lote.length < pagina) break;
    }
    return out;
  }

  /// Borra eventos de la nube (para liberar espacio en Supabase). Si se pasa
  /// [edificio], solo borra los de ese edificio; sin edificio, borra todos.
  /// Borra de la nube los eventos con más de [dias] días (auto-limpieza para
  /// que el servidor no se llene). Se llama en cada arranque desde Retention.
  static Future<void> borrarEventosViejos(int dias) async {
    if (AppState.instance.soloLocal) return;
    try {
      final corte = DateTime.now().subtract(Duration(days: dias)).toUtc().toIso8601String();
      // Solo los de ESTE edificio (cada edificio tiene su propio periodo) y
      // nunca los de configuración/guardias: sin ellos un celular nuevo
      // quedaría sin módulos, sin guardias y sin contraseña de admin.
      final ed = AppState.instance.edificioId;
      await http
          .delete(
              Uri.parse('$_rest/eventos?created_at=lt.${Uri.encodeComponent(corte)}'
                  '&edificio=eq.${Uri.encodeComponent(ed)}&$_noSync'),
              headers: await _hdr())
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      lastError = 'borrarViejos: $e';
    }
  }

  /// Borra de la nube, SOLO del edificio indicado, las altas/bajas de un
  /// guardia (por su CI) y, con [conRegistros], todos sus registros.
  static Future<bool> borrarGuardiaNube(String edificio, String ci, {bool conRegistros = false}) async {
    if (AppState.instance.soloLocal) return true;
    try {
      await vaciarCola(); // que no quede nada suyo pendiente de subir
      final ed = Uri.encodeComponent(edificio);
      final c = Uri.encodeComponent(ci);
      final r1 = await http
          .delete(Uri.parse('$_rest/eventos?edificio=eq.$ed&tipo=in.(Guardia,GuardiaBaja)&detalle->>ci=eq.$c'),
              headers: await _hdr())
          .timeout(const Duration(seconds: 20));
      if (r1.statusCode >= 300) {
        lastError = 'borrarGuardia ${r1.statusCode}: ${r1.body}';
        return false;
      }
      if (conRegistros) {
        final r2 = await http
            .delete(Uri.parse('$_rest/eventos?edificio=eq.$ed&detalle->>guard_ci=eq.$c'), headers: await _hdr())
            .timeout(const Duration(seconds: 25));
        if (r2.statusCode >= 300) {
          lastError = 'borrarGuardia ${r2.statusCode}: ${r2.body}';
          return false;
        }
      }
      return true;
    } catch (e) {
      lastError = 'borrarGuardia: $e';
      return false;
    }
  }

  static final String _noSync =
      'tipo=not.in.${Uri.encodeComponent('(Config,AdminPass,Guardia,GuardiaBaja,Equipo,AjustesEquipo,Datos)')}';

  static Future<bool> borrarEventos({String? edificio}) async {
    try {
      // PostgREST exige un filtro. Nunca se borran los eventos de
      // configuración y guardias (los necesitan los celulares nuevos).
      final filtro = edificio != null
          ? 'edificio=eq.${Uri.encodeComponent(edificio)}&$_noSync'
          : 'id=gte.0&$_noSync';
      final r = await http.delete(Uri.parse('$_rest/eventos?$filtro'), headers: await _hdr())
          .timeout(const Duration(seconds: 25));
      if (r.statusCode >= 300) {
        lastError = 'borrar ${r.statusCode}: ${r.body}';
        return false;
      }
      return true;
    } catch (e) {
      lastError = 'borrar: $e';
      return false;
    }
  }

  static String _filtroEdificio(String codigo) => 'edificio=eq.${Uri.encodeComponent(codigo)}';

  /// Presencia de los celulares. Con [edificio], solo los de ese edificio
  /// (un guardia no descarga los datos ni la ubicación de otros edificios).
  static Future<List<Map<String, dynamic>>> presencia({String? edificio}) async {
    if (AppState.instance.soloLocal) return [];
    try {
      final f = edificio == null ? '' : '&${_filtroEdificio(edificio)}';
      final r = await http.get(Uri.parse('$_rest/presencia?select=*&order=last_seen.desc$f'), headers: await _hdr())
          .timeout(const Duration(seconds: 15));
      if (r.statusCode >= 300) {
        lastError = 'presencia ${r.statusCode}: ${r.body}';
        return [];
      }
      return List<Map<String, dynamic>>.from(jsonDecode(r.body) as List);
    } catch (e) {
      lastError = 'presencia: $e';
      return [];
    }
  }

  // ---------------------------------------------------------------------------
  // ALMACENAMIENTO DE FOTOS (Supabase Storage, bucket "osiris")
  // Sube una copia COMPRIMIDA (para ver entre dispositivos). El original en
  // máxima calidad se queda en el teléfono y se comparte por WhatsApp.
  // ---------------------------------------------------------------------------
  static String get _storage => '$url/storage/v1';
  static const String bucket = 'osiris';

  static String _edSafe() =>
      AppState.instance.edificioId.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');

  /// Lectura directa de la API (para la sincronización con el monitor web).
  static Future<List<Map<String, dynamic>>> leer(String consulta) async {
    final r = await http.get(Uri.parse('$_rest/$consulta'), headers: await _hdr()).timeout(const Duration(seconds: 25));
    if (r.statusCode >= 300) throw Exception('leer ${r.statusCode}: ${r.body}');
    return List<Map<String, dynamic>>.from(jsonDecode(r.body) as List);
  }

  /// Borra eventos que cumplan [filtro] (ej. reportes viejos de este equipo).
  static Future<bool> borrarDonde(String filtro) async {
    try {
      final r = await http.delete(Uri.parse('$_rest/eventos?$filtro'), headers: await _hdr())
          .timeout(const Duration(seconds: 20));
      return r.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  /// Sube un archivo TAL CUAL (PDF o imagen de normativas) y devuelve su URL.
  static Future<String?> subirArchivo(String path) async {
    if (AppState.instance.soloLocal) return null;
    try {
      final f = File(path);
      if (!await f.exists()) return null;
      final ext = path.contains('.') ? path.substring(path.lastIndexOf('.') + 1).toLowerCase() : 'pdf';
      final tipo = ext == 'pdf' ? 'application/pdf' : (ext == 'png' ? 'image/png' : 'image/jpeg');
      final name = '${_edSafe()}/docs/${DateTime.now().millisecondsSinceEpoch}_$deviceId.$ext';
      final r = await http
          .post(Uri.parse('$_storage/object/$bucket/$name'),
              headers: {'apikey': anonKey, 'Content-Type': tipo, 'x-upsert': 'true'}, body: await f.readAsBytes())
          .timeout(const Duration(seconds: 60));
      if (r.statusCode >= 300) {
        lastError = 'subirArchivo ${r.statusCode}: ${r.body}';
        return null;
      }
      return '$_storage/object/public/$bucket/$name';
    } catch (e) {
      lastError = 'subirArchivo: $e';
      return null;
    }
  }

  /// Sube UNA foto comprimida y devuelve su URL pública (o null si falla).
  static Future<String?> subirFoto(String path, {String sufijo = '', String cal = 'evidencia', String? carpeta}) async {
    if (AppState.instance.soloLocal) return null; // edificio sin conexión
    try {
      // Si la foto aún se está enderezando en la cola, esperar (tope corto).
      await ImgUtil.esperarPendientes();
      // Documentos: se sube la copia legible (si ya está lista).
      path = await ImgUtil.legible(path);
      final f = File(path);
      if (!await f.exists()) return null;
      // Miniatura NATIVA (rápida, poca memoria). Respaldo: Dart en isolate.
      Uint8List? small = await ImgUtil.miniaturaNube(path, cal: cal);
      var webp = small != null;
      if (small == null) {
        final raw = await f.readAsBytes();
        small = await compute(_comprimirFotoBytes, raw) ?? raw;
      }
      // carpeta: subcarpeta propia (ej. fijas/) que la limpieza por meses no toca.
      final dirN = carpeta == null ? '' : '$carpeta/';
      final name = '${_edSafe()}/$dirN${DateTime.now().millisecondsSinceEpoch}_$deviceId$sufijo.${webp ? 'webp' : 'jpg'}';
      final r = await http
          .post(Uri.parse('$_storage/object/$bucket/$name'),
              headers: {'apikey': anonKey, 'Content-Type': webp ? 'image/webp' : 'image/jpeg', 'x-upsert': 'true'},
              body: small)
          .timeout(const Duration(seconds: 30));
      if (r.statusCode >= 300) {
        lastError = 'subirFoto ${r.statusCode}: ${r.body}';
        return null;
      }
      return '$_storage/object/public/$bucket/$name';
    } catch (e) {
      lastError = 'subirFoto: $e';
      return null;
    }
  }

  /// Carnet / documento: copia legible → sobre cifrado (OSB1) → nube.
  /// Devuelve la RUTA en el almacenamiento (no hay enlace público que abra
  /// la imagen: sin la llave privada del dueño es ilegible).
  static Future<String?> subirDocCifrado(String path, LlaveDocs llave, {String sufijo = ''}) async {
    if (AppState.instance.soloLocal) return null;
    try {
      await ImgUtil.esperarPendientes();
      path = await ImgUtil.legible(path);
      final f = File(path);
      if (!await f.exists()) return null;
      Uint8List? datos = await ImgUtil.miniaturaNube(path, cal: 'doc');
      var mime = 'image/webp';
      if (datos == null) {
        final raw = await f.readAsBytes();
        datos = await compute(_comprimirFotoBytes, raw) ?? raw;
        mime = 'image/jpeg';
      }
      final sobre = await DocsCripto.cifrar(llave, datos, mime);
      final name = '${_edSafe()}/protegidos/${DateTime.now().millisecondsSinceEpoch}_$deviceId$sufijo.osb';
      Future<http.Response> subir(String tipo) => http
          .post(Uri.parse('$_storage/object/$bucket/$name'),
              headers: {'apikey': anonKey, 'Content-Type': tipo, 'x-upsert': 'false'}, body: sobre)
          .timeout(const Duration(seconds: 30));
      var r = await subir('application/octet-stream');
      // Si el almacenamiento solo acepta imágenes, el sobre (igual de
      // ilegible) se sube con tipo de imagen.
      if (r.statusCode == 415 || (r.statusCode == 400 && r.body.toLowerCase().contains('mime'))) {
        r = await subir('image/jpeg');
      }
      if (r.statusCode >= 300 && r.statusCode != 409) {
        lastError = 'subirDocCifrado ${r.statusCode}: ${r.body}';
        return null;
      }
      return '$bucket/$name';
    } catch (e) {
      lastError = 'subirDocCifrado: $e';
      return null;
    }
  }

  /// Sube varias fotos (hasta [max]) y devuelve la lista de URLs subidas.
  static Future<List<String>> subirFotos(List<String> paths, {int max = 6}) async {
    final urls = <String>[];
    for (int i = 0; i < paths.length && i < max; i++) {
      final u = await subirFoto(paths[i], sufijo: '_$i');
      if (u != null) urls.add(u);
    }
    return urls;
  }

  /// Borra del Storage las fotos del edificio con más de [dias] días.
  static Future<void> limpiarStorage(int dias) async {
    try {
      final ed = _edSafe();
      final corte = DateTime.now().subtract(Duration(days: dias)).millisecondsSinceEpoch;
      final corteDuro = DateTime.now().subtract(Duration(days: dias + 30)).millisecondsSinceEpoch;
      // Meses ya respaldados desde el monitor (Respaldo y espacio): 'yyyy-MM'
      final respaldados = <String>{};
      try {
        final rs = await leer('eventos?select=detalle&tipo=eq.Config&edificio=eq.__monitor__&detalle->>clase=eq.respaldo&limit=500');
        for (final e in rs) {
          final d = e['detalle'];
          if (d is Map && d['mes'] != null) respaldados.add('${d['mes']}');
        }
      } catch (_) {}
      String mesDe(int ms) {
        final t = DateTime.fromMillisecondsSinceEpoch(ms);
        return '${t.year}-${t.month.toString().padLeft(2, '0')}';
      }
      final r = await http
          .post(Uri.parse('$_storage/object/list/$bucket'),
              headers: _hAnon,
              body: jsonEncode({'prefix': '$ed/', 'limit': 1000, 'sortBy': {'column': 'name', 'order': 'asc'}}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode >= 300) return;
      final items = jsonDecode(r.body) as List;
      final viejos = <String>[];
      for (final it in items) {
        final n = (it is Map ? it['name']?.toString() : null) ?? '';
        final millis = int.tryParse(n.split('_').first) ?? 0;
        if (millis > 0 && (millis < corteDuro || (millis < corte && respaldados.contains(mesDe(millis))))) viejos.add('$ed/$n');
      }
      await _borrarObjetos(viejos);
    } catch (e) {
      lastError = 'limpiarStorage: $e';
    }
  }

  /// Borra TODAS las fotos del edificio en Storage (para "Eliminar todo ahora").
  static Future<void> borrarStorageEdificio() async {
    try {
      final ed = _edSafe();
      final r = await http
          .post(Uri.parse('$_storage/object/list/$bucket'),
              headers: _hAnon,
              body: jsonEncode({'prefix': '$ed/', 'limit': 1000}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode >= 300) return;
      final items = jsonDecode(r.body) as List;
      final todos = <String>[
        for (final it in items)
          if (it is Map && it['name'] != null) '$ed/${it['name']}'
      ];
      await _borrarObjetos(todos);
    } catch (e) {
      lastError = 'borrarStorageEdificio: $e';
    }
  }

  static Future<void> _borrarObjetos(List<String> rutas) async {
    if (rutas.isEmpty) return;
    try {
      await http
          .delete(Uri.parse('$_storage/object/$bucket'),
              headers: {..._hAnon}, body: jsonEncode({'prefixes': rutas}))
          .timeout(const Duration(seconds: 25));
    } catch (_) {}
  }
}

/// La fila espera la llave pública de documentos (no traba la cola).
class SinLlaveDocs implements Exception {
  const SinLlaveDocs();
}
