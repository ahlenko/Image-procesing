import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_view/photo_view.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(primarySwatch: Colors.blue, useMaterial3: true),
      home: const ImageProcessorScreen(),
    );
  }
}

class ImageProcessorScreen extends StatefulWidget {
  const ImageProcessorScreen({super.key});

  @override
  State<ImageProcessorScreen> createState() => _ImageProcessorScreenState();
}

class _ImageProcessorScreenState extends State<ImageProcessorScreen> {
  File? _originalImage;
  File? _processedImage;
  bool _isProcessing = false;
  bool _isSaving = false;
  final ImagePicker _picker = ImagePicker();

  Future<void> _pickImage() async {
    try {
      final XFile? pickedFile = await _picker.pickImage(
        source: ImageSource.gallery,
      );

      if (pickedFile != null) {
        setState(() {
          _originalImage = File(pickedFile.path);
          _processedImage = null;
        });
      }
    } catch (e) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Помилка завантаження: $e')));
    }
  }

  Future<void> _processImage() async {
    if (_originalImage == null) return;

    setState(() {
      _isProcessing = true;
    });

    try {
      final Uint8List imageBytes = await _originalImage!.readAsBytes();
      img.Image? originalImg = img.decodeImage(imageBytes);

      if (originalImg != null) {
        img.Image processedImg = _applyImageProcessing(originalImg);

        final processedFile = await _saveImage(processedImg);

        setState(() {
          _processedImage = processedFile;
          _isProcessing = false;
        });
      }
    } catch (e) {
      setState(() {
        _isProcessing = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Помилка обробки: $e')));
    }
  }

  img.Image _applyImageProcessing(img.Image input) {
    // 1) Grayscale
    img.Image gray = img.grayscale(input);

    // 2) Resize up
    if (gray.width < 1200) {
      gray = img.copyResize(
        gray,
        width: gray.width * 2,
        interpolation: img.Interpolation.cubic,
      );
    }

    // 3) Denoise
    img.Image blurred = img.gaussianBlur(gray, radius: 1);

    // 4) Adaptive threshold
    img.Image binary = _adaptiveThreshold(blurred, blockSize: 25, c: 10);

    // 5) Morphological close
    img.Image closed = _morphologicalClose(binary);

    // 6) Remove small noise dots
    img.Image cleaned = _removeSmallComponents(closed, minSize: 25);

    return cleaned;
  }

  img.Image _adaptiveThreshold(
    img.Image input, {
    int blockSize = 25,
    int c = 10,
  }) {
    final output = img.Image.from(input);

    int half = blockSize ~/ 2;

    for (int y = 0; y < input.height; y++) {
      for (int x = 0; x < input.width; x++) {
        int sum = 0;
        int count = 0;

        for (int dy = -half; dy <= half; dy++) {
          for (int dx = -half; dx <= half; dx++) {
            int nx = x + dx;
            int ny = y + dy;

            if (nx >= 0 && nx < input.width && ny >= 0 && ny < input.height) {
              sum += input.getPixel(nx, ny).r.toInt();
              count++;
            }
          }
        }

        int mean = sum ~/ count;
        int pixel = input.getPixel(x, y).r.toInt();

        int value = (pixel < (mean - c)) ? 0 : 255;
        output.setPixelRgb(x, y, value, value, value);
      }
    }

    return output;
  }

  img.Image _removeSmallComponents(img.Image input, {int minSize = 20}) {
    final output = img.Image.from(input);

    for (int y = 1; y < input.height - 1; y++) {
      for (int x = 1; x < input.width - 1; x++) {
        int v = input.getPixel(x, y).r.toInt();

        if (v == 0) {
          int blackNeighbors = 0;

          for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
              if (dx == 0 && dy == 0) continue;
              if (input.getPixel(x + dx, y + dy).r.toInt() == 0) {
                blackNeighbors++;
              }
            }
          }

          if (blackNeighbors < 2) {
            output.setPixelRgb(x, y, 255, 255, 255);
          }
        }
      }
    }

    return output;
  }

  img.Image _morphologicalClose(img.Image input) {
    img.Image dilated = _dilate(input);
    img.Image closed = _erode(dilated);
    return closed;
  }

  img.Image _dilate(img.Image input) {
    final output = img.Image.from(input);
    const int kernelSize = 3;

    for (int y = 0; y < input.height; y++) {
      for (int x = 0; x < input.width; x++) {
        num maxVal = 0;

        for (int ky = -kernelSize ~/ 2; ky <= kernelSize ~/ 2; ky++) {
          for (int kx = -kernelSize ~/ 2; kx <= kernelSize ~/ 2; kx++) {
            int nx = x + kx;
            int ny = y + ky;

            if (nx >= 0 && nx < input.width && ny >= 0 && ny < input.height) {
              num pixelVal = input.getPixel(nx, ny).r;
              if (pixelVal > maxVal) {
                maxVal = pixelVal;
              }
            }
          }
        }

        output.setPixelRgb(x, y, maxVal, maxVal, maxVal);
      }
    }

    return output;
  }

  img.Image _erode(img.Image input) {
    final output = img.Image.from(input);
    const int kernelSize = 3;

    for (int y = 0; y < input.height; y++) {
      for (int x = 0; x < input.width; x++) {
        num minVal = 255;

        for (int ky = -kernelSize ~/ 2; ky <= kernelSize ~/ 2; ky++) {
          for (int kx = -kernelSize ~/ 2; kx <= kernelSize ~/ 2; kx++) {
            int nx = x + kx;
            int ny = y + ky;

            if (nx >= 0 && nx < input.width && ny >= 0 && ny < input.height) {
              num pixelVal = input.getPixel(nx, ny).r;
              if (pixelVal < minVal) {
                minVal = pixelVal;
              }
            }
          }
        }

        output.setPixelRgb(x, y, minVal, minVal, minVal);
      }
    }

    return output;
  }

  Future<bool> _requestPermission() async {
    if (await Permission.storage.request().isGranted) {
      return true;
    } else {
      if (await Permission.photos.request().isGranted ||
          await Permission.videos.request().isGranted) {
        return true;
      }
      return false;
    }
  }

  Future<void> _saveImageToGallery() async {
    if (_processedImage == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Немає обробленого зображення для збереження'),
        ),
      );
      return;
    }

    setState(() {
      _isSaving = true;
    });

    try {
      bool hasPermission = await _requestPermission();

      if (!hasPermission) {
        _showPermissionDialog();
        setState(() {
          _isSaving = false;
        });
        return;
      }

      final bytes = await _processedImage!.readAsBytes();

      final result = await ImageGallerySaverPlus.saveImage(
        bytes,
        quality: 100,
        name: 'processed_image_${DateTime.now().millisecondsSinceEpoch}',
      );

      if (result['isSuccess'] ?? false) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Зображення збережено в галерею'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 2),
          ),
        );
      } else {
        throw Exception('Не вдалося зберегти зображення');
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Помилка збереження: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      setState(() {
        _isSaving = false;
      });
    }
  }

  void _showPermissionDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Потрібні дозволи'),
          content: const Text(
            'Для збереження зображень у галерею потрібен дозвіл. '
            'Будь ласка, надайте доступ у налаштуваннях.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Скасувати'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                openAppSettings();
              },
              child: const Text('Відкрити налаштування'),
            ),
          ],
        );
      },
    );
  }

  Future<File> _saveImage(img.Image image) async {
    final directory = await getTemporaryDirectory();
    final path =
        '${directory.path}/processed_${DateTime.now().millisecondsSinceEpoch}.png';
    final file = File(path);

    final png = img.encodePng(image);
    await file.writeAsBytes(png);

    return file;
  }

  Widget _buildImageView(File? imageFile, String title) {
    if (imageFile == null) {
      return Container(
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.image_not_supported,
                size: 48,
                color: Colors.grey.shade400,
              ),
              const SizedBox(height: 8),
              Text(
                'Немає зображення',
                style: TextStyle(color: Colors.grey.shade600),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: PhotoView(
              imageProvider: FileImage(imageFile),
              maxScale: PhotoViewComputedScale.covered * 4,
              minScale: PhotoViewComputedScale.contained,
              backgroundDecoration: BoxDecoration(color: Colors.grey.shade100),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Обробка зображень'),
        centerTitle: true,
        elevation: 2,
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _pickImage,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Завантажити'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _originalImage != null && !_isProcessing
                        ? _processImage
                        : null,
                    icon: _isProcessing
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome),
                    label: Text(_isProcessing ? 'Обробка...' : 'Обробити'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: Column(
                children: [
                  Expanded(child: _buildImageView(_originalImage, 'Оригінал')),
                  const SizedBox(height: 8),
                  Expanded(
                    child: _buildImageView(_processedImage, 'Оброблене'),
                  ),
                ],
              ),
            ),
            SizedBox(height: 8),
            ElevatedButton.icon(
              icon: _isSaving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_alt),
              onPressed: _isSaving ? null : _saveImageToGallery,
              label: Text('Зберегти в галерею'),
            ),
          ],
        ),
      ),
    );
  }
}
