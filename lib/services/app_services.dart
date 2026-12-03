import 'dart:async';

import 'package:http/http.dart' as http;

import 'app_store.dart';
import 'booth_native.dart';
import 'fotoshare_api.dart';
import 'upload_engine.dart';

/// Everything the screens share. Built once at launch.
class AppServices {
  AppServices._({
    required this.store,
    required this.native,
    required this.api,
    required this.uploads,
  });

  final AppStore store;
  final BoothNative native;
  final FotoshareApi api;
  final UploadEngine uploads;

  static AppServices? _instance;

  static AppServices get instance {
    final s = _instance;
    if (s == null) throw StateError('AppServices.open has not finished');
    return s;
  }

  static Future<AppServices> open() async {
    final store = await AppStore.open();
    await store.ensureDirs();
    final api = FotoshareApi(http.Client());
    final uploads = UploadEngine(store: store, api: api);
    final services = AppServices._(
      store: store,
      native: BoothNative.instance,
      api: api,
      uploads: uploads,
    );
    _instance = services;
    await uploads.load();
    await uploads.setPairing(
      await store.loadPairing(),
      requeueUnauthorized: false,
    );
    return services;
  }
}

/// Whether the booth can reach its Fotoshare server (Home screen card, LE-2).
enum ServerState { notPaired, connected, notFound }

/// Finds the paired server, first at its saved address and then by Bonjour
/// with the paired serverId (CAP-27).
Future<ServerState> checkServer(AppServices services) async {
  var pairing = await services.store.loadPairing();
  if (pairing == null) return ServerState.notPaired;
  try {
    await services.api.health(pairing.address);
    return ServerState.connected;
  } on Object {
    // Fall through to discovery.
  }
  try {
    final found = await services.native
        .discoverServer(pairing.serverId)
        .timeout(const Duration(seconds: 8));
    if (found != null && found != pairing.address) {
      pairing = pairing.withAddress(found);
      await services.store.savePairing(pairing);
      await services.uploads.setPairing(pairing, requeueUnauthorized: false);
    }
    if (found == null) return ServerState.notFound;
    await services.api.health(pairing.address);
    return ServerState.connected;
  } on Object {
    return ServerState.notFound;
  }
}
