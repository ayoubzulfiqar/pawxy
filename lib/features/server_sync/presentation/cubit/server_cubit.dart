import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/constants/app_constants.dart';
import '../../data/config_import_service.dart';
import '../../data/config_repository.dart';
import '../../domain/import_models.dart';
import '../../domain/server_model.dart';
import 'server_state.dart';

class ServerCubit extends Cubit<ServerState> {
  final ConfigRepository _configRepository;
  final ConfigImportService _importService;

  ServerCubit({
    ConfigRepository? configRepository,
    ConfigImportService? importService,
  })  : _configRepository = configRepository ?? ConfigRepository(),
        _importService = importService ?? ConfigImportService(),
        super(ServerInitial());

  Future<void> loadServers({bool forceSync = false}) async {
    emit(ServerLoading());
    try {
      final servers = await _configRepository.loadAndSyncServers(forceSync: forceSync);
      if (servers.isEmpty) {
        emit(const ServerError('No VPN servers available'));
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      final savedServerId = prefs.getString(AppConstants.prefSelectedServerId);

      ServerModel selected = servers.first;
      if (savedServerId != null) {
        final match = servers.where((s) => s.id == savedServerId).firstOrNull;
        if (match != null) {
          selected = match;
        }
      }

      final filtered = _applyFilters(servers, '', 'All');

      emit(ServerLoaded(
        allServers: servers,
        filteredServers: filtered,
        selectedServer: selected,
      ));

      // Trigger non-blocking background latency refresh
      _refreshPingsInBackground(servers);
    } catch (e) {
      emit(ServerError('Failed to load server list: $e'));
    }
  }

  /// Picks WireGuard configs from device storage, validates them and refreshes
  /// the visible server list. Returns a summary for the caller to present.
  Future<ConfigImportSummary> importLocalConfigs() async {
    final picked = await _importService.pickConfigFiles();
    if (picked.isEmpty) return const ConfigImportSummary(cancelled: true);

    final results = await _configRepository.importConfigFiles(picked);
    final firstImported = results
        .where((result) =>
            result.status == ConfigImportStatus.imported &&
            result.server != null)
        .map((result) => result.server!.id)
        .toList();

    await _reloadAfterChange(
      preferredServerId: firstImported.isEmpty ? null : firstImported.first,
    );
    return ConfigImportSummary(results: results);
  }

  /// Removes a locally imported config and refreshes the list.
  Future<bool> deleteImportedConfig(ServerModel server) async {
    final deleted = await _configRepository.deleteImportedConfig(server);
    if (!deleted) return false;
    await _reloadAfterChange();
    return true;
  }

  /// Reloads from local storage without touching the network.
  Future<void> refreshLocalServers() => _reloadAfterChange();

  Future<void> _reloadAfterChange({String? preferredServerId}) async {
    try {
      final servers = await _configRepository.reloadLocalServers();
      if (servers.isEmpty) {
        emit(const ServerError('No VPN servers available'));
        return;
      }

      final current = state;
      String search = '';
      String category = 'All';
      ServerModel? previousSelected;
      if (current is ServerLoaded) {
        search = current.searchQuery;
        category = current.selectedCategory;
        previousSelected = current.selectedServer;
      }

      final prefs = await SharedPreferences.getInstance();
      final savedId = prefs.getString(AppConstants.prefSelectedServerId);

      ServerModel selected = servers.first;
      final String? wantedId = preferredServerId ?? savedId ?? previousSelected?.id;
      if (wantedId != null) {
        final match = servers.where((s) => s.id == wantedId).firstOrNull;
        if (match != null) selected = match;
      }
      await prefs.setString(AppConstants.prefSelectedServerId, selected.id);

      emit(ServerLoaded(
        allServers: servers,
        filteredServers: _applyFilters(servers, search, category),
        selectedServer: selected,
        searchQuery: search,
        selectedCategory: category,
      ));
      _refreshPingsInBackground(servers);
    } catch (e) {
      emit(ServerError('Failed to refresh server list: $e'));
    }
  }

  void _refreshPingsInBackground(List<ServerModel> currentServers) async {
    try {
      final updatedServers = await _configRepository.updateServerPingsAsync(currentServers);
      final currentState = state;
      if (currentState is ServerLoaded) {
        final updatedSelected = updatedServers.firstWhere(
          (s) => s.id == currentState.selectedServer.id,
          orElse: () => currentState.selectedServer,
        );
        final filtered = _applyFilters(
          updatedServers,
          currentState.searchQuery,
          currentState.selectedCategory,
        );
        emit(currentState.copyWith(
          allServers: updatedServers,
          filteredServers: filtered,
          selectedServer: updatedSelected,
        ));
      }
    } catch (_) {}
  }

  void selectServer(ServerModel server) async {
    final currentState = state;
    if (currentState is ServerLoaded) {
      emit(currentState.copyWith(selectedServer: server));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AppConstants.prefSelectedServerId, server.id);
    }
  }

  void searchServers(String query) {
    final currentState = state;
    if (currentState is ServerLoaded) {
      final filtered = _applyFilters(
        currentState.allServers,
        query,
        currentState.selectedCategory,
      );
      emit(currentState.copyWith(
        searchQuery: query,
        filteredServers: filtered,
      ));
    }
  }

  void filterByCategory(String category) {
    final currentState = state;
    if (currentState is ServerLoaded) {
      final filtered = _applyFilters(
        currentState.allServers,
        currentState.searchQuery,
        category,
      );
      emit(currentState.copyWith(
        selectedCategory: category,
        filteredServers: filtered,
      ));
    }
  }

  List<ServerModel> _applyFilters(
      List<ServerModel> servers, String query, String category) {
    return servers.where((server) {
      final matchesQuery = query.isEmpty ||
          server.country.toLowerCase().contains(query.toLowerCase()) ||
          server.city.toLowerCase().contains(query.toLowerCase());

      bool matchesCategory = true;
      if (category == 'Americas') {
        final country = server.country.toLowerCase();
        matchesCategory = country.contains('united states') || country.contains('canada');
      } else if (category == 'Europe') {
        final country = server.country.toLowerCase();
        matchesCategory = country.contains('united kingdom') ||
            country.contains('germany') ||
            country.contains('france') ||
            country.contains('netherlands') ||
            country.contains('poland');
      } else if (category == 'Asia-Pacific') {
        final country = server.country.toLowerCase();
        matchesCategory = country.contains('japan') || country.contains('australia');
      } else if (category == 'Imported') {
        matchesCategory = server.isImported;
      }

      return matchesQuery && matchesCategory;
    }).toList();
  }
}
