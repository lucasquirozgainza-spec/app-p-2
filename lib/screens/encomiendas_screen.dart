import 'dart:io';
import 'package:flutter/material.dart';
import '../widgets/common.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import '../db/database_helper.dart';
import '../services/app_state.dart';
import '../services/audit.dart';
import '../services/cloud.dart';
import '../services/contact_launch.dart';
import '../services/contactos_repo.dart';
import '../services/camara.dart';
import '../services/ocr_service.dart';
import '../theme.dart';
import '../widgets/photo_field.dart';
import '../widgets/depto_field.dart';
import '../widgets/toast.dart';
import '../widgets/eventos_remotos.dart';

class EncomiendasScreen extends StatefulWidget {
  const EncomiendasScreen({super.key});
  @override
  State<EncomiendasScreen> createState() => _EncomiendasScreenState();
}

class _EncomiendasScreenState extends State<EncomiendasScreen> {
  List<Map<String, dynamic>> _rows = [];
  bool _soloPend = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = await DB.instance.database;
    final ed = AppState.instance.edificioId;
    final rows = await db.query('encomiendas',
        where: _soloPend ? "edificio=? AND estado='pendiente'" : 'edificio=?',
        whereArgs: [ed], orderBy: 'id DESC');
    if (!mounted) return;
    setState(() => _rows = rows);
  }

  Future<void> _entregar(Map<String, dynamic> e) async {
    final salida = e['sentido'] == 'salida';
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => salida ? RetiroEncargo(encargo: e) : EntregaEncomienda(encomienda: e)));
    _load();
  }

  /// Nueva: llegó un paquete para un residente, o un residente DEJA algo
  /// para que lo retire un delivery.
  Future<void> _nueva() async {
    final op = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const CircleAvatar(backgroundColor: Color(0x22EF6C00), child: Icon(Icons.move_to_inbox, color: Color(0xFFEF6C00))),
            title: const Text('Llegó para un residente', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: const Text('Un courier trae un paquete'),
            onTap: () => Navigator.pop(ctx, 'entrada'),
          ),
          ListTile(
            leading: const CircleAvatar(backgroundColor: Color(0x2200838F), child: Icon(Icons.outbox, color: Color(0xFF00838F))),
            title: const Text('Un residente deja algo', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: const Text('Lo retira un delivery: se registra su carnet'),
            onTap: () => Navigator.pop(ctx, 'salida'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (op == null || !mounted) return;
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => op == 'salida' ? const EncargoForm() : const EncomiendaForm()));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Encomiendas'),
        bottom: PreferredSize(
          // 40 del botón + márgenes (con 48 se aplastaba la barra superior).
          preferredSize: const Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
            child: SegmentedButton<bool>(
              style: SegmentedButton.styleFrom(backgroundColor: Colors.white),
              segments: const [
                ButtonSegment(value: true, label: Text('Pendientes')),
                ButtonSegment(value: false, label: Text('Todas')),
              ],
              selected: {_soloPend},
              onSelectionChanged: (s) {
                setState(() => _soloPend = s.first);
                _load();
              },
            ),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: const Color(0xFFEF6C00),
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Nueva'),
        onPressed: _nueva,
      ),
      body: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
              itemCount: _rows.length + 1,
              itemBuilder: (_, i) {
                if (i == _rows.length) {
                  return Column(children: [
                    if (_rows.isEmpty) const Vacio('Sin encomiendas', icon: Icons.inventory_2_outlined),
                    const EventosRemotos(tipo: 'Encomienda', icon: Icons.inventory_2,
                        color: Color(0xFFEF6C00), tituloKeys: ['depto', 'destinatario']),
                  ]);
                }
                final e = _rows[i];
                final pend = e['estado'] == 'pendiente';
                final hora = DateFormat('dd/MM HH:mm').format(DateTime.parse(e['created_at'] as String));
                if (e['sentido'] == 'salida') {
                  const teal = Color(0xFF00838F);
                  final quien = '${e['destinatario'] ?? ''}'.trim();
                  return Card(
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: (pend ? teal : AppColors.verde).withOpacity(.15),
                        child: Icon(pend ? Icons.outbox : Icons.check_circle, color: pend ? teal : AppColors.verde),
                      ),
                      title: Text('Deja depto ${e['depto']}${quien.isNotEmpty ? ' · para $quien' : ''}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(pend
                          ? '${e['empresa'] ?? ''}\nDejado: $hora'
                          : 'Retiró: ${e['retira_nombre'] ?? ''}\nDejado: $hora'),
                      isThreeLine: true,
                      trailing: pend
                          ? FilledButton(
                              style: FilledButton.styleFrom(backgroundColor: teal, minimumSize: const Size(0, 40)),
                              onPressed: () => _entregar(e),
                              child: const Text('Retirar'))
                          : const Icon(Icons.done_all, color: Colors.grey),
                    ),
                  );
                }
                return Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: (pend ? const Color(0xFFEF6C00) : AppColors.verde).withOpacity(.15),
                      child: Icon(pend ? Icons.inventory_2 : Icons.check_circle,
                          color: pend ? const Color(0xFFEF6C00) : AppColors.verde),
                    ),
                    title: Text('Depto ${e['depto']} · ${e['destinatario'] ?? ''}',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text('${e['empresa'] ?? ''}\nRecibida: $hora'),
                    isThreeLine: true,
                    trailing: pend
                        ? FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: AppColors.verde, minimumSize: const Size(0, 40)),
                            onPressed: () => _entregar(e),
                            child: const Text('Entregar'))
                        : const Icon(Icons.done_all, color: Colors.grey),
                  ),
                );
              },
            ),
    );
  }
}

