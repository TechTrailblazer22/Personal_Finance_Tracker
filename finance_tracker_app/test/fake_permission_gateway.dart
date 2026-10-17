import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/services/permission_service.dart';

/// Scriptable stand-in for the Android permission APIs.
///
/// [current] is what `status()` reports (the real one never says "blocked", only granted/denied).
/// [onRequest] is what a `request()` call will produce; when it is granted, [current] follows.
class FakePermissionGateway implements PermissionGateway {
  FakePermissionGateway({
    Map<AppPermission, PermStatus>? current,
    Map<AppPermission, PermStatus>? onRequest,
  })  : current = {
          for (final p in AppPermission.values) p: PermStatus.denied,
          ...?current,
        },
        onRequest = {...?onRequest};

  final Map<AppPermission, PermStatus> current;
  final Map<AppPermission, PermStatus> onRequest;
  final List<AppPermission> requested = [];
  int appInfoOpened = 0;

  @override
  Future<PermStatus> status(AppPermission permission) async => current[permission]!;

  @override
  Future<PermStatus> request(AppPermission permission) async {
    requested.add(permission);
    final result = onRequest[permission] ?? PermStatus.granted;
    if (result == PermStatus.granted) current[permission] = PermStatus.granted;
    return result;
  }

  @override
  Future<void> openAppInfo() async => appInfoOpened++;
}
