import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hs;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

/// Llave PÚBLICA del dueño para proteger carnets y documentos.
///
/// Los carnets se cifran EN EL CELULAR antes de subir (sobre "OSB1"):
///   - cada foto lleva su propia llave AES-256-GCM al azar;
///   - esa llave se cifra con RSA-OAEP (SHA-256) usando la llave pública.
/// En la nube solo queda el sobre cifrado: ni la base de datos ni el
/// almacenamiento pueden mostrarlo. Solo se abre en el Monitor con la llave
/// PRIVADA del dueño (archivo + contraseña, guardado en su computadora).
///
/// La llave pública se publica en la página de Osiris (GitHub), igual que
/// servidor.json: no se toma de la nube, para que nadie pueda cambiarla
/// desde ahí.
class LlaveDocs {
  final String kid;
  final String n; // base64url
  final String e; // base64url
  const LlaveDocs(this.kid, this.n, this.e);
}

class DocsCripto {
  static const _fuente = 'https://lucasquirozgainza-spec.github.io/SUPERVISION-OSIRIS/llave_docs.json';
  static const _pref = 'llave_docs_json';
  static LlaveDocs? _llave;
  static DateTime? _ultimoIntento;

  /// Etiquetas de foto que son documentos de identidad (se suben cifradas).
  static const etiquetasDoc = {'anverso', 'reverso', 'documento', 'carnet'};

  /// Campos del detalle que se cifran (CI / número de documento de terceros).
  static const camposSensibles = ['ci', 'documento'];

  /// Tipos de evento cuyos campos sensibles son de terceros (visitas,
  /// huéspedes, repartidores). Los de guardias NO se tocan.
  static const tiposSensibles = {
    'Visita', 'Salida de visita', 'Hospedaje', 'Salida de hospedaje',
    'Retiro de encomienda', 'Encargo en recepción',
  };

  static Uint8List _b64u(String s) => base64Url.decode(s + '=' * ((4 - s.length % 4) % 4));

  static LlaveDocs? _leer(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map) return null;
      final kid = '${j['kid'] ?? ''}', n = '${j['n'] ?? ''}', e = '${j['e'] ?? ''}';
      if (kid.length != 16 || n.isEmpty || e.isEmpty) return null;
      final nb = _b64u(n);
      if (nb.length < 256) return null; // mínimo RSA 2048
      if (hs.sha256.convert(nb).toString().substring(0, 16) != kid) return null;
      return LlaveDocs(kid, n, e);
    } catch (_) {
      return null;
    }
  }

  /// Llave vigente (guardada en el celular y revisada en GitHub cada 6 h).
  static Future<LlaveDocs?> llave({bool forzar = false}) async {
    if (_llave == null) {
      try {
        final p = await SharedPreferences.getInstance();
        final s = p.getString(_pref);
        if (s != null) _llave = _leer(s);
      } catch (_) {}
    }
    final ahora = DateTime.now();
    final toca = forzar || _ultimoIntento == null ||
        ahora.difference(_ultimoIntento!) > Duration(minutes: _llave == null ? 2 : 360);
    if (toca) {
      _ultimoIntento = ahora;
      try {
        final r = await http
            .get(Uri.parse('$_fuente?t=${ahora.millisecondsSinceEpoch}'))
            .timeout(const Duration(seconds: 10));
        if (r.statusCode == 200) {
          final k = _leer(r.body);
          if (k != null) {
            _llave = k;
            final p = await SharedPreferences.getInstance();
            await p.setString(_pref, r.body);
          }
        }
      } catch (_) {}
    }
    return _llave;
  }

  /// Sobre OSB1 con [datos] (en un isolate: no traba la pantalla).
  static Future<Uint8List> cifrar(LlaveDocs k, Uint8List datos, String mime) =>
      compute(_sobre, {'kid': k.kid, 'n': k.n, 'e': k.e, 'mime': mime, 'datos': datos});

  /// Campos de texto (CI, documento) → sobre en base64.
  static Future<String> cifrarTexto(LlaveDocs k, Map<String, dynamic> campos) async {
    final b = await cifrar(k, Uint8List.fromList(utf8.encode(jsonEncode(campos))), 'application/json');
    return base64Encode(b);
  }
}

