import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../vpn/domain/vpn_connection_state.dart';
import '../../../vpn/presentation/cubit/vpn_cubit.dart';
import '../../../vpn/presentation/cubit/vpn_state.dart';
import '../../domain/import_models.dart';
import '../../domain/server_model.dart';
import '../cubit/server_cubit.dart';
import '../cubit/server_state.dart';
import '../widgets/server_card.dart';

class ServersScreen extends StatefulWidget {
  final VoidCallback onSelectAndNavigateHome;

  const ServersScreen({
    super.key,
    required this.onSelectAndNavigateHome,
  });

  @override
  State<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends State<ServersScreen> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _triggerGithubConfigFetch() {
    context.read<ServerCubit>().loadServers(forceSync: true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            Icon(Icons.sync_rounded, color: Colors.white, size: 20),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Fetching latest configs from GitHub & purging outdated files...',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        backgroundColor: AppColors.pawxyOrange,
        duration: Duration(seconds: 3),
      ),
    );
  }

  Future<void> _importLocalConfigs() async {
    final summary = await context.read<ServerCubit>().importLocalConfigs();
    if (!mounted || summary.cancelled || summary.isEmpty) return;

    final parts = <String>[];
    if (summary.importedCount > 0) parts.add('${summary.importedCount} imported');
    if (summary.duplicateCount > 0) {
      parts.add('${summary.duplicateCount} duplicate');
    }
    if (summary.failedCount > 0) parts.add('${summary.failedCount} failed');

    final firstError = summary.results
        .where((r) =>
            r.status == ConfigImportStatus.invalid ||
            r.status == ConfigImportStatus.error)
        .map((r) => r.message)
        .toList();

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${parts.join(' • ')}${firstError.isNotEmpty ? '\n${firstError.first}' : ''}',
          maxLines: 4,
        ),
        backgroundColor:
            summary.failedCount > 0 ? AppColors.crimsonRed : AppColors.emeraldGreen,
        duration: const Duration(seconds: 5),
      ),
    );
  }

  Future<void> _confirmDelete(ServerModel server) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete imported config?'),
        content: Text(
          '${server.fileName} will be removed from this device. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final vpnCubit = context.read<VpnCubit>();
    final serverCubit = context.read<ServerCubit>();
    if (vpnCubit.state.stage.isConnected &&
        vpnCubit.state.connectedServer?.id == server.id) {
      await vpnCubit.disconnect();
    }

    final deleted = await serverCubit.deleteImportedConfig(server);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(deleted
            ? '${server.fileName} deleted.'
            : 'Could not delete ${server.fileName}.'),
        backgroundColor: deleted ? AppColors.emeraldGreen : AppColors.crimsonRed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: AppColors.background(isDark),
      appBar: AppBar(
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                AppConstants.mascotLogoAsset,
                width: 28,
                height: 28,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(width: 10),
            const Text('VPN Servers'),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Fetch GitHub Configs',
            onPressed: _triggerGithubConfigFetch,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            children: [
              const SizedBox(height: 10),

              // Prominent "Fetch Latest Configs from GitHub" Button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.pawxyOrange.withValues(alpha: 0.12),
                    foregroundColor: AppColors.pawxyOrange,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: const BorderSide(color: AppColors.pawxyOrange, width: 1.2),
                    ),
                  ),
                  icon: const Icon(Icons.cloud_download_rounded, size: 20),
                  label: const Text(
                    'Fetch Latest Configs from GitHub',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      letterSpacing: 0.2,
                    ),
                  ),
                  onPressed: _triggerGithubConfigFetch,
                ),
              ),

              const SizedBox(height: 8),

              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.pawxyOrange,
                    side: BorderSide(
                      color: AppColors.pawxyOrange.withValues(alpha: 0.6),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: const Icon(Icons.folder_open_rounded, size: 20),
                  label: const Text(
                    'Import .conf from this device',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  onPressed: _importLocalConfigs,
                ),
              ),

              const SizedBox(height: 6),
              Text(
                'WireGuard .conf files only — OpenVPN .ovpn files are not supported.',
                style: TextStyle(
                  color: AppColors.textMuted(isDark),
                  fontSize: 11,
                ),
              ),

              const SizedBox(height: 12),

              TextField(
                controller: _searchController,
                style: TextStyle(color: AppColors.textPrimary(isDark)),
                decoration: InputDecoration(
                  hintText: 'Search country or city...',
                  hintStyle: TextStyle(color: AppColors.textMuted(isDark)),
                  prefixIcon:
                      Icon(Icons.search_rounded, color: AppColors.textMuted(isDark)),
                  suffixIcon: _searchController.text.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.clear_rounded,
                              color: AppColors.textMuted(isDark)),
                          onPressed: () {
                            _searchController.clear();
                            context.read<ServerCubit>().searchServers('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: AppColors.cardSurface(isDark),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: AppColors.cardBorder(isDark)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: AppColors.cardBorder(isDark)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide:
                        const BorderSide(color: AppColors.pawxyOrange),
                  ),
                ),
                onChanged: (query) {
                  context.read<ServerCubit>().searchServers(query);
                },
              ),

              const SizedBox(height: 14),

              BlocBuilder<ServerCubit, ServerState>(
                builder: (context, state) {
                  final String currentCategory =
                      (state is ServerLoaded) ? state.selectedCategory : 'All';

                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildFilterChip('All', currentCategory, isDark),
                        const SizedBox(width: 8),
                        _buildFilterChip('Americas', currentCategory, isDark),
                        const SizedBox(width: 8),
                        _buildFilterChip('Europe', currentCategory, isDark),
                        const SizedBox(width: 8),
                        _buildFilterChip('Asia-Pacific', currentCategory, isDark),
                        const SizedBox(width: 8),
                        _buildFilterChip('Imported', currentCategory, isDark),
                      ],
                    ),
                  );
                },
              ),

              const SizedBox(height: 16),

              Expanded(
                child: BlocBuilder<ServerCubit, ServerState>(
                  builder: (context, serverState) {
                    if (serverState is ServerLoading) {
                      return const Center(
                        child: CircularProgressIndicator(
                          color: AppColors.pawxyOrange,
                        ),
                      );
                    }

                    if (serverState is ServerError) {
                      return Center(
                        child: Text(
                          serverState.message,
                          style: const TextStyle(color: AppColors.crimsonRed),
                        ),
                      );
                    }

                    if (serverState is ServerLoaded) {
                      final servers = serverState.filteredServers;

                      if (servers.isEmpty) {
                        return Center(
                          child: Text(
                            'No servers found',
                            style: TextStyle(color: AppColors.textMuted(isDark)),
                          ),
                        );
                      }

                      return BlocBuilder<VpnCubit, VpnState>(
                        builder: (context, vpnState) {
                          return ListView.builder(
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.only(bottom: 24),
                            itemCount: servers.length,
                            itemBuilder: (context, index) {
                              final server = servers[index];
                              final isSelected =
                                  server.id == serverState.selectedServer.id;
                              final isConnected = vpnState.stage.name == 'connected' &&
                                  vpnState.connectedServer?.id == server.id;

                              return ServerCard(
                                server: server,
                                isSelected: isSelected,
                                isConnected: isConnected,
                                onSelect: () {
                                  context
                                      .read<ServerCubit>()
                                      .selectServer(server);
                                  
                                  // Auto-connect to new server if already connected
                                  if (vpnState.stage.name == 'connected') {
                                    context.read<VpnCubit>().connect(server);
                                  }

                                  widget.onSelectAndNavigateHome();
                                },
                                onDelete: server.isImported
                                    ? () => _confirmDelete(server)
                                    : null,
                              );
                            },
                          );
                        },
                      );
                    }

                    return const SizedBox.shrink();
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChip(String label, String currentCategory, bool isDark) {
    final bool isSelected = label == currentCategory;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      selectedColor: AppColors.pawxyOrange,
      backgroundColor: AppColors.cardSurface(isDark),
      labelStyle: TextStyle(
        color: isSelected
            ? Colors.white
            : AppColors.textSecondary(isDark),
        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
        fontSize: 13,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: isSelected ? AppColors.pawxyOrange : AppColors.cardBorder(isDark),
        ),
      ),
      onSelected: (selected) {
        if (selected) {
          context.read<ServerCubit>().filterByCategory(label);
        }
      },
    );
  }
}
