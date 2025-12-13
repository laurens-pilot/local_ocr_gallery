import 'dart:io';

import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';
import 'package:video_player/video_player.dart';

import '../../media/media_item.dart';
import '../../media/media_repository.dart';

class ViewerScreen extends StatelessWidget {
  const ViewerScreen({super.key, required this.repository, required this.item});

  final MediaRepository repository;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: switch (item.type) {
        MediaItemType.photo => _PhotoViewer(repository: repository, item: item),
        MediaItemType.video => _VideoViewer(repository: repository, item: item),
      },
    );
  }
}

class _PhotoViewer extends StatelessWidget {
  const _PhotoViewer({required this.repository, required this.item});

  final MediaRepository repository;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: repository.getFileForId(item.id),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final file = snapshot.data;
        if (file == null) {
          return _NotAvailable(message: 'This item is not available offline.');
        }
        return PhotoView(
          heroAttributes: PhotoViewHeroAttributes(tag: item.id),
          imageProvider: FileImage(file),
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.covered * 3,
          backgroundDecoration: const BoxDecoration(color: Colors.black),
        );
      },
    );
  }
}

class _VideoViewer extends StatefulWidget {
  const _VideoViewer({required this.repository, required this.item});

  final MediaRepository repository;
  final MediaItem item;

  @override
  State<_VideoViewer> createState() => _VideoViewerState();
}

class _VideoViewerState extends State<_VideoViewer> {
  VideoPlayerController? _controller;
  Future<void>? _initFuture;
  String? _unavailableMessage;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final file = await widget.repository.getFileForId(widget.item.id);
    if (!mounted) return;
    if (file == null) {
      setState(() {
        _unavailableMessage = 'This item is not available offline.';
      });
      return;
    }

    final controller = VideoPlayerController.file(file);
    setState(() {
      _controller = controller;
      _initFuture = controller.initialize();
    });
    await _initFuture;
    if (!mounted) return;
    controller.play();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final unavailableMessage = _unavailableMessage;
    if (unavailableMessage != null) {
      return _NotAvailable(message: unavailableMessage);
    }

    final controller = _controller;
    final initFuture = _initFuture;

    if (controller == null || initFuture == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return FutureBuilder<void>(
      future: initFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }

        return GestureDetector(
          onTap: () {
            setState(() {
              controller.value.isPlaying
                  ? controller.pause()
                  : controller.play();
            });
          },
          child: Stack(
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: controller.value.aspectRatio,
                  child: VideoPlayer(controller),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: SizedBox(
                    width: 280,
                    child: VideoProgressIndicator(
                      controller,
                      allowScrubbing: true,
                      colors: VideoProgressColors(
                        playedColor: Theme.of(context).colorScheme.primary,
                        bufferedColor: Colors.white24,
                        backgroundColor: Colors.white12,
                      ),
                    ),
                  ),
                ),
              ),
              if (!controller.value.isPlaying)
                const Center(
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    size: 72,
                    color: Colors.white70,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _NotAvailable extends StatelessWidget {
  const _NotAvailable({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodyLarge?.copyWith(color: Colors.white70),
        ),
      ),
    );
  }
}