class EncomiendaForm extends StatefulWidget {
  const EncomiendaForm({super.key});
  @override
  State<EncomiendaForm> createState() => _EncomiendaFormState();
}

class _EncomiendaFormState extends State<EncomiendaForm> {
  final _depto = TextEditingController();
  final _dest = TextEditingController();
  final _empresa = TextEditingController();
  String? _foto;
  bool _saving = false;

  @override
  void dispose() {
    _depto.dispose();
    _dest.dispose();
    _empresa.dispose();
    super.dispose();
  }

  Future<void> _guardar() async {
    if (_foto == null) {
      TopToast.show(context, 'La foto del paquete es obligatoria', color: AppColors.rojo, icon: Icons.error_outline);
      return;
    }
    setState(() => _saving = true);
    final s = AppState.instance;
    final db = await DB.instance.database;
    final id = await db.insert('encomiendas', {
      'guardia_nombre': s.userNombre,
      'foto': _foto,
      'depto': _depto.text.trim(),
      'destinatario': _dest.text.trim(),
      'empresa': _empresa.text.trim(),
      'estado': 'pendiente',
      'edificio': s.edificioId,
      'created_at': DateTime.now().toIso8601String(),
    });
    await Audit.log('CREAR', 'encomiendas', '$id');
    // Nube en segundo plano (registro instantáneo aunque el internet sea lento).
    final foto = _foto;
    final det = {
      'ref': '${Cloud.deviceId}_e$id', // une la llegada con SU entrega
      'depto': _depto.text.trim(),
      'destinatario': _dest.text.trim(),
      'empresa': _empresa.text.trim(),
    };
    await Cloud.eventoConFotos('Encomienda', detalle: det, fotos: [foto]);
    if (!mounted) return;
    await _avisarDepto();
    if (!mounted) return;
    Navigator.pop(context);
  }