// ---------------------------------------------------------------------------
// Sobre OSB1:
//   "OSB1" | len(kid) | kid | len(llaveCifrada) u16 | llaveCifrada | iv(12) |
//   AES-256-GCM( len(mime) | mime | datos )  (texto cifrado + etiqueta de 16)
// ---------------------------------------------------------------------------
Uint8List _sobre(Map<String, Object?> a) {
  final rnd = Random.secure();
  Uint8List azar(int n) => Uint8List.fromList(List.generate(n, (_) => rnd.nextInt(256)));
  final nb = DocsCripto._b64u(a['n'] as String);
  final eb = DocsCripto._b64u(a['e'] as String);
  final n = _int(nb), e = _int(eb);
  final k = (n.bitLength + 7) ~/ 8;

  final aes = azar(32), iv = azar(12);
  final mime = utf8.encode(a['mime'] as String);
  final datos = a['datos'] as Uint8List;
  final plano = Uint8List(1 + mime.length + datos.length)
    ..[0] = mime.length
    ..setRange(1, 1 + mime.length, mime)
    ..setRange(1 + mime.length, 1 + mime.length + datos.length, datos);
  final gcm = pc.GCMBlockCipher(pc.AESEngine())
    ..init(true, pc.AEADParameters(pc.KeyParameter(aes), 128, iv, Uint8List(0)));
  final ct = gcm.process(plano);

  // RSA-OAEP con SHA-256 (y MGF1-SHA256), como WebCrypto "RSA-OAEP-256".
  final em = _oaep(aes, k, azar(32));
  final c = _int(em).modPow(e, n);
  final wk = _bytes(c, k);

  final kid = utf8.encode(a['kid'] as String);
  final b = BytesBuilder(copy: false)
    ..add(const [79, 83, 66, 49]) // OSB1
    ..addByte(kid.length)
    ..add(kid)
    ..addByte(wk.length >> 8)
    ..addByte(wk.length & 255)
    ..add(wk)
    ..add(iv)
    ..add(ct);
  return b.toBytes();
}

BigInt _int(List<int> b) {
  var r = BigInt.zero;
  for (final x in b) {
    r = (r << 8) | BigInt.from(x);
  }
  return r;
}

Uint8List _bytes(BigInt v, int largo) {
  final out = Uint8List(largo);
  var x = v;
  for (int i = largo - 1; i >= 0; i--) {
    out[i] = (x & BigInt.from(255)).toInt();
    x = x >> 8;
  }
  return out;
}

List<int> _mgf1(List<int> semilla, int largo) {
  final t = <int>[];
  var c = 0;
  while (t.length < largo) {
    t.addAll(hs.sha256.convert([...semilla, (c >> 24) & 255, (c >> 16) & 255, (c >> 8) & 255, c & 255]).bytes);
    c++;
  }
  return t.sublist(0, largo);
}

Uint8List _oaep(Uint8List m, int k, Uint8List seed) {
  const hLen = 32;
  final lHash = hs.sha256.convert(const <int>[]).bytes;
  final psLen = k - m.length - 2 * hLen - 2;
  if (psLen < 0) throw ArgumentError('mensaje largo');
  final db = Uint8List(k - hLen - 1)
    ..setRange(0, hLen, lHash)
    ..[hLen + psLen] = 1;
  db.setRange(hLen + psLen + 1, db.length, m);
  final dbMask = _mgf1(seed, k - hLen - 1);
  final masked = Uint8List(db.length);
  for (int i = 0; i < db.length; i++) {
    masked[i] = db[i] ^ dbMask[i];
  }
  final sMask = _mgf1(masked, hLen);
  final mSeed = Uint8List(hLen);
  for (int i = 0; i < hLen; i++) {
    mSeed[i] = seed[i] ^ sMask[i];
  }
  return Uint8List(k)
    ..[0] = 0
    ..setRange(1, 1 + hLen, mSeed)
    ..setRange(1 + hLen, k, masked);
}
