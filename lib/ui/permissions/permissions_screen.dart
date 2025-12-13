import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../media/media_repository.dart';

class PermissionsScreen extends StatelessWidget {
  const PermissionsScreen({
    super.key,
    required this.repository,
    required this.permissionState,
  });

  final MediaRepository repository;
  final PermissionState permissionState;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final title = switch (permissionState) {
      PermissionState.denied => 'Photos permission needed',
      PermissionState.restricted => 'Photos access restricted',
      PermissionState.notDetermined => 'Allow access to your library',
      PermissionState.limited => 'Limited access enabled',
      PermissionState.authorized => 'Permission granted',
    };

    final body = switch (permissionState) {
      PermissionState.denied =>
        'To show your local photos and videos, allow access in Settings.',
      PermissionState.restricted =>
        'This device restricts Photos access. Check Screen Time or device policies.',
      PermissionState.notDetermined =>
        'This app works fully offline and only reads your local library to build the gallery.',
      PermissionState.limited =>
        'You granted access to selected items only. You can expand access in Settings.',
      PermissionState.authorized => 'Thanks! Loading your library…',
    };

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.photo_library_outlined,
                    size: 72,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    body,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.75,
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  FilledButton(
                    onPressed: repository.requestPermissionAgain,
                    child: const Text('Grant permission'),
                  ),
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: repository.openSettings,
                    child: const Text('Open settings'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