  /// Tras guardar, ofrece avisar al residente del depto por WhatsApp
  /// ("ya llego tu pedido"), con opcion de enviar la foto del paquete.
  Future<void> _avisarDepto() async {
    final depto = _depto.text.trim();
    if (depto.isEmpty) return;
    final contactos = await ContactosRepo.delDepto(depto);
    // El encargado (si se marcó) va primero como contacto predeterminado.
    final enc = await ContactosRepo.encargado(depto);
    if (enc != null && enc.tel.trim().isNotEmpty) {
      contactos.removeWhere((c) => c.nombre == enc.nombre && c.tel == enc.tel);
      contactos.insert(0, enc);
    }
    if (!mounted || contactos.isEmpty) return;
    final msg = '📦 Encomienda para el depto $depto'
        '${_dest.text.trim().isNotEmpty ? ' (${_dest.text.trim()})' : ''}. '
        'Ya llegó tu pedido y está en portería. — ${AppState.instance.edificioNombre}';
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Avisar al depto $depto'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final c in contactos.where((c) => c.tel.trim().isNotEmpty))
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${c.nombre}  ·  ${c.rol}', style: const TextStyle(fontWeight: FontWeight.bold)),
                      Text(c.tel, style: const TextStyle(color: Colors.black54, fontSize: 12)),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: AppColors.verde, minimumSize: const Size.fromHeight(44)),
                          onPressed: () => Contacto.whatsapp(context, c.tel, mensaje: msg),
                          icon: const Icon(Icons.message, size: 18),
                          label: const Text('Mensaje', maxLines: 1),
                        ),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: AppColors.azulMarino, minimumSize: const Size.fromHeight(44)),
                          onPressed: () {
                            // Enviar por WhatsApp CON la foto del paquete.
                            if (_foto != null && File(_foto!).existsSync()) {
                              Share.shareXFiles([XFile(_foto!)], text: '$msg\n📱 ${c.nombre}: ${c.tel}');
                            } else {
                              Contacto.whatsapp(context, c.tel, mensaje: msg);
                            }
                          },
                          icon: const Icon(Icons.photo_camera, size: 18),
                          label: const Text('Con foto'),
                        ),
                      ),
                    ]),
                  ),
                ),
              if (contactos.every((c) => c.tel.trim().isEmpty))
                const Padding(padding: EdgeInsets.all(8), child: Text('Los contactos del depto no tienen teléfono registrado.')),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Listo'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Nueva Encomienda')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          PhotoField(label: 'Foto del paquete', obligatoria: true, album: 'OSIRIS Encomiendas', onChanged: (v) => _foto = v),
          DeptoField(controller: _depto),
          const SizedBox(height: 12),
          TextField(controller: _dest, decoration: const InputDecoration(labelText: 'Persona destinataria')),
          const SizedBox(height: 12),
          TextField(controller: _empresa, decoration: const InputDecoration(labelText: 'Empresa / courier')),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _saving ? null : _guardar,
            icon: _saving
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                : const Icon(Icons.save),
            label: const Text('Registrar encomienda'),
          ),
        ],
      ),
    );
  }
}

class EntregaEncomienda extends StatefulWidget {
  final Map<String, dynamic> encomienda;
  const EntregaEncomienda({super.key, required this.encomienda});
  @override
  State<EntregaEncomienda> createState() => _EntregaEncomiendaState();
}

class _EntregaEncomiendaState extends State<EntregaEncomienda> {
  String? _foto;
  bool _saving = false;

  Future<void> _confirmar() async {
    if (_foto == null) {
      TopToast.show(context, 'Tome la foto del residente recibiendo', color: AppColors.rojo, icon: Icons.error_outline);
      return;
    }
    setState(() => _saving = true);
    final db = await DB.instance.database;
    await db.update('encomiendas', {
      'estado': 'entregado',
      'foto_entrega': _foto,
      'hora_entrega': DateTime.now().toIso8601String(),
    }, where: 'id=?', whereArgs: [widget.encomienda['id']]);
    await Audit.log('ENTREGAR', 'encomiendas', '${widget.encomienda['id']}');
    // A la nube (segundo plano): quién y cuándo la entregó.
    final e = widget.encomienda;
    final foto = _foto;
    await Cloud.eventoConFotos('Entrega de encomienda', detalle: {
      'ref': '${Cloud.deviceId}_e${e['id']}',
      'depto': '${e['depto'] ?? ''}',
      'destinatario': '${e['destinatario'] ?? ''}',
      'empresa': '${e['empresa'] ?? ''}',
    }, fotos: [foto]);
    if (!mounted) return;
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.encomienda;
    return Scaffold(
      appBar: AppBar(title: const Text('Entregar Encomienda')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              title: Text('Depto ${e['depto']} · ${e['destinatario'] ?? ''}'),
              subtitle: Text(e['empresa']?.toString() ?? ''),
            ),
          ),
          const SizedBox(height: 12),
          PhotoField(label: 'Foto del residente recibiendo', obligatoria: true, album: 'OSIRIS Encomiendas', onChanged: (v) => _foto = v),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AppColors.verde),
            onPressed: _saving ? null : _confirmar,
            icon: _saving
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                : const Icon(Icons.check),
            label: const Text('Confirmar entrega'),
          ),
        ],
      ),
    );
  }
}


