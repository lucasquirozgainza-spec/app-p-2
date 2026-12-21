import 'dart:io';
import 'package:flutter/material.dart';
import '../services/sync_remoto.dart';
import '../db/database_helper.dart';
import '../services/app_state.dart';
import '../services/audit.dart';
import '../services/contact_launch.dart';
import '../services/ocr_service.dart';
import '../theme.dart';
import '../widgets/photo_field.dart';
import '../widgets/toast.dart';
import '../services/camara.dart';
import '../services/fotos_fijas.dart';

class VehiculosScreen extends StatefulWidget {
  const VehiculosScreen({super.key});
  @override
  State<VehiculosScreen> createState() => _VehiculosScreenState();
}

class _VehiculosScreenState extends State<VehiculosScreen> {
  final _q = TextEditingController();
  List<Map<String, dynamic>> _rows = [];

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = await DB.instance.database;
    final ed = AppState.instance.edificioId;
    final q = _q.text.trim();
    final rows = await db.query('vehiculos',
        where: q.isEmpty
            ? 'edificio=?'
            : 'edificio=? AND (placa LIKE ? OR vehiculo LIKE ? OR marca LIKE ? OR depto LIKE ? OR propietario LIKE ?)',
        whereArgs: q.isEmpty ? [ed] : [ed, '%$q%', '%$q%', '%$q%', '%$q%', '%$q%'],
        orderBy: 'placa');
    if (!mounted) return;
    setState(() => _rows = rows);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Vehiculos')),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: const Color(0xFF283593),
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Registrar'),
        onPressed: () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => const VehiculoForm()));
          _load();
        },
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _q,
              onChanged: (_) => _load(),
              decoration: const InputDecoration(
                  hintText: 'Buscar por placa, marca, depto...', prefixIcon: Icon(Icons.search)),
            ),
          ),
          Expanded(
            child: _rows.isEmpty
                ? const Center(child: Text('Sin vehiculos. Toca "Registrar".'))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 96),
                    itemCount: _rows.length,
                    itemBuilder: (_, i) {
                      final v = _rows[i];
                      final placa = (v['placa']?.toString() ?? '').trim();
                      final depto = (v['depto']?.toString() ?? '').trim();
                      final tel = (v['telefono']?.toString() ?? '').trim();
                      final foto = (v['foto']?.toString() ?? '');
                      final tieneFoto = foto.isNotEmpty && File(foto).existsSync();
                      return Card(
                        child: ListTile(
                          leading: CircleAvatar(
                              backgroundColor: const Color(0x1A283593),
                              backgroundImage: tieneFoto ? ResizeImage(FileImage(File(foto)), width: 120) : null,
                              child: tieneFoto ? null : const Icon(Icons.directions_car, color: Color(0xFF283593))),
                          title: Text(
                              [
                                if ((v['nro_parqueo']?.toString() ?? '').isNotEmpty) 'Parqueo ${v['nro_parqueo']}',
                                depto.isNotEmpty ? 'Depto $depto' : 'Sin depto',
                              ].join(' · '),
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text([
                            placa.isNotEmpty ? 'Placa $placa' : 'Sin vehículo registrado',
                            v['vehiculo'], v['marca'], v['color'], v['propietario'],
                          ].where((e) => e != null && e.toString().trim().isNotEmpty).join(' · ')),
                          onTap: () async {
                            await Navigator.push(context,
                                MaterialPageRoute(builder: (_) => VehiculoDetalle(veh: v)));
                            _load();
                          },
                          trailing: tel.isEmpty
                              ? const Icon(Icons.edit, color: Colors.grey, size: 20)
                              : Row(mainAxisSize: MainAxisSize.min, children: [
                                  IconButton(
                                      icon: const Icon(Icons.call, color: AppColors.azulMarino),
                                      tooltip: 'Llamar',
                                      onPressed: () => Contacto.llamar(context, tel)),
                                  IconButton(
                                      icon: const Icon(Icons.chat, color: AppColors.verde),
                                      tooltip: 'WhatsApp (mal parqueado)',
                                      onPressed: () => Contacto.whatsapp(context, tel,
                                          mensaje: 'Estimado, su vehiculo${placa.isNotEmpty ? ' placa $placa' : ''} '
                                              'se encuentra mal estacionado. Por favor acercarse. (${AppState.instance.edificioNombre})')),
                                ]),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class VehiculoForm extends StatefulWidget {
  final Map<String, dynamic>? existente;
  final String? depto, parqueo; // para agregar otro vehículo al depto o al mismo parqueo
  const VehiculoForm({super.key, this.existente, this.depto, this.parqueo});
  @override
  State<VehiculoForm> createState() => _VehiculoFormState();
}

class _VehiculoFormState extends State<VehiculoForm> {
  final _placa = TextEditingController();
  final _marca = TextEditingController();
  final _modelo = TextEditingController();
  final _color = TextEditingController();
  final _depto = TextEditingController();
  final _prop = TextEditingController();
  final _parqueo = TextEditingController();
  final _tel = TextEditingController();
  final _obs = TextEditingController();
  String? _foto;
  bool _saving = false;

  bool get _editando => widget.existente != null;
  String _de = 'propietario'; // de quién es: propietario | inquilino | otro
  static const _tipos = ['Auto', 'Moto', 'Camioneta', 'Otro'];
  String _tipo = 'Auto';

  /// Completa nombre y celular con el propietario o el inquilino del depto.
  Future<void> _autocompletar() async {
    if (_de == 'otro') return;
    final depto = _depto.text.trim();
    if (depto.isEmpty) return;
    final db = await DB.instance.database;
    final r = await db.query('propietarios',
        where: 'edificio=? AND depto=?', whereArgs: [AppState.instance.edificioId, depto], limit: 1);
    if (r.isEmpty || !mounted) return;
    final p = r.first;
    final nom = (_de == 'propietario' ? p['copropietario'] : p['inquilino'])?.toString() ?? '';
    final tel = (_de == 'propietario' ? p['telefono'] : p['telefono_inq'])?.toString() ?? '';
    setState(() {
      if (nom.isNotEmpty) _prop.text = nom;
      if (tel.isNotEmpty) _tel.text = tel;
    });
  }

  @override
  void dispose() {
    _placa.dispose();
    _marca.dispose();
    _modelo.dispose();
    _color.dispose();
    _depto.dispose();
    _prop.dispose();
    _parqueo.dispose();
    _tel.dispose();
    _obs.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final e = widget.existente;
    if (e == null) {
      _depto.text = widget.depto ?? '';
      _parqueo.text = widget.parqueo ?? '';
      if (_depto.text.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _autocompletar());
    }
    if (e != null) {
      final veh = e['vehiculo']?.toString() ?? '';
      for (final t in _tipos) {
        if (veh.startsWith(t)) _tipo = t;
      }
      _placa.text = e['placa']?.toString() ?? '';
      _marca.text = e['marca']?.toString() ?? '';
      _modelo.text = e['modelo']?.toString() ?? '';
      _color.text = e['color']?.toString() ?? '';
      _depto.text = e['depto']?.toString() ?? '';
      var prop = e['propietario']?.toString() ?? '';
      if (prop.endsWith(' (inquilino)')) {
        _de = 'inquilino';
        prop = prop.substring(0, prop.length - ' (inquilino)'.length);
      } else if (prop.endsWith(' (otro)')) {
        _de = 'otro';
        prop = prop.substring(0, prop.length - ' (otro)'.length);
      }
      _prop.text = prop;
      _parqueo.text = e['nro_parqueo']?.toString() ?? '';
      _tel.text = e['telefono']?.toString() ?? '';
      _obs.text = e['observaciones']?.toString() ?? '';
      _foto = e['foto']?.toString();
    }
  }

  Future<void> _escanearPlaca() async {
    final res = await Camara.tomar(context, multi: false, album: 'OSIRIS Placas', documento: true);
    if (res == null || res.isEmpty) return;
    final placa = await OcrService.leerPlaca(res.first);
    if (!mounted) return;
    if (placa != null) {
      setState(() => _placa.text = placa);
      TopToast.show(context, 'Placa detectada: $placa');
    } else {
      TopToast.show(context, 'No se leyó la placa. Escríbela a mano.', color: AppColors.rojo, icon: Icons.error_outline);
    }
  }

  Future<void> _guardar() async {
    if (_placa.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Ingrese la placa'), backgroundColor: AppColors.rojo));
      return;
    }
    setState(() => _saving = true);
    final db = await DB.instance.database;
    final data = {
      'edificio': AppState.instance.edificioId,
      'placa': _placa.text.trim().toUpperCase(),
      'marca': _marca.text,
      'modelo': _modelo.text,
      'color': _color.text,
      'vehiculo': [_tipo, _marca.text, _modelo.text].where((e) => e.isNotEmpty).join(' '),
      'depto': _depto.text,
      'propietario': _prop.text.trim().isEmpty || _de == 'propietario' ? _prop.text.trim() : '${_prop.text.trim()} ($_de)',
      'nro_parqueo': _parqueo.text,
      'telefono': _tel.text,
      'foto': _foto,
      'observaciones': _obs.text,
    };
    if (_editando) {
      await db.update('vehiculos', data, where: 'id=?', whereArgs: [widget.existente!['id']]);
      await Audit.log('EDITAR', 'vehiculos', '${widget.existente!['id']}', detalle: _placa.text);
    } else {
      // Un parqueo cargado sin vehículo (solo número y depto) se completa;
      // si el parqueo ya tiene un vehículo, este se agrega aparte (auto y moto
      // en el mismo parqueo, o varios vehículos del mismo depto).
      final vacio = _parqueo.text.trim().isEmpty
          ? <Map<String, dynamic>>[]
          : await db.query('vehiculos',
              where: "edificio=? AND depto=? AND nro_parqueo=? AND (placa IS NULL OR placa='')",
              whereArgs: [AppState.instance.edificioId, _depto.text.trim(), _parqueo.text.trim()], limit: 1);
      if (vacio.isNotEmpty) {
        await db.update('vehiculos', data, where: 'id=?', whereArgs: [vacio.first['id']]);
        await Audit.log('EDITAR', 'vehiculos', '${vacio.first['id']}', detalle: _placa.text);
      } else {
        final id = await db.insert('vehiculos', data);
        await Audit.log('CREAR', 'vehiculos', '$id', detalle: _placa.text);
      }
    }
    SyncRemoto.publicarDatos('vehiculos');
    FotosFijas.asegurar(soloTabla: 'vehiculos'); // foto protegida + respaldo
    if (!mounted) return;
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_editando ? 'Editar Vehiculo' : 'Registrar Vehiculo')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(children: [
            Expanded(child: TextField(controller: _parqueo, decoration: const InputDecoration(labelText: 'Parqueo N°'))),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _depto,
                decoration: const InputDecoration(labelText: 'Departamento'),
                onChanged: (_) => _autocompletar(),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'propietario', label: FittedBox(fit: BoxFit.scaleDown, child: Text('Propietario', maxLines: 1))),
              ButtonSegment(value: 'inquilino', label: FittedBox(fit: BoxFit.scaleDown, child: Text('Inquilino', maxLines: 1))),
              ButtonSegment(value: 'otro', label: FittedBox(fit: BoxFit.scaleDown, child: Text('Otro', maxLines: 1))),
            ],
            selected: {_de},
            onSelectionChanged: (v) {
              setState(() => _de = v.first);
              _autocompletar();
            },
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: _prop, decoration: const InputDecoration(labelText: 'Nombre'))),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _tel, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Celular'))),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            for (final t in _tipos)
              ChoiceChip(
                avatar: Icon(t == 'Moto' ? Icons.two_wheeler : t == 'Camioneta' ? Icons.local_shipping : Icons.directions_car, size: 18),
                label: Text(t),
                selected: _tipo == t,
                onSelected: (_) => setState(() => _tipo = t),
              ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(controller: _placa, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Placa *')),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Escanear placa',
              icon: const Icon(Icons.document_scanner),
              onPressed: _escanearPlaca,
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: _marca, decoration: const InputDecoration(labelText: 'Marca'))),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _modelo, decoration: const InputDecoration(labelText: 'Modelo'))),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _color, decoration: const InputDecoration(labelText: 'Color'))),
          ]),
          const SizedBox(height: 16),
          PhotoField(label: 'Foto del vehiculo', initialPath: _foto, onChanged: (v) => _foto = v),
          TextField(controller: _obs, maxLines: 2, decoration: const InputDecoration(labelText: 'Observaciones')),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _saving ? null : _guardar,
            icon: _saving
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                : const Icon(Icons.save),
            label: const Text('Guardar vehiculo'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------

class VehiculoDetalle extends StatefulWidget {
  final Map<String, dynamic> veh;
  const VehiculoDetalle({super.key, required this.veh});
  @override
  State<VehiculoDetalle> createState() => _VehiculoDetalleState();
}

class _VehiculoDetalleState extends State<VehiculoDetalle> {
  late Map<String, dynamic> v;

  @override
  void initState() {
    super.initState();
    v = Map<String, dynamic>.from(widget.veh);
  }

  Future<void> _recargar() async {
    final db = await DB.instance.database;
    final rows = await db.query('vehiculos', where: 'id=?', whereArgs: [v['id']]);
    if (rows.isNotEmpty && mounted) setState(() => v = rows.first);
  }

  Widget _dato(String label, Object? value) {
    final val = value?.toString() ?? '';
    if (val.trim().isEmpty) return const SizedBox.shrink();
    return ListTile(
      dense: true,
      title: Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
      subtitle: Text(val, style: const TextStyle(fontSize: 15, color: Colors.black87)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final foto = v['foto']?.toString() ?? '';
    final tieneFoto = foto.isNotEmpty && File(foto).existsSync();
    final tel = (v['telefono']?.toString() ?? '').trim();
    return Scaffold(
      appBar: AppBar(
        title: Text(v['depto']?.toString().isNotEmpty ?? false ? 'Depto ${v['depto']}' : 'Vehiculo'),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit),
            tooltip: 'Editar',
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => VehiculoForm(existente: v)));
              _recargar();
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (tieneFoto)
            GestureDetector(
              onTap: () => showDialog(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.file(File(foto), cacheWidth: 2000)))),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(File(foto), height: 220, width: double.infinity, fit: BoxFit.cover, cacheWidth: 900),
              ),
            )
          else
            Container(
              height: 160,
              decoration: BoxDecoration(color: const Color(0x1A283593), borderRadius: BorderRadius.circular(12)),
              child: const Center(child: Icon(Icons.directions_car, size: 60, color: Color(0xFF283593))),
            ),
          const SizedBox(height: 12),
          Card(child: Column(children: [
            _dato('Departamento', v['depto']),
            _dato('Placa', v['placa']),
            _dato('Vehiculo', v['vehiculo']),
            _dato('Marca', v['marca']),
            _dato('Modelo', v['modelo']),
            _dato('Color', v['color']),
            _dato('De', v['propietario']),
            _dato('Nro parqueo', v['nro_parqueo']),
            _dato('Telefono', v['telefono']),
            _dato('Observaciones', v['observaciones']),
          ])),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => VehiculoForm(
                  depto: v['depto']?.toString(), parqueo: v['nro_parqueo']?.toString())));
              _recargar();
            },
            icon: const Icon(Icons.add),
            label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Otro vehículo en este parqueo', maxLines: 1)),
          ),
          if (tel.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: AppColors.verde),
                onPressed: () => Contacto.whatsapp(context, tel,
                    mensaje: 'Estimado, su vehiculo placa ${v['placa'] ?? ''} se encuentra mal estacionado. '
                        'Por favor acercarse. (${AppState.instance.edificioNombre})'),
                icon: const Icon(Icons.chat),
                label: const Text('Avisar por WhatsApp'),
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => Contacto.llamar(context, tel),
                icon: const Icon(Icons.call),
                label: const Text('Llamar'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
