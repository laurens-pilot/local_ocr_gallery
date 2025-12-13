import 'package:flutter/material.dart';
import 'package:mobile_ocr/mobile_ocr.dart';

class TextDetectionPage extends StatelessWidget {
  const TextDetectionPage({super.key, required this.imagePath});

  final String imagePath;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            TextDetectorWidget(
              key: ValueKey(imagePath),
              imagePath: imagePath,
              backgroundColor: Colors.transparent,
              showUnselectedBoundaries: true,
            ),
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