// ===========================================================================
// ENCOMIENDA INVERSA: un residente deja algo en recepción y lo retira un
// delivery. Al retirar se registra el carnet (2 lados) del repartidor y su
// foto. El carnet y el CI viajan CIFRADOS: solo el dueño los puede abrir.
// ===========================================================================

class EncargoForm extends StatefulWidget {
  const EncargoForm({super.key});
  @override
  State<EncargoForm> createState() => _EncargoFormState();
}

class _EncargoFormState extends State<EncargoForm> {
  final _depto = TextEditingController();
  final _deja = TextEditingController();
  final _para = TextEditingController();
  final _empresa = TextEditingController();
  final _obs = TextEditingController();
  String? _foto;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_depto, _deja, _para, _empresa, _obs]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _guardar() async {
    if (_foto == null) {
      TopToast.show(context, 'La foto del paquete es obligatoria', color: AppColors.rojo, icon: Icons.error_outline);
      return;
    }
    if (_depto.text.trim().isEmpty) {
      TopToast.show(context, 'Indica el depto que deja el paquete', color: AppColors.rojo, icon: Icons.error_outline);
      return;
    }
    setState(() => _saving = true);
    final s = AppState.instance;
    final db = await DB.instance.database;
    final id = await db.insert('encomiendas', {
      'guardia_nombre': s.userNombre,
      'foto': _foto,
      'sentido': 'salida',
      'depto': _depto.text.trim(),
      'deja_nombre': _deja.text.trim(),
      'destinatario': _para.text.trim(),
      'empresa': _empresa.text.trim(),
      'observaciones': _obs.text.trim(),
      'estado': 'pendiente',
      'edificio': s.edificioId,
      'created_at': DateTime.now().toIso8601String(),
    });
    await Audit.log('CREAR', 'encomiendas', 'salida $id');
    await Cloud.eventoConFotos('Encargo en recepción', detalle: {
      'ref': '${Cloud.deviceId}_s$id', // une lo que se dejó con SU retiro
      'depto': _depto.text.trim(),
      'deja': _deja.text.trim(),
      'recoge': _para.text.trim(),
      'empresa': _empresa.text.trim(),
      'observaciones': _obs.text.trim(),
    }, fotos: [_foto]);
    if (!mounted) return;
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Residente deja un paquete')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            color: const Color(0xFFE0F2F1),
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text('El paquete queda en recepción hasta que lo retire el delivery. '
                  'Al retirarlo se le toma el carnet (2 lados) y una foto.',
                  style: TextStyle(fontSize: 13)),
            ),
          ),
          const SizedBox(height: 8),
          PhotoField(label: 'Foto del paquete', obligatoria: true, album: 'OSIRIS Encomiendas', onChanged: (v) => _foto = v),
          DeptoField(controller: _depto),
          const SizedBox(height: 12),
          TextField(controller: _deja, textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Quién lo deja (residente)')),
          const SizedBox(height: 12),
          TextField(controller: _para, textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Quién lo recoge (nombre esperado, opcional)')),
          const SizedBox(height: 12),
          TextField(controller: _empresa,
              decoration: const InputDecoration(labelText: 'Empresa de delivery (Yango, PedidosYa, etc.)')),
          const SizedBox(height: 12),
          TextField(controller: _obs, maxLines: 2,
              decoration: const InputDecoration(labelText: 'Observaciones (qué es, cuántos paquetes)')),
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF00838F)),
            onPressed: _saving ? null : _guardar,
            icon: _saving
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                : const Icon(Icons.save),
            label: const Text('Registrar paquete dejado'),
          ),
        ],
      ),
    );
  }
}

