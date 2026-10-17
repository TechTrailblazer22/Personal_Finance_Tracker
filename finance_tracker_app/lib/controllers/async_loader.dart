import 'package:flutter/foundation.dart';

import '../services/finance_api.dart';
import '../services/latest_request.dart';
import 'home_controller.dart' show LoadStatus;

/// Loads one value and exposes loading / ready / error, with retry. Out-of-order answers are dropped.
class AsyncLoader<T> extends ChangeNotifier {
  AsyncLoader(this._fetch);

  final Future<T> Function() _fetch;
  final LatestGate _gate = LatestGate();

  LoadStatus status = LoadStatus.loading;
  T? data;
  String? error;

  Future<void> load() async {
    final id = _gate.begin();
    if (data == null) {
      status = LoadStatus.loading;
      notifyListeners();
    }
    try {
      final value = await _fetch();
      if (!_gate.isLatest(id)) return;
      data = value;
      status = LoadStatus.ready;
      error = null;
    } catch (e) {
      if (!_gate.isLatest(id)) return;
      error = e is ApiException ? e.message : 'Something went wrong. Please try again.';
      if (data == null) status = LoadStatus.error; // with data on screen, keep it and just note the problem
    }
    notifyListeners();
  }
}