class RetiroEncargo extends StatefulWidget {
  final Map<String, dynamic> encargo;
  const RetiroEncargo({super.key, required this.encargo});
  @override
  State<RetiroEncargo> createState() => _RetiroEncargoState();
}

class _RetiroEncargoState extends State<RetiroEncargo> {
  final _nombre = TextEditingController();
  final _ci = TextEditingController();
  final _empresa = TextEditingController();
  String? _anverso, _reverso, _foto;
  bool _leyendo = false, _saving = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _empresa.text = '${widget.encargo['empresa'] ?? ''}';
    _nombre.text = '${widget.encargo['destinatario'] ?? ''}';
  }

  @override
  void dispose() {
    _nombre.dispose();
    _ci.dispose();
    _empresa.dispose();
    super.dispose();
  }

  /// Carnet del repartidor: 2 lados seguidos y lectura de nombre y CI.
  Future<void> _carnet() async {
    final res = await Camara.tomar(context, multi: true, minFotos: 2, album: 'OSIRIS Carnet', documento: true);
    if (res == null || res.isEmpty || !mounted) return;
    final seq = ++_seq;
    setState(() {
      _anverso = res[0];
      _reverso = res.length > 1 ? res[1] : null;
      _leyendo = true;
    });
    CarnetData d;
    try {
      d = await OcrService.leerCarnetDosLados(res[0], res.length > 1 ? res[1] : null);
    } catch (_) {
      d = CarnetData(null, null);
    }
    if (!mounted || seq != _seq) return;
    setState(() {
      _leyendo = false;
      if (d.nombre != null) _nombre.text = d.nombre!;
      if (d.ci != null) _ci.text = d.ci!;
    });
    if (d.vacio) {
      TopToast.show(context, 'No se leyó el carnet con seguridad. Escribe nombre y CI.',
          color: AppColors.rojo, icon: Icons.error_outline);
    } else {
      TopToast.show(context, 'Carnet leído. Revisa nombre y CI.');
    }
  }

  Future<void> _confirmar() async {
    String? falta;
    if (_anverso == null || _reverso == null) {
      falta = 'Toma el carnet del repartidor (los 2 lados)';
    } else if (_foto == null) {
      falta = 'Toma la foto del repartidor con el paquete';
    } else if (_nombre.text.trim().isEmpty) {
      falta = 'Escribe el nombre de quien retira';
    }
    if (falta != null) {
      TopToast.show(context, falta, color: AppColors.rojo, icon: Icons.error_outline);
      return;
    }
    setState(() => _saving = true);
    final e = widget.encargo;
    final db = await DB.instance.database;
    await db.update('encomiendas', {
      'estado': 'entregado',
      'retira_nombre': _nombre.text.trim(),
      'retira_ci': _ci.text.trim(),
      'foto_ci': _anverso,
      'foto_ci2': _reverso,
      'foto_entrega': _foto,
      'empresa': _empresa.text.trim(),
      'hora_entrega': DateTime.now().toIso8601String(),
    }, where: 'id=?', whereArgs: [e['id']]);
    await Audit.log('RETIRO', 'encomiendas', '${e['id']}');
    // Carnet (2 lados) y CI van CIFRADOS (ver Cloud / DocsCripto).
    await Cloud.eventoConFotos('Retiro de encomienda', detalle: {
      'ref': '${Cloud.deviceId}_s${e['id']}',
      'depto': '${e['depto'] ?? ''}',
      'deja': '${e['deja_nombre'] ?? ''}',
      'nombre': _nombre.text.trim(),
      'ci': _ci.text.trim(),
      'empresa': _empresa.text.trim(),
    }, fotos: [_anverso, _reverso, _foto], campo: 'fotos_url',
        calidades: const ['doc', 'doc', 'evidencia'], etiquetas: const ['anverso', 'reverso', 'repartidor']);
    if (!mounted) return;
    await _avisar();
    if (!mounted) return;
    Navigator.pop(context);
  }

  /// Avisar al residente que ya retiraron su paquete (opcional).
  Future<void> _avisar() async {
    final depto = '${widget.encargo['depto'] ?? ''}'.trim();
    if (depto.isEmpty) return;
    final contactos = (await ContactosRepo.delDepto(depto)).where((c) => c.tel.trim().isNotEmpty).toList();
    if (!mounted || contactos.isEmpty) return;
    final emp = _empresa.text.trim();
    final msg = '📦 Tu paquete dejado en recepción ya fue retirado por ${_nombre.text.trim()}'
        '${emp.isNotEmpty ? ' ($emp)' : ''} a las ${DateFormat('HH:mm').format(DateTime.now())}. '
        '— ${AppState.instance.edificioNombre}';
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Avisar al depto $depto'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(shrinkWrap: true, children: [
            for (final c in contactos)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c.nombre, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(c.tel),
                trailing: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: AppColors.verde),
                  onPressed: () => Contacto.whatsapp(context, c.tel, mensaje: msg),
                  icon: const Icon(Icons.message, size: 18),
                  label: const Text('Avisar'),
                ),
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Listo'))],
      ),
    );
  }

  Widget _mini(String? path, String label) => Expanded(
        child: Column(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: path == null
                ? Container(height: 80, color: Colors.black12, child: const Icon(Icons.badge_outlined, color: Colors.grey))
                : Image.file(File(path), height: 80, width: double.infinity, fit: BoxFit.cover, cacheWidth: 500,
                    errorBuilder: (_, __, ___) => Container(height: 80, color: Colors.black12)),
          ),
          Text(label, style: const TextStyle(fontSize: 11, color: Colors.black54)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final e = widget.encargo;
    return Scaffold(
      appBar: AppBar(title: const Text('Retiro por delivery')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.outbox, color: Color(0xFF00838F)),
              title: Text('Deja depto ${e['depto']}${'${e['deja_nombre'] ?? ''}'.isNotEmpty ? ' · ${e['deja_nombre']}' : ''}'),
              subtitle: Text([e['empresa'], e['observaciones']].where((x) => '${x ?? ''}'.trim().isNotEmpty).join(' · ')),
            ),
          ),
          const SizedBox(height: 12),
          const Text('Carnet de quien retira', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Row(children: [_mini(_anverso, 'Adelante'), const SizedBox(width: 8), _mini(_reverso, 'Atrás')]),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: _leyendo ? null : _carnet,
            icon: _leyendo
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2.2))
                : const Icon(Icons.badge),
            label: Text(_anverso == null ? 'Tomar carnet (2 lados)' : 'Repetir carnet'),
          ),
          Row(children: const [
            Icon(Icons.lock, size: 14, color: Colors.black45),
            SizedBox(width: 4),
            Expanded(child: Text('El carnet se guarda protegido: solo la administración lo puede abrir.',
                style: TextStyle(fontSize: 11.5, color: Colors.black54))),
          ]),
          const SizedBox(height: 12),
          TextField(controller: _nombre, textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Nombre de quien retira')),
          const SizedBox(height: 12),
          TextField(controller: _ci, decoration: const InputDecoration(labelText: 'CI')),
          const SizedBox(height: 12),
          TextField(controller: _empresa, decoration: const InputDecoration(labelText: 'Empresa de delivery')),
          const SizedBox(height: 12),
          PhotoField(label: 'Foto del repartidor con el paquete', obligatoria: true, album: 'OSIRIS Encomiendas',
              onChanged: (v) => _foto = v),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF00838F)),
            onPressed: _saving ? null : _confirmar,
            icon: _saving
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                : const Icon(Icons.check),
            label: const Text('Confirmar retiro'),
          ),
        ],
      ),
    );
  }
}
